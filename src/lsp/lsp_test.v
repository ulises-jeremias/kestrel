module lsp

import fs
import os

fn test_msgpack_tuple_roundtrip_all_sizes() {
	mut server, mut client := new_memory_duplex()
	defer {
		server.close()
		client.close()
	}

	// bin8 (<256)
	write_msgpack_tuple_str(mut client, .request, 'echo', '"hello"')!
	t1 := read_msgpack_tuple(mut server)!
	assert t1.msg_type == .request
	assert t1.method == 'echo'
	assert t1.payload_str() == '"hello"'

	// bin16 (256..65535)
	big_16 := 'x'.repeat(1024)
	write_msgpack_tuple_str(mut server, .response, 'loadProject', big_16)!
	t2 := read_msgpack_tuple(mut client)!
	assert t2.msg_type == .response
	assert t2.method == 'loadProject'
	assert t2.payload_str() == big_16

	// bin32 (>=65536)
	big_32 := 'y'.repeat(70000)
	write_msgpack_tuple_str(mut client, .call, 'readFile', big_32)!
	t3 := read_msgpack_tuple(mut server)!
	assert t3.msg_type == .call
	assert t3.method == 'readFile'
	assert t3.payload_str().len == 70000

	// 0xCC uint8 marker compatibility
	raw_u8 := [u8(0x93), 0xCC, u8(MsgPackType.call_response), 0xC4, 4, `t`, `e`, `s`, `t`, 0xC4,
		2, `o`, `k`]
	client.write_bytes(raw_u8)!
	t4 := read_msgpack_tuple(mut server)!
	assert t4.msg_type == .call_response
	assert t4.method == 'test'
	assert t4.payload_str() == 'ok'
}

fn test_lsp_content_length_framing_and_jsonrpc() {
	mut server, mut client := new_memory_duplex()
	defer {
		server.close()
		client.close()
	}

	write_lsp_payload(mut client, '{"jsonrpc":"2.0","id":42,"method":"shutdown"}')!
	msg := read_rpc_message(mut server)!
	assert msg.is_request()
	assert msg.id.num == 42
	assert msg.method == 'shutdown'
	assert msg.params.kind == .not_present

	write_rpc_response(mut server, msg.id, 'null')!
	resp := read_rpc_message(mut client)!
	assert resp.is_response()
	assert resp.id.num == 42
	assert resp.result.kind == .null_kind
}

fn test_incremental_content_changes_and_utf16_positions() {
	initial := 'const a = "😀";\nconst b: number = 1;\n'
	// Replace "1" on line 1, col 18..19 with "42"
	edited1 := apply_content_changes(initial, [
		ContentChangeEvent{
			has_range: true
			range:     LspRange{
				start: LspPosition{1, 18}
				end:   LspPosition{1, 19}
			}
			text:      '42'
		},
	], .utf16)
	assert edited1 == 'const a = "😀";\nconst b: number = 42;\n'

	// UTF-16 surrogate pair column check: "😀" takes 2 UTF-16 code units, so `";` is at col 13..15
	edited2 := apply_content_changes(edited1, [
		ContentChangeEvent{
			has_range: true
			range:     LspRange{
				start: LspPosition{0, 11}
				end:   LspPosition{0, 13}
			}
			text:      'hi'
		},
	], .utf16)
	assert edited2 == 'const a = "hi";\nconst b: number = 42;\n'
}

fn test_uri_and_path_roundtrip() {
	p := '/tmp/my workspace/hello world.ts'
	u := path_to_uri(p)
	assert u == 'file:///tmp/my%20workspace/hello%20world.ts'
	assert uri_to_path(u) == p
}

struct WriteLog {
mut:
	items []string
}

fn test_callback_fs_three_state_readfile_and_methods() {
	tmp := fs.normalize_path(os.join_path(os.temp_dir(), 'kestrel_cbf_${os.getpid()}'))
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	disk_file := fs.combine_paths(tmp, 'disk.ts')
	os.write_file(disk_file, 'export const fromDisk = 1;\n') or { panic(err) }

	mut cbfs := new_callback_fs(fs.new_os_fs(), ['readFile', 'fileExists', 'directoryExists',
		'getAccessibleEntries', 'realpath', 'writeFile'])!
	mut written_log := &WriteLog{}
	cbfs.set_call_fn(fn [mut written_log] (method string, params_json string) !string {
		match method {
			'readFile' {
				if params_json.contains('virtual.ts') {
					return '{"content":"export const v = 42;"}'
				}
				if params_json.contains('deleted.ts') {
					return '{"content":null}'
				}
				return 'null'
			}
			'fileExists' {
				if params_json.contains('virtual.ts') {
					return 'true'
				}
				return 'null'
			}
			'directoryExists' {
				if params_json.contains('/virtual_dir') {
					return 'true'
				}
				return 'null'
			}
			'getAccessibleEntries' {
				if params_json.contains('/virtual_dir') {
					return '{"files":["a.ts"],"directories":["sub"]}'
				}
				return 'null'
			}
			'realpath' {
				if params_json.contains('alias.ts') {
					return '"/real/target.ts"'
				}
				return 'null'
			}
			'writeFile' {
				written_log.items << params_json
				return 'null'
			}
			else {
				return 'null'
			}
		}
	})

	assert (cbfs.read_file('/virtual_dir/virtual.ts') or { '' }) == 'export const v = 42;'
	assert cbfs.read_file('/virtual_dir/deleted.ts') == none
	assert (cbfs.read_file(disk_file) or { '' }) == 'export const fromDisk = 1;\n'
	assert cbfs.file_exists('/virtual_dir/virtual.ts')
	assert cbfs.directory_exists('/virtual_dir')
	entries := cbfs.get_accessible_entries('/virtual_dir')
	assert entries.files == ['a.ts']
	assert entries.directories == ['sub']
	assert cbfs.realpath('/virtual_dir/alias.ts') == '/real/target.ts'
	cbfs.write_file('/virtual_dir/out.js', 'console.log(1);')!
	assert written_log.items.len == 1
	assert written_log.items[0].contains('out.js')
}
