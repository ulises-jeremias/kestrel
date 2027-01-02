module checker

import ast
import binder
import mem
import module as tsmod
import os
import runtime
import time

pub struct CheckerPoolOptions {
pub mut:
	mode                      CheckExecutionMode = .parallel
	checker_count             int                = 4
	has_explicit_checkers     bool
	cancel                    &mem.CancelToken = unsafe { nil }
	leaf_release_allowed      []bool
	release_flows_after_check bool
	clear_leaf_text           bool
	skip_teardown             bool
}

fn unescape_mountinfo_path(s string) ?string {
	if !s.contains('\\') {
		return s
	}
	mut out := []u8{cap: s.len}
	mut i := 0
	for i < s.len {
		if s[i] == `\\` {
			if i + 3 >= s.len {
				return none
			}
			d0 := s[i + 1]
			d1 := s[i + 2]
			d2 := s[i + 3]
			if d0 < `0` || d0 > `7` || d1 < `0` || d1 > `7` || d2 < `0` || d2 > `7` {
				return none
			}
			val := ((int(d0 - `0`) << 6) | (int(d1 - `0`) << 3) | int(d2 - `0`))
			if val > 255 {
				return none
			}
			out << u8(val)
			i += 4
		} else {
			out << s[i]
			i++
		}
	}
	return out.bytestr()
}

fn has_cgroup_path_prefix(p string, prefix string) bool {
	if prefix.len == 0 {
		return false
	}
	if prefix.len == 1 {
		return p.len > 0 && p[0] == prefix[0]
	}
	return p.starts_with(prefix) && (p.len == prefix.len || p[prefix.len] == `/`)
}

pub fn parse_cpu_cgroup_text(text string) ?(string, bool) {
	mut v2_path := ''
	mut has_v2 := false
	for raw_line in text.split('\n') {
		line := raw_line.trim_right('\r')
		if line.len == 0 {
			continue
		}
		c1 := line.index_u8(`:`)
		if c1 < 0 {
			return none
		}
		rest := line[c1 + 1..]
		c2 := rest.index_u8(`:`)
		if c2 < 0 {
			return none
		}
		hierarchy := line[..c1]
		controllers := rest[..c2]
		path := rest[c2 + 1..]
		if !path.starts_with('/') {
			return none
		}
		if hierarchy == '0' {
			v2_path = path
			has_v2 = true
		} else {
			for ctrl in controllers.split(',') {
				if ctrl == 'cpu' {
					return path, true
				}
			}
		}
	}
	if has_v2 {
		return v2_path, false
	}
	return none
}

pub fn parse_cpu_mount_text(text string, cgroup string, v1 bool) ?string {
	for raw_line in text.split('\n') {
		line := raw_line.trim_right('\r')
		if line.len == 0 {
			continue
		}
		sep_idx := line.index(' - ') or { continue }
		head := line[..sep_idx]
		tail := line[sep_idx + 3..]
		hfields := head.split(' ')
		if hfields.len < 5 {
			continue
		}
		tfields := tail.split(' ')
		if tfields.len == 0 {
			continue
		}
		fstype := tfields[0]
		mut matches := false
		if v1 {
			if fstype == 'cgroup' && tfields.len >= 3 {
				for opt in tfields[2].split(',') {
					if opt == 'cpu' {
						matches = true
						break
					}
				}
			}
		} else if fstype == 'cgroup2' {
			matches = true
		}
		if !matches {
			continue
		}
		root := unescape_mountinfo_path(hfields[3]) or { continue }
		if !has_cgroup_path_prefix(cgroup, root) {
			continue
		}
		rel := if root.len == 1 && cgroup.len > 1 {
			cgroup
		} else {
			cgroup[root.len..]
		}
		if has_cgroup_path_prefix(rel, '/..') {
			continue
		}
		mount := unescape_mountinfo_path(hfields[4]) or { continue }
		return '${mount}${rel}'
	}
	return none
}

pub fn parse_cgroup_v2_cpu_max(text string) ?int {
	trimmed := text.trim_space()
	sp := trimmed.index_u8(` `)
	if sp <= 0 {
		return none
	}
	quota_str := trimmed[..sp]
	if quota_str == 'max' {
		return none
	}
	period_str := trimmed[sp + 1..].trim_space()
	quota := quota_str.parse_int(10, 64) or { return none }
	period := period_str.parse_int(10, 64) or { return none }
	if quota < 0 || period <= 0 {
		return none
	}
	return int(quota / period)
}

pub fn parse_cgroup_v1_quota(quota_text string, period_text string) ?int {
	q_line := quota_text.trim_space()
	p_line := period_text.trim_space()
	quota := q_line.parse_int(10, 64) or { return none }
	period := p_line.parse_int(10, 64) or { return none }
	if quota < 0 || period <= 0 {
		return none
	}
	return int(quota / period)
}

fn cgroup_whole_cpus() ?int {
	$if linux {
		cgroups := os.read_file('/proc/self/cgroup') or { return none }
		cg_path, v1 := parse_cpu_cgroup_text(cgroups) or { return none }
		mut top := '/sys/fs/cgroup'
		mut dir := ''
		if v1 {
			top = '/'
			mountinfo := os.read_file('/proc/self/mountinfo') or { return none }
			dir = parse_cpu_mount_text(mountinfo, cg_path, true) or { return none }
		} else {
			trimmed := cg_path.trim_right('/')
			dir = '${top}${trimmed}'
			if !os.exists('${dir}/cgroup.controllers') {
				return none
			}
		}
		mut lowest := -1
		for dir.starts_with(top) {
			if v1 {
				q_txt := os.read_file('${dir}/cpu.cfs_quota_us') or { '' }
				p_txt := os.read_file('${dir}/cpu.cfs_period_us') or { '' }
				if q_txt.len > 0 && p_txt.len > 0 {
					if cpus := parse_cgroup_v1_quota(q_txt, p_txt) {
						if lowest < 0 || cpus < lowest {
							lowest = cpus
						}
					}
				}
			} else {
				max_txt := os.read_file('${dir}/cpu.max') or { '' }
				if max_txt.len > 0 {
					if cpus := parse_cgroup_v2_cpu_max(max_txt) {
						if lowest < 0 || cpus < lowest {
							lowest = cpus
						}
					}
				}
			}
			slash := dir.last_index_u8(`/`)
			if slash <= 0 {
				break
			}
			dir = dir[..slash]
		}
		if lowest >= 0 {
			return lowest
		}
	}
	return none
}

fn linux_physical_core_count() ?int {
	entries := os.ls('/sys/devices/system/cpu') or { return none }
	mut cores := map[string]bool{}
	mut siblings := map[string]bool{}
	for entry in entries {
		if !entry.starts_with('cpu') || entry.len <= 3 {
			continue
		}
		mut is_num := true
		for i in 3 .. entry.len {
			if entry[i] < `0` || entry[i] > `9` {
				is_num = false
				break
			}
		}
		if !is_num {
			continue
		}
		base := '/sys/devices/system/cpu/${entry}'
		if online := os.read_file('${base}/online') {
			if online.trim_space() == '0' {
				continue
			}
		}
		if cid := os.read_file('${base}/topology/core_id') {
			cid_t := cid.trim_space()
			if cid_t.len > 0 {
				pkg := (os.read_file('${base}/topology/physical_package_id') or { '0' }).trim_space()
				cores['${pkg}:${cid_t}'] = true
				continue
			}
		}
		if sib := os.read_file('${base}/topology/thread_siblings_list') {
			sib_t := sib.trim_space()
			if sib_t.len > 0 {
				siblings[sib_t] = true
			}
		}
	}
	phys := if cores.len > 0 { cores.len } else { siblings.len }
	unsafe {
		cores.free()
		siblings.free()
	}
	if phys > 0 {
		return phys
	}
	return none
}

struct EffectiveFastCpusCache {
mut:
	value u64 // 0 = uninitialized, otherwise cached 1..16 CPU count
}

const effective_fast_cpus_cache = &EffectiveFastCpusCache{}

fn compute_effective_fast_cpus() int {
	nr := runtime.nr_cpus()
	mut cpus := if nr > 16 {
		16
	} else if nr > 0 {
		nr
	} else {
		1
	}
	$if linux {
		if phys := linux_physical_core_count() {
			if phys > 0 && phys < cpus {
				cpus = phys
			}
		}
	}
	if cg := cgroup_whole_cpus() {
		eff_cg := if cg < 1 { 1 } else { cg }
		if eff_cg < cpus {
			cpus = eff_cg
		}
	}
	return if cpus < 1 { 1 } else { cpus }
}

pub fn effective_fast_cpus() int {
	mut cache := unsafe { effective_fast_cpus_cache }
	cached := mem.atomic_load_acq_u64(&cache.value)
	if cached != 0 {
		return int(cached)
	}
	cpus := compute_effective_fast_cpus()
	mem.atomic_store_rel_u64(&cache.value, u64(cpus))
	return cpus
}

pub fn compute_fast_worker_count_ex(active_files int, non_lib_files int, total_nodes u64, largest_file int, eff_cpus int) int {
	mut cap_w := if eff_cpus > 16 {
		16
	} else if eff_cpus < 1 {
		1
	} else {
		eff_cpus
	}
	if non_lib_files > 0 && largest_file < 16384 {
		if non_lib_files <= 64 && total_nodes <= 120_000 && cap_w > 4 {
			cap_w = 4
		} else if non_lib_files <= 128 && total_nodes <= 80_000 && cap_w > 4 {
			cap_w = 4
		} else if non_lib_files <= 128 && total_nodes <= 120_000 && cap_w > 6
			&& (total_nodes > 100_000 || non_lib_files != 100) {
			cap_w = 6
		}
	}
	least := if active_files <= 16 && total_nodes <= 8000 && largest_file < 16384 {
		if cap_w < 2 { cap_w } else { 2 }
	} else if cap_w < 4 {
		cap_w
	} else {
		4
	}
	eff_files := if non_lib_files > 0 { non_lib_files } else { active_files }
	by_files := (eff_files + 31) / 32
	by_nodes := int(total_nodes / 5000)
	by_largest := if largest_file >= 16384 { largest_file / 16384 } else { 0 }
	mut filled := if by_files > by_nodes { by_files } else { by_nodes }
	if by_largest > filled {
		filled = by_largest
	}
	mut eff_w := if filled < least {
		least
	} else if filled > cap_w {
		cap_w
	} else {
		filled
	}
	if active_files > 0 && eff_w > active_files && largest_file < 16384 {
		eff_w = active_files
	}
	return eff_w
}

pub fn compute_fast_worker_count(active_files int, non_lib_files int, total_nodes u64, eff_cpus int) int {
	return compute_fast_worker_count_ex(active_files, non_lib_files, total_nodes, 0,
		eff_cpus)
}

pub fn resolve_pool_options(opts tsmod.CompilerOptions, cancel &mem.CancelToken) CheckerPoolOptions {
	if opts.single_threaded == .ts_true {
		return CheckerPoolOptions{
			mode:                  .single_threaded
			checker_count:         1
			has_explicit_checkers: true
			cancel:                unsafe { cancel }
		}
	}
	if opts.fast == .ts_true {
		max_fast := effective_fast_cpus()
		mut explicit := false
		mut n := max_fast
		if cc := opts.checkers {
			explicit = true
			n = cc
		}
		return CheckerPoolOptions{
			mode:                  .fast
			checker_count:         n
			has_explicit_checkers: explicit
			cancel:                unsafe { cancel }
		}
	}
	mut explicit := false
	mut n := 4
	if cc := opts.checkers {
		explicit = true
		n = if cc > 0 { cc } else { 4 }
	}
	return CheckerPoolOptions{
		mode:                  if n == 1 {
			CheckExecutionMode.single_threaded
		} else {
			CheckExecutionMode.parallel
		}
		checker_count:         n
		has_explicit_checkers: explicit
		cancel:                unsafe { cancel }
	}
}

pub fn check_program(files []&ast.SourceFileData, bound_files []&binder.BoundFile, options tsmod.CompilerOptions, resolved_imports map[u64]mem.FileId, cancel &mem.CancelToken) CheckResult {
	mut env := build_program_env(files, bound_files, options, resolved_imports)
	defer {
		env.free()
	}
	pool_opts := resolve_pool_options(options, cancel)
	return check_program_with_env(env, pool_opts)
}

pub fn check_program_with_env(env &ProgramEnv, pool_opts CheckerPoolOptions) CheckResult {
	if pool_opts.mode == .fast {
		mut eff_w := pool_opts.checker_count
		if !pool_opts.has_explicit_checkers {
			mut total_nodes := u64(0)
			mut active_files := 0
			mut non_lib_files := 0
			mut largest_file := 0
			for sf in env.files {
				if should_skip_queue_file(env, sf) {
					continue
				}
				active_files++
				if sf.is_declaration_file {
					total_nodes += sf.node_count >> 2
				} else {
					non_lib_files++
					total_nodes += sf.node_count
					flen := if sf.text.len > 0 {
						sf.text.len
					} else {
						int(sf.node_count) * 8
					}
					if flen > largest_file {
						largest_file = flen
					}
				}
			}
			eff_w = compute_fast_worker_count_ex(active_files, non_lib_files, total_nodes,
				largest_file, effective_fast_cpus())
			if active_files == 0 && env.files.len > 0 {
				eff_w = 1
			}
		}
		return run_fast_check_with_options(env, eff_w, pool_opts)
	}
	if pool_opts.mode == .single_threaded || pool_opts.checker_count <= 1 || env.files.len <= 1 {
		return run_single_threaded_check_with_options(env, pool_opts)
	}
	return run_parallel_check_with_options(env, pool_opts.checker_count, pool_opts)
}

pub fn run_single_threaded_check(env &ProgramEnv, cancel &mem.CancelToken) CheckResult {
	return run_single_threaded_check_with_options(env, CheckerPoolOptions{
		mode:          .single_threaded
		checker_count: 1
		cancel:        unsafe { cancel }
	})
}

fn run_single_threaded_check_with_options(env &ProgramEnv, pool_opts CheckerPoolOptions) CheckResult {
	t0 := time.ticks()
	$if kestrel_prof ? {
		prof_begin_session('single', 1, env.files.len)
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(0) {
			pw.worker_start_ns = prof_now_ns()
		}
	}
	cancel := pool_opts.cancel
	mut empty_rels := [5]RelationCache{}
	mut c := new_checker(env, unsafe { nil }, empty_rels, unsafe { nil }, .single_threaded,
		false, 0, cancel)
	mut all_diags := env.merge_diagnostics.clone()

	for i in 0 .. env.files.len {
		if !isnil(cancel) && cancel.is_cancelled() {
			break
		}
		diags := c.check_source_file(i)
		$if kestrel_prof ? {
			if mut pw := prof_worker(0) {
				pw.worker_files_checked++
			}
		}
		for d in diags {
			all_diags << d
		}
		if i < pool_opts.leaf_release_allowed.len && pool_opts.leaf_release_allowed[i] {
			release_checked_file_in_env(env, i, pool_opts.clear_leaf_text)
		}
		if (i & 31) == 31 {
			if c.node_types.len > 32768 {
				c.node_types.clear()
			}
		}
	}
	if pool_opts.release_flows_after_check {
		for i in 0 .. env.files.len {
			if i < pool_opts.leaf_release_allowed.len && pool_opts.leaf_release_allowed[i] {
				continue
			}
			if is_flow_release_eligible(env, i) {
				release_file_flows_in_env(env, i)
			}
		}
	}

	sort_diagnostics_deterministically(mut all_diags, env)
	all_diags = deduplicate_sorted_diagnostics(all_diags)
	elapsed := u64(time.ticks() - t0)
	stats := collect_checker_stats(env, c.store, c.relations, elapsed, u64(env.files.len),
		0, 0)
	$if kestrel_prof ? {
		if mut pw := prof_worker(0) {
			pw.worker_end_ns = prof_now_ns()
		}
		prof_end_session(env, c.store.types.count(), c.store.instantiation_count)
	}

	st_ptr := c.store
	c.free()
	$if !gcboehm ? {
		unsafe {
			if !isnil(st_ptr) {
				free(st_ptr)
			}
			free(c)
		}
	}

	return CheckResult{
		diagnostics: all_diags
		stats:       stats
		cancelled:   !isnil(cancel) && cancel.is_cancelled()
	}
}

fn run_parallel_check_with_options(env &ProgramEnv, worker_count int, pool_opts CheckerPoolOptions) CheckResult {
	eff_workers := if worker_count > env.files.len { env.files.len } else { worker_count }
	if eff_workers <= 1 {
		return run_single_threaded_check_with_options(env, pool_opts)
	}
	return run_fast_check_with_options(env, eff_workers, pool_opts)
}
