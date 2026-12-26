module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w40_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w40_check(name string, src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w40_strict_opts()
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      name
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .single_threaded
		checker_count: 1
	})
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
	return res
}

fn w40_has_code(res checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_w40_intersection_discriminant_disjoint_cache_and_compound_bloom() {
	src := '
		type BaseEl = { id: string; x: number; y: number };
		type RectEl = BaseEl & { type: "rectangle"; roundness: number };
		type TextEl = BaseEl & { type: "text"; text: string };
		type ImageEl = BaseEl & { type: "image"; fileId: string };
		type AnyEl = RectEl | TextEl | ImageEl;

		function isText(el: AnyEl): el is TextEl {
			return el.type === "text";
		}

		function formatEl(el: AnyEl, tag: string | number): number {
			if (el.type === "rectangle" && el.roundness >= 0) {
				return el.roundness;
			}
			if (typeof tag === "string" && tag.length > 0) {
				return tag.length;
			}
			if (isText(el) && el.text.length > 0) {
				return el.text.length;
			}
			return el.type === "image" ? el.fileId.length : el.x;
		}
	'
	res := w40_check('w40_exc_flow.ts', src)
	assert res.diagnostics.len == 0
}

fn test_w40_two_branch_flow_label_merge_and_loop() {
	src := '
		function mergeBranches(flag: boolean, a: string | number): number {
			let v: string | number = a;
			if (flag) {
				v = "hello";
			} else {
				v = "world";
			}
			for (let i = 0; i < 2; i++) {
				if (typeof v === "string") {
					return v.length;
				}
			}
			return v.length;
		}
	'
	res := w40_check('w40_label_merge.ts', src)
	assert res.diagnostics.len == 0
}

fn test_w40_class_used_before_declaration_ts2449() {
	// Forward base class in same scope triggers TS2449.
	bad_src := '
		class SubText extends TextBase {
			x = 1;
		}
		class TextBase {
			foo = 2;
		}
	'
	bad_res := w40_check('w40_ts2449_bad.ts', bad_src)
	assert w40_has_code(bad_res, 2449)

	// Ambient or across function boundary must NOT false-fire TS2449.
	ok_src := '
		function makeSub() {
			return class Sub extends Base {};
		}
		class Base {
			v = 1;
		}
		class Good extends Base {}
	'
	ok_res := w40_check('w40_ts2449_ok.ts', ok_src)
	assert !w40_has_code(ok_res, 2449)
}

fn test_w40_multi_file_calloc_zero_sym_base_and_parallel_merge() {
	atoms := mem.new_atom_table()
	opts := w40_strict_opts()
	file_count := 128
	mut sfs := []&ast.SourceFileData{cap: file_count}
	mut bfs := []&binder.BoundFile{cap: file_count}
	for i in 0 .. file_count {
		name := 'w40_m_${i}.ts'
		src := if i % 3 == 0 {
			''
		} else {
			'export const k_${i} = ${i};\nexport interface I_${i} { a: number; b: string; }\n'
		}
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(u32(i + 1))
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	for i in 0 .. file_count {
		cs := env.get_symbol_compact(checker.GlobalSymbolId(env.file_sym_base[i]))
		assert cs.name_atom == mem.empty_atom_id
		assert cs.decl_len == 0
	}
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .parallel
		checker_count: 4
	})
	assert res.diagnostics.len == 0
	env.free()
	for i in 0 .. file_count {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
}
