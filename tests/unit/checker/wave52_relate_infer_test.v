module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w52_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_wave52_relation_cache_l1_and_shared_promote() {
	mut rc := checker.new_relation_cache_sized(true, 64)
	rc.init_l1(64)
	t1 := mem.TypeId(101)
	t2 := mem.TypeId(202)
	t3 := mem.TypeId(303)
	// l1_only miss -> unknown
	assert rc.get_l1_only(t1, t2) == .unknown
	// set_l1_only stores locally without touching shared_map
	rc.set_l1_only(t1, t2, .true_)
	assert rc.get_l1_only(t1, t2) == .true_
	assert rc.get(t1, t2) == .true_
	assert rc.get_shared_only(t1, t2) == .unknown
	// set(.false_) shares clean .false_ to shared_map (since 7d618ab)
	rc.set(t1, t3, .false_)
	assert rc.get_l1_only(t1, t3) == .false_
	assert rc.get_shared_only(t1, t3) == .false_
	// set_l1_only(.false_) keeps .false_ local to L1 (not shared_map)
	t4 := mem.TypeId(404)
	rc.set_l1_only(t1, t4, .false_)
	assert rc.get_l1_only(t1, t4) == .false_
	assert rc.get_shared_only(t1, t4) == .unknown
	// set(.true_) writes shared_map and promotes back on miss
	rc.set(t2, t3, .true_)
	assert rc.get_shared_only(t2, t3) == .true_
	assert rc.get(t2, t3) == .true_
	rc.free_l1()
	rc.free()
}

fn test_wave52_lazy_target_resolved_and_lazy_src_and_deep_recursion() {
	src := '
interface Box<T> {
	val: T;
	opt?: number;
	cb: (x: T) => T;
}
interface Nested<A> {
	head: A;
	tail?: Nested<Nested<A>>;
}
declare const n1: Nested<string>;
declare const n2: Nested<string>;
export const n_ok: Nested<string> = n1;
declare function idNum(x: number): number;
export const boxOkFromLit: Box<number> = {
	val: 42,
	cb: (x) => x + 1,
};
declare const srcRef: Box<number>;
export const boxOkFromLazy: Box<number> = srcRef;
declare const badOptLit: { val: number; opt?: string | undefined; cb: (x: number) => number };
export const boxBadOpt: Box<number> = badOptLit;
// Flow vs non-flow identifier check
function flowIdent(x: string | number): number {
	const k = idNum(1);
	if (typeof x === "number") {
		return x + k;
	}
	return k;
}
export const flowSum = flowIdent(n2.head);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w52_check_files({
			'lazy_rel.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2322
	}
}

fn test_wave52_partial_simple_type_ref_and_union_ctx_has_tp() {
	src := '
interface Effect<A, E, R> {
	readonly _A: A;
	readonly _E: E;
	readonly _R: R;
}
declare function succeed<A>(value: A): Effect<A, never, never>;
declare function catchSome<A, E, R, B>(
	eff: Effect<A, E, R>,
	fixed: Effect<B, never, never>,
	alt: A | E
): Effect<B, E, R>;

declare const e0: Effect<string, RangeError, { tag: 1 }>;
declare const f0: Effect<boolean, never, never>;
export const outOk: Effect<boolean, RangeError, { tag: 1 }> = catchSome(e0, f0, "ok");
export const outErr: Effect<number, RangeError, { tag: 1 }> = catchSome(e0, succeed(true), "ok");
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w52_check_files({
			'eff.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2322
	}
}
