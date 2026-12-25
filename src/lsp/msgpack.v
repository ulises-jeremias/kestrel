module lsp

// TS7 MessagePack API framing constants (matching typescript-go/internal/api/protocol_msgpack.go
// and tools/verify/server.py):
// Tuple format on wire: [MessageType (fixint/uint8), bin method, bin payload]
pub enum MsgPackType as u8 {
	unknown       = 0
	request       = 1
	call_response = 2
	call_error    = 3
	response      = 4
	error         = 5
	call          = 6
}

const msgpack_fixarray3 = u8(0x93)
const msgpack_bin8 = u8(0xC4)
const msgpack_bin16 = u8(0xC5)
const msgpack_bin32 = u8(0xC6)
const msgpack_u8 = u8(0xCC)

pub struct MsgPackTuple {
pub:
	msg_type MsgPackType
	method   string
	payload  []u8
}

pub fn (t &MsgPackTuple) payload_str() string {
	return t.payload.bytestr()
}

pub fn read_msgpack_tuple(mut tr Transport) !MsgPackTuple {
	arr := tr.read_byte()!
	if arr != msgpack_fixarray3 {
		return error('msgpack: expected fixarray3 (0x93), got 0x${arr:02x}')
	}
	tb := tr.read_byte()!
	mut raw_type := u8(0)
	if tb <= 0x7F {
		raw_type = tb
	} else if tb == msgpack_u8 {
		raw_type = tr.read_byte()!
	} else {
		return error('msgpack: expected fixint or uint8 marker, got 0x${tb:02x}')
	}
	if raw_type < u8(MsgPackType.request) || raw_type > u8(MsgPackType.call) {
		return error('msgpack: unknown message type ${raw_type}')
	}
	method_bytes := read_msgpack_bin(mut tr)!
	payload_bytes := read_msgpack_bin(mut tr)!
	return MsgPackTuple{
		msg_type: unsafe { MsgPackType(raw_type) }
		method:   method_bytes.bytestr()
		payload:  payload_bytes
	}
}

fn read_msgpack_bin(mut tr Transport) ![]u8 {
	marker := tr.read_byte()!
	mut size := 0
	match marker {
		msgpack_bin8 {
			b := tr.read_byte()!
			size = int(b)
		}
		msgpack_bin16 {
			bs := tr.read_exact(2)!
			size = (int(bs[0]) << 8) | int(bs[1])
		}
		msgpack_bin32 {
			bs := tr.read_exact(4)!
			u := (u32(bs[0]) << 24) | (u32(bs[1]) << 16) | (u32(bs[2]) << 8) | u32(bs[3])
			size = int(u)
		}
		else {
			return error('msgpack: expected bin marker (0xc4-0xc6), got 0x${marker:02x}')
		}
	}
	if size == 0 {
		return []u8{}
	}
	return tr.read_exact(size)!
}

pub fn encode_msgpack_tuple(msg_type MsgPackType, method string, payload []u8) []u8 {
	mut out := []u8{cap: 16 + method.len + payload.len}
	out << msgpack_fixarray3
	out << u8(msg_type)
	append_msgpack_bin(mut out, method.bytes())
	append_msgpack_bin(mut out, payload)
	return out
}

fn append_msgpack_bin(mut out []u8, data []u8) {
	n := data.len
	if n < 256 {
		out << msgpack_bin8
		out << u8(n)
	} else if n < 65536 {
		out << msgpack_bin16
		out << u8((n >> 8) & 0xFF)
		out << u8(n & 0xFF)
	} else {
		out << msgpack_bin32
		u := u32(n)
		out << u8((u >> 24) & 0xFF)
		out << u8((u >> 16) & 0xFF)
		out << u8((u >> 8) & 0xFF)
		out << u8(u & 0xFF)
	}
	out << data
}

pub fn write_msgpack_tuple(mut tr Transport, msg_type MsgPackType, method string, payload []u8) ! {
	frame := encode_msgpack_tuple(msg_type, method, payload)
	tr.write_bytes(frame)!
}

pub fn write_msgpack_tuple_str(mut tr Transport, msg_type MsgPackType, method string, payload string) ! {
	write_msgpack_tuple(mut tr, msg_type, method, payload.bytes())!
}
