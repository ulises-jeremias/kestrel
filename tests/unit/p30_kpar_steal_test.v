module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync
import time

fn p30_make_synthetic_env(count int, fid_step u32, heavy_idx int, opts tsmod.CompilerOptions) (&checker.ProgramEnv, []&ast.SourceFileData, []&binder.BoundFile, &mem.AtomTable, &checker.SccReleasePlan) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: count}
	mut bfs := []&binder.BoundFile{cap: count}
	mut resolved_imports := map[u64]mem.FileId{}
	mut edge_offs := []int{len: count + 1}
	mut edge_dsts := []int{}

	for i in 0 .. count {
		name := '/p30/f_${i}.ts'
		mut src := 'export const v${i}: number = ${i};\n'
		if i > 0 && i == heavy_idx {
			// Make one file substantially heavier so straggler-first tail pull triggers clearly.
			mut parts := []string{cap: 160}
			parts << "import { v0 } from './f_0';\n"
			for k in 0 .. 150 {
				parts << 'export const h_${k}: number = v0 + ${k};\n'
			}
			src = parts.join('')
			unsafe {
				parts.free()
			}
		} else if i > 0 && i % 4 == 0 {
			src = "import { v0 } from './f_0';\nexport const v${i}: number = v0 + ${i};\n"
		}
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(u32(i + 1) * fid_step)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}

	for i, sf in sfs {
		edge_offs[i] = edge_dsts.len
		if i > 0 && sf.imports.len > 0 {
			resolved_imports[(u64(sf.file_id) << 32) | u64(sf.imports[0])] = sfs[0].file_id
			edge_dsts << 0
		}
	}
	edge_offs[count] = edge_dsts.len
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	plan := checker.build_scc_release_plan(count, edge_offs, edge_dsts, []bool{len: count, init: true}, []bool{len: count})
	unsafe {
		edge_offs.free()
		edge_dsts.free()
	}
	return env, sfs, bfs, atoms, plan
}

fn p30_free_synthetic(mut env checker.ProgramEnv, sfs []&ast.SourceFileData, bfs []&binder.BoundFile, mut atoms mem.AtomTable, mut plan checker.SccReleasePlan) {
	plan.free()
	$if !gcboehm ? {
		unsafe {
			free(plan)
		}
	}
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
}

fn test_facts_skips_ta_and_sig_but_coordinates_sym_rm_ret() {
	mut fw := checker.new_facts_in_work()
	cancel := mem.new_cancel_token()
	me1 := u64(1) << 40
	me2 := u64(2) << 40

	// Type alias (tag 2: bit 39) and signature decl (tag 4: 3 << 38) must return false
	// immediately without locking or blocking concurrent workers.
	ta_fact := u64(0x1234) | (u64(1) << 39)
	sig_fact := (u64(3) << 38) | (u64(7) << 22) | u64(0x42)
	assert fw.begin(ta_fact, me1, cancel) == false
	assert fw.begin(ta_fact, me2, cancel) == false
	assert fw.begin(sig_fact, me1, cancel) == false
	assert fw.begin(sig_fact, me2, cancel) == false

	// sym (tag 0), rm (tag 1: bit 38), and ret (tag 3: 5 << 37) must still coordinate.
	sym_fact := u64(0x2345)
	rm_fact := u64(0x3456) | (u64(1) << 38)
	ret_fact := (u64(5) << 37) | (u64(9) << 22) | u64(0x55)
	for fact in [sym_fact, rm_fact, ret_fact] {
		assert fw.begin(fact, me1, cancel) == true
		th := spawn fn (mut f checker.FactsInWork, k u64, m u64, tok &mem.CancelToken) (bool, i64) {
			t0 := time.ticks()
			got := f.begin(k, m, tok)
			return got, time.ticks() - t0
		}(mut fw, fact, me2, cancel)
		time.sleep(30 * time.millisecond)
		fw.end(fact, false)
		got, elapsed := th.wait()
		assert got == true
		assert elapsed >= 15
		assert elapsed < 2000
		fw.end(fact, false)
	}

	fw.free()
	$if !gcboehm ? {
		unsafe {
			free(fw)
			free(cancel)
		}
	}
}

fn test_file_queue_fid_dense_and_sparse_zero_lost_zero_dup() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	for fid_step in [u32(1), u32(100)] {
		n := 220
		mut env, sfs, bfs, mut atoms, mut plan := p30_make_synthetic_env(n, fid_step,
			n - 1, opts)
		mut q := checker.new_file_queue_with_top_down_for_test(env, 8, plan)
		mut counts := []int{len: n}
		mut mu := sync.new_mutex()
		mut threads := []thread{cap: 6}
		for _ in 0 .. 6 {
			threads << spawn fn (mut fq checker.FileQueue, mut cnts []int, mut m sync.Mutex) {
				mut batch := [4]int{}
				for {
					nb := fq.next_batch(mut batch)
					if nb == 0 {
						break
					}
					m.lock()
					for bi in 0 .. nb {
						cnts[batch[bi]]++
					}
					m.unlock()
					fq.done_batch(&batch[0], nb)
				}
			}(mut q, mut counts, mut mu)
		}
		for th in threads {
			th.wait()
		}
		for i in 0 .. n {
			assert counts[i] == 1, 'fid_step=${fid_step} file ${i} dispatched ${counts[i]} times'
		}
		unsafe {
			counts.free()
		}
		q.free()
		$if !gcboehm ? {
			unsafe {
				free(q)
			}
		}
		p30_free_synthetic(mut env, sfs, bfs, mut atoms, mut plan)
	}
}

fn test_file_queue_top_down_tail_straggler_pull() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	n := 210
	heavy_idx := n - 1
	mut env, sfs, bfs, mut atoms, mut plan := p30_make_synthetic_env(n, 1, heavy_idx,
		opts)
	// Drain with 8 threads until remaining enters the tail (< 8 * 8 = 64).
	mut q := checker.new_file_queue_with_top_down_for_test(env, 8, plan)
	mut seen := []int{len: n}
	mut heavy_rem := -1
	mut batch := [4]int{}
	mut dispatched := 0
	for {
		rem_before := n - dispatched
		nb := q.next_batch(mut batch)
		if nb == 0 {
			break
		}
		for bi in 0 .. nb {
			idx := batch[bi]
			seen[idx]++
			if idx == heavy_idx {
				heavy_rem = rem_before
			}
		}
		dispatched += nb
		q.done_batch(&batch[0], nb)
	}
	assert dispatched == n
	assert heavy_rem >= 16, 'expected heavy file pulled before final straggler tail, got heavy_rem=${heavy_rem}'
	// Must have been pulled cleanly once (and never lost or double-dispatched).
	for i in 0 .. n {
		assert seen[i] == 1
	}
	unsafe {
		seen.free()
	}
	q.free()
	$if !gcboehm ? {
		unsafe {
			free(q)
		}
	}
	p30_free_synthetic(mut env, sfs, bfs, mut atoms, mut plan)
}

fn test_try_steal_long_part_preserves_65536_stmt_floor() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	n := 210
	mut env, sfs, bfs, mut atoms, mut plan := p30_make_synthetic_env(n, 1, 10, opts)
	mut q := checker.new_file_queue_with_top_down_for_test(env, 8, plan)
	mut tracker := checker.new_file_part_tracker(8)
	tracker.set_env(env)
	tracker.set_queue(q)
	// Use real statement nodes from the heavy file (151 stmts -> tot_c ~38656 < 65536).
	stmts := env.files[10].statement_nodes()
	assert stmts.len >= 140
	_ = tracker.begin_file_stmts(0, 10, stmts) or {
		panic('expected active stmt slot')
	}
	// Sub-65536 stmts job must still be declined while rem_files > 2 (matches pr3b).
	declined := tracker.try_steal_long_part(0, 0, 8)
	assert declined == none

	extra, _ := tracker.end_file_stmts(0)
	unsafe {
		extra.free()
		stmts.free()
	}
	tracker.free()
	q.free()
	$if !gcboehm ? {
		unsafe {
			free(tracker)
			free(q)
		}
	}
	p30_free_synthetic(mut env, sfs, bfs, mut atoms, mut plan)
}

fn test_park_or_exit_worker_wakeup_and_done() {
	mut tracker := checker.new_file_part_tracker(2)
	cancel := mem.new_cancel_token()
	th := spawn fn (mut t checker.FilePartTracker, tok &mem.CancelToken) (bool, u64) {
		return t.park_or_exit_worker(0, tok, 1)
	}(mut tracker, cancel)
	time.sleep(25 * time.millisecond)
	tracker.signal_all_done()
	cont, _ := th.wait()
	assert cont == false
	tracker.free()
	$if !gcboehm ? {
		unsafe {
			free(tracker)
			free(cancel)
		}
	}
}
