module m7_lsp_acceptance

import os
import src.fs
import src.lsp
import src.module as tsmod

struct LspHarness {
mut:
	srv &lsp.MemoryTransport
	cli &lsp.MemoryTransport
	th  thread int
}

fn make_lsp_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel_m7_lsp_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

fn start_inproc_lsp(cwd string) &LspHarness {
	mut srv_tr, cli_tr := lsp.new_memory_duplex()
	th := spawn fn [mut srv_tr, cwd] () int {
		return lsp.run_lsp_with_transport(mut srv_tr, fs.new_os_fs(), lsp.LspRunOptions{
			current_dir: cwd
		})
	}()
	return &LspHarness{
		srv: srv_tr
		cli: cli_tr
		th: th
	}
}

fn send_raw_frame(mut tr lsp.Transport, body string) {
	lsp.write_lsp_payload(mut tr, body) or { panic(err) }
}

fn recv_until_response(mut tr lsp.Transport, id int, mut notifs []lsp.RpcMessage) lsp.RpcMessage {
	for {
		msg := lsp.read_rpc_message(mut tr) or { panic(err) }
		if msg.is_response() && msg.id.num == id {
			return msg
		}
		notifs << msg
	}
	return lsp.RpcMessage{}
}

fn test_lsp_framing_split_and_concatenated_frames() {
	mut srv_tr, mut cli_tr := lsp.new_memory_duplex()
	defer {
		cli_tr.close()
		srv_tr.close()
	}

	msg1 := '{"jsonrpc":"2.0","id":1,"method":"ping"}'
	msg2 := '{"jsonrpc":"2.0","id":2,"method":"echo","params":{"ok":true}}'
	frame1 := 'Content-Length: ${msg1.len}\r\n\r\n${msg1}'
	frame2 := 'Content-Length: ${msg2.len}\r\nContent-Type: application/vscode-jsonrpc; charset=utf-8\r\n\r\n${msg2}'

	// 1. Write two concatenated frames in one transport write
	cli_tr.write_bytes((frame1 + frame2).bytes()) or { panic(err) }

	got1 := lsp.read_lsp_payload(mut srv_tr) or { panic(err) }
	got2 := lsp.read_lsp_payload(mut srv_tr) or { panic(err) }
	assert got1 == msg1
	assert got2 == msg2

	// 2. Write a third frame split across header, separator, and body chunks
	msg3 := '{"jsonrpc":"2.0","id":3,"method":"textDocument/hover","params":{"line":0}}'
	frame3 := 'Content-Length: ${msg3.len}\r\n\r\n${msg3}'
	chunk_points := [0, 8, 18, 25, 42, frame3.len]
	for i in 0 .. chunk_points.len - 1 {
		cli_tr.write_bytes(frame3[chunk_points[i]..chunk_points[i + 1]].bytes()) or { panic(err) }
	}

	got3 := lsp.read_lsp_payload(mut srv_tr) or { panic(err) }
	assert got3 == msg3
}

fn test_lsp_lifecycle_errors_capabilities_and_exit_codes() {
	tmp := make_lsp_temp_dir('lifecycle')
	defer {
		os.rmdir_all(tmp) or {}
	}
	root_uri := lsp.path_to_uri(tmp)

	// Session A: pre-init rejection, parse error, unknown method, capabilities, shutdown({}), exit -> 0
	mut h := start_inproc_lsp(tmp)
	mut notifs := []lsp.RpcMessage{}

	// Pre-initialize request must fail with -32002 (ServerNotInitialized)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":1,"method":"textDocument/hover","params":{}}')
	r_pre := recv_until_response(mut h.cli, 1, mut notifs)
	assert r_pre.has_error
	assert r_pre.err_code == lsp.err_server_not_initialized

	// Initialize request -> verify declared server capabilities
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"processId":42,"rootUri":${lsp.json_str(root_uri)},"capabilities":{}}}')
	r_init := recv_until_response(mut h.cli, 2, mut notifs)
	assert !r_init.has_error
	caps := r_init.result.get('capabilities') or { panic('missing capabilities') }
	for cap_key in [
		'textDocumentSync',
		'hoverProvider',
		'completionProvider',
		'definitionProvider',
		'typeDefinitionProvider',
		'referencesProvider',
		'renameProvider',
		'signatureHelpProvider',
		'documentSymbolProvider',
		'workspaceSymbolProvider',
		'codeActionProvider',
		'semanticTokensProvider',
		'inlayHintProvider',
		'diagnosticProvider',
	] {
		assert caps.get(cap_key) != none, 'expected capability ${cap_key}'
	}

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"initialized","params":{}}')

	// Invalid JSON frame -> -32700 ParseError (null id)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":99,"broken":')
	parse_err := lsp.read_rpc_message(mut h.cli) or { panic(err) }
	assert parse_err.has_error
	assert parse_err.err_code == lsp.err_parse_error

	// Unknown method -> -32601 MethodNotFound
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":3,"method":"kestrel/doesNotExist","params":{}}')
	r_unk := recv_until_response(mut h.cli, 3, mut notifs)
	assert r_unk.has_error
	assert r_unk.err_code == lsp.err_method_not_found

	// Shutdown with explicit empty params {} -> null result, then exit -> code 0
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":4,"method":"shutdown","params":{}}')
	r_shut_obj := recv_until_response(mut h.cli, 4, mut notifs)
	assert !r_shut_obj.has_error
	assert r_shut_obj.result.kind == .null_kind

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"exit"}')
	h.cli.close()
	exit_a := h.th.wait()
	assert exit_a == 0

	// Session B: shutdown with omitted params -> exit -> code 0
	mut hb := start_inproc_lsp(tmp)
	mut notifs_b := []lsp.RpcMessage{}
	send_raw_frame(mut hb.cli, '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}')
	_ = recv_until_response(mut hb.cli, 1, mut notifs_b)
	send_raw_frame(mut hb.cli, '{"jsonrpc":"2.0","id":2,"method":"shutdown"}')
	r_shut_omitted := recv_until_response(mut hb.cli, 2, mut notifs_b)
	assert !r_shut_omitted.has_error
	assert r_shut_omitted.result.kind == .null_kind
	send_raw_frame(mut hb.cli, '{"jsonrpc":"2.0","method":"exit"}')
	hb.cli.close()
	exit_b := hb.th.wait()
	assert exit_b == 0

	// Session C: exit WITHOUT shutdown -> code 1
	mut hc := start_inproc_lsp(tmp)
	mut notifs_c := []lsp.RpcMessage{}
	send_raw_frame(mut hc.cli, '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}')
	_ = recv_until_response(mut hc.cli, 1, mut notifs_c)
	send_raw_frame(mut hc.cli, '{"jsonrpc":"2.0","method":"exit"}')
	hc.cli.close()
	exit_c := hc.th.wait()
	assert exit_c == 1
}

fn test_lsp_utf16_incremental_sync_and_all_language_features() {
	tmp := make_lsp_temp_dir('features')
	defer {
		os.rmdir_all(tmp) or {}
	}

	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"target":"es2022","module":"esnext","skipLibCheck":true,"lib":["es5"]}}\n') or {
		panic(err)
	}

	models_path := fs.combine_paths(tmp, 'models.ts')
	service_path := fs.combine_paths(tmp, 'service.ts')
	consumer_path := fs.combine_paths(tmp, 'consumer.ts')

	// Include surrogate-pair emoji 🚀 (2 UTF-16 code units, 4 UTF-8 bytes) before identifiers!
	models_text := [
		'export interface Widget {',
		'  id: number;',
		'  label: string;',
		'}',
		'/** Compute total price for widgets */',
		'export function calcPrice(count: number, unit: number): number {',
		'  return count * unit;',
		'}',
		'export const defaultWidget: Widget = { id: 1, label: "🚀" };',
		'export const sharedToken = 42;',
		'',
	].join('\n')

	// Line 2 has `const prefix = "🚀";` before `export const total` — testing UTF-16 column handling
	service_text := [
		'import { Widget, calcPrice } from "./models";',
		'const w: Widget = { id: 7, label: "gear" };',
		'const tag = "🚀"; export const total: number = calcPrice(3, w.id);',
		'',
	].join('\n')

	consumer_text := [
		'export const importedLater = sharedToken + 1;',
		'',
	].join('\n')

	os.write_file(models_path, models_text) or { panic(err) }
	os.write_file(service_path, service_text) or { panic(err) }
	os.write_file(consumer_path, consumer_text) or { panic(err) }

	root_uri := lsp.path_to_uri(tmp)
	models_uri := lsp.path_to_uri(models_path)
	service_uri := lsp.path_to_uri(service_path)
	consumer_uri := lsp.path_to_uri(consumer_path)

	mut h := start_inproc_lsp(tmp)
	mut notifs := []lsp.RpcMessage{}

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":1,"rootUri":${lsp.json_str(root_uri)},"capabilities":{}}}')
	_ = recv_until_response(mut h.cli, 1, mut notifs)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"initialized","params":{}}')

	// Open all 3 files
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":${lsp.json_str(models_uri)},"languageId":"typescript","version":1,"text":${lsp.json_str(models_text)}}}}')
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":${lsp.json_str(service_uri)},"languageId":"typescript","version":1,"text":${lsp.json_str(service_text)}}}}')
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":${lsp.json_str(consumer_uri)},"languageId":"typescript","version":1,"text":${lsp.json_str(consumer_text)}}}}')

	// Pull diagnostic on service.ts (clean) and consumer.ts (TS2304 on sharedToken)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":2,"method":"textDocument/diagnostic","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}}}}')
	d_clean := recv_until_response(mut h.cli, 2, mut notifs)
	assert (d_clean.result.get('items') or { tsmod.JsonValue{} }).elements.len == 0

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":3,"method":"textDocument/diagnostic","params":{"textDocument":{"uri":${lsp.json_str(consumer_uri)}}}}')
	d_err := recv_until_response(mut h.cli, 3, mut notifs)
	assert (d_err.result.get('items') or { tsmod.JsonValue{} }).elements.len >= 1

	// Service line 2 (0-based):
	// `const tag = "🚀"; export const total: number = calcPrice(3, w.id);`
	//  01234567890123 45 678901234567890123456789012345678901234567890123
	// Notice 🚀 is UTF-16 len 2 at cols 13..15, so `;` is 16, `export` starts at 18,
	// `total` at 31, `number` at 38, `calcPrice` at 47, `3` at 57, `w` at 60.
	// Hover on `calcPrice` (line 2, UTF-16 character 48)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":10,"method":"textDocument/hover","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":48}}}')
	r_hover := recv_until_response(mut h.cli, 10, mut notifs)
	assert !r_hover.has_error
	hover_s := lsp.json_value_to_string(r_hover.result)
	assert hover_s.contains('calcPrice')
	assert hover_s.contains('number')

	// Definition on `calcPrice` -> models.ts
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":11,"method":"textDocument/definition","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":48}}}')
	r_def := recv_until_response(mut h.cli, 11, mut notifs)
	assert lsp.json_value_to_string(r_def.result).contains('models.ts')

	// TypeDefinition on `w` (line 2, UTF-16 character 60) -> Widget in models.ts
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":12,"method":"textDocument/typeDefinition","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":60}}}')
	r_tdef := recv_until_response(mut h.cli, 12, mut notifs)
	assert lsp.json_value_to_string(r_tdef.result).contains('models.ts')

	// References on `calcPrice` (with declaration & without declaration)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":13,"method":"textDocument/references","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":48},"context":{"includeDeclaration":true}}}')
	r_refs_inc := recv_until_response(mut h.cli, 13, mut notifs)
	assert r_refs_inc.result.elements.len >= 3

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":14,"method":"textDocument/references","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":48},"context":{"includeDeclaration":false}}}')
	r_refs_exc := recv_until_response(mut h.cli, 14, mut notifs)
	assert r_refs_exc.result.elements.len < r_refs_inc.result.elements.len

	// PrepareRename & Rename on `calcPrice` -> edits span models.ts and service.ts
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":15,"method":"textDocument/prepareRename","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":48}}}')
	r_prep := recv_until_response(mut h.cli, 15, mut notifs)
	assert lsp.json_value_to_string(r_prep.result).contains('calcPrice')

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":16,"method":"textDocument/rename","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":48},"newName":"computeTotal"}}')
	r_ren := recv_until_response(mut h.cli, 16, mut notifs)
	ren_s := lsp.json_value_to_string(r_ren.result)
	assert ren_s.contains('models.ts')
	assert ren_s.contains('service.ts')
	assert ren_s.contains('computeTotal')

	// Completion & completionItem/resolve
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":17,"method":"textDocument/completion","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":50}}}')
	r_comp := recv_until_response(mut h.cli, 17, mut notifs)
	assert lsp.json_value_to_string(r_comp.result).contains('calcPrice')

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":18,"method":"completionItem/resolve","params":{"label":"calcPrice","kind":3,"data":{"file":${lsp.json_str(service_path)},"label":"calcPrice"}}}')
	r_cresol := recv_until_response(mut h.cli, 18, mut notifs)
	assert lsp.json_value_to_string(r_cresol.result).contains('Compute total price')

	// SignatureHelp inside `calcPrice(3, w.id)` at second arg `w` (col 60)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":19,"method":"textDocument/signatureHelp","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"position":{"line":2,"character":60}}}')
	r_sig := recv_until_response(mut h.cli, 19, mut notifs)
	sig_s := lsp.json_value_to_string(r_sig.result)
	assert sig_s.contains('count: number')
	assert sig_s.contains('unit: number')

	// DocumentSymbol & WorkspaceSymbol
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":20,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":${lsp.json_str(models_uri)}}}}')
	r_dsym := recv_until_response(mut h.cli, 20, mut notifs)
	dsym_s := lsp.json_value_to_string(r_dsym.result)
	assert dsym_s.contains('Widget') && dsym_s.contains('calcPrice')

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":21,"method":"workspace/symbol","params":{"query":"calcPrice"}}')
	r_wsym := recv_until_response(mut h.cli, 21, mut notifs)
	assert lsp.json_value_to_string(r_wsym.result).contains('calcPrice')

	// CodeAction auto-import quick fix in consumer.ts
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":22,"method":"textDocument/codeAction","params":{"textDocument":{"uri":${lsp.json_str(consumer_uri)}},"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":40}},"context":{"diagnostics":[]}}}')
	r_ca := recv_until_response(mut h.cli, 22, mut notifs)
	ca_s := lsp.json_value_to_string(r_ca.result)
	assert ca_s.contains('sharedToken') && ca_s.contains('quickfix')

	// SemanticTokens & InlayHint (non-identifier literal `3` in `calcPrice(3, w.id)` produces `count:` hint)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":23,"method":"textDocument/semanticTokens/full","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}}}}')
	r_sem := recv_until_response(mut h.cli, 23, mut notifs)
	sem_data := (r_sem.result.get('data') or { tsmod.JsonValue{} }).elements
	assert sem_data.len > 0 && sem_data.len % 5 == 0

	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":24,"method":"textDocument/inlayHint","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}},"range":{"start":{"line":0,"character":0},"end":{"line":4,"character":0}}}}')
	r_inlay := recv_until_response(mut h.cli, 24, mut notifs)
	assert r_inlay.result.kind == .array_kind
	assert lsp.json_value_to_string(r_inlay.result).contains('count:')

	// Incremental UTF-16 didChange AFTER the 🚀 surrogate pair on line 2:
	// Replace `number` (cols 38..44 in UTF-16) with `string` -> produces TS2322 whose range starts after 🚀
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":${lsp.json_str(service_uri)},"version":2},"contentChanges":[{"range":{"start":{"line":2,"character":38},"end":{"line":2,"character":44}},"text":"string"}]}}')
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":25,"method":"textDocument/diagnostic","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}}}}')
	r_bad := recv_until_response(mut h.cli, 25, mut notifs)
	bad_items := (r_bad.result.get('items') or { tsmod.JsonValue{} }).elements
	assert bad_items.len == 1
	// Diagnostic on `total` should report UTF-16 character >= 31 (accounting for 2-unit 🚀)
	diag_rng := bad_items[0].get('range') or { panic('missing range') }
	diag_start := diag_rng.get('start') or { panic('missing start') }
	assert (diag_start.get('line') or { tsmod.JsonValue{} }).num_val == 2.0
	assert (diag_start.get('character') or { tsmod.JsonValue{} }).num_val >= 31.0

	// Incremental UTF-16 didChange replacing `string` (cols 38..44) back with `number`, plus replacing emoji 🚀 (cols 13..15) with `ok`
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":${lsp.json_str(service_uri)},"version":3},"contentChanges":[{"range":{"start":{"line":2,"character":38},"end":{"line":2,"character":44}},"text":"number"},{"range":{"start":{"line":2,"character":13},"end":{"line":2,"character":15}},"text":"ok"}]}}')
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":26,"method":"textDocument/diagnostic","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}}}}')
	r_fixed := recv_until_response(mut h.cli, 26, mut notifs)
	assert (r_fixed.result.get('items') or { tsmod.JsonValue{} }).elements.len == 0

	// Confirm publishDiagnostics notifications arrived across open/edit lifecycle
	assert notifs.any(it.method == 'textDocument/publishDiagnostics')

	// didSave + didClose + clean shutdown/exit
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}}}}')
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":${lsp.json_str(service_uri)}}}}')
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","id":27,"method":"shutdown","params":{}}')
	_ = recv_until_response(mut h.cli, 27, mut notifs)
	send_raw_frame(mut h.cli, '{"jsonrpc":"2.0","method":"exit"}')
	h.cli.close()
	exit_code := h.th.wait()
	assert exit_code == 0
}
