module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P23aFile {
	name string
	src  string
}

struct P23aProg {
mut:
	atoms &mem.AtomTable = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
}

fn p23a_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
}

fn p23a_build_prog(files []P23aFile, opts tsmod.CompilerOptions) P23aProg {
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
	return P23aProg{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
	}
}

fn (mut p P23aProg) free() {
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

fn test_p23a_long_cmp_slot_layout_and_cacheline_pairing() {
	assert checker.worker_long_cmp_slots == 16384
	assert checker.worker_long_cmp_shift == 50
	assert checker.long_cmp_key_mask == u64(0x3fff_ffff_ffff_ffff)
	assert (u64(1) << (64 - checker.worker_long_cmp_shift)) == u64(checker.worker_long_cmp_slots)

	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(false, atoms, 1024)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	wc := st.ensure_worker_shadow_cache(0) or { panic('expected worker shadow cache') }
	base_addr := u64(voidptr(wc))
	arr_addr := u64(voidptr(&wc.long_cmp[0]))
	offset := arr_addr - base_addr
	// glibc malloc/calloc headers can leave large allocations 16 B aligned (4096*k + 16);
	// each 2-way u64 pair is 16 B, so every pair still lies inside one 64 B cache line.
	assert offset == 20480
	assert (offset & 63) == 0
	assert (arr_addr & 15) == 0

	// Every 2-way pair (lidx, lidx+1) with even lidx occupies 16 B inside one 64 B cache line,
	// and calloc must zero-initialize all slots without a redundant memset.
	for i := 0; i < checker.worker_long_cmp_slots; i += 2 {
		a0 := u64(voidptr(&wc.long_cmp[i]))
		a1 := u64(voidptr(&wc.long_cmp[i + 1]))
		assert (a0 >> 6) == (a1 >> 6)
		assert wc.long_cmp[i] == 0
		assert wc.long_cmp[i + 1] == 0
	}
	assert wc.non_rel_seq == 0
	assert wc.shadow_l1[0] == 0
	assert wc.shadow_l1[4095] == 0
	assert wc.meta_l1[1023] == 0
	assert wc.alias_inst_l1_k[4095] == 0
	assert wc.resolved_idx_l1[4095].res == mem.nil_type_id
	assert wc.dist_memo[4095].result == mem.nil_type_id

	// Idempotent repeat call.
	wc2 := st.ensure_worker_shadow_cache(0) or { panic('expected cached worker shadow cache') }
	assert voidptr(wc2) == voidptr(wc)
}

fn p23a_init_wc_worker(mut st checker.TypeStore, wid int) voidptr {
	wc := st.ensure_worker_shadow_cache(wid) or { panic('expected worker shadow cache') }
	return voidptr(wc)
}

fn test_p23a_ensure_worker_shadow_cache_concurrent_shared() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 1024)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	mut threads := []thread voidptr{cap: 8}
	for _ in 0 .. 8 {
		threads << spawn p23a_init_wc_worker(mut st, 3)
	}
	mut ptrs := []voidptr{cap: 8}
	for t in threads {
		ptrs << t.wait()
	}
	first := ptrs[0]
	assert !isnil(first)
	for p in ptrs {
		assert p == first
	}
}

fn test_p23a_long_cmp_aos_cache_populates_and_is_deterministic() {
	mut prog := p23a_build_prog([
		P23aFile{
			name: '/proj/u.ts'
			src:  'export type Anchor = { a: number };\n'
		},
	], p23a_opts())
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

	ia := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_interface
		kind:         .interface
		symbol:       checker.GlobalSymbolId(101)
	})
	ib := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_interface
		kind:         .interface
		symbol:       checker.GlobalSymbolId(102)
	})
	bx := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_interface
		kind:         .interface
		symbol:       checker.GlobalSymbolId(201)
	})
	pr := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_interface
		kind:         .interface
		symbol:       checker.GlobalSymbolId(202)
	})
	lit_1 := st.get_number_literal_type(1.0, false)
	lit_2 := st.get_number_literal_type(2.0, false)

	members := [
		st.create_type_reference(bx, [st.number_type]),
		st.create_type_reference(bx, [st.string_type]),
		st.create_type_reference(bx, [st.boolean_type]),
		st.create_type_reference(bx, [lit_1]),
		st.create_type_reference(bx, [lit_2]),
		st.create_type_reference(bx, [ia]),
		st.create_type_reference(bx, [ib]),
		st.create_type_reference(pr, [st.string_type, st.create_type_reference(bx, [ia])]),
		st.create_type_reference(pr, [st.string_type, st.create_type_reference(bx, [ib])]),
		st.create_type_reference(pr, [st.create_type_reference(bx, [ia]), st.number_type]),
		st.create_type_reference(pr, [st.create_type_reference(bx, [ib]), st.number_type]),
	]
	u_fwd := c.get_union_type(members)
	mut rev := members.clone()
	rev.reverse_in_place()
	u_rev := c.get_union_type(rev)
	assert u_fwd == u_rev

	wc_shallow := unsafe { st.get_worker_cycle_cache(0) }
	if !isnil(wc_shallow) {
		for i in 0 .. checker.worker_long_cmp_slots {
			assert wc_shallow.long_cmp[i] == 0
		}
	}

	// Build a wide type_reference pair (> 64 comparison steps before depth == 3).
	mut deep_args_a := []mem.TypeId{cap: 70}
	mut deep_args_b := []mem.TypeId{cap: 70}
	for i in 0 .. 70 {
		lk := st.get_number_literal_type(f64(i + 10), false)
		inner_a := st.create_type_reference(pr, [lk, ia])
		inner_b := st.create_type_reference(pr, [lk, ib])
		deep_args_a << st.create_type_reference(bx, [inner_a])
		deep_args_b << st.create_type_reference(bx, [inner_b])
	}
	wide := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_interface
		kind:         .interface
		symbol:       checker.GlobalSymbolId(203)
	})
	wa := st.create_type_reference(wide, deep_args_a)
	wb := st.create_type_reference(wide, deep_args_b)
	uw_fwd := c.get_union_type([wa, wb])
	uw_rev := c.get_union_type([wb, wa])
	assert uw_fwd == uw_rev

	wc := unsafe { st.get_worker_cycle_cache(0) }
	assert !isnil(wc)
	mut populated := 0
	for i in 0 .. checker.worker_long_cmp_slots {
		entry := wc.long_cmp[i]
		if entry != 0 {
			val := entry >> 62
			assert val in [u64(1), u64(2), u64(3)]
			assert (entry & checker.long_cmp_key_mask) != 0
			populated++
		}
	}
	assert populated > 0
}

fn test_p23a_resolve_symbol_miss_unified_tail_parity() {
	mut big_sb := []string{cap: 32}
	for i in 0 .. 32 {
		big_sb << 'export const l${i} = ${i};'
	}
	big_sb << 'export const useLocal = l0 + l15;'
	big_sb << 'export const useGlobal = globalOnly;'
	big_sb << 'export const useShadow = shadowedVal;'
	big_sb << 'export const useMissing = doesNotExist;'
	big_sb << 'export namespace ModA { export const inner = 1; export const gRef = globalOnly; }'

	mut prog := p23a_build_prog([
		P23aFile{
			name: '/proj/globals.d.ts'
			src:  'declare global { const globalOnly: number; const shadowedVal: string; }\nexport {};\n'
		},
		P23aFile{
			name: '/proj/empty_ref.ts'
			src:  'export const e1 = globalOnly;\nexport const e2 = missingEmpty;\n'
		},
		P23aFile{
			name: '/proj/big_bloom.ts'
			src:  'const shadowedVal = 42;\n' + big_sb.join('\n') + '\n'
		},
	], p23a_opts())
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
		checker_count:         4
		has_explicit_checkers: true
	})
	assert res_st.diagnostics.len == 2
	assert res_fast.diagnostics.len == res_st.diagnostics.len
}
