module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w66_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int, jsx_mode tsmod.JsxEmit) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		jsx:                   jsx_mode
	}
	atoms := mem.new_atom_table()
	mut src_files := []&ast.SourceFileData{}
	mut bound_files := []&binder.BoundFile{}
	mut fid := u32(1)
	for path, content in files {
		sk := if path.ends_with('.tsx') {
			ast.ScriptKind.tsx
		} else {
			ast.ScriptKind.ts
		}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: path
			path:      path
		}, content, sk, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid)
		fid++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		src_files << sf_ptr
		bound_files << bf_ptr
	}
	mut env := checker.build_program_env(src_files, bound_files, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bound_files {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in src_files {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w66_effective_fast_cpus_smt_cap_and_largest_file_lift() {
	cpus := checker.effective_fast_cpus()
	assert cpus >= 1 && cpus <= 16

	fast_opts := tsmod.CompilerOptions{
		fast: .ts_true
	}
	resolved := checker.resolve_pool_options(fast_opts, unsafe { nil })
	assert resolved.mode == .fast
	assert !resolved.has_explicit_checkers
	assert resolved.checker_count == cpus

	override_opts := tsmod.CompilerOptions{
		fast:     .ts_true
		checkers: 7
	}
	resolved_override := checker.resolve_pool_options(override_opts, unsafe { nil })
	assert resolved_override.has_explicit_checkers
	assert resolved_override.checker_count == 7

	// 4-arg contract stays capped for small repos when largest_file == 0.
	assert checker.compute_fast_worker_count(16, 16, 2000, 16) == 2
	assert checker.compute_fast_worker_count(60, 60, 40000, 16) == 4
	assert checker.compute_fast_worker_count(80, 80, 110000, 16) == 6
	// 5-arg compute_fast_worker_count_ex lifts small-file-count caps when largest_file >= 16384.
	assert checker.compute_fast_worker_count_ex(20, 20, 30000, 262144, 16) == 16
	assert checker.compute_fast_worker_count_ex(80, 80, 80000, 16384, 16) == 16
	assert checker.compute_fast_worker_count_ex(80, 80, 50000, 16384, 16) == 10
	assert checker.compute_fast_worker_count_ex(12, 12, 1000, 400, 16) == 2
}

fn test_w66_inference_scratch_arena_cache_hit_and_overflow_reset() {
	mut files := map[string]string{}
	// Many generic calls, object-to-object inference, and return-context merging
	// to exercise ScratchArena reuse, cache_hit warm state, and large arena overflow reset.
	mut lines := []string{}
	lines << 'type Box<T> = { value: T; tag: string };'
	lines << 'interface Mapper<A, B> { (x: A): B }'
	lines << 'declare function pipe<A, B, C>(a: A, f: Mapper<A, B>, g: Mapper<B, C>): C;'
	lines << 'declare function mergeBoxes<T extends object, U extends object>(a: Box<T>, b: Box<U>): Box<T & U>;'
	lines << 'declare function id<T>(x: T): T;'
	for i in 0 .. 48 {
		lines << 'const v${i} = pipe({ k${i}: ${i}, nested: { ok: true } }, (x) => ({ a: x.k${i}, b: x.nested.ok }), (y) => ({ sum: y.a, flag: y.b }));'
		lines << 'const m${i} = mergeBoxes({ value: { p${i}: ${i} }, tag: "a" }, { value: { q${i}: "s" }, tag: "b" });'
		lines << 'const f${i}: (n: number) => number = id((n) => n + ${i});'
	}
	lines << 'const badInfer: string = pipe(1, (x) => x + 1, (y) => y * 2);'
	files['infer_arena.ts'] = lines.join('\n')

	res_single := w66_check_files(files, .single_threaded, 1, .none_)
	res_fast := w66_check_files(files, .fast, 4, .none_)
	assert res_single.diagnostics.len == 1
	assert res_single.diagnostics[0].code == 2322
	assert res_fast.diagnostics.len == res_single.diagnostics.len
	assert res_fast.diagnostics[0].code == res_single.diagnostics[0].code
}

fn test_w66_relation_scratch_arena_deep_recursion_and_heritage_symbol_decls() {
	mut files := map[string]string{}
	files['a.ts'] = 'export interface Base<T> { head: T; tail?: Base<T[]> }
export interface Derived<T> extends Base<T> { extra: T }
export class Impl<T> implements Derived<T> {
  head!: T;
  tail?: Base<T[]>;
  extra!: T;
}
export function checkVariance<A extends B, B>(x: Impl<A>): Impl<B> { return x; }'
	files['b.ts'] = 'import { Base, Derived, Impl, checkVariance } from "./a";
type DeepNode<T> = { v: T; next?: DeepNode<{ inner: T }> };
declare const d1: DeepNode<number>;
declare const d2: DeepNode<string>;
const badDeep: DeepNode<string> = d1;
const okImpl: Base<number | string> = new Impl<number>();
const badImpl: Derived<string> = new Impl<number>();
const v = checkVariance(new Impl<1>());
export { d2, badDeep, okImpl, badImpl, v };'

	res_single := w66_check_files(files, .single_threaded, 1, .none_)
	res_fast := w66_check_files(files, .fast, 4, .none_)
	assert res_single.diagnostics.len == 2
	assert res_fast.diagnostics.len == res_single.diagnostics.len
	for i in 0 .. res_single.diagnostics.len {
		assert res_single.diagnostics[i].code == 2322
	}
}
