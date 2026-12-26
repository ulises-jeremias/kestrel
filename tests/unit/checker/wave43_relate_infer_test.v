module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w43_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf_ptrs := []&ast.SourceFileData{}
	mut bf_ptrs := []&binder.BoundFile{}
	mut fid_idx := u32(1)
	for name, src in files {
		kind := if name.ends_with('.tsx') { ast.ScriptKind.tsx } else { ast.ScriptKind.ts }
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, kind, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid_idx)
		fid_idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sf_ptrs << sf_ptr
		bf_ptrs << bf_ptr
	}
	mut env := checker.build_program_env(sf_ptrs, bf_ptrs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bf_ptrs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sf_ptrs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w43_infer_memo_repeated_deep_walks_and_blind_walks() {
	src := '
interface DeepTree<T> {
	a: { p1: number; p2: string; p3: { q1: boolean; q2: { r1: number[]; r2: T } } };
	b: { s1: string; s2: { t1: boolean; t2: { u1: number; u2: T[] } } };
	c: { v1: number; v2: string; v3: boolean; v4: number[]; v5: { w1: string; w2: number } };
}
interface ConcreteTree {
	a: { p1: number; p2: string; p3: { q1: boolean; q2: { r1: number[]; r2: "leaf" } } };
	b: { s1: string; s2: { t1: boolean; t2: { u1: number; u2: "leaf"[] } } };
	c: { v1: number; v2: string; v3: boolean; v4: number[]; v5: { w1: string; w2: number } };
}
interface UnrelatedDeepTree {
	a: { p1: number; p2: string; p3: { q1: boolean; q2: { r1: number[]; r2: boolean } } };
	b: { s1: string; s2: { t1: boolean; t2: { u1: number; u2: boolean[] } } };
	c: { v1: number; v2: string; v3: boolean; v4: number[]; v5: { w1: string; w2: number } };
}
interface BlindTarget<T> {
	m01: { x: number; y: { z: string; w: { a: number; b: boolean; c: { d: string; e: number } } } };
	m02: { x: number; y: { z: string; w: { a: number; b: boolean; c: { d: string; e: number } } } };
	m03: T;
}
function inferDeep<T>(t: DeepTree<T>): T { return t.a.p3.q2.r2; }
function inferOther<U, V>(a: DeepTree<U>, b: DeepTree<V>): [U, V] { return [a.a.p3.q2.r2, b.a.p3.q2.r2]; }
function inferBlind<T>(x: BlindTarget<T>): T { return x.m03; }

declare const ct: ConcreteTree;
declare const uct: UnrelatedDeepTree;
declare const bt: {
	m01: { x: number; y: { z: string; w: { a: number; b: boolean; c: { d: string; e: number } } } };
	m02: { x: number; y: { z: string; w: { a: number; b: boolean; c: { d: string; e: number } } } };
	m03: 42;
};

const r1: "leaf" = inferDeep(ct);
const r2: "leaf" = inferDeep(ct);
const r3: "leaf" = inferDeep(ct);
const r4: [boolean, "leaf"] = inferOther(uct, ct);
const r5: "leaf" = inferDeep(ct);
const b1: 42 = inferBlind(bt);
const b2: 42 = inferBlind(bt);
const bad: number = inferDeep(ct);
'
	files := {
		'memo.ts': src
	}
	res_s := w43_check_files(files, .single_threaded, 1)
	assert res_s.diagnostics.len == 1 && res_s.diagnostics[0].code == 2322, 'expected 1 TS2322, got ${res_s.diagnostics.map(it.code)}'
	res_p := w43_check_files(files, .parallel, 2)
	assert res_p.diagnostics.len == 1 && res_p.diagnostics[0].code == 2322, 'expected 1 TS2322 parallel, got ${res_p.diagnostics.map(it.code)}'
}

fn test_w43_relate_types_fast_paths_deep_nesting_and_structured_props() {
	src := '
interface PlainA {
	a: number; b: string; c: boolean; d: number; e: string;
	f: boolean; g: number; h: string; i: boolean; j: number;
}
interface PlainB {
	a: number; b: string; c: boolean; d: number; e: string;
	f: boolean; g: number; h: string; i: boolean; j: number;
}
interface PlainReordered {
	j: number; a: number; e: string; c: boolean; b: string;
	i: boolean; d: number; f: boolean; h: string; g: number;
}
interface PlainMissing {
	a: number; b: string; c: boolean; missingReq: string;
}

declare const pa: PlainA;
const pb: PlainB = pa;
const pr: PlainReordered = pa;
const pm: PlainMissing = pa;

const uOk: unknown = pa;
const aOk: any = pa;
const strBad: string = pa;
const undefBad: PlainA = undefined;

interface RecBox<T> { value: T; next?: RecBox<RecBox<T>>; }
declare const db1: RecBox<number>;
declare const db2: RecBox<string>;
const dbCheck: RecBox<string> = db1;
const dbSelf: RecBox<number> = db1;
const db2Ok: RecBox<string> = db2;
'
	files := {
		'rel.ts': src
	}
	res_s := w43_check_files(files, .single_threaded, 1)
	assert res_s.diagnostics.len == 4, 'expected 4 errors (PlainMissing/strBad/undefBad/dbCheck), got ${res_s.diagnostics.map(it.message)}'
	res_f := w43_check_files(files, .fast, 2)
	assert res_f.diagnostics.len == 4, 'expected 4 errors fast, got ${res_f.diagnostics.map(it.message)}'
}

fn test_w43_resolve_call_ex_union_and_overload_failures() {
	src := '
declare function ov(a: string): number;
declare function ov(a: number): string;
declare function ov(a: boolean, b: boolean): boolean;

const ok1: number = ov("x");
const ok2: string = ov(1);
const badOv = ov({ bad: 1 });

declare const fnUnion: ((x: string) => number) | ((x: string) => boolean);
const uRet: number | boolean = fnUnion("hello");

declare const notFn: { x: number };
const errNotFn = notFn();
'
	res := w43_check_files({
		'calls.ts': src
	}, .single_threaded, 1)
	mut saw_2769 := false
	mut saw_2349 := false
	for d in res.diagnostics {
		if d.code == 2769 {
			saw_2769 = true
		}
		if d.code == 2349 {
			saw_2349 = true
		}
	}
	assert saw_2769, 'expected TS2769 on overload failure, got ${res.diagnostics.map(it.code)}'
	assert saw_2349, 'expected TS2349 on non-callable, got ${res.diagnostics.map(it.code)}'
}
