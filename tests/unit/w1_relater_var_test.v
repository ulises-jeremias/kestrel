module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w1_check_files(files map[string]string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut idx := u32(1)
	for name, src in files {
		sk := ast.script_kind_from_file_name(name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      '/proj/${name}'
		}, src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx)
		idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	return res
}

fn w1_strict_opts() tsmod.CompilerOptions {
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

fn test_w1_shared_false_roundtrip_and_guard() {
	mut rc := checker.new_relation_cache_sized(true, 1024)
	rc.init_l1(64)
	defer {
		rc.free_l1()
		rc.free()
	}
	s_shared := mem.TypeId(101)
	t_shared := mem.TypeId(202)
	s_local := mem.TypeId(303)
	t_local := mem.TypeId(404)
	s_true := mem.TypeId(505)
	t_true := mem.TypeId(606)

	// Shared clean .false_ must persist into shared_map (val=0 stored as 1).
	rc.set_cond(s_shared, t_shared, .false_, true)
	assert rc.get_l1_only(s_shared, t_shared) == .false_
	assert rc.get_shared_only(s_shared, t_shared) == .false_
	assert rc.get(s_shared, t_shared) == .false_

	// Non-shared .false_ stays in L1 only and must not leak to shared_map.
	rc.set_cond(s_local, t_local, .false_, false)
	assert rc.get_l1_only(s_local, t_local) == .false_
	assert rc.get_shared_only(s_local, t_local) == .unknown

	// Shared .true_ continues to persist alongside .false_.
	rc.set_cond(s_true, t_true, .true_, true)
	assert rc.get_shared_only(s_true, t_true) == .true_
}

fn test_w1_shared_false_error_elaboration_and_pure_l1_kinds() {
	src := '
interface A { a: number; b: string; }
interface B { a: string; b: number; }
function takeA(x: A): void {}
function test(b: B): void {
	const ok1: boolean = b as any ? false : true;
	takeA(b);
	takeA(b);
}
const p1: number = "x";
const p2: string = 1;
const p3: boolean = 1;
const eq1: boolean = (1 as number) == (1 as number);
'
	res := w1_check_files({
		'a.ts': src
	}, w1_strict_opts(), .fast, 2)
	mut c2345 := 0
	mut c2322 := 0
	for d in res.diagnostics {
		if d.code == 2345 {
			c2345++
		} else if d.code == 2322 {
			c2322++
		}
	}
	assert c2345 == 2
	assert c2322 == 3
	_ = res
}

fn test_w1_shared_false_parallel_workers_preserve_errors() {
	files := {
		'shared.ts': '
export interface Src { x: number; y: string; nested: { k: boolean }; }
export interface Tgt { x: string; y: number; nested: { k: number }; }
export function expectTgt(v: Tgt): void {}
'
		'f1.ts':     '
import { Src, expectTgt } from "./shared";
export function run1(s: Src) {
	expectTgt(s);
}
'
		'f2.ts':     '
import { Src, expectTgt } from "./shared";
export function run2(s: Src) {
	expectTgt(s);
}
'
		'f3.ts':     '
import { Src, expectTgt } from "./shared";
export function run3(s: Src) {
	expectTgt(s);
}
'
	}
	res := w1_check_files(files, w1_strict_opts(), .fast, 2)
	mut c2345 := 0
	for d in res.diagnostics {
		if d.code == 2345 {
			c2345++
		}
	}
	assert c2345 == 3
}

fn test_w1_multi_tp_variance_independent_of_cyclic_tp() {
	src := '
interface SelfRef<T> {
	loop?: (cb: (x: SelfRef<T>) => void) => void;
}
interface Mixed<T, U, V> {
	cyc?: (a: SelfRef<T>, b: (c: SelfRef<T>) => void) => void;
	outVal: U;
	inFn: (v: V) => void;
}

type Sub = { a: number; b: string };
type Sup = { a: number };

declare const mSub: Mixed<string, Sub, Sup>;
const mCovOk: Mixed<string, Sup, Sup> = mSub;
const mContraOk: Mixed<string, Sub, Sub> = mSub;
const mCovBad: Mixed<string, Sub, Sup> = mCovOk;
const mContraBad: Mixed<string, Sub, Sup> = mContraOk;
'
	res := w1_check_files({
		'var.ts': src
	}, w1_strict_opts(), .single_threaded, 1)
	mut bad_codes := []u32{}
	for d in res.diagnostics {
		bad_codes << d.code
	}
	// Expect exactly 2 TS2322 errors: mCovBad and mContraBad.
	assert bad_codes.len == 2
	for c in bad_codes {
		assert c == 2322
	}
}

fn test_w1_oracle_28b_static_private_identifier_skip() {
	src := '
class A {
	static #foo: number = 1;
	static #bar: number = 2;
}
const willErrorSomeDay: typeof A = class {};
'
	res := w1_check_files({
		'priv.ts': src
	}, w1_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0
}

fn test_w1_oracle_32_fresh_obj_literal_all_incompat_props() {
	src := '
function foo(name: string, id: number): { id: string, name: number } {
	return { name, id };
}
function withOpt(a: number, b: boolean | undefined): { a: string; b?: boolean } {
	return { a, b };
}
'
	res := w1_check_files({
		'shorthand.ts': src
	}, w1_strict_opts(), .single_threaded, 1)
	mut c2322 := 0
	for d in res.diagnostics {
		if d.code == 2322 {
			c2322++
		}
	}
	// Expect 2 errors in foo (name & id) and only 1 error in withOpt (a; b?: boolean accepts boolean | undefined).
	assert c2322 == 3
}
