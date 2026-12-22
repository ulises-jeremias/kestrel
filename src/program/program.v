module program

import ast
import binder
import checker
import diag
import emit
import fs
import mem
import module as tsmod
import os
import parser
import runtime
import sync
import time

pub const fallback_minimal_lib_dts = '
interface Boolean {}
interface Function {}
interface IArguments {}
interface Number {}
interface Object {}
interface RegExp {}
interface String {}
interface Array<T> { length: number; push(...items: T[]): number; [n: number]: T; }
interface ReadonlyArray<T> { readonly length: number; readonly [n: number]: T; }
interface Promise<T> { then<TResult1 = T, TResult2 = never>(onfulfilled?: ((value: T) => TResult1 | PromiseLike<TResult1>) | undefined | null): Promise<TResult1 | TResult2>; }
interface PromiseLike<T> { then<TResult1 = T, TResult2 = never>(onfulfilled?: ((value: T) => TResult1 | PromiseLike<TResult1>) | undefined | null): PromiseLike<TResult1 | TResult2>; }
type Partial<T> = { [P in keyof T]?: T[P]; };
type Required<T> = { [P in keyof T]-?: T[P]; };
type Readonly<T> = { readonly [P in keyof T]: T[P]; };
type Record<K extends keyof any, T> = { [P in K]: T; };
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;
type Exclude<T, U> = T extends U ? never : T;
type Extract<T, U> = T extends U ? T : never;
type NonNullable<T> = T & {};
type ReturnType<T extends (...args: any) => any> = T extends (...args: any) => infer R ? R : any;
type Parameters<T extends (...args: any) => any> = T extends (...args: infer P) => any ? P : never;
declare var undefined: undefined;
declare var NaN: number;
declare var Infinity: number;
declare var console: { log(...data: any[]): void; error(...data: any[]): void; warn(...data: any[]): void; };
'

pub struct CachedProgramFile {
pub:
	path         string
	mtime_sec    i64
	size         u64
	content_hash string
	sf           &ast.SourceFileData = unsafe { nil }
	bf           &binder.BoundFile   = unsafe { nil }
}

pub struct ProgramFileCache {
pub mut:
	mu    sync.RwMutex
	atoms &mem.AtomTable = mem.new_atom_table()
	files map[string]CachedProgramFile
}

pub fn new_program_file_cache() &ProgramFileCache {
	return &ProgramFileCache{
		atoms: mem.new_atom_table()
	}
}

pub fn (mut c ProgramFileCache) invalidate(path string) {
	c.mu.lock()
	c.files.delete(fs.normalize_path(path))
	c.mu.unlock()
}

pub fn (mut c ProgramFileCache) clear() {
	c.mu.lock()
	for _, mut entry in c.files {
		if !isnil(entry.bf) {
			unsafe { entry.bf.free() }
		}
		if !isnil(entry.sf) {
			unsafe { entry.sf.free() }
		}
	}
	c.files.clear()
	c.mu.unlock()
}

pub fn (mut c ProgramFileCache) free() {
	c.clear()
	if !isnil(c.atoms) {
		c.atoms.free()
	}
}

pub struct ProgramOptions {
pub mut:
	root_names              []string
	options                 tsmod.CompilerOptions
	fsys                    fs.VFS             = fs.new_os_fs()
	current_dir             string
	lib_dir                 string
	lib_cache               &LibSnapshotStore  = unsafe { nil }
	file_cache              &ProgramFileCache  = unsafe { nil }
	cancel                  &mem.CancelToken   = unsafe { nil }
	config_time_ns          u64
	build_info_read_time_ns u64
	changes_compute_time_ns u64
}

pub struct ProgramStatistics {
pub mut:
	is_aggregate              bool
	projects_in_scope         int
	projects_built            int
	timestamp_updates         int
	files                     int
	lines                     int
	identifiers               i64
	symbols                   int
	types                     int
	instantiations            int
	assignability_cache_size  u64
	identity_cache_size       u64
	subtype_cache_size        u64
	strict_subtype_cache_size u64
	memory_used_bytes         u64
	memory_allocs             u64
	config_time_ns            u64
	build_info_read_time_ns   u64
	parse_time_ns             u64
	bind_time_ns              u64
	check_time_ns             u64
	emit_time_ns              u64
	changes_compute_time_ns   u64
	total_time_ns             u64
}

pub fn (mut s ProgramStatistics) aggregate(other &ProgramStatistics) {
	s.is_aggregate = true
	s.files += other.files
	s.lines += other.lines
	s.identifiers += other.identifiers
	s.symbols += other.symbols
	s.types += other.types
	s.instantiations += other.instantiations
	s.assignability_cache_size += other.assignability_cache_size
	s.identity_cache_size += other.identity_cache_size
	s.subtype_cache_size += other.subtype_cache_size
	s.strict_subtype_cache_size += other.strict_subtype_cache_size
	s.memory_used_bytes += other.memory_used_bytes
	s.memory_allocs += other.memory_allocs
	s.config_time_ns += other.config_time_ns
	s.build_info_read_time_ns += other.build_info_read_time_ns
	s.parse_time_ns += other.parse_time_ns
	s.bind_time_ns += other.bind_time_ns
	s.check_time_ns += other.check_time_ns
	s.emit_time_ns += other.emit_time_ns
	s.changes_compute_time_ns += other.changes_compute_time_ns
}

pub struct FileOrigin {
pub:
	file_name string
	reason    string
}

struct PendingFileJob {
	file_name    string
	canon_path   string
	is_lib       bool
	is_root      bool
	reason       string
	lib_base     string
}

struct ParsedFileJobResult {
mut:
	job       PendingFileJob
	ok        bool
	missing   bool
	sf        &ast.SourceFileData = unsafe { nil }
	bf        &binder.BoundFile   = unsafe { nil }
	parse_ns  u64
	bind_ns   u64
}

struct PendingImportLink {
	src_idx  int
	node     mem.NodeId
	dst_path string
}

pub struct Program {
pub:
	current_dir    string
	lib_dir        string
	options        tsmod.CompilerOptions
pub mut:
	fsys                 fs.VFS
	dir_cache            &fs.DirCache          = unsafe { nil }
	atoms                &mem.AtomTable        = unsafe { nil }
	owns_atoms           bool                  = true
	file_cache           &ProgramFileCache     = unsafe { nil }
	resolver             &tsmod.ModuleResolver = unsafe { nil }
	lib_cache            &LibSnapshotStore     = unsafe { nil }
	cancel               &mem.CancelToken      = unsafe { nil }
	files                []&ast.SourceFileData
	bound_files          []&binder.BoundFile
	file_by_path         map[string]int // canonical path -> index in files
	resolved_imports     map[u64]mem.FileId
	file_origins         []FileOrigin
	program_diagnostics  []diag.Diagnostic
	semantic_diagnostics []diag.Diagnostic
	emit_diagnostics     []diag.Diagnostic
	all_diagnostics      []diag.Diagnostic
	emitted_files        []emit.EmittedFile
	stats                ProgramStatistics
	common_source_dir    string
	emit_skipped         bool = true
	outputs_emitted      bool
	cancelled            bool
	file_hashes          map[string]string
}

fn has_lib_files(dir string, fsys fs.VFS) bool {
	if dir == '' {
		return false
	}
	return fsys.file_exists(fs.combine_paths(dir, 'lib.es5.d.ts'))
		|| fsys.file_exists(fs.combine_paths(dir, 'lib.d.ts'))
}

pub fn resolve_default_lib_dir(explicit string, fsys fs.VFS, current_dir string) string {
	if explicit != '' && has_lib_files(explicit, fsys) {
		return fs.normalize_path(explicit)
	}
	exe := os.executable()
	if exe != '' {
		exe_dir := fs.normalize_path(os.dir(exe))
		if has_lib_files(exe_dir, fsys) {
			return exe_dir
		}
		adj_lib := fs.combine_paths(exe_dir, 'lib')
		if has_lib_files(adj_lib, fsys) {
			return adj_lib
		}
		mut cur := exe_dir
		for _ in 0 .. 6 {
			cand := fs.combine_paths(cur, 'lib')
			if has_lib_files(cand, fsys) {
				return cand
			}
			parent := fs.get_directory_path(cur)
			if parent == cur || parent == '' {
				break
			}
			cur = parent
		}
	}
	for start in [current_dir, fs.normalize_path(os.getwd())] {
		if start == '' {
			continue
		}
		mut cur := fs.normalize_path(start)
		for _ in 0 .. 8 {
			cand := fs.combine_paths(cur, 'lib')
			if has_lib_files(cand, fsys) {
				return cand
			}
			parent := fs.get_directory_path(cur)
			if parent == cur || parent == '' {
				break
			}
			cur = parent
		}
	}
	return ''
}

pub fn read_process_memory_bytes() u64 {
	gc_mem := u64(gc_memory_use())
	if gc_mem > 0 {
		return gc_mem
	}
	// Fallback: read RSS from /proc/self/statm (pages * 4096)
	if statm := os.read_file('/proc/self/statm') {
		parts := statm.trim_space().split(' ')
		if parts.len >= 2 {
			rss_pages := parts[1].u64()
			if rss_pages > 0 {
				return rss_pages * 4096
			}
		}
	}
	return 0
}

pub fn read_memory_allocs_estimate(files []&ast.SourceFileData, bound []&binder.BoundFile, types_count int) u64 {
	mut allocs := u64(0)
	usage := gc_heap_usage()
	if usage.total_bytes > 0 {
		allocs = u64(usage.total_bytes) / 64
	}
	if allocs == 0 {
		for sf in files {
			allocs += u64(sf.node_count) + u64(sf.tree.list_metas.len) + 4
		}
		for bf in bound {
			allocs += u64(bf.symbol_count) + u64(bf.flow_count) + 4
		}
		allocs += u64(types_count)
	}
	return allocs
}

pub fn create_program(opts ProgramOptions) &Program {
	t_start := time.sys_mono_now()
	cur_dir := if opts.current_dir != '' {
		fs.normalize_path(opts.current_dir)
	} else {
		fs.normalize_path(os.getwd())
	}
	dir_cache := fs.new_dir_cache(opts.fsys)
	eff_fs := fs.VFS(dir_cache)
	lib_dir := resolve_default_lib_dir(opts.lib_dir, eff_fs, cur_dir)
	owns_atoms := isnil(opts.file_cache)
	atoms := if !isnil(opts.file_cache) {
		unsafe { opts.file_cache.atoms }
	} else {
		mem.new_atom_table()
	}
	resolver := tsmod.new_module_resolver(eff_fs, cur_dir, opts.options)
	eff_lib_cache := if isnil(opts.lib_cache) {
		new_lib_snapshot_store('')
	} else {
		unsafe { opts.lib_cache }
	}

	mut prog := &Program{
		current_dir: cur_dir
		lib_dir: lib_dir
		options: opts.options.clone()
		fsys: eff_fs
		dir_cache: dir_cache
		atoms: atoms
		owns_atoms: owns_atoms
		file_cache: unsafe { opts.file_cache }
		resolver: resolver
		lib_cache: eff_lib_cache
		cancel: unsafe { opts.cancel }
	}
	prog.stats.config_time_ns = opts.config_time_ns
	prog.stats.build_info_read_time_ns = opts.build_info_read_time_ns
	prog.stats.changes_compute_time_ns = opts.changes_compute_time_ns

	case_sensitive := eff_fs.use_case_sensitive_file_names()
	mut seen := map[string]bool{}
	mut initial_queue := []PendingFileJob{}

	// 1. Validate & queue root files
	allow_js := prog.options.get_allow_js()
	for raw_root in opts.root_names {
		abs := fs.get_normalized_absolute_path(raw_root, cur_dir)
		canon := fs.get_canonical_file_name(abs, case_sensitive)
		if !allow_js && fs.has_js_file_extension(abs) {
			prog.program_diagnostics << diag.new_diagnostic_by_code(0, '', 0, 0, 6504, abs)
			continue
		}
		if canon !in seen {
			seen[canon] = true
			initial_queue << PendingFileJob{
				file_name: abs
				canon_path: canon
				is_root: true
				reason: 'Root file specified for compilation'
			}
		}
	}

	// 2. Automatic @types directives
	if !prog.options.no_resolve.is_true() && opts.root_names.len > 0 {
		type_names := tsmod.get_automatic_type_directive_names(&prog.options, eff_fs, cur_dir)
		dummy_containing := fs.combine_paths(cur_dir, '__inferred type names__.ts')
		for tname in type_names {
			resolved, _ := prog.resolver.resolve_type_reference_directive(tname, dummy_containing,
				.commonjs, none)
			if resolved.is_resolved() {
				abs := fs.normalize_path(resolved.resolved_file_name)
				canon := fs.get_canonical_file_name(abs, case_sensitive)
				if canon !in seen {
					seen[canon] = true
					initial_queue << PendingFileJob{
						file_name: abs
						canon_path: canon
						reason: "Entry point for implicit type library '${tname}'"
					}
				}
			}
		}
	}

	// 3. Initial default / --lib declaration files
	if !prog.options.no_lib.is_true() {
		mut lib_files := []string{}
		if explicit_libs := prog.options.lib {
			for l in explicit_libs {
				mapped := tsmod.get_lib_file_name(l) or { l }
				if mapped !in lib_files {
					lib_files << mapped
				}
			}
		} else {
			lib_files << tsmod.get_default_lib_file_name(&prog.options)
		}
		for lf in lib_files {
			full := if lib_dir != '' {
				fs.combine_paths(lib_dir, lf)
			} else {
				fs.combine_paths(cur_dir, '__kestrel_builtin_lib__/' + lf)
			}
			canon := fs.get_canonical_file_name(full, case_sensitive)
			if canon !in seen {
				seen[canon] = true
				initial_queue << PendingFileJob{
					file_name: full
					canon_path: canon
					is_lib: true
					lib_base: lf
					reason: "Default library for target '${prog.options.get_emit_script_target().str()}'"
				}
			}
		}
	}

	// 4. Parallel BFS waves: read + parse + bind across worker threads
	workers := if prog.options.single_threaded.is_true() {
		1
	} else {
		cpus := runtime.nr_cpus()
		if cpus > 1 { cpus } else { 1 }
	}
	target_int := int(prog.options.get_emit_script_target())
	mut pending_links := []PendingImportLink{}
	mut total_parse_ns := u64(0)
	mut total_bind_ns := u64(0)
	mut wave := initial_queue

	for wave.len > 0 {
		if !isnil(prog.cancel) && prog.cancel.is_cancelled() {
			prog.cancelled = true
			break
		}
		wave_t0 := time.sys_mono_now()
		results := process_file_wave(wave, workers, eff_fs, atoms, prog.options, target_int,
			eff_lib_cache, opts.file_cache, prog.cancel)
		wave_elapsed := time.sys_mono_now() - wave_t0

		mut wave_parse_sum := u64(0)
		mut wave_bind_sum := u64(0)
		for r in results {
			wave_parse_sum += r.parse_ns
			wave_bind_sum += r.bind_ns
		}
		if wave_parse_sum + wave_bind_sum > 0 {
			p_share := u64(f64(wave_elapsed) * (f64(wave_parse_sum) / f64(wave_parse_sum + wave_bind_sum)))
			total_parse_ns += p_share
			total_bind_ns += wave_elapsed - p_share
		} else {
			total_parse_ns += wave_elapsed
		}

		mut next_wave := []PendingFileJob{}
		for r in results {
			if r.missing {
				if r.job.is_root {
					prog.program_diagnostics << diag.new_diagnostic_by_code(0, '', 0, 0,
						6053, r.job.file_name)
				}
				continue
			}
			if !r.ok || isnil(r.sf) || isnil(r.bf) {
				continue
			}
			f_idx := prog.files.len
			fid := mem.FileId(f_idx + 1)
			mut sf := r.sf
			mut bf := r.bf
			sf.file_id = fid
			if sf.tree.list_nodes.len > 0 {
				_ = sf.tree.list_nodes[0..0]
			}
			for mut d in sf.parse_diagnostics {
				d.file_id = fid
				d.file_name = sf.file_name
			}
			for mut d in sf.js_diagnostics {
				d.file_id = fid
				d.file_name = sf.file_name
			}
			for mut d in sf.jsdoc_diagnostics {
				d.file_id = fid
				d.file_name = sf.file_name
			}
			for mut d in bf.bind_diagnostics {
				d.file_id = fid
				d.file_name = sf.file_name
			}
			prog.files << sf
			prog.bound_files << bf
			prog.file_by_path[r.job.canon_path] = f_idx
			prog.file_origins << FileOrigin{
				file_name: sf.file_name
				reason: r.job.reason
			}
			prog.file_hashes[r.job.canon_path] = emit.compute_content_hash(sf.text)

			if prog.options.no_resolve.is_true() {
				continue
			}

			file_dir := fs.get_directory_path(sf.file_name)

			// Triple-slash /// <reference path="..." />
			for ref in sf.referenced_files {
				if ref.file_name == '' {
					continue
				}
				target_abs := fs.get_normalized_absolute_path(ref.file_name, file_dir)
				target_canon := fs.get_canonical_file_name(target_abs, case_sensitive)
				if target_canon !in seen {
					seen[target_canon] = true
					if eff_fs.file_exists(target_abs) {
						next_wave << PendingFileJob{
							file_name: target_abs
							canon_path: target_canon
							reason: "Referenced via '${ref.file_name}' from file '${sf.file_name}'"
						}
					} else {
						prog.program_diagnostics << diag.new_diagnostic_by_code(fid,
							sf.file_name, ref.range.pos, ref.range.end - ref.range.pos,
							6053, target_abs)
					}
				}
			}

			// Triple-slash /// <reference lib="..." />
			if !prog.options.no_lib.is_true() && lib_dir != '' {
				for lref in sf.lib_directives {
					if lref.file_name == '' {
						continue
					}
					if mapped := tsmod.get_lib_file_name(lref.file_name) {
						target_abs := fs.combine_paths(lib_dir, mapped)
						target_canon := fs.get_canonical_file_name(target_abs, case_sensitive)
						if target_canon !in seen {
							seen[target_canon] = true
							next_wave << PendingFileJob{
								file_name: target_abs
								canon_path: target_canon
								is_lib: true
								lib_base: mapped
								reason: "Library referenced via '${lref.file_name}' from file '${sf.file_name}'"
							}
						}
					}
				}
			}

			// Triple-slash /// <reference types="..." />
			for tref in sf.type_reference_directives {
				if tref.file_name == '' {
					continue
				}
				rmode := if tref.resolution_mode == .esm {
					tsmod.ResolutionMode.esnext
				} else if tref.resolution_mode == .commonjs {
					tsmod.ResolutionMode.commonjs
				} else {
					default_resolution_mode_for_file(sf.file_name, &prog.options)
				}
				resolved_t, _ := prog.resolver.resolve_type_reference_directive(tref.file_name,
					sf.file_name, rmode, none)
				if resolved_t.is_resolved() {
					target_abs := fs.normalize_path(resolved_t.resolved_file_name)
					target_canon := fs.get_canonical_file_name(target_abs, case_sensitive)
					if target_canon !in seen {
						seen[target_canon] = true
						next_wave << PendingFileJob{
							file_name: target_abs
							canon_path: target_canon
							reason: "Type library referenced via '${tref.file_name}' from file '${sf.file_name}'"
						}
					}
				}
			}

			// Module imports / exports / requires
			res_mode := default_resolution_mode_for_file(sf.file_name, &prog.options)
			for imp_node in sf.imports {
				mod_spec := extract_import_specifier(sf, imp_node)
				if mod_spec == '' {
					continue
				}
				resolved_m, _ := prog.resolver.resolve_module_name(mod_spec, sf.file_name,
					res_mode, none)
				if resolved_m.is_resolved() {
					target_abs := fs.normalize_path(resolved_m.resolved_file_name)
					if !allow_js && fs.has_js_file_extension(target_abs) {
						continue
					}
					target_canon := fs.get_canonical_file_name(target_abs, case_sensitive)
					pending_links << PendingImportLink{
						src_idx: f_idx
						node: imp_node
						dst_path: target_canon
					}
					if target_canon !in seen {
						seen[target_canon] = true
						next_wave << PendingFileJob{
							file_name: target_abs
							canon_path: target_canon
							reason: "Imported via '${mod_spec}' from file '${sf.file_name}'"
						}
					}
				}
			}
		}

		wave = next_wave.clone()
	}

	// Wire resolved_imports map using final FileIds
	for link in pending_links {
		if dst_idx := prog.file_by_path[link.dst_path] {
			src_fid := prog.files[link.src_idx].file_id
			dst_fid := prog.files[dst_idx].file_id
			key := (u64(src_fid) << 32) | u64(link.node)
			prog.resolved_imports[key] = dst_fid
		}
	}

	// Populate base work metrics
	mut total_lines := 0
	mut total_idents := i64(0)
	mut total_syms := 0
	for sf in prog.files {
		total_lines += sf.line_map.line_count()
		total_idents += i64(sf.identifier_count)
	}
	for bf in prog.bound_files {
		total_syms += int(bf.symbol_count)
	}
	prog.stats.files = prog.files.len
	prog.stats.lines = total_lines
	prog.stats.identifiers = total_idents
	prog.stats.symbols = total_syms
	prog.stats.parse_time_ns = total_parse_ns
	prog.stats.bind_time_ns = total_bind_ns
	prog.common_source_dir = compute_common_source_dir(prog.files, &prog.options, cur_dir)
	prog.stats.total_time_ns = time.sys_mono_now() - t_start
	return prog
}

fn default_resolution_mode_for_file(file_name string, opts &tsmod.CompilerOptions) tsmod.ResolutionMode {
	if fs.file_extension_is(file_name, fs.ext_mts) || fs.file_extension_is(file_name, fs.ext_dmts)
		|| fs.file_extension_is(file_name, fs.ext_mjs) {
		return .esnext
	}
	if fs.file_extension_is(file_name, fs.ext_cts) || fs.file_extension_is(file_name, fs.ext_dcts)
		|| fs.file_extension_is(file_name, fs.ext_cjs) {
		return .commonjs
	}
	mk := opts.get_emit_module_kind()
	if mk == .commonjs {
		return .commonjs
	}
	return .esnext
}

fn extract_import_specifier(sf &ast.SourceFileData, imp_node mem.NodeId) string {
	k := sf.kind(imp_node)
	if k == .string_literal || k == .no_substitution_template_literal {
		return sf.tree.literal_text(imp_node)
	}
	ms := sf.tree.get_node_field(imp_node, ast.slot_module_specifier[..])
	if ms != mem.nil_node_id {
		return sf.tree.literal_text(ms)
	}
	if k == .import_equals_declaration {
		mref := sf.tree.get_node_field(imp_node, ast.slot_module_reference[..])
		if sf.kind(mref) == .external_module_reference {
			expr := sf.tree.expression_of(mref)
			if expr != mem.nil_node_id {
				return sf.tree.literal_text(expr)
			}
		}
	}
	return ''
}

struct WaveWorkerState {
mut:
	next_idx int
	mu       sync.Mutex
	results  []ParsedFileJobResult
}

fn process_file_wave(jobs []PendingFileJob, workers int, fsys fs.VFS, atoms &mem.AtomTable, opts tsmod.CompilerOptions, target int, lib_cache &LibSnapshotStore, file_cache &ProgramFileCache, cancel &mem.CancelToken) []ParsedFileJobResult {
	mut results := []ParsedFileJobResult{len: jobs.len}
	if workers <= 1 || jobs.len <= 1 {
		for i, job in jobs {
			if !isnil(cancel) && cancel.is_cancelled() {
				break
			}
			results[i] = process_single_file_job(job, fsys, atoms, opts, target, lib_cache,
				file_cache, cancel)
		}
		return results
	}
	eff_workers := if workers < jobs.len { workers } else { jobs.len }
	mut state := &WaveWorkerState{
		results: results
	}
	mut threads := []thread{cap: eff_workers}
	for _ in 0 .. eff_workers {
		threads << spawn fn [jobs, fsys, atoms, opts, target, lib_cache, file_cache, cancel, mut state] () {
			for {
				if !isnil(cancel) && cancel.is_cancelled() {
					break
				}
				state.mu.lock()
				idx := state.next_idx
				if idx >= jobs.len {
					state.mu.unlock()
					break
				}
				state.next_idx++
				state.mu.unlock()
				r := process_single_file_job(jobs[idx], fsys, atoms, opts, target, lib_cache,
					file_cache, cancel)
				state.results[idx] = r
			}
		}()
	}
	for th in threads {
		th.wait()
	}
	return state.results
}

fn process_single_file_job(job PendingFileJob, fsys fs.VFS, atoms &mem.AtomTable, opts tsmod.CompilerOptions, target int, lib_cache &LibSnapshotStore, file_cache &ProgramFileCache, cancel &mem.CancelToken) ParsedFileJobResult {
	mut res := ParsedFileJobResult{
		job: job
	}

	mut text := ''
	mut used_fallback := false
	if txt := fsys.read_file(job.file_name) {
		text = txt
	} else if job.is_lib && (job.lib_base == 'lib.d.ts' || job.lib_base.starts_with('lib.es')) {
		text = fallback_minimal_lib_dts
		used_fallback = true
	} else {
		res.missing = true
		return res
	}

	// Check --watch file cache if provided
	if !isnil(file_cache) && !used_fallback {
		st := fsys.stat(job.file_name)
		mut fc := unsafe { file_cache }
		fc.mu.rlock()
		if cached := fc.files[job.canon_path] {
			if st.exists && st.size == cached.size && st.mtime_sec == cached.mtime_sec
				&& !isnil(cached.sf) && !isnil(cached.bf) && cached.sf.text == text {
				fc.mu.runlock()
				res.ok = true
				res.sf = cached.sf
				res.bf = cached.bf
				return res
			}
		}
		fc.mu.runlock()
	}

	// Check LibSnapshotStore for lib.*.d.ts
	if job.is_lib && !isnil(lib_cache) && !used_fallback {
		t0 := time.sys_mono_now()
		mut lc := unsafe { lib_cache }
		if sf_snap, bf_snap := lc.try_instantiate(job.lib_base, job.file_name, job.canon_path,
			text, target, atoms, 0) {
			res.ok = true
			res.sf = sf_snap
			res.bf = bf_snap
			res.parse_ns = time.sys_mono_now() - t0
			return res
		}
	}

	// Full parse + bind
	tp0 := time.sys_mono_now()
	sk := ast.script_kind_from_file_name(job.file_name)
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: job.file_name
		path: job.canon_path
	}, text, sk, atoms, cancel)
	mut sf_ptr := &ast.SourceFileData{}
	unsafe {
		*sf_ptr = sf_val
	}
	tp1 := time.sys_mono_now()

	bf_val := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf_val
	}
	tb1 := time.sys_mono_now()

	res.ok = true
	res.sf = sf_ptr
	res.bf = bf_ptr
	res.parse_ns = u64(tp1 - tp0)
	res.bind_ns = u64(tb1 - tp1)

	if job.is_lib && !isnil(lib_cache) && !used_fallback {
		mut lc := unsafe { lib_cache }
		lc.save_snapshot(job.lib_base, text, target, sf_ptr, bf_ptr)
	} else if !isnil(file_cache) && !used_fallback {
		st := fsys.stat(job.file_name)
		mut fc := unsafe { file_cache }
		fc.mu.lock()
		fc.files[job.canon_path] = CachedProgramFile{
			path: job.canon_path
			mtime_sec: st.mtime_sec
			size: st.size
			sf: sf_ptr
			bf: bf_ptr
		}
		fc.mu.unlock()
	}

	return res
}

fn compute_common_source_dir(files []&ast.SourceFileData, opts &tsmod.CompilerOptions, current_dir string) string {
	if opts.root_dir != '' {
		return fs.normalize_slashes(opts.root_dir)
	}
	mut common := ''
	for sf in files {
		if sf.is_declaration_file {
			continue
		}
		dir := fs.get_directory_path(fs.normalize_slashes(sf.file_name))
		if common == '' {
			common = dir
		} else {
			common = common_dir_prefix(common, dir)
		}
	}
	if common == '' {
		return current_dir
	}
	return common
}

fn common_dir_prefix(a string, b string) string {
	na := fs.remove_trailing_directory_separator(a)
	nb := fs.remove_trailing_directory_separator(b)
	parts_a := na.split('/')
	parts_b := nb.split('/')
	mut limit := if parts_a.len < parts_b.len { parts_a.len } else { parts_b.len }
	mut matched := []string{}
	for i in 0 .. limit {
		if parts_a[i] == parts_b[i] {
			matched << parts_a[i]
		} else {
			break
		}
	}
	if matched.len == 0 {
		return '/'
	}
	res := matched.join('/')
	if res == '' {
		return '/'
	}
	return res
}

pub fn resolve_build_info_file_path(opts &tsmod.CompilerOptions, current_dir string) string {
	if opts.ts_build_info_file != '' {
		return fs.get_normalized_absolute_path(opts.ts_build_info_file, current_dir)
	}
	if opts.config_file_path != '' {
		cfg_dir := fs.get_directory_path(opts.config_file_path)
		base := fs.remove_any_file_extension(fs.get_base_file_name(opts.config_file_path))
		out_base := if opts.out_dir != '' { opts.out_dir } else { cfg_dir }
		return fs.combine_paths(out_base, '${base}.tsbuildinfo')
	}
	return fs.combine_paths(current_dir, 'tsconfig.tsbuildinfo')
}

pub fn (mut p Program) check_and_emit(emit_enabled bool) []diag.Diagnostic {
	t_total_start := time.sys_mono_now()

	// Collect syntactic + bind + program diagnostics
	mut all_diags := p.program_diagnostics.clone()
	for sf in p.files {
		for d in sf.parse_diagnostics {
			all_diags << d
		}
		for d in sf.js_diagnostics {
			all_diags << d
		}
		for d in sf.jsdoc_diagnostics {
			all_diags << d
		}
	}
	for bf in p.bound_files {
		for d in bf.bind_diagnostics {
			all_diags << d
		}
	}

	if p.options.list_files_only.is_true() {
		p.finalize_diagnostics(all_diags)
		p.stats.total_time_ns += time.sys_mono_now() - t_total_start
		return p.all_diagnostics
	}

	// BuildInfo incremental read (when --incremental is set)
	mut prev_build_info := ?emit.BuildInfo(none)
	bi_path := if p.options.is_incremental() {
		resolve_build_info_file_path(&p.options, p.current_dir)
	} else {
		''
	}
	if bi_path != '' {
		bi_t0 := time.sys_mono_now()
		if raw_bi := p.fsys.read_file(bi_path) {
			if parsed_bi := emit.parse_build_info(raw_bi) {
				prev_build_info = parsed_bi
			}
		}
		p.stats.build_info_read_time_ns += time.sys_mono_now() - bi_t0
	}

	// Type Checking
	mut env := unsafe { &checker.ProgramEnv(nil) }
	mut check_res := checker.CheckResult{}
	if !p.options.no_check.is_true() {
		env = checker.build_program_env(p.files, p.bound_files, p.options, p.resolved_imports)
		pool_opts := checker.resolve_pool_options(p.options, p.cancel)
		t_chk0 := time.sys_mono_now()
		check_res = checker.check_program_with_env(env, pool_opts)
		chk_ns := time.sys_mono_now() - t_chk0
		if check_res.cancelled {
			p.cancelled = true
		}
		p.semantic_diagnostics = check_res.diagnostics.clone()
		for d in check_res.diagnostics {
			all_diags << d
		}
		p.stats.symbols = int(check_res.stats.symbols)
		p.stats.types = int(check_res.stats.types)
		p.stats.instantiations = int(check_res.stats.instantiations)
		p.stats.assignability_cache_size = check_res.stats.assignability_cache_size
		p.stats.identity_cache_size = check_res.stats.identity_cache_size
		p.stats.subtype_cache_size = check_res.stats.subtype_cache_size
		p.stats.strict_subtype_cache_size = check_res.stats.strict_subtype_cache_size
		p.stats.check_time_ns = chk_ns
	}

	// Emit phase
	mut has_error := false
	for d in all_diags {
		if d.category == .error {
			has_error = true
			break
		}
	}

	should_emit := emit_enabled && !p.options.no_emit.is_true() && !p.cancelled
		&& !(p.options.no_emit_on_error.is_true() && has_error)

	if should_emit {
		t_emit0 := time.sys_mono_now()
		mut emit_checker := unsafe { &checker.Checker(nil) }
		if !isnil(env) && (p.options.get_emit_declarations() || !p.options.no_check.is_true()) {
			mut empty_rels := [5]checker.RelationCache{}
			emit_checker = checker.new_checker(env, unsafe { nil }, empty_rels, unsafe { nil },
				.single_threaded, false, 0, p.cancel)
		}

		for sf in p.files {
			if !isnil(p.cancel) && p.cancel.is_cancelled() {
				p.cancelled = true
				break
			}
			if sf.is_declaration_file {
				continue
			}
			mut resolver_opt := ?emit.EmitResolver(none)
			if !isnil(emit_checker) {
				resolver_opt = emit.EmitResolver(checker.new_checker_emit_resolver(emit_checker,
					sf.file_id))
			}
			eres := emit.emit_file(sf, &p.options, resolver_opt, .all, p.common_source_dir)
			for d in eres.diagnostics {
				p.emit_diagnostics << d
				all_diags << d
			}
			if !eres.emit_skipped {
				for ef in eres.emitted_files {
					out_text := if ef.write_bom && !ef.text.starts_with('\xef\xbb\xbf') {
						'\xef\xbb\xbf' + ef.text
					} else {
						ef.text
					}
					p.fsys.write_file(ef.file_name, out_text) or {
						p.emit_diagnostics << diag.new_diagnostic_by_code(sf.file_id,
							sf.file_name, 0, 0, 5083, ef.file_name)
						continue
					}
					p.emitted_files << ef
					p.outputs_emitted = true
				}
			}
		}

		if !isnil(emit_checker) {
			emit_checker.store.free()
			emit_checker.free()
		}
		p.emit_skipped = !p.outputs_emitted
		p.stats.emit_time_ns = time.sys_mono_now() - t_emit0
	} else {
		p.emit_skipped = true
	}

	// Write .tsbuildinfo when incremental
	if bi_path != '' && !p.options.no_emit.is_true() && !p.cancelled {
		_ = prev_build_info
		bi := p.build_incremental_info(&all_diags, has_error)
		p.fsys.write_file(bi_path, bi.to_json()) or {}
	}

	if !isnil(env) {
		env.free()
	}

	p.finalize_diagnostics(all_diags)
	p.stats.memory_used_bytes = read_process_memory_bytes()
	p.stats.memory_allocs = read_memory_allocs_estimate(p.files, p.bound_files, p.stats.types)
	p.stats.total_time_ns += time.sys_mono_now() - t_total_start
	return p.all_diagnostics
}

fn (p &Program) build_incremental_info(all_diags &[]diag.Diagnostic, has_error bool) emit.BuildInfo {
	mut file_names := []string{cap: p.files.len}
	mut file_infos := []emit.BuildInfoFileInfo{cap: p.files.len}
	case_sensitive := p.fsys.use_case_sensitive_file_names()
	for sf in p.files {
		file_names << sf.file_name
		canon := fs.get_canonical_file_name(fs.normalize_path(sf.file_name), case_sensitive)
		h := p.file_hashes[canon] or { emit.compute_content_hash(sf.text) }
		file_infos << emit.BuildInfoFileInfo{
			version: h
			signature: h
			affects_global_scope: !sf.is_declaration_file && sf.external_module_indicator == mem.nil_node_id
		}
	}

	mut diags_by_file := map[int][]emit.BuildInfoDiagnostic{}
	for d in *all_diags {
		fid := int(d.file_id)
		diags_by_file[fid] << emit.BuildInfoDiagnostic{
			file: fid
			no_file: fid == 0
			pos: int(d.start)
			end: int(d.start + d.length)
			code: i32(d.code)
			category: int(d.category)
			source: d.source
			message_text: d.message
		}
	}
	mut sem_diags := []emit.BuildInfoSemanticDiagnostic{}
	for i in 0 .. p.files.len {
		fid := i + 1
		if ds := diags_by_file[fid] {
			sem_diags << emit.BuildInfoSemanticDiagnostic{
				diagnostics: emit.BuildInfoDiagnosticsOfFile{
					file_id: fid
					diagnostics: ds
				}
			}
		} else {
			sem_diags << emit.BuildInfoSemanticDiagnostic{
				file_id: fid
			}
		}
	}

	mut latest_dts := ''
	for ef in p.emitted_files {
		if fs.is_declaration_file_name(ef.file_name) {
			latest_dts = ef.file_name
		}
	}

	return emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			file_names: file_names
			file_infos: file_infos
			options: emit.compiler_options_to_build_info_map(&p.options)
			semantic_diagnostics_per_file: sem_diags
			latest_changed_dts_file: latest_dts
			errors: has_error
		}
	}
}

fn (mut p Program) finalize_diagnostics(raw []diag.Diagnostic) {
	mut file_order := map[u32]int{}
	for i, sf in p.files {
		file_order[u32(sf.file_id)] = i
	}
	mut sorted := raw.clone()
	diag.sort_diagnostics(mut sorted, file_order)
	p.all_diagnostics = diag.deduplicate_diagnostics(sorted)
}

pub fn (p &Program) get_source_file(file_name string) ?&ast.SourceFileData {
	canon := fs.get_canonical_file_name(fs.normalize_path(file_name), p.fsys.use_case_sensitive_file_names())
	if idx := p.file_by_path[canon] {
		return p.files[idx]
	}
	return none
}

pub fn (mut p Program) free() {
	if p.owns_atoms {
		for mut bf in p.bound_files {
			bf.free()
		}
		for mut sf in p.files {
			sf.free()
		}
		if !isnil(p.atoms) {
			p.atoms.free()
		}
	}
}
