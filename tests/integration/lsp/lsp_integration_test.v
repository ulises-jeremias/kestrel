module lsp_integration_test

import net.unix
import os
import src.fs
import src.lsp
import src.module as tsmod
import src.program
import time

fn make_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel_lsp_int_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

fn find_kestrel_binary(tmp string) string {
	candidates := [
		fs.combine_paths(os.getwd(), 'build/kestrel'),
		fs.combine_paths(os.getwd(), 'kestrel'),
	]
	for c in candidates {
		if os.is_file(c) {
			return c
		}
	}
	built := fs.combine_paths(tmp, 'kestrel_bin')
	mut p := os.new_process('v')
	p.set_args(['-o', built, 'src/'])
	p.set_redirect_stdio()
	p.run()
	p.wait()
	assert p.code == 0, p.stderr_slurp()
	return built
}

fn lsp_send(mut tr lsp.Transport, msg string) {
	lsp.write_lsp_payload(mut tr, msg) or { panic(err) }
}

fn lsp_recv_until_id(mut tr lsp.Transport, id int, mut notifs []lsp.RpcMessage) lsp.RpcMessage {
	for {
		msg := lsp.read_rpc_message(mut tr) or { panic(err) }
		if msg.is_response() && msg.id.num == id {
			return msg
		}
		notifs << msg
	}
	return lsp.RpcMessage{}
}

fn test_lsp_inproc_all_features_and_20_edits() {
	tmp := make_temp_dir('inproc_all')
	defer {
		os.rmdir_all(tmp) or {}
	}
	a_path := fs.combine_paths(tmp, 'a.ts')
	b_path := fs.combine_paths(tmp, 'b.ts')
	c_path := fs.combine_paths(tmp, 'c.ts')
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"target":"es2022","module":"esnext","skipLibCheck":true,"lib":["es5"]}}\n') or {
		panic(err)
	}
	a_text := 'export interface User {\n  id: number;\n  name: string;\n}\n/** Greets a user */\nexport function greet(u: User): string {\n  return u.name;\n}\nexport const helperVal = 99;\n'
	b_text := 'import { greet, User } from "./a";\nconst u: User = { id: 1, name: "kestrel" };\nexport const msg: string = greet(u);\n'
	c_text := 'export const missingUse = helperVal + 1;\n'
	os.write_file(a_path, a_text) or { panic(err) }
	os.write_file(b_path, b_text) or { panic(err) }
	os.write_file(c_path, c_text) or { panic(err) }

	root_uri := lsp.path_to_uri(tmp)
	a_uri := lsp.path_to_uri(a_path)
	b_uri := lsp.path_to_uri(b_path)
	c_uri := lsp.path_to_uri(c_path)

	mut srv_tr, mut cli_tr := lsp.new_memory_duplex()
	th := spawn fn [mut srv_tr, tmp] () int {
		return lsp.run_lsp_with_transport(mut srv_tr, fs.new_os_fs(), lsp.LspRunOptions{
			current_dir: tmp
		})
	}()

	mut notifs := []lsp.RpcMessage{}

	// 1. Request before initialize returns ServerNotInitialized (-32002)
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":1,"method":"shutdown"}')
	pre_init := lsp_recv_until_id(mut cli_tr, 1, mut notifs)
	assert pre_init.has_error
	assert pre_init.err_code == lsp.err_server_not_initialized

	// 2. initialize & initialized
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"processId":1,"rootUri":"${root_uri}","capabilities":{}}}')
	init_resp := lsp_recv_until_id(mut cli_tr, 2, mut notifs)
	assert !init_resp.has_error
	assert init_resp.result.get('capabilities') != none
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"initialized","params":{}}')

	// 3. didOpen a.ts, b.ts, c.ts -> publishDiagnostics notifications
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"${a_uri}","languageId":"typescript","version":1,"text":${lsp.json_str(a_text)}}}}')
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"${b_uri}","languageId":"typescript","version":1,"text":${lsp.json_str(b_text)}}}}')
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"${c_uri}","languageId":"typescript","version":1,"text":${lsp.json_str(c_text)}}}}')

	// 4. Hover on `greet` in b.ts (line 2, col 28) -> defaults to plaintext when markdown not requested
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":3,"method":"textDocument/hover","params":{"textDocument":{"uri":"${b_uri}"},"position":{"line":2,"character":28}}}')
	hover_resp := lsp_recv_until_id(mut cli_tr, 3, mut notifs)
	assert !hover_resp.has_error
	hover_contents := hover_resp.result.get('contents') or { tsmod.JsonValue{} }
	assert (hover_contents.get('kind') or { tsmod.JsonValue{} }).as_string() == 'plaintext'
	hover_str := lsp.json_value_to_string(hover_resp.result)
	assert hover_str.contains('greet')
	assert hover_str.contains('string')

	// 5. Definition & TypeDefinition on `greet` / `u` -> returns Location[] matching tsgo
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":4,"method":"textDocument/definition","params":{"textDocument":{"uri":"${b_uri}"},"position":{"line":2,"character":28}}}')
	def_resp := lsp_recv_until_id(mut cli_tr, 4, mut notifs)
	assert def_resp.result.kind == .array_kind
	assert def_resp.result.elements.len == 1
	def_str := lsp.json_value_to_string(def_resp.result)
	assert def_str.contains('a.ts')

	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":5,"method":"textDocument/typeDefinition","params":{"textDocument":{"uri":"${b_uri}"},"position":{"line":2,"character":33}}}')
	tdef_resp := lsp_recv_until_id(mut cli_tr, 5, mut notifs)
	assert tdef_resp.result.kind == .array_kind
	tdef_str := lsp.json_value_to_string(tdef_resp.result)
	assert tdef_str.contains('a.ts')

	// 6. References & PrepareRename & Rename on `greet`
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":6,"method":"textDocument/references","params":{"textDocument":{"uri":"${b_uri}"},"position":{"line":2,"character":28},"context":{"includeDeclaration":true}}}')
	refs_resp := lsp_recv_until_id(mut cli_tr, 6, mut notifs)
	assert refs_resp.result.elements.len >= 3

	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":7,"method":"textDocument/prepareRename","params":{"textDocument":{"uri":"${b_uri}"},"position":{"line":2,"character":28}}}')
	prep_resp := lsp_recv_until_id(mut cli_tr, 7, mut notifs)
	assert lsp.json_value_to_string(prep_resp.result).contains('greet')

	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":8,"method":"textDocument/rename","params":{"textDocument":{"uri":"${b_uri}"},"position":{"line":2,"character":28},"newName":"welcome"}}')
	ren_resp := lsp_recv_until_id(mut cli_tr, 8, mut notifs)
	ren_str := lsp.json_value_to_string(ren_resp.result)
	assert ren_str.contains('a.ts')
	assert ren_str.contains('b.ts')
	assert ren_str.contains('welcome')

	// 7. Completion & Resolve (`u.` at end or global `greet`)
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":9,"method":"textDocument/completion","params":{"textDocument":{"uri":"${b_uri}"},"position":{"line":2,"character":30}}}')
	comp_resp := lsp_recv_until_id(mut cli_tr, 9, mut notifs)
	assert lsp.json_value_to_string(comp_resp.result).contains('greet')

	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":10,"method":"completionItem/resolve","params":{"label":"greet","kind":3,"data":{"file":${lsp.json_str(b_path)},"label":"greet"}}}')
	res_resp := lsp_recv_until_id(mut cli_tr, 10, mut notifs)
	assert lsp.json_value_to_string(res_resp.result).contains('Greets a user')

	// 8. SignatureHelp inside `greet(u)` at col 33
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":11,"method":"textDocument/signatureHelp","params":{"textDocument":{"uri":"${b_uri}"},"position":{"line":2,"character":33}}}')
	sig_resp := lsp_recv_until_id(mut cli_tr, 11, mut notifs)
	assert lsp.json_value_to_string(sig_resp.result).contains('u: User')

	// 9. DocumentSymbol & WorkspaceSymbol
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":12,"method":"textDocument/documentSymbol","params":{"textDocument":{"uri":"${a_uri}"}}}')
	dsym_resp := lsp_recv_until_id(mut cli_tr, 12, mut notifs)
	assert lsp.json_value_to_string(dsym_resp.result).contains('greet')

	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":13,"method":"workspace/symbol","params":{"query":"User"}}')
	wsym_resp := lsp_recv_until_id(mut cli_tr, 13, mut notifs)
	assert lsp.json_value_to_string(wsym_resp.result).contains('User')

	// 10. CodeAction auto-import quickfix in c.ts (TS2304 helperVal)
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":14,"method":"textDocument/codeAction","params":{"textDocument":{"uri":"${c_uri}"},"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":30}},"context":{"diagnostics":[]}}}')
	ca_resp := lsp_recv_until_id(mut cli_tr, 14, mut notifs)
	assert lsp.json_value_to_string(ca_resp.result).contains('helperVal')

	// 11. SemanticTokens & InlayHints
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":15,"method":"textDocument/semanticTokens/full","params":{"textDocument":{"uri":"${b_uri}"}}}')
	sem_resp := lsp_recv_until_id(mut cli_tr, 15, mut notifs)
	assert (sem_resp.result.get('data') or { tsmod.JsonValue{} }).elements.len > 0

	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":16,"method":"textDocument/inlayHint","params":{"textDocument":{"uri":"${b_uri}"},"range":{"start":{"line":0,"character":0},"end":{"line":5,"character":0}}}}')
	inlay_resp := lsp_recv_until_id(mut cli_tr, 16, mut notifs)
	assert inlay_resp.result.kind == .array_kind

	// 12. 20 sequential didChange edits (alternating valid/error + incremental range edits)
	for step in 0 .. 20 {
		ver := step + 2
		if step % 2 == 0 {
			bad := 'import { greet, User } from "./a";\nconst u: User = { id: ${step}, name: "k" };\nexport const msg: number = greet(u);\n'
			lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"${b_uri}","version":${ver}},"contentChanges":[{"text":${lsp.json_str(bad)}}]}}')
			lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":${100 + step},"method":"textDocument/diagnostic","params":{"textDocument":{"uri":"${b_uri}"}}}')
			dr := lsp_recv_until_id(mut cli_tr, 100 + step, mut notifs)
			items := (dr.result.get('items') or { tsmod.JsonValue{} }).elements
			assert items.len >= 1
		} else {
			// Incremental range change: replace `number` with `string` on line 2 (cols 18..24)
			lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"${b_uri}","version":${ver}},"contentChanges":[{"range":{"start":{"line":2,"character":18},"end":{"line":2,"character":24}},"text":"string"}]}}')
			lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":${100 + step},"method":"textDocument/diagnostic","params":{"textDocument":{"uri":"${b_uri}"}}}')
			dr := lsp_recv_until_id(mut cli_tr, 100 + step, mut notifs)
			items := (dr.result.get('items') or { tsmod.JsonValue{} }).elements
			assert items.len == 0
		}
	}

	// Verify publishDiagnostics notifications were emitted
	assert notifs.any(it.method == 'textDocument/publishDiagnostics')

	// 13. didSave, didClose, shutdown (with omitted params), exit -> 0
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"textDocument/didSave","params":{"textDocument":{"uri":"${b_uri}"}}}')
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"textDocument/didClose","params":{"textDocument":{"uri":"${b_uri}"}}}')
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":999,"method":"shutdown"}')
	shut := lsp_recv_until_id(mut cli_tr, 999, mut notifs)
	assert !shut.has_error
	assert shut.result.kind == .null_kind
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"exit"}')
	cli_tr.close()
	exit_code := th.wait()
	assert exit_code == 0
}

fn test_lsp_exit_without_shutdown_returns_1() {
	tmp := make_temp_dir('exit_1')
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut srv_tr, mut cli_tr := lsp.new_memory_duplex()
	th := spawn fn [mut srv_tr, tmp] () int {
		return lsp.run_lsp_with_transport(mut srv_tr, fs.new_os_fs(), lsp.LspRunOptions{
			current_dir: tmp
		})
	}()
	mut notifs := []lsp.RpcMessage{}
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}')
	_ = lsp_recv_until_id(mut cli_tr, 1, mut notifs)
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"exit"}')
	cli_tr.close()
	exit_code_1 := th.wait()
	assert exit_code_1 == 1
}

fn test_lsp_hover_markdown_negotiation() {
	tmp := make_temp_dir('hover_md')
	defer {
		os.rmdir_all(tmp) or {}
	}
	a_path := fs.combine_paths(tmp, 'a.ts')
	a_text := 'export const count: number = 7;\n'
	os.write_file(a_path, a_text) or { panic(err) }
	a_uri := lsp.path_to_uri(a_path)

	mut srv_tr, mut cli_tr := lsp.new_memory_duplex()
	th := spawn fn [mut srv_tr, tmp] () int {
		return lsp.run_lsp_with_transport(mut srv_tr, fs.new_os_fs(), lsp.LspRunOptions{
			current_dir: tmp
		})
	}()
	mut notifs := []lsp.RpcMessage{}
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{"textDocument":{"hover":{"contentFormat":["markdown","plaintext"]}}}}}')
	_ = lsp_recv_until_id(mut cli_tr, 1, mut notifs)
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"initialized","params":{}}')
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":${lsp.json_str(a_uri)},"languageId":"typescript","version":1,"text":${lsp.json_str(a_text)}}}}')
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":${lsp.json_str(a_uri)}},"position":{"line":0,"character":13}}}')
	hr := lsp_recv_until_id(mut cli_tr, 2, mut notifs)
	hc := hr.result.get('contents') or { tsmod.JsonValue{} }
	assert (hc.get('kind') or { tsmod.JsonValue{} }).as_string() == 'markdown'
	assert (hc.get('value') or { tsmod.JsonValue{} }).as_string().contains('```typescript')
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","id":3,"method":"shutdown"}')
	_ = lsp_recv_until_id(mut cli_tr, 3, mut notifs)
	lsp_send(mut cli_tr, '{"jsonrpc":"2.0","method":"exit"}')
	cli_tr.close()
	exit_md := th.wait()
	assert exit_md == 0
}

fn test_api_msgpack_and_async_and_callbackfs_and_pipe() {
	tmp := make_temp_dir('api_modes')
	defer {
		os.rmdir_all(tmp) or {}
	}
	idx_path := fs.combine_paths(tmp, 'index.ts')
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"noEmit":false,"outDir":"./dist","skipLibCheck":true}}\n') or {
		panic(err)
	}
	os.write_file(idx_path, 'export function double(n: number): number { return n * 2; }\nexport const bad: string = double(3);\n') or {
		panic(err)
	}

	// 1. In-process MessagePack RPC + CallbackFS virtual file
	mut srv_tr, mut cli_tr := lsp.new_memory_duplex()
	th := spawn fn [mut srv_tr, tmp] () int {
		return lsp.run_api_with_transport(mut srv_tr, fs.new_os_fs(), lsp.ApiRunOptions{
			current_dir: tmp
			callbacks: ['readFile', 'fileExists']
		}) or { return 1 }
	}()

	// Helper to send msgpack request and handle optional CallbackFS calls from server
	virt_path := fs.combine_paths(tmp, 'virtual.ts')
	call_api := fn [mut cli_tr, virt_path] (method string, payload string) lsp.MsgPackTuple {
		lsp.write_msgpack_tuple_str(mut cli_tr, .request, method, payload) or { panic(err) }
		for {
			tup := lsp.read_msgpack_tuple(mut cli_tr) or { panic(err) }
			if tup.msg_type == .call {
				if tup.method == 'readFile' && tup.payload_str().contains('virtual.ts') {
					lsp.write_msgpack_tuple_str(mut cli_tr, .call_response, tup.method,
						'{"content":"export const virt: number = \\"oops\\";\\n"}') or { panic(err) }
				} else if tup.method == 'fileExists' && tup.payload_str().contains('virtual.ts') {
					lsp.write_msgpack_tuple_str(mut cli_tr, .call_response, tup.method,
						'true') or { panic(err) }
				} else {
					lsp.write_msgpack_tuple_str(mut cli_tr, .call_response, tup.method,
						'null') or { panic(err) }
				}
				continue
			}
			return tup
		}
		return lsp.MsgPackTuple{}
	}

	r_echo := call_api('echo', '"kestrel"')
	assert r_echo.msg_type == .response && r_echo.payload_str() == '"kestrel"'

	r_cfg := call_api('configure', '{"compilerOptions":{"strict":true,"skipLibCheck":true}}')
	assert r_cfg.msg_type == .response

	r_open := call_api('openProject', '{"configFileName":"tsconfig.json"}')
	assert r_open.msg_type == .response
	assert r_open.payload_str().contains('index.ts')

	r_diags := call_api('getDiagnostics', '{"fileName":"index.ts"}')
	assert r_diags.msg_type == .response
	assert r_diags.payload_str().contains('2322')

	r_sym := call_api('getSymbolAtPosition', '{"fileName":"index.ts","position":16}')
	assert r_sym.msg_type == .response && r_sym.payload_str().contains('double')

	r_ty := call_api('getTypeAtPosition', '{"fileName":"index.ts","position":16}')
	assert r_ty.msg_type == .response && r_ty.payload_str().contains('number')

	r_qi := call_api('getQuickInfoAtPosition', '{"fileName":"index.ts","position":16}')
	assert r_qi.msg_type == .response && r_qi.payload_str().contains('function double')

	r_comp := call_api('getCompletionsAtPosition', '{"fileName":"index.ts","position":88}')
	assert r_comp.msg_type == .response && r_comp.payload_str().contains('double')

	r_def := call_api('getDefinitionAtPosition', '{"fileName":"index.ts","position":88}')
	assert r_def.msg_type == .response && r_def.payload_str().contains('index.ts')

	r_refs := call_api('getReferencesAtPosition', '{"fileName":"index.ts","position":16}')
	assert r_refs.msg_type == .response && r_refs.payload_str().contains('index.ts')

	r_emit := call_api('emitToString', '{"fileName":"index.ts"}')
	assert r_emit.msg_type == .response && r_emit.payload_str().contains('function double')

	// CallbackFS virtual file via updateSnapshot
	r_upd := call_api('updateSnapshot', '{"fileName":${lsp.json_str(virt_path)},"text":"export const virt: number = \\"oops\\";\\n"}')
	assert r_upd.msg_type == .response
	r_vdiags := call_api('getDiagnostics', '{"fileName":${lsp.json_str(virt_path)}}')
	assert r_vdiags.payload_str().contains('2322')

	r_close := call_api('closeProject', '{"configFileName":"tsconfig.json"}')
	assert r_close.msg_type == .response

	cli_tr.close()
	th_exit := th.wait()
	assert th_exit == 0

	// 2. Unix domain socket --pipe test for --api
	sock_path := fs.combine_paths(tmp, 'kestrel_api.sock')
	bin := find_kestrel_binary(tmp)
	mut proc := os.new_process(bin)
	proc.set_args(['--api', '--pipe', sock_path, '--cwd', tmp])
	proc.set_redirect_stdio()
	proc.run()
	defer {
		if proc.is_alive() {
			proc.signal_kill()
			proc.wait()
		}
	}
	mut conn := unsafe { &unix.StreamConn(nil) }
	for _ in 0 .. 50 {
		if os.exists(sock_path) {
			if c := unix.connect_stream(sock_path) {
				conn = c
				break
			}
		}
		time.sleep(20 * time.millisecond)
	}
	assert !isnil(conn), 'failed to connect to --api --pipe socket'
	frame := lsp.encode_msgpack_tuple(.request, 'ping', ''.bytes())
	conn.write(frame) or { panic(err) }
	mut rbuf := []u8{len: 128}
	nr := conn.read(mut rbuf) or { panic(err) }
	assert rbuf[..nr].bytestr().contains('pong')
	conn.close() or {}
	proc.wait()
}

fn test_inproc_api_session_and_200_edit_memory_stability() {
	tmp := make_temp_dir('mem_200')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"noEmit":true,"skipLibCheck":true,"lib":["es5"]}}\n') or {
		panic(err)
	}
	app_path := fs.combine_paths(tmp, 'app.ts')

	mut api := lsp.new_api_session(fs.new_os_fs(), tmp, '')
	defer {
		api.free()
	}

	sid0 := api.set_file(app_path, 'export const a: number = 1;\n', 1)
	api.release_snapshot(sid0)
	assert api.get_diagnostics(app_path).len == 0
	assert api.get_type_at_position(app_path, 13) == 'number'
	assert api.get_quick_info_at_position(app_path, 13).contains('const a: number')

	// Warmup 10 edits before taking RSS baseline
	for i in 0 .. 10 {
		sid := api.set_file(app_path, 'export const a: number = ${i};\nexport function fn(x: number): number { return x + ${i}; }\n',
			i + 2)
		_ = api.get_diagnostics(app_path)
		api.release_snapshot(sid)
	}
	rss_start := program.read_process_memory_bytes()

	for i in 0 .. 200 {
		txt := if i % 2 == 0 {
			'export const a: number = ${i};\nexport function fn(x: number): number { return x + ${i}; }\n'
		} else {
			'export const a: string = ${i};\nexport function fn(x: number): number { return x + ${i}; }\n'
		}
		sid := api.set_file(app_path, txt, i + 20)
		diags := api.get_diagnostics(app_path)
		if i % 2 == 0 {
			assert diags.len == 0
		} else {
			assert diags.len == 1 && diags[0].code == 2322
		}
		api.release_snapshot(sid)
	}
	rss_end := program.read_process_memory_bytes()
	delta_mib := if rss_end > rss_start {
		f64(rss_end - rss_start) / (1024.0 * 1024.0)
	} else {
		0.0
	}
	eprintln('[M7 200-edit stability] rss_start=${rss_start / 1024}K rss_end=${rss_end / 1024}K delta=${delta_mib:.2f} MiB')
	$if !race ? && gc_boehm ? {
		assert delta_mib < 24.0, 'memory grew excessively across 200 edits: ${delta_mib:.2f} MiB'
	}
}

fn test_lsp_es2022_100_edit_rss_and_lib_directive_fallback() {
	tmp := make_temp_dir('es2022_100')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"target":"es2022","module":"esnext"}}\n') or {
		panic(err)
	}
	a_path := fs.combine_paths(tmp, 'a.ts')
	b_path := fs.combine_paths(tmp, 'b.ts')
	os.write_file(a_path, 'export interface User { id: number; name: string }\nexport function greet(u: User): string { return u.name; }\n') or {
		panic(err)
	}
	os.write_file(b_path, "import { greet } from './a';\nexport const msg: string = greet({ id: 1, name: 'kestrel' });\n") or {
		panic(err)
	}

	mut mgr := lsp.new_snapshot_manager(fs.new_os_fs(), tmp, '')
	defer {
		mgr.free()
	}
	a_uri := lsp.path_to_uri(a_path)
	b_uri := lsp.path_to_uri(b_path)
	mgr.open_document(a_uri, 'typescript', 1, os.read_file(a_path) or { '' })
	mgr.open_document(b_uri, 'typescript', 1, os.read_file(b_path) or { '' })

	mut s_warm := mgr.acquire_snapshot(b_path)
	assert s_warm.get_file_diagnostics(b_path).len == 0
	// Keep s_warm pinned across an edit to verify ref-counted CachedLibBaseline safety
	mgr.change_document(b_uri, 2, [
		lsp.ContentChangeEvent{
			text: "import { greet } from './a';\nexport const msg: number = greet({ id: 0, name: 'pin' });\n"
		},
	])
	mut s_next := mgr.acquire_snapshot(b_path)
	assert s_next.get_file_diagnostics(b_path).len == 1
	assert s_warm.get_file_diagnostics(b_path).len == 0
	mgr.release_snapshot(s_warm.id)
	mgr.release_snapshot(s_next.id)

	mem_start := program.read_process_memory_bytes()
	for i in 0 .. 100 {
		txt := "import { greet } from './a';\nexport const msg: ${if i % 2 == 0 { 'string' } else { 'number' }} = greet({ id: ${i}, name: 'k${i}' });\n"
		mgr.change_document(b_uri, i32(i + 3), [lsp.ContentChangeEvent{
			text: txt
		}])
		mut s := mgr.acquire_snapshot(b_path)
		diags := s.get_file_diagnostics(b_path)
		if i % 2 == 0 {
			assert diags.len == 0
		} else {
			assert diags.len == 1 && diags[0].code == 2322
		}
		mgr.release_snapshot(s.id)
	}
	mem_end := program.read_process_memory_bytes()
	delta_mib := if mem_end > mem_start {
		f64(mem_end - mem_start) / (1024.0 * 1024.0)
	} else {
		0.0
	}
	eprintln('[Wave8 es2022 100-edit] mem_start=${mem_start / 1024}K mem_end=${mem_end / 1024}K delta=${delta_mib:.2f} MiB')
	$if !race ? && gc_boehm ? {
		assert delta_mib < 12.0, 'es2022 snapshot memory grew excessively across 100 edits: ${delta_mib:.2f} MiB'
	}

	// Verify /// <reference lib="..." /> triggers clean full-program fallback without breaking baseline
	mgr.change_document(b_uri, 200, [
		lsp.ContentChangeEvent{
			text: '/// <reference lib="es2022" />\nexport const p: Promise<number> = Promise.resolve(42);\n'
		},
	])
	mut s_ref := mgr.acquire_snapshot(b_path)
	assert s_ref.get_file_diagnostics(b_path).len == 0
	mgr.release_snapshot(s_ref.id)
}

fn test_subprocess_lsp_stdio_and_api_async_smoke() {
	tmp := make_temp_dir('subproc_smoke')
	defer {
		os.rmdir_all(tmp) or {}
	}
	bin := find_kestrel_binary(tmp)
	py_script := '
import json, struct, subprocess, sys
bin_path = sys.argv[1]
wd = sys.argv[2]

# 1. --lsp --stdio
p = subprocess.Popen([bin_path, "--lsp", "--stdio"], cwd=wd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def send_lsp(m):
    b = json.dumps(m).encode()
    p.stdin.write(f"Content-Length: {len(b)}\\r\\n\\r\\n".encode() + b)
    p.stdin.flush()
def recv_lsp():
    headers = {}
    while True:
        line = p.stdout.readline().decode().strip()
        if not line: break
        k, _, v = line.partition(":")
        headers[k.lower()] = v.strip()
    return json.loads(p.stdout.read(int(headers["content-length"])).decode())

send_lsp({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":"file://"+wd}})
r1 = recv_lsp()
assert "capabilities" in r1["result"], r1
send_lsp({"jsonrpc":"2.0","method":"initialized","params":{}})
send_lsp({"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file://"+wd+"/t.ts","languageId":"typescript","version":1,"text":"export const x: number = \\"bad\\";"}}})
n1 = recv_lsp()
assert n1["method"] == "textDocument/publishDiagnostics" and len(n1["params"]["diagnostics"]) == 1, n1
send_lsp({"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":"file://"+wd+"/t.ts"},"position":{"line":0,"character":13}}})
r2 = recv_lsp()
assert "number" in r2["result"]["contents"]["value"], r2
send_lsp({"jsonrpc":"2.0","id":3,"method":"shutdown"})
r3 = recv_lsp()
assert r3["result"] is None, r3
send_lsp({"jsonrpc":"2.0","method":"exit"})
p.stdin.close()
assert p.wait(timeout=5) == 0

# 2. --api (MessagePack)
p2 = subprocess.Popen([bin_path, "--api", "--cwd", wd], cwd=wd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
msg = b"\\x93\\x01\\xc4\\x04echo\\xc4\\x09\\"kestrel\\""
p2.stdin.write(msg); p2.stdin.flush()
assert p2.stdout.read(1) == b"\\x93"
assert p2.stdout.read(1) == b"\\x04"
mlen = p2.stdout.read(2)[1]
assert p2.stdout.read(mlen) == b"echo"
plen = p2.stdout.read(2)[1]
assert p2.stdout.read(plen) == b"\\"kestrel\\""
p2.stdin.close()
assert p2.wait(timeout=5) == 0

# 3. --api --async (JSON-RPC)
p3 = subprocess.Popen([bin_path, "--api", "--async", "--cwd", wd], cwd=wd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
b3 = json.dumps({"jsonrpc":"2.0","id":7,"method":"echo","params":"kestrel"}).encode()
p3.stdin.write(f"Content-Length: {len(b3)}\\r\\n\\r\\n".encode() + b3); p3.stdin.flush()
h3 = {}
while True:
    l = p3.stdout.readline().decode().strip()
    if not l: break
    k, _, v = l.partition(":"); h3[k.lower()] = v.strip()
r_async = json.loads(p3.stdout.read(int(h3["content-length"])).decode())
assert r_async["result"] == "kestrel", r_async
p3.stdin.close()
assert p3.wait(timeout=5) == 0
print("SUBPROC_OK")
'
	py_file := fs.combine_paths(tmp, 'smoke.py')
	os.write_file(py_file, py_script) or { panic(err) }
	mut sp := os.new_process('python3')
	sp.set_args([py_file, bin, tmp])
	sp.set_redirect_stdio()
	sp.run()
	stdout_txt := sp.stdout_slurp()
	stderr_txt := sp.stderr_slurp()
	sp.wait()
	assert sp.code == 0, stdout_txt + '\n' + stderr_txt
	assert stdout_txt.contains('SUBPROC_OK'), stdout_txt
}
