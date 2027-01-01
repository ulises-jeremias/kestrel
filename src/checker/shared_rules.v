module checker

// ============================================================================
// SharedRules: Order-independence tracker for --fast shared-store checking.
// Flags any file whose diagnostics may depend on checker execution order
// (cycles, instantiation limits, shared-cache races) so fast_check cleanly
// re-checks only those files in deterministic order.
// ============================================================================

pub struct SharedRules {
pub:
	enabled      bool
	alone        bool
	track_cycles bool
	track_limits bool
	track_order  bool
pub mut:
	needs_recheck   bool
	saw_cycle       bool
	saw_limit       bool
	saw_order_doubt bool
	saw_rel_limit   bool
	cycle_seq       u32
	limit_seq       u32
	file_gen        u32 = 1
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
	if r.enabled && r.track_cycles {
		r.saw_cycle = true
	}
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_limit() {
	r.cycle_seq++
	r.limit_seq++
	if r.enabled && r.track_limits {
		r.saw_limit = true
	}
}

@[inline; noalloc]
pub fn (mut r SharedRules) note_order_doubt() {
	if r.enabled && r.track_order {
		r.saw_order_doubt = true
		r.needs_recheck = true
	}
}
