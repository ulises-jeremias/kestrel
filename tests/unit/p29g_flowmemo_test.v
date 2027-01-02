module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P29gFileSpec {
	name string
	src  string
}

struct P29gDiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn p29g_strict_opts() tsmod.CompilerOptions {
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

fn p29g_prelude() string {
	return '
interface String { length: number; toUpperCase(): string; }
interface Number { toFixed(d?: number): string; }
interface Boolean {}
interface Object {}
interface Error {}
interface Array<T> { length: number; push(v: T): number; [n: number]: T; }
interface Function {}
interface IArguments {}
'
}

fn p29g_check_files(files []P29gFileSpec, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := p29g_strict_opts()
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

fn p29g_sigs(res checker.CheckResult) []P29gDiagSig {
	mut out := []P29gDiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P29gDiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn p29g_assert_parity(files []P29gFileSpec) checker.CheckResult {
	res_st := p29g_check_files(files, .single_threaded, 1)
	res_fast := p29g_check_files(files, .fast, 4)
	st_sigs := p29g_sigs(res_st)
	fast_sigs := p29g_sigs(res_fast)
	assert st_sigs == fast_sigs, 'ST vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn test_p29g_flow_memo_layout() {
	assert checker.flow_memo_layout_ok_for_test()
}

fn test_p29g_assign_call_memo_and_never_bit() {
	src := p29g_prelude() + '
declare function assertStr(v: unknown): asserts v is string;
declare function noop(v: unknown): void;
declare function takeStr(s: string): void;
declare function takeNum(n: number): void;

function f(x: string | number | null, cond: boolean) {
	assertStr(x);
	noop(x);
	takeStr(x);
	takeStr(x);
	takeNum(x); // TS2345: narrowed to string across repeated calls
	let y: string | number = 1;
	noop(y);
	takeNum(y);
	takeStr(y); // TS2345: assigned number
	y = "ok";
	noop(y);
	takeStr(y);
	takeNum(y); // TS2345: reassigned string
	if (cond) {
		y = 42;
		takeNum(y);
	}
	takeNum(y); // TS2345: joined string | number
}

function g(a: string | number) {
	if (typeof a === "string") {
		assertStr(a);
		takeStr(a);
	}
	let z: number | undefined;
	z ??= 10;
	takeNum(z);
	let w = 0;
	w ||= 5;
	takeNum(w);
}

function evolving() {
	let e;
	e = 1;
	takeNum(e);
	e = "now-str";
	takeStr(e);
	takeNum(e); // TS2345
}
'
	res := p29g_assert_parity([P29gFileSpec{
		name: 'assign_call.ts'
		src:  src
	}])
	mut c2345 := 0
	for d in res.diagnostics {
		if d.code == 2345 {
			c2345++
		}
	}
	assert c2345 == 5, 'expected 5 TS2345 diagnostics, got ${c2345}: ${res.diagnostics}'
}

fn test_p29g_destructured_sibling_narrowing_sound() {
	// Guards against memoizing flow_assignment across destructured siblings
	// (matches sentry eventContext.tsx & router.tsx regression caught during bisect).
	src := p29g_prelude() + '
type Res =
	| { isPending: true; isError: false; data: undefined }
	| { isPending: false; isError: true; data: undefined }
	| { isPending: false; isError: false; data: { type: "a"; n: number } | { type: "b"; s: string } };

declare function useRes(): Res;
declare function takeEvent(d: { type: "a"; n: number } | { type: "b"; s: string }): void;
declare function log(x: unknown): void;

function render() {
	const { isPending, isError, data } = useRes();
	log(data);
	if (isPending || isError) {
		return 0;
	}
	if (data.type === "a") {
		return data.n;
	}
	takeEvent(data);
	return data.s.length;
}

type Route = { component?: () => number; flag: boolean };
declare function takeFn(f: () => number): number;

function mkRoute(tree: Route, flag: boolean) {
	const { component } = tree;
	const hasComponent = !!component;
	const arr: number[] = [];
	if (flag) {
		arr.push(hasComponent ? takeFn(component) : 0);
	}
	return arr;
}
'
	res := p29g_assert_parity([P29gFileSpec{
		name: 'destr.ts'
		src:  src
	}])
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_p29g_loops_closures_and_cross_file_isolation() {
	file_a := p29g_prelude() + '
export function loopAndClosure(xs: number[], start: string | null) {
	let acc: string | number = "init";
	for (let i = 0; i < xs.length; i++) {
		if (xs[i] > 0) {
			acc = xs[i];
		}
		const snap = acc;
		void snap;
	}
	const s: string = acc; // TS2322: loop join widens back to string | number
	void s;
	let cap: string | null = start;
	const fn1 = () => (cap ? cap.length : 0);
	cap = "fixed";
	const len1: number = cap.length;
	void fn1;
	void len1;
}
'
	file_b := p29g_prelude() + '
export function sameShapeOtherFile(xs: number[]) {
	let acc: string | number = "ok";
	for (let i = 0; i < xs.length; i++) {
		void acc;
	}
	const ok: string = acc; // stays string in file_b (no cross-file memo leak from file_a)
	void ok;
}
'
	res := p29g_assert_parity([
		P29gFileSpec{
			name: 'a.ts'
			src:  file_a
		},
		P29gFileSpec{
			name: 'b.ts'
			src:  file_b
		},
	])
	assert res.diagnostics.len == 1 && res.diagnostics[0].file_name == 'a.ts'
		&& res.diagnostics[0].code == 2322, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_p29g_many_vars_eviction_and_tag_stress() {
	mut lines := []string{}
	lines << p29g_prelude()
	lines << 'declare function takeStr(s: string): void;'
	lines << 'declare function takeNum(n: number): void;'
	lines << 'declare function touch(x: unknown): void;'
	lines << 'function stress(flag: boolean) {'
	for i in 0 .. 120 {
		lines << '  let v${i}: string | number = flag ? "a" : 1;'
		lines << '  if (typeof v${i} === "string") {'
		lines << '    touch(v${i});'
		lines << '    takeStr(v${i});'
		lines << '    takeStr(v${i});'
		lines << '  } else {'
		lines << '    touch(v${i});'
		lines << '    takeNum(v${i});'
		lines << '    takeNum(v${i});'
		lines << '  }'
		lines << '  v${i} = ${i};'
		lines << '  touch(v${i});'
		lines << '  takeNum(v${i});'
	}
	lines << '}'
	res := p29g_assert_parity([P29gFileSpec{
		name: 'stress.ts'
		src:  lines.join('\n')
	}])
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
