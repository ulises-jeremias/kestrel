module lsp

import ast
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
	prog          &program.Program   = unsafe { nil }
	env           &checker.ProgramEnv = unsafe { nil }
	chk           &checker.Checker    = unsafe { nil }
	checked_files map[int]bool
	file_diags    map[mem.FileId][]diag.Diagnostic
	mu            sync.Mutex
	ref_count     int = 1
	freed         bool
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

pub fn (s &Snapshot) source_file_by_id(fid mem.FileId) &ast.SourceFileData {
	if s.freed || isnil(s.env) {
		return unsafe { nil }
	}
	return s.env.source_file(fid)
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
			s.chk.node_types.free()
			s.chk.symbol_links.free()
			s.chk.node_checks.free()
			s.chk.contextual_type_stack.free()
			s.chk.resolving_symbols.free()
			s.chk.resolving_declared_symbols.free()
			s.chk.resolving_members.free()
			s.chk.in_progress_props.free()
			s.chk.diagnostics.free()
			s.chk.file_diagnostics.free()
		}
		s.chk.store.free()
		s.chk.free()
		s.chk = unsafe { nil }
	}
	if !isnil(s.env) {
		for mut sym in s.env.symbols {
			unsafe {
				sym.members.free()
				sym.exports.free()
				sym.declarations.free()
			}
		}
		unsafe {
			s.env.globals.free()
			s.env.ambient_modules.free()
			s.env.file_by_path.free()
			s.env.resolved_imports.free()
		}
		s.env.free()
		s.env = unsafe { nil }
	}
	if !isnil(s.prog) {
		if !isnil(s.prog.dir_cache) {
			s.prog.dir_cache.clear()
		}
		unsafe {
			s.prog.file_by_path.free()
			s.prog.resolved_imports.free()
			s.prog.file_hashes.free()
			s.prog.file_origins.free()
			s.prog.program_diagnostics.free()
			s.prog.semantic_diagnostics.free()
			s.prog.emit_diagnostics.free()
			s.prog.all_diagnostics.free()
			s.prog.emitted_files.free()
		}
		s.prog.free()
		unsafe {
			s.prog.files.free()
			s.prog.bound_files.free()
		}
		s.prog = unsafe { nil }
	}
	unsafe {
		s.checked_files.free()
		s.file_diags.free()
	}
	$if !gc_none ? {
		gc_collect()
	}
}

// ── SnapshotManager ───────────────────────────────────────────────────────────

pub struct SnapshotManager {
pub mut:
	base_fs           fs.VFS
	overlay           &fs.OverlayFS
	lib_cache         &program.LibSnapshotStore
	current_dir       string
	lib_dir           string
	encoding          PositionEncoding = .utf16
	hover_format      HoverFormat      = .plaintext
	open_docs         map[string]OpenDocument // canonical path -> OpenDocument
	open_configs      []string                // explicit project config paths (tsconfig.json)
	default_options   tsmod.CompilerOptions
	has_default_opts  bool
	active            &Snapshot = unsafe { nil }
	snapshots         map[u64]&Snapshot
	next_snapshot_id  u64 = 1
	mu                sync.Mutex
	cancel            &mem.CancelToken
}

pub fn new_snapshot_manager(base_fs fs.VFS, current_dir string, lib_dir string) &SnapshotManager {
	cur := if current_dir != '' {
		fs.normalize_path(current_dir)
	} else {
		fs.normalize_path(os.getwd())
	}
	overlay := fs.new_overlay_fs(base_fs, cur)
	return &SnapshotManager{
		base_fs: base_fs
		overlay: overlay
		lib_cache: program.new_lib_snapshot_store('')
		current_dir: cur
		lib_dir: lib_dir
		cancel: mem.new_cancel_token()
	}
}

fn (m &SnapshotManager) canon(path string) string {
	norm := fs.get_normalized_absolute_path(path, m.current_dir)
	return fs.get_canonical_file_name(norm, m.overlay.use_case_sensitive_file_names())
}

pub fn (mut m SnapshotManager) set_current_dir(dir string) {
	m.mu.lock()
	if dir != '' {
		m.current_dir = fs.normalize_path(dir)
	}
	m.mu.unlock()
}

pub fn (mut m SnapshotManager) open_document(uri string, language_id string, version i32, text string) string {
	path := uri_to_path(uri)
	key := m.canon(path)
	m.mu.lock()
	m.open_docs[key] = OpenDocument{
		uri: uri
		path: path
		language_id: language_id
		version: version
		text: text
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
		uri: uri
		path: path
		language_id: lang_id
		version: version
		text: new_text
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
			strict: .ts_true
			target: .es2022
			module: .esnext
			no_emit: .ts_true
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

	// Ensure all currently open editor documents are included in the snapshot
	for _, doc in m.open_docs {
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

	prog := program.create_program(program.ProgramOptions{
		root_names: roots
		options: opts
		fsys: fsys
		current_dir: m.current_dir
		lib_dir: m.lib_dir
		lib_cache: m.lib_cache
		cancel: m.cancel
	})
	env := checker.build_program_env(prog.files, prog.bound_files, prog.options, prog.resolved_imports)
	mut empty_rels := [5]checker.RelationCache{}
	chk := checker.new_checker(env, unsafe { nil }, empty_rels, unsafe { nil }, .single_threaded,
		false, 0, m.cancel)

	sid := m.next_snapshot_id
	m.next_snapshot_id++
	return &Snapshot{
		id: sid
		current_dir: m.current_dir
		prog: prog
		env: env
		chk: chk
		ref_count: 1
	}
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
	m.open_docs.clear()
	m.overlay.clear_overlays()
	m.mu.unlock()
}
