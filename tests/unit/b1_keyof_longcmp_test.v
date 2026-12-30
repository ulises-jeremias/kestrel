module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct B1File {
	name string
	src  string
}

fn b1_check_files(files []B1File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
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
	mut resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn b1_diag_codes(res checker.CheckResult) []int {
	mut codes := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		codes << d.code
	}
	codes.sort()
	return codes
}

fn b1_default_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
}

fn test_b1_nested_cond_and_mapped_shadow_reuse_and_parity() {
	src := '
export {};
type Wrap<T> = T extends string ? { kind: "s"; v: T } : T extends number ? { kind: "n"; v: T } : { kind: "o"; v: T };
type Boxed<T> = { [K in keyof T]: Wrap<T[K]> };
type DeepBox<T> = { a: Boxed<T>; b: Boxed<T>; c: Boxed<T> };
type Model = { x: string; y: number; z: boolean };

const ok1: DeepBox<Model> = {
	a: { x: { kind: "s", v: "hi" }, y: { kind: "n", v: 1 }, z: { kind: "o", v: true } },
	b: { x: { kind: "s", v: "ok" }, y: { kind: "n", v: 2 }, z: { kind: "o", v: false } },
	c: { x: { kind: "s", v: "go" }, y: { kind: "n", v: 3 }, z: { kind: "o", v: true } },
};
const bad1: DeepBox<Model> = {
	a: { x: { kind: "s", v: "hi" }, y: { kind: "n", v: 1 }, z: { kind: "o", v: true } },
	b: { x: { kind: "s", v: 123 }, y: { kind: "n", v: 2 }, z: { kind: "o", v: false } },
	c: { x: { kind: "s", v: "go" }, y: { kind: "n", v: 3 }, z: { kind: "o", v: true } },
};
'
	res_st := b1_check_files([B1File{
		name: '/b1_shadow.ts'
		src:  src
	}], b1_default_opts(), .single_threaded, 1)
	res_fast := b1_check_files([B1File{
		name: '/b1_shadow.ts'
		src:  src
	}], b1_default_opts(), .fast, 4)
	assert b1_diag_codes(res_st) == [2322]
	assert b1_diag_codes(res_st) == b1_diag_codes(res_fast)
}

fn test_b1_recursive_depth_limit_ts2589_preserved() {
	src := '
export {};
type Loop<T> = Loop<{ next: T }>;
type Outer<T> = { inner: Loop<T> };
export const a: Loop<number> = null as any;
export const b: Outer<string> = { inner: null as any };
'
	res_st := b1_check_files([B1File{
		name: '/b1_ts2589.ts'
		src:  src
	}], b1_default_opts(), .single_threaded, 1)
	res_fast := b1_check_files([B1File{
		name: '/b1_ts2589.ts'
		src:  src
	}], b1_default_opts(), .fast, 2)
	assert b1_diag_codes(res_st).any(it == 2589)
	assert b1_diag_codes(res_st) == b1_diag_codes(res_fast)
}

fn test_b1_concrete_and_recursive_alias_instantiation() {
	src := '
export {};
type Pair<A, B> = { a: A; b: B };
type ConcreteRec<T> = T extends number ? ConcreteRec<string> : boolean;
type Holder<T> = { p: Pair<string, number>; r: ConcreteRec<T> };

const ok1: Holder<number> = { p: { a: "x", b: 1 }, r: true };
const bad1: Holder<number> = { p: { a: "x", b: 1 }, r: 42 };
const bad2: Holder<string> = { p: { a: 1, b: 1 }, r: false };
'
	res_st := b1_check_files([B1File{
		name: '/b1_alias.ts'
		src:  src
	}], b1_default_opts(), .single_threaded, 1)
	res_fast := b1_check_files([B1File{
		name: '/b1_alias.ts'
		src:  src
	}], b1_default_opts(), .fast, 2)
	assert b1_diag_codes(res_st) == [2322, 2322]
	assert b1_diag_codes(res_st) == b1_diag_codes(res_fast)
}

fn test_b1_keyof_memo_union_intersection_and_mapped_as() {
	src := '
export {};
type A = { id: number; name: string; shared: boolean };
type B = { id: number; age: number; shared: boolean };
type UKeys = keyof (A | B);
type IKeys = keyof (A & B);
type Remap1<T> = { [K in keyof T as K extends string ? `p_\${K}` : never]: T[K] };
type Remap2<T> = { [K in keyof T as K extends string ? `q_\${K}` : never]: T[K] };
type R1Keys = keyof Remap1<A>;
type R2Keys = keyof Remap2<A>;

const uOk1: UKeys = "id";
const uOk2: UKeys = "shared";
const uBad: UKeys = "name";

const iOk1: IKeys = "name";
const iOk2: IKeys = "age";
const iBad: IKeys = "missing";

const r1Ok: R1Keys = "p_name";
const r1Bad: R1Keys = "q_name";
const r2Ok: R2Keys = "q_id";
const r2Bad: R2Keys = "p_id";

// Repeat lookups to exercise memo hits.
const uOk3: UKeys = "id";
const iOk3: IKeys = "age";
const r1Ok2: R1Keys = "p_id";
const r2Ok2: R2Keys = "q_shared";
'
	res_st := b1_check_files([B1File{
		name: '/b1_keyof.ts'
		src:  src
	}], b1_default_opts(), .single_threaded, 1)
	res_fast := b1_check_files([B1File{
		name: '/b1_keyof.ts'
		src:  src
	}], b1_default_opts(), .fast, 2)
	assert b1_diag_codes(res_st) == [2322, 2322, 2322, 2322]
	assert b1_diag_codes(res_st) == b1_diag_codes(res_fast)
}

fn test_b1_long_compare_union_parity() {
	src := '
export {};
type Row<T> = { a: T; b: [T, T]; c: { d: T; e: T } };
type BigU =
	| Row<1> | Row<2> | Row<3> | Row<4> | Row<5> | Row<6>
	| Row<7> | Row<8> | Row<9> | Row<10> | Row<11> | Row<12>;
const ok: BigU = { a: 7, b: [7, 7], c: { d: 7, e: 7 } };
const bad: BigU = { a: 7, b: [7, 8], c: { d: 7, e: 7 } };
'
	res_st := b1_check_files([B1File{
		name: '/b1_longcmp.ts'
		src:  src
	}], b1_default_opts(), .single_threaded, 1)
	res_fast := b1_check_files([B1File{
		name: '/b1_longcmp.ts'
		src:  src
	}], b1_default_opts(), .fast, 2)
	assert b1_diag_codes(res_st) == [2322]
	assert b1_diag_codes(res_st) == b1_diag_codes(res_fast)
}
