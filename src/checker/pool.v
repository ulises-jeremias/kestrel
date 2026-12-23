module checker

import ast
import binder
import diag
import mem
import module as tsmod
import os
import runtime
import sync
import time

pub struct CheckerPoolOptions {
pub mut:
	mode         CheckExecutionMode = .parallel
	checker_count int                = 4
	cancel       &mem.CancelToken   = unsafe { nil }
}

pub fn resolve_pool_options(opts tsmod.CompilerOptions, cancel &mem.CancelToken) CheckerPoolOptions {
	if opts.single_threaded == .ts_true {
		return CheckerPoolOptions{
			mode: .single_threaded
			checker_count: 1
			cancel: unsafe { cancel }
		}
	}
	if opts.fast == .ts_true {
		cpus := runtime.nr_cpus()
		default_fast := if cpus > 4 { 4 } else if cpus > 1 { cpus } else { 4 }
		n := if cc := opts.checkers {
			cc
		} else {
			default_fast
		}
		return CheckerPoolOptions{
			mode: .fast
			checker_count: n
			cancel: unsafe { cancel }
		}
	}
	n := if cc := opts.checkers {
		if cc > 0 { cc } else { 4 }
	} else {
		4
	}
	return CheckerPoolOptions{
		mode: if n == 1 { CheckExecutionMode.single_threaded } else { CheckExecutionMode.parallel }
		checker_count: n
		cancel: unsafe { cancel }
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
		return run_fast_check(env, pool_opts.checker_count, pool_opts.cancel)
	}
	if pool_opts.mode == .single_threaded || pool_opts.checker_count <= 1 || env.files.len <= 1 {
		return run_single_threaded_check(env, pool_opts.cancel)
	}
	return run_parallel_check(env, pool_opts.checker_count, pool_opts.cancel)
}

fn run_single_threaded_check(env &ProgramEnv, cancel &mem.CancelToken) CheckResult {
	t0 := time.ticks()
	mut empty_rels := [5]RelationCache{}
	mut c := new_checker(env, unsafe { nil }, empty_rels, unsafe { nil }, .single_threaded,
		false, 0, cancel)
	mut all_diags := env.merge_diagnostics.clone()

	prof := os.getenv('KESTREL_PROFILE') != ''
	for i in 0 .. env.files.len {
		if !isnil(cancel) && cancel.is_cancelled() {
			break
		}
		diags := c.check_source_file(i)
		for d in diags {
			all_diags << d
		}
		if prof && (i + 1) % 500 == 0 {
			mut msg_bytes := u64(0)
			for d in all_diags {
				msg_bytes += u64(d.message.len)
			}
			eprintln('1T_PROG ${i + 1}/${env.files.len} diags=${all_diags.len}(msg_mb=${msg_bytes / 1048576}) types=${c.store.types.count()} sigs=${c.store.signatures.count()} nt=${c.node_types.len} lp=${c.lazy_props.len} fs=${c.flow_state_entries.len}')
		}
	}

	sort_diagnostics_deterministically(mut all_diags, env)
	all_diags = deduplicate_sorted_diagnostics(all_diags)
	elapsed := u64(time.ticks() - t0)
	stats := collect_checker_stats(env, c.store, c.relations, elapsed, u64(env.files.len),
		0, 0)

	c.store.free()
	c.free()

	return CheckResult{
		diagnostics: all_diags
		stats: stats
		cancelled: !isnil(cancel) && cancel.is_cancelled()
	}
}

struct ParallelWorkerResult {
mut:
	diags         []diag.Diagnostic
	types_count   u64
	inst_count    u64
	assign_cache  u64
	id_cache      u64
	sub_cache     u64
	ssub_cache    u64
	comp_cache    u64
}

fn run_parallel_check(env &ProgramEnv, worker_count int, cancel &mem.CancelToken) CheckResult {
	t0 := time.ticks()
	n := env.files.len
	eff_workers := if worker_count > n { n } else { worker_count }

	// Partition files evenly across independent checkers (matching TS7 default 4-checker partitioning)
	mut buckets := [][]int{len: eff_workers}
	for i in 0 .. n {
		buckets[i % eff_workers] << i
	}

	mut results := []ParallelWorkerResult{len: eff_workers}
	mut res_mu := sync.new_mutex()
	mut threads := []thread{cap: eff_workers}

	for w in 0 .. eff_workers {
		file_indices := buckets[w]
		threads << spawn fn [env, file_indices, cancel, w, mut results, mut res_mu] () {
			mut empty_rels := [5]RelationCache{}
			mut c := new_checker(env, unsafe { nil }, empty_rels, unsafe { nil }, .parallel,
				false, w, cancel)
			mut w_diags := []diag.Diagnostic{}
			for fidx in file_indices {
				if !isnil(cancel) && cancel.is_cancelled() {
					break
				}
				fdiags := c.check_source_file(fidx)
				for d in fdiags {
					w_diags << d
				}
			}
			wr := ParallelWorkerResult{
				diags: w_diags
				types_count: u64(c.store.types.count())
				inst_count: c.store.instantiation_count
				assign_cache: c.relations[int(RelationKind.assignable)].count()
				id_cache: c.relations[int(RelationKind.identical)].count()
				sub_cache: c.relations[int(RelationKind.subtype)].count()
				ssub_cache: c.relations[int(RelationKind.strict_subtype)].count()
				comp_cache: c.relations[int(RelationKind.comparable)].count()
			}
			c.store.free()
			c.free()
			res_mu.lock()
			results[w] = wr
			res_mu.unlock()
		}()
	}

	for th in threads {
		th.wait()
	}

	mut all_diags := env.merge_diagnostics.clone()
	mut total_syms := u64(0)
	for bf in env.bound_files {
		total_syms += u64(bf.symbol_count)
	}
	mut stats := CheckerStats{
		identifiers: env.total_identifiers
		symbols: total_syms
		files_checked: u64(n)
	}

	for r in results {
		for d in r.diags {
			all_diags << d
		}
		stats.types += r.types_count
		stats.instantiations += r.inst_count
		stats.assignability_cache_size += r.assign_cache
		stats.identity_cache_size += r.id_cache
		stats.subtype_cache_size += r.sub_cache
		stats.strict_subtype_cache_size += r.ssub_cache
		stats.comparable_cache_size += r.comp_cache
	}

	sort_diagnostics_deterministically(mut all_diags, env)
	all_diags = deduplicate_sorted_diagnostics(all_diags)
	stats.check_time_ns = u64(time.ticks() - t0)

	return CheckResult{
		diagnostics: all_diags
		stats: stats
		cancelled: !isnil(cancel) && cancel.is_cancelled()
	}
}
