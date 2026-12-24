module program

import diag
import emit
import fs
import mem
import module as tsmod
import os
import sync
import time

pub struct BuildRunOptions {
pub mut:
	build_cmd   tsmod.ParsedBuildCommandLine
	fsys        fs.VFS = fs.new_os_fs()
	current_dir string
	lib_dir     string
	lib_cache   &LibSnapshotStore = unsafe { nil }
	cancel      &mem.CancelToken  = unsafe { nil }
	log_fn      ?fn (string)
}

pub struct BuildResult {
pub mut:
	status        diag.ExitStatus = .success
	diagnostics   []diag.Diagnostic
	statistics    ProgramStatistics
	built_count   int
	skipped_count int
	cleaned_files []string
	dry_actions   []string
}

struct BuildProjectNode {
pub mut:
	idx           int
	config_path   string
	canon_path    string
	parsed        tsmod.ParsedCommandLine
	deps          []int
	dependents    []int
	depth         int
	has_errors    bool
	is_referenced bool
}

struct BuildGraphState {
mut:
	nodes         []BuildProjectNode
	node_by_canon map[string]int
	visit_state   map[string]int
	stack         []string
	topo_order    []int
	diags         []diag.Diagnostic
	cycle_found   bool
}

struct BuildProjectOutcome {
mut:
	built           bool
	outputs_emitted bool
	up_to_date      bool
	has_errors      bool
	diagnostics     []diag.Diagnostic
	stats           ProgramStatistics
	log_lines       []string
	dry_lines       []string
}

fn log_msg(opts &BuildRunOptions, msg string) {
	if cb := opts.log_fn {
		cb(msg)
	}
}

// resolve_project_config_path resolves a project CLI argument to its `tsconfig.json` file path.
pub fn resolve_project_config_path(raw string, fsys fs.VFS, current_dir string) string {
	abs := fs.get_normalized_absolute_path(raw, current_dir)
	if fsys.directory_exists(abs) {
		return fs.combine_paths(abs, 'tsconfig.json')
	}
	return abs
}

// run_build executes a `--build` (`-b`) DAG build across project references.
pub fn run_build(opts BuildRunOptions) BuildResult {
	t_start := time.sys_mono_now()
	cur_dir := if opts.current_dir != '' {
		fs.normalize_path(opts.current_dir)
	} else {
		fs.normalize_path(os.getwd())
	}
	dir_cache := new_sharded_dir_cache(opts.fsys)
	eff_fs := fs.VFS(dir_cache)
	case_sensitive := eff_fs.use_case_sensitive_file_names()
	ext_cache := tsmod.new_extended_config_cache()
	lib_dir := resolve_default_lib_dir(opts.lib_dir, eff_fs, cur_dir)
	eff_lib_cache := if isnil(opts.lib_cache) {
		new_lib_snapshot_store('')
	} else {
		unsafe { opts.lib_cache }
	}

	mut result := BuildResult{}
	result.statistics.is_aggregate = true

	mut gs := BuildGraphState{}

	// Load project graph and perform DFS cycle detection + topological postorder
	mut root_configs := []string{cap: opts.build_cmd.projects.len}
	for p in opts.build_cmd.projects {
		root_configs << resolve_project_config_path(p, eff_fs, cur_dir)
	}

	for cfg in root_configs {
		_ = visit_project_dfs(cfg, false, cur_dir, eff_fs, case_sensitive, ext_cache,
			opts.build_cmd.compiler_options, mut gs)
	}

	mut nodes := gs.nodes.clone()
	topo_order := gs.topo_order.clone()
	mut graph_diags := gs.diags.clone()

	if gs.cycle_found {
		result.diagnostics = graph_diags
		result.status = .project_reference_invalid
		result.statistics.projects_in_scope = nodes.len
		result.statistics.total_time_ns = time.sys_mono_now() - t_start
		return result
	}

	// Validate referenced projects (composite: true, !noEmit) and compute DAG depths
	for i in topo_order {
		mut max_dep_depth := -1
		for dep_idx in nodes[i].deps {
			if nodes[dep_idx].depth > max_dep_depth {
				max_dep_depth = nodes[dep_idx].depth
			}
			nodes[dep_idx].dependents << i
		}
		nodes[i].depth = max_dep_depth + 1

		if nodes[i].is_referenced {
			if !nodes[i].parsed.compiler_options.composite.is_true()
				&& nodes[i].parsed.errors.len == 0 {
				graph_diags << diag.new_diagnostic_by_code(0, nodes[i].config_path, 0,
					0, 6306, nodes[i].config_path)
				nodes[i].has_errors = true
			}
			if nodes[i].parsed.compiler_options.no_emit.is_true() {
				graph_diags << diag.new_diagnostic_by_code(0, nodes[i].config_path, 0,
					0, 6310, nodes[i].config_path)
				nodes[i].has_errors = true
			}
		}
		for e in nodes[i].parsed.errors {
			mut fixed_e := e
			if fixed_e.start == 0 && fixed_e.length == 0
				&& fixed_e.code in [u32(5083), 18003] {
				fixed_e.file_name = ''
			}
			graph_diags << fixed_e
			if fixed_e.category == .error {
				nodes[i].has_errors = true
			}
		}
	}

	result.statistics.projects_in_scope = nodes.len

	// Handle --clean mode
	if opts.build_cmd.build_options.clean.is_true() {
		mut deleted := []string{}
		for i in topo_order {
			n_item := nodes[i]
			files_to_clean := collect_project_output_files(&n_item, eff_fs)
			for fpath in files_to_clean {
				if eff_fs.file_exists(fpath) {
					if opts.build_cmd.build_options.dry.is_true() {
						msg := 'A non-dry build would delete file: ${fpath}'
						result.dry_actions << msg
						log_msg(&opts, msg)
					} else {
						mut mut_fs := unsafe { eff_fs }
						mut_fs.remove(fpath) or {}
						deleted << fpath
					}
				}
			}
		}
		result.cleaned_files = deleted
		result.diagnostics = graph_diags
		result.status = if has_error_diag(graph_diags) {
			diag.ExitStatus.diagnostics_outputs_skipped
		} else {
			diag.ExitStatus.success
		}
		result.statistics.total_time_ns = time.sys_mono_now() - t_start
		return result
	}

	if opts.build_cmd.build_options.verbose.is_true() && !opts.build_cmd.build_options.clean.is_true()
		&& nodes.len > 0 {
		mut proj_lines := []string{cap: nodes.len}
		for i in topo_order {
			rel := fs.get_relative_path_from_directory(cur_dir, nodes[i].config_path,
				fs.ComparePathsOptions{
					use_case_sensitive_file_names: case_sensitive
					current_directory:             cur_dir
				})
			proj_lines << '\n    * ${rel}'
		}
		d_hdr := diag.new_diagnostic_by_code(0, '', 0, 0, 6355, proj_lines.join(''))
		ts := format_watch_time(time.now())
		log_msg(&opts, '${ts} - ${d_hdr.message}\n')
	}

	// Group topo_order by DAG depth so each depth level can execute concurrently
	mut max_depth := 0
	for i in topo_order {
		if nodes[i].depth > max_depth {
			max_depth = nodes[i].depth
		}
	}
	mut levels := [][]int{len: max_depth + 1}
	for i in topo_order {
		levels[nodes[i].depth] << i
	}

	builders := if b_cnt := opts.build_cmd.build_options.builders {
		if b_cnt > 0 { b_cnt } else { 1 }
	} else {
		1
	}

	mut outcomes := []BuildProjectOutcome{len: nodes.len}
	mut failed_upstream := []bool{len: nodes.len}
	stop_on_errors := opts.build_cmd.build_options.stop_build_on_errors.is_true()

	for lvl in levels {
		if lvl.len == 0 {
			continue
		}
		if !isnil(opts.cancel) && opts.cancel.is_cancelled() {
			break
		}
		if builders <= 1 || lvl.len <= 1 {
			for idx in lvl {
				if !isnil(opts.cancel) && opts.cancel.is_cancelled() {
					break
				}
				n_item := nodes[idx]
				outcomes[idx] = build_single_project(&n_item, &failed_upstream, stop_on_errors,
					&opts, eff_fs, dir_cache, cur_dir, lib_dir, eff_lib_cache)
				if outcomes[idx].has_errors || nodes[idx].has_errors {
					mark_dependents_failed(idx, &nodes, mut failed_upstream)
				}
			}
		} else {
			eff_b := if builders < lvl.len { builders } else { lvl.len }
			mut lvl_cursor := 0
			mut lvl_mu := sync.new_mutex()
			nodes_ref := &nodes
			failed_ref := &failed_upstream
			opts_ref := &opts
			mut threads := []thread{cap: eff_b}
			for _ in 0 .. eff_b {
				threads << spawn fn [lvl, nodes_ref, failed_ref, stop_on_errors, opts_ref, eff_fs, dir_cache, cur_dir, lib_dir, eff_lib_cache, mut lvl_cursor, mut lvl_mu, mut outcomes] () {
					for {
						lvl_mu.lock()
						pos := lvl_cursor
						if pos >= lvl.len {
							lvl_mu.unlock()
							break
						}
						lvl_cursor++
						lvl_mu.unlock()
						idx := lvl[pos]
						out := build_single_project(&(*nodes_ref)[idx], failed_ref, stop_on_errors,
							opts_ref, eff_fs, dir_cache, cur_dir, lib_dir, eff_lib_cache)
						lvl_mu.lock()
						outcomes[idx] = out
						lvl_mu.unlock()
					}
				}()
			}
			for th in threads {
				th.wait()
			}
			for idx in lvl {
				if outcomes[idx].has_errors || nodes[idx].has_errors {
					mark_dependents_failed(idx, &nodes, mut failed_upstream)
				}
			}
		}
	}

	// Aggregate in deterministic topological order
	mut all_diags := graph_diags.clone()
	mut any_emitted := false
	for idx in topo_order {
		out := outcomes[idx]
		for line in out.log_lines {
			log_msg(&opts, line)
		}
		for dl in out.dry_lines {
			result.dry_actions << dl
		}
		for d in out.diagnostics {
			all_diags << d
		}
		if out.built {
			result.built_count++
			result.statistics.projects_built++
		} else if out.up_to_date {
			result.skipped_count++
		}
		if out.outputs_emitted {
			any_emitted = true
		}
		result.statistics.aggregate(&out.stats)
	}

	result.diagnostics = diag.deduplicate_diagnostics(all_diags)
	result.status = diag.compute_exit_status(result.diagnostics, any_emitted)
	result.statistics.total_time_ns = time.sys_mono_now() - t_start
	dir_cache.free()
	return result
}

fn mark_dependents_failed(idx int, nodes &[]BuildProjectNode, mut failed []bool) {
	failed[idx] = true
	for dep_idx in (*nodes)[idx].dependents {
		if !failed[dep_idx] {
			mark_dependents_failed(dep_idx, nodes, mut failed)
		}
	}
}

fn visit_project_dfs(config_path string, is_referenced bool, cur_dir string, fsys fs.VFS, case_sensitive bool, ext_cache &tsmod.ExtendedConfigCache, cli_opts tsmod.CompilerOptions, mut gs BuildGraphState) int {
	canon := fs.get_canonical_file_name(config_path, case_sensitive)
	state := gs.visit_state[canon] or { 0 }
	if state == 1 {
		gs.cycle_found = true
		mut cycle_start := 0
		for i, s in gs.stack {
			if fs.get_canonical_file_name(s, case_sensitive) == canon {
				cycle_start = i
				break
			}
		}
		mut cycle_chain := gs.stack[cycle_start..].clone()
		cycle_chain << config_path
		gs.diags << diag.new_diagnostic_by_code(0, config_path, 0, 0, 6202, cycle_chain.join(' -> '))
		return -1
	}
	if state == 2 {
		existing_idx := gs.node_by_canon[canon] or { -1 }
		if existing_idx >= 0 && is_referenced {
			gs.nodes[existing_idx].is_referenced = true
		}
		return existing_idx
	}

	gs.visit_state[canon] = 1
	gs.stack << config_path

	parsed := tsmod.parse_tsconfig(config_path, fsys, cur_dir, cli_opts, unsafe { ext_cache })

	idx := gs.nodes.len
	gs.nodes << BuildProjectNode{
		idx:           idx
		config_path:   config_path
		canon_path:    canon
		parsed:        parsed
		is_referenced: is_referenced
	}
	gs.node_by_canon[canon] = idx

	mut dep_indices := []int{}
	for ref in parsed.project_references {
		ref_cfg := tsmod.resolve_project_reference_path(&ref)
		if ref.circular {
			continue
		}
		dep_idx := visit_project_dfs(ref_cfg, true, cur_dir, fsys, case_sensitive, ext_cache,
			cli_opts, mut gs)
		if dep_idx >= 0 && dep_idx !in dep_indices {
			dep_indices << dep_idx
		}
	}
	gs.nodes[idx].deps = dep_indices

	gs.stack.pop()
	gs.visit_state[canon] = 2
	gs.topo_order << idx
	return idx
}

fn build_single_project(node &BuildProjectNode, failed_upstream &[]bool, stop_on_errors bool, opts &BuildRunOptions, fsys fs.VFS, dir_cache &ShardedDirCache, cur_dir string, lib_dir string, lib_cache &LibSnapshotStore) BuildProjectOutcome {
	mut out := BuildProjectOutcome{}
	verbose := opts.build_cmd.build_options.verbose.is_true()
	force := opts.build_cmd.build_options.force.is_true()
	dry := opts.build_cmd.build_options.dry.is_true()

	// Check upstream failure if stopBuildOnErrors
	if stop_on_errors {
		for dep_idx in node.deps {
			if (*failed_upstream)[dep_idx] {
				if verbose {
					out.log_lines << "Skipping build of project '${node.config_path}' due to upstream errors"
				}
				out.has_errors = true
				return out
			}
		}
	}

	if node.has_errors {
		out.has_errors = true
		return out
	}

	rel_cfg := fs.get_relative_path_from_directory(cur_dir, node.config_path, fs.ComparePathsOptions{
		use_case_sensitive_file_names: fsys.use_case_sensitive_file_names()
		current_directory:             cur_dir
	})

	if node.parsed.file_names.len == 0 && node.parsed.project_references.len > 0 {
		// Solution tsconfig.json (references only, no files)
		if verbose {
			ts := format_watch_time(time.now())
			out.log_lines << "${ts} - Project '${rel_cfg}' is a solution config with no source files\n"
		}
		out.up_to_date = true
		return out
	}

	// Up-to-date check via .tsbuildinfo
	mut reason := 'force build requested'
	if !force {
		up_to_date, why := is_project_up_to_date(node, fsys, cur_dir)
		if up_to_date {
			if verbose {
				ts := format_watch_time(time.now())
				d_utd := diag.new_diagnostic_by_code(0, '', 0, 0, 6361, rel_cfg)
				_ = why
				out.log_lines << '${ts} - ${d_utd.message}\n'
			}
			out.up_to_date = true
			return out
		}
		reason = why
	}

	if verbose || dry {
		ts := format_watch_time(time.now())
		if force {
			d_force := diag.new_diagnostic_by_code(0, '', 0, 0, 6388, rel_cfg)
			out.log_lines << '${ts} - ${d_force.message}\n'
		} else {
			out.log_lines << "${ts} - Project '${rel_cfg}' is out of date because ${reason}\n"
		}
		if dry {
			d_dry := diag.new_diagnostic_by_code(0, '', 0, 0, 6357, rel_cfg)
			out.dry_lines << d_dry.message
			return out
		}
		d_bld := diag.new_diagnostic_by_code(0, '', 0, 0, 6358, rel_cfg)
		out.log_lines << '${ts} - ${d_bld.message}\n'
	}

	mut prog_opts := node.parsed.compiler_options.clone()
	// Ensure build outputs are emitted unless explicitly noEmit
	mut prog := create_program(ProgramOptions{
		root_names:              node.parsed.file_names
		options:                 prog_opts
		fsys:                    fsys
		sharded_fs_cache:        dir_cache
		current_dir:             cur_dir
		lib_dir:                 lib_dir
		lib_cache:               unsafe { lib_cache }
		cancel:                  opts.cancel
		ignore_incremental_skip: force
		explain_files:           prog_opts.explain_files.is_true()
		project_references:      node.parsed.project_references
	})
	diags := prog.check_and_emit(true)
	out.diagnostics = diags
	out.stats = prog.stats
	out.has_errors = has_error_diag(diags)
	out.outputs_emitted = prog.outputs_emitted
	out.built = prog.emitted_files.len > 0 || !out.has_errors
	prog.free()
	return out
}

fn is_project_up_to_date(node &BuildProjectNode, fsys fs.VFS, cur_dir string) (bool, string) {
	bi_path := resolve_build_info_file_path(&node.parsed.compiler_options, cur_dir)
	raw_bi := fsys.read_file(bi_path) or {
		return false, "output file '${bi_path}' does not exist"
	}
	bi := emit.parse_build_info(raw_bi) or {
		return false, "buildinfo file '${bi_path}' is invalid"
	}
	if bi.version != emit.kestrel_compiler_version {
		return false, 'compiler version changed'
	}
	bip := bi.program or {
		return false, 'buildinfo missing program state'
	}
	if bip.errors {
		return false, 'previous build had errors'
	}
	for sd in bip.semantic_diagnostics_per_file {
		if d := sd.diagnostics {
			if d.diagnostics.len > 0 {
				return false, 'previous build had errors'
			}
		}
	}

	// Check compiler options match
	bi_dir := fs.get_directory_path(bi_path)
	case_sensitive := fsys.use_case_sensitive_file_names()
	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: case_sensitive
		current_directory:             cur_dir
	}
	mut rel_opts := node.parsed.compiler_options.clone()
	if rel_opts.out_dir != '' {
		rel_opts.out_dir = rel_to_build_info(bi_dir, rel_opts.out_dir, cmp_opts)
	}
	if rel_opts.root_dir != '' {
		rel_opts.root_dir = rel_to_build_info(bi_dir, rel_opts.root_dir, cmp_opts)
	}
	if rel_opts.declaration_dir != '' {
		rel_opts.declaration_dir = rel_to_build_info(bi_dir, rel_opts.declaration_dir, cmp_opts)
	}
	if rel_opts.ts_build_info_file != '' {
		rel_opts.ts_build_info_file = rel_to_build_info(bi_dir, rel_opts.ts_build_info_file,
			cmp_opts)
	}
	cur_opts := emit.compiler_options_to_build_info_map(&rel_opts)
	if cur_opts.len != bip.options.len {
		return false, 'compiler options changed'
	}
	for k, v in cur_opts {
		prev_v := bip.options[k] or {
			return false, "compiler option '${k}' added"
		}
		if prev_v.json_str() != v.json_str() {
			return false, "compiler option '${k}' changed"
		}
	}

	// Verify file hashes match current files on disk (including imported upstream .d.ts)
	mut stored_hashes := map[string]string{}
	for i, fname in bip.file_names {
		if i < bip.file_infos.len {
			is_lib_name := fs.get_base_file_name(fname).starts_with('lib.') && !fname.contains('/')
			abs_fname := if is_lib_name {
				fname
			} else {
				fs.get_normalized_absolute_path(fname, bi_dir)
			}
			canon := fs.get_canonical_file_name(fs.normalize_path(abs_fname), case_sensitive)
			stored_hashes[canon] = bip.file_infos[i].version
			if !is_lib_name {
				text := fsys.read_file(abs_fname) or {
					return false, "dependency file '${abs_fname}' could not be read"
				}
				if emit.compute_content_hash(text) != bip.file_infos[i].version {
					return false, "dependency file '${abs_fname}' changed"
				}
			}
		}
	}

	for fname in node.parsed.file_names {
		canon := fs.get_canonical_file_name(fs.normalize_path(fname), case_sensitive)
		expected_hash := stored_hashes[canon] or {
			return false, "input file '${fname}' was added"
		}
		text := fsys.read_file(fname) or {
			return false, "input file '${fname}' could not be read"
		}
		cur_hash := emit.compute_content_hash(text)
		if cur_hash != expected_hash {
			return false, "input file '${fname}' changed"
		}
	}

	// Verify expected output files exist
	common_dir := compute_common_dir_from_names(node.parsed.file_names, &node.parsed.compiler_options,
		node.parsed.base_path)
	for fname in node.parsed.file_names {
		if fs.is_declaration_file_name(fname) {
			continue
		}
		paths := emit.get_output_paths_for_source_file(fname, &node.parsed.compiler_options,
			common_dir)
		if !node.parsed.compiler_options.emit_declaration_only.is_true() && paths.js_file_path != '' {
			if !fsys.file_exists(paths.js_file_path) {
				return false, "output file '${paths.js_file_path}' does not exist"
			}
		}
		if paths.declaration_file_path != '' && !fsys.file_exists(paths.declaration_file_path) {
			return false, "output file '${paths.declaration_file_path}' does not exist"
		}
	}

	return true, ''
}

fn collect_project_output_files(node &BuildProjectNode, fsys fs.VFS) []string {
	_ = fsys
	mut files := []string{}
	common_dir := compute_common_dir_from_names(node.parsed.file_names, &node.parsed.compiler_options,
		node.parsed.base_path)
	for fname in node.parsed.file_names {
		if fs.is_declaration_file_name(fname) {
			continue
		}
		paths := emit.get_output_paths_for_source_file(fname, &node.parsed.compiler_options,
			common_dir)
		if paths.js_file_path != '' {
			files << paths.js_file_path
		}
		if paths.source_map_file_path != '' {
			files << paths.source_map_file_path
		}
		if paths.declaration_file_path != '' {
			files << paths.declaration_file_path
		}
		if paths.declaration_map_file_path != '' {
			files << paths.declaration_map_file_path
		}
	}
	bi_path := resolve_build_info_file_path(&node.parsed.compiler_options, node.parsed.base_path)
	if bi_path != '' {
		files << bi_path
	}
	return files
}

fn compute_common_dir_from_names(names []string, opts &tsmod.CompilerOptions, fallback string) string {
	if opts.root_dir != '' {
		return fs.ensure_trailing_directory_separator(fs.normalize_slashes(opts.root_dir))
	}
	if opts.config_file_path != '' {
		cfg_dir := fs.get_directory_path(fs.normalize_slashes(opts.config_file_path))
		if cfg_dir != '' {
			return fs.ensure_trailing_directory_separator(cfg_dir)
		}
	}
	mut non_dts := []string{}
	for name in names {
		if !fs.is_declaration_file_name(name) {
			non_dts << name
		}
	}
	common := compute_common_source_dir_of_files(non_dts, fallback, true)
	return if common != '' { common } else { fallback }
}

fn has_error_diag(diags []diag.Diagnostic) bool {
	for d in diags {
		if d.category == .error {
			return true
		}
	}
	return false
}
