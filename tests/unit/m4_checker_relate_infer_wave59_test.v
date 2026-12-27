module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w59_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w59_cross_pool_infer_memo_and_single_sig_memo() {
	src := '
interface Effect<A, E, R> {
	readonly _A: () => A;
	readonly _E: () => E;
	readonly _R: () => R;
}

declare function flatMapEff<A, E, R, B, E2, R2>(
	eff: Effect<A, E, R>,
	fn: (a: A) => Effect<B, E2, R2>
): Effect<B, E | E2, R | R2>;

declare function otherGen<X, Y>(x: X, y: Y): [X, Y];
declare function makeEff<A, E = never, R = never>(a: A): Effect<A, E, R>;

export function runRepeated() {
	const e1 = makeEff<string, "err1", "svc1">("hi");
	const fnCb = (s: string) => makeEff<number, "err2", "svc2">(s.length);
	const r1 = flatMapEff(e1, fnCb);
	const o1 = otherGen(1, "a");
	const o2 = otherGen(true, 2);
	const o3 = otherGen("x", false);
	const o4 = otherGen([1], { k: 2 });
	const o5 = otherGen(null, undefined);
	const o6 = otherGen(10, 20);
	const o7 = otherGen("m", "n");
	const r2 = flatMapEff(e1, fnCb);
	const chk1: Effect<number, "err1" | "err2", "svc1" | "svc2"> = r1;
	const chk2: Effect<number, "err1" | "err2", "svc1" | "svc2"> = r2;
	const bad: Effect<string, "err1" | "err2", "svc1" | "svc2"> = r2;
	void [o1, o2, o3, o4, o5, o6, o7, chk1, chk2, bad];
}
'
	r1 := w59_check_files({
		'w59_memo.ts': src
	}, .single_threaded, 1)
	assert r1.diagnostics.len == 1, 'expected 1 error (bad), got ${r1.diagnostics.len}: ${r1.diagnostics}'
	r2 := w59_check_files({
		'w59_memo.ts': src
	}, .fast, 2)
	assert r2.diagnostics.len == 1, 'expected 1 error in fast mode, got ${r2.diagnostics.len}: ${r2.diagnostics}'
}

fn test_w59_disjoint_object_unrelated_and_anon_named_relations() {
	src := '
interface ShapeA { readonly kind: "a"; readonly width: number; }
interface ShapeB { readonly kind: "b"; readonly radius: number; }
type AnyShape = ShapeA | ShapeB;

declare function extractWidth<T>(s: { readonly width: T; readonly height: T }): T;
declare function extractWidth<T>(s: { readonly alpha: T; readonly beta: boolean }): T;

export function testDisjointAndAnon(
	disjoint: { readonly alpha: string; readonly beta: boolean; readonly gamma: number }
) {
	const w1 = extractWidth(disjoint);
	const w2 = extractWidth(disjoint);
	const ok1: AnyShape = { kind: "a", width: 10 };
	const bad1: AnyShape = { kind: "a", radius: 5 } as { kind: "a"; radius: number };
	const checkW: string = w1;
	void [w1, w2, ok1, bad1, checkW];
}
'
	r1 := w59_check_files({
		'w59_disjoint.ts': src
	}, .single_threaded, 1)
	assert r1.diagnostics.len == 1, 'expected 1 error (bad1), got ${r1.diagnostics.len}: ${r1.diagnostics}'
	r2 := w59_check_files({
		'w59_disjoint.ts': src
	}, .fast, 2)
	assert r2.diagnostics.len == 1, 'expected 1 error in fast mode, got ${r2.diagnostics.len}: ${r2.diagnostics}'
}
