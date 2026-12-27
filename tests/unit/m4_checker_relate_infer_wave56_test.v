module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w56_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w56_pooled_inference_add_candidate_and_contra_dedup() {
	src := '
declare function pick<T>(a: T, b: T, fallback?: NoInfer<T>): T;
declare function handle<A, B>(
	box: { readonly get: () => A; readonly accept: (v: A) => void },
	pair: [A, B]
): [A, B];

export function testPooledCalls() {
	const p1 = pick(1, 1, 2);
	const p2 = pick("x", "x");
	const p3 = pick(true, false);
	const h1 = handle({ get: (): number => 42, accept: (_v: number) => {} }, [1, "a"]);
	const h2 = handle({ get: (): string => "hi", accept: (_v: string) => {} }, ["b", 2]);
	const n: number = p1;
	const s: string = p2;
	const b: boolean = p3;
	const hn: number = h1[0];
	const hs: string = h2[0];
	void [n, s, b, hn, hs];
}
'
	r1 := w56_check_files({
		'w56_pool.ts': src
	}, .single_threaded, 1)
	assert r1.diagnostics.len == 0, 'expected 0 errors, got ${r1.diagnostics.len}: ${r1.diagnostics}'
	r2 := w56_check_files({
		'w56_pool.ts': src
	}, .fast, 2)
	assert r2.diagnostics.len == 0, 'expected 0 errors in fast mode, got ${r2.diagnostics.len}: ${r2.diagnostics}'
}

fn test_w56_fresh_literal_union_and_70_member_union() {
	mut members := []string{}
	mut iface_defs := []string{}
	for i in 0 .. 70 {
		iface_defs << 'interface Member${i} { kind: "m${i}"; val: number; }'
		members << 'Member${i}'
	}
	src := iface_defs.join('\n') + '\n' + 'type BigUnion = ' + members.join(' | ') + ';\n' + '
export function testBigUnion(u: BigUnion): BigUnion {
	const ok1: BigUnion = { kind: "m68", val: 10 };
	const ok2: BigUnion = u;
	const bad1: BigUnion = { kind: "nope", val: 10 };
	void [ok1, ok2, bad1];
	return ok1;
}
'
	res := w56_check_files({
		'w56_union.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len == 1, 'expected 1 error (bad1), got ${res.diagnostics.len}: ${res.diagnostics}'
}

fn test_w56_intersection_weak_excess_and_required_fast_skip() {
	src := '
interface ReqA { a: string; }
interface ReqB { b: number; }
interface OptA { a?: string; }
interface OptB { b?: number; }

export function testIntersections(nonFresh: { a: string; b: number; extra: boolean }) {
	const okRequired: ReqA & ReqB = nonFresh;
	const okFresh: ReqA & ReqB = { a: "ok", b: 1 };
	const badExcess: ReqA & ReqB = { a: "ok", b: 1, c: 2 };
	const badWeak: OptA & OptB = { c: 3 };
	const okWeak: OptA & OptB = { a: "x" };
	void [okRequired, okFresh, badExcess, badWeak, okWeak];
}
'
	res := w56_check_files({
		'w56_inter.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len == 2, 'expected 2 errors (badExcess + badWeak), got ${res.diagnostics.len}: ${res.diagnostics}'
	codes := res.diagnostics.map(it.code)
	assert 2353 in codes, 'expected TS2353 in ${codes}'
	assert 2559 in codes, 'expected TS2559 in ${codes}'
}

fn test_w56_deeply_nested_identity_recursion() {
	src := '
interface NestedA<T> {
	value: T;
	next?: NestedB<NestedA<T>>;
}
interface NestedB<T> {
	item: T;
	prev?: NestedA<NestedB<T>>;
}

export function testNested(a1: NestedA<string>, a2: NestedA<number>) {
	const ok: NestedA<string | number> = a1;
	const bad: NestedA<string> = a2;
	void [ok, bad];
}
'
	res := w56_check_files({
		'w56_nested.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len == 1, 'expected 1 error (bad), got ${res.diagnostics.len}: ${res.diagnostics}'
}
