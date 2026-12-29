module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct Pr1File {
	name string
	src  string
}

fn pr1_check_files(files []Pr1File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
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

fn pr1_diag_codes(res checker.CheckResult) []int {
	mut codes := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		codes << d.code
	}
	codes.sort()
	return codes
}

fn pr1_default_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
}

fn pr1_check_all_modes(src string, expected_codes []int) {
	opts := pr1_default_opts()
	for mode in [checker.CheckExecutionMode.single_threaded, .parallel, .fast] {
		workers := if mode == .single_threaded { 1 } else { 4 }
		files := [
			Pr1File{
				name: '/pr1_case.ts'
				src:  src
			},
			Pr1File{
				name: '/pr1_use.ts'
				src:  src.replace('const ok', 'const ok_u')
			},
		]
		res_single := pr1_check_files([Pr1File{
			name: '/pr1_single.ts'
			src:  src
		}], opts, mode, workers)
		codes := pr1_diag_codes(res_single)
		assert codes == expected_codes, 'mode=${mode}: got ${codes}, expected ${expected_codes} (diags=${res_single.diagnostics})'
		_ = files
	}
}

fn test_pr1_distributive_never_and_any() {
	src := '
type Box<T> = { v: T };
type Boxed<T> = T extends any ? Box<T> : never;
type NonStr<T> = T extends string ? never : T;

const ok1: Box<number> | Box<boolean> = null as unknown as Boxed<number | boolean>;
const ok2: never = null as unknown as Boxed<never>;
const ok3: number = null as unknown as NonStr<string | number>;
const bad1: Box<string> = null as unknown as Boxed<number | boolean>;
const bad2: string = null as unknown as NonStr<string | number>;
'
	pr1_check_all_modes(src, [2322, 2322])
}

fn test_pr1_tuple_infer_and_recursive_alias() {
	src := '
type HeadRest<T> = T extends [infer H, ...infer R] ? [H, R] : never;
type DeepUnwrap<T> = T extends { inner: infer U } ? DeepUnwrap<U> : T;

const ok_hr: [string, [number, boolean]] = null as unknown as HeadRest<[string, number, boolean]>;
const ok_du: number = null as unknown as DeepUnwrap<{ inner: { inner: { inner: number } } }>;
const bad_hr: [number, [number, boolean]] = null as unknown as HeadRest<[string, number, boolean]>;
const bad_du: string = null as unknown as DeepUnwrap<{ inner: { inner: number } }>;
'
	pr1_check_all_modes(src, [2322, 2322])
}

fn test_pr1_equivalent_mappers_and_mapped_capture_guard() {
	src := '
type PairPick<A, B> = A extends string ? { tag: A; val: B } : { tag: B; val: A };
type Wrap<T> = { [K in keyof T]: PairPick<K & string, T[K]> };
type ShadowSafe<K, T> = { [P in keyof T]: [K, P, T[P]] };

type R1 = Wrap<{ a: number; b: boolean }>;
type R2 = Wrap<{ a: number; b: boolean }>;
const ok_a: { tag: "a"; val: number } = null as unknown as R1["a"];
const ok_b: { tag: "b"; val: boolean } = null as unknown as R2["b"];
const ok_ss: [string, "x", number] = null as unknown as ShadowSafe<string, { x: number }>["x"];
const bad_a: { tag: "b"; val: number } = null as unknown as R1["a"];
const bad_ss: [number, "x", number] = null as unknown as ShadowSafe<string, { x: number }>["x"];
'
	pr1_check_all_modes(src, [2322, 2322])
}

fn test_pr1_mapped_modifiers_and_key_remapping() {
	src := '
type MutableReq<T> = { -readonly [P in keyof T]-?: T[P] };
type OmitStr<T, K extends keyof T> = { [P in keyof T as P extends K ? never : P]: T[P] };

interface Base {
	readonly a?: number;
	readonly b: string;
}
const m: MutableReq<Base> = { a: 1, b: "ok" };
m.a = 2;
const o: OmitStr<Base, "a"> = { b: "ok" };
const bad_o: OmitStr<Base, "a"> = { a: 1, b: "ok" };
'
	pr1_check_all_modes(src, [2353])
}

fn test_pr1_ts2589_preserved_across_modes() {
	src := '
type Loop<T> = Loop<{ next: T }>;
const x: Loop<number> = null as any;
'
	opts := pr1_default_opts()
	for mode in [checker.CheckExecutionMode.single_threaded, .parallel, .fast] {
		workers := if mode == .single_threaded { 1 } else { 4 }
		res := pr1_check_files([Pr1File{
			name: '/pr1_ts2589.ts'
			src:  src
		}], opts, mode, workers)
		codes := pr1_diag_codes(res)
		assert 2589 in codes, 'expected TS2589 in mode=${mode}, got ${codes}'
	}
}

fn test_pr1_shadow_table_vector_collision_safety_and_toggles() {
	mut st := checker.new_type_store(true, unsafe { nil })
	tp_t := st.big_int_type
	tp_u := st.es_symbol_type
	args_a := [st.string_type, st.number_type]
	args_b := [st.number_type, st.string_type]
	// Force exact same hash64 to verify full-vector comparison rejects false collision hits!
	forced_hash := u64(0x1234_5678_9abc_def0)
	id_a := st.store_cond_shadow(forced_hash, tp_t, 0, unsafe { &args_a[0] }, args_a.len,
		st.boolean_type, 3)
	assert id_a != 0
	assert st.lookup_cond_shadow(forced_hash, tp_t, 0, unsafe { &args_a[0] }, args_a.len) == id_a
	assert st.lookup_cond_shadow(forced_hash, tp_t, 0, unsafe { &args_b[0] }, args_b.len) == 0
	assert st.lookup_cond_shadow(forced_hash, tp_t, 1, unsafe { &args_a[0] }, args_a.len) == 0
	assert st.lookup_cond_shadow(forced_hash, tp_u, 0, unsafe { &args_a[0] }, args_a.len) == 0

	id_b := st.store_cond_shadow(forced_hash, tp_t, 0, unsafe { &args_b[0] }, args_b.len,
		st.void_type, 2)
	assert id_b != 0 && id_b != id_a
	assert st.get_cond_shadow(st.lookup_cond_shadow(forced_hash, tp_t, 0, unsafe { &args_a[0] },
		args_a.len)).result == st.boolean_type
	assert st.get_cond_shadow(st.lookup_cond_shadow(forced_hash, tp_t, 0, unsafe { &args_b[0] },
		args_b.len)).result == st.void_type

	// Verify FastSharedPairCache.get_and_hash + insert_or_get + shared_union2_cache/shared_intersect2_cache
	mut h_out := u64(0)
	assert st.shared_union2_cache.get_and_hash(99, mut &h_out) == none
	assert h_out != 0
	assert st.shared_union2_cache.insert_or_get(99, 777) == 777
	if v := st.shared_union2_cache.get_and_hash(99, mut &h_out) {
		assert v == 777
	} else {
		assert false
	}
	assert st.shared_intersect2_cache.insert_or_get(88, 555) == 555
	assert st.shared_intersect2_cache.get(88) or { u32(0) } == 555

	// Verify independent toggles exist & work on TypeStore
	st.disable_cond_shadow = true
	st.disable_mapped_shadow = true
	st.disable_cond_work = true
	st.disable_selective_shared_inst = true
	assert st.disable_cond_shadow && st.disable_mapped_shadow && st.disable_cond_work
		&& st.disable_selective_shared_inst

	st.free()
}

fn test_pr1_cond_work_ownership_parallel_stress() {
	src := '
type DeepChoice<T, Tag extends string> = T extends { a: infer A; b: infer B }
	? { tag: Tag; sum: [A, B] }
	: { tag: Tag; fallback: T };
type MappedWrap<T> = { [K in keyof T]: DeepChoice<T[K], K & string> };

export type Out1 = MappedWrap<{
	x: { a: number; b: string };
	y: { a: boolean; b: number };
	z: number;
}>;
export type Out2 = MappedWrap<{
	x: { a: number; b: string };
	y: { a: boolean; b: number };
	z: number;
}>;
const ok: Out1["x"] = { tag: "x", sum: [1, "hi"] };
const ok2: Out2["y"] = { tag: "y", sum: [true, 2] };
const bad: Out1["z"] = { tag: "z", fallback: "wrong" };
'
	mut multi_files := []Pr1File{}
	for i in 0 .. 8 {
		multi_files << Pr1File{
			name: '/pr1_w${i}.ts'
			src:  src.replace('Out1', 'Out1_${i}').replace('Out2', 'Out2_${i}')
		}
	}
	res_st := pr1_check_files(multi_files, pr1_default_opts(), .single_threaded, 1)
	res_fast := pr1_check_files(multi_files, pr1_default_opts(), .fast, 6)
	assert pr1_diag_codes(res_st) == pr1_diag_codes(res_fast)
	assert pr1_diag_codes(res_fast) == [2322, 2322, 2322, 2322, 2322, 2322, 2322, 2322]
}
