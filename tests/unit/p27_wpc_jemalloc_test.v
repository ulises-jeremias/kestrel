module main

import src.mem
import os

fn test_p27_wpc_compact_arena_cap_uses_opt_narenas() {
	// With je_conf.h setting opt.narenas:8, jemalloc 5.4 reports arenas.narenas == 9.
	// Compact pinning must stay disabled for opt.narenas <= 8 so jemalloc's native
	// contention-aware chooser can use all 8 auto arenas without stranding arena.8
	// or eagerly dirtying arena.0.
	assert mem.compact_arena_cap_for_opt_narenas(0) == 0
	assert mem.compact_arena_cap_for_opt_narenas(1) == 0
	assert mem.compact_arena_cap_for_opt_narenas(4) == 0
	assert mem.compact_arena_cap_for_opt_narenas(8) == 0
	assert mem.compact_arena_cap_for_opt_narenas(9) == 8
	assert mem.compact_arena_cap_for_opt_narenas(12) == 8
	assert mem.compact_arena_cap_for_opt_narenas(48) == 8
}

fn test_p27_wpc_compact_arena_slot_handles_non_pow2_caps() {
	assert mem.compact_arena_slot(0, 0) == 0
	assert mem.compact_arena_slot(7, 0) == 0

	// Power-of-2 cap (8): full cycle 0..7
	for i in u64(0) .. u64(16) {
		assert mem.compact_arena_slot(i, 8) == u32(i % 8)
	}

	// Non-power-of-2 caps (10, 12): previous `idx & (cap - 1)` skipped most slots
	mut seen10 := [10]bool{}
	for i in u64(0) .. u64(20) {
		slot := mem.compact_arena_slot(i, 10)
		assert slot == u32(i % 10)
		seen10[slot] = true
	}
	for s in seen10 {
		assert s
	}

	mut seen12 := [12]bool{}
	for i in u64(0) .. u64(24) {
		slot := mem.compact_arena_slot(i, 12)
		assert slot == u32(i % 12)
		seen12[slot] = true
	}
	for s in seen12 {
		assert s
	}
}

fn test_p27_wpc_je_conf_preserves_pareto_optimum() {
	je_hdr := os.read_file('src/cli/je_conf.h') or { panic(err) }
	assert je_hdr.contains('narenas:8')
	assert je_hdr.contains('dirty_decay_ms:250')
	assert je_hdr.contains('muzzy_decay_ms:0')
	assert je_hdr.contains('thp:always')
	assert je_hdr.contains('metadata_thp:always')
	assert je_hdr.contains('lg_tcache_max:15')
}
