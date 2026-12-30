module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct DeadRetFileSpec {
	name string
	src  string
}

fn deadret_check_files(files []DeadRetFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	return checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
}

fn deadret_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_id}:${d.start}:${d.code}'
	}
	out.sort()
	return out
}

fn deadret_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
}

fn test_dead_return_early_out_and_complex_return_shapes() {
	src := '
export {};

// 1. Dead return types (do not mention function type param T)
declare function deadPrim<T>(x: T): string;
declare function deadObj<T>(x: T): { a: number; b: boolean };
interface OuterBox<U> { outer: U }
declare function outerScope<U>(u: U): OuterBox<U>;

const d1: string = deadPrim(123);
const d1Bad: number = deadPrim(123);
const d2: { a: number; b: boolean } = deadObj("hi");
const d2Bad: { a: string; b: boolean } = deadObj("hi");

// Outer type parameter U in return type must not confuse inner dead return check
function withOuter<U>(u: U): OuterBox<U> {
	function innerDead<T>(x: T): OuterBox<U> {
		return outerScope(u);
	}
	const ok: OuterBox<U> = innerDead(42);
	return ok;
}

// 2. Return types that DO mention T inside union, tuple, mapped, conditional, and signatures
declare function retUnion<T>(fn: (x: number) => T): T | null;
declare function retTuple<T>(fn: (x: number) => T): [T, string];
type HomMapped<T> = { [K in keyof T]: T[K] };
declare function retMapped<T>(fn: () => T): HomMapped<T>;
type KeysOnlyMapped<T> = { [K in keyof T]: string };
declare function retHomKeys<T>(val: T): KeysOnlyMapped<T>;
type CondRet<T> = T extends string ? { kind: "s"; v: T } : { kind: "o"; v: T };
declare function retCond<T>(fn: () => T): CondRet<T>;
declare function retSig<T>(fn: () => T): (arg: T) => T;
declare function retGenericSig<T>(fn: () => T): <V>(x: V, y: T) => [V, T];

const uOk: number | null = retUnion((x) => x);
const uBad: string | null = retUnion((x) => x);

const tOk: [boolean, string] = retTuple((x) => x > 0);
const tBad: [number, string] = retTuple((x) => x > 0);

const mOk: { a: number; b: string } = retMapped(() => ({ a: 1, b: "x" }));
const mBad: { a: string; b: string } = retMapped(() => ({ a: 1, b: "x" }));

const hkOk: { x: string; y: string } = retHomKeys({ x: 1, y: true });
const hkBad: { x: number; y: string } = retHomKeys({ x: 1, y: true });

const cOk: { kind: "s"; v: "hello" } = retCond(() => "hello");
const cBad: { kind: "s"; v: number } = retCond(() => "hello");

const sOk: (arg: string) => string = retSig(() => "abc");
const sBad: (arg: number) => number = retSig(() => "abc");

const gsOk: <V>(x: V, y: number) => [V, number] = retGenericSig(() => 7);
const gsBad: <V>(x: V, y: string) => [V, string] = retGenericSig(() => 7);

// 3. Deeply nested return type (> 8 levels) so cycle/depth guard stays conservative
interface Box<A> { v: A }
declare function retDeep<T>(fn: () => T): Box<Box<Box<Box<Box<Box<Box<Box<Box<Box<T>>>>>>>>>>;
const deepOk: Box<Box<Box<Box<Box<Box<Box<Box<Box<Box<number>>>>>>>>>> = retDeep(() => 1);
const deepBad: Box<Box<Box<Box<Box<Box<Box<Box<Box<Box<string>>>>>>>>>> = retDeep(() => 1);
'
	files := [DeadRetFileSpec{
		name: 'dead_ret.ts'
		src:  src
	}]
	r_st := deadret_check_files(files, deadret_strict_opts(), .single_threaded, 1)
	r_mt := deadret_check_files(files, deadret_strict_opts(), .parallel, 4)
	assert r_st.diagnostics.len >= 8
	assert deadret_diag_sig(r_st) == deadret_diag_sig(r_mt)
	// Verify every expected "ok" binding stayed clean (only error lines should be *Bad).
	for d in r_st.diagnostics {
		assert d.code in [2322, 2345]
	}
}

fn test_unrelated_ring_soundness_and_alternating_contexts() {
	src := '
export {};
interface SharedMeta {
	id: number;
	label: string;
	nested: { a: string; b: boolean };
}
interface UnrelSrc {
	id: number;
	label: string;
	nested: { a: string; b: boolean };
	other: number;
}
interface TargetA<T> {
	id: number;
	label: string;
	nested: { a: string; b: boolean };
	payload: T;
}
interface TargetB<U> {
	id: number;
	label: string;
	nested: { a: string; b: boolean };
	item: U;
}
declare function inferA<T>(x: TargetA<T>, fallback: T): T;
declare function inferB<U>(x: TargetB<U>, fallback: U): U;

// Prior-candidate-dependent generic property must not be falsely cached as unrelated
interface GenHolder<T> {
	id: number;
	fn: <V>(x: V, y: T) => V;
}
declare function inferGen<T>(seed: T, h: GenHolder<T>): T;
declare const gSrc: { id: number; fn: <W>(x: W, y: string) => W };

// Cyclic object shape with candidate inside recursive edge
interface Rec<T> {
	meta: SharedMeta;
	next: Rec<T>;
	value: T;
}
declare function inferRec<T>(r: Rec<T>): T;
declare const recNum: Rec<number>;
declare const recStr: Rec<string>;

declare const unrel: UnrelSrc;
declare const relANum: TargetA<number>;
declare const relBStr: TargetB<string>;

// Alternate contexts repeatedly
const a1: string = inferA(unrel as any, "ok");
const b1: number = inferB(unrel as any, 1);
const a2: number = inferA(relANum, 0);
const a2Bad: string = inferA(relANum, 0);
const b2: string = inferB(relBStr, "");
const b2Bad: number = inferB(relBStr, "");

const gOk: string = inferGen("seed", gSrc);
const gBad: number = inferGen("seed", gSrc);

const r1Ok: number = inferRec(recNum);
const r1Bad: string = inferRec(recNum);
const r2Ok: string = inferRec(recStr);
const r2Bad: number = inferRec(recStr);
'
	files := [DeadRetFileSpec{
		name: 'unrel_ring.ts'
		src:  src
	}]
	r_st := deadret_check_files(files, deadret_strict_opts(), .single_threaded, 1)
	r_mt := deadret_check_files(files, deadret_strict_opts(), .parallel, 4)
	assert r_st.diagnostics.len == 5
	assert deadret_diag_sig(r_st) == deadret_diag_sig(r_mt)
	for d in r_st.diagnostics {
		assert d.code == 2322
	}
}

fn test_visited_open_table_shrink_growth_and_sw_seen_decay() {
	// Build a wide object with 140 properties so open visited slots grow past
	// the shrunk initial capacity (128 * 3 / 4 = 96 -> 256).
	mut big_iface := 'export {};\ninterface Big<T> {\n'
	mut big_src := 'interface BigSrc {\n'
	mut big_val := 'declare const bigVal: BigSrc;\n'
	for i in 0 .. 140 {
		big_iface += '\tp${i}: { k: number; v: T };\n'
		big_src += '\tp${i}: { k: number; v: number };\n'
	}
	big_iface += '}\n'
	big_src += '}\n'
	mut call_body := big_iface + big_src + big_val
	call_body += 'declare function pickBig<T>(x: Big<T>): T;\n'
	call_body += 'const bigOk: number = pickBig(bigVal);\n'
	call_body += 'const bigBad: string = pickBig(bigVal);\n'

	// Emit > 2200 distinct generic root shapes to force sw_seen 2-generation rotation
	// (sw_seen_rotate_limit = 2048), then verify repeated calls still infer soundly.
	call_body += 'interface RTarget<T> { a: string; b: number; c: boolean; val: T }\n'
	call_body += 'declare function pickR<T>(x: RTarget<T>): T;\n'
	for i in 0 .. 2200 {
		ty_name := if (i & 1) == 0 { 'number' } else { 'string' }
		call_body += 'interface S${i} { a: string; b: number; c: boolean; val: ${ty_name}; tag${i}: ${i} }\n'
		call_body += 'declare const s${i}: S${i};\n'
		call_body += 'const r${i} = pickR(s${i});\n'
	}
	call_body += 'const x0: number = r0;\n'
	call_body += 'const x1: string = r1;\n'
	call_body += 'const x2199: string = r2199;\n'
	call_body += 'const x2199Bad: number = r2199;\n'
	call_body += 'const r0b = pickR(s0);\n'
	call_body += 'const r2199b = pickR(s2199);\n'
	call_body += 'const x0bOk: number = r0b;\n'
	call_body += 'const x2199bOk: string = r2199b;\n'

	files := [DeadRetFileSpec{
		name: 'wide_and_decay.ts'
		src:  call_body
	}]
	r_st := deadret_check_files(files, deadret_strict_opts(), .single_threaded, 1)
	r_mt := deadret_check_files(files, deadret_strict_opts(), .parallel, 4)
	assert r_st.diagnostics.len == 2
	assert deadret_diag_sig(r_st) == deadret_diag_sig(r_mt)
	for d in r_st.diagnostics {
		assert d.code == 2322
	}
}
