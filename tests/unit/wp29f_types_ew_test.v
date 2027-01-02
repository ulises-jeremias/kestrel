module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct Wp29fFile {
	name string
	src  string
}

struct Wp29fProg {
mut:
	atoms &mem.AtomTable = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
}

fn wp29f_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
}

fn wp29f_build_prog(files []Wp29fFile, opts tsmod.CompilerOptions) Wp29fProg {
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
	return Wp29fProg{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
	}
}

fn (mut p Wp29fProg) free() {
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

fn wp29f_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << d.code
	}
	out.sort()
	return out
}

fn wp29f_make_eq_tuples(mut st checker.TypeStore, len int, diff_ty_a mem.TypeId, diff_ty_b mem.TypeId) (mem.TypeId, mem.TypeId) {
	mut ea := []checker.TupleElementInfo{cap: len}
	mut eb := []checker.TupleElementInfo{cap: len}
	for i in 0 .. len - 1 {
		sym := checker.GlobalSymbolId(900 + i)
		ta := st.alloc_raw_type(checker.TypeData{
			flags:        checker.tf_object
			object_flags: checker.of_interface
			kind:         .interface
			symbol:       sym
		})
		tb := st.alloc_raw_type(checker.TypeData{
			flags:        checker.tf_object
			object_flags: checker.of_interface
			kind:         .interface
			symbol:       sym
		})
		ea << checker.TupleElementInfo{
			element_type: ta
		}
		eb << checker.TupleElementInfo{
			element_type: tb
		}
	}
	ea << checker.TupleElementInfo{
		element_type: diff_ty_a
	}
	eb << checker.TupleElementInfo{
		element_type: diff_ty_b
	}
	ra := st.create_tuple_type(ea, false, mem.nil_type_id)
	rb := st.create_tuple_type(eb, false, mem.nil_type_id)
	unsafe {
		ea.free()
		eb.free()
	}
	return ra, rb
}

fn test_wp29f_template_literal_zero_clone_and_overflow_safety() {
	mut prog := wp29f_build_prog([
		Wp29fFile{
			name: '/proj/tmpl.ts'
			src:  'export type Anchor = number;\n'
		},
	], wp29f_opts())
	defer {
		prog.free()
	}
	mut st := checker.new_type_store(false, prog.atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	mut c := checker.new_checker(prog.env, st, rels, unsafe { nil }, .single_threaded,
		true, 0, unsafe { nil })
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
	c.sf = prog.sfs[0]
	c.bf = prog.bfs[0]
	c.file_idx = 0
	c.checking_file_idx = 0

	u_a := c.get_union_type([
		st.get_string_literal_type('a', false),
		st.get_string_literal_type('b', false),
		st.get_string_literal_type('', false),
	])
	u_n := c.get_union_type([
		st.get_number_literal_type(1.0, false),
		st.get_number_literal_type(2.0, false),
	])
	u_bool := c.get_union_type([st.true_type, st.false_type])
	sep := st.get_string_literal_type('-', false)

	// 4+ iterations exercise repeated zero-clone `strs.free(); strs = next` swaps.
	tl1 := c.get_template_literal_type([u_a, sep, u_n, sep, u_bool])
	tl2 := c.get_template_literal_type([u_a, sep, u_n, sep, u_bool])
	assert tl1 == tl2
	members := c.get_union_members(tl1)
	assert members.len == 12
	assert st.get_string_literal_type('a-1-true', false) in members
	assert st.get_string_literal_type('-2-false', false) in members

	// Cross-product > 256 triggers `has_open` and frees `next` cleanly without crashing.
	mut big_parts := []mem.TypeId{cap: 16}
	for i in 0 .. 16 {
		big_parts << st.get_string_literal_type('k${i}', false)
	}
	u_big := c.get_union_type(big_parts)
	unsafe {
		big_parts.free()
	}
	tl_ovf := c.get_template_literal_type([u_big, sep, u_big, sep, u_a])
	assert (st.flags(tl_ovf) & checker.tf_template_literal) != 0

	// Open literal (`string`) short-circuits cleanly to a template literal type.
	tl_open := c.get_template_literal_type([u_a, st.string_type, u_bool])
	assert (st.flags(tl_open) & checker.tf_template_literal) != 0
}

fn test_wp29f_long_cmp_threshold_64_filters_short_caches_long() {
	mut prog := wp29f_build_prog([
		Wp29fFile{
			name: '/proj/lc.ts'
			src:  'export type Anchor = number;\n'
		},
	], wp29f_opts())
	defer {
		prog.free()
	}
	mut st := checker.new_type_store(false, prog.atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	mut c := checker.new_checker(prog.env, st, rels, unsafe { nil }, .single_threaded,
		true, 0, unsafe { nil })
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
	c.sf = prog.sfs[0]
	c.bf = prog.bfs[0]
	c.file_idx = 0
	c.checking_file_idx = 0

	// Short structured compares (13 steps, <= 64) must NOT pollute wc.long_cmp.
	short_a, short_b := wp29f_make_eq_tuples(mut st, 12, st.string_type, st.boolean_type)
	u_short_1 := c.get_union_type([short_a, short_b])
	u_short_2 := c.get_union_type([short_b, short_a])
	assert u_short_1 == u_short_2
	wc0 := unsafe { st.get_worker_cycle_cache(0) }
	if !isnil(wc0) {
		mut short_pop := 0
		for i in 0 .. checker.worker_long_cmp_slots {
			if wc0.long_cmp[i] != 0 {
				short_pop++
			}
		}
		assert short_pop == 0
	}

	// Long structured compares (72 steps, > 64) MUST populate wc.long_cmp and sort identically.
	long_a, long_b := wp29f_make_eq_tuples(mut st, 72, st.string_type, st.boolean_type)
	u_long_1 := c.get_union_type([long_a, long_b])
	u_long_2 := c.get_union_type([long_b, long_a])
	assert u_long_1 == u_long_2
	wc1 := unsafe { st.get_worker_cycle_cache(0) }
	assert !isnil(wc1)
	mut long_pop := 0
	for i in 0 .. checker.worker_long_cmp_slots {
		entry := wc1.long_cmp[i]
		if entry != 0 {
			val := entry >> 62
			assert val in [u64(1), u64(2), u64(3)]
			assert (entry & checker.long_cmp_key_mask) != 0
			long_pop++
		}
	}
	assert long_pop > 0
}

fn test_wp29f_value_symbol_end_transient_parallel_parity() {
	mut pad := ''
	for i in 0 .. 24 {
		pad += 'export const p${i}: number = ${i};\n'
	}
	hub_src := '
export interface Node { next: Node; label: string; count: number; }
export const hubObj = {
	a: 1,
	b: "ok",
	c: true,
	compute(x: number) { return x + 1; },
};
export const cycA = (() => cycB)();
export const cycB = (() => cycA)();
export const badAssign: string = 123;
' + pad
	mut files := [
		Wp29fFile{
			name: '/proj/hub.ts'
			src:  hub_src
		},
	]
	for i in 0 .. 8 {
		files << Wp29fFile{
			name: '/proj/user_${i}.ts'
			src:  '
import { hubObj, cycA, cycB } from "./hub";
export const v_${i}: number = hubObj.compute(${i});
export const ok_${i} = [cycA, cycB];
export const err_${i}: number = hubObj.b;
'
		}
	}
	mut prog := wp29f_build_prog(files, wp29f_opts())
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
	assert wp29f_diag_codes(res_st) == wp29f_diag_codes(res_fast)
	assert 2322 in wp29f_diag_codes(res_st)
	assert 2859 !in wp29f_diag_codes(res_fast)
}
