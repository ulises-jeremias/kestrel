module lsp

import io
import module as tsmod
import strings

pub const err_parse_error = -32700
pub const err_invalid_request = -32600
pub const err_method_not_found = -32601
pub const err_invalid_params = -32602
pub const err_internal_error = -32603
pub const err_server_not_initialized = -32002
pub const err_request_failed = -32803
pub const err_request_cancelled = -32800

pub struct RpcId {
pub:
	present bool
	is_num  bool
	is_null bool
	num     i64
	str_val string
}

pub fn (id RpcId) to_json() string {
	if !id.present || id.is_null {
		return 'null'
	}
	if id.is_num {
		return id.num.str()
	}
	return json_str(id.str_val)
}

pub fn (id RpcId) key() string {
	if !id.present {
		return ''
	}
	if id.is_null {
		return 'null'
	}
	if id.is_num {
		return 'n:${id.num}'
	}
	return 's:${id.str_val}'
}

pub struct RpcMessage {
pub:
	id        RpcId
	method    string
	params    tsmod.JsonValue
	has_error bool
	err_code  int
	err_msg   string
	result    tsmod.JsonValue
	raw_text  string
}

pub fn (m &RpcMessage) is_request() bool {
	return m.method != '' && m.id.present && !m.id.is_null
}

pub fn (m &RpcMessage) is_notification() bool {
	return m.method != '' && (!m.id.present || m.id.is_null)
}

pub fn (m &RpcMessage) is_response() bool {
	return m.method == '' && m.id.present
}

pub fn read_lsp_payload(mut t Transport) !string {
	mut content_length := -1
	for {
		line := t.read_line() or { return err }
		trimmed := line.trim_space()
		if trimmed == '' {
			if content_length >= 0 {
				break
			}
			// Skip leading blank lines before headers
			continue
		}
		if colon := trimmed.index(':') {
			name := trimmed[..colon].trim_space().to_lower()
			val := trimmed[colon + 1..].trim_space()
			if name == 'content-length' {
				content_length = val.int()
			}
		}
	}
	if content_length < 0 {
		return io.Eof{}
	}
	if content_length == 0 {
		return ''
	}
	raw := t.read_exact(content_length)!
	return raw.bytestr()
}

pub fn write_lsp_payload(mut t Transport, json_body string) ! {
	header := 'Content-Length: ${json_body.len}\r\n\r\n'
	t.write_string(header + json_body)!
}

pub fn parse_rpc_message(raw_text string) !RpcMessage {
	parsed := tsmod.parse_strict_json(raw_text, 'rpc.json')
	if parsed.has_errors() || parsed.root.kind != .object_kind {
		return error('invalid JSON-RPC message')
	}
	root := parsed.root
	mut id := RpcId{}
	if id_val := root.get('id') {
		match id_val.kind {
			.null_kind {
				id = RpcId{
					present: true
					is_null: true
				}
			}
			.number_kind {
				id = RpcId{
					present: true
					is_num:  true
					num:     i64(id_val.num_val)
				}
			}
			.string_kind {
				id = RpcId{
					present: true
					str_val: id_val.str_val
				}
			}
			else {}
		}
	}
	method := if mv := root.get('method') { mv.as_string() } else { '' }
	params := root.get('params') or {
		tsmod.JsonValue{
			kind: .not_present
		}
	}
	result := root.get('result') or {
		tsmod.JsonValue{
			kind: .not_present
		}
	}
	mut has_error := false
	mut err_code := 0
	mut err_msg := ''
	if ev := root.get('error') {
		if ev.kind == .object_kind {
			has_error = true
			if cv := ev.get('code') {
				err_code = int(cv.num_val)
			}
			if mv := ev.get('message') {
				err_msg = mv.as_string()
			}
		}
	}
	return RpcMessage{
		id:        id
		method:    method
		params:    params
		has_error: has_error
		err_code:  err_code
		err_msg:   err_msg
		result:    result
		raw_text:  raw_text
	}
}

pub fn read_rpc_message(mut t Transport) !RpcMessage {
	payload := read_lsp_payload(mut t)!
	return parse_rpc_message(payload)
}

pub fn write_rpc_response(mut t Transport, id RpcId, result_json string) ! {
	res := if result_json == '' { 'null' } else { result_json }
	body := '{"jsonrpc":"2.0","id":${id.to_json()},"result":${res}}'
	write_lsp_payload(mut t, body)!
}

pub fn write_rpc_error(mut t Transport, id RpcId, code int, message string) ! {
	body := '{"jsonrpc":"2.0","id":${id.to_json()},"error":{"code":${code},"message":${json_str(message)}}}'
	write_lsp_payload(mut t, body)!
}

pub fn write_rpc_notification(mut t Transport, method string, params_json string) ! {
	p := if params_json == '' { 'null' } else { params_json }
	body := '{"jsonrpc":"2.0","method":${json_str(method)},"params":${p}}'
	write_lsp_payload(mut t, body)!
}

pub fn write_rpc_request(mut t Transport, id RpcId, method string, params_json string) ! {
	p := if params_json == '' { 'null' } else { params_json }
	body := '{"jsonrpc":"2.0","id":${id.to_json()},"method":${json_str(method)},"params":${p}}'
	write_lsp_payload(mut t, body)!
}

// ── Lightweight JSON Serialization Helpers ────────────────────────────────────

pub fn json_str(s string) string {
	mut sb := strings.new_builder(s.len + 4)
	sb.write_u8(`"`)
	for i in 0 .. s.len {
		c := s[i]
		match c {
			`"` { sb.write_string('\\"') }
			`\\` { sb.write_string('\\\\') }
			`\b` { sb.write_string('\\b') }
			`\f` { sb.write_string('\\f') }
			`\n` { sb.write_string('\\n') }
			`\r` { sb.write_string('\\r') }
			`\t` { sb.write_string('\\t') }
			else {
				if c < 0x20 {
					hex := '0123456789abcdef'
					sb.write_string('\\u00')
					sb.write_u8(hex[c >> 4])
					sb.write_u8(hex[c & 0x0f])
				} else {
					sb.write_u8(c)
				}
			}
		}
	}
	sb.write_u8(`"`)
	return unsafe { sb.str_and_free() }
}

pub fn json_bool(b bool) string {
	return if b { 'true' } else { 'false' }
}

pub fn json_arr(items []string) string {
	return '[' + items.join(',') + ']'
}

pub struct JsonField {
pub:
	key string
	val string
}

pub fn json_obj(fields []JsonField) string {
	mut sb := strings.new_builder(fields.len * 24 + 4)
	sb.write_u8(`{`)
	for i, f in fields {
		if i > 0 {
			sb.write_u8(`,`)
		}
		kstr := json_str(f.key)
		sb.write_string(kstr)
		if kstr.len > 0 {
			unsafe {
				kstr.free()
			}
		}
		sb.write_u8(`:`)
		sb.write_string(f.val)
	}
	sb.write_u8(`}`)
	return unsafe { sb.str_and_free() }
}

pub fn json_value_to_string(v tsmod.JsonValue) string {
	match v.kind {
		.not_present, .null_kind {
			return 'null'
		}
		.bool_kind {
			return json_bool(v.bool_val)
		}
		.number_kind {
			iv := i64(v.num_val)
			if f64(iv) == v.num_val {
				return iv.str()
			}
			return '${v.num_val}'
		}
		.string_kind {
			return json_str(v.str_val)
		}
		.array_kind {
			mut items := []string{cap: v.elements.len}
			for el in v.elements {
				items << json_value_to_string(el)
			}
			return json_arr(items)
		}
		.object_kind {
			mut fields := []JsonField{cap: v.properties.len}
			for p in v.properties {
				fields << JsonField{
					key: p.key
					val: json_value_to_string(p.value)
				}
			}
			return json_obj(fields)
		}
	}
}
