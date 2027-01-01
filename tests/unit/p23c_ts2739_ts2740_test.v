module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn p23c_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn p23c_check(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	mut bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	res_st := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .single_threaded
		checker_count: 1
	})
	res_fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         2
		has_explicit_checkers: true
	})
	assert res_st.diagnostics.len == res_fast.diagnostics.len, 'ST/fast count mismatch for ${name}: ${res_st.diagnostics} vs ${res_fast.diagnostics}'
	for i in 0 .. res_st.diagnostics.len {
		assert res_st.diagnostics[i].code == res_fast.diagnostics[i].code, 'ST/fast code mismatch for ${name}[${i}]'
		assert res_st.diagnostics[i].message == res_fast.diagnostics[i].message, 'ST/fast msg mismatch for ${name}[${i}]'
		assert res_st.diagnostics[i].message_chain.len == res_fast.diagnostics[i].message_chain.len, 'ST/fast chain len mismatch for ${name}[${i}]'
		for j in 0 .. res_st.diagnostics[i].message_chain.len {
			assert res_st.diagnostics[i].message_chain[j].code == res_fast.diagnostics[i].message_chain[j].code
			assert res_st.diagnostics[i].message_chain[j].message == res_fast.diagnostics[i].message_chain[j].message
		}
	}
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	return res_st
}

fn test_p23c_missing_prop_thresholds_match_tsc() {
	opts := p23c_strict_opts()

	r1 := p23c_check('m1.ts', '
interface T1 { a: number; }
export const x: T1 = {};
', opts)
	assert r1.diagnostics.len == 1
	assert r1.diagnostics[0].code == 2741
	assert r1.diagnostics[0].message == "Property 'a' is missing in type '{}' but required in type 'T1'.", 'got: ${r1.diagnostics[0].message}'

	r2 := p23c_check('m2.ts', '
interface T2 { a: number; b: string; }
export const x: T2 = {};
', opts)
	assert r2.diagnostics.len == 1
	assert r2.diagnostics[0].code == 2739
	assert r2.diagnostics[0].message == "Type '{}' is missing the following properties from type 'T2': a, b", 'got: ${r2.diagnostics[0].message}'

	r5 := p23c_check('m5.ts', '
interface T5 { a: number; b: string; c: boolean; d: number; e: string; }
export const x: T5 = {};
', opts)
	assert r5.diagnostics.len == 1
	assert r5.diagnostics[0].code == 2739
	assert r5.diagnostics[0].message == "Type '{}' is missing the following properties from type 'T5': a, b, c, d, e", 'got: ${r5.diagnostics[0].message}'

	// Declaration order preserved (z, a, m, b, and 2 more. — NOT alphabetical)
	r6 := p23c_check('m6.ts', '
interface T6 { z: number; a: string; m: boolean; b: number; q: string; c: boolean; }
export const x: T6 = {};
', opts)
	assert r6.diagnostics.len == 1
	assert r6.diagnostics[0].code == 2740
	assert r6.diagnostics[0].message == "Type '{}' is missing the following properties from type 'T6': z, a, m, b, and 2 more.", 'got: ${r6.diagnostics[0].message}'
}

fn test_p23c_direct_call_and_nested_wrapping() {
	opts := p23c_strict_opts()

	rd := p23c_check('direct_fn.ts', '
interface T2 { a: number; b: string; }
interface T6 { a: number; b: number; c: number; d: number; e: number; f: number; }
declare function f2(v: T2): void;
declare function f6(v: T6): void;
f2({});
f6({});
', opts)
	assert rd.diagnostics.len == 2, 'got: ${rd.diagnostics}'
	assert rd.diagnostics[0].code == 2739
	assert rd.diagnostics[0].message == "Type '{}' is missing the following properties from type 'T2': a, b", 'got: ${rd.diagnostics[0].message}'
	assert rd.diagnostics[1].code == 2740
	assert rd.diagnostics[1].message == "Type '{}' is missing the following properties from type 'T6': a, b, c, d, and 2 more.", 'got: ${rd.diagnostics[1].message}'

	rn := p23c_check('nest.ts', '
interface Box<T> { value: T; }
interface T2 { a: number; b: string; }
interface T6 { a: number; b: number; c: number; d: number; e: number; f: number; }
declare const b0: Box<{}>;
export const x2: Box<T2> = b0;
export const x6: Box<T6> = b0;
declare function f2(b: Box<T2>): void;
declare function f6(b: Box<T6>): void;
f2(b0);
f6(b0);
', opts)
	assert rn.diagnostics.len == 4, 'got: ${rn.diagnostics}'
	assert rn.diagnostics[0].code == 2322
	assert rn.diagnostics[0].message_chain.len == 1
	assert rn.diagnostics[0].message_chain[0].code == 2739
	assert rn.diagnostics[0].message_chain[0].message == "Type '{}' is missing the following properties from type 'T2': a, b", 'got: ${rn.diagnostics[0].message_chain[0].message}'

	assert rn.diagnostics[1].code == 2322
	assert rn.diagnostics[1].message_chain.len == 1
	assert rn.diagnostics[1].message_chain[0].code == 2740
	assert rn.diagnostics[1].message_chain[0].message == "Type '{}' is missing the following properties from type 'T6': a, b, c, d, and 2 more.", 'got: ${rn.diagnostics[1].message_chain[0].message}'

	assert rn.diagnostics[2].code == 2345
	assert rn.diagnostics[2].message_chain.len == 1
	assert rn.diagnostics[2].message_chain[0].code == 2739
	assert rn.diagnostics[2].message_chain[0].message == "Type '{}' is missing the following properties from type 'T2': a, b", 'got: ${rn.diagnostics[2].message_chain[0].message}'

	assert rn.diagnostics[3].code == 2345
	assert rn.diagnostics[3].message_chain.len == 1
	assert rn.diagnostics[3].message_chain[0].code == 2740
	assert rn.diagnostics[3].message_chain[0].message == "Type '{}' is missing the following properties from type 'T6': a, b, c, d, and 2 more.", 'got: ${rn.diagnostics[3].message_chain[0].message}'
}

fn test_p23c_excludes_optional_and_static_private_props() {
	opts := p23c_strict_opts()

	ro := p23c_check('opt.ts', '
interface TOpt { a: number; opt?: string; b: boolean; }
export const x: TOpt = {};
', opts)
	assert ro.diagnostics.len == 1
	assert ro.diagnostics[0].code == 2739
	assert ro.diagnostics[0].message == "Type '{}' is missing the following properties from type 'TOpt': a, b", 'got: ${ro.diagnostics[0].message}'

	rp := p23c_check('priv.ts', '
class C { static #s = 1; a = 1; b = 2; }
export const x: C = {};
', opts)
	assert rp.diagnostics.len == 1
	assert rp.diagnostics[0].code == 2739
	assert rp.diagnostics[0].message == "Type '{}' is missing the following properties from type 'C': a, b", 'got: ${rp.diagnostics[0].message}'
}

fn test_p23c_partial_present_props_and_union_fallback() {
	opts := p23c_strict_opts()

	// Only 1 remaining missing prop -> TS2741 (not TS2739)
	r_one := p23c_check('one_left.ts', '
interface T2 { a: number; b: string; }
export const x: T2 = { a: 1 };
', opts)
	assert r_one.diagnostics.len == 1
	assert r_one.diagnostics[0].code == 2741
	assert r_one.diagnostics[0].message.contains("Property 'b' is missing"), 'got: ${r_one.diagnostics[0].message}'

	// 2 remaining missing props -> TS2739 omitting 'a'
	r_two := p23c_check('two_left.ts', '
interface T3 { a: number; b: string; c: boolean; }
export const x: T3 = { a: 1 };
', opts)
	assert r_two.diagnostics.len == 1
	assert r_two.diagnostics[0].code == 2739
	assert r_two.diagnostics[0].message.ends_with(': b, c'), 'got: ${r_two.diagnostics[0].message}'
}
