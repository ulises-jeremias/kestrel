module m7_lsp_acceptance

import net.unix
import os
import src.fs
import src.lsp
import src.module as tsmod
import time

struct CallbackRecorder {
mut:
	calls []string
}

fn make_api_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel_m7_api_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

fn test_callbackfs_three_state_and_validation() {
	tmp := make_api_temp_dir('cbfs')
	defer {
		os.rmdir_all(tmp) or {}
	}
	disk_file := fs.combine_paths(tmp, 'on_disk.ts')
	shadow_file := fs.combine_paths(tmp, 'shadowed.ts')
	virt_file := fs.combine_paths(tmp, 'virtual_only.ts')
	virt_dir := fs.combine_paths(tmp, 'virt_dir')
	os.write_file(disk_file, 'export const fromDisk = 1;\n') or { panic(err) }
	os.write_file(shadow_file, 'export const shadowed = 2;\n') or { panic(err) }

	// Invalid callback name must error
	if _ := lsp.new_callback_fs(fs.new_os_fs(), ['readFile', 'notARealCallback']) {
		assert false, 'expected error for invalid callback name'
	}

	mut cbfs := lsp.new_callback_fs(fs.new_os_fs(), [
		'readFile',
		'fileExists',
		'directoryExists',
		'getAccessibleEntries',
		'realpath',
	]) or { panic(err) }

	mut rec := &CallbackRecorder{}
	cbfs.set_call_fn(fn [mut rec, disk_file, shadow_file, virt_file, virt_dir] (method string, params_json string) !string {
		rec.calls << '${method}:${params_json}'
		if method == 'readFile' {
			if params_json.contains(virt_file) {
				return '{"content":"export const fromVirt = true;\\n"}'
			}
			if params_json.contains(shadow_file) {
				// State 2: explicit {"content": null} hides underlying disk file
				return '{"content":null}'
			}
			if params_json.contains(disk_file) {
				// State 3: null falls back to underlying VFS
				return 'null'
			}
			return 'null'
		}
		if method == 'fileExists' {
			if params_json.contains(virt_file) {
				return 'true'
			}
			if params_json.contains(shadow_file) {
				return 'false'
			}
			return 'null'
		}
		if method == 'directoryExists' {
			if params_json.contains(virt_dir) {
				return 'true'
			}
			return 'null'
		}
		if method == 'getAccessibleEntries' {
			if params_json.contains(virt_dir) {
				return '{"files":["alpha.ts","beta.ts"],"directories":["sub"]}'
			}
			return 'null'
		}
		if method == 'realpath' {
			if params_json.contains(virt_file) {
				return lsp.json_str(virt_dir + '/real_virtual.ts')
			}
			return 'null'
		}
		return 'null'
	})

	// 3-state read_file checks
	virt_content := cbfs.read_file(virt_file) or { panic('virt_file missing') }
	assert virt_content.contains('fromVirt = true')

	if _ := cbfs.read_file(shadow_file) {
		assert false, 'explicit {"content":null} should suppress disk file'
	}

	disk_content := cbfs.read_file(disk_file) or { panic('disk_file missing') }
	assert disk_content.contains('fromDisk = 1')

	// file_exists, directory_exists, get_accessible_entries, realpath
	assert cbfs.file_exists(virt_file)
	assert !cbfs.file_exists(shadow_file)
	assert cbfs.file_exists(disk_file)

	assert cbfs.directory_exists(virt_dir)
	assert cbfs.directory_exists(tmp)

	entries := cbfs.get_accessible_entries(virt_dir)
	assert 'alpha.ts' in entries.files && 'beta.ts' in entries.files
	assert 'sub' in entries.directories

	assert cbfs.realpath(virt_file) == virt_dir + '/real_virtual.ts'
	assert rec.calls.len >= 8
}

fn call_msgpack_api(mut cli lsp.Transport, method string, payload string, virt_path string, virt_dir string) lsp.MsgPackTuple {
	lsp.write_msgpack_tuple_str(mut cli, .request, method, payload) or { panic(err) }
	for {
		tup := lsp.read_msgpack_tuple(mut cli) or { panic(err) }
		if tup.msg_type == .call {
			p := tup.payload_str()
			match tup.method {
				'readFile' {
					if p.contains(virt_path) {
						lsp.write_msgpack_tuple_str(mut cli, .call_response, tup.method,
							'{"content":"export const vnum: number = 7;\\n"}') or { panic(err) }
					} else {
						lsp.write_msgpack_tuple_str(mut cli, .call_response, tup.method,
							'null') or { panic(err) }
					}
				}
				'fileExists' {
					if p.contains(virt_path) {
						lsp.write_msgpack_tuple_str(mut cli, .call_response, tup.method,
							'true') or { panic(err) }
					} else {
						lsp.write_msgpack_tuple_str(mut cli, .call_response, tup.method,
							'null') or { panic(err) }
					}
				}
				'directoryExists' {
					if p.contains(virt_dir) {
						lsp.write_msgpack_tuple_str(mut cli, .call_response, tup.method,
							'true') or { panic(err) }
					} else {
						lsp.write_msgpack_tuple_str(mut cli, .call_response, tup.method,
							'null') or { panic(err) }
					}
				}
				'getAccessibleEntries' {
					lsp.write_msgpack_tuple_str(mut cli, .call_response, tup.method,
						'null') or { panic(err) }
				}
				'realpath' {
					lsp.write_msgpack_tuple_str(mut cli, .call_response, tup.method,
						'null') or { panic(err) }
				}
				else {
					lsp.write_msgpack_tuple_str(mut cli, .call_error, tup.method,
						'"unsupported callback"') or { panic(err) }
				}
			}
			continue
		}
		return tup
	}
	return lsp.MsgPackTuple{}
}

fn test_api_msgpack_and_async_jsonrpc_modes() {
	tmp := make_api_temp_dir('api_both')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"noEmit":false,"outDir":"./dist","skipLibCheck":true,"lib":["es5"]}}\n') or {
		panic(err)
	}
	main_ts := fs.combine_paths(tmp, 'main.ts')
	os.write_file(main_ts, 'export interface Box { value: number; }\nexport function makeBox(v: number): Box { return { value: v }; }\nexport const errBox: string = makeBox(5);\n') or {
		panic(err)
	}
	virt_path := fs.combine_paths(tmp, 'virtual_mod.ts')
	virt_dir := fs.combine_paths(tmp, 'virtual_dir')

	// 1. MessagePack tuple wire check + full ApiServer RPC round-trip with callbacks
	raw_encoded := lsp.encode_msgpack_tuple(.request, 'ping', '{}'.bytes())
	assert raw_encoded[0] == 0x93

	mut srv_mp, mut cli_mp := lsp.new_memory_duplex()
	th_mp := spawn fn [mut srv_mp, tmp] () int {
		return lsp.run_api_with_transport(mut srv_mp, fs.new_os_fs(), lsp.ApiRunOptions{
			current_dir: tmp
			async_mode:  false
			callbacks:   ['readFile', 'fileExists', 'directoryExists', 'getAccessibleEntries',
				'realpath']
		}) or { return 1 }
	}()

	r_ping := call_msgpack_api(mut cli_mp, 'ping', '""', virt_path, virt_dir)
	assert r_ping.msg_type == .response && r_ping.payload_str().contains('pong')

	r_echo := call_msgpack_api(mut cli_mp, 'echo', '{"hello":"world"}', virt_path, virt_dir)
	assert r_echo.msg_type == .response && r_echo.payload_str().contains('world')

	r_init := call_msgpack_api(mut cli_mp, 'initialize', '{}', virt_path, virt_dir)
	assert r_init.msg_type == .response

	r_cfg := call_msgpack_api(mut cli_mp, 'configure', '{"compilerOptions":{"strict":true,"skipLibCheck":true}}',
		virt_path, virt_dir)
	assert r_cfg.msg_type == .response

	r_open := call_msgpack_api(mut cli_mp, 'openProject', '{"configFileName":"tsconfig.json"}',
		virt_path, virt_dir)
	assert r_open.msg_type == .response && r_open.payload_str().contains('main.ts')

	r_diag := call_msgpack_api(mut cli_mp, 'getDiagnostics', '{"fileName":"main.ts"}',
		virt_path, virt_dir)
	assert r_diag.msg_type == .response && r_diag.payload_str().contains('2322')

	r_sym := call_msgpack_api(mut cli_mp, 'getSymbolAtPosition', '{"fileName":"main.ts","position":57}',
		virt_path, virt_dir)
	assert r_sym.msg_type == .response && r_sym.payload_str().contains('makeBox')

	r_ty := call_msgpack_api(mut cli_mp, 'getTypeAtPosition', '{"fileName":"main.ts","position":57}',
		virt_path, virt_dir)
	assert r_ty.msg_type == .response && r_ty.payload_str().contains('Box')

	r_qi := call_msgpack_api(mut cli_mp, 'getQuickInfoAtPosition', '{"fileName":"main.ts","position":57}',
		virt_path, virt_dir)
	assert r_qi.msg_type == .response && r_qi.payload_str().contains('function makeBox')

	r_comp := call_msgpack_api(mut cli_mp, 'getCompletionsAtPosition', '{"fileName":"main.ts","position":137}',
		virt_path, virt_dir)
	assert r_comp.msg_type == .response && r_comp.payload_str().contains('makeBox')

	r_def := call_msgpack_api(mut cli_mp, 'getDefinitionAtPosition', '{"fileName":"main.ts","position":137}',
		virt_path, virt_dir)
	assert r_def.msg_type == .response && r_def.payload_str().contains('main.ts')

	r_refs := call_msgpack_api(mut cli_mp, 'getReferencesAtPosition', '{"fileName":"main.ts","position":57}',
		virt_path, virt_dir)
	assert r_refs.msg_type == .response && r_refs.payload_str().contains('main.ts')

	r_emit := call_msgpack_api(mut cli_mp, 'emitToString', '{"fileName":"main.ts"}',
		virt_path, virt_dir)
	assert r_emit.msg_type == .response && r_emit.payload_str().contains('function makeBox')

	// Update virtual file and check diagnostics, then unknown method error tuple
	r_upd := call_msgpack_api(mut cli_mp, 'updateSnapshot', '{"fileName":${lsp.json_str(virt_path)},"text":"export const vnum: number = \\"bad\\";\\n"}',
		virt_path, virt_dir)
	assert r_upd.msg_type == .response
	r_vdiag := call_msgpack_api(mut cli_mp, 'getDiagnostics', '{"fileName":${lsp.json_str(virt_path)}}',
		virt_path, virt_dir)
	assert r_vdiag.msg_type == .response && r_vdiag.payload_str().contains('2322')

	r_bad_method := call_msgpack_api(mut cli_mp, 'noSuchApiMethod', '{}', virt_path, virt_dir)
	assert r_bad_method.msg_type == .error

	r_close := call_msgpack_api(mut cli_mp, 'closeProject', '{"configFileName":"tsconfig.json"}',
		virt_path, virt_dir)
	assert r_close.msg_type == .response

	cli_mp.close()
	mp_exit := th_mp.wait()
	assert mp_exit == 0

	// 2. --async JSON-RPC 2.0 mode via run_api_with_transport
	mut srv_as, mut cli_as := lsp.new_memory_duplex()
	th_as := spawn fn [mut srv_as, tmp] () int {
		return lsp.run_api_with_transport(mut srv_as, fs.new_os_fs(), lsp.ApiRunOptions{
			current_dir: tmp
			async_mode:  true
			callbacks:   ['readFile', 'fileExists']
		}) or { return 1 }
	}()

	call_async := fn [mut cli_as] (id int, method string, params string) lsp.RpcMessage {
		lsp.write_lsp_payload(mut cli_as, '{"jsonrpc":"2.0","id":${id},"method":${lsp.json_str(method)},"params":${params}}') or {
			panic(err)
		}
		for {
			m := lsp.read_rpc_message(mut cli_as) or { panic(err) }
			if m.is_request() {
				// Answer server CallbackFS request with null fallback
				lsp.write_rpc_response(mut cli_as, m.id, 'null') or { panic(err) }
				continue
			}
			if m.is_response() && m.id.num == id {
				return m
			}
		}
		return lsp.RpcMessage{}
	}

	ar_ping := call_async(1, 'ping', '{}')
	assert !ar_ping.has_error && lsp.json_value_to_string(ar_ping.result).contains('pong')

	ar_open := call_async(2, 'openProject', '{"configFileName":"tsconfig.json"}')
	assert !ar_open.has_error && lsp.json_value_to_string(ar_open.result).contains('main.ts')

	ar_diag := call_async(3, 'getDiagnostics', '{"fileName":"main.ts"}')
	assert !ar_diag.has_error && lsp.json_value_to_string(ar_diag.result).contains('2322')

	ar_unk := call_async(4, 'unknownAsyncMethod', '{}')
	assert ar_unk.has_error

	cli_as.close()
	as_exit := th_as.wait()
	assert as_exit == 0
}

fn test_inproc_api_session_lifecycle() {
	tmp := make_api_temp_dir('session')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"noEmit":false,"outDir":"./dist","skipLibCheck":true,"lib":["es5"]}}\n') or {
		panic(err)
	}
	app_ts := fs.combine_paths(tmp, 'app.ts')
	os.write_file(app_ts, 'export const initial = 1;\n') or { panic(err) }

	mut api := lsp.new_api_session(fs.new_os_fs(), tmp, '')
	defer {
		api.free()
	}
	api.configure(tsmod.CompilerOptions{
		strict:         .ts_true
		skip_lib_check: .ts_true
	})
	_ = api.open_project(fs.combine_paths(tmp, 'tsconfig.json'))

	s1 := api.set_file(app_ts, 'export function greet(who: string): string { return who; }\nexport const res: string = greet("hi");\n',
		1)
	api.release_snapshot(s1)
	assert api.get_diagnostics(app_ts).len == 0
	assert api.get_symbol_at_position(app_ts, 17) != none
	assert api.get_type_at_position(app_ts, 73).contains('string')
	assert api.get_quick_info_at_position(app_ts, 17).contains('function greet')
	assert api.get_definition_at_position(app_ts, 87).any(it.uri.contains('app.ts'))
	assert api.get_references_at_position(app_ts, 17, true).any(it.uri.contains('app.ts'))
	assert api.get_completions_at_position_json(app_ts, lsp.LspPosition{
		line:      1
		character: 29
	}).contains('greet')
	assert api.emit_file(app_ts).emitted_files.any(it.text.contains('function greet'))

	s2 := api.update_file(app_ts, [
		lsp.ContentChangeEvent{
			text: 'export function greet(who: string): string { return who; }\nexport const res: number = greet("hi");\n'
		},
	], 2)
	api.release_snapshot(s2)
	diags2 := api.get_diagnostics(app_ts)
	assert diags2.len == 1 && diags2[0].code == 2322

	s3 := api.remove_file(app_ts)
	api.release_snapshot(s3)
	api.close_project(fs.combine_paths(tmp, 'tsconfig.json'))
}

fn connect_unix_with_retry(sock_path string) ?&unix.StreamConn {
	for _ in 0 .. 100 {
		if os.exists(sock_path) {
			if c := unix.connect_stream(sock_path) {
				return c
			}
		}
		time.sleep(20 * time.millisecond)
	}
	assert false, 'timed out connecting to unix pipe ${sock_path}'
	return none
}

fn read_lsp_from_conn(mut conn unix.StreamConn) string {
	mut header_buf := []u8{}
	mut b := []u8{len: 1}
	for {
		n := conn.read(mut b) or { panic(err) }
		assert n == 1
		header_buf << b[0]
		if header_buf.len >= 4 && header_buf[header_buf.len - 4..].bytestr() == '\r\n\r\n' {
			break
		}
	}
	header_str := header_buf.bytestr()
	mut cl := -1
	for line in header_str.split('\r\n') {
		lower := line.to_lower()
		if lower.starts_with('content-length:') {
			cl = lower.all_after('content-length:').trim_space().int()
		}
	}
	assert cl >= 0
	mut body := []u8{len: cl}
	mut read_so_far := 0
	for read_so_far < cl {
		n := conn.read(mut body[read_so_far..]) or { panic(err) }
		assert n > 0
		read_so_far += n
	}
	return body.bytestr()
}

fn test_pipe_unix_socket_lifecycle_lsp_and_api() {
	tmp := make_api_temp_dir('pipes')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"noEmit":true,"skipLibCheck":true,"lib":["es5"]}}\n') or {
		panic(err)
	}

	// 1. --pipe Unix socket lifecycle for LSP server
	lsp_sock := fs.combine_paths(tmp, 'lsp.sock')
	th_lsp := spawn fn [tmp, lsp_sock] () int {
		return lsp.run_lsp_pipe(lsp.LspRunOptions{
			current_dir: tmp
			pipe_path:   lsp_sock
		}) or { return 99 }
	}()

	mut lsp_conn := connect_unix_with_retry(lsp_sock) or {
		panic('timed out connecting to unix pipe ${lsp_sock}')
	}
	init_body := '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"rootUri":${lsp.json_str(lsp.path_to_uri(tmp))}}}'
	lsp_conn.write('Content-Length: ${init_body.len}\r\n\r\n${init_body}'.bytes()) or { panic(err) }
	init_reply := read_lsp_from_conn(mut lsp_conn)
	assert init_reply.contains('capabilities')

	inited_body := '{"jsonrpc":"2.0","method":"initialized","params":{}}'
	lsp_conn.write('Content-Length: ${inited_body.len}\r\n\r\n${inited_body}'.bytes()) or {
		panic(err)
	}

	shut_body := '{"jsonrpc":"2.0","id":2,"method":"shutdown"}'
	lsp_conn.write('Content-Length: ${shut_body.len}\r\n\r\n${shut_body}'.bytes()) or { panic(err) }
	shut_reply := read_lsp_from_conn(mut lsp_conn)
	assert shut_reply.contains('"id":2')

	exit_body := '{"jsonrpc":"2.0","method":"exit"}'
	lsp_conn.write('Content-Length: ${exit_body.len}\r\n\r\n${exit_body}'.bytes()) or { panic(err) }
	lsp_conn.close() or {}
	lsp_pipe_exit := th_lsp.wait()
	assert lsp_pipe_exit == 0

	// 2. --pipe Unix socket lifecycle for API server (MessagePack)
	api_sock := fs.combine_paths(tmp, 'api.sock')
	th_api := spawn fn [tmp, api_sock] () int {
		return lsp.run_api_pipe(lsp.ApiRunOptions{
			current_dir: tmp
			pipe_path:   api_sock
		}) or { return 99 }
	}()

	mut api_conn := connect_unix_with_retry(api_sock) or {
		panic('timed out connecting to unix pipe ${api_sock}')
	}
	req := lsp.encode_msgpack_tuple(.request, 'ping', ''.bytes())
	api_conn.write(req) or { panic(err) }
	mut buf := []u8{len: 256}
	nr := api_conn.read(mut buf) or { panic(err) }
	assert buf[..nr].bytestr().contains('pong')
	api_conn.close() or {}
	api_pipe_exit := th_api.wait()
	assert api_pipe_exit == 0
}

fn snapshot_reader_worker(mut mgr lsp.SnapshotManager, file_path string, loops int) int {
	mut ok_reads := 0
	for i in 0 .. loops {
		mut snap := mgr.acquire_snapshot(file_path)
		fidx := snap.file_index(file_path)
		if fidx >= 0 {
			_ = snap.ensure_file_checked(fidx)
			_ = snap.get_file_diagnostics(file_path)
			_ = lsp.provide_hover_json(mut snap, file_path, lsp.LspPosition{
				line:      0
				character: 14
			}, .utf16)
			_ = lsp.provide_completions_json(mut snap, file_path, lsp.LspPosition{
				line:      1
				character: 25
			}, .utf16)
			ok_reads++
		}
		mgr.release_snapshot(snap.id)
		if i % 5 == 0 {
			time.sleep(1 * time.millisecond)
		}
	}
	return ok_reads
}

fn test_snapshot_manager_55_edits_and_concurrent_reads_race() {
	tmp := make_api_temp_dir('snap_race')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{"compilerOptions":{"strict":true,"noEmit":true,"skipLibCheck":true,"lib":["es5"]}}\n') or {
		panic(err)
	}
	doc_path := fs.combine_paths(tmp, 'doc.ts')
	doc_uri := lsp.path_to_uri(doc_path)
	initial_txt := 'export const prefix = "🚀";\nexport const val: number = 0;\n'
	os.write_file(doc_path, initial_txt) or { panic(err) }

	mut mgr := lsp.new_snapshot_manager(fs.new_os_fs(), tmp, '')
	defer {
		mgr.free()
	}
	_ = mgr.open_document(doc_uri, 'typescript', 1, initial_txt)

	mut readers := []thread int{}
	for _ in 0 .. 4 {
		readers << spawn snapshot_reader_worker(mut mgr, doc_path, 25)
	}

	// Perform 56 sequential edits (full + incremental UTF-16 edits) concurrently with reader threads
	for step in 0 .. 56 {
		ver := i32(step + 2)
		if step % 2 == 0 {
			txt := 'export const prefix = "🚀";\nexport const val: string = ${step};\n'
			_ = mgr.change_document(doc_uri, ver, [
				lsp.ContentChangeEvent{
					text: txt
				},
			])
			mut s := mgr.acquire_snapshot(doc_path)
			diags := s.get_file_diagnostics(doc_path)
			assert diags.len == 1 && diags[0].code == 2322
			mgr.release_snapshot(s.id)
		} else {
			// Incremental UTF-16 edit changing `string` back to `number` on line 1 (cols 18..24)
			_ = mgr.change_document(doc_uri, ver, [
				lsp.ContentChangeEvent{
					has_range: true
					range:     lsp.LspRange{
						start: lsp.LspPosition{
							line:      1
							character: 18
						}
						end:   lsp.LspPosition{
							line:      1
							character: 24
						}
					}
					text:      'number'
				},
			])
			mut s := mgr.acquire_snapshot(doc_path)
			diags := s.get_file_diagnostics(doc_path)
			assert diags.len == 0
			mgr.release_snapshot(s.id)
		}
	}

	for th in readers {
		count := th.wait()
		assert count == 25
	}
}
