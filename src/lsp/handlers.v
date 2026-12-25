module lsp

import ast
import fs
import module as tsmod

pub struct LspServer {
pub mut:
	transport         Transport
	manager           &SnapshotManager
	initialized       bool
	init_requested    bool
	shutdown_received bool
	exit_code         int = 1
	should_exit       bool
}

pub fn new_lsp_server(tr Transport, base_fs fs.VFS, current_dir string, lib_dir string) &LspServer {
	return &LspServer{
		transport: tr
		manager:   new_snapshot_manager(base_fs, current_dir, lib_dir)
	}
}

pub fn (mut s LspServer) free() {
	if !isnil(s.manager) {
		s.manager.free()
	}
}

pub fn (mut s LspServer) handle_message(msg RpcMessage) {
	if msg.method == '' {
		return
	}

	// Lifecycle enforcement before initialize
	if !s.init_requested && msg.method != 'initialize' && msg.method != 'exit' {
		if msg.is_request() {
			write_rpc_error(mut s.transport, msg.id, err_server_not_initialized, 'server not initialized') or {}
		}
		return
	}

	if msg.is_notification() {
		s.handle_notification(msg)
		return
	}

	if msg.is_request() {
		s.handle_request(msg)
	}
}

fn (mut s LspServer) handle_notification(msg RpcMessage) {
	match msg.method {
		'initialized' {
			s.initialized = true
		}
		'exit' {
			s.exit_code = if s.shutdown_received { 0 } else { 1 }
			s.should_exit = true
		}
		'$/cancelRequest', '$/setTrace', 'workspace/didChangeConfiguration' {
			// Accepted cleanly
		}
		'textDocument/didOpen' {
			if td := msg.params.get('textDocument') {
				uri := if uv := td.get('uri') { uv.as_string() } else { '' }
				lang := if lv := td.get('languageId') { lv.as_string() } else { 'typescript' }
				ver := if vv := td.get('version') { i32(vv.num_val) } else { i32(1) }
				txt := if tv := td.get('text') { tv.as_string() } else { '' }
				if uri != '' {
					path := s.manager.open_document(uri, lang, ver, txt)
					s.publish_diagnostics_for(uri, path, ver)
				}
			}
		}
		'textDocument/didChange' {
			if td := msg.params.get('textDocument') {
				uri := if uv := td.get('uri') { uv.as_string() } else { '' }
				ver := if vv := td.get('version') { i32(vv.num_val) } else { i32(0) }
				changes_val := msg.params.get('contentChanges') or { tsmod.JsonValue{} }
				changes := parse_content_changes(changes_val)
				if uri != '' {
					path := s.manager.change_document(uri, ver, changes)
					s.publish_diagnostics_for(uri, path, ver)
				}
			}
		}
		'textDocument/didSave' {
			if td := msg.params.get('textDocument') {
				uri := if uv := td.get('uri') { uv.as_string() } else { '' }
				opt_txt := if tv := msg.params.get('text') {
					?string(tv.as_string())
				} else {
					none
				}
				if uri != '' {
					path := s.manager.save_document(uri, opt_txt)
					s.publish_diagnostics_for(uri, path, none)
				}
			}
		}
		'textDocument/didClose' {
			if td := msg.params.get('textDocument') {
				uri := if uv := td.get('uri') { uv.as_string() } else { '' }
				if uri != '' {
					s.manager.close_document(uri)
					// Clear diagnostics on close
					params_json := json_obj([
						JsonField{'uri', json_str(uri)},
						JsonField{'diagnostics', '[]'},
					])
					write_rpc_notification(mut s.transport, 'textDocument/publishDiagnostics',
						params_json) or {}
				}
			}
		}
		'workspace/didChangeWatchedFiles' {
			s.manager.on_watched_files_changed()
			// Re-publish diagnostics for open documents
			s.manager.mu.lock()
			docs := s.manager.open_docs.values()
			s.manager.mu.unlock()
			for doc in docs {
				s.publish_diagnostics_for(doc.uri, doc.path, doc.version)
			}
		}
		else {}
	}
}

fn (mut s LspServer) publish_diagnostics_for(uri string, path string, version ?i32) {
	mut snap := s.manager.acquire_snapshot(path)
	defer {
		s.manager.release_snapshot(snap.id)
	}
	diags := snap.get_file_diagnostics(path)
	sf := snap.source_file(path) or { unsafe { &ast.SourceFileData(nil) } }
	params_json := publish_diagnostics_params_json(uri, version, diags, sf, s.manager.encoding)
	write_rpc_notification(mut s.transport, 'textDocument/publishDiagnostics', params_json) or {}
}

fn (mut s LspServer) handle_request(msg RpcMessage) {
	match msg.method {
		'initialize' {
			res := s.handle_initialize(msg.params)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'shutdown' {
			s.shutdown_received = true
			s.exit_code = 0
			write_rpc_response(mut s.transport, msg.id, 'null') or {}
		}
		'textDocument/diagnostic' {
			uri := extract_td_uri(msg.params)
			if uri == '' {
				write_rpc_error(mut s.transport, msg.id, err_invalid_params, 'missing textDocument.uri') or {}
				return
			}
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			diags := snap.get_file_diagnostics(path)
			sf := snap.source_file(path) or { unsafe { &ast.SourceFileData(nil) } }
			res := pull_diagnostics_report_json(diags, sf, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/hover' {
			uri, pos := extract_td_uri_and_pos(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_hover_json_with_format(mut snap, path, pos, s.manager.encoding,
				s.manager.hover_format)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/definition' {
			uri, pos := extract_td_uri_and_pos(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_definition_json(mut snap, path, pos, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/typeDefinition' {
			uri, pos := extract_td_uri_and_pos(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_type_definition_json(mut snap, path, pos, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/references' {
			uri, pos := extract_td_uri_and_pos(msg.params)
			mut include_decl := true
			if ctx := msg.params.get('context') {
				if inc := ctx.get('includeDeclaration') {
					include_decl = inc.as_bool()
				}
			}
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_references_json(mut snap, path, pos, include_decl, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/prepareRename' {
			uri, pos := extract_td_uri_and_pos(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_prepare_rename_json(mut snap, path, pos, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/rename' {
			uri, pos := extract_td_uri_and_pos(msg.params)
			new_name := if nv := msg.params.get('newName') { nv.as_string() } else { '' }
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_rename_json(mut snap, path, pos, new_name, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/completion' {
			uri, pos := extract_td_uri_and_pos(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_completions_json(mut snap, path, pos, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'completionItem/resolve' {
			mut snap := s.manager.acquire_snapshot('')
			res := resolve_completion_item_json(mut snap, msg.params)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/signatureHelp' {
			uri, pos := extract_td_uri_and_pos(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_signature_help_json(mut snap, path, pos, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/documentSymbol' {
			uri := extract_td_uri(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_document_symbols_json(mut snap, path, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'workspace/symbol' {
			query := if qv := msg.params.get('query') { qv.as_string() } else { '' }
			mut snap := s.manager.acquire_snapshot('')
			res := provide_workspace_symbols_json(mut snap, query, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/codeAction' {
			uri := extract_td_uri(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_code_actions_json(mut snap, path, uri, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/semanticTokens/full' {
			uri := extract_td_uri(msg.params)
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_semantic_tokens_full_json(mut snap, path, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		'textDocument/inlayHint' {
			uri := extract_td_uri(msg.params)
			rng := if rv := msg.params.get('range') {
				parse_lsp_range(rv)
			} else {
				LspRange{
					start: LspPosition{0, 0}
					end:   LspPosition{1000000, 0}
				}
			}
			path := uri_to_path(uri)
			mut snap := s.manager.acquire_snapshot(path)
			res := provide_inlay_hints_json(mut snap, path, rng, s.manager.encoding)
			s.manager.release_snapshot(snap.id)
			write_rpc_response(mut s.transport, msg.id, res) or {}
		}
		else {
			write_rpc_error(mut s.transport, msg.id, err_method_not_found, 'method not found: ${msg.method}') or {}
		}
	}
}

fn (mut s LspServer) handle_initialize(params tsmod.JsonValue) string {
	s.init_requested = true

	// Determine workspace root
	mut root_dir := ''
	if ru := params.get('rootUri') {
		if ru.kind == .string_kind && ru.str_val != '' {
			root_dir = uri_to_path(ru.str_val)
		}
	}
	if root_dir == '' {
		if rp := params.get('rootPath') {
			if rp.kind == .string_kind && rp.str_val != '' {
				root_dir = fs.normalize_path(rp.str_val)
			}
		}
	}
	if root_dir == '' {
		if wfs := params.get('workspaceFolders') {
			if wfs.kind == .array_kind && wfs.elements.len > 0 {
				if u := wfs.elements[0].get('uri') {
					if u.kind == .string_kind && u.str_val != '' {
						root_dir = uri_to_path(u.str_val)
					}
				}
			}
		}
	}
	if root_dir != '' {
		s.manager.set_current_dir(root_dir)
	}

	// Negotiate position encoding (default utf-16; use utf-8 only if client explicitly lists utf-8 first or exclusively)
	// and hover contentFormat (default plaintext unless client prefers markdown).
	mut enc := PositionEncoding.utf16
	mut hover_fmt := HoverFormat.plaintext
	if caps := params.get('capabilities') {
		if gen := caps.get('general') {
			if pe := gen.get('positionEncodings') {
				if pe.kind == .array_kind && pe.elements.len > 0 {
					if pe.elements[0].as_string() == 'utf-8' {
						enc = .utf8
					}
				}
			}
		}
		if td := caps.get('textDocument') {
			if hv := td.get('hover') {
				if cf := hv.get('contentFormat') {
					if cf.kind == .array_kind {
						for el in cf.elements {
							kind := el.as_string().to_lower()
							if kind == 'markdown' {
								hover_fmt = .markdown
								break
							} else if kind == 'plaintext' {
								hover_fmt = .plaintext
								break
							}
						}
					}
				}
			}
		}
	}
	s.manager.encoding = enc
	s.manager.hover_format = hover_fmt
	enc_str := if enc == .utf8 { 'utf-8' } else { 'utf-16' }

	mut token_types_json := []string{cap: semantic_token_types.len}
	for t in semantic_token_types {
		token_types_json << json_str(t)
	}
	mut token_mods_json := []string{cap: semantic_token_modifiers.len}
	for m in semantic_token_modifiers {
		token_mods_json << json_str(m)
	}

	caps_json := json_obj([
		JsonField{'positionEncoding', json_str(enc_str)},
		JsonField{'textDocumentSync', json_obj([
			JsonField{'openClose', 'true'},
			JsonField{'change', '2'},
			JsonField{'save', json_obj([JsonField{'includeText', 'false'}])},
		])},
		JsonField{'hoverProvider', 'true'},
		JsonField{'completionProvider', json_obj([
			JsonField{'resolveProvider', 'true'},
			JsonField{'triggerCharacters', json_arr([json_str('.'), json_str('"'), json_str("'"),
				json_str('`'), json_str('/'), json_str('@'), json_str('<'), json_str('#')])},
		])},
		JsonField{'signatureHelpProvider', json_obj([
			JsonField{'triggerCharacters', json_arr([json_str('('), json_str(','), json_str('<')])},
			JsonField{'retriggerCharacters', json_arr([json_str(')')])},
		])},
		JsonField{'definitionProvider', 'true'},
		JsonField{'typeDefinitionProvider', 'true'},
		JsonField{'referencesProvider', 'true'},
		JsonField{'documentSymbolProvider', 'true'},
		JsonField{'workspaceSymbolProvider', 'true'},
		JsonField{'codeActionProvider', json_obj([
			JsonField{'codeActionKinds', json_arr([json_str('quickfix'),
				json_str('source.organizeImports'), json_str('source.fixAll')])},
		])},
		JsonField{'renameProvider', json_obj([
			JsonField{'prepareProvider', 'true'},
		])},
		JsonField{'inlayHintProvider', 'true'},
		JsonField{'semanticTokensProvider', json_obj([
			JsonField{'legend', json_obj([
				JsonField{'tokenTypes', json_arr(token_types_json)},
				JsonField{'tokenModifiers', json_arr(token_mods_json)},
			])},
			JsonField{'full', 'true'},
		])},
		JsonField{'diagnosticProvider', json_obj([
			JsonField{'interFileDependencies', 'true'},
			JsonField{'workspaceDiagnostics', 'false'},
		])},
	])

	return json_obj([
		JsonField{'capabilities', caps_json},
		JsonField{'serverInfo', json_obj([
			JsonField{'name', json_str('kestrel')},
			JsonField{'version', json_str('7.2.0-kestrel')},
		])},
	])
}

fn extract_td_uri(params tsmod.JsonValue) string {
	if td := params.get('textDocument') {
		if uv := td.get('uri') {
			return uv.as_string()
		}
	}
	return ''
}

fn extract_td_uri_and_pos(params tsmod.JsonValue) (string, LspPosition) {
	uri := extract_td_uri(params)
	pos := if pv := params.get('position') {
		parse_lsp_position(pv)
	} else {
		LspPosition{}
	}
	return uri, pos
}
