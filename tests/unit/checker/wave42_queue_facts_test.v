module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync.stdatomic
import time

struct W42TestFile {
	name string
	src  string
}

fn w42_build_env(files []W42TestFile, opts tsmod.CompilerOptions) (&checker.ProgramEnv, []&ast.SourceFileData, []&binder.BoundFile) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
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
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				''
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return env, sfs, bfs
}

fn w42_free_env(mut env checker.ProgramEnv, sfs []&ast.SourceFileData, bfs []&binder.BoundFile) {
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
}

fn w42_check_files(files []W42TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	mut env, sfs, bfs := w42_build_env(files, opts)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	w42_free_env(mut env, sfs, bfs)
	return res
}

fn test_wave42_file_queue_heaviest_first_and_lib_weight() {
	mut opts := tsmod.CompilerOptions{}
	opts.skip_lib_check = .ts_true

	// Generate a heavy .d.ts (~300 declarations -> ~2400 AST nodes) so nodes_of/3 (~800) > mid.ts (~250 nodes).
	mut dts_lines := []string{cap: 320}
	dts_lines << 'export interface Big { a: number; }'
	for i in 0 .. 260 {
		dts_lines << 'export interface HeavyPart${i} { v${i}: string; n${i}: number; }'
	}
	dts_src := dts_lines.join('\n')

	mut mid_lines := []string{cap: 60}
	for i in 0 .. 50 {
		mid_lines << 'export const m${i}: number = ${i};'
	}
	mid_src := mid_lines.join('\n')

	// Put tiny.ts BEFORE mid.ts and app.ts so broken append-order heap would pop tiny.ts first.
	files := [
		W42TestFile{
			name: 'tiny.ts'
			src:  'export const t = 1;'
		},
		W42TestFile{
			name: 'mid.ts'
			src:  mid_src
		},
		W42TestFile{
			name: 'heavy_lib.d.ts'
			src:  dts_src
		},
		W42TestFile{
			name: 'app.ts'
			src:  'import { Big } from "./heavy_lib"; export const x: Big = { a: 1 };'
		},
	]

	mut env, sfs, bfs := w42_build_env(files, opts)
	mut q := checker.new_file_queue(env, 4)
	mut batch := [4]int{}
	// First batch must pick app.ts (idx 3) alone because its weight includes heavy_lib nodes/3 (>= 200).
	c1 := q.next_batch(mut batch)
	assert c1 == 1
	assert batch[0] == 3

	// Next must pick mid.ts (idx 1) alone because its AST weight >= 200 (not batched with tiny.ts).
	c2 := q.next_batch(mut batch)
	assert c2 == 1
	assert batch[0] == 1

	// Remaining is tiny.ts (idx 0).
	c3 := q.next_batch(mut batch)
	assert c3 == 1
	assert batch[0] == 0

	assert q.next() == none
	q.free()
	w42_free_env(mut env, sfs, bfs)
}

fn test_wave42_file_queue_heavy_tail_override() {
	mut opts := tsmod.CompilerOptions{}
	opts.skip_lib_check = .ts_true

	mut tail_lines := []string{cap: 120}
	tail_lines << 'import { depVal } from "./dep";'
	for i in 0 .. 110 {
		tail_lines << 'export const tailField${i} = depVal + ${i};'
	}

	files := [
		W42TestFile{
			name: 'dep.ts'
			src:  'export const depVal = 1;'
		},
		W42TestFile{
			name: 'other.ts'
			src:  'export const o = 2;'
		},
		W42TestFile{
			name: 'tail.ts'
			src:  tail_lines.join('\n')
		},
	]

	mut env, sfs, bfs := w42_build_env(files, opts)
	mut q := checker.new_file_queue(env, 4)
	// tail.ts imports dep.ts (not yet ready), yet weights[tail] * 4 * 3 >= left_weight triggers heavy-tail override!
	first := q.next() or { -1 }
	assert first == 2
	second := q.next() or { -1 }
	assert second >= 0 && second != 2
	third := q.next() or { -1 }
	assert third >= 0 && third != first && third != second
	assert q.next() == none
	q.free()
	w42_free_env(mut env, sfs, bfs)
}

fn test_wave42_facts_in_work_circle_and_leave() {
	mut facts := checker.new_facts_in_work()
	cancel := unsafe { &mem.CancelToken(nil) }
	t1 := u64(1) << 40
	t2 := u64(2) << 40
	t3 := u64(3) << 40

	// Self re-entry does not deadlock and returns false.
	assert facts.begin(101, t1, 5, cancel) == true
	assert facts.begin(101, t1, 5, cancel) == false
	facts.end(101, false)

	// Private bit blocks waiting by other threads.
	assert facts.begin(102, t1, 5, cancel) == true
	facts.end(102, true)
	assert facts.begin(102, t2, 5, cancel) == false

	// 3-thread mutual wait cycle must break promptly via is_circle without hanging 5s.
	mut stage := u64(0)
	start_ms := time.ticks()

	th1 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(201, t, 50, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 3 {
			time.sleep(1 * time.millisecond)
		}
		_ = f.begin(202, t, 50, c)
		f.end(201, false)
	}(mut facts, cancel, t1, mut &stage)

	th2 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(202, t, 50, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 3 {
			time.sleep(1 * time.millisecond)
		}
		_ = f.begin(203, t, 50, c)
		f.end(202, false)
	}(mut facts, cancel, t2, mut &stage)

	th3 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(203, t, 50, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 3 {
			time.sleep(1 * time.millisecond)
		}
		_ = f.begin(201, t, 50, c)
		f.end(203, false)
	}(mut facts, cancel, t3, mut &stage)

	th1.wait()
	th2.wait()
	th3.wait()
	elapsed_ms := time.ticks() - start_ms
	assert elapsed_ms < 2500

	// leave() wakes a thread waiting on an unfinished fact immediately.
	assert facts.begin(301, t1, 5, cancel) == true
	mut got_301 := u64(0)
	waiter := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut res &u64) {
		if f.begin(301, t, 200, c) {
			stdatomic.store_u64(res, 1)
			f.end(301, false)
		}
	}(mut facts, cancel, t2, mut &got_301)
	time.sleep(5 * time.millisecond)
	facts.leave(t1)
	waiter.wait()
	assert stdatomic.load_u64(&got_301) == 1

	facts.free()
}

fn test_wave42_mode_parity_unannotated_union_and_conditionals() {
	mut opts := tsmod.CompilerOptions{}
	opts.strict = .ts_true
	opts.no_emit = .ts_true

	shared_src := '
export type Box<T> = { readonly tag: "box"; value: T };
export type Wrap<T> = T extends [Box<infer U>] ? U : never;
export type Dist<T> = T extends string | number ? { kind: T } : never;
export function makeBox<T>(v: T): Box<T> {
	return { tag: "box", value: v };
}
export function combine3<A, B, C>(a: A, b: B, c: C): A | B | C {
	return a;
}
export function combine4<A, B, C, D>(a: A, b: B, c: C, d: D): A | B | C | D {
	return a;
}
'
	mut files := [
		W42TestFile{
			name: 'shared.ts'
			src:  shared_src
		},
	]
	for idx in 0 .. 4 {
		files << W42TestFile{
			name: 'consumer_${idx}.ts'
			src:  '
import { Box, Wrap, Dist, makeBox, combine3, combine4 } from "./shared";
export const b${idx} = makeBox(${idx});
export type W${idx} = Wrap<[Box<"a" | "b">]>;
export type D${idx} = Dist<"x" | ${idx} | boolean>;
export const u3_${idx} = combine3(1 as const, "k", true);
export const u4_${idx} = combine4(1 as const, "k", true, null);
export const checkW${idx}: W${idx} = "a";
export const checkD${idx}: D${idx} = { kind: "x" };
export const bad${idx}: W${idx} = 42;
'
		}
	}

	res_1t := w42_check_files(files, opts, .single_threaded, 1)
	res_def := w42_check_files(files, opts, .parallel, 4)
	res_fast := w42_check_files(files, opts, .fast, 4)

	assert res_1t.diagnostics.len == 4
	assert res_def.diagnostics.len == res_1t.diagnostics.len
	assert res_fast.diagnostics.len == res_1t.diagnostics.len
	for i in 0 .. res_1t.diagnostics.len {
		assert res_1t.diagnostics[i].code == 2322
		assert res_def.diagnostics[i].code == 2322
		assert res_fast.diagnostics[i].code == 2322
		assert res_def.diagnostics[i].file_id == res_1t.diagnostics[i].file_id
		assert res_fast.diagnostics[i].file_id == res_1t.diagnostics[i].file_id
	}
}

fn test_wave42b_mapper_sources_mask_instantiation() {
	mut opts := tsmod.CompilerOptions{}
	opts.strict = .ts_true
	mut env, sfs, bfs := w42_build_env([
		W42TestFile{
			name: 'mask_test.ts'
			src:  'export const dummy = 1;'
		},
	], opts)
	mut st := checker.new_type_store(false, env.atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	mut c := checker.new_checker(env, st, rels, unsafe { nil }, .single_threaded, true,
		0, unsafe { nil })

	// Allocate distinct type parameters including >64 ids and mod-64 congruent pair.
	mut tps := []mem.TypeId{cap: 72}
	for _ in 0 .. 72 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
	}
	tp_a := tps[1]
	tp_b := tps[2]
	tp_c := tps[3]
	tp_mod64 := tps[65] // shares bit with tp_a when (u32(tp) & 63) collides
	assert (u32(tp_a) & 63) == (u32(tp_mod64) & 63)

	// Nested union, intersection, tuple, object, and signature referencing tp_a only.
	u_a := c.get_union_type([tp_a, st.string_type, st.number_type])
	isect_a := c.get_intersection_type([tp_a, st.non_primitive_type])
	tup_a := st.create_tuple_type([
		checker.TupleElementInfo{
			element_type: u_a
		},
		checker.TupleElementInfo{
			element_type: st.boolean_type
		},
	], false, mem.nil_type_id)
	obj_a := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_anonymous
		kind:         .object
	})
	p_atom := env.atoms.intern('val')
	st.publish_members(obj_a, [
		checker.PropertyInfo{
			name_atom: p_atom
			prop_type: tup_a
		},
	], []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{})
	sig_p := st.sig_params.alloc_one(checker.SignatureParam{
		name_atom:  p_atom
		param_type: u_a
	})
	sig_a := st.alloc_signature(checker.SignatureData{
		params_start:      sig_p
		params_len:        1
		resolved_ret_type: tup_a
	})

	// 1. Disjoint simple/array/merged mappers preserve identity via 64-bit sources_mask.
	m_b := st.create_simple_type_mapper(tp_b, st.boolean_type)
	m_c := st.create_simple_type_mapper(tp_c, st.big_int_type)
	m_bc := st.combine_type_mappers(m_b, m_c)
	assert (st.mapper_sources_mask(m_bc) & (u64(1) << (u32(tp_a) & 63))) == 0
	assert c.instantiate_type(u_a, m_b) == u_a
	assert c.instantiate_type(u_a, m_bc) == u_a
	assert c.instantiate_type(tup_a, m_bc) == tup_a
	assert c.instantiate_type(obj_a, m_bc) == obj_a
	assert c.instantiate_type(isect_a, m_bc) == isect_a
	assert c.instantiate_signature(sig_a, m_bc) == sig_a

	// 2. Merged mapper containing tp_a substitutes accurately across nested types and signatures.
	m_a := st.create_simple_type_mapper(tp_a, st.boolean_type)
	m_ba := st.combine_type_mappers(m_b, m_a)
	inst_u := c.instantiate_type(u_a, m_ba)
	assert inst_u != u_a
	assert inst_u == c.get_union_type([st.boolean_type, st.string_type, st.number_type])
	inst_tup := c.instantiate_type(tup_a, m_ba)
	assert inst_tup != tup_a
	inst_obj := c.instantiate_type(obj_a, m_ba)
	assert inst_obj != obj_a
	inst_sig := c.instantiate_signature(sig_a, m_ba)
	assert inst_sig != sig_a

	// 3. Mod-64 bit collision (tp_mod64 vs tp_a) must remain sound and NOT corrupt u_a.
	m_mod := st.create_simple_type_mapper(tp_mod64, st.never_type)
	assert c.instantiate_type(u_a, m_mod) == u_a
	assert c.instantiate_type(tup_a, m_mod) == tup_a

	// 4. Array mapper with >64 sources (sources_mask == ~u64(0)) works for both matching and disjoint.
	mut vals_big := []mem.TypeId{cap: 66}
	for i in 0 .. 66 {
		vals_big << if i == 1 { st.boolean_type } else { st.number_type }
	}
	m_big := st.create_type_mapper(tps[0..66], vals_big)
	assert st.mapper_sources_mask(m_big) == ~u64(0)
	assert c.instantiate_type(u_a, m_big) == inst_u
	u_66 := c.get_union_type([tps[67], st.string_type])
	assert c.instantiate_type(u_66, m_big) == u_66

	// 5. Function mapper and merged function mapper (~u64(0)) preserve types cleanly.
	m_fn := st.alloc_mapper(checker.MapperData{
		kind: .function
		val0: 1
	})
	assert st.mapper_sources_mask(m_fn) == ~u64(0)
	assert c.instantiate_type(u_a, m_fn) == u_a
	m_mfn := st.combine_type_mappers(m_b, m_fn)
	assert st.mapper_sources_mask(m_mfn) == ~u64(0)
	assert c.instantiate_type(u_a, m_mfn) == u_a
	m_afn := st.combine_type_mappers(m_a, m_fn)
	assert c.instantiate_type(u_a, m_afn) == inst_u

	unsafe {
		tps.free()
		vals_big.free()
	}
	c.free()
	unsafe {
		free(c)
	}
	for i in 0 .. 5 {
		rels[i].free()
	}
	st.free()
	unsafe {
		free(st)
	}
	w42_free_env(mut env, sfs, bfs)
}

fn test_wave42b_sequential_compose_and_lazy_shell_parity() {
	mut opts := tsmod.CompilerOptions{}
	opts.strict = .ts_true
	opts.no_emit = .ts_true

	src := '
export interface Pair<A, B> { first: A; second: B; }
export type PipeFn<I, O> = (input: I) => O;
export function lift<A, B>(fn: (a: A) => B) {
	return <C, D>(pair: Pair<A, C>, extra: D): Pair<B, Pair<C, D>> => ({
		first: fn(pair.first),
		second: { first: pair.second, second: extra },
	});
}
const step = lift((n: number): string => "");
export const res = step({ first: 10, second: "hi" }, true);
export const checkOk: Pair<string, Pair<string, boolean>> = res;
export const checkErr: Pair<number, Pair<string, boolean>> = res;
'
	files := [
		W42TestFile{
			name: 'pipe_shell.ts'
			src:  src
		},
	]
	r1 := w42_check_files(files, opts, .single_threaded, 1)
	r4 := w42_check_files(files, opts, .fast, 4)
	assert r1.diagnostics.len == 1
	assert r4.diagnostics.len == 1
	assert r1.diagnostics[0].code == 2322
	assert r4.diagnostics[0].code == 2322
}
