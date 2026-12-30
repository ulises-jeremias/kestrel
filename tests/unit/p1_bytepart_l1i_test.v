module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import sync.stdatomic

struct P1File {
	name string
	src  string
}

fn p1_diag_sigs(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}:${d.message}'
	}
	return out
}

fn p1_build_env(files []P1File, opts tsmod.CompilerOptions) (&mem.AtomTable, []&ast.SourceFileData, []&binder.BoundFile, &checker.ProgramEnv) {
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
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return atoms, sfs, bfs, env
}

fn p1_free_env(atoms &mem.AtomTable, sfs []&ast.SourceFileData, bfs []&binder.BoundFile, env &checker.ProgramEnv) {
	mut menv := unsafe { env }
	menv.free()
	for i in 0 .. bfs.len {
		mut mbf := unsafe { bfs[i] }
		mbf.free()
		unsafe {
			free(mbf)
		}
	}
	for i in 0 .. sfs.len {
		mut msf := unsafe { sfs[i] }
		msf.free()
		unsafe {
			free(msf)
		}
	}
	unsafe {
		atoms.free()
	}
}

fn p1_make_medium_file_src(prefix string, count int) string {
	mut lines := []string{cap: count + 4}
	lines << 'let lead_guard: number = 0;'
	lines << 'lead_guard = 1;'
	for i in 0 .. count {
		if i % 7 == 0 {
			lines << 'export const ${prefix}_bad_${i}: number = "err_${i}";'
		} else if i % 11 == 0 {
			lines << '// @ts-expect-error expected mismatch ${i}'
			lines << 'export const ${prefix}_exp_${i}: string = ${i};'
		} else {
			lines << 'export const ${prefix}_ok_${i}: number = ${i} + lead_guard;'
		}
	}
	return lines.join('\n') + '\n'
}

struct P1HelperState {
mut:
	done   u64
	steals u64
}

fn p1_helper_steal_byte_parts(worker_id int, env &checker.ProgramEnv, store &checker.TypeStore, rels [5]checker.RelationCache, sym_cache &checker.SharedSymbolCache, mut tracker checker.FilePartTracker, st &P1HelperState) {
	mut c := checker.new_checker(env, store, rels, sym_cache, .fast, false, worker_id, unsafe { nil })
	defer {
		c.free()
		$if !gcboehm ? {
			unsafe {
				free(c)
			}
		}
	}
	mut mst := unsafe { st }
	for {
		if part := tracker.steal_part(256) {
			stdatomic.add_u64(&mst.steals, 1)
			mem.ebr_enter_scope()
			c.check_source_file_stolen_part(part, tracker)
			mem.ebr_exit_scope()
			continue
		}
		if stdatomic.load_u64(&mst.done) != 0 {
			break
		}
	}
}

fn test_p1_end_to_end_live_byte_part_steal_matches_single_threaded() {
	src := p1_make_medium_file_src('bp', 60)
	// Keep in the 1024..4095 byte band so check_source_file_with_tracker registers a byte-part slot.
	assert src.len >= 1024 && src.len < 4096
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	atoms, sfs, bfs, env := p1_build_env([P1File{
		name: 'bp_main.ts'
		src:  src
	}], opts)
	defer {
		p1_free_env(atoms, sfs, bfs, env)
	}

	single := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	single_sigs := p1_diag_sigs(single.diagnostics)
	assert single_sigs.len > 0

	mut store := checker.new_type_store_sized(true, env.atoms, env.symbols.len + 64)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache_sized(true, 512)
	}
	mut sym_cache := checker.new_shared_symbol_cache(env.symbols.len)
	mut tracker := checker.new_file_part_tracker(4)
	tracker.set_env(env)
	mut st := &P1HelperState{}
	mut threads := []thread{cap: 3}
	for w in 1 .. 4 {
		threads << spawn p1_helper_steal_byte_parts(w, env, store, rels, sym_cache, mut tracker, st)
	}
	mut owner := checker.new_checker(env, store, rels, sym_cache, .fast, false, 0, unsafe { nil })
	mem.ebr_enter_scope()
	// Run repeatedly until a helper steals at least once (deterministic under multi-thread contention).
	mut matched_diags := []diag.Diagnostic{}
	for _ in 0 .. 8 {
		stdatomic.store_u64(&st.done, 0)
		d := owner.check_source_file_with_tracker(0, 0, tracker)
		matched_diags = d.clone()
		unsafe {
			d.free()
		}
		if stdatomic.load_u64(&st.steals) > 0 {
			break
		}
	}
	mem.ebr_exit_scope()
	stdatomic.store_u64(&st.done, 1)
	for th in threads {
		th.wait()
	}
	assert stdatomic.load_u64(&st.steals) > 0
	assert p1_diag_sigs(matched_diags) == single_sigs

	owner.free()
	for i in 0 .. 5 {
		rels[i].free()
	}
	store.free()
	sym_cache.free()
	tracker.free_extra_part_slots()
	tracker.free()
	$if !gcboehm ? {
		unsafe {
			free(owner)
			free(store)
			free(sym_cache)
			free(tracker)
		}
	}
}

fn test_p1_byte_part_orig_start_merge_and_closing_claim() {
	mut tracker := checker.new_file_part_tracker(4)
	defer {
		tracker.free_extra_part_slots()
		tracker.free()
		$if !gcboehm ? {
			unsafe {
				free(tracker)
			}
		}
	}
	assert tracker.begin_byte_part(0, 7, 0, 2000)
	// p1 gets [1000, 2000), part_idx=0
	p1 := tracker.steal_part(200) or {
		assert false
		return
	}
	// p2 splits owner [0, 1000) -> [500, 1000), part_idx=1
	p2 := tracker.steal_part(200) or {
		assert false
		return
	}
	assert p2.start_pos == 500 && p2.end_pos == 1000
	assert p1.start_pos == 1000 && p1.end_pos == 2000

	// Advance p2 all the way to its end (1000) so p2.start_pos == p1.start_pos == 1000
	// while p2.part_idx (1) > p1.part_idx (0). Sorting by orig_start must still emit p2 before p1!
	assert tracker.claim_stolen_part_stmt_pos(p2, 950, 1000)
	assert !tracker.claim_stolen_part_stmt_pos(p2, 1000, 1100)

	// Start closing owner concurrently while p1 finishes checking its owned range.
	// claim_stolen_part_stmt_pos must NOT abort on s.closing!
	th := spawn fn (mut tr checker.FilePartTracker, pa checker.StolenPart, pb checker.StolenPart) {
		assert tr.claim_stolen_part_stmt_pos(pa, 1200, 1300)
		tr.finish_stolen_part(pa, [diag.Diagnostic{
			file_name: 'x.ts'
			start:     1200
			length:    1
			code:      2322
			message:   'from_p1'
		}], false)
		tr.finish_stolen_part(pb, [diag.Diagnostic{
			file_name: 'x.ts'
			start:     600
			length:    1
			code:      2322
			message:   'from_p2'
		}], true)
	}(mut tracker, p1, p2)

	_, merged, recheck := tracker.end_file_with_diags(0)
	th.wait()
	assert recheck
	assert merged.len == 2
	assert merged[0].start == 600 && merged[0].message == 'from_p2'
	assert merged[1].start == 1200 && merged[1].message == 'from_p1'
}

fn test_p1_multi_worker_medium_files_match_single_threaded() {
	mut files := []P1File{cap: 16}
	for i in 0 .. 16 {
		src := p1_make_medium_file_src('m_${i}', 55)
		assert src.len >= 1024 && src.len < 4096
		files << P1File{
			name: 'mod_${i}.ts'
			src:  src
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	atoms, sfs, bfs, env := p1_build_env(files, opts)
	defer {
		p1_free_env(atoms, sfs, bfs, env)
	}
	st := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	d4 := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .parallel
		checker_count:         4
		has_explicit_checkers: true
	})
	f8 := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         8
		has_explicit_checkers: true
	})
	st_sigs := p1_diag_sigs(st.diagnostics)
	assert st_sigs.len > 0
	assert p1_diag_sigs(d4.diagnostics) == st_sigs
	assert p1_diag_sigs(f8.diagnostics) == st_sigs
}
