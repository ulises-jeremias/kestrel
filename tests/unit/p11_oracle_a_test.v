module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P11OAFile {
	name string
	src  string
}

fn p11oa_opts(strict bool, no_implicit_any bool) tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                if strict { .ts_true } else { .ts_false }
		strict_null_checks:    if strict { .ts_true } else { .ts_false }
		strict_function_types: if strict { .ts_true } else { .ts_false }
		no_implicit_any:       if no_implicit_any { .ts_true } else { .ts_false }
		no_lib:                .ts_true
		target:                .esnext
		module:                .commonjs
	}
}

fn p11oa_check(files []P11OAFile, opts tsmod.CompilerOptions) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			key := if spec.starts_with('./') { spec[2..] } else { spec }
			mut tfid := mem.nil_file_id
			for cand in [key, key + '.ts', key + '.d.ts', key + '/index.d.ts'] {
				if f := name_to_fid[cand] {
					tfid = f
					break
				}
			}
			if tfid != mem.nil_file_id {
				resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		mut mbf := unsafe { bfs[i] }
		mbf.free()
		unsafe {
			free(bfs[i])
		}
		mut msf := unsafe { sfs[i] }
		msf.free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res.diagnostics
}

fn p11oa_count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_p11oa_4_default_args_span_on_param_name() {
	src := 'const f2 = function (a: string = 3) { return a; };\nconst f4: (a: number) => void = function (a = "") { };\n'
	diags := p11oa_check([P11OAFile{'a.ts', src}], p11oa_opts(false, false))
	mut ts2322 := []diag.Diagnostic{}
	for d in diags {
		if d.code == 2322 {
			ts2322 << d
		}
	}
	assert ts2322.len == 2
	assert src[int(ts2322[0].start)..int(ts2322[0].start + ts2322[0].length)] == 'a'
	assert src[int(ts2322[1].start)..int(ts2322[1].start + ts2322[1].length)] == 'a'
}

fn test_p11oa_17_implicit_any_forward_ref_interface_construct_sig() {
	src := 'declare var x: Entry;\ninterface Entry {\n    new ();\n}\n'
	diags := p11oa_check([P11OAFile{'a.ts', src}], p11oa_opts(false, true))
	assert p11oa_count_code(diags, 7013) == 1
}

fn test_p11oa_28a_private_static_fields_skip_ts2417() {
	src := 'class A {\n    static #foo: number;\n    static #bar: number;\n}\nclass B extends A {\n    static #foo: string;\n}\n'
	diags := p11oa_check([P11OAFile{'a.ts', src}], p11oa_opts(true, true))
	assert p11oa_count_code(diags, 2417) == 0
}

fn test_p11oa_12a_for_of_iterator_arity() {
	src := 'interface SymbolConstructor { readonly iterator: unique symbol; }\ndeclare var Symbol: SymbolConstructor;\nconst bad = { [Symbol.iterator](_: number) { return { next() { return { done: true, value: 0 }; } }; } };\nconst ok = { [Symbol.iterator]() { return { next() { return { done: true, value: 0 }; } }; } };\ndeclare const unk: unknown;\ndeclare const empty: {};\nfor (const _ of bad) {}\nfor (const _ of ok) {}\nfor (const _ of unk) {}\nfor (const _ of empty) {}\n'
	diags := p11oa_check([P11OAFile{'a.ts', src}], p11oa_opts(true, true))
	assert p11oa_count_code(diags, 2488) == 1
}

fn test_p11oa_1b_ts2416_message_chain() {
	src := 'class Base {\n    next(): { done: false; value: number } | { done: true; value: undefined } {\n        return { done: true, value: undefined };\n    }\n}\nclass Derived extends Base {\n    next(): { done: boolean; value: number } {\n        return { done: false, value: 0 };\n    }\n}\n'
	diags := p11oa_check([P11OAFile{'a.ts', src}], p11oa_opts(true, true))
	mut found := false
	for d in diags {
		if d.code == 2416 {
			found = true
			assert d.message_chain.len > 0
			assert d.message_chain[0].code == 2322
		}
	}
	assert found
}

fn test_p11oa_15_no_dup_inner_ts2322_on_fn_assignment() {
	src := 'class B { x: number = 0; }\nclass A { getB!: () => B; }\ndeclare const a: A;\na.getB = function () { return undefined; };\ndeclare function take(cb: () => B): void;\ntake(() => { return undefined; });\n'
	diags := p11oa_check([P11OAFile{'a.ts', src}], p11oa_opts(true, true))
	mut inner_assign_ret := 0
	mut outer_assign := 0
	mut cb_err := 0
	assign_pos := src.index('a.getB =') or { 0 }
	take_pos := src.index('take(') or { 0 }
	for d in diags {
		if d.code == 2322 {
			snippet := src[int(d.start)..int(d.start + d.length)]
			if snippet == 'a.getB' {
				outer_assign++
			} else if int(d.start) > assign_pos && int(d.start) < take_pos {
				inner_assign_ret++
			} else if int(d.start) >= take_pos {
				cb_err++
			}
		}
	}
	assert outer_assign == 1
	assert inner_assign_ret == 0
	assert cb_err == 1
}

fn test_p11oa_29_control_flow_binding_pattern_order() {
	src := 'function f1() {\n    let a: 0 | 1 = 1;\n    const [{ [a]: b } = [9, a = 0] as const] = [];\n    const bb: 9 = b;\n}\nfunction f2() {\n    let a: 0 | 1 = 0;\n    const [{ [(a = 1)]: b } = [9, a] as const] = [[9, 8] as const];\n    const bb: 0 | 8 = b;\n}\n'
	diags := p11oa_check([P11OAFile{'a.ts', src}], p11oa_opts(true, true))
	mut ts2322 := []diag.Diagnostic{}
	for d in diags {
		if d.code == 2322 {
			ts2322 << d
		}
	}
	assert ts2322.len == 1
	assert ts2322[0].message.contains("Type '0 | 9' is not assignable to type '9'")
}

fn test_p11oa_31a_array_binding_pattern_ts2488() {
	src := 'interface F { [idx: number]: boolean; }\ndeclare function foo(): F;\ndeclare const unk: unknown;\nvar [[a0], [[a1]]] = [];\nvar [[a2]] = undefined;\nvar [c4] = foo();\nvar [u0] = unk;\n'
	diags := p11oa_check([P11OAFile{'a.ts', src}], p11oa_opts(true, true))
	// 2 from [] tuple out-of-bounds undefined, 1 from undefined, 1 from F, 0 from unknown
	assert p11oa_count_code(diags, 2488) == 4
}

fn test_p11oa_30a_named_import_ts2305_and_export_equals_guard() {
	files := [
		P11OAFile{'ext.d.ts', 'export * from "./ext";\n'},
		P11OAFile{'sinon.d.ts', 'declare namespace Sinon { interface SinonStatic { stub(): void; } }\ndeclare const Sinon: Sinon.SinonStatic;\nexport = Sinon;\n'},
		P11OAFile{'main.ts', 'import { fa } from "ext";\nimport { stub } from "sinon";\nvoid fa;\nvoid stub;\n'},
	]
	diags := p11oa_check(files, p11oa_opts(true, true))
	mut ts2305 := []diag.Diagnostic{}
	for d in diags {
		if d.code == 2305 {
			ts2305 << d
		}
	}
	assert ts2305.len == 1
	assert ts2305[0].message.contains('"ext"')
	assert ts2305[0].message.contains("'fa'")
}
