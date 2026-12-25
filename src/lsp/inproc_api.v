module lsp

import checker
import diag
import emit
import fs
import mem
import module as tsmod
import os

// ApiSession provides an in-process programmatic V compiler/language-service API
// backed by SnapshotManager, OverlayFS, and Program/Checker.
pub struct ApiSession {
pub mut:
	manager &SnapshotManager
}

pub fn new_api_session(base_fs fs.VFS, current_dir string, lib_dir string) &ApiSession {
	cur := if current_dir != '' {
		fs.normalize_path(current_dir)
	} else {
		fs.normalize_path(os.getwd())
	}
	return &ApiSession{
		manager: new_snapshot_manager(base_fs, cur, lib_dir)
	}
}

pub fn (mut s ApiSession) free() {
	if !isnil(s.manager) {
		s.manager.free()
	}
}

pub fn (mut s ApiSession) configure(opts tsmod.CompilerOptions) {
	s.manager.set_default_options(opts)
}

pub fn (mut s ApiSession) open_project(config_path string) u64 {
	s.manager.add_project_config(config_path)
	return s.manager.update_snapshot(config_path)
}

pub fn (mut s ApiSession) close_project(config_path string) {
	s.manager.remove_project_config(config_path)
}

pub fn (mut s ApiSession) set_file(path string, content string, version i32) u64 {
	abs := fs.get_normalized_absolute_path(path, s.manager.current_dir)
	s.manager.open_document(path_to_uri(abs), 'typescript', version, content)
	return s.manager.update_snapshot(abs)
}

pub fn (mut s ApiSession) update_file(path string, changes []ContentChangeEvent, version i32) u64 {
	abs := fs.get_normalized_absolute_path(path, s.manager.current_dir)
	s.manager.change_document(path_to_uri(abs), version, changes)
	return s.manager.update_snapshot(abs)
}

pub fn (mut s ApiSession) remove_file(path string) u64 {
	abs := fs.get_normalized_absolute_path(path, s.manager.current_dir)
	s.manager.close_document(path_to_uri(abs))
	return s.manager.update_snapshot('')
}

pub fn (mut s ApiSession) release_snapshot(snapshot_id u64) {
	s.manager.release_snapshot(snapshot_id)
}

pub fn (mut s ApiSession) get_diagnostics(file_path string) []diag.Diagnostic {
	abs := if file_path != '' {
		fs.get_normalized_absolute_path(file_path, s.manager.current_dir)
	} else {
		''
	}
	mut snap := s.manager.acquire_snapshot(abs)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	if abs == '' {
		return snap.get_all_diagnostics(false)
	}
	return snap.get_file_diagnostics(abs)
}

pub fn (mut s ApiSession) get_symbol_at_position(file_path string, offset int) ?checker.GlobalSymbolId {
	abs := fs.get_normalized_absolute_path(file_path, s.manager.current_dir)
	mut snap := s.manager.acquire_snapshot(abs)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	fidx := snap.file_index(abs)
	if fidx < 0 {
		return none
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return none
	}
	_, sym_id, _ := resolve_target_node_and_symbol(mut snap, fidx, node)
	if sym_id == checker.nil_global_symbol_id {
		return none
	}
	return sym_id
}

pub fn (mut s ApiSession) get_type_at_position(file_path string, offset int) string {
	abs := fs.get_normalized_absolute_path(file_path, s.manager.current_dir)
	mut snap := s.manager.acquire_snapshot(abs)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	fidx := snap.file_index(abs)
	if fidx < 0 {
		return ''
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return ''
	}
	_, _, ty := resolve_target_node_and_symbol(mut snap, fidx, node)
	if ty == mem.nil_type_id {
		return ''
	}
	snap.mu.lock()
	prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
	res := snap.chk.type_to_string(ty)
	snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
	snap.mu.unlock()
	return res
}

pub fn (mut s ApiSession) get_quick_info_at_position(file_path string, offset int) string {
	abs := fs.get_normalized_absolute_path(file_path, s.manager.current_dir)
	mut snap := s.manager.acquire_snapshot(abs)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	fidx := snap.file_index(abs)
	if fidx < 0 {
		return ''
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return ''
	}
	target_node, sym_id, ty := resolve_target_node_and_symbol(mut snap, fidx, node)
	return format_quick_info_text(mut snap, sf, target_node, sym_id, ty)
}

pub fn (mut s ApiSession) get_definition_at_position(file_path string, offset int) []LspLocation {
	abs := fs.get_normalized_absolute_path(file_path, s.manager.current_dir)
	mut snap := s.manager.acquire_snapshot(abs)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	fidx := snap.file_index(abs)
	if fidx < 0 {
		return []LspLocation{}
	}
	snap.ensure_file_checked(fidx)
	return find_declaration_locations(mut snap, fidx, offset, s.manager.encoding)
}

pub fn (mut s ApiSession) get_references_at_position(file_path string, offset int, include_decl bool) []LspLocation {
	abs := fs.get_normalized_absolute_path(file_path, s.manager.current_dir)
	mut snap := s.manager.acquire_snapshot(abs)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	fidx := snap.file_index(abs)
	if fidx < 0 {
		return []LspLocation{}
	}
	snap.ensure_file_checked(fidx)
	hits, _ := find_all_references(mut snap, fidx, offset, include_decl)
	mut out := []LspLocation{cap: hits.len}
	for h in hits {
		out << LspLocation{
			uri:   path_to_uri(h.sf.file_name)
			range: text_range_to_lsp_range(h.sf, trimmed_node_range(h.sf, h.node), s.manager.encoding)
		}
	}
	return out
}

pub fn (mut s ApiSession) get_completions_at_position_json(file_path string, pos LspPosition) string {
	abs := fs.get_normalized_absolute_path(file_path, s.manager.current_dir)
	mut snap := s.manager.acquire_snapshot(abs)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	return provide_completions_json(mut snap, abs, pos, s.manager.encoding)
}

pub fn (mut s ApiSession) emit_file(file_path string) emit.EmitResult {
	abs := fs.get_normalized_absolute_path(file_path, s.manager.current_dir)
	mut snap := s.manager.acquire_snapshot(abs)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	sf := snap.source_file(abs) or {
		return emit.EmitResult{
			emit_skipped: true
		}
	}
	snap.mu.lock()
	resolver := emit.EmitResolver(checker.new_checker_emit_resolver(snap.chk, sf.file_id))
	mut opts := snap.prog.options.clone()
	opts.no_emit = .ts_false
	res := emit.emit_file(sf, &opts, resolver, .all, snap.prog.common_source_dir)
	snap.mu.unlock()
	return res
}
