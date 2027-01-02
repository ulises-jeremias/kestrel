module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct WpaFile {
	name string
	src  string
}

struct WpaProg {
mut:
	atoms &mem.AtomTable = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
}

fn wpa_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
}

fn wpa_build_prog(files []WpaFile, opts tsmod.CompilerOptions) WpaProg {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src.clone(), sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	resolved_imports := map[u64]mem.FileId{}
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return WpaProg{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
	}
}

fn (mut p WpaProg) free() {
	if !isnil(p.env) {
		p.env.free()
		p.env = unsafe { nil }
	}
	for bf_ptr in p.bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in p.sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	if !isnil(p.atoms) {
		p.atoms.free()
		p.atoms = unsafe { nil }
	}
}

fn wpa_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << d.code
	}
	out.sort()
	return out
}

fn test_wpa_inner_cycle_does_not_taint_enclosing_scope() {
	mut r := checker.new_shared_rules(.fast, false)
	mut def_seq := u32(0)

	// A (depth 0, entry_depth 1) -> B (depth 1, entry_depth 2) -> C (depth 2) -> re-enters B (depth 1).
	sc_a := r.enter_cycle_scope(checker.cycle_tag_sym, 100, def_seq)
	sc_b := r.enter_cycle_scope(checker.cycle_tag_sym, 200, def_seq)
	p_c := r.push_cycle_frame(checker.cycle_tag_inst, 300, 0)
	d_b := r.cycle_scope_depth(checker.cycle_tag_sym, 200)
	assert d_b == 1
	r.note_cycle_at(d_b)
	r.pop_cycle_frame(p_c, checker.cycle_tag_inst, 300)

	// B observed a self-cycle (1 < 2) so B must be tainted.
	b_cyc, b_def := r.exit_cycle_scope(sc_b, def_seq, true)
	assert b_cyc == true
	assert b_def == false

	// A encloses B<->C strictly (1 >= 1) so A must remain untainted and publishable.
	a_cyc, a_def := r.exit_cycle_scope(sc_a, def_seq, true)
	assert a_cyc == false
	assert a_def == false
	assert r.cycle_seq == 1
	assert r.saw_cycle == true
	assert r.scope_depth == 0
	assert r.cycle_frame_len == 0
}

fn test_wpa_outer_cycle_taints_both_inner_and_outer() {
	mut r := checker.new_shared_rules(.fast, false)
	mut def_seq := u32(0)

	sc_a := r.enter_cycle_scope(checker.cycle_tag_sym, 100, def_seq)
	sc_b := r.enter_cycle_scope(checker.cycle_tag_sym, 200, def_seq)
	// Re-enter A (depth 0) from inside B.
	d_a := r.cycle_scope_depth(checker.cycle_tag_sym, 100)
	assert d_a == 0
	r.note_cycle_at(d_a)

	b_cyc, _ := r.exit_cycle_scope(sc_b, def_seq, true)
	assert b_cyc == true
	a_cyc, _ := r.exit_cycle_scope(sc_a, def_seq, true)
	assert a_cyc == true
	assert r.scope_depth == 0
	assert r.cycle_frame_len == 0
}

fn test_wpa_def_cycle_tracked_vs_untracked_and_limit() {
	mut r := checker.new_shared_rules(.fast, false)
	mut def_seq := u32(0)

	// Case 1: tracked inner def cycle inside B<->C does not taint A.
	sc_a := r.enter_cycle_scope(checker.cycle_tag_rds, 10, def_seq)
	sc_b := r.enter_cycle_scope(checker.cycle_tag_rds, 20, def_seq)
	def_seq++
	r.note_def_cycle_at(r.cycle_scope_depth(checker.cycle_tag_rds, 20))
	def_seq++
	r.note_def_only_cycle_at(r.cycle_scope_depth(checker.cycle_tag_rds, 20))
	b_cyc, b_def := r.exit_cycle_scope(sc_b, def_seq, true)
	assert b_cyc == true
	assert b_def == true
	a_cyc, a_def := r.exit_cycle_scope(sc_a, def_seq, true)
	assert a_cyc == false
	assert a_def == false

	// Case 2: untracked def_cycle_seq++ (e.g. resolving_members cycle) taints even with rel_entry_clean.
	sc_u := r.enter_cycle_scope(checker.cycle_tag_sym, 30, def_seq)
	def_seq++
	r.note_cycle()
	u_cyc, u_def := r.exit_cycle_scope(sc_u, def_seq, true)
	assert u_cyc == true
	assert u_def == true

	// Case 3: note_limit() always taints enclosing scopes.
	sc_l := r.enter_cycle_scope(checker.cycle_tag_sym, 40, def_seq)
	r.note_limit()
	l_cyc, l_def := r.exit_cycle_scope(sc_l, def_seq, true)
	assert l_cyc == true
	assert l_def == true
}

fn test_wpa_untracked_relater_cycle_honors_rel_entry_clean() {
	mut r := checker.new_shared_rules(.fast, false)
	def_seq := u32(0)

	// rel_entry_clean == true (c.rel_scratch_used == 0): relater has_maybe_key is self-contained.
	sc_clean := r.enter_cycle_scope(checker.cycle_tag_sym, 50, def_seq)
	r.note_cycle()
	c_cyc, c_def := r.exit_cycle_scope(sc_clean, def_seq, true)
	assert c_cyc == false
	assert c_def == false
	assert r.cycle_seq == 1

	// rel_entry_clean == false (nested inside an outer RelationState): must taint.
	sc_dirty := r.enter_cycle_scope(checker.cycle_tag_sym, 60, def_seq)
	r.note_cycle()
	d_cyc, d_def := r.exit_cycle_scope(sc_dirty, def_seq, false)
	assert d_cyc == true
	assert d_def == false

	// Outer clean scope wrapping an inner dirty scope stays clean once the inner relation closes.
	sc_outer := r.enter_cycle_scope(checker.cycle_tag_sym, 70, def_seq)
	sc_inner := r.enter_cycle_scope(checker.cycle_tag_sym, 71, def_seq)
	r.note_cycle()
	in_cyc, in_def := r.exit_cycle_scope(sc_inner, def_seq, false)
	assert in_cyc == true
	assert in_def == false
	out_cyc, out_def := r.exit_cycle_scope(sc_outer, def_seq, true)
	assert out_cyc == false
	assert out_def == false
}

fn test_wpa_cycle_frame_overflow_is_conservative() {
	mut r := checker.new_shared_rules(.fast, false)
	def_seq := u32(0)

	sc_root := r.enter_cycle_scope(checker.cycle_tag_sym, 1, def_seq)
	mut pushed := []bool{cap: checker.cycle_frame_cap + 4}
	for i in 0 .. checker.cycle_frame_cap + 4 {
		pushed << r.push_cycle_frame(checker.cycle_tag_inst, u64(1000 + i), u32(i))
	}
	assert r.cycle_frame_len == checker.cycle_frame_cap
	// Key pushed past capacity is absent and MUST return 0 (conservative outer taint).
	ovf_key := u64(1000 + checker.cycle_frame_cap + 2)
	assert r.cycle_scope_depth(checker.cycle_tag_inst, ovf_key) == 0
	r.note_cycle_at(r.cycle_scope_depth(checker.cycle_tag_inst, ovf_key))

	// Popping overflow frames must NOT disturb recorded frames beneath capacity.
	for i := checker.cycle_frame_cap + 3; i >= 0; i-- {
		r.pop_cycle_frame(pushed[i], checker.cycle_tag_inst, u64(1000 + i))
	}
	assert r.cycle_frame_len == 1
	root_cyc, _ := r.exit_cycle_scope(sc_root, def_seq, true)
	assert root_cyc == true
	assert r.scope_depth == 0
	assert r.cycle_frame_len == 0
	unsafe {
		pushed.free()
	}
}

fn test_wpa_merged_decl_tp_defaults_keep_published_tp_immutable() {
	files := [
		WpaFile{
			name: '/proj/base.ts'
			src:  '
export interface Box<T> { value: T; }
export const seed: Box<number> = { value: 1 };
'
		},
		WpaFile{
			name: '/proj/ext.ts'
			src:  '
import "./base";
declare module "./base" {
	interface Box<T = string> { tag?: string; }
}
export function useDefault(b: import("./base").Box): string {
	return b.value;
}
export const badDefault: number = useDefault({ value: "ok" });
'
		},
	]
	mut prog := wpa_build_prog(files, wpa_opts())
	defer {
		prog.free()
	}
	mut st := checker.new_type_store(true, prog.atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(true)
	}
	mut c := checker.new_checker(prog.env, st, rels, unsafe { nil }, .fast, true, 0, unsafe { nil })
	defer {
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
	}
	// Resolve Box<T> from base.ts first so T is allocated with type1 == nil_type_id.
	_ = c.check_source_file(0)
	type_cnt := st.types.count()
	mut tp_ids := []mem.TypeId{}
	mut tp_t0 := []mem.TypeId{}
	mut tp_t1 := []mem.TypeId{}
	for idx := u32(1); idx < type_cnt; idx++ {
		tid := mem.TypeId(idx)
		td := st.get(tid)
		if td.kind == .type_parameter {
			tp_ids << tid
			tp_t0 << td.type0
			tp_t1 << td.type1
		}
	}
	assert tp_ids.len >= 1

	// Now check ext.ts which resolves Box with omitted type argument via merged declaration default.
	_ = c.check_source_file(1)

	// Every type parameter allocated while checking base.ts MUST remain immutable.
	for i, tid in tp_ids {
		td := st.get(tid)
		assert td.type0 == tp_t0[i]
		assert td.type1 == tp_t1[i]
	}
	unsafe {
		tp_ids.free()
		tp_t0.free()
		tp_t1.free()
	}

	// ST and parallel --fast diagnostics must match identically.
	res_st := checker.check_program_with_env(prog.env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	res_fast := checker.check_program_with_env(prog.env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         4
		has_explicit_checkers: true
	})
	assert wpa_diag_codes(res_st) == wpa_diag_codes(res_fast)
	assert 2322 in wpa_diag_codes(res_st)
}

fn test_wpa_inner_relater_cycle_exported_symbol_parallel_parity() {
	mut pad := ''
	for i in 0 .. 24 {
		pad += 'export const p${i}: number = ${i};\n'
	}
	hub_src := '
export interface Rec<T> { next: Rec<T>; value: T; }
declare function acceptRec(x: Rec<string>): { ok: true; value: string };
declare const r: Rec<string>;
export const hubResult = acceptRec(r);
export const hubCheck = (a: Rec<number>, b: Rec<number>) => {
	const x: Rec<number> = a;
	return x === b ? hubResult : { ok: true as const, value: "fallback" };
};
' + pad
	mut files := [
		WpaFile{
			name: '/proj/hub.ts'
			src:  hub_src
		},
	]
	for i in 0 .. 8 {
		files << WpaFile{
			name: '/proj/u_${i}.ts'
			src:  '
import { hubResult, hubCheck } from "./hub";
export const v_${i}: string = hubResult.value;
export const c_${i} = hubCheck;
export const bad_${i}: number = hubResult.value;
'
		}
	}
	mut prog := wpa_build_prog(files, wpa_opts())
	defer {
		prog.free()
	}
	res_st := checker.check_program_with_env(prog.env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	res_fast := checker.check_program_with_env(prog.env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         8
		has_explicit_checkers: true
	})
	codes_st := wpa_diag_codes(res_st)
	codes_fast := wpa_diag_codes(res_fast)
	assert codes_st == codes_fast
	assert 2322 in codes_st
	assert 2859 !in codes_fast
}
