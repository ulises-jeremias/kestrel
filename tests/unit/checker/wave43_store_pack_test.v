module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn test_w43_flat_slab_contiguous_view_and_growth() {
	for is_shared in [false, true] {
		mut s := checker.new_flat_slab[u64](is_shared, 4 * 1024 * 1024, 16384)
		// Slot 0 is reserved nil
		assert *s.get(0) == 0
		assert *s.get(999_999) == 0
		assert s.alloc_bytes() == 4096

		// Cross multiple 16KB mprotect steps (> 2048 u64s) and > 1024 page boundary
		mut ids := []u32{cap: 5000}
		for i in 0 .. 5000 {
			ids << s.alloc_one(u64(i * 7 + 13))
		}
		assert s.count() == 5000
		assert *s.get(ids[0]) == 13
		assert *s.get(ids[4999]) == u64(4999 * 7 + 13)
		assert *s.get_unchecked(ids[2500]) == u64(2500 * 7 + 13)

		// Contiguous slice across old 1024-item boundary
		mut raw := []u64{cap: 1500}
		for i in 0 .. 1500 {
			raw << u64(100_000 + i)
		}
		st_idx, ln := s.alloc_slice(raw)
		assert ln == 1500
		vp := s.view_ptr(st_idx, ln)
		assert !isnil(vp)
		for i in 0 .. 1500 {
			assert unsafe { vp[i] } == u64(100_000 + i)
		}
		z_idx := s.alloc_zeroed(128)
		zp := s.view_ptr(z_idx, 128)
		assert !isnil(zp)
		for i in 0 .. 128 {
			assert unsafe { zp[i] } == 0
		}
		unsafe {
			raw.free()
			ids.free()
		}
		s.free()
	}
}

fn test_w43_mappers_and_unions_fast_paths() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 65536)
		tp0 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		tp1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		tp2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		tp3 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})

		// 1-element
		assert st.create_type_mapper([tp0], [tp0]) == checker.nil_mapper_id
		m1 := st.create_type_mapper([tp0], [st.string_type])
		assert m1 != checker.nil_mapper_id
		assert st.map_type_param(m1, tp0) == st.string_type

		// 2-element
		assert st.create_type_mapper([tp0, tp1], [tp0, tp1]) == checker.nil_mapper_id
		assert st.create_type_mapper([tp0, tp1], [st.string_type, tp1]) == m1
		m2a := st.create_type_mapper([tp0, tp1], [st.string_type, st.number_type])
		m2b := st.create_type_mapper([tp0, tp1], [st.string_type, st.number_type])
		assert m2a == m2b
		assert st.map_type_param(m2a, tp1) == st.number_type

		// 3-element (unrolled Effect-style fast path)
		assert st.create_type_mapper([tp0, tp1, tp2], [tp0, tp1, tp2]) == checker.nil_mapper_id
		assert st.create_type_mapper([tp0, tp1, tp2], [st.string_type, tp1, tp2]) == m1
		m3a := st.create_type_mapper([tp0, tp1, tp2], [st.string_type, st.number_type, st.boolean_type])
		m3b := st.create_type_mapper([tp0, tp1, tp2], [st.string_type, st.number_type, st.boolean_type])
		assert m3a == m3b
		assert st.map_type_param(m3a, tp0) == st.string_type
		assert st.map_type_param(m3a, tp1) == st.number_type
		assert st.map_type_param(m3a, tp2) == st.boolean_type
		assert st.map_type_param(m3a, tp3) == tp3

		// 4-element
		m4a := st.create_type_mapper([tp0, tp1, tp2, tp3], [
			st.string_type,
			st.number_type,
			st.boolean_type,
			st.void_type,
		])
		m4b := st.create_type_mapper([tp0, tp1, tp2, tp3], [
			st.string_type,
			st.number_type,
			st.boolean_type,
			st.void_type,
		])
		assert m4a == m4b
		assert st.map_type_param(m4a, tp3) == st.void_type

		// Union & intersection pair + 3-elem interning
		u2a := st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id)
		u2b := st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id)
		assert u2a == u2b
		u3a := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type],
			mem.nil_type_id)
		u3b := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type],
			mem.nil_type_id)
		assert u3a == u3b
		i2a := st.get_intersection_type_raw([tp0, tp1])
		i2b := st.get_intersection_type_raw([tp0, tp1])
		assert i2a == i2b

		st.free()
		atoms.free()
	}
}

fn test_w43_parallel_effects_and_store_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	atoms := mem.new_atom_table()
	dts := '
export interface Eff<A, E, R> {
	readonly a: A;
	readonly e: E;
	readonly r: R;
	map<B>(f: (a: A) => B): Eff<B, E, R>;
}
export declare function succeed<A>(a: A): Eff<A, never, never>;
export declare function fail<E>(e: E): Eff<never, E, never>;
'
	mut names := ['w43_defs.d.ts']
	mut srcs := [dts]
	for wi in 0 .. 4 {
		names << 'w43_w${wi}.ts'
		srcs << '
import { Eff, succeed, fail } from "./w43_defs";
const x${wi}: Eff<number, never, never> = succeed(${wi}).map((n) => n + 1);
const y${wi}: Eff<string, boolean, never> = fail(true) as Eff<string, boolean, never>;
export const bad_${wi}: Eff<string, never, never> = x${wi};
export const ok_${wi}: string | number = y${wi}.a;
'
	}
	mut sfs := []&ast.SourceFileData{cap: names.len}
	mut bfs := []&binder.BoundFile{cap: names.len}
	for i, name in names {
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, srcs[i], .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	r_1t := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	r_fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         4
		has_explicit_checkers: true
	})
	assert r_1t.diagnostics.len == 4
	assert r_fast.diagnostics.len == 4
	for i in 0 .. 4 {
		assert r_1t.diagnostics[i].code == 2322
		assert r_fast.diagnostics[i].code == 2322
	}
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
		unsafe {
			free(bfs[i])
			free(sfs[i])
		}
	}
	atoms.free()
}
