module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P12RFFile {
	name string
	src  string
}

fn p12rf_opts(strict bool) tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                if strict { .ts_true } else { .ts_false }
		strict_null_checks:    if strict { .ts_true } else { .ts_false }
		strict_function_types: if strict { .ts_true } else { .ts_false }
		no_implicit_any:       if strict { .ts_true } else { .ts_false }
		no_lib:                .ts_true
		target:                .es2015
		module:                .commonjs
	}
}

fn p12rf_check(files []P12RFFile, opts tsmod.CompilerOptions) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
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
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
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

fn test_p12rf_st_l1_slots_lazy_and_parity() {
	mut rc := checker.new_relation_cache(false)
	assert isnil(rc.l1_slots)
	for i in u32(1) .. u32(600) {
		rc.set(mem.TypeId(i), mem.TypeId(i + 10000), if i % 2 == 0 { .true_ } else { .false_ })
	}
	assert isnil(rc.l1_slots)
	for i in u32(600) .. u32(1300) {
		rc.set(mem.TypeId(i), mem.TypeId(i + 10000), if i % 3 == 0 { .true_ } else { .false_ })
	}
	assert !isnil(rc.l1_slots)
	for i in u32(1) .. u32(600) {
		exp := if i % 2 == 0 { checker.Ternary.true_ } else { checker.Ternary.false_ }
		assert rc.get(mem.TypeId(i), mem.TypeId(i + 10000)) == exp
		assert rc.get_with_shared(mem.TypeId(i), mem.TypeId(i + 10000), false) == exp
	}
	for i in u32(600) .. u32(1300) {
		exp := if i % 3 == 0 { checker.Ternary.true_ } else { checker.Ternary.false_ }
		assert rc.get(mem.TypeId(i), mem.TypeId(i + 10000)) == exp
		assert rc.get_l1_only(mem.TypeId(i), mem.TypeId(i + 10000)) == exp
	}
	// Verify overwrite propagates cleanly through L1 and local_map
	rc.set(mem.TypeId(1200), mem.TypeId(11200), .false_)
	assert rc.get(mem.TypeId(1200), mem.TypeId(11200)) == .false_
	rc.set(mem.TypeId(1200), mem.TypeId(11200), .true_)
	assert rc.get(mem.TypeId(1200), mem.TypeId(11200)) == .true_
	rc.free()
}

fn test_p12rf_unique_symbol_element_access_narrowing() {
	src := '
declare const key: unique symbol;
type Fulfilled = { status: "fulfilled"; value: number };
type Rejected = { status: "rejected"; reason: any };
declare const result: { [key]: Fulfilled | Rejected };
if (result[key].status === "fulfilled") {
    const v: number = result[key].value;
} else {
    const r: any = result[key].reason;
}
'
	diags := p12rf_check([P12RFFile{'a.ts', src}], p12rf_opts(true))
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}

fn test_p12rf_union_source_elaboration_chain() {
	src := '
declare const x: 0 | 9;
const a: 9 = x;
declare const y: 0 | 8 | 9;
const b: 0 | 8 = y;
'
	diags := p12rf_check([P12RFFile{'a.ts', src}], p12rf_opts(true))
	assert diags.len == 2
	assert diags[0].code == 2322
	assert diags[0].message_chain.len == 1
	assert diags[0].message_chain[0].code == 2322
	assert diags[0].message_chain[0].message == "Type '0' is not assignable to type '9'."
	assert diags[1].code == 2322
	assert diags[1].message_chain.len == 1
	assert diags[1].message_chain[0].code == 2322
	assert diags[1].message_chain[0].message == "Type '9' is not assignable to type '0 | 8'."
}

fn test_p12rf_array_to_tuple_ts2620() {
	src := '
declare const arr: number[];
const t1: [number, number] = arr;
const t2: [string, string] = arr;
'
	diags := p12rf_check([P12RFFile{'a.ts', src}], p12rf_opts(true))
	assert diags.len == 2
	assert diags[0].code == 2322
	assert diags[0].message_chain.len == 1
	assert diags[0].message_chain[0].code == 2620
	assert diags[0].message_chain[0].message == 'Target requires 2 element(s) but source may have fewer.'
	assert diags[1].code == 2322
	assert diags[1].message_chain.len == 1
	assert diags[1].message_chain[0].code == 2620
}

fn test_p12rf_fresh_obj_incompat_before_missing_and_alias_display() {
	src := r'
type Model = { a: string; b: number };
type MappedModel<Suffix extends string> = {
    [K in keyof Model as `${K}${Suffix}`]: Model[K];
};
const foo2: MappedModel<"Foo"> = { bFoo: "bar" };
function f1<T extends string>() {
    const x5: MappedModel<T> = { a: "bar", b: 42 };
}
'
	diags := p12rf_check([P12RFFile{'a.ts', src}], p12rf_opts(true))
	assert diags.len == 2
	assert diags[0].code == 2322
	assert diags[0].message == "Type 'string' is not assignable to type 'number'."
	assert diags[1].code == 2353
	assert diags[1].message.contains('MappedModel<T>')
}

fn test_p12rf_index_sig_prop_elaboration_and_widening() {
	src := '
const obj: { [x: string]: string } = { x: 3 };
'
	diags := p12rf_check([P12RFFile{'a.ts', src}], p12rf_opts(true))
	assert diags.len == 1
	assert diags[0].code == 2322
	assert diags[0].message == "Type 'number' is not assignable to type 'string'."
}
