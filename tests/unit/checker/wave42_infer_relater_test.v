module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w42_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w42_large_arg_list_and_generic_inference_cleanup() {
	src := '
function sumMany<T>(
	a01: T, a02: T, a03: T, a04: T, a05: T, a06: T, a07: T, a08: T, a09: T, a10: T,
	a11: T, a12: T, a13: T, a14: T, a15: T, a16: T, a17: T, a18: T, a19: (x: T) => T, a20: number
): T {
	return a19(a01);
}

const ok: number = sumMany(
	1, 2, 3, 4, 5, 6, 7, 8, 9, 10,
	11, 12, 13, 14, 15, 16, 17, 18, (n) => n + 1, 20
);

const badArg: number = sumMany(
	1, 2, 3, 4, 5, 6, 7, 8, 9, 10,
	11, 12, 13, 14, 15, 16, 17, 18, (n) => n + 1, "bad"
);

function explicitBound<T extends string = "ok">(v: T): T {
	return v;
}
const expOk: "ok" = explicitBound<"ok">("ok");
const expDef: "ok" = explicitBound("ok");
const expBad: number = explicitBound<number>(1);
'
	res := w42_check_files({
		'large_args.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len >= 2, 'expected diagnostics for badArg and expBad, got ${res.diagnostics.map(it.message)}'
	mut saw_2344 := false
	mut saw_2345 := false
	for d in res.diagnostics {
		if d.code == 2344 {
			saw_2344 = true
		}
		if d.code == 2345 {
			saw_2345 = true
		}
	}
	assert saw_2344, 'expected TS2344 on explicit type arg constraint violation, got ${res.diagnostics.map(it.code)}'
	assert saw_2345, 'expected TS2345 on >16 arg generic mismatch, got ${res.diagnostics.map(it.code)}'
}

fn test_w42_union_candidates_and_definitely_unrelated_cache() {
	src := '
interface OptA<T> { kind: "a"; value: T; }
interface OptB<U> { kind: "b"; count: U; }
interface OptC<V> { kind: "c"; flag: V; }

function unwrapBranch<T>(arg: OptA<T> | OptB<T> | OptC<T>): T {
	if (arg.kind === "a") return arg.value;
	if (arg.kind === "b") return arg.count;
	return arg.flag;
}

function pairTuple<T extends [string, number]>(x: T): T {
	return x;
}

const b1: string = unwrapBranch({ kind: "a", value: "hi" });
const b2: number = unwrapBranch({ kind: "b", count: 42 });
const b3: boolean = unwrapBranch({ kind: "c", flag: true });
const b4: string = unwrapBranch({ kind: "a", value: "again" });
const pt: [string, number] = pairTuple(["k", 1]);

function multiUnion<T>(a: T | string, b: Array<T> | ReadonlyArray<T>): T {
	return b[0];
}
const mu: number = multiUnion(123, [4, 5]);
'
	files := {
		'unions.ts': src
	}
	res_s := w42_check_files(files, .single_threaded, 1)
	assert res_s.diagnostics.len == 0, 'expected 0 diags single, got ${res_s.diagnostics.map(it.message)}'
	res_p := w42_check_files(files, .parallel, 2)
	assert res_p.diagnostics.len == 0, 'expected 0 diags parallel, got ${res_p.diagnostics.map(it.message)}'
}

fn test_w42_dts_and_ts_sig_reuse_and_relater_helpers() {
	dts_src := '
interface DtsBox<T> {
	val: T;
	map<R>(fn: (x: T) => R): DtsBox<R>;
}
declare function mkDtsBox<T>(v: T): DtsBox<T>;
'
	ts_mod := '
export class TsService<T> {
	constructor(private v: T) {}
	get(): T { return this.v; }
	map<R>(fn: (x: T) => R): R { return fn(this.v); }
}
export function helperFn<T>(a: T): T { return a; }
'
	mut files := {
		'api.d.ts': dts_src
		'svc.ts':   ts_mod
	}
	for wi in 0 .. 4 {
		files['use_${wi}.ts'] = '
import { TsService, helperFn } from "./svc";
const svc = new TsService<number>(${wi});
const n: number = svc.get();
const s: string = svc.map((x) => String(x));
const h: boolean = helperFn(true);
const d: string = mkDtsBox(${wi}).map((x) => String(x)).val;
type BigUnion =
	| { p: number; m01: number }
	| { p: number; m02: number }
	| { p: number; m03: number }
	| { p: number; m04: number }
	| { p: number; m05: number }
	| { p: number; m06: number }
	| { p: number; m07: number }
	| { p: number; m08: number }
	| { p: number; m09: number };
declare const bu: BigUnion;
const bp: number = bu.p;
interface DiscA { tag: "a"; x: number; }
interface DiscB { tag: "b"; y: string; }
type Disc = DiscA | DiscB;
declare const rawBool: boolean;
const splitObj: Disc = rawBool ? { tag: "a", x: 1 } : { tag: "b", y: "z" };
export { n, s, h, d, bp, splitObj };
'
	}
	res_s := w42_check_files(files, .single_threaded, 1)
	assert res_s.diagnostics.len == 0, 'expected 0 diags single, got ${res_s.diagnostics.map(it.message)}'
	res_p := w42_check_files(files, .parallel, 4)
	assert res_p.diagnostics.len == 0, 'expected 0 diags parallel, got ${res_p.diagnostics.map(it.message)}'
	res_f := w42_check_files(files, .fast, 4)
	assert res_f.diagnostics.len == 0, 'expected 0 diags fast, got ${res_f.diagnostics.map(it.message)}'
}
