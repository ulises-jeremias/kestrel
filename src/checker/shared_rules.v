module checker

// ============================================================================
// SharedRules: Order-independence tracker for --fast shared-store checking.
// Flags any file whose diagnostics may depend on checker execution order
// (cycles, instantiation limits, shared-cache races) so fast_check cleanly
// re-checks only those files in deterministic order.
// ============================================================================

pub const no_reentry_depth = u32(0xffff_ffff)
pub const cycle_frame_cap = 128

pub const cycle_tag_sym = u8(1)
pub const cycle_tag_rds = u8(2)
pub const cycle_tag_rtn = u8(3)
pub const cycle_tag_rmt = u8(4)
pub const cycle_tag_inst = u8(5)
pub const cycle_tag_alias = u8(6)
pub const cycle_tag_sig = u8(7)

struct CycleFrame {
	key   u64
	depth u32
	aux   u32
	tag   u8
}

pub struct CycleScope {
pub:
	entry_depth  u32
	prev_min     u32
	prev_def_min u32
	lim0         u32
	def0         u32
	untrk0       u32
	trk_def0     u32
	key          u64
	tag          u8
	pushed       bool
}

pub struct SharedRules {
pub:
	enabled      bool
	alone        bool
	track_cycles bool
	track_limits bool
	track_order  bool
pub mut:
	needs_recheck       bool
	saw_cycle           bool
	saw_limit           bool
	saw_order_doubt     bool
	saw_rel_limit       bool
	cycle_seq           u32
	limit_seq           u32
	file_gen            u32 = 1
	rel_cycle_seq       u32
	untracked_cycle_seq u32
	tracked_def_seq     u32
	scope_depth         u32
	min_reentry         u32 = no_reentry_depth
	def_min_reentry     u32 = no_reentry_depth
	cycle_frame_len     int
	cycle_frames        [cycle_frame_cap]CycleFrame
}

pub fn new_shared_rules(mode CheckExecutionMode, alone bool) SharedRules {
	if mode != .fast || alone {
		return SharedRules{
			enabled: false
			alone:   alone
		}
	}
	return SharedRules{
		enabled:      true
		alone:        false
		track_cycles: true
		track_limits: true
		track_order:  true
	}
}

@[inline; noalloc]
pub fn (mut r SharedRules) reset_for_file() {
	r.needs_recheck = false
	r.saw_cycle = false
	r.saw_limit = false
	r.saw_order_doubt = false
	r.saw_rel_limit = false
	r.file_gen++
	if r.file_gen == 0 {
		r.file_gen = 1
	}
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_cycle() {
	r.cycle_seq++
	r.untracked_cycle_seq++
	if r.enabled && r.track_cycles {
		r.saw_cycle = true
	}
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_cycle_at(reentry_depth u32) {
	r.cycle_seq++
	if reentry_depth < r.min_reentry {
		r.min_reentry = reentry_depth
	}
	if r.enabled && r.track_cycles {
		r.saw_cycle = true
	}
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_def_cycle_at(reentry_depth u32) {
	r.cycle_seq++
	r.tracked_def_seq++
	if reentry_depth < r.min_reentry {
		r.min_reentry = reentry_depth
	}
	if reentry_depth < r.def_min_reentry {
		r.def_min_reentry = reentry_depth
	}
	if r.enabled && r.track_cycles {
		r.saw_cycle = true
	}
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_def_only_cycle_at(reentry_depth u32) {
	r.tracked_def_seq++
	if reentry_depth < r.def_min_reentry {
		r.def_min_reentry = reentry_depth
	}
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_limit() {
	r.cycle_seq++
	r.limit_seq++
	r.min_reentry = 0
	r.def_min_reentry = 0
	if r.enabled && r.track_limits {
		r.saw_limit = true
	}
}

@[direct_array_access; inline; noalloc]
pub fn (mut r SharedRules) push_cycle_frame(tag u8, key u64, aux u32) bool {
	d := r.scope_depth
	r.scope_depth = d + 1
	if r.cycle_frame_len < cycle_frame_cap {
		r.cycle_frames[r.cycle_frame_len] = CycleFrame{
			key:   key
			depth: d
			aux:   aux
			tag:   tag
		}
		r.cycle_frame_len++
		return true
	}
	return false
}

@[direct_array_access; inline; noalloc]
pub fn (mut r SharedRules) pop_cycle_frame(pushed bool, tag u8, key u64) {
	if r.scope_depth > 0 {
		r.scope_depth--
	}
	if !pushed || r.cycle_frame_len == 0 {
		return
	}
	expected_depth := r.scope_depth
	top := r.cycle_frame_len - 1
	if r.cycle_frames[top].depth == expected_depth && r.cycle_frames[top].tag == tag
		&& r.cycle_frames[top].key == key {
		r.cycle_frame_len = top
		return
	}
	if r.cycle_frames[top].depth < expected_depth {
		return
	}
	for i := top - 1; i >= 0; i-- {
		if r.cycle_frames[i].depth == expected_depth && r.cycle_frames[i].tag == tag
			&& r.cycle_frames[i].key == key {
			for j := i; j < top; j++ {
				r.cycle_frames[j] = r.cycle_frames[j + 1]
			}
			r.cycle_frame_len = top
			return
		}
	}
}

// cycle_scope_depth returns the oldest active frame depth matching (tag, key),
// or 0 (conservatively tainting enclosing frames) when not found (e.g. overflow).
@[direct_array_access; inline; noalloc]
pub fn (r &SharedRules) cycle_scope_depth(tag u8, key u64) u32 {
	n := r.cycle_frame_len
	for i := 0; i < n; i++ {
		if r.cycle_frames[i].tag == tag && r.cycle_frames[i].key == key {
			return r.cycle_frames[i].depth
		}
	}
	return 0
}

@[direct_array_access; inline; noalloc]
pub fn (r &SharedRules) cycle_scope_depth_aux(tag u8, aux u32) u32 {
	n := r.cycle_frame_len
	for i := 0; i < n; i++ {
		if r.cycle_frames[i].tag == tag && r.cycle_frames[i].aux == aux {
			return r.cycle_frames[i].depth
		}
	}
	return 0
}

@[direct_array_access; inline; noalloc]
pub fn (mut r SharedRules) enter_cycle_scope(tag u8, key u64, def_seq u32) CycleScope {
	prev_min := r.min_reentry
	prev_def_min := r.def_min_reentry
	r.min_reentry = no_reentry_depth
	r.def_min_reentry = no_reentry_depth
	d := r.scope_depth
	r.scope_depth = d + 1
	mut pushed := false
	if r.cycle_frame_len < cycle_frame_cap {
		r.cycle_frames[r.cycle_frame_len] = CycleFrame{
			key:   key
			depth: d
			aux:   0
			tag:   tag
		}
		r.cycle_frame_len++
		pushed = true
	}
	return CycleScope{
		entry_depth:  r.scope_depth
		prev_min:     prev_min
		prev_def_min: prev_def_min
		lim0:         r.limit_seq
		def0:         def_seq
		untrk0:       r.untracked_cycle_seq
		trk_def0:     r.tracked_def_seq
		key:          key
		tag:          tag
		pushed:       pushed
	}
}

// exit_cycle_scope pops `sc`, propagates lowlink minima to the enclosing frame,
// and returns `(outer_cyc_tainted, outer_def_tainted)`.
// Untracked `note_cycle()` bumps without a matching untracked `def_cycle_seq`
// bump come solely from `relater.v`'s `has_maybe_key` check, which is strictly
// self-contained whenever `rel_entry_clean` (`c.rel_scratch_used == 0`) holds.
@[direct_array_access; inline; noalloc]
pub fn (mut r SharedRules) exit_cycle_scope(sc CycleScope, def_seq_after u32, rel_entry_clean bool) (bool, bool) {
	my_min := r.min_reentry
	my_def_min := r.def_min_reentry
	if r.scope_depth > 0 {
		r.scope_depth--
	}
	if sc.pushed && r.cycle_frame_len > 0 {
		expected_depth := r.scope_depth
		top := r.cycle_frame_len - 1
		if r.cycle_frames[top].depth == expected_depth && r.cycle_frames[top].tag == sc.tag
			&& r.cycle_frames[top].key == sc.key {
			r.cycle_frame_len = top
		} else if r.cycle_frames[top].depth >= expected_depth {
			for i := top - 1; i >= 0; i-- {
				if r.cycle_frames[i].depth == expected_depth && r.cycle_frames[i].tag == sc.tag
					&& r.cycle_frames[i].key == sc.key {
					for j := i; j < top; j++ {
						r.cycle_frames[j] = r.cycle_frames[j + 1]
					}
					r.cycle_frame_len = top
					break
				}
			}
		}
	}
	r.min_reentry = if sc.prev_min < my_min { sc.prev_min } else { my_min }
	r.def_min_reentry = if sc.prev_def_min < my_def_min { sc.prev_def_min } else { my_def_min }
	def_delta := def_seq_after - sc.def0
	tracked_def_delta := r.tracked_def_seq - sc.trk_def0
	untracked_def_hit := def_delta != tracked_def_delta
	untracked_cyc_hit := r.untracked_cycle_seq != sc.untrk0
	ext_cyc_tainted := untracked_def_hit || (untracked_cyc_hit && !rel_entry_clean)
	lim_changed := r.limit_seq != sc.lim0
	cyc_tainted := ext_cyc_tainted || my_min < sc.entry_depth || lim_changed
	def_tainted := untracked_def_hit || my_def_min < sc.entry_depth || lim_changed
	return cyc_tainted, def_tainted
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_rel_cycle() {
	r.rel_cycle_seq++
	if r.enabled && r.track_cycles {
		r.saw_cycle = true
	}
}

// outer_cycle_tainted reports whether a re-entry or loop dependency reached
// state opened strictly before `entry_depth` (modeling tsrs sharedresults.rs).
// Self-contained inner cycles (`reentry_depth >= entry_depth`, including
// `no_reentry_depth`) do not taint the enclosing computation.
@[inline; noalloc]
pub fn outer_cycle_tainted(reentry_depth u32, entry_depth u32) bool {
	return reentry_depth < entry_depth
}

// is_outer_cycle_tainted reports whether an inner frame observed either an
// outer-cycle re-entry (`reentry_depth < entry_depth`) or an instantiation/
// relation limit bump relative to `limit_before`.
@[inline; noalloc]
pub fn (r &SharedRules) is_outer_cycle_tainted(reentry_depth u32, entry_depth u32, limit_before u32) bool {
	return reentry_depth < entry_depth || r.limit_seq != limit_before
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_order_doubt() {
	if r.enabled && r.track_order {
		r.saw_order_doubt = true
		r.needs_recheck = true
	}
}
