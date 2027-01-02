module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w62_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int, jsx tsmod.JsxEmit) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		jsx:                   jsx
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

fn test_w62_relation_cache_sizing_and_l1_promotion() {
	mut rc_small := checker.new_relation_cache_sized(true, 16)
	assert rc_small.shared_map.alloc_bytes() == u64(512) * 16
	rc_small.free()

	mut rc_other := checker.new_relation_cache_sized(true, 512)
	assert isnil(rc_other.shared_map)
	assert rc_other.overflow_map.alloc_bytes() == u64(65536) * 16
	rc_other.init_l1(2048)
	assert rc_other.l1_mask == u64(8191)
	rc_other.set(mem.TypeId(10), mem.TypeId(20), .true_)
	assert rc_other.get(mem.TypeId(10), mem.TypeId(20)) == .true_
	rc_other.set_l1_only(mem.TypeId(11), mem.TypeId(21), .false_)
	assert rc_other.get_l1_only(mem.TypeId(11), mem.TypeId(21)) == .false_
	rc_other.free_l1()
	rc_other.free()

	mut rc_med := checker.new_relation_cache_sized(true, 32768)
	assert rc_med.shared_map.alloc_bytes() == u64(65536) * 16
	rc_med.free()

	mut rc_mid := checker.new_relation_cache_sized(true, 65536)
	assert rc_mid.shared_map.alloc_bytes() == u64(131072) * 16
	rc_mid.free()
}

fn test_w62_large_literal_union_fast_hit_and_miss_parity() {
	src := '
type UtilClass =
	| "flex" | "block" | "inline" | "grid" | "hidden" | "relative" | "absolute" | "fixed"
	| "p-1" | "p-2" | "p-3" | "p-4" | "m-1" | "m-2" | "m-3" | "m-4"
	| "text-sm" | "text-md" | "text-lg" | "text-xl" | "font-bold" | "font-medium" | "rounded" | "shadow";

export const ok1: UtilClass = "flex";
export const ok2: UtilClass = "p-4";
export const ok3: UtilClass = "shadow";
export const bad1: UtilClass = "not-a-class";
export const bad2: UtilClass = "missing-token";
'
	mut files := map[string]string{}
	files['a.ts'] = src
	files['b.ts'] = src.replace('ok1', 'bok1').replace('ok2', 'bok2').replace('ok3',
		'bok3').replace('bad1', 'bbad1').replace('bad2', 'bbad2')
	res_st := w62_check_files(files, .single_threaded, 1, .none_)
	res_fast := w62_check_files(files, .fast, 4, .none_)
	assert res_st.diagnostics.len == 4
	assert res_fast.diagnostics.len == 4
	for d in res_fast.diagnostics {
		assert d.code == 2322
	}
}

fn test_w62_outer_type_param_inference_and_empty_object_infer() {
	src := '
interface Effect<A, E = never, R = never> {
	readonly _A: () => A;
	readonly _E: () => E;
	readonly _R: () => R;
}
interface BigTarget<X> {
	readonly a: string;
	readonly b: number;
	readonly c: boolean;
	readonly d: string;
	readonly e: number;
	readonly val: X;
}
declare function mapOuter<A, E, R>(eff: Effect<A, E, R>): <B>(fn: (a: A) => B) => Effect<B, E, R>;
declare function takeBig<X>(v: BigTarget<X>): X;

export function runEffect<R0, E0>(e: Effect<number, E0, R0>): Effect<string, E0, R0> {
	const mapped = mapOuter(e)((n) => String(n));
	return mapped;
}

export const emptyRes = takeBig({});
'
	mut files := map[string]string{}
	files['effect_infer.ts'] = src
	res_st := w62_check_files(files, .single_threaded, 1, .none_)
	res_fast := w62_check_files(files, .fast, 2, .none_)
	assert res_st.diagnostics.len == 1
	assert res_fast.diagnostics.len == 1
	assert res_st.diagnostics[0].code == 2740
	assert res_fast.diagnostics[0].code == 2740
}

fn test_w62_jsx_opening_explicit_targs_and_generic_props() {
	src := '
declare namespace JSX {
	interface Element {}
	interface IntrinsicElements {
		div: { id?: string; children?: any };
	}
}
interface ItemProps<T> {
	value: T;
	onSelect: (v: T) => void;
}
declare function Picker<T>(props: ItemProps<T>): JSX.Element;

export const el1 = <div id="root">ok</div>;
export const el2 = <Picker value={42} onSelect={(v) => { const n: number = v; return; }} />;
export const el3 = <Picker<string> value="hello" onSelect={(v) => { const s: string = v; return; }} />;
export const el4 = <Picker<number> value="wrong" onSelect={(v) => {}} />;
'
	mut files := map[string]string{}
	files['comp.tsx'] = src
	res_st := w62_check_files(files, .single_threaded, 1, .react)
	res_fast := w62_check_files(files, .fast, 2, .react)
	assert res_st.diagnostics.len == 1
	assert res_fast.diagnostics.len == 1
	assert res_fast.diagnostics[0].code == 2322
}
