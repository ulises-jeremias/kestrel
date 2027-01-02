module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import time

struct P27EnvHandle {
mut:
	env   &checker.ProgramEnv
	plan  &checker.SccReleasePlan
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	atoms &mem.AtomTable
}

fn (mut h P27EnvHandle) free() {
	h.env.free()
	h.plan.free()
	$if !gcboehm ? {
		unsafe {
			free(h.plan)
		}
	}
	for bf_ptr in h.bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in h.sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	h.atoms.free()
	$if !gcboehm ? {
		unsafe {
			free(h.env)
			free(h.atoms)
		}
	}
}

fn p27_make_one_hop_env(n int, sparse_fid bool) P27EnvHandle {
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict:  .ts_true
		no_emit: .ts_true
	}
	mut sfs := []&ast.SourceFileData{cap: n}
	mut bfs := []&binder.BoundFile{cap: n}
	mut resolved := map[u64]mem.FileId{}
	mut edge_offs := []int{len: n + 1}
	mut edge_dsts := []int{}
	mut releasable := []bool{len: n, init: true}
	mut pinned := []bool{len: n}
	fid_base := if sparse_fid { u32(100_000) } else { u32(1) }
	for i in 0 .. n {
		is_decl := i == 2
		src := if i == 0 {
			'import "zod";\nexport const v0 = 1;\n'
		} else if i == 1 || i == 2 {
			'import { v0 } from "./f0";\nexport const v${i} = v0;\n'
		} else {
			'export const x${i} = ${i};\n'
		}
		fname := if is_decl { 'f${i}.d.ts' } else { 'f${i}.ts' }
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = if sparse_fid && i == 0 {
			mem.FileId(1_000_000)
		} else {
			mem.FileId(fid_base + u32(i))
		}
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		edge_offs[i] = edge_dsts.len
		if i == 1 || i == 2 {
			edge_dsts << 0
			target_fid := sfs[0].file_id
			for imp in sf_ptr.imports {
				resolved[(u64(sf_ptr.file_id) << 32) | u64(imp)] = target_fid
			}
			// Duplicate edge for same file should only promote once (+4000, not +8000).
			if i == 1 && sf_ptr.imports.len > 0 {
				resolved[(u64(sf_ptr.file_id) << 32) | (u64(sf_ptr.imports[0]) + 1)] = target_fid
			}
		}
	}
	edge_offs[n] = edge_dsts.len
	env := checker.build_program_env(sfs, bfs, opts, resolved)
	plan := checker.build_scc_release_plan(n, edge_offs, edge_dsts, releasable, pinned)
	return P27EnvHandle{
		env:   env
		plan:  plan
		sfs:   sfs
		bfs:   bfs
		atoms: atoms
	}
}

fn test_facts_waits_past_50ms_and_acquires_on_publish() {
	mut fw := checker.new_facts_in_work()
	cancel := mem.new_cancel_token()
	fact := u64(0x12345)
	me1 := u64(1) << 40
	me2 := u64(2) << 40
	assert fw.begin(fact, me1, cancel) == true
	th := spawn fn (mut f checker.FactsInWork, k u64, m u64, tok &mem.CancelToken) (bool, i64) {
		t0 := time.ticks()
		got := f.begin(k, m, tok)
		return got, time.ticks() - t0
	}(mut fw, fact, me2, cancel)
	time.sleep(120 * time.millisecond)
	fw.end(fact, false)
	got, elapsed := th.wait()
	assert got == true
	assert elapsed >= 100
	assert elapsed < 2000
	fw.end(fact, false)
	fw.free()
	$if !gcboehm ? {
		unsafe {
			free(fw)
			free(cancel)
		}
	}
}

fn test_facts_private_wakes_without_reclaiming() {
	mut fw := checker.new_facts_in_work()
	cancel := mem.new_cancel_token()
	fact := u64(0x23456)
	me1 := u64(1) << 40
	me2 := u64(2) << 40
	assert fw.begin(fact, me1, cancel) == true
	th := spawn fn (mut f checker.FactsInWork, k u64, m u64, tok &mem.CancelToken) (bool, i64) {
		t0 := time.ticks()
		got := f.begin(k, m, tok)
		return got, time.ticks() - t0
	}(mut fw, fact, me2, cancel)
	time.sleep(80 * time.millisecond)
	fw.end(fact, true)
	got, elapsed := th.wait()
	assert got == false
	assert elapsed >= 60
	assert elapsed < 2000
	fw.free()
	$if !gcboehm ? {
		unsafe {
			free(fw)
			free(cancel)
		}
	}
}

fn test_facts_cycle_breaks_quickly() {
	mut fw := checker.new_facts_in_work()
	cancel := mem.new_cancel_token()
	fact_a := u64(0x34567)
	fact_b := u64(0x45678)
	me1 := u64(1) << 40
	me2 := u64(2) << 40
	assert fw.begin(fact_a, me1, cancel) == true
	assert fw.begin(fact_b, me2, cancel) == true
	t0 := time.ticks()
	th1 := spawn fn (mut f checker.FactsInWork, mine u64, other u64, m u64, tok &mem.CancelToken) bool {
		time.sleep(10 * time.millisecond)
		got := f.begin(other, m, tok)
		f.end(mine, false)
		return got
	}(mut fw, fact_a, fact_b, me1, cancel)
	th2 := spawn fn (mut f checker.FactsInWork, mine u64, other u64, m u64, tok &mem.CancelToken) bool {
		time.sleep(10 * time.millisecond)
		got := f.begin(other, m, tok)
		f.end(mine, false)
		return got
	}(mut fw, fact_b, fact_a, me2, cancel)
	got1 := th1.wait()
	got2 := th2.wait()
	elapsed := time.ticks() - t0
	// At least one worker must break the cycle via is_circle; the other may then
	// legitimately acquire the released slot if it wakes after end().
	assert !got1 || !got2
	assert elapsed < 1000
	if got1 {
		fw.end(fact_b, false)
	}
	if got2 {
		fw.end(fact_a, false)
	}
	fw.free()
	$if !gcboehm ? {
		unsafe {
			free(fw)
			free(cancel)
		}
	}
}

fn test_one_hop_pairs_dense_and_sparse_and_dedup() {
	n := 2050
	for sparse in [false, true] {
		mut h := p27_make_one_hop_env(n, sparse)
		mut q := checker.new_file_queue_with_plan(h.env, 4, h.plan)
		assert q.remaining_files_estimate() == n
		first := q.next() or {
			assert false
			-1
		}
		assert first == 1
		q.done(first)
		// Declaration file f2.d.ts also imports f0, so it blocks f0 until popped,
		// and must NOT be promoted to heavy (+4000).
		mut saw_decl := false
		mut saw_heavy_early := false
		for _ in 0 .. n {
			assert q.top_ready_weight() < u64(4000)
			idx := q.next() or {
				assert false
				-1
			}
			if idx == 0 {
				saw_heavy_early = true
			}
			q.done(idx)
			if idx == 2 {
				saw_decl = true
				break
			}
		}
		assert saw_decl == true
		assert saw_heavy_early == false
		assert q.top_ready_weight() >= u64(16000)
		heavy_idx := q.next() or {
			assert false
			-1
		}
		assert heavy_idx == 0
		q.done(heavy_idx)
		q.free()
		$if !gcboehm ? {
			unsafe {
				free(q)
			}
		}
		h.free()
	}
}
