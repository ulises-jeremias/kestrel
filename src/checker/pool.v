module checker

import ast
import binder
import mem
import module as tsmod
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
		cpus := runtime.nr_cpus()
		max_fast := if cpus > 8 {
			8
		} else if cpus > 1 {
			cpus
		} else {
			4
		}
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
				}
			}
			cpus := runtime.nr_cpus()
			least := if active_files <= 16 && total_nodes <= 8000 {
				if cpus < 2 { cpus } else { 2 }
			} else if cpus < 4 {
				cpus
			} else {
				4
			}
			mut cap_w := if cpus < 8 { cpus } else { 8 }
			if non_lib_files > 0 && non_lib_files <= 128 && total_nodes <= 160_000 && cap_w > 4 {
				cap_w = 4
			}
			eff_files := if non_lib_files > 0 { non_lib_files } else { active_files }
			by_files := (eff_files + 7) / 8
			by_nodes := int(total_nodes / 3000)
			filled := if by_files > by_nodes { by_files } else { by_nodes }
			eff_w = if filled < least {
				least
			} else if filled > cap_w {
				cap_w
			} else {
				filled
			}
			if eff_w > active_files && active_files > 0 {
				eff_w = active_files
			} else if active_files == 0 && env.files.len > 0 {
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
