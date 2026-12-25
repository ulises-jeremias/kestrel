module lsp

import ast
import checker
import diag
import emit
import fs
import io
import mem
import module as tsmod
import os
import sync

pub struct ApiRunOptions {
pub:
	current_dir string
	lib_dir     string
	pipe_path   string
	async_mode  bool
	callbacks   []string
}

pub struct ApiServer {
pub mut:
	transport   Transport
	manager     &SnapshotManager
	async_mode  bool
	cb_fs       &CallbackFS = unsafe { nil }
	next_cb_seq i64         = 1
	rpc_mu      sync.Mutex
}

pub fn new_api_server(tr Transport, base_fs fs.VFS, opts ApiRunOptions) !&ApiServer {
	cur := if opts.current_dir != '' {
		fs.normalize_path(opts.current_dir)
	} else {
		fs.normalize_path(os.getwd())
	}
	mut eff_fs := base_fs
	mut cb_fs := unsafe { &CallbackFS(nil) }
	if opts.callbacks.len > 0 {
		cb_fs = new_callback_fs(base_fs, opts.callbacks)!
		eff_fs = fs.VFS(cb_fs)
	}
	mut srv := &ApiServer{
		transport:  tr
		manager:    new_snapshot_manager(eff_fs, cur, opts.lib_dir)
		async_mode: opts.async_mode
		cb_fs:      cb_fs
	}
	if !isnil(cb_fs) {
		cb_fs.set_call_fn(fn [mut srv] (method string, params_json string) !string {
			return srv.call_client(method, params_json)
		})
	}
	return srv
}

pub fn (mut s ApiServer) free() {
	if !isnil(s.manager) {
		s.manager.free()
	}
}

fn (mut s ApiServer) call_client(method string, params_json string) !string {
	s.rpc_mu.lock()
	defer {
		s.rpc_mu.unlock()
	}
	if s.async_mode {
		seq := s.next_cb_seq
		s.next_cb_seq++
		id := RpcId{
			present: true
			str_val: 'cb${seq}'
		}
		write_rpc_request(mut s.transport, id, method, params_json)!
		for {
			msg := read_rpc_message(mut s.transport)!
			if msg.is_response() && msg.id.str_val == id.str_val {
				if msg.has_error {
					return error(msg.err_msg)
				}
				return json_value_to_string(msg.result)
			}
		}
	} else {
		write_msgpack_tuple_str(mut s.transport, .call, method, params_json)!
		for {
			tup := read_msgpack_tuple(mut s.transport)!
			if tup.msg_type == .call_response {
				return tup.payload_str()
			}
			if tup.msg_type == .call_error {
				return error(tup.payload_str())
			}
		}
	}
	return error('callback failed')
}

pub fn run_api_stdio(opts ApiRunOptions) !int {
	mut tr := new_stdio_transport()
	return run_api_with_transport(mut tr, fs.new_os_fs(), opts)
}

pub fn run_api_pipe(opts ApiRunOptions) !int {
	mut tr := listen_unix_pipe_transport(opts.pipe_path)!
	return run_api_with_transport(mut tr, fs.new_os_fs(), opts)
}

pub fn run_api_with_transport(mut tr Transport, base_fs fs.VFS, opts ApiRunOptions) !int {
	mut srv := new_api_server(tr, base_fs, opts)!
	defer {
		srv.free()
		tr.close()
	}
	if opts.async_mode {
		for {
			payload := read_lsp_payload(mut tr) or {
				if err is io.Eof {
					return 0
				}
				break
			}
			if payload == '' {
				continue
			}
			msg := parse_rpc_message(payload) or {
				write_rpc_error(mut tr, RpcId{
					present: true
					is_null: true
				}, err_parse_error, err.msg()) or {}
				continue
			}
			if !msg.is_request() && !msg.is_notification() {
				continue
			}
			res, err_msg := srv.dispatch(msg.method, msg.params, msg.raw_text)
			if msg.is_request() {
				if err_msg != '' {
					write_rpc_error(mut tr, msg.id, err_request_failed, err_msg) or { break }
				} else {
					write_rpc_response(mut tr, msg.id, res) or { break }
				}
			}
		}
	} else {
		for {
			tup := read_msgpack_tuple(mut tr) or {
				if err is io.Eof {
					return 0
				}
				break
			}
			if tup.msg_type != .request {
				continue
			}
			raw := tup.payload_str()
			if tup.method == 'echo' {
				write_msgpack_tuple(mut tr, .response, tup.method, tup.payload) or { break }
				continue
			}
			mut params := tsmod.JsonValue{
				kind: .not_present
			}
			if raw.trim_space() != '' {
				parsed := tsmod.parse_strict_json(raw, 'api.json')
				if !parsed.has_errors() {
					params = parsed.root
				}
			}
			res, err_msg := srv.dispatch(tup.method, params, raw)
			if err_msg != '' {
				write_msgpack_tuple_str(mut tr, .error, tup.method, err_msg) or { break }
			} else {
				write_msgpack_tuple_str(mut tr, .response, tup.method, res) or { break }
			}
		}
	}
	return 0
}

pub fn (mut s ApiServer) dispatch(method string, params tsmod.JsonValue, raw_payload string) (string, string) {
	match method {
		'echo' {
			if params.kind != .not_present {
				return json_value_to_string(params), ''
			}
			if raw_payload != '' {
				return raw_payload, ''
			}
			return 'null', ''
		}
		'ping' {
			return json_str('pong'), ''
		}
		'initialize' {
			return json_obj([
				JsonField{'useCaseSensitiveFileNames', json_bool(s.manager.overlay.use_case_sensitive_file_names())},
				JsonField{'currentDirectory', json_str(s.manager.current_dir)},
			]), ''
		}
		'configure' {
			return s.handle_configure(params)
		}
		'openProject', 'loadProject' {
			return s.handle_open_project(params)
		}
		'closeProject' {
			return s.handle_close_project(params)
		}
		'updateSnapshot' {
			return s.handle_update_snapshot(params)
		}
		'release' {
			if params.kind == .number_kind {
				s.manager.release_snapshot(u64(params.num_val))
			} else if sv := params.get('snapshot') {
				s.manager.release_snapshot(u64(sv.num_val))
			}
			return 'null', ''
		}
		'getDefaultProjectForFile', 'getSourceFileNames' {
			return s.handle_project_info(method, params)
		}
		'getDiagnostics', 'getSyntacticDiagnostics', 'getBindDiagnostics', 'getSemanticDiagnostics' {
			return s.handle_get_diagnostics(method, params)
		}
		'getSymbolAtPosition' {
			return s.handle_get_symbol_at_position(params)
		}
		'getTypeAtPosition' {
			return s.handle_get_type_at_position(params)
		}
		'getQuickInfoAtPosition' {
			return s.handle_get_quick_info_at_position(params)
		}
		'getCompletionsAtPosition' {
			return s.handle_get_completions_at_position(params)
		}
		'getDefinitionAtPosition' {
			return s.handle_get_definition_at_position(params)
		}
		'getReferencesAtPosition' {
			return s.handle_get_references_at_position(params)
		}
		'emitFile', 'emitToString' {
			return s.handle_emit_file(params, method == 'emitFile')
		}
		'getPropertiesOfType' {
			return s.handle_get_properties_of_type(params)
		}
		else {
			return '', 'unknown API method: ${method}'
		}
	}
}

struct ApiResolvedSnap {
mut:
	snap      &Snapshot
	file_name string
}

fn (mut s ApiServer) resolve_snap_and_file(params tsmod.JsonValue) ?ApiResolvedSnap {
	file_name := extract_api_file_name(params, s.manager.current_dir)
	if sv := params.get('snapshot') {
		sid := u64(sv.num_val)
		if snap := s.manager.get_snapshot(sid) {
			return ApiResolvedSnap{
				snap:      snap
				file_name: file_name
			}
		}
		return none
	}
	return ApiResolvedSnap{
		snap:      s.manager.acquire_snapshot(file_name)
		file_name: file_name
	}
}

fn extract_api_file_name(params tsmod.JsonValue, current_dir string) string {
	for key in ['fileName', 'file', 'configFileName'] {
		if v := params.get(key) {
			if v.kind == .string_kind && v.str_val != '' {
				return fs.get_normalized_absolute_path(v.str_val, current_dir)
			}
			if v.kind == .object_kind {
				if fnv := v.get('fileName') {
					return fs.get_normalized_absolute_path(fnv.as_string(), current_dir)
				}
				if uriv := v.get('uri') {
					return uri_to_path(uriv.as_string())
				}
			}
		}
	}
	return ''
}

fn extract_api_offset(params tsmod.JsonValue, sf &ast.SourceFileData) int {
	if pv := params.get('position') {
		if pv.kind == .number_kind {
			return int(pv.num_val)
		}
		if pv.kind == .object_kind && !isnil(sf) {
			lp := parse_lsp_position(pv)
			return lsp_pos_to_offset(sf.text, &sf.line_map, lp, .utf16)
		}
	}
	if lv := params.get('line') {
		line := int(lv.num_val)
		ch := if cv := params.get('character') { int(cv.num_val) } else { 0 }
		if !isnil(sf) {
			return lsp_pos_to_offset(sf.text, &sf.line_map, LspPosition{line, ch}, .utf16)
		}
	}
	return 0
}

fn (mut s ApiServer) handle_configure(params tsmod.JsonValue) (string, string) {
	if cwd_v := params.get('currentDirectory') {
		if cwd_v.as_string() != '' {
			s.manager.set_current_dir(cwd_v.as_string())
		}
	}
	if cwd_v := params.get('cwd') {
		if cwd_v.as_string() != '' {
			s.manager.set_current_dir(cwd_v.as_string())
		}
	}
	if enc_v := params.get('positionEncoding') {
		if enc_v.as_string().to_lower() == 'utf-8' {
			s.manager.encoding = .utf8
		} else {
			s.manager.encoding = .utf16
		}
	}
	if copts := params.get('compilerOptions') {
		if copts.kind == .object_kind {
			mut opts := s.manager.default_options.clone()
			if sv := copts.get('strict') {
				opts.strict = if sv.as_bool() { .ts_true } else { .ts_false }
			}
			if nv := copts.get('noEmit') {
				opts.no_emit = if nv.as_bool() { .ts_true } else { .ts_false }
			}
			if dv := copts.get('declaration') {
				opts.declaration = if dv.as_bool() { .ts_true } else { .ts_false }
			}
			if sl := copts.get('skipLibCheck') {
				opts.skip_lib_check = if sl.as_bool() { .ts_true } else { .ts_false }
			}
			s.manager.set_default_options(opts)
		}
	}
	return '{"ok":true}', ''
}

fn (mut s ApiServer) handle_open_project(params tsmod.JsonValue) (string, string) {
	mut cfg := extract_api_file_name(params, s.manager.current_dir)
	if cfg == '' {
		cfg = fs.combine_paths(s.manager.current_dir, 'tsconfig.json')
	}
	if s.manager.overlay.file_exists(cfg) || os.is_file(cfg) {
		s.manager.add_project_config(cfg)
	}
	if files_v := params.get('files') {
		if files_v.kind == .object_kind {
			for p in files_v.as_properties() {
				abs := fs.get_normalized_absolute_path(p.key, s.manager.current_dir)
				s.manager.open_document(path_to_uri(abs), 'typescript', 1, p.value.as_string())
			}
		}
	}
	sid := s.manager.update_snapshot(cfg)
	snap := s.manager.get_snapshot(sid) or { return '', 'failed to open project' }
	defer {
		s.manager.release_snapshot(sid)
	}
	mut root_jsons := []string{cap: snap.prog.files.len}
	for sf in snap.prog.files {
		if !(sf.is_declaration_file && sf.file_name.contains('lib.')) {
			root_jsons << json_str(sf.file_name)
		}
	}
	proj_json := json_obj([
		JsonField{'id', json_str(cfg)},
		JsonField{'configFileName', json_str(cfg)},
		JsonField{'rootFiles', json_arr(root_jsons)},
		JsonField{'snapshot', sid.str()},
	])
	return proj_json, ''
}

fn (mut s ApiServer) handle_close_project(params tsmod.JsonValue) (string, string) {
	cfg := extract_api_file_name(params, s.manager.current_dir)
	if cfg != '' {
		s.manager.remove_project_config(cfg)
	}
	if id_v := params.get('id') {
		if id_v.as_string() != '' {
			s.manager.remove_project_config(id_v.as_string())
		}
	}
	return '{"closed":true}', ''
}

fn (mut s ApiServer) handle_update_snapshot(params tsmod.JsonValue) (string, string) {
	if open_proj := params.get('openProject') {
		if open_proj.as_string() != '' {
			s.manager.add_project_config(open_proj.as_string())
		}
	}
	if close_proj := params.get('closeProject') {
		if close_proj.as_string() != '' {
			s.manager.remove_project_config(close_proj.as_string())
		}
	}
	if fs_obj := params.get('fileChanges') {
		if open_v := fs_obj.get('open') {
			for p in open_v.as_properties() {
				abs := fs.get_normalized_absolute_path(p.key, s.manager.current_dir)
				s.manager.open_document(path_to_uri(abs), 'typescript', 1, p.value.as_string())
			}
		}
		if chg_v := fs_obj.get('change') {
			for p in chg_v.as_properties() {
				abs := fs.get_normalized_absolute_path(p.key, s.manager.current_dir)
				s.manager.open_document(path_to_uri(abs), 'typescript', 2, p.value.as_string())
			}
		}
		if cls_v := fs_obj.get('close') {
			for el in cls_v.as_array() {
				abs := fs.get_normalized_absolute_path(el.as_string(), s.manager.current_dir)
				s.manager.close_document(path_to_uri(abs))
			}
		}
	}
	if files_v := params.get('files') {
		if files_v.kind == .array_kind {
			for el in files_v.as_array() {
				fn_s := extract_api_file_name(el, s.manager.current_dir)
				if fn_s != '' {
					if tv := el.get('text') {
						ver := if vv := el.get('version') { i32(vv.num_val) } else { i32(1) }
						s.manager.open_document(path_to_uri(fn_s), 'typescript', ver,
							tv.as_string())
					}
				}
			}
		}
	}
	if path_v := params.get('fileName') {
		if tv := params.get('text') {
			abs := fs.get_normalized_absolute_path(path_v.as_string(), s.manager.current_dir)
			s.manager.open_document(path_to_uri(abs), 'typescript', 1, tv.as_string())
		}
	}

	sid := s.manager.update_snapshot('')
	snap := s.manager.get_snapshot(sid) or { return '', 'failed to update snapshot' }
	defer {
		s.manager.release_snapshot(sid)
	}
	mut sf_names := []string{}
	for sf in snap.prog.files {
		if !(sf.is_declaration_file && sf.file_name.contains('lib.')) {
			sf_names << json_str(sf.file_name)
		}
	}
	return json_obj([
		JsonField{'snapshot', sid.str()},
		JsonField{'projects', json_arr([
			json_obj([
				JsonField{'id', json_str(s.manager.current_dir)},
				JsonField{'rootFiles', json_arr(sf_names)},
			]),
		])},
	]), ''
}

fn (mut s ApiServer) handle_project_info(method string, params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	if method == 'getDefaultProjectForFile' {
		_ = file_name
		return json_obj([
			JsonField{'id', json_str(s.manager.current_dir)},
			JsonField{'configFileName', json_str(if s.manager.open_configs.len > 0 {
				s.manager.open_configs[0]
			} else {
				''
			})},
		]), ''
	}
	mut names := []string{cap: snap.prog.files.len}
	for sf in snap.prog.files {
		names << json_str(sf.file_name)
	}
	return json_arr(names), ''
}

fn (mut s ApiServer) handle_get_diagnostics(method string, params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	mut diags := []diag.Diagnostic{}
	if file_name != '' {
		fidx := snap.file_index(file_name)
		if fidx >= 0 {
			if method == 'getSyntacticDiagnostics' {
				diags = snap.prog.files[fidx].parse_diagnostics.clone()
			} else if method == 'getBindDiagnostics' {
				diags = snap.prog.bound_files[fidx].bind_diagnostics.clone()
			} else {
				diags = snap.get_file_diagnostics(file_name)
			}
		}
	} else {
		diags = snap.get_all_diagnostics(false)
	}
	mut out := []string{cap: diags.len}
	for d in diags {
		mut line := 0
		mut ch := 0
		if sf := snap.source_file_by_id(d.file_id) {
			lp := offset_to_lsp_pos(sf.text, &sf.line_map, int(d.start), s.manager.encoding)
			line = lp.line
			ch = lp.character
		}
		cat_str := match d.category {
			.error { 'error' }
			.warning { 'warning' }
			.message { 'message' }
			.suggestion { 'suggestion' }
		}
		out << json_obj([
			JsonField{'fileName', json_str(d.file_name)},
			JsonField{'start', d.start.str()},
			JsonField{'length', d.length.str()},
			JsonField{'line', line.str()},
			JsonField{'character', ch.str()},
			JsonField{'code', d.code.str()},
			JsonField{'category', json_str(cat_str)},
			JsonField{'message', json_str(d.message)},
		])
	}
	return json_arr(out), ''
}

fn (mut s ApiServer) handle_get_symbol_at_position(params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	fidx := snap.file_index(file_name)
	if fidx < 0 {
		return 'null', ''
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	offset := extract_api_offset(params, sf)
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return 'null', ''
	}
	_, sym_id, _ := resolve_target_node_and_symbol(mut snap, fidx, node)
	if sym_id == checker.nil_global_symbol_id {
		return 'null', ''
	}
	sym := snap.env.get_symbol(sym_id)
	mut decl_jsons := []string{cap: sym.declarations.len}
	for d in sym.declarations {
		dsf := snap.env.source_file(d.file_id)
		fn_s := if !isnil(dsf) { dsf.file_name } else { '' }
		decl_jsons << json_obj([
			JsonField{'fileName', json_str(fn_s)},
			JsonField{'node', d.node.str()},
		])
	}
	return json_obj([
		JsonField{'id', sym_id.str()},
		JsonField{'name', json_str(sym.name)},
		JsonField{'flags', sym.flags.str()},
		JsonField{'declarations', json_arr(decl_jsons)},
	]), ''
}

fn (mut s ApiServer) handle_get_type_at_position(params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	fidx := snap.file_index(file_name)
	if fidx < 0 {
		return 'null', ''
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	offset := extract_api_offset(params, sf)
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return 'null', ''
	}
	_, _, ty := resolve_target_node_and_symbol(mut snap, fidx, node)
	if ty == mem.nil_type_id {
		return 'null', ''
	}
	snap.mu.lock()
	prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
	d := snap.chk.store.get(ty)
	ty_str := snap.chk.type_to_string(ty)
	snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
	snap.mu.unlock()
	return json_obj([
		JsonField{'id', ty.str()},
		JsonField{'flags', d.flags.str()},
		JsonField{'kind', json_str(d.kind.str())},
		JsonField{'text', json_str(ty_str)},
	]), ''
}

fn (mut s ApiServer) handle_get_properties_of_type(params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	tid := if tv := params.get('type') {
		mem.TypeId(tv.num_val)
	} else if tv2 := params.get('typeId') {
		mem.TypeId(tv2.num_val)
	} else {
		mem.nil_type_id
	}
	if tid == mem.nil_type_id {
		_ = file_name
		return '[]', ''
	}
	snap.mu.lock()
	rm := snap.chk.resolve_structured_type_members(tid)
	mut out := []string{}
	for p in snap.chk.store.prop_slice(rm.props_start, rm.props_len) {
		pname := unsafe { snap.env.atoms.text(p.name_atom) }
		out << json_obj([
			JsonField{'name', json_str(pname)},
			JsonField{'type', json_str(snap.chk.type_to_string(p.prop_type))},
			JsonField{'optional', json_bool(p.is_optional())},
			JsonField{'readonly', json_bool(p.is_readonly())},
		])
	}
	snap.mu.unlock()
	return json_arr(out), ''
}

fn (mut s ApiServer) handle_get_quick_info_at_position(params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	sf := snap.source_file(file_name) or { return 'null', '' }
	offset := extract_api_offset(params, sf)
	return provide_quick_info_obj_json(mut snap, file_name, offset, s.manager.encoding), ''
}

fn (mut s ApiServer) handle_get_completions_at_position(params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	sf := snap.source_file(file_name) or { return '{"isIncomplete":false,"items":[]}', '' }
	offset := extract_api_offset(params, sf)
	lp := offset_to_lsp_pos(sf.text, &sf.line_map, offset, s.manager.encoding)
	return provide_completions_json(mut snap, file_name, lp, s.manager.encoding), ''
}

fn (mut s ApiServer) handle_get_definition_at_position(params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	sf := snap.source_file(file_name) or { return 'null', '' }
	offset := extract_api_offset(params, sf)
	lp := offset_to_lsp_pos(sf.text, &sf.line_map, offset, s.manager.encoding)
	return provide_definition_json(mut snap, file_name, lp, s.manager.encoding), ''
}

fn (mut s ApiServer) handle_get_references_at_position(params tsmod.JsonValue) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	sf := snap.source_file(file_name) or { return '[]', '' }
	offset := extract_api_offset(params, sf)
	lp := offset_to_lsp_pos(sf.text, &sf.line_map, offset, s.manager.encoding)
	return provide_references_json(mut snap, file_name, lp, true, s.manager.encoding), ''
}

fn (mut s ApiServer) handle_emit_file(params tsmod.JsonValue, write_to_fs bool) (string, string) {
	resolved := s.resolve_snap_and_file(params) or { return '', 'snapshot not found' }
	mut snap := resolved.snap
	file_name := resolved.file_name
	defer {
		s.manager.release_snapshot(snap.id)
	}
	sf := snap.source_file(file_name) or { return '', 'source file not found: ${file_name}' }
	snap.mu.lock()
	resolver := emit.EmitResolver(checker.new_checker_emit_resolver(snap.chk, sf.file_id))
	mut opts := snap.prog.options.clone()
	if write_to_fs {
		opts.no_emit = .ts_false
	}
	eres := emit.emit_file(sf, &opts, resolver, .all, snap.prog.common_source_dir)
	snap.mu.unlock()

	mut emitted_jsons := []string{cap: eres.emitted_files.len}
	for ef in eres.emitted_files {
		if write_to_fs {
			s.manager.overlay.write_file(ef.file_name, ef.text) or {}
		}
		emitted_jsons << json_obj([
			JsonField{'fileName', json_str(ef.file_name)},
			JsonField{'text', json_str(ef.text)},
		])
	}
	return json_obj([
		JsonField{'emitSkipped', json_bool(eres.emit_skipped)},
		JsonField{'emittedFiles', json_arr(emitted_jsons)},
	]), ''
}
