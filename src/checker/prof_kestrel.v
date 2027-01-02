module checker

$if kestrel_prof ? {
	#include "@VMODROOT/src/checker/prof_kestrel.h"

	fn C.kestrel_prof_state_slot(next_ptr voidptr, set_mode int) voidptr
	fn C.kestrel_prof_mono_ns() u64
	fn C.getenv(name &char) &char

	const prof_max_workers = 32
	const prof_inst_ring_mask = 16383
	const prof_rel_ring_mask = 16383
	const prof_infer_ring_mask = 8191
	const prof_attr_cap = 2048
	const prof_attr_mask = prof_attr_cap - 1
	const prof_cross_cap = 4096
	const prof_slow_facts_cap = 64

	struct ProfSlowFact {
	mut:
		fact     u64
		wait_ns  u64
		loops    u64
		owner_w  int
		won      bool
		priv_end bool
		circle   bool
		timeout  bool
	}

	struct ProfInstSeenSlot {
	mut:
		raw_key    u64
		shadow_key u64
		tag        u8
	}

	struct ProfKeyPair {
	mut:
		raw_key    u64
		shadow_key u64
		kind       u8
	}

	struct ProfAttrSlot {
	mut:
		key        u64
		calls      u64
		equiv_dups u64
		ns         u64
	}

	struct ProfWorkerStats {
	mut:
		inst_l1_hits                  u64
		inst_local_hits               u64
		inst_shared_hits              u64
		inst_expensive_calls          u64
		inst_expensive_ns             u64
		cache_inst_calls              u64
		cache_inst_early_l1_blocked   u64
		cache_inst_shared_publishes   u64
		cache_inst_local_only         u64
		cond_calls                    u64
		cond_raw_dups                 u64
		cond_equiv_dups               u64
		cond_ns                       u64
		cond_dist_calls               u64
		cond_dist_members             u64
		cond_dist_tag_memo_hits       u64
		cond_dist_equiv_dups          u64
		cond_dist_ns                  u64
		mapped_calls                  u64
		mapped_raw_dups               u64
		mapped_equiv_dups             u64
		mapped_ns                     u64
		jsx_comp_props_cache_hits     u64
		jsx_comp_props_slow_calls     u64
		jsx_comp_props_slow_ns        u64
		jsx_infer_calls               u64
		jsx_infer_recheck_skipped     u64
		jsx_infer_deferred_child      u64
		jsx_infer_second_pass_changed u64
		jsx_infer_ns                  u64
		jsx_attr_calls                u64
		jsx_attr_ctx_hits             u64
		jsx_attr_ctx_misses           u64
		jsx_attr_skipped_queued       u64
		jsx_skipped_attr_calls        u64
		jsx_skipped_attr_items        u64
		rel_calls                     u64
		rel_trivial_hits              u64
		rel_cache_true_hits           u64
		rel_cache_false_hits          u64
		rel_uncached_misses           u64
		rel_pure_repeat_misses        u64
		rel_error_elabs               u64
		rel_ns                        u64
		infer_calls                   u64
		infer_memo_hits               u64
		infer_memo_misses             u64
		infer_memo_commit_empty_calls u64
		infer_memo_commit_empty_ok    u64
		infer_memo_commit_prior_calls u64
		infer_memo_commit_prior_ok    u64
		infer_memo_commit_skips       u64
		infer_repeat_pairs            u64
		infer_ns                      u64
		worker_start_ns               u64
		worker_end_ns                 u64
		worker_files_checked          u64
		worker_files_ns               u64
		stolen_work_ns                u64
		steal_stmts_ok                u64
		steal_byte_ok                 u64
		steal_class_ok                u64
		steal_block_ok                u64
		steal_deferred_ok             u64
		steal_misses                  u64
		park_sleep_calls              u64
		park_wait_ns                  u64
		park_idle_calls               u64
		park_idle_sleep_calls         u64
		park_idle_ns                  u64
		park_idle_sleep_ns            u64
		facts_wait_calls              u64
		facts_wait_spin_hits          u64
		facts_wait_ns                 u64
		facts_wait_loops              u64
		facts_wait_circles            u64
		facts_wait_timeouts           u64
		facts_wait_tag_calls          [5]u64
		facts_wait_tag_ns             [5]u64
		slow_facts                    [prof_slow_facts_cap]ProfSlowFact
		slow_facts_len                int
		top_file_idx                  int
		top_file_ns                   u64
		recheck_files_cnt             u64
		recheck_ns                    u64
		inst_kind_calls               [24]u64
		inst_kind_ns                  [24]u64
		inst_fast_tr_1to3_cnt         u64
		inst_slow_tr_1to3_cnt         u64
		inst_union2_cnt               u64
		inst_disjoint_cnt             u64
		alias_cache_hits              u64
		alias_cache_misses            u64
		alias_cycle_blocked           u64
		alias_def_cycle_blocked       u64
		alias_limit_blocked           u64
		alias_store_ok                u64
		inst_cycle_blocked            u64
		inst_blk_rel                  u64
		inst_blk_rds                  u64
		inst_blk_rm                   u64
		inst_blk_rs                   u64
		inst_blk_nrel                 u64
		inst_def_cycle_blocked        u64
		cond_ring                     [prof_inst_ring_mask + 1]ProfInstSeenSlot
		mapped_ring                   [prof_inst_ring_mask + 1]ProfInstSeenSlot
		rel_ring                      [prof_rel_ring_mask + 1]u64
		infer_ring                    [prof_infer_ring_mask + 1]u64
		attr_slots                    [prof_attr_cap]ProfAttrSlot
		inst_attr_slots               [prof_attr_cap]ProfAttrSlot
		cross_samples                 [prof_cross_cap]ProfKeyPair
		cross_len                     int
		cache_pad                     [8]u64
	}

	struct ProfSessionState {
	mut:
		mode_name        string
		worker_count     int
		file_count       int
		session_start_ns u64
		workers          [prof_max_workers]ProfWorkerStats
	}

	@[inline]
	fn prof_now_ns() u64 {
		return C.kestrel_prof_mono_ns()
	}

	@[inline]
	fn prof_worker(worker_id int) ?&ProfWorkerStats {
		p := C.kestrel_prof_state_slot(unsafe { nil }, 0)
		if isnil(p) {
			return none
		}
		wid := if worker_id >= 0 && worker_id < prof_max_workers { worker_id } else { 0 }
		mut st := unsafe { &ProfSessionState(p) }
		return unsafe { &st.workers[wid] }
	}

	fn prof_begin_session(mode_name string, worker_count int, file_count int) {
		old_p := C.kestrel_prof_state_slot(unsafe { nil }, 0)
		if !isnil(old_p) {
			unsafe {
				free(old_p)
			}
		}
		mut st := unsafe { &ProfSessionState(C.calloc(1, sizeof(ProfSessionState))) }
		st.mode_name = mode_name
		st.worker_count = worker_count
		st.file_count = file_count
		st.session_start_ns = C.kestrel_prof_mono_ns()
		C.kestrel_prof_state_slot(voidptr(st), 1)
	}

	@[inline]
	fn prof_mix64(x u64) u64 {
		mut z := x + u64(0x9e3779b97f4a7c15)
		z = (z ^ (z >> 30)) * u64(0xbf58476d1ce4e5b9)
		z = (z ^ (z >> 27)) * u64(0x94d049bb133111eb)
		return z ^ (z >> 31)
	}

	@[inline]
	fn prof_attr_record(mut pw ProfWorkerStats, decl_sym GlobalSymbolId, decl_file_u32 u32, equiv_dup bool, dt_ns u64) {
		key := (u64(decl_sym) << 32) | u64(decl_file_u32)
		if key == 0 {
			return
		}
		mut idx := int(prof_mix64(key) & u64(prof_attr_mask))
		for _ in 0 .. 16 {
			k := pw.attr_slots[idx].key
			if k == key || k == 0 {
				if k == 0 {
					pw.attr_slots[idx].key = key
				}
				pw.attr_slots[idx].calls++
				if equiv_dup {
					pw.attr_slots[idx].equiv_dups++
				}
				pw.attr_slots[idx].ns += dt_ns
				return
			}
			idx = (idx + 1) & prof_attr_mask
		}
	}

	@[inline]
	fn prof_resolve_type_decl_attr(c &Checker, d &TypeData) (GlobalSymbolId, u32) {
		asym := c.store.type_alias_sym_of(d)
		mut sym := if asym != 0 {
			asym
		} else if d.symbol_id() != nil_global_symbol_id {
			d.symbol_id()
		} else if u32(d.type0) != 0 {
			c.store.get(d.type0).symbol_id()
		} else {
			nil_global_symbol_id
		}
		mut fid := if !isnil(c.sf) { u32(c.sf.file_id) } else { u32(0) }
		if sym != nil_global_symbol_id && !isnil(c.env) {
			if decl := c.env.symbol_decl_first(sym) {
				if u32(decl.file_id) != 0 {
					fid = u32(decl.file_id)
				}
			}
		}
		return sym, fid
	}

	fn prof_record_cond(c &Checker, ty_u32 u32, d &TypeData, mapper MapperId, shadow_key u64, is_dist bool, dt_ns u64) {
		mut pw := prof_worker(c.worker_id) or { return }
		raw_key := (u64(ty_u32) << 32) | u64(mapper)
		idx := int(prof_mix64(shadow_key) & u64(prof_inst_ring_mask))
		mut slot := &pw.cond_ring[idx]
		mut is_equiv_dup := false
		if slot.tag == 1 && slot.shadow_key == shadow_key {
			if slot.raw_key == raw_key {
				pw.cond_raw_dups++
			} else {
				pw.cond_equiv_dups++
				if is_dist {
					pw.cond_dist_equiv_dups++
				}
				is_equiv_dup = true
			}
		} else {
			slot.raw_key = raw_key
			slot.shadow_key = shadow_key
			slot.tag = 1
			if pw.cross_len < prof_cross_cap {
				pw.cross_samples[pw.cross_len] = ProfKeyPair{
					raw_key:    raw_key
					shadow_key: shadow_key
					kind:       1
				}
				pw.cross_len++
			}
		}
		if is_dist {
			pw.cond_dist_calls++
			pw.cond_dist_ns += dt_ns
		} else {
			pw.cond_calls++
			pw.cond_ns += dt_ns
		}
		sym, fid := prof_resolve_type_decl_attr(c, d)
		prof_attr_record(mut pw, sym, fid, is_equiv_dup, dt_ns)
	}

	@[inline]
	fn prof_inst_attr_record(mut pw ProfWorkerStats, decl_sym GlobalSymbolId, decl_file_u32 u32, is_dup bool, dt_ns u64) {
		key := (u64(decl_sym) << 32) | u64(decl_file_u32)
		if key == 0 {
			return
		}
		mut idx := int(prof_mix64(key) & u64(prof_attr_mask))
		for _ in 0 .. 16 {
			k := pw.inst_attr_slots[idx].key
			if k == key || k == 0 {
				if k == 0 {
					pw.inst_attr_slots[idx].key = key
				}
				pw.inst_attr_slots[idx].calls++
				if is_dup {
					pw.inst_attr_slots[idx].equiv_dups++
				}
				pw.inst_attr_slots[idx].ns += dt_ns
				return
			}
			idx = (idx + 1) & prof_attr_mask
		}
	}

	fn prof_record_inst_slow(c &Checker, d &TypeData, dt_ns u64) {
		mut pw := prof_worker(c.worker_id) or { return }
		k := int(d.kind)
		if k >= 0 && k < 24 {
			pw.inst_kind_calls[k]++
			pw.inst_kind_ns[k] += dt_ns
		}
		sym, fid := prof_resolve_type_decl_attr(c, d)
		prof_inst_attr_record(mut pw, sym, fid, false, dt_ns)
	}

	fn prof_record_mapped(c &Checker, ty_u32 u32, d &TypeData, mapper MapperId, shadow_key u64, dt_ns u64) {
		mut pw := prof_worker(c.worker_id) or { return }
		pw.mapped_calls++
		pw.mapped_ns += dt_ns
		raw_key := (u64(ty_u32) << 32) | u64(mapper)
		idx := int(prof_mix64(shadow_key) & u64(prof_inst_ring_mask))
		mut slot := &pw.mapped_ring[idx]
		mut is_equiv_dup := false
		if slot.tag == 1 && slot.shadow_key == shadow_key {
			if slot.raw_key == raw_key {
				pw.mapped_raw_dups++
			} else {
				pw.mapped_equiv_dups++
				is_equiv_dup = true
			}
		} else {
			slot.raw_key = raw_key
			slot.shadow_key = shadow_key
			slot.tag = 1
			if pw.cross_len < prof_cross_cap {
				pw.cross_samples[pw.cross_len] = ProfKeyPair{
					raw_key:    raw_key
					shadow_key: shadow_key
					kind:       2
				}
				pw.cross_len++
			}
		}
		sym, fid := prof_resolve_type_decl_attr(c, d)
		prof_attr_record(mut pw, sym, fid, is_equiv_dup, dt_ns)
	}

	fn prof_end_session(env &ProgramEnv, store_types_cnt u32, store_inst_cnt u64) {
		p := C.kestrel_prof_state_slot(unsafe { nil }, 0)
		if isnil(p) {
			return
		}
		st := unsafe { &ProfSessionState(p) }
		defer {
			C.kestrel_prof_state_slot(unsafe { nil }, 1)
			unsafe {
				free(p)
			}
		}
		env_val := C.getenv(c'KESTREL_PROF')
		if !isnil(env_val) && unsafe { u8(env_val[0]) == u8(`0`) && u8(env_val[1]) == 0 } {
			return
		}
		total_ns := C.kestrel_prof_mono_ns() - st.session_start_ns
		mut tot := ProfWorkerStats{}
		mut min_w_ns := u64(0)
		mut max_w_ns := u64(0)
		mut sum_w_ns := u64(0)
		mut active_w := 0
		for wi in 0 .. prof_max_workers {
			w := &st.workers[wi]
			if w.worker_end_ns > w.worker_start_ns {
				w_dur := w.worker_end_ns - w.worker_start_ns
				if active_w == 0 || w_dur < min_w_ns {
					min_w_ns = w_dur
				}
				if w_dur > max_w_ns {
					max_w_ns = w_dur
				}
				sum_w_ns += w_dur
				active_w++
			}
			tot.inst_l1_hits += w.inst_l1_hits
			tot.inst_local_hits += w.inst_local_hits
			tot.inst_shared_hits += w.inst_shared_hits
			tot.inst_expensive_calls += w.inst_expensive_calls
			tot.inst_expensive_ns += w.inst_expensive_ns
			tot.cache_inst_calls += w.cache_inst_calls
			tot.cache_inst_early_l1_blocked += w.cache_inst_early_l1_blocked
			tot.cache_inst_shared_publishes += w.cache_inst_shared_publishes
			tot.cache_inst_local_only += w.cache_inst_local_only
			tot.cond_calls += w.cond_calls
			tot.cond_raw_dups += w.cond_raw_dups
			tot.cond_equiv_dups += w.cond_equiv_dups
			tot.cond_ns += w.cond_ns
			tot.cond_dist_calls += w.cond_dist_calls
			tot.cond_dist_members += w.cond_dist_members
			tot.cond_dist_tag_memo_hits += w.cond_dist_tag_memo_hits
			tot.cond_dist_equiv_dups += w.cond_dist_equiv_dups
			tot.cond_dist_ns += w.cond_dist_ns
			tot.mapped_calls += w.mapped_calls
			tot.mapped_raw_dups += w.mapped_raw_dups
			tot.mapped_equiv_dups += w.mapped_equiv_dups
			tot.mapped_ns += w.mapped_ns
			tot.jsx_comp_props_cache_hits += w.jsx_comp_props_cache_hits
			tot.jsx_comp_props_slow_calls += w.jsx_comp_props_slow_calls
			tot.jsx_comp_props_slow_ns += w.jsx_comp_props_slow_ns
			tot.jsx_infer_calls += w.jsx_infer_calls
			tot.jsx_infer_recheck_skipped += w.jsx_infer_recheck_skipped
			tot.jsx_infer_deferred_child += w.jsx_infer_deferred_child
			tot.jsx_infer_second_pass_changed += w.jsx_infer_second_pass_changed
			tot.jsx_infer_ns += w.jsx_infer_ns
			tot.jsx_attr_calls += w.jsx_attr_calls
			tot.jsx_attr_ctx_hits += w.jsx_attr_ctx_hits
			tot.jsx_attr_ctx_misses += w.jsx_attr_ctx_misses
			tot.jsx_attr_skipped_queued += w.jsx_attr_skipped_queued
			tot.jsx_skipped_attr_calls += w.jsx_skipped_attr_calls
			tot.jsx_skipped_attr_items += w.jsx_skipped_attr_items
			tot.rel_calls += w.rel_calls
			tot.rel_trivial_hits += w.rel_trivial_hits
			tot.rel_cache_true_hits += w.rel_cache_true_hits
			tot.rel_cache_false_hits += w.rel_cache_false_hits
			tot.rel_uncached_misses += w.rel_uncached_misses
			tot.rel_pure_repeat_misses += w.rel_pure_repeat_misses
			tot.rel_error_elabs += w.rel_error_elabs
			tot.rel_ns += w.rel_ns
			tot.infer_calls += w.infer_calls
			tot.infer_memo_hits += w.infer_memo_hits
			tot.infer_memo_misses += w.infer_memo_misses
			tot.infer_memo_commit_empty_calls += w.infer_memo_commit_empty_calls
			tot.infer_memo_commit_empty_ok += w.infer_memo_commit_empty_ok
			tot.infer_memo_commit_prior_calls += w.infer_memo_commit_prior_calls
			tot.infer_memo_commit_prior_ok += w.infer_memo_commit_prior_ok
			tot.infer_memo_commit_skips += w.infer_memo_commit_skips
			tot.infer_repeat_pairs += w.infer_repeat_pairs
			tot.infer_ns += w.infer_ns
			tot.worker_files_checked += w.worker_files_checked
			tot.worker_files_ns += w.worker_files_ns
			tot.stolen_work_ns += w.stolen_work_ns
			tot.steal_stmts_ok += w.steal_stmts_ok
			tot.steal_byte_ok += w.steal_byte_ok
			tot.steal_class_ok += w.steal_class_ok
			tot.steal_block_ok += w.steal_block_ok
			tot.steal_deferred_ok += w.steal_deferred_ok
			tot.steal_misses += w.steal_misses
			tot.park_sleep_calls += w.park_sleep_calls
			tot.park_wait_ns += w.park_wait_ns
			tot.park_idle_calls += w.park_idle_calls
			tot.park_idle_sleep_calls += w.park_idle_sleep_calls
			tot.park_idle_ns += w.park_idle_ns
			tot.park_idle_sleep_ns += w.park_idle_sleep_ns
			tot.facts_wait_calls += w.facts_wait_calls
			tot.facts_wait_spin_hits += w.facts_wait_spin_hits
			tot.facts_wait_ns += w.facts_wait_ns
			tot.facts_wait_loops += w.facts_wait_loops
			tot.facts_wait_circles += w.facts_wait_circles
			tot.facts_wait_timeouts += w.facts_wait_timeouts
			for ti in 0 .. 5 {
				tot.facts_wait_tag_calls[ti] += w.facts_wait_tag_calls[ti]
				tot.facts_wait_tag_ns[ti] += w.facts_wait_tag_ns[ti]
			}
			tot.recheck_files_cnt += w.recheck_files_cnt
			tot.recheck_ns += w.recheck_ns
			tot.inst_fast_tr_1to3_cnt += w.inst_fast_tr_1to3_cnt
			tot.inst_slow_tr_1to3_cnt += w.inst_slow_tr_1to3_cnt
			tot.inst_union2_cnt += w.inst_union2_cnt
			tot.inst_disjoint_cnt += w.inst_disjoint_cnt
			tot.alias_cache_hits += w.alias_cache_hits
			tot.alias_cache_misses += w.alias_cache_misses
			tot.alias_cycle_blocked += w.alias_cycle_blocked
			tot.alias_def_cycle_blocked += w.alias_def_cycle_blocked
			tot.alias_limit_blocked += w.alias_limit_blocked
			tot.alias_store_ok += w.alias_store_ok
			tot.inst_cycle_blocked += w.inst_cycle_blocked
			tot.inst_blk_rel += w.inst_blk_rel
			tot.inst_blk_rds += w.inst_blk_rds
			tot.inst_blk_rm += w.inst_blk_rm
			tot.inst_blk_rs += w.inst_blk_rs
			tot.inst_blk_nrel += w.inst_blk_nrel
			tot.inst_def_cycle_blocked += w.inst_def_cycle_blocked
			for ki in 0 .. 24 {
				tot.inst_kind_calls[ki] += w.inst_kind_calls[ki]
				tot.inst_kind_ns[ki] += w.inst_kind_ns[ki]
			}
		}
		mut cond_shadow_map := map[u64]u64{}
		mut mapped_shadow_map := map[u64]u64{}
		mut cond_cross_raw := u64(0)
		mut cond_cross_equiv := u64(0)
		mut mapped_cross_raw := u64(0)
		mut mapped_cross_equiv := u64(0)
		for wi in 0 .. prof_max_workers {
			w := &st.workers[wi]
			for si in 0 .. w.cross_len {
				kp := w.cross_samples[si]
				if kp.kind == 1 {
					if prev_raw := cond_shadow_map[kp.shadow_key] {
						if prev_raw == kp.raw_key {
							cond_cross_raw++
						} else {
							cond_cross_equiv++
						}
					} else {
						cond_shadow_map[kp.shadow_key] = kp.raw_key
					}
				} else if kp.kind == 2 {
					if prev_raw := mapped_shadow_map[kp.shadow_key] {
						if prev_raw == kp.raw_key {
							mapped_cross_raw++
						} else {
							mapped_cross_equiv++
						}
					} else {
						mapped_shadow_map[kp.shadow_key] = kp.raw_key
					}
				}
			}
		}
		eprintln('[KESTREL_PROF] mode=${st.mode_name} workers=${st.worker_count} files=${st.file_count} wall=${f64(total_ns) / 1e6:.2f}ms types=${store_types_cnt} store_inst=${store_inst_cnt}')
		eprintln('  inst: l1_hit=${tot.inst_l1_hits} local_hit=${tot.inst_local_hits} shared_hit=${tot.inst_shared_hits} expensive=${tot.inst_expensive_calls}(${f64(tot.inst_expensive_ns) / 1e6:.2f}ms) | cache_res: calls=${tot.cache_inst_calls} early_l1_blocked=${tot.cache_inst_early_l1_blocked} shared_pub=${tot.cache_inst_shared_publishes} local_only=${tot.cache_inst_local_only}')
		eprintln('  cond: calls=${tot.cond_calls}(${f64(tot.cond_ns) / 1e6:.2f}ms) raw_dup=${tot.cond_raw_dups} equiv_dup=${tot.cond_equiv_dups} cross_raw=${cond_cross_raw} cross_equiv=${cond_cross_equiv} | dist: calls=${tot.cond_dist_calls}(${f64(tot.cond_dist_ns) / 1e6:.2f}ms) mem=${tot.cond_dist_members} tag_memo=${tot.cond_dist_tag_memo_hits} equiv_dup=${tot.cond_dist_equiv_dups}')
		eprintln('  mapped: calls=${tot.mapped_calls}(${f64(tot.mapped_ns) / 1e6:.2f}ms) raw_dup=${tot.mapped_raw_dups} equiv_dup=${tot.mapped_equiv_dups} cross_raw=${mapped_cross_raw} cross_equiv=${mapped_cross_equiv}')
		eprintln('  jsx: comp_cache_hit=${tot.jsx_comp_props_cache_hits} comp_slow=${tot.jsx_comp_props_slow_calls}(${f64(tot.jsx_comp_props_slow_ns) / 1e6:.2f}ms) infer_gen=${tot.jsx_infer_calls}(${f64(tot.jsx_infer_ns) / 1e6:.2f}ms,recheck=${tot.jsx_infer_recheck_skipped},def_ch=${tot.jsx_infer_deferred_child},pass2_chg=${tot.jsx_infer_second_pass_changed}) attrs=${tot.jsx_attr_calls}(ctx_hit=${tot.jsx_attr_ctx_hits},ctx_miss=${tot.jsx_attr_ctx_misses},skip_q=${tot.jsx_attr_skipped_queued}) skip_run=${tot.jsx_skipped_attr_calls}(items=${tot.jsx_skipped_attr_items})')
		eprintln('  rel: calls=${tot.rel_calls}(${f64(tot.rel_ns) / 1e6:.2f}ms) trivial=${tot.rel_trivial_hits} cache_t=${tot.rel_cache_true_hits} cache_f=${tot.rel_cache_false_hits} miss=${tot.rel_uncached_misses} pure_repeat=${tot.rel_pure_repeat_misses} err_elab=${tot.rel_error_elabs}')
		eprintln('  infer: calls=${tot.infer_calls}(${f64(tot.infer_ns) / 1e6:.2f}ms) memo_hit=${tot.infer_memo_hits} memo_miss=${tot.infer_memo_misses} repeat_p=${tot.infer_repeat_pairs} commit_e=${tot.infer_memo_commit_empty_ok}/${tot.infer_memo_commit_empty_calls} commit_p=${tot.infer_memo_commit_prior_ok}/${tot.infer_memo_commit_prior_calls} skips=${tot.infer_memo_commit_skips}')
		avg_w_ms := if active_w > 0 { f64(sum_w_ns) / f64(active_w) / 1e6 } else { 0.0 }
		tot_active_ns := if sum_w_ns > tot.park_idle_ns + tot.park_wait_ns + tot.facts_wait_ns {
			sum_w_ns - tot.park_idle_ns - tot.park_wait_ns - tot.facts_wait_ns
		} else {
			u64(0)
		}
		tot_park_spin_ns := if tot.park_idle_ns > tot.park_idle_sleep_ns {
			tot.park_idle_ns - tot.park_idle_sleep_ns
		} else {
			u64(0)
		}
		eprintln('  sched: steal=(s:${tot.steal_stmts_ok},byte:${tot.steal_byte_ok},c:${tot.steal_class_ok},b:${tot.steal_block_ok},d:${tot.steal_deferred_ok},miss:${tot.steal_misses}) join_wait=${tot.park_sleep_calls}(${f64(tot.park_wait_ns) / 1e6:.2f}ms) park_idle=${tot.park_idle_calls}(sleep:${tot.park_idle_sleep_calls},${f64(tot.park_idle_ns) / 1e6:.2f}ms,cond:${f64(tot.park_idle_sleep_ns) / 1e6:.2f}ms,spin:${f64(tot_park_spin_ns) / 1e6:.2f}ms) facts_wait=${tot.facts_wait_calls}(spin:${tot.facts_wait_spin_hits},loops:${tot.facts_wait_loops},circ:${tot.facts_wait_circles},to:${tot.facts_wait_timeouts},${f64(tot.facts_wait_ns) / 1e6:.2f}ms) active=${f64(tot_active_ns) / 1e6:.2f}ms files=${f64(tot.worker_files_ns) / 1e6:.2f}ms stolen=${f64(tot.stolen_work_ns) / 1e6:.2f}ms recheck=${tot.recheck_files_cnt}(${f64(tot.recheck_ns) / 1e6:.2f}ms) worker_ms=(min:${f64(min_w_ns) / 1e6:.2f},avg:${avg_w_ms:.2f},max:${f64(max_w_ns) / 1e6:.2f},tail_gap:${f64(max_w_ns - min_w_ns) / 1e6:.2f})')
		if tot.facts_wait_calls > 0 {
			ft_names := ['sym', 'rm', 'ta', 'ret', 'sig']
			eprintln('  facts_wait_tags: ${ft_names[0]}=${tot.facts_wait_tag_calls[0]}(${f64(tot.facts_wait_tag_ns[0]) / 1e6:.2f}ms) ${ft_names[1]}=${tot.facts_wait_tag_calls[1]}(${f64(tot.facts_wait_tag_ns[1]) / 1e6:.2f}ms) ${ft_names[2]}=${tot.facts_wait_tag_calls[2]}(${f64(tot.facts_wait_tag_ns[2]) / 1e6:.2f}ms) ${ft_names[3]}=${tot.facts_wait_tag_calls[3]}(${f64(tot.facts_wait_tag_ns[3]) / 1e6:.2f}ms) ${ft_names[4]}=${tot.facts_wait_tag_calls[4]}(${f64(tot.facts_wait_tag_ns[4]) / 1e6:.2f}ms)')
		}
		if active_w > 1 {
			for wi in 0 .. prof_max_workers {
				w := &st.workers[wi]
				if w.worker_end_ns > w.worker_start_ns {
					w_dur := w.worker_end_ns - w.worker_start_ns
					w_ms := f64(w_dur) / 1e6
					end_rel := f64(w.worker_end_ns - st.session_start_ns) / 1e6
					w_act_ns := if w_dur > w.park_idle_ns + w.park_wait_ns + w.facts_wait_ns {
						w_dur - w.park_idle_ns - w.park_wait_ns - w.facts_wait_ns
					} else {
						u64(0)
					}
					w_steals := w.steal_stmts_ok + w.steal_byte_ok + w.steal_class_ok + w.steal_block_ok + w.steal_deferred_ok
					top_fname := if w.top_file_ns > 0 && !isnil(env) && w.top_file_idx >= 0
						&& w.top_file_idx < env.files.len && !isnil(env.files[w.top_file_idx]) {
						env.files[w.top_file_idx].file_name
					} else {
						''
					}
					eprintln('    w${wi}: files=${w.worker_files_checked} span=${w_ms:.2f}ms end_at=${end_rel:.2f}ms active=${f64(w_act_ns) / 1e6:.2f}ms files_ms=${f64(w.worker_files_ns) / 1e6:.2f}ms stolen_ms=${f64(w.stolen_work_ns) / 1e6:.2f}ms park_idle=${f64(w.park_idle_ns) / 1e6:.2f}ms(c:${w.park_idle_calls},sl:${w.park_idle_sleep_calls}) join_wait=${f64(w.park_wait_ns) / 1e6:.2f}ms(c:${w.park_sleep_calls}) facts_wait=${f64(w.facts_wait_ns) / 1e6:.2f}ms(c:${w.facts_wait_calls},l:${w.facts_wait_loops}) steal=${w_steals} top_file=${f64(w.top_file_ns) / 1e6:.2f}ms(${top_fname})')
				}
			}
			// Dump top slow FactsInWork waits (>= 5ms), sorted by wait_ns desc.
			mut sfs := []ProfSlowFact{}
			mut sf_waiters := []int{}
			for wi in 0 .. prof_max_workers {
				w := &st.workers[wi]
				for si in 0 .. w.slow_facts_len {
					sfs << w.slow_facts[si]
					sf_waiters << wi
				}
			}
			for i := 0; i < sfs.len && i < 24; i++ {
				mut best := i
				for j := i + 1; j < sfs.len; j++ {
					if sfs[j].wait_ns > sfs[best].wait_ns {
						best = j
					}
				}
				if best != i {
					tf := sfs[i]
					sfs[i] = sfs[best]
					sfs[best] = tf
					tw := sf_waiters[i]
					sf_waiters[i] = sf_waiters[best]
					sf_waiters[best] = tw
				}
				sf := sfs[i]
				tag := fact_tag_idx(sf.fact)
				ft_names := ['sym', 'rm', 'ta', 'ret', 'sig']
				mut desc := ''
				if (tag == 0 || tag == 2) && !isnil(env) {
					sym_id := GlobalSymbolId(sf.fact & 0xffffffff)
					sname := env.symbol_name(sym_id)
					mut dname := ''
					if decl := env.symbol_decl_first(sym_id) {
						if u32(decl.file_id) != 0 && int(decl.file_id) <= env.files.len
							&& !isnil(env.files[int(decl.file_id) - 1]) {
							dname = env.files[int(decl.file_id) - 1].file_name
						}
					}
					desc = 'sym=${sname} (${dname})'
				} else if tag == 1 {
					desc = 'ty=${sf.fact & 0xffffffff}'
				} else if (tag == 3 || tag == 4) && !isnil(env) {
					fid := if tag == 3 {
						int((sf.fact >> 22) & 0x7fff)
					} else {
						int((sf.fact >> 22) & 0xffff)
					}
					nid := u32(sf.fact & 0x3fffff)
					dname := if fid > 0 && fid <= env.files.len && !isnil(env.files[fid - 1]) {
						env.files[fid - 1].file_name
					} else {
						'<unknown>'
					}
					desc = 'fid=${fid} node=${nid} (${dname})'
				}
				eprintln('  slow_fact[${i}]: tag=${ft_names[tag]} wait=${f64(sf.wait_ns) / 1e6:.2f}ms waiter=w${sf_waiters[i]} owner=w${sf.owner_w} loops=${sf.loops} won=${sf.won} priv=${sf.priv_end} circ=${sf.circle} to=${sf.timeout} ${desc}')
			}
		}
		mut merged_attr := map[u64]ProfAttrSlot{}
		for wi in 0 .. prof_max_workers {
			w := &st.workers[wi]
			for ai in 0 .. prof_attr_cap {
				slot := w.attr_slots[ai]
				if slot.key == 0 {
					continue
				}
				if cur := merged_attr[slot.key] {
					merged_attr[slot.key] = ProfAttrSlot{
						key:        slot.key
						calls:      cur.calls + slot.calls
						equiv_dups: cur.equiv_dups + slot.equiv_dups
						ns:         cur.ns + slot.ns
					}
				} else {
					merged_attr[slot.key] = slot
				}
			}
		}
		mut top := []ProfAttrSlot{cap: merged_attr.len}
		for _, v in merged_attr {
			top << v
		}
		for i := 0; i < top.len && i < 12; i++ {
			mut best := i
			for j := i + 1; j < top.len; j++ {
				if top[j].ns > top[best].ns {
					best = j
				}
			}
			if best != i {
				tmp := top[i]
				top[i] = top[best]
				top[best] = tmp
			}
			s := top[i]
			sym_id := GlobalSymbolId(s.key >> 32)
			fid := u32(s.key)
			sym_name := if sym_id != nil_global_symbol_id && !isnil(env) {
				env.symbol_name(sym_id)
			} else {
				'<anon>'
			}
			fname := if fid != 0 && !isnil(env) && int(fid) <= env.files.len {
				sf := env.files[int(fid) - 1]
				if !isnil(sf) { sf.file_name } else { '<unknown>' }
			} else {
				'<unknown>'
			}
			eprintln('  hot_decl[${i}]: ${sym_name} (${fname}) calls=${s.calls} equiv_dup=${s.equiv_dups} time=${f64(s.ns) / 1e6:.2f}ms')
		}
		eprintln('  inst_subpaths: disjoint=${tot.inst_disjoint_cnt} union2=${tot.inst_union2_cnt} tr_1to3_fast=${tot.inst_fast_tr_1to3_cnt} tr_1to3_slow=${tot.inst_slow_tr_1to3_cnt} inst_cyc_blk=${tot.inst_cycle_blocked}(rel=${tot.inst_blk_rel},rds=${tot.inst_blk_rds},rm=${tot.inst_blk_rm},rs=${tot.inst_blk_rs},nrel=${tot.inst_blk_nrel}) inst_dcyc_blk=${tot.inst_def_cycle_blocked}')
		eprintln('  alias_inst: hit=${tot.alias_cache_hits} miss=${tot.alias_cache_misses} stored=${tot.alias_store_ok} cyc_blk=${tot.alias_cycle_blocked} dcyc_blk=${tot.alias_def_cycle_blocked} lim_blk=${tot.alias_limit_blocked}')
		kind_names := ['intrinsic', 'literal', 'unique_sym', 'object', 'type_ref', 'interface',
			'tuple', 'mapped', 'rev_mapped', 'evolving_arr', 'type_param', 'union', 'isect', 'index',
			'indexed_acc', 'conditional', 'subst', 'tmpl_lit', 'str_map', 'inst_expr']
		for ki in 0 .. kind_names.len {
			if tot.inst_kind_calls[ki] > 0 {
				eprintln('  inst_kind[${kind_names[ki]}]: calls=${tot.inst_kind_calls[ki]} time=${f64(tot.inst_kind_ns[ki]) / 1e6:.2f}ms')
			}
		}
		mut merged_inst_attr := map[u64]ProfAttrSlot{}
		for wi in 0 .. prof_max_workers {
			w := &st.workers[wi]
			for ai in 0 .. prof_attr_cap {
				slot := w.inst_attr_slots[ai]
				if slot.key == 0 {
					continue
				}
				if cur := merged_inst_attr[slot.key] {
					merged_inst_attr[slot.key] = ProfAttrSlot{
						key:   slot.key
						calls: cur.calls + slot.calls
						ns:    cur.ns + slot.ns
					}
				} else {
					merged_inst_attr[slot.key] = slot
				}
			}
		}
		mut top_inst := []ProfAttrSlot{cap: merged_inst_attr.len}
		for _, v in merged_inst_attr {
			top_inst << v
		}
		for i := 0; i < top_inst.len && i < 15; i++ {
			mut best := i
			for j := i + 1; j < top_inst.len; j++ {
				if top_inst[j].calls > top_inst[best].calls {
					best = j
				}
			}
			if best != i {
				tmp := top_inst[i]
				top_inst[i] = top_inst[best]
				top_inst[best] = tmp
			}
			s := top_inst[i]
			sym_id := GlobalSymbolId(s.key >> 32)
			fid := u32(s.key)
			sym_name := if sym_id != nil_global_symbol_id && !isnil(env) {
				env.symbol_name(sym_id)
			} else {
				'<anon>'
			}
			fname := if fid != 0 && !isnil(env) && int(fid) <= env.files.len {
				sf := env.files[int(fid) - 1]
				if !isnil(sf) { sf.file_name } else { '<unknown>' }
			} else {
				'<unknown>'
			}
			eprintln('  inst_top[${i}]: ${sym_name} (${fname}) calls=${s.calls} time=${f64(s.ns) / 1e6:.2f}ms')
		}
	}
}
