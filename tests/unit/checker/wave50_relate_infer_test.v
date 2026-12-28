module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w50_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_wave50_relation_cache_l1_doubling_and_small_preserve() {
	mut rc_small := checker.new_relation_cache_sized(true, 512)
	rc_small.init_l1(64)
	assert rc_small.l1_mask == u64(63)
	rc_small.free_l1()
	rc_small.free()

	mut rc_large := checker.new_relation_cache_sized(true, 1024)
	rc_large.init_l1(2048)
	assert rc_large.l1_mask == u64(8191)
	rc_large.free_l1()
	rc_large.free()
}

fn test_wave50_multi_arg_generic_and_nested_ctx_pool_overflow() {
	src := '
interface Effect<A, E, R> {
	readonly _A: A;
	readonly _E: E;
	readonly _R: R;
}
function runPair<A, E, R>(eff: Effect<A, E, R>, f: (a: A) => Effect<number, E, string>): Effect<[A, number], E, R | string> {
	return null as any;
}
function wrapNested<T>(x: T, depthFn: (y: T) => Effect<T, Error, never>): Effect<T, Error, never> {
	return depthFn(x);
}
declare const e0: Effect<string, RangeError, { env: true }>;
export const out1: Effect<[string, number], RangeError, { env: true } | string> = runPair(
	e0,
	(s) => null as any as Effect<number, RangeError, string>
);
	export const out2: Effect<number, Error, never> = wrapNested(1, (n) => wrapNested(n, (k) => wrapNested(k, (m) => null as any)));
	export const out20 = wrapNested(1, (a1) => wrapNested(a1, (a2) => wrapNested(a2, (a3) => wrapNested(a3, (a4) => wrapNested(a4, (a5) => wrapNested(a5, (a6) => wrapNested(a6, (a7) => wrapNested(a7, (a8) => wrapNested(a8, (a9) => wrapNested(a9, (a10) => wrapNested(a10, (a11) => wrapNested(a11, (a12) => wrapNested(a12, (a13) => wrapNested(a13, (a14) => wrapNested(a14, (a15) => wrapNested(a15, (a16) => wrapNested(a16, (a17) => wrapNested(a17, (a18) => wrapNested(a18, (a19) => null as any)))))))))))))))))));
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w50_check_files({
			'w50_inf.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 0
	}
}

fn test_wave50_polymorphic_this_and_deferred_alias_property_lookup() {
	src := '
class Builder {
	clone(): this { return this; }
	value: number = 1;
}
class SubBuilder extends Builder {
	extra: string = "ok";
}
type Boxed<T> = T extends number ? { kind: "num"; v: T } : { kind: "other"; v: T };

export function checkBuilder(s: SubBuilder, bx: Boxed<number>): [string, number, string] {
	const c = s.clone();
	return [c.extra, bx.v, bx.kind];
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 2 } else { 1 }
		res := w50_check_files({
			'w50_prop.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 0
	}
}
