module lsp

import io
import net.unix
import os
import sync
import time

// Transport provides buffered, thread-safe stream framing over stdio, Unix domain sockets, or in-memory channels.
pub interface Transport {
mut:
	read_byte() !u8
	read_exact(n int) ![]u8
	read_line() !string
	write_bytes(data []u8) !
	write_string(s string) !
	close()
}

// BufferedReader wraps a raw chunk reader so header scanning and exact-byte reads never deadlock.
struct BufferedStream {
mut:
	buf []u8
	pos int
}

fn (mut b BufferedStream) read_exact_with(n int, fill fn (mut []u8) !int) ![]u8 {
	if n <= 0 {
		return []u8{}
	}
	mut out := []u8{len: n}
	mut written := 0
	if b.pos < b.buf.len {
		avail := b.buf.len - b.pos
		take := if avail < n { avail } else { n }
		unsafe {
			C.memcpy(out.data, &u8(b.buf.data) + b.pos, take)
		}
		b.pos += take
		written += take
		if b.pos >= b.buf.len {
			b.buf.clear()
			b.pos = 0
		}
	}
	for written < n {
		mut tmp := []u8{len: 4096}
		nr := fill(mut tmp) or { return err }
		if nr <= 0 {
			return io.Eof{}
		}
		need := n - written
		take := if nr < need { nr } else { need }
		unsafe {
			C.memcpy(&u8(out.data) + written, tmp.data, take)
		}
		written += take
		if take < nr {
			b.buf = tmp[take..nr].clone()
			b.pos = 0
		}
	}
	return out
}

fn (mut b BufferedStream) read_byte_with(fill fn (mut []u8) !int) !u8 {
	if b.pos >= b.buf.len {
		mut tmp := []u8{len: 4096}
		nr := fill(mut tmp) or { return err }
		if nr <= 0 {
			return io.Eof{}
		}
		b.buf = tmp[..nr].clone()
		b.pos = 0
	}
	ch := b.buf[b.pos]
	b.pos++
	if b.pos >= b.buf.len {
		b.buf.clear()
		b.pos = 0
	}
	return ch
}

fn (mut b BufferedStream) read_line_with(fill fn (mut []u8) !int) !string {
	mut line := []u8{cap: 64}
	for {
		ch := b.read_byte_with(fill) or {
			if line.len > 0 && err is io.Eof {
				return line.bytestr()
			}
			return err
		}
		if ch == `\n` {
			if line.len > 0 && line[line.len - 1] == `\r` {
				line.pop()
			}
			return line.bytestr()
		}
		line << ch
	}
	return line.bytestr()
}

// ── StdioTransport (fd 0 / fd 1) ──────────────────────────────────────────────

pub struct StdioTransport {
mut:
	in_fd    int
	out_fd   int = 1
	stream   BufferedStream
	write_mu sync.Mutex
	closed   bool
}

pub fn new_stdio_transport() &StdioTransport {
	return &StdioTransport{
		in_fd:  0
		out_fd: 1
	}
}

pub fn new_fd_transport(in_fd int, out_fd int) &StdioTransport {
	return &StdioTransport{
		in_fd:  in_fd
		out_fd: out_fd
	}
}

fn (mut t StdioTransport) fill_fd(mut tmp []u8) !int {
	if t.closed {
		return io.Eof{}
	}
	s, n := os.fd_read(t.in_fd, tmp.len)
	if n == 0 {
		return io.Eof{}
	}
	if n < 0 {
		return error('stdio read error')
	}
	unsafe {
		C.memcpy(tmp.data, s.str, n)
	}
	return n
}

pub fn (mut t StdioTransport) read_byte() !u8 {
	return t.stream.read_byte_with(fn [mut t] (mut buf []u8) !int {
		return t.fill_fd(mut buf)
	})
}

pub fn (mut t StdioTransport) read_exact(n int) ![]u8 {
	return t.stream.read_exact_with(n, fn [mut t] (mut buf []u8) !int {
		return t.fill_fd(mut buf)
	})
}

pub fn (mut t StdioTransport) read_line() !string {
	return t.stream.read_line_with(fn [mut t] (mut buf []u8) !int {
		return t.fill_fd(mut buf)
	})
}

pub fn (mut t StdioTransport) write_bytes(data []u8) ! {
	if data.len == 0 {
		return
	}
	t.write_mu.lock()
	defer {
		t.write_mu.unlock()
	}
	if t.closed {
		return error('transport closed')
	}
	s := unsafe { tos(data.data, data.len) }
	os.fd_write(t.out_fd, s)
}

pub fn (mut t StdioTransport) write_string(s string) ! {
	if s.len == 0 {
		return
	}
	t.write_mu.lock()
	defer {
		t.write_mu.unlock()
	}
	if t.closed {
		return error('transport closed')
	}
	os.fd_write(t.out_fd, s)
}

pub fn (mut t StdioTransport) close() {
	t.write_mu.lock()
	t.closed = true
	t.write_mu.unlock()
}

// ── UnixPipeTransport (--pipe <socket_path>) ──────────────────────────────────

pub struct UnixPipeTransport {
mut:
	listener &unix.StreamListener = unsafe { nil }
	conn     &unix.StreamConn     = unsafe { nil }
	stream   BufferedStream
	write_mu sync.Mutex
	closed   bool
}

pub fn listen_unix_pipe_transport(socket_path string) !&UnixPipeTransport {
	if os.exists(socket_path) {
		os.rm(socket_path) or {}
	}
	mut listener := unix.listen_stream(socket_path, unix.ListenOptions{})!
	mut conn := listener.accept()!
	conn.set_read_timeout(time.infinite)
	return &UnixPipeTransport{
		listener: listener
		conn:     conn
	}
}

fn (mut t UnixPipeTransport) fill_conn(mut tmp []u8) !int {
	if t.closed || isnil(t.conn) {
		return io.Eof{}
	}
	n := t.conn.read(mut tmp) or { return io.Eof{} }
	if n <= 0 {
		return io.Eof{}
	}
	return n
}

pub fn (mut t UnixPipeTransport) read_byte() !u8 {
	return t.stream.read_byte_with(fn [mut t] (mut buf []u8) !int {
		return t.fill_conn(mut buf)
	})
}

pub fn (mut t UnixPipeTransport) read_exact(n int) ![]u8 {
	return t.stream.read_exact_with(n, fn [mut t] (mut buf []u8) !int {
		return t.fill_conn(mut buf)
	})
}

pub fn (mut t UnixPipeTransport) read_line() !string {
	return t.stream.read_line_with(fn [mut t] (mut buf []u8) !int {
		return t.fill_conn(mut buf)
	})
}

pub fn (mut t UnixPipeTransport) write_bytes(data []u8) ! {
	if data.len == 0 {
		return
	}
	t.write_mu.lock()
	defer {
		t.write_mu.unlock()
	}
	if t.closed || isnil(t.conn) {
		return error('pipe transport closed')
	}
	t.conn.write(data)!
}

pub fn (mut t UnixPipeTransport) write_string(s string) ! {
	if s.len == 0 {
		return
	}
	t.write_mu.lock()
	defer {
		t.write_mu.unlock()
	}
	if t.closed || isnil(t.conn) {
		return error('pipe transport closed')
	}
	t.conn.write_string(s)!
}

pub fn (mut t UnixPipeTransport) close() {
	t.write_mu.lock()
	t.closed = true
	t.write_mu.unlock()
	if !isnil(t.conn) {
		t.conn.close() or {}
	}
	if !isnil(t.listener) {
		t.listener.close() or {}
		t.listener.unlink() or {}
	}
}

// ── MemoryPipe / MemoryTransport (for in-process unit & integration tests) ────

pub struct MemoryBuffer {
pub mut:
	mu     sync.Mutex
	sem    sync.Semaphore
	data   []u8
	pos    int
	closed bool
}

pub fn new_memory_buffer() &MemoryBuffer {
	return &MemoryBuffer{
		data: []u8{cap: 1024}
	}
}

pub fn (mut b MemoryBuffer) push(bytes []u8) {
	if bytes.len == 0 {
		return
	}
	b.mu.lock()
	b.data << bytes
	b.mu.unlock()
	b.sem.post()
}

pub fn (mut b MemoryBuffer) push_string(s string) {
	b.push(s.bytes())
}

pub fn (mut b MemoryBuffer) close() {
	b.mu.lock()
	b.closed = true
	b.mu.unlock()
	b.sem.post()
}

pub fn (mut b MemoryBuffer) read_available(mut out []u8) !int {
	for {
		b.mu.lock()
		if b.pos < b.data.len {
			avail := b.data.len - b.pos
			take := if avail < out.len { avail } else { out.len }
			unsafe {
				C.memcpy(out.data, &u8(b.data.data) + b.pos, take)
			}
			b.pos += take
			if b.pos >= b.data.len {
				b.data.clear()
				b.pos = 0
			}
			b.mu.unlock()
			return take
		}
		is_closed := b.closed
		b.mu.unlock()
		if is_closed {
			return io.Eof{}
		}
		b.sem.wait()
	}
	return io.Eof{}
}

pub struct MemoryTransport {
pub mut:
	in_buf  &MemoryBuffer
	out_buf &MemoryBuffer
	stream  BufferedStream
}

pub fn new_memory_duplex() (&MemoryTransport, &MemoryTransport) {
	a_to_b := new_memory_buffer()
	b_to_a := new_memory_buffer()
	server := &MemoryTransport{
		in_buf:  a_to_b
		out_buf: b_to_a
	}
	client := &MemoryTransport{
		in_buf:  b_to_a
		out_buf: a_to_b
	}
	return server, client
}

fn (mut t MemoryTransport) fill_mem(mut buf []u8) !int {
	return t.in_buf.read_available(mut buf)
}

pub fn (mut t MemoryTransport) read_byte() !u8 {
	return t.stream.read_byte_with(fn [mut t] (mut buf []u8) !int {
		return t.fill_mem(mut buf)
	})
}

pub fn (mut t MemoryTransport) read_exact(n int) ![]u8 {
	return t.stream.read_exact_with(n, fn [mut t] (mut buf []u8) !int {
		return t.fill_mem(mut buf)
	})
}

pub fn (mut t MemoryTransport) read_line() !string {
	return t.stream.read_line_with(fn [mut t] (mut buf []u8) !int {
		return t.fill_mem(mut buf)
	})
}

pub fn (mut t MemoryTransport) write_bytes(data []u8) ! {
	t.out_buf.push(data)
}

pub fn (mut t MemoryTransport) write_string(s string) ! {
	t.out_buf.push_string(s)
}

pub fn (mut t MemoryTransport) close() {
	t.in_buf.close()
	t.out_buf.close()
}
