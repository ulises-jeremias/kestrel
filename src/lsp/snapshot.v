module lsp

import ast
import binder
import checker
import diag
import fs
import mem
import module as tsmod
import os
import program
import sync

pub struct OpenDocument {
pub mut:
	uri         string
	path        string
	language_id string
	version     i32
	text        string
}

pub struct Snapshot {
pub:
	id          u64
	current_dir string
pub mut:
	prog              &program.Program    = unsafe { nil }
	env               &checker.ProgramEnv = unsafe { nil }
	chk               &checker.Checker    = unsafe { nil }
	checked_files     map[int]bool
	file_diags        map[mem.FileId][]diag.Diagnostic
	overlay_text_ptrs map[u64]bool
	lib_base          &CachedLibBaseline = unsafe { nil }
	lib_count         int
	mu                sync.Mutex
	ref_count         int = 1
	freed             bool
}

@[heap]
struct CachedLibBaseline {
mut:
	key          string
	lib_dir      string
	atoms        &mem.AtomTable = unsafe { nil }
	files        []&ast.SourceFileData
	bound_files  []&binder.BoundFile
	file_by_path map[string]int
	default_ids  map[u32]bool
	implied_fmts map[u32]tsmod.ResolutionMode
	resolved_imp map[u64]mem.FileId
	mu           sync.Mutex
	ref_count    int = 1
}

fn retain_lib_baseline(b &CachedLibBaseline) {
	if isnil(b) {
		return
	}
	mut mut_b := unsafe { b }
	mut_b.mu.lock()
	mut_b.ref_count++
	mut_b.mu.unlock()
}

fn release_lib_baseline(b &CachedLibBaseline) {
	if isnil(b) {
		return
	}
	mut mut_b := unsafe { b }
	mut_b.mu.lock()
	mut_b.ref_count--
	should_free := mut_b.ref_count <= 0
	mut_b.mu.unlock()
	if !should_free {
		return
	}
	for mut bf in mut_b.bound_files {
		bf.free_unmanaged()
		bf.free()
	}
	for mut sf in mut_b.files {
		free_source_file_fields(mut sf, unsafe { nil })
		sf.free()
	}
	if !isnil(mut_b.atoms) {
		mut_b.atoms.free()
		mut_b.atoms = unsafe { nil }
	}
	unsafe {
		mut_b.files.free()
		mut_b.bound_files.free()
		mut_b.file_by_path.free()
		mut_b.default_ids.free()
		mut_b.implied_fmts.free()
		mut_b.resolved_imp.free()
	}
}

fn free_source_file_fields(mut sf ast.SourceFileData, overlay_text_ptrs &map[u64]bool) {
	unsafe {
		ls_ptr := sf.line_starts.data
		lm_ptr := sf.line_map.line_starts.data
		if sf.line_starts.cap > 0 && !isnil(ls_ptr) {
			sf.line_starts.free()
		}
		if sf.line_map.line_starts.cap > 0 && !isnil(lm_ptr) && lm_ptr != ls_ptr {
			sf.line_map.line_starts.free()
		}
		if sf.text.len > 0 && sf.text.is_lit == 0
			&& (isnil(overlay_text_ptrs) || u64(sf.text.str) !in *overlay_text_ptrs) {
			sf.text.free()
		}
		if sf.identifiers.cap > 0 {
			sf.identifiers.free()
		}
		if sf.imports.cap > 0 {
			sf.imports.free()
		}
		if sf.module_augmentations.cap > 0 {
			sf.module_augmentations.free()
		}
		if sf.parse_diagnostics.cap > 0 {
			sf.parse_diagnostics.free()
		}
		if sf.js_diagnostics.cap > 0 {
			sf.js_diagnostics.free()
		}
		if sf.jsdoc_diagnostics.cap > 0 {
			sf.jsdoc_diagnostics.free()
		}
		if sf.referenced_files.cap > 0 {
			sf.referenced_files.free()
		}
		if sf.type_reference_directives.cap > 0 {
			sf.type_reference_directives.free()
		}
		if sf.lib_directives.cap > 0 {
			sf.lib_directives.free()
		}
		if sf.amd_dependencies.cap > 0 {
			sf.amd_dependencies.free()
		}
		if sf.ambient_module_names.cap > 0 {
			sf.ambient_module_names.free()
		}
		if sf.comment_directives.cap > 0 {
			sf.comment_directives.free()
		}
		if sf.pragmas.cap > 0 {
			sf.pragmas.free()
		}
		sf.jsdoc_cache.free()
	}
}

pub fn (s &Snapshot) source_file(path string) ?&ast.SourceFileData {
	if s.freed || isnil(s.prog) {
		return none
	}
	return s.prog.get_source_file(path)
}

pub fn (s &Snapshot) file_index(path string) int {
	if s.freed || isnil(s.prog) {
		return -1
	}
	canon := fs.get_canonical_file_name(fs.normalize_path(path), s.prog.fsys.use_case_sensitive_file_names())
	if idx := s.prog.file_by_path[canon] {
		return idx
	}
	return -1
}

pub fn (s &Snapshot) source_file_by_id(fid mem.FileId) ?&ast.SourceFileData {
	if s.freed || isnil(s.env) {
		return none
	}
	sf := s.env.source_file(fid)
	if isnil(sf) {
		return none
	}
	return sf
}

pub fn (mut s Snapshot) ensure_file_checked(file_idx int) []diag.Diagnostic {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if s.freed || isnil(s.prog) || isnil(s.chk) || file_idx < 0 || file_idx >= s.prog.files.len {
		return []diag.Diagnostic{}
	}
	sf := s.prog.files[file_idx]
	fid := sf.file_id
	if file_idx in s.checked_files {
		return s.file_diags[fid] or { []diag.Diagnostic{} }
	}

	bf := s.prog.bound_files[file_idx]
	mut diags := []diag.Diagnostic{}
	for d in s.prog.program_diagnostics {
		if d.file_id == fid {
			diags << d
		}
	}
	for d in sf.parse_diagnostics {
		diags << d
	}
	for d in sf.js_diagnostics {
		diags << d
	}
	for d in sf.jsdoc_diagnostics {
		diags << d
	}
	for d in bf.bind_diagnostics {
		diags << d
	}
	for d in s.env.merge_diagnostics {
		if d.file_id == fid {
			diags << d
		}
	}

	if !s.prog.options.no_check.is_true() {
		sem := s.chk.check_source_file(file_idx)
		for d in sem {
			diags << d
		}
	}

	mut file_order := map[u32]int{}
	file_order[u32(fid)] = file_idx
	diag.sort_diagnostics(mut diags, file_order)
	deduped := diag.deduplicate_diagnostics(diags)
	s.checked_files[file_idx] = true
	s.file_diags[fid] = deduped
	return deduped
}

pub fn (mut s Snapshot) get_file_diagnostics(path string) []diag.Diagnostic {
	idx := s.file_index(path)
	if idx < 0 {
		return []diag.Diagnostic{}
	}
	return s.ensure_file_checked(idx)
}

pub fn (mut s Snapshot) ensure_all_checked() {
	if s.freed || isnil(s.prog) {
		return
	}
	for i in 0 .. s.prog.files.len {
		s.ensure_file_checked(i)
	}
}

pub fn (mut s Snapshot) get_all_diagnostics(include_libs bool) []diag.Diagnostic {
	if s.freed || isnil(s.prog) {
		return []diag.Diagnostic{}
	}
	mut all := []diag.Diagnostic{}
	for d in s.prog.program_diagnostics {
		if d.file_id == 0 {
			all << d
		}
	}
	for i, sf in s.prog.files {
		if !include_libs && sf.is_declaration_file && sf.file_name.contains('lib.') {
			continue
		}
		fdiags := s.ensure_file_checked(i)
		for d in fdiags {
			all << d
		}
	}
	mut file_order := map[u32]int{}
	for i, sf in s.prog.files {
		file_order[u32(sf.file_id)] = i
	}
	diag.sort_diagnostics(mut all, file_order)
	return diag.deduplicate_diagnostics(all)
}

pub fn (mut s Snapshot) free() {
	s.mu.lock()
	defer {
		s.mu.unlock()
	}
	if s.freed {
		return
	}
	s.freed = true
	if !isnil(s.chk) {
		unsafe {
			if s.chk.diagnostics.cap > 0 {
				s.chk.diagnostics.free()
			}
			s.chk.file_diagnostics.free()
		}
		s.chk.free()
		s.chk = unsafe { nil }
	}
	if !isnil(s.env) {
		unsafe {
			s.env.globals.free()
			s.env.ambient_modules.free()
			s.env.file_by_path.free()
			s.env.resolved_imports.free()
			s.env.resolved_import_specs.free()
			s.env.bare_spec_to_fid.free()
		}
		s.env.free()
		s.env = unsafe { nil }
	}
	if !isnil(s.prog) {
		if !isnil(s.lib_base) {
			start_idx := s.lib_count
			for i in start_idx .. s.prog.bound_files.len {
				mut bf := s.prog.bound_files[i]
				bf.free_unmanaged()
				bf.free()
			}
			for i in start_idx .. s.prog.files.len {
				mut sf := s.prog.files[i]
				free_source_file_fields(mut sf, &s.overlay_text_ptrs)
				sf.free()
			}
		} else if s.prog.owns_atoms {
			for mut bf in s.prog.bound_files {
				bf.free_unmanaged()
			}
			for mut sf in s.prog.files {
				free_source_file_fields(mut sf, &s.overlay_text_ptrs)
			}
		}
		unsafe {
			if s.prog.file_origins.cap > 0 {
				s.prog.file_origins.free()
			}
			if s.prog.trace_lines.cap > 0 {
				s.prog.trace_lines.free()
			}
			if s.prog.config_diagnostics.cap > 0 {
				s.prog.config_diagnostics.free()
			}
			if s.prog.program_diagnostics.cap > 0 {
				s.prog.program_diagnostics.free()
			}
			if s.prog.semantic_diagnostics.cap > 0 {
				s.prog.semantic_diagnostics.free()
			}
			if s.prog.emit_diagnostics.cap > 0 {
				s.prog.emit_diagnostics.free()
			}
			if s.prog.all_diagnostics.cap > 0 {
				s.prog.all_diagnostics.free()
			}
			if s.prog.emitted_files.cap > 0 {
				s.prog.emitted_files.free()
			}
		}
		s.prog.free()
		s.prog = unsafe { nil }
	}
	if !isnil(s.lib_base) {
		release_lib_baseline(s.lib_base)
		s.lib_base = unsafe { nil }
	}
	unsafe {
		s.checked_files.free()
		s.file_diags.free()
		s.overlay_text_ptrs.free()
	}
	$if !gc_none ? {
		gc_collect()
	}
}

// ── SnapshotManager ───────────────────────────────────────────────────────────

pub struct SnapshotManager {
pub mut:
	base_fs          fs.VFS
	overlay          &fs.OverlayFS
	lib_cache        &program.LibSnapshotStore
	current_dir      string
	lib_dir          string
	encoding         PositionEncoding = .utf16
	hover_format     HoverFormat      = .plaintext
	open_docs        map[string]OpenDocument // canonical path -> OpenDocument
	open_configs     []string                // explicit project config paths (tsconfig.json)
	default_options  tsmod.CompilerOptions
	has_default_opts bool
	active           &Snapshot          = unsafe { nil }
	lib_baseline     &CachedLibBaseline = unsafe { nil }
	snapshots        map[u64]&Snapshot
	next_snapshot_id u64 = 1
	mu               sync.Mutex
	cancel           &mem.CancelToken
}

pub fn new_snapshot_manager(base_fs fs.VFS, current_dir string, lib_dir string) &SnapshotManager {
	cur := if current_dir != '' {
		fs.normalize_path(current_dir)
	} else {
		fs.normalize_path(os.getwd())
	}
	overlay := fs.new_overlay_fs(base_fs, cur)
	return &SnapshotManager{
		base_fs:     base_fs
		overlay:     overlay
		lib_cache:   program.new_lib_snapshot_store('')
		current_dir: cur
		lib_dir:     lib_dir
		cancel:      mem.new_cancel_token()
	}
}

fn (m &SnapshotManager) canon(path string) string {
	norm := fs.get_normalized_absolute_path(path, m.current_dir)
	return fs.get_canonical_file_name(norm, m.overlay.use_case_sensitive_file_names())
}

pub fn (mut m SnapshotManager) set_current_dir(dir string) {
	m.mu.lock()
	if dir != '' {
		norm := fs.normalize_path(dir)
		if norm != m.current_dir {
			m.current_dir = norm
			if !isnil(m.lib_baseline) {
				release_lib_baseline(m.lib_baseline)
				m.lib_baseline = unsafe { nil }
			}
		}
	}
	m.mu.unlock()
}

pub fn (mut m SnapshotManager) open_document(uri string, language_id string, version i32, text string) string {
	path := uri_to_path(uri)
	key := m.canon(path)
	m.mu.lock()
	m.open_docs[key] = OpenDocument{
		uri:         uri
		path:        path
		language_id: language_id
		version:     version
		text:        text
	}
	m.overlay.set_overlay(path, text, version)
	m.invalidate_active_locked()
	m.mu.unlock()
	return path
}

pub fn (mut m SnapshotManager) change_document(uri string, version i32, changes []ContentChangeEvent) string {
	path := uri_to_path(uri)
	key := m.canon(path)
	m.mu.lock()
	mut prev_text := ''
	mut lang_id := 'typescript'
	if doc := m.open_docs[key] {
		prev_text = doc.text
		lang_id = doc.language_id
	} else if disk_txt := m.overlay.read_file(path) {
		prev_text = disk_txt
	}
	new_text := apply_content_changes(prev_text, changes, m.encoding)
	m.open_docs[key] = OpenDocument{
		uri:         uri
		path:        path
		language_id: lang_id
		version:     version
		text:        new_text
	}
	m.overlay.set_overlay(path, new_text, version)
	m.invalidate_active_locked()
	m.mu.unlock()
	return path
}

pub fn (mut m SnapshotManager) close_document(uri string) string {
	path := uri_to_path(uri)
	key := m.canon(path)
	m.mu.lock()
	m.open_docs.delete(key)
	m.overlay.remove_overlay(path)
	m.invalidate_active_locked()
	m.mu.unlock()
	return path
}

pub fn (mut m SnapshotManager) save_document(uri string, text ?string) string {
	path := uri_to_path(uri)
	key := m.canon(path)
	m.mu.lock()
	if txt := text {
		if mut doc := m.open_docs[key] {
			doc.text = txt
			m.open_docs[key] = doc
		}
		m.overlay.set_overlay(path, txt, 0)
	}
	m.invalidate_active_locked()
	m.mu.unlock()
	return path
}

pub fn (mut m SnapshotManager) on_watched_files_changed() {
	m.mu.lock()
	m.invalidate_active_locked()
	if !isnil(m.lib_baseline) {
		release_lib_baseline(m.lib_baseline)
		m.lib_baseline = unsafe { nil }
	}
	m.mu.unlock()
}

pub fn (mut m SnapshotManager) add_project_config(config_path string) {
	abs := fs.get_normalized_absolute_path(config_path, m.current_dir)
	m.mu.lock()
	if abs !in m.open_configs {
		m.open_configs << abs
	}
	m.invalidate_active_locked()
	m.mu.unlock()
}

pub fn (mut m SnapshotManager) remove_project_config(config_path string) {
	abs := fs.get_normalized_absolute_path(config_path, m.current_dir)
	m.mu.lock()
	mut kept := []string{}
	for c in m.open_configs {
		if c != abs {
			kept << c
		}
	}
	m.open_configs = kept
	m.invalidate_active_locked()
	m.mu.unlock()
}

pub fn (mut m SnapshotManager) set_default_options(opts tsmod.CompilerOptions) {
	m.mu.lock()
	m.default_options = opts
	m.has_default_opts = true
	m.invalidate_active_locked()
	m.mu.unlock()
}

fn (mut m SnapshotManager) invalidate_active_locked() {
	if !isnil(m.active) {
		m.release_snapshot_locked(m.active.id)
		m.active = unsafe { nil }
	}
}

fn (mut m SnapshotManager) release_snapshot_locked(id u64) {
	if mut snap := m.snapshots[id] {
		snap.ref_count--
		if snap.ref_count <= 0 {
			m.snapshots.delete(id)
			snap.free()
		}
	}
}

pub fn (mut m SnapshotManager) acquire_snapshot(hint_path string) &Snapshot {
	m.mu.lock()
	if !isnil(m.active) && !m.active.freed {
		m.active.ref_count++
		snap := m.active
		m.mu.unlock()
		return snap
	}
	mut snap := m.build_snapshot_locked(hint_path)
	m.active = snap
	m.snapshots[snap.id] = snap
	snap.ref_count++ // 1 for active, 1 for caller
	m.mu.unlock()
	return snap
}

pub fn (mut m SnapshotManager) update_snapshot(hint_path string) u64 {
	m.mu.lock()
	m.invalidate_active_locked()
	mut snap := m.build_snapshot_locked(hint_path)
	m.active = snap
	m.snapshots[snap.id] = snap
	// ref_count starts at 1 (active); pin +1 for explicit API snapshot handle
	snap.ref_count++
	id := snap.id
	m.mu.unlock()
	return id
}

pub fn (mut m SnapshotManager) get_snapshot(id u64) ?&Snapshot {
	m.mu.lock()
	defer {
		m.mu.unlock()
	}
	if mut snap := m.snapshots[id] {
		if !snap.freed {
			snap.ref_count++
			return snap
		}
	}
	return none
}

pub fn (mut m SnapshotManager) release_snapshot(id u64) {
	m.mu.lock()
	m.release_snapshot_locked(id)
	m.mu.unlock()
}

fn (m &SnapshotManager) find_tsconfig(start_path string) string {
	fsys := fs.VFS(m.overlay)
	mut cur := if start_path != '' {
		if fsys.directory_exists(start_path) {
			fs.normalize_path(start_path)
		} else {
			fs.get_directory_path(fs.normalize_path(start_path))
		}
	} else {
		m.current_dir
	}
	for {
		if cur == '' {
			break
		}
		for name in ['tsconfig.json', 'jsconfig.json'] {
			cand := fs.combine_paths(cur, name)
			if fsys.file_exists(cand) {
				return cand
			}
		}
		parent := fs.get_directory_path(cur)
		if parent == cur || parent == '' {
			break
		}
		cur = parent
	}
	return ''
}

fn (mut m SnapshotManager) build_snapshot_locked(hint_path string) &Snapshot {
	fsys := fs.VFS(m.overlay)
	mut cfg_path := ''
	if m.open_configs.len > 0 {
		cfg_path = m.open_configs[0]
	} else {
		cfg_path = m.find_tsconfig(hint_path)
		if cfg_path == '' && m.open_docs.len > 0 {
			for _, doc in m.open_docs {
				cfg_path = m.find_tsconfig(doc.path)
				if cfg_path != '' {
					break
				}
			}
		}
	}

	mut opts := if m.has_default_opts {
		m.default_options.clone()
	} else {
		tsmod.CompilerOptions{
			strict:         .ts_true
			target:         .es2022
			module:         .esnext
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
	}
	mut roots := []string{}
	mut seen_roots := map[string]bool{}
	cs := m.overlay.use_case_sensitive_file_names()

	if cfg_path != '' && fsys.file_exists(cfg_path) {
		ext_cache := tsmod.new_extended_config_cache()
		parsed := tsmod.parse_tsconfig(cfg_path, fsys, m.current_dir, if m.has_default_opts {
			m.default_options
		} else {
			tsmod.CompilerOptions{}
		}, ext_cache)
		opts = parsed.compiler_options
		if opts.skip_lib_check.is_unknown() {
			opts.skip_lib_check = .ts_true
		}
		for rf in parsed.file_names {
			canon := fs.get_canonical_file_name(fs.normalize_path(rf), cs)
			if canon !in seen_roots {
				seen_roots[canon] = true
				roots << rf
			}
		}
	}

	mut overlay_ptrs := map[u64]bool{}
	// Ensure all currently open editor documents are included in the snapshot
	for _, doc in m.open_docs {
		if doc.text.len > 0 {
			overlay_ptrs[u64(doc.text.str)] = true
		}
		canon := fs.get_canonical_file_name(fs.normalize_path(doc.path), cs)
		if canon !in seen_roots {
			seen_roots[canon] = true
			roots << doc.path
		}
	}

	if hint_path != '' && fsys.file_exists(hint_path) {
		canon := fs.get_canonical_file_name(fs.normalize_path(hint_path), cs)
		if canon !in seen_roots {
			seen_roots[canon] = true
			roots << hint_path
		}
	}

	if opts.single_threaded.is_unknown() && roots.len <= 32 {
		opts.single_threaded = .ts_true
	}

	mut prog := unsafe { &program.Program(nil) }
	mut snap_lib_base := unsafe { &CachedLibBaseline(nil) }
	mut snap_lib_count := 0

	lib_key := lib_baseline_key(&opts, m.lib_dir, m.current_dir)
	if lib_key != '' && !isnil(m.lib_baseline) && m.lib_baseline.key == lib_key
		&& !m.has_overlaid_lib(m.lib_baseline, cs, &seen_roots) {
		base := m.lib_baseline
		mut user_opts := opts.clone()
		user_opts.no_lib = .ts_true
		mut tmp_fc := &program.ProgramFileCache{
			atoms: base.atoms
		}
		mut user_prog := program.create_program(program.ProgramOptions{
			root_names:  roots
			options:     user_opts
			fsys:        fsys
			current_dir: m.current_dir
			lib_dir:     m.lib_dir
			lib_cache:   m.lib_cache
			file_cache:  tmp_fc
			cancel:      m.cancel
		})
		tmp_fc.files.clear()
		unsafe {
			tmp_fc.files.free()
		}
		mut needs_full := user_prog.default_lib_files.len > 0
		if !needs_full {
			for sf in user_prog.files {
				if sf.lib_directives.len > 0 {
					needs_full = true
					break
				}
				uc := fs.get_canonical_file_name(fs.normalize_path(sf.file_name), cs)
				if uc in base.file_by_path {
					needs_full = true
					break
				}
			}
		}
		if needs_full {
			free_unowned_user_program(mut user_prog, &overlay_ptrs)
		} else {
			prog = combine_lib_baseline_and_user_program(base, mut user_prog, &opts)
			retain_lib_baseline(base)
			snap_lib_base = base
			snap_lib_count = base.files.len
		}
	}

	if isnil(prog) {
		mut full_prog := program.create_program(program.ProgramOptions{
			root_names:  roots
			options:     opts
			fsys:        fsys
			current_dir: m.current_dir
			lib_dir:     m.lib_dir
			lib_cache:   m.lib_cache
			cancel:      m.cancel
		})
		prog = full_prog
		if lib_key != '' && full_prog.owns_atoms {
			if new_base := try_extract_lib_baseline(mut full_prog, lib_key, &overlay_ptrs) {
				if !isnil(m.lib_baseline) {
					release_lib_baseline(m.lib_baseline)
				}
				m.lib_baseline = new_base
				retain_lib_baseline(new_base)
				snap_lib_base = new_base
				snap_lib_count = new_base.files.len
			}
		}
	}

	env := checker.build_program_env(prog.files, prog.bound_files, prog.options, prog.resolved_imports)
	mut empty_rels := [5]checker.RelationCache{}
	chk := checker.new_checker(env, unsafe { nil }, empty_rels, unsafe { nil }, .single_threaded,
		false, 0, m.cancel)

	sid := m.next_snapshot_id
	m.next_snapshot_id++
	return &Snapshot{
		id:                sid
		current_dir:       m.current_dir
		prog:              prog
		env:               env
		chk:               chk
		overlay_text_ptrs: overlay_ptrs
		lib_base:          snap_lib_base
		lib_count:         snap_lib_count
		ref_count:         1
	}
}

fn lib_baseline_key(opts &tsmod.CompilerOptions, lib_dir string, current_dir string) string {
	if opts.no_lib.is_true() {
		return ''
	}
	libs := if l := opts.lib { l.join(',') } else { '' }
	return '${lib_dir}|${current_dir}|${int(opts.get_emit_script_target())}|${int(opts.always_strict)}|${libs}'
}

fn (m &SnapshotManager) has_overlaid_lib(base &CachedLibBaseline, case_sensitive bool, seen_roots &map[string]bool) bool {
	for sf in base.files {
		if m.overlay.has_overlay(sf.file_name) {
			return true
		}
		canon := fs.get_canonical_file_name(fs.normalize_path(sf.file_name), case_sensitive)
		if canon in *seen_roots {
			return true
		}
	}
	return false
}

fn free_unowned_user_program(mut p program.Program, overlay_text_ptrs &map[u64]bool) {
	for mut bf in p.bound_files {
		bf.free_unmanaged()
		bf.free()
	}
	for mut sf in p.files {
		free_source_file_fields(mut sf, overlay_text_ptrs)
		sf.free()
	}
	unsafe {
		if p.file_origins.cap > 0 {
			p.file_origins.free()
		}
		if p.trace_lines.cap > 0 {
			p.trace_lines.free()
		}
		if p.config_diagnostics.cap > 0 {
			p.config_diagnostics.free()
		}
		if p.program_diagnostics.cap > 0 {
			p.program_diagnostics.free()
		}
	}
	p.free()
}

fn try_extract_lib_baseline(mut prog program.Program, key string, overlay_text_ptrs &map[u64]bool) ?&CachedLibBaseline {
	if prog.files.len == 0 || prog.default_lib_files.len == 0 {
		return none
	}
	mut lib_n := 0
	for i, sf in prog.files {
		if u32(sf.file_id) in prog.default_lib_files {
			if i != lib_n {
				return none
			}
			if u64(sf.text.str) in *overlay_text_ptrs {
				return none
			}
			lib_n++
		}
	}
	if lib_n == 0 || lib_n != prog.default_lib_files.len {
		return none
	}
	for i in lib_n .. prog.files.len {
		if prog.files[i].lib_directives.len > 0 {
			return none
		}
	}
	mut lib_files := []&ast.SourceFileData{cap: lib_n}
	mut lib_bfs := []&binder.BoundFile{cap: lib_n}
	mut lib_by_path := map[string]int{}
	mut lib_def_ids := map[u32]bool{}
	mut lib_imp_fmts := map[u32]tsmod.ResolutionMode{}
	mut lib_res_imp := map[u64]mem.FileId{}
	for i in 0 .. lib_n {
		sf := prog.files[i]
		bf := prog.bound_files[i]
		lib_files << sf
		lib_bfs << bf
		fid_u := u32(sf.file_id)
		lib_def_ids[fid_u] = true
		if fmt := prog.file_implied_formats[fid_u] {
			lib_imp_fmts[fid_u] = fmt
		}
	}
	for path_k, idx in prog.file_by_path {
		if idx < lib_n {
			lib_by_path[path_k] = idx
		}
	}
	for rk, dst_fid in prog.resolved_imports {
		src_fid := u32(rk >> 32)
		if int(src_fid) <= lib_n {
			lib_res_imp[rk] = dst_fid
		}
	}
	prog.owns_atoms = false
	return &CachedLibBaseline{
		key:          key
		lib_dir:      prog.lib_dir
		atoms:        prog.atoms
		files:        lib_files
		bound_files:  lib_bfs
		file_by_path: lib_by_path
		default_ids:  lib_def_ids
		implied_fmts: lib_imp_fmts
		resolved_imp: lib_res_imp
		ref_count:    1
	}
}

fn combine_lib_baseline_and_user_program(base &CachedLibBaseline, mut user_prog program.Program, opts &tsmod.CompilerOptions) &program.Program {
	k := base.files.len
	total := k + user_prog.files.len
	mut files := []&ast.SourceFileData{cap: total}
	mut bfs := []&binder.BoundFile{cap: total}
	for sf in base.files {
		files << sf
	}
	for bf in base.bound_files {
		bfs << bf
	}
	for j in 0 .. user_prog.files.len {
		mut sf := user_prog.files[j]
		mut bf := user_prog.bound_files[j]
		new_fid := mem.FileId(k + j + 1)
		sf.file_id = new_fid
		for mut d in sf.parse_diagnostics {
			d.file_id = new_fid
		}
		for mut d in sf.js_diagnostics {
			d.file_id = new_fid
		}
		for mut d in sf.jsdoc_diagnostics {
			d.file_id = new_fid
		}
		for mut d in bf.bind_diagnostics {
			d.file_id = new_fid
		}
		files << sf
		bfs << bf
	}
	mut file_by_path := base.file_by_path.clone()
	for p_k, idx in user_prog.file_by_path {
		file_by_path[p_k] = k + idx
	}
	mut def_ids := base.default_ids.clone()
	mut root_ids := map[u32]bool{}
	for fid_u, v in user_prog.root_file_ids {
		root_ids[fid_u + u32(k)] = v
	}
	mut imp_fmts := base.implied_fmts.clone()
	for fid_u, fmt in user_prog.file_implied_formats {
		imp_fmts[fid_u + u32(k)] = fmt
	}
	mut res_imp := base.resolved_imp.clone()
	for rk, dst_fid in user_prog.resolved_imports {
		src_u := u32(rk >> 32) + u32(k)
		nid_u := u32(rk)
		new_key := (u64(src_u) << 32) | u64(nid_u)
		new_dst := if u32(dst_fid) > 0 { mem.FileId(u32(dst_fid) + u32(k)) } else { dst_fid }
		res_imp[new_key] = new_dst
	}
	mut fdeps := map[u32][]u32{}
	for fid_u, deps in user_prog.file_deps {
		mut shifted := []u32{cap: deps.len}
		for d in deps {
			shifted << d + u32(k)
		}
		fdeps[fid_u + u32(k)] = shifted
	}
	mut pdiags := user_prog.program_diagnostics.clone()
	for mut d in pdiags {
		if d.file_id > 0 {
			d.file_id = mem.FileId(u32(d.file_id) + u32(k))
		}
	}
	mut combined := &program.Program{
		current_dir:             user_prog.current_dir
		lib_dir:                 base.lib_dir
		options:                 opts.clone()
		fsys:                    user_prog.fsys
		dir_cache:               user_prog.dir_cache
		atoms:                   base.atoms
		owns_atoms:              false
		resolver:                user_prog.resolver
		lib_cache:               user_prog.lib_cache
		cancel:                  user_prog.cancel
		files:                   files
		bound_files:             bfs
		file_by_path:            file_by_path
		resolved_imports:        res_imp
		config_diagnostics:      user_prog.config_diagnostics.clone()
		program_diagnostics:     pdiags
		stats:                   user_prog.stats
		common_source_dir:       user_prog.common_source_dir
		default_lib_files:       def_ids
		root_file_ids:           root_ids
		file_implied_formats:    imp_fmts
		file_deps:               fdeps
		has_option_errors:       user_prog.has_option_errors
		ignore_incremental_skip: user_prog.ignore_incremental_skip
		file_hashes:             user_prog.file_hashes.clone()
	}
	unsafe {
		user_prog.file_by_path.free()
		user_prog.resolved_imports.free()
		user_prog.file_hashes.free()
		user_prog.file_origins.free()
		user_prog.trace_lines.free()
		user_prog.config_diagnostics.free()
		user_prog.program_diagnostics.free()
		user_prog.default_lib_files.free()
		user_prog.root_file_ids.free()
		user_prog.file_implied_formats.free()
		user_prog.file_deps.free()
		user_prog.files.free()
		user_prog.bound_files.free()
	}
	return combined
}

pub fn (mut m SnapshotManager) free() {
	m.mu.lock()
	if !isnil(m.active) {
		m.active = unsafe { nil }
	}
	ids := m.snapshots.keys()
	for id in ids {
		if mut snap := m.snapshots[id] {
			snap.free()
		}
	}
	m.snapshots.clear()
	if !isnil(m.lib_baseline) {
		release_lib_baseline(m.lib_baseline)
		m.lib_baseline = unsafe { nil }
	}
	m.open_docs.clear()
	m.overlay.clear_overlays()
	if !isnil(m.lib_cache) {
		m.lib_cache.clear_memory()
	}
	m.mu.unlock()
}
