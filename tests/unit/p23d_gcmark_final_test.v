module main

import os
import src.fs
import src.mem
import src.module as tsmod
import src.program

$if gcboehm ? {
	fn C.GC_gcollect()
}

fn p23d_gc_churn(rounds int) {
	$if gcboehm ? {
		for r in 0 .. rounds {
			mut junk := []string{cap: 64}
			for j in 0 .. 64 {
				junk << 'p23d_gc_churn_${r}_${j}_xxxxxxxxxxxxxxxxxxxxxxxx'
			}
			if r % 2 == 0 {
				C.GC_gcollect()
			}
		}
		C.GC_gcollect()
	} $else {
		_ = rounds
	}
}

fn p23d_eq_cb(ctx voidptr, id u32) bool {
	return id == *unsafe { &u32(ctx) }
}

fn p23d_alloc_cb(ctx voidptr) u32 {
	return *unsafe { &u32(ctx) }
}

fn p23d_pair_create_cb(ctx voidptr) u32 {
	return *unsafe { &u32(ctx) }
}

struct P23dSetWorkerArgs {
mut:
	hs     &mem.SharedHandleSet = unsafe { nil }
	tid    u32
	n_keys u32
}

fn p23d_set_worker(mut args P23dSetWorkerArgs) {
	for i in u32(1) .. args.n_keys + 1 {
		id := args.tid * 10000 + i
		hash := id * u32(2654435761)
		mut val := id
		got := args.hs.find_or_insert_ctx(hash, unsafe { voidptr(&val) }, p23d_eq_cb,
			p23d_alloc_cb)
		assert got == id
		assert args.hs.contains(hash, id)
		if i % 256 == 0 {
			args.hs.reclaim_retired()
		}
	}
}

struct P23dPairWorkerArgs {
mut:
	pm     &mem.SharedPairMap = unsafe { nil }
	tid    u64
	n_keys u64
}

fn p23d_pair_worker(mut args P23dPairWorkerArgs) {
	for i in u64(1) .. args.n_keys + 1 {
		key := (args.tid * 10000 + i) * u64(11400714819323198485)
		val := u32(args.tid * 10000 + i)
		mut v := val
		got := args.pm.reserve_or_get(key, unsafe { voidptr(&v) }, p23d_pair_create_cb)
		assert got == val
		assert (args.pm.get(key) or { u32(0) }) == val
		if i % 256 == 0 {
			args.pm.reclaim_retired()
		}
	}
}

fn test_p23d_shared_set_and_pair_cold_retirement_gc_safety() {
	mut hs := mem.new_shared_handle_set_with_cap(16)
	defer {
		hs.free()
	}
	// Force multiple shard growths so SharedSetShardCold is allocated and populated.
	for i in u32(1) .. u32(3001) {
		mut val := i
		hash := i * u32(2654435761)
		assert hs.find_or_insert_ctx(hash, unsafe { voidptr(&val) }, p23d_eq_cb,
			p23d_alloc_cb) == i
	}
	p23d_gc_churn(8)
	assert hs.count() == 3000
	hs.shrink()
	p23d_gc_churn(4)
	hs.reclaim_retired()
	for i in u32(1) .. u32(3001) {
		mut val := i
		hash := i * u32(2654435761)
		assert hs.contains(hash, i)
		assert hs.find_ctx(hash, unsafe { voidptr(&val) }, p23d_eq_cb) == i
	}

	mut pm := mem.new_shared_pair_map_with_cap(16)
	defer {
		pm.free()
	}
	assert pm.insert_or_get(0, 101) == 101
	assert pm.insert_or_get(u64(0xffff_ffff_ffff_fffe), 202) == 202
	assert pm.insert_or_get(u64(0xffff_ffff_ffff_ffff), 303) == 303
	for i in u64(1) .. u64(3001) {
		key := i * u64(11400714819323198485)
		mut v := u32(i * 3)
		assert pm.reserve_or_get(key, unsafe { voidptr(&v) }, p23d_pair_create_cb) == v
	}
	p23d_gc_churn(8)
	assert pm.count() == 3003
	pm.shrink()
	p23d_gc_churn(4)
	pm.reclaim_retired()
	assert (pm.get(0) or { u32(0) }) == 101
	assert (pm.get(u64(0xffff_ffff_ffff_fffe)) or { u32(0) }) == 202
	assert (pm.get(u64(0xffff_ffff_ffff_ffff)) or { u32(0) }) == 303
	for i in u64(1) .. u64(3001) {
		key := i * u64(11400714819323198485)
		assert (pm.get(key) or { u32(0) }) == u32(i * 3)
	}
}

fn test_p23d_shared_set_and_pair_concurrent_cold_retirement() {
	mut hs := mem.new_shared_handle_set_with_cap(16)
	defer {
		hs.free()
	}
	mut s_args := []P23dSetWorkerArgs{len: 4}
	mut s_threads := []thread{cap: 4}
	for t in 0 .. 4 {
		s_args[t] = P23dSetWorkerArgs{
			hs:     hs
			tid:    u32(t + 1)
			n_keys: 1000
		}
		mut arg_ptr := unsafe { &s_args[t] }
		s_threads << spawn p23d_set_worker(mut arg_ptr)
	}
	s_threads.wait()
	hs.shrink()
	p23d_gc_churn(4)
	hs.reclaim_retired()
	assert hs.count() == 4000

	mut pm := mem.new_shared_pair_map_with_cap(16)
	defer {
		pm.free()
	}
	mut p_args := []P23dPairWorkerArgs{len: 4}
	mut p_threads := []thread{cap: 4}
	for t in 0 .. 4 {
		p_args[t] = P23dPairWorkerArgs{
			pm:     pm
			tid:    u64(t + 1)
			n_keys: 1000
		}
		mut arg_ptr := unsafe { &p_args[t] }
		p_threads << spawn p23d_pair_worker(mut arg_ptr)
	}
	p_threads.wait()
	pm.shrink()
	p23d_gc_churn(4)
	pm.reclaim_retired()
	assert pm.count() == 4000
}

fn test_p23d_program_local_seen_rehash_gc_safety() {
	// Entry imports 320 unique modules so drain_bfs_queue's local_seen
	// (UnmanagedPtrStrU8Set) rehashes past its initial 256-slot capacity
	// while holding pointers to GC-managed canon_path strings under gcboehm.
	tmp := os.join_path(os.temp_dir(), 'kestrel-p23d-unit-${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	src_dir := os.join_path(tmp, 'src')
	os.mkdir_all(src_dir) or { panic(err) }
	mut entry_lines := []u8{}
	for i in 0 .. 320 {
		mod_path := os.join_path(src_dir, 'mod_p23d_long_name_${i}.ts')
		os.write_file(mod_path, 'export const v${i}: number = ${i};\n') or { panic(err) }
		entry_lines << 'import { v${i} } from "./mod_p23d_long_name_${i}";\n'.bytes()
	}
	entry_lines << 'export const total: number = v0 + v319;\n'.bytes()
	entry_path := os.join_path(src_dir, 'entry.ts')
	os.write_file(entry_path, entry_lines.bytestr()) or { panic(err) }
	p23d_gc_churn(4)

	osfs := fs.new_os_fs_with_case(true)
	mut prog := program.create_program(program.ProgramOptions{
		root_names:    [entry_path]
		options:       tsmod.CompilerOptions{
			target:            .es2022
			module:            .esnext
			module_resolution: .bundler
			no_lib:            .ts_true
			no_emit:           .ts_true
			skip_lib_check:    .ts_true
			strict:            .ts_true
		}
		fsys:          osfs
		current_dir:   tmp
		skip_teardown: false
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(true)
	assert diags.len == 0, 'unexpected diagnostics (${diags.len}): ${diags}'
	assert prog.files.len == 321, 'expected 321 source files, got ${prog.files.len}'
}
