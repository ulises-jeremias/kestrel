module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p8r_check_src(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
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
	return res
}

fn p8r_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn p8r_non_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_false
		strict_null_checks:    .ts_false
		strict_function_types: .ts_false
		no_implicit_any:       .ts_false
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn p8r_chain_codes(d &diag.Diagnostic) []u32 {
	mut out := []u32{}
	mut cur := unsafe { d.message_chain }
	for cur.len > 0 {
		out << cur[0].code
		cur = unsafe { cur[0].message_chain }
	}
	return out
}

fn p8r_diag_codes(res checker.CheckResult) []u32 {
	mut codes := res.diagnostics.map(it.code)
	codes.sort()
	return codes
}

fn test_p8r_prim_empty_object_union_small_medium_large() {
	src := '
type SmallStr = "a" | "b" | (string & {});
type MedStr = "a0" | "a1" | "a2" | "a3" | "a4" | "a5" | "a6" | "a7" | "a8" | (string & {});
type LargeStr =
  | "l0" | "l1" | "l2" | "l3" | "l4" | "l5" | "l6" | "l7"
  | "l8" | "l9" | "l10" | "l11" | "l12" | "l13" | "l14" | "l15"
  | "l16" | "l17" | "l18" | (string & {});
type SmallNum = 1 | 2 | (number & {});
type MixedStr = "m0" | { k: number } | (string & {});
type BrandedStr = "b0" | (string & { readonly __brand: "x" });
type OptStr = "o0" | (string & { opt?: number });
type SymmStr = "s0" | ({} & string);
type SmallBool = true | (boolean & {});

// Miss BEFORE hit to ensure plain_prim_union_sentinel is never poisoned
const badSmall1: SmallStr = 123;
const badMed1: MedStr = 456;
const badLarge1: LargeStr = 789;
const badNum1: SmallNum = "nope";
const badMixed1: MixedStr = 123;
const badBranded: BrandedStr = "other";
const badBool: SmallBool = "yes";

// Valid hits
const okSmall1: SmallStr = "custom";
const okSmall2: SmallStr = "a";
const okMed1: MedStr = "custom";
const okMed2: MedStr = "custom2";
const okLarge1: LargeStr = "custom";
const okLarge2: LargeStr = "l17";
const okNum1: SmallNum = 999;
const okMixed1: MixedStr = "custom";
const okMixed2: MixedStr = { k: 1 };
const okOpt1: OptStr = "custom";
const okSymm1: SymmStr = "custom";
const okBool1: SmallBool = false;
'
	for opts in [p8r_strict_opts(), p8r_non_strict_opts()] {
		r_st := p8r_check_src('pe_union.ts', src, opts, .single_threaded, 1)
		r_fast := p8r_check_src('pe_union.ts', src, opts, .fast, 2)
		assert p8r_diag_codes(r_st) == p8r_diag_codes(r_fast)
		assert p8r_diag_codes(r_st) == [u32(2322), 2322, 2322, 2322, 2322, 2322, 2322], 'got ${r_st.diagnostics}'
	}
}

fn test_p8r_prim_empty_object_strict_null_checks() {
	src := '
type Str = "a" | "b" | (string & {});
const badNull: Str = null;
const badUndef: Str = undefined;
const okStr: Str = "hello";
'
	r_strict := p8r_check_src('pe_null.ts', src, p8r_strict_opts(), .single_threaded, 1)
	assert p8r_diag_codes(r_strict) == [u32(2322), 2322], 'strict got ${r_strict.diagnostics}'

	r_loose := p8r_check_src('pe_null.ts', src, p8r_non_strict_opts(), .single_threaded, 1)
	assert r_loose.diagnostics.len == 0, 'non-strict got ${r_loose.diagnostics}'
}

fn test_p8r_prim_empty_object_intersection_no_false_match_on_non_empty() {
	src := '
type EmptyIsectStr = "a" | "b" | (string & {});
type BrandedNum = 1 | 2 | (number & { readonly __tag: "n" });
type NonEmptyStr = "x" | (string & { extra: number });
const ok1: EmptyIsectStr = "z";
const ok2: EmptyIsectStr = "b";
const bad1: BrandedNum = 3;
const bad2: NonEmptyStr = "y";
const bad3: EmptyIsectStr = 42;
'
	r_st := p8r_check_src('pe_brand.ts', src, p8r_strict_opts(), .single_threaded, 1)
	r_fast := p8r_check_src('pe_brand.ts', src, p8r_strict_opts(), .fast, 2)
	assert p8r_diag_codes(r_st) == p8r_diag_codes(r_fast)
	assert p8r_diag_codes(r_st) == [u32(2322), 2322, 2322], 'got ${r_st.diagnostics}'
}

fn test_p8r_ts2849_target_sig_too_few_arguments_chain() {
	src := '
interface Base {
  x(): number;
}
interface Derived {
  x(a: string): number;
}
declare let d: Derived;
declare let b: Base;
b = d;
const f: () => void = (x: number) => {};
'
	r_st := p8r_check_src('ts2849.ts', src, p8r_strict_opts(), .single_threaded, 1)
	r_fast := p8r_check_src('ts2849.ts', src, p8r_strict_opts(), .fast, 2)
	assert p8r_diag_codes(r_st) == p8r_diag_codes(r_fast)
	assert r_st.diagnostics.len == 2, 'got ${r_st.diagnostics}'
	assert r_st.diagnostics[0].code == 2322
	assert p8r_chain_codes(&r_st.diagnostics[0]) == [u32(2326), 2322, 2849], 'got ${p8r_chain_codes(&r_st.diagnostics[0])}'
	assert r_st.diagnostics[0].message_chain[0].message_chain[0].message_chain[0].message.contains('Expected 1 or more, but got 0')
	assert r_st.diagnostics[1].code == 2322
	assert p8r_chain_codes(&r_st.diagnostics[1]) == [u32(2849)], 'got ${p8r_chain_codes(&r_st.diagnostics[1])}'
}
