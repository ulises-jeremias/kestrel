module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import time

$if gcboehm ? {
	fn C.GC_gcollect()
}

struct P26EnvHandle {
mut:
	env   &checker.ProgramEnv
	plan  &checker.SccReleasePlan
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	atoms &mem.AtomTable
}

fn (mut h P26EnvHandle) free() {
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

fn p26_make_min_env(n int, with_heavy_edge bool) P26EnvHandle {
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
	for i in 0 .. n {
		src := if with_heavy_edge && i == 0 {
			'import "zod";\nexport const v0 = 1;\n'
		} else if with_heavy_edge && i == 1 {
			'import { v0 } from "./f0";\nexport const v1 = v0;\n'
		} else {
			'export const x${i} = ${i};\n'
		}
		fname := 'f${i}.ts'
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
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
		edge_offs[i] = edge_dsts.len
		if with_heavy_edge && i == 1 {
			edge_dsts << 0
			for imp in sf_ptr.imports {
				resolved[(u64(sf_ptr.file_id) << 32) | u64(imp)] = mem.FileId(1)
			}
		}
	}
	edge_offs[n] = edge_dsts.len
	env := checker.build_program_env(sfs, bfs, opts, resolved)
	plan := checker.build_scc_release_plan(n, edge_offs, edge_dsts, releasable, pinned)
	return P26EnvHandle{
		env:   env
		plan:  plan
		sfs:   sfs
		bfs:   bfs
		atoms: atoms
	}
}

fn test_scc_plan_registry_grows_and_gc_roots() {
	total := 140
	mut envs := []&checker.ProgramEnv{cap: total}
	mut plans := []&checker.SccReleasePlan{cap: total}
	for _ in 0 .. total {
		env := &checker.ProgramEnv{}
		plan := checker.build_scc_release_plan(1, [0, 0], []int{}, [true], [false])
		assert plan.scc_count == 1
		assert plan.file_count == 1
		envs << env
		plans << plan
		checker.register_scc_release_plan(env, plan)
	}
	$if gcboehm ? {
		C.GC_gcollect()
	}
	for i in 0 .. total {
		assert checker.clear_scc_release_plan(envs[i]) == true
		assert checker.clear_scc_release_plan(envs[i]) == false
	}
	for i in 0 .. total {
		mut p := plans[i]
		p.free()
		$if !gcboehm ? {
			unsafe {
				free(p)
				free(envs[i])
			}
		}
	}
}

fn test_top_down_skip_graph_fast_path_and_one_hop_heavy() {
	n := 2050
	mut h0 := p26_make_min_env(n, false)
	mut q0 := checker.new_file_queue_with_plan(h0.env, 4, h0.plan)
	assert q0.remaining_files_estimate() == n
	base_cost := q0.remaining_cost_estimate()
	q0.free()
	$if !gcboehm ? {
		unsafe {
			free(q0)
		}
	}
	h0.free()

	mut h1 := p26_make_min_env(n, true)
	mut q1 := checker.new_file_queue_with_plan(h1.env, 4, h1.plan)
	assert q1.remaining_files_estimate() == n
	heavy_cost := q1.remaining_cost_estimate()
	assert heavy_cost >= base_cost + u64(20000)
	// Top-down SCC queue yields importer f1 (in_deg==0, +4000 weight) before dependency f0 (+16000 weight).
	assert q1.top_ready_weight() >= u64(4000)
	first := q1.next() or {
		assert false
		-1
	}
	assert first == 1
	q1.done(first)
	assert q1.top_ready_weight() >= u64(16000)
	second := q1.next() or {
		assert false
		-1
	}
	assert second == 0
	q1.free()
	$if !gcboehm ? {
		unsafe {
			free(q1)
		}
	}
	h1.free()
}

fn test_park_or_exit_cancel_wakes() {
	mut tr := checker.new_file_part_tracker(2)
	mut cancel := mem.new_cancel_token()
	t0 := time.ticks()
	th := spawn fn (mut tracker checker.FilePartTracker, tok &mem.CancelToken) bool {
		cont, _ := tracker.park_or_exit(0, tok)
		return cont
	}(mut tr, cancel)
	time.sleep(2 * time.millisecond)
	cancel.cancel()
	cont := th.wait()
	elapsed := time.ticks() - t0
	assert cont == false
	assert elapsed < 500
	tr.free_extra_part_slots()
	tr.free()
	$if !gcboehm ? {
		unsafe {
			free(tr)
			free(cancel)
		}
	}
}
