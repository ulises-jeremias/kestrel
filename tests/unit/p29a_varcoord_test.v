module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync
import time

fn p29a_check_files(files map[string]string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut idx := u32(1)
	for name, src in files {
		sk := ast.script_kind_from_file_name(name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      '/proj/${name}'
		}, src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx)
		idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	return res
}

fn p29a_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn test_p29a_tier_narrow_vs_lazy_wide_cache() {
	mut vc := checker.new_shared_variance_coord(64)
	defer {
		vc.free()
		$if !gcboehm ? {
			unsafe {
				free(vc)
			}
		}
	}
	// Wide cache must remain unallocated until an n=8..15 variance is published.
	assert !vc.has_wide_cache()

	// Probing wide cache on miss must NOT allocate it.
	if _ := vc.get_cached_wide(mem.TypeId(42)) {
		panic('expected wide cache miss before publish_wide')
	}
	assert !vc.has_wide_cache()

	// Tier 1 (n <= 7): FastSharedPairCache var_cache path must not allocate wide cache.
	mut narrow := u64(0x8000_0000_0000_0000)
	for i in 0 .. 7 {
		narrow |= u64((i % 6) + 1) << u32(i * 4)
	}
	vc.publish(mem.TypeId(10), narrow)
	got_narrow := vc.get_cached(mem.TypeId(10)) or { panic('expected narrow cache hit') }
	assert got_narrow == narrow
	assert !vc.has_wide_cache()

	// Wide publish without valid bit 63 must be ignored and must not allocate wide cache.
	vc.publish_wide(mem.TypeId(43), u64(0x123456))
	assert !vc.has_wide_cache()

	// Tier 2 (n = 8..15): lazy VarCacheBucket 4-way u64 table preserves all 15 nibbles.
	mut wide := u64(0x8000_0000_0000_0000)
	for i in 0 .. 15 {
		wide |= u64((i % 6) + 1) << u32(i * 4)
	}
	vc.publish_wide(mem.TypeId(42), wide)
	assert vc.has_wide_cache()
	got_wide := vc.get_cached_wide(mem.TypeId(42)) or { panic('expected wide cache hit') }
	assert got_wide == wide
	for i in 0 .. 15 {
		assert ((got_wide >> u32(i * 4)) & u64(0xf)) == u64((i % 6) + 1)
	}
	// Narrow and wide caches remain disjoint.
	if _ := vc.get_cached(mem.TypeId(42)) {
		panic('wide key must not appear in narrow var_cache')
	}
	if _ := vc.get_cached_wide(mem.TypeId(10)) {
		panic('narrow key must not appear in wide var_cache_wide')
	}

	// Spill bucket coverage: insert many keys into the wide cache.
	for k in 100 .. 164 {
		p := u64(0x8000_0000_0000_0000) | (u64(k & 0x5) << 56) | u64(k)
		vc.publish_wide(mem.TypeId(k), p)
	}
	mut hits := 0
	for k in 100 .. 164 {
		if v := vc.get_cached_wide(mem.TypeId(k)) {
			exp := u64(0x8000_0000_0000_0000) | (u64(k & 0x5) << 56) | u64(k)
			assert v == exp
			hits++
		}
	}
	assert hits >= 56
}

fn test_p29a_try_begin_self_owner_no_wait_and_concurrent_wide_publish() {
	mut vc := checker.new_shared_variance_coord(64)
	defer {
		vc.free()
		$if !gcboehm ? {
			unsafe {
				free(vc)
			}
		}
	}
	ty := mem.TypeId(777)
	assert vc.try_begin(ty, 2, unsafe { nil }) == true
	// Re-entrant claim by same worker must return immediately without waiting 50ms.
	t0 := time.ticks()
	assert vc.try_begin(ty, 2, unsafe { nil }) == false
	assert time.ticks() - t0 < 20
	vc.end(ty)

	// Concurrent lazy initialization & publish_wide across 8 threads (TSan check).
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for w in 0 .. 8 {
		spawn fn (mut c checker.SharedVarianceCoord, wid int, mut g sync.WaitGroup) {
			defer {
				g.done()
			}
			for k in 1 .. 65 {
				p := u64(0x8000_0000_0000_0000) | (u64((k + 3) % 6 + 1) << 56) | u64(k)
				if c.try_begin(mem.TypeId(1000 + k), wid, unsafe { nil }) {
					c.publish_wide(mem.TypeId(1000 + k), p)
					c.end(mem.TypeId(1000 + k))
				}
				if got := c.get_cached_wide(mem.TypeId(1000 + k)) {
					assert got == p
				}
			}
		}(mut vc, w, mut wg)
	}
	wg.wait()
	assert vc.has_wide_cache()
	mut found := 0
	for k in 1 .. 65 {
		p := u64(0x8000_0000_0000_0000) | (u64((k + 3) % 6 + 1) << 56) | u64(k)
		if got := vc.get_cached_wide(mem.TypeId(1000 + k)) {
			assert got == p
			found++
		}
	}
	assert found == 64
}

fn test_p29a_mutual_recursive_generics_and_rel_cycle_parity() {
	mut files := {
		'a.ts': '
export interface BaseA<T extends object> { b: BaseB<T>; out: () => T; }
export interface BaseB<U extends object> { a: BaseA<U>; inp: (x: U) => void; }
export type Sub = { x: number; y: string };
export type Sup = { x: number };
'
	}
	for i in 0 .. 8 {
		files['m${i}.ts'] = '
import { BaseA, BaseB, Sub, Sup } from "./a";
declare const a1: BaseA<Sub>;
declare const b1: BaseB<Sub>;
export const ra: BaseA<Sup> = a1;
export const rb: BaseB<Sup> = b1;
'
	}
	st := p29a_check_files(files, p29a_strict_opts(), .single_threaded, 1)
	for _ in 0 .. 10 {
		ft := p29a_check_files(files, p29a_strict_opts(), .fast, 4)
		assert ft.diagnostics.len == st.diagnostics.len
	}
}

fn test_p29a_15_param_generic_variance_st_and_fast_parity() {
	shared_src := '
export interface Big15<T0, T1, T2, T3, T4, T5, T6, T7, T8, T9, T10, T11, T12, T13, T14> {
	p0: T0; p1: T1; p2: T2; p3: T3; p4: T4; p5: T5; p6: T6;
	p7: T7;
	p8: (x: T8) => void;
	p9: T9;
	p10: (x: T10) => void;
	p11: { get: () => T11; set: (v: T11) => void };
	p12: T12;
	p13: (x: T13) => void;
	p14: T14;
}
export type Sub = { a: number; b: string };
export type Sup = { a: number };
'
	mut files := {
		'shared.ts': shared_src
	}
	for i in 0 .. 8 {
		files['f${i}.ts'] = '
import { Big15, Sub, Sup } from "./shared";
declare const x: Big15<
	number, number, number, number, number, number, number,
	Sub, Sup, Sub, Sup, Sub, Sub, Sup, Sub
>;
export const ok1: Big15<
	number, number, number, number, number, number, number,
	Sup, Sub, Sup, Sub, Sub, Sup, Sub, Sup
> = x;
export const badCov14: Big15<
	number, number, number, number, number, number, number,
	Sub, Sup, Sub, Sup, Sub, Sub, Sup, Sub
> = ok1;
export const badContra10: Big15<
	number, number, number, number, number, number, number,
	Sub, Sup, Sub, Sup, Sub, Sub, Sup, Sub
> = ok1;
export const badInv11: Big15<
	number, number, number, number, number, number, number,
	Sub, Sup, Sub, Sup, Sup, Sub, Sup, Sub
> = x;
'
	}
	st := p29a_check_files(files, p29a_strict_opts(), .single_threaded, 1)
	ft := p29a_check_files(files, p29a_strict_opts(), .fast, 4)
	mut st_2322 := 0
	mut ft_2322 := 0
	for d in st.diagnostics {
		if d.code == 2322 {
			st_2322++
		}
	}
	for d in ft.diagnostics {
		if d.code == 2322 {
			ft_2322++
		}
	}
	// Each of the 8 files has 3 TS2322 errors (badCov14, badContra10, badInv11) = 24 total.
	assert st_2322 == 24
	assert ft_2322 == 24
	assert st.diagnostics.len == ft.diagnostics.len
}

fn test_p29a_7_and_8_param_boundary_and_rel_cycle_seq() {
	// Verify note_rel_cycle leaves cycle_seq intact while advancing rel_cycle_seq.
	mut rules := checker.new_shared_rules(.fast, false)
	rules.note_rel_cycle()
	assert rules.rel_cycle_seq == 1
	assert rules.cycle_seq == 0
	assert rules.saw_cycle

	// Boundary test: 7-param generic (narrow tier) + 8-param generic (wide tier), both recursive.
	mut files := {
		'defs.ts': '
export interface Rec7<T0, T1, T2, T3, T4, T5, T6> {
	self?: Rec7<T0, T1, T2, T3, T4, T5, T6>;
	a: T0; b: T1; c: T2; d: T3; e: T4; f: T5; g: (x: T6) => void;
}
export interface Rec8<T0, T1, T2, T3, T4, T5, T6, T7> {
	self?: Rec8<T0, T1, T2, T3, T4, T5, T6, T7>;
	a: T0; b: T1; c: T2; d: T3; e: T4; f: T5; g: (x: T6) => void; h: (x: T7) => void;
}
export type Sub = { a: number; b: string };
export type Sup = { a: number };
'
	}
	for i in 0 .. 8 {
		files['u${i}.ts'] = '
import { Rec7, Rec8, Sub, Sup } from "./defs";
declare const r7: Rec7<number, number, number, number, number, Sub, Sup>;
export const ok7: Rec7<number, number, number, number, number, Sup, Sub> = r7;
export const bad7: Rec7<number, number, number, number, number, Sub, Sup> = ok7;
declare const r8: Rec8<number, number, number, number, number, Sub, Sup, Sup>;
export const ok8: Rec8<number, number, number, number, number, Sup, Sub, Sub> = r8;
export const bad8: Rec8<number, number, number, number, number, Sub, Sup, Sup> = ok8;
'
	}
	st := p29a_check_files(files, p29a_strict_opts(), .single_threaded, 1)
	ft := p29a_check_files(files, p29a_strict_opts(), .fast, 4)
	mut st_2322 := 0
	mut ft_2322 := 0
	for d in st.diagnostics {
		if d.code == 2322 {
			st_2322++
		}
	}
	for d in ft.diagnostics {
		if d.code == 2322 {
			ft_2322++
		}
	}
	assert st_2322 == 16
	assert ft_2322 == 16
	assert st.diagnostics.len == ft.diagnostics.len
}
