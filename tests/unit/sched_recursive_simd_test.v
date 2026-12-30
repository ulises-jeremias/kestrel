module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct SchedSimdEqCtx {
mut:
	target u32
	calls  int
}

fn sched_simd_eq_cb(raw voidptr, existing u32) bool {
	mut ctx := unsafe { &SchedSimdEqCtx(raw) }
	ctx.calls++
	return existing == ctx.target
}

fn sched_simd_make_diag(start int, code int, msg string) diag.Diagnostic {
	return diag.Diagnostic{
		file_name: 'big.ts'
		start:     start
		length:    1
		code:      code
		message:   msg
	}
}

fn test_recursive_steal_part_splits_largest_and_respects_min_bytes() {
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
	tracker.begin_file(0, 0, 1000)

	// Split 1: [0, 1000) -> owner [0, 500), helper0 [500, 1000)
	p1 := tracker.steal_part(250) or {
		assert false
		return
	}
	assert p1.file_idx == 0
	assert p1.start_pos == 500
	assert p1.end_pos == 1000

	// Split 2: largest is 500 (owner [0, 500)) -> owner [0, 250), helper1 [250, 500)
	p2 := tracker.steal_part(250) or {
		assert false
		return
	}
	assert p2.start_pos == 250
	assert p2.end_pos == 500

	// Split 3: largest is helper0 [500, 1000) -> recursive split into [500, 750) and helper2 [750, 1000)!
	p3 := tracker.steal_part(250) or {
		assert false
		return
	}
	assert p3.start_pos == 750
	assert p3.end_pos == 1000

	// All 4 ranges are now 250 bytes, so min_bytes=251 returns none while min_bytes=250 splits further.
	assert tracker.steal_part(251) == none
	// Helper0 saw its end shrink to 750 when helper2 stole [750, 1000).
	assert tracker.advance_stolen_part_pos(p1, 749)
	assert !tracker.advance_stolen_part_pos(p1, 750)

	// Advancing owner to 200 leaves only 50 bytes on owner; next split targets a 250-byte helper.
	tracker.advance_file_pos(0, 200)
	p4 := tracker.steal_part(200) or {
		assert false
		return
	}
	assert p4.end_pos - p4.start_pos == 125

	// Finish in reverse/out-of-order and verify deterministic ascending start_pos diagnostic merge.
	tracker.finish_stolen_part(p4, [sched_simd_make_diag(p4.start_pos, 1004, 'p4')], false)
	tracker.finish_stolen_part(p3, [sched_simd_make_diag(p3.start_pos, 1003, 'p3')], true)
	tracker.finish_stolen_part(p1, [sched_simd_make_diag(p1.start_pos, 1001, 'p1')], false)
	tracker.finish_stolen_part(p2, [sched_simd_make_diag(p2.start_pos, 1002, 'p2')], false)
	// Double finish is ignored cleanly.
	tracker.finish_stolen_part(p2, [sched_simd_make_diag(999, 9999, 'dup')], false)

	owner_end, merged, recheck := tracker.end_file_with_diags(0)
	assert owner_end == 250
	assert recheck
	assert merged.len == 4
	for i in 1 .. merged.len {
		assert merged[i - 1].start <= merged[i].start
	}
}

fn test_recursive_steal_part_picks_largest_slot_and_concurrent_finish() {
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
	tracker.begin_file(0, 0, 400)
	tracker.begin_file(1, 1, 2000)

	// Must pick slot 1 (largest remaining byte range across all slots).
	p1 := tracker.steal_part(200) or {
		assert false
		return
	}
	assert p1.file_idx == 1
	assert p1.start_pos == 1000
	assert p1.end_pos == 2000

	p2 := tracker.steal_part(200) or {
		assert false
		return
	}
	assert p2.file_idx == 1
	assert p2.start_pos == 500
	assert p2.end_pos == 1000

	// Concurrent finish while owner waits in end_file_with_diags.
	th := spawn fn (mut tr checker.FilePartTracker, pa checker.StolenPart, pb checker.StolenPart) {
		tr.finish_stolen_part(pb, [sched_simd_make_diag(pb.start_pos, 2, 'b')], false)
		tr.finish_stolen_part(pa, [sched_simd_make_diag(pa.start_pos, 1, 'a')], true)
	}(mut tracker, p1, p2)

	owner_end, merged, recheck := tracker.end_file_with_diags(1)
	th.wait()
	assert owner_end == 500
	assert recheck
	assert merged.len == 2
	assert merged[0].start == 500
	assert merged[1].start == 1000
	assert tracker.end_file(0) == 400
}

fn test_long_part_allows_huge_stmts_above_rem_files_threads() {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: 12}
	mut bfs := []&binder.BoundFile{cap: 12}
	opts := tsmod.CompilerOptions{
		no_lib: .ts_true
	}
	for i in 0 .. 12 {
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: 'f_${i}.ts'
			path:      'f_${i}.ts'
		}, 'export const x_${i}: number = ${i};\n', .ts, atoms, unsafe { nil })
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
	mut queue := checker.new_file_queue(env, 8)
	_ = queue.next() or {
		assert false
		return
	}
	// rem_files == 11 (> threads 8). Huge stmts job (300 * 256 = 76800 >= 65536) must still steal.
	assert queue.remaining_files_estimate() == 11
	mut tracker := checker.new_file_part_tracker(8)
	tracker.set_queue(queue)
	mut stmts := []mem.NodeId{cap: 300}
	for i in 0 .. 300 {
		stmts << mem.NodeId(i + 1)
	}
	_ = tracker.begin_file_stmts(0, 0, stmts) or {
		assert false
		return
	}
	mut stolen := tracker.try_steal_long_part(queue.remaining_cost_estimate(), queue.top_ready_weight(),
		8) or {
		assert false, 'expected huge stmts steal even when rem_files > threads'
		return
	}
	assert stolen.kind == .stmts
	tracker.finish_stolen_stmts(mut stolen.stmt_job.slot, [], false)
	_, _ = tracker.end_file_stmts(0)
	tracker.free_extra_part_slots()
	tracker.free()
	queue.free()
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
	$if !gcboehm ? {
		unsafe {
			free(tracker)
			free(queue)
		}
	}
}

fn test_shared_handle_set_simd_hash_filter_hits_misses_collisions_sentinels() {
	mut set := mem.new_shared_handle_set_with_cap(16)
	defer {
		set.free()
	}

	// Colliding hashes (same u32 hash -> long linear probe chain crossing multiple 4-slot windows
	// and exercising hash 1 / hash 2 sentinel distinction).
	for h in [u32(0), u32(1), u32(2), u32(0xdeadbeef)] {
		for k in u32(1) .. u32(12) {
			id := (h & 0xff) * 100 + k + 1
			assert set.insert(h, id)
		}
	}
	set.reclaim_retired()

	// Every inserted entry must be found with minimal/exact eq callbacks only on matching hash.
	for h in [u32(0), u32(1), u32(2), u32(0xdeadbeef)] {
		for k in u32(1) .. u32(12) {
			id := (h & 0xff) * 100 + k + 1
			mut ctx := SchedSimdEqCtx{
				target: id
			}
			assert set.find_ctx(h, voidptr(&ctx), sched_simd_eq_cb) == id
			assert ctx.calls >= 1 && ctx.calls <= 11
		}
		// Absent id sharing the same hash must return 0.
		mut miss_ctx := SchedSimdEqCtx{
			target: 999999
		}
		assert set.find_ctx(h, voidptr(&miss_ctx), sched_simd_eq_cb) == 0
	}

	// Unrelated hash misses must not match any valid entry.
	for h in [u32(3), u32(0x12345678), u32(0xffffffff)] {
		mut ctx := SchedSimdEqCtx{
			target: 102
		}
		assert set.find_ctx(h, voidptr(&ctx), sched_simd_eq_cb) == 0
	}

	// Force heavy shard growth across many distinct hashes to exercise probe tails and tail fallback.
	for i in u32(1) .. u32(600) {
		h := i * u32(0x9e3779b9)
		assert set.insert(h, 5000 + i)
	}
	set.reclaim_retired()
	for i in u32(1) .. u32(600) {
		h := i * u32(0x9e3779b9)
		mut ctx := SchedSimdEqCtx{
			target: 5000 + i
		}
		assert set.find_ctx(h, voidptr(&ctx), sched_simd_eq_cb) == 5000 + i
		assert ctx.calls == 1
	}
	// Missing lookup with target hash differing from neighbors invokes 0 false eq calls.
	for i in u32(600) .. u32(700) {
		h := i * u32(0x9e3779b9)
		mut ctx := SchedSimdEqCtx{
			target: 90000
		}
		assert set.find_ctx(h, voidptr(&ctx), sched_simd_eq_cb) == 0
		assert ctx.calls == 0
	}
}

struct SimdSetStressCtx {
mut:
	set      &mem.SharedHandleSet
	failures u64
}

fn simd_set_stress_worker(tid int, mut st SimdSetStressCtx) {
	for i in 0 .. 1500 {
		id := u32(tid * 2000 + i + 1)
		// Mix shared-hash collisions (every 8th item) and distinct hashes to stress 4-slot filter + growth.
		h := if (i & 7) == 0 { u32(tid & 3) } else { id * u32(0x85ebca6b) }
		assert st.set.insert(h, id)
		mut ctx := SchedSimdEqCtx{
			target: id
		}
		if st.set.find_ctx(h, voidptr(&ctx), sched_simd_eq_cb) != id {
			mem.atomic_fetch_add_rlx_u64(&st.failures, 1)
		}
		if (i & 127) == 127 {
			st.set.reclaim_retired()
		}
	}
}

fn test_shared_handle_set_simd_hash_filter_concurrent_race() {
	mut set := mem.new_shared_handle_set_with_cap(16)
	mut st := &SimdSetStressCtx{
		set: set
	}
	mut threads := []thread{cap: 4}
	for tid in 0 .. 4 {
		threads << spawn simd_set_stress_worker(tid, mut st)
	}
	for th in threads {
		th.wait()
	}
	set.reclaim_retired()
	assert st.failures == 0
	assert set.count() == 6000
	set.free()
	$if !gcboehm ? {
		unsafe {
			free(set)
			free(st)
		}
	}
}
