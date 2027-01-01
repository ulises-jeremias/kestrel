module main

import os
import src.checker
import src.mem
import strconv
import time

fn smaps_has_nohuge_flag(addr u64) ?bool {
	smaps := os.read_file('/proc/self/smaps') or { return none }
	lines := smaps.split_into_lines()
	mut in_range := false
	for line in lines {
		if line.len > 0 && !line[0].is_space() {
			dash := line.index('-') or { continue }
			sp := line.index(' ') or { continue }
			if sp <= dash {
				continue
			}
			lo := strconv.parse_uint(line[..dash], 16, 64) or { continue }
			hi := strconv.parse_uint(line[dash + 1..sp], 16, 64) or { continue }
			in_range = addr >= lo && addr < hi
		} else if in_range && line.starts_with('VmFlags:') {
			flags := line['VmFlags:'.len..].trim_space().split(' ')
			return 'nh' in flags
		}
	}
	return none
}

fn test_p24a_selective_nohuge_tiers() {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	// Small/medium repo (<= 600K): entire arena stays MADV_NOHUGEPAGE.
	mut st_sm := checker.new_type_store_sized(true, atoms, 250_000)
	if !isnil(st_sm.arena_base) {
		assert (u64(st_sm.types.base) & (mem.thp_page_bytes - 1)) == 0
		if nh := smaps_has_nohuge_flag(u64(st_sm.types.base)) {
			assert nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_sm.type_extras.base)) {
			assert nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_sm.mappers.base)) {
			assert nh
		}
	}
	st_sm.free()
	unsafe {
		free(st_sm)
	}

	// Large repo (600K < size_hint <= 900K): 5 primary dense slabs drop VM_NOHUGEPAGE;
	// sparse and secondary slabs keep VM_NOHUGEPAGE.
	mut st_lg := checker.new_type_store_sized(true, atoms, 720_000)
	if !isnil(st_lg.arena_base) {
		assert (u64(st_lg.types.base) & (mem.thp_page_bytes - 1)) == 0
		assert (u64(st_lg.mappers.base) & (mem.thp_page_bytes - 1)) == 0
		if nh := smaps_has_nohuge_flag(u64(st_lg.types.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_lg.signatures.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_lg.members.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_lg.type_extras.base)) {
			assert nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_lg.mappers.base)) {
			assert nh
		}
	}
	st_lg.free()
	unsafe {
		free(st_lg)
	}

	// XL repo (> 900K): 5 primary + 9 dense secondary slabs drop VM_NOHUGEPAGE;
	// sparse slabs (type_extras, indices, alias_insts, etc.) keep VM_NOHUGEPAGE.
	mut st_xl := checker.new_type_store_sized(true, atoms, 1_000_000)
	if !isnil(st_xl.arena_base) {
		if nh := smaps_has_nohuge_flag(u64(st_xl.types.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.sig_params.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.members_ids.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.lazy_members.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.mappers.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.mapper_pairs.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.fn_types_by_sig.base)) {
			assert !nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.type_extras.base)) {
			assert nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.indices.base)) {
			assert nh
		}
		if nh := smaps_has_nohuge_flag(u64(st_xl.alias_insts.base)) {
			assert nh
		}
	}
	st_xl.free()
	unsafe {
		free(st_xl)
	}
}

fn park_helper_worker(mut t checker.FilePartTracker, cancel &mem.CancelToken) bool {
	cont, _ := t.park_or_exit(0, cancel)
	return cont
}

fn test_p24a_park_or_exit_cancel_and_done() {
	mut t := checker.new_file_part_tracker(2)
	mut ct := mem.new_cancel_token()
	defer {
		t.free()
		unsafe {
			free(t)
		}
	}
	th := spawn park_helper_worker(mut t, ct)
	time.sleep(2 * time.millisecond)
	t0 := time.sys_mono_now()
	ct.cancel()
	cont := th.wait()
	elapsed_ms := f64(time.sys_mono_now() - t0) / 1e6
	assert !cont
	assert elapsed_ms < 50.0
	ct.free()
	unsafe {
		free(ct)
	}
}
