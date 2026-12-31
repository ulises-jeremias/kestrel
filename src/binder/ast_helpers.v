module binder

import ast
import fs
import mem
import scanner
import sync.stdatomic

$if linux && !freestanding && !syscalls {
	#include <pthread.h>

	fn C.pthread_key_create(key &C.pthread_key_t, dtor voidptr) i32
	fn C.pthread_getspecific(key C.pthread_key_t) voidptr
	fn C.pthread_setspecific(key C.pthread_key_t, val voidptr) i32
}

const released_text_fs = fs.OsFS{
	case_sensitive: true
}

const err_win_slots = 4
const err_win_bytes = 8192
const err_win_view_max = 4096

struct ErrorWindowSlot {
mut:
	buf       &u8 = unsafe { nil }
	file_id   mem.FileId
	file_name string // populated only when file_id == mem.nil_file_id
	text_len  int
	start     int
	len       int
	stamp     u64
	bom_off   i8 = -1 // -1 unknown, 0 none/preserved, 3 UTF-8 BOM stripped
}

struct ErrorWindowRing {
mut:
	clock u64
	slots [4]ErrorWindowSlot
}

fn free_error_window_ring(r &ErrorWindowRing) {
	if isnil(r) {
		return
	}
	mut ring := unsafe { r }
	for i in 0 .. err_win_slots {
		if !isnil(ring.slots[i].buf) {
			unsafe {
				mem.free_noscan(ring.slots[i].buf)
			}
		}
		if ring.slots[i].file_name.len > 0 {
			unsafe {
				ring.slots[i].file_name.free()
			}
		}
	}
	unsafe {
		mem.free_noscan(voidptr(ring))
	}
}

$if linux && !freestanding && !syscalls {
	struct ErrWinTlsState {
	mut:
		init_state u32
		key        C.pthread_key_t
	}

	const g_err_win_tls = &ErrWinTlsState{}

	fn err_win_tls_dtor(ptr voidptr) {
		if !isnil(ptr) {
			free_error_window_ring(unsafe { &ErrorWindowRing(ptr) })
		}
	}

	@[noinline; unsafe]
	fn get_err_win_tls_ring() &ErrorWindowRing {
		mut st := unsafe { g_err_win_tls }
		for {
			cur := stdatomic.load_u32(&st.init_state)
			if cur == 2 {
				break
			}
			if cur == 0 && stdatomic.compare_and_swap_u32(&st.init_state, 0, 1) {
				rc := unsafe { C.pthread_key_create(&st.key, voidptr(err_win_tls_dtor)) }
				stdatomic.store_u32(&st.init_state, if rc == 0 { u32(2) } else { u32(3) })
				if rc != 0 {
					return unsafe { nil }
				}
				break
			}
			if cur == 3 {
				return unsafe { nil }
			}
		}
		ptr := unsafe { C.pthread_getspecific(st.key) }
		if !isnil(ptr) {
			return unsafe { &ErrorWindowRing(ptr) }
		}
		raw := mem.alloc_noscan_raw(uint(sizeof(ErrorWindowRing)))
		if isnil(raw) {
			return unsafe { nil }
		}
		unsafe {
			C.memset(raw, 0, uint(sizeof(ErrorWindowRing)))
		}
		if unsafe { C.pthread_setspecific(st.key, raw) } != 0 {
			unsafe {
				mem.free_noscan(raw)
			}
			return unsafe { nil }
		}
		return unsafe { &ErrorWindowRing(raw) }
	}
}

struct ReleasedTextHolder {
mut:
	buf string
}

pub struct ErrorTextCache {
pub mut:
	file_id       mem.FileId
	text          string
	win_buf       &u8 = unsafe { nil }
	win_cap       int
	win_start     int
	win_len       int
	borrowed_ring bool
	ring          &ErrorWindowRing = unsafe { nil }
}

@[inline]
pub fn (mut c ErrorTextCache) free() {
	if c.text.len > 0 {
		unsafe {
			c.text.free()
		}
		c.text = ''
	}
	if !c.borrowed_ring && !isnil(c.ring) {
		free_error_window_ring(c.ring)
	}
	c.ring = unsafe { nil }
	c.win_buf = unsafe { nil }
	c.win_cap = 0
	c.win_start = 0
	c.win_len = 0
	c.file_id = mem.nil_file_id
}

pub fn (c &ErrorTextCache) ring_allocated_bytes() int {
	if isnil(c.ring) {
		return 0
	}
	mut total := 0
	for i in 0 .. err_win_slots {
		if !isnil(c.ring.slots[i].buf) {
			total += err_win_bytes
		}
	}
	return total
}

pub fn (c &ErrorTextCache) ring_filled_slots() int {
	if isnil(c.ring) {
		return 0
	}
	mut n := 0
	for i in 0 .. err_win_slots {
		if c.ring.slots[i].len > 0 {
			n++
		}
	}
	return n
}

pub fn (c &ErrorTextCache) ring_covers(pos int) bool {
	if isnil(c.ring) {
		return false
	}
	for i in 0 .. err_win_slots {
		s := &c.ring.slots[i]
		if s.len > 0 && pos >= s.start && pos < s.start + s.len {
			return true
		}
	}
	return false
}

pub fn (c &ErrorTextCache) ring_slot_stamp(idx int) u64 {
	if isnil(c.ring) || idx < 0 || idx >= err_win_slots {
		return 0
	}
	return c.ring.slots[idx].stamp
}

@[inline; unsafe]
fn (mut c ErrorTextCache) ensure_ring() &ErrorWindowRing {
	if _likely_(!isnil(c.ring)) {
		return c.ring
	}
	if c.borrowed_ring {
		$if linux && !freestanding && !syscalls {
			c.ring = unsafe { get_err_win_tls_ring() }
			if !isnil(c.ring) {
				return c.ring
			}
		}
		c.borrowed_ring = false
	}
	raw := mem.alloc_noscan_raw(uint(sizeof(ErrorWindowRing)))
	if isnil(raw) {
		return unsafe { nil }
	}
	unsafe {
		C.memset(raw, 0, uint(sizeof(ErrorWindowRing)))
	}
	c.ring = unsafe { &ErrorWindowRing(raw) }
	return c.ring
}

@[inline]
fn err_slot_matches(slot &ErrorWindowSlot, file_id mem.FileId, file_name string, expected_len int) bool {
	if slot.len <= 0 || isnil(slot.buf) || slot.text_len != expected_len {
		return false
	}
	if file_id != mem.nil_file_id {
		return slot.file_id == file_id
	}
	return slot.file_id == mem.nil_file_id && slot.file_name == file_name
}

@[inline]
fn (mut c ErrorTextCache) find_ring_hit(file_id mem.FileId, file_name string, expected_len int, eff_pos int, req_after int) int {
	if isnil(c.ring) {
		if !c.borrowed_ring {
			return -1
		}
		$if linux && !freestanding && !syscalls {
			c.ring = unsafe { get_err_win_tls_ring() }
		}
		if isnil(c.ring) {
			return -1
		}
	}
	rem := expected_len - eff_pos
	need_after := if req_after > rem { rem } else { req_after }
	mut ring := c.ring
	for i in 0 .. err_win_slots {
		slot := &ring.slots[i]
		if err_slot_matches(slot, file_id, file_name, expected_len) && eff_pos >= slot.start
			&& (eff_pos + need_after <= slot.start + slot.len || slot.start + slot.len >= expected_len) {
			ring.clock++
			ring.slots[i].stamp = ring.clock
			return i
		}
	}
	return -1
}

@[inline]
fn (mut c ErrorTextCache) set_active_view(idx int, eff_pos int, req_end int) {
	slot := &c.ring.slots[idx]
	slot_end := slot.start + slot.len
	mut v_start := slot.start
	mut v_end := slot_end
	if slot.len > err_win_view_max {
		clamped_end := if req_end > slot_end { slot_end } else { req_end }
		need := clamped_end - eff_pos
		if need <= err_win_view_max {
			v_start = if eff_pos > 1024 { eff_pos - 1024 } else { 0 }
			if v_start < slot.start {
				v_start = slot.start
			}
			if v_start + err_win_view_max > slot_end {
				v_start = slot_end - err_win_view_max
			}
			if eff_pos < v_start {
				v_start = eff_pos
			}
			if clamped_end > v_start + err_win_view_max {
				v_start = clamped_end - err_win_view_max
			}
			v_end = v_start + err_win_view_max
		}
	}
	c.file_id = slot.file_id
	c.win_buf = unsafe { slot.buf + (v_start - slot.start) }
	c.win_cap = err_win_bytes
	c.win_start = v_start
	c.win_len = v_end - v_start
}

$if linux && !freestanding && !syscalls {
fn pread64_exact(fd int, dst &u8, want int, off i64) int {
	mut got := 0
	for got < want {
		nr := i64(unsafe {
			C.syscall(C.SYS_pread64, voidptr(i64(fd)), voidptr(dst + got),
				voidptr(i64(want - got)), voidptr(off + i64(got)))
		})
		if nr < 0 {
			if C.errno == C.EINTR {
				continue
			}
			if got == 0 {
				return -1
			}
			break
		}
		if nr == 0 {
			break
		}
		got += int(nr)
	}
	return got
}
}

@[noinline]
fn (mut c ErrorTextCache) load_ring_window(file_id mem.FileId, file_name string, expected_text_len int, slot_start_in int) int {
	$if linux && !freestanding && !syscalls {
		if file_name.len == 0 || expected_text_len <= 0 {
			return -1
		}
		slot_start := if expected_text_len <= err_win_bytes { 0 } else { slot_start_in }
		if slot_start < 0 || slot_start >= expected_text_len {
			return -1
		}
		mut ring := unsafe { c.ensure_ring() }
		if isnil(ring) {
			return -1
		}
		mut known_bom_off := i8(-1)
		mut victim := -1
		mut oldest_stamp := u64(0xffffffffffffffff)
		for i in 0 .. err_win_slots {
			slot := &ring.slots[i]
			if err_slot_matches(slot, file_id, file_name, expected_text_len) && slot.bom_off >= 0 {
				known_bom_off = slot.bom_off
			}
			if slot.len == 0 || isnil(slot.buf) {
				if victim < 0 || (!isnil(ring.slots[victim].buf) && ring.slots[victim].len > 0) {
					victim = i
				}
			} else if slot.stamp < oldest_stamp && (victim < 0 || (ring.slots[victim].len > 0 && !isnil(ring.slots[victim].buf))) {
				oldest_stamp = slot.stamp
				victim = i
			}
		}
		if victim < 0 {
			victim = 0
		}
		fd := int(unsafe {
			C.syscall(C.SYS_openat, voidptr(i64(-100)), voidptr(file_name.str),
				voidptr(i64(C.O_RDONLY | C.O_CLOEXEC)), voidptr(i64(0)))
		})
		if fd < 0 {
			return -1
		}
		mut slot := unsafe { &ring.slots[victim] }
		if isnil(slot.buf) {
			slot.buf = unsafe { &u8(mem.alloc_noscan_raw(uint(err_win_bytes))) }
			if isnil(slot.buf) {
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				return -1
			}
		}
		// If c.win_buf aliases this slot, clear it before overwriting slot.buf.
		slot_buf_lo := u64(voidptr(slot.buf))
		slot_buf_hi := slot_buf_lo + u64(err_win_bytes)
		win_ptr := u64(voidptr(c.win_buf))
		if win_ptr >= slot_buf_lo && win_ptr < slot_buf_hi {
			c.win_buf = unsafe { nil }
			c.win_cap = 0
			c.win_start = 0
			c.win_len = 0
		}
		if slot.file_name.len > 0 {
			unsafe {
				slot.file_name.free()
			}
			slot.file_name = ''
		}
		slot.len = 0
		slot.bom_off = -1

		mut bom_off := known_bom_off
		mut got := 0
		buf := slot.buf
		if expected_text_len <= err_win_bytes {
			if expected_text_len <= err_win_bytes - 4 {
				total := pread64_exact(fd, buf, expected_text_len + 4, 0)
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				if total < 0 {
					return -1
				}
				if total >= 2 && unsafe {
					(buf[0] == 0xff && buf[1] == 0xfe) || (buf[0] == 0xfe && buf[1] == 0xff)
				} {
					return -1
				}
				if total == expected_text_len {
					bom_off = 0
					got = total
				} else if total == expected_text_len + 3 && unsafe {
					buf[0] == 0xef && buf[1] == 0xbb && buf[2] == 0xbf
				} {
					unsafe {
						C.memmove(buf, buf + 3, expected_text_len)
					}
					bom_off = 3
					got = expected_text_len
				} else {
					return -1
				}
			} else {
				n1 := pread64_exact(fd, buf, err_win_bytes, 0)
				mut tail := [4]u8{}
				n2 := if n1 == err_win_bytes {
					pread64_exact(fd, &tail[0], 4, i64(err_win_bytes))
				} else {
					0
				}
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				if n1 < 0 || n2 < 0 {
					return -1
				}
				total := n1 + n2
				if n1 >= 2 && unsafe {
					(buf[0] == 0xff && buf[1] == 0xfe) || (buf[0] == 0xfe && buf[1] == 0xff)
				} {
					return -1
				}
				if total == expected_text_len {
					bom_off = 0
					got = n1
				} else if total == expected_text_len + 3 && unsafe {
					buf[0] == 0xef && buf[1] == 0xbb && buf[2] == 0xbf
				} {
					rem_head := err_win_bytes - 3
					unsafe {
						C.memmove(buf, buf + 3, rem_head)
						if n2 > 0 {
							C.memcpy(buf + rem_head, &tail[0], n2)
						}
					}
					bom_off = 3
					got = expected_text_len
				} else {
					return -1
				}
			}
		} else if bom_off < 0 && slot_start == 0 {
			n1 := pread64_exact(fd, buf, err_win_bytes, 0)
			if n1 < 3 || unsafe {
				(buf[0] == 0xff && buf[1] == 0xfe) || (buf[0] == 0xfe && buf[1] == 0xff)
			} {
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				return -1
			}
			if unsafe { buf[0] == 0xef && buf[1] == 0xbb && buf[2] == 0xbf } {
				mut probe := [4]u8{}
				pn := pread64_exact(fd, &probe[0], 4, i64(expected_text_len))
				if pn == 0 {
					bom_off = 0
					got = n1
				} else if pn == 3 {
					bom_off = 3
					rem_head := n1 - 3
					unsafe {
						C.memmove(buf, buf + 3, rem_head)
					}
					n_extra := pread64_exact(fd, unsafe { buf + rem_head }, 3, i64(n1))
					got = rem_head + if n_extra > 0 { n_extra } else { 0 }
				} else {
					unsafe {
						C.syscall(C.SYS_close, voidptr(i64(fd)))
					}
					return -1
				}
			} else {
				bom_off = 0
				got = n1
			}
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			if got < err_win_bytes {
				return -1
			}
		} else {
			if bom_off < 0 {
				mut hdr := [3]u8{}
				hn := pread64_exact(fd, &hdr[0], 3, 0)
				if hn < 3 || (hdr[0] == 0xff && hdr[1] == 0xfe)
					|| (hdr[0] == 0xfe && hdr[1] == 0xff) {
					unsafe {
						C.syscall(C.SYS_close, voidptr(i64(fd)))
					}
					return -1
				}
				if hdr[0] == 0xef && hdr[1] == 0xbb && hdr[2] == 0xbf {
					mut probe := [4]u8{}
					pn := pread64_exact(fd, &probe[0], 4, i64(expected_text_len))
					if pn == 0 {
						bom_off = 0
					} else if pn == 3 {
						bom_off = 3
					} else {
						unsafe {
							C.syscall(C.SYS_close, voidptr(i64(fd)))
						}
						return -1
					}
				} else {
					bom_off = 0
				}
			}
			rem := expected_text_len - slot_start
			want := if rem < err_win_bytes { rem } else { err_win_bytes }
			got = pread64_exact(fd, buf, want, i64(slot_start) + i64(bom_off))
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			if got <= 0 || got < want {
				return -1
			}
		}
		slot.file_id = file_id
		slot.file_name = if file_id == mem.nil_file_id { file_name.clone() } else { '' }
		slot.text_len = expected_text_len
		slot.start = slot_start
		slot.len = got
		slot.bom_off = bom_off
		ring.clock++
		slot.stamp = ring.clock
		return victim
	}
	return -1
}

@[inline]
fn (mut c ErrorTextCache) window_at(sf &ast.SourceFileData, pos int, min_len int) (string, int) {
	return c.window_at_ex(sf, pos, min_len, false)
}

@[inline]
fn (mut c ErrorTextCache) window_at_ex(sf &ast.SourceFileData, pos int, min_len int, forward bool) (string, int) {
	if sf.text.len > 0 {
		return sf.text, 0
	}
	if sf.file_id != mem.nil_file_id && c.file_id == sf.file_id && c.text.len > 0 {
		return c.text, 0
	}
	text_len := int(sf.text_len_cached)
	if text_len > 0 && sf.file_name.len > 0 {
		eff_pos := if pos < 0 {
			0
		} else if pos >= text_len {
			if text_len > 0 { text_len - 1 } else { 0 }
		} else {
			pos
		}
		req_after := if min_len <= 0 {
			1
		} else if min_len > err_win_bytes {
			err_win_bytes
		} else {
			min_len
		}
		hit := c.find_ring_hit(sf.file_id, sf.file_name, text_len, eff_pos, req_after)
		if hit >= 0 {
			c.set_active_view(hit, eff_pos, eff_pos + req_after)
			return unsafe { tos(c.ring.slots[hit].buf, c.ring.slots[hit].len) }, c.ring.slots[hit].start
		}
		mut slot_start := 0
		if text_len > err_win_bytes {
			max_s := text_len - err_win_bytes
			if forward || req_after > err_win_bytes - 1024 {
				slot_start = eff_pos
			} else {
				slot_start = if eff_pos > 1024 { eff_pos - 1024 } else { 0 }
				if slot_start < 1024 {
					slot_start = 0
				}
			}
			if slot_start > max_s {
				slot_start = max_s
			}
		}
		idx := c.load_ring_window(sf.file_id, sf.file_name, text_len, slot_start)
		if idx >= 0 {
			c.set_active_view(idx, eff_pos, eff_pos + req_after)
			return unsafe { tos(c.ring.slots[idx].buf, c.ring.slots[idx].len) }, c.ring.slots[idx].start
		}
	}
	return c.text_for(sf), 0
}

@[noinline]
fn skip_trivia_cached(sf &ast.SourceFileData, start_pos int, mut cache ErrorTextCache) int {
	if sf.text.len > 0 {
		return skip_trivia(sf.text, start_pos)
	}
	if sf.file_id != mem.nil_file_id && cache.file_id == sf.file_id && cache.text.len > 0 {
		return skip_trivia(cache.text, start_pos)
	}
	text_len := int(sf.text_len_cached)
	if text_len <= 0 || sf.file_name.len == 0 {
		return if start_pos < 0 { 0 } else { start_pos }
	}
	mut pos := if start_pos < 0 { 0 } else { start_pos }
	if pos >= text_len {
		return text_len
	}
	// Streaming trivia skipper across bounded 8 KiB pread64 windows:
	// state: 0=normal, 1=line comment, 2=block comment, 3=block comment after trailing '*'.
	mut state := 0
	for pos < text_len {
		win, base := cache.window_at_ex(sf, pos, if state == 0 { 4 } else { 1 }, state != 0)
		if win.len == 0 {
			txt := cache.text_for(sf)
			return skip_trivia(txt, start_pos)
		}
		if base == 0 && win.len == text_len && state == 0 {
			return skip_trivia(win, pos)
		}
		n := win.len
		at_eof := base + n >= text_len
		mut rel := pos - base
		if rel < 0 || rel >= n {
			txt := cache.text_for(sf)
			return skip_trivia(txt, start_pos)
		}
		for rel < n {
			if state == 1 {
				for rel < n && win[rel] != `\n` && win[rel] != `\r` {
					rel++
				}
				if rel < n {
					state = 0
				}
				continue
			}
			if state == 3 {
				if win[rel] == `/` {
					rel++
					state = 0
				} else {
					state = 2
				}
				continue
			}
			if state == 2 {
				for rel < n {
					if win[rel] == `*` {
						if rel + 1 < n {
							if win[rel + 1] == `/` {
								rel += 2
								state = 0
								break
							}
							rel++
						} else {
							rel++
							state = 3
							break
						}
					} else {
						rel++
					}
				}
				continue
			}
			c := win[rel]
			if c == ` ` || c == `\t` || c == `\r` || c == `\n` || c == 0x0b || c == 0x0c {
				rel++
				continue
			}
			if c == `/` {
				if rel + 1 >= n {
					if !at_eof {
						break
					}
					return base + rel
				}
				c2 := win[rel + 1]
				if c2 == `/` {
					rel += 2
					state = 1
					continue
				}
				if c2 == `*` {
					rel += 2
					state = 2
					continue
				}
				return base + rel
			}
			if c == 0xef {
				if rel + 2 >= n {
					if !at_eof {
						break
					}
					return base + rel
				}
				if win[rel + 1] == 0xbb && win[rel + 2] == 0xbf {
					rel += 3
					continue
				}
				return base + rel
			}
			if c == 0xc2 {
				if rel + 1 >= n {
					if !at_eof {
						break
					}
					return base + rel
				}
				if win[rel + 1] == 0xa0 {
					rel += 2
					continue
				}
				return base + rel
			}
			if c == 0xe2 {
				if rel + 2 >= n {
					if !at_eof {
						break
					}
					return base + rel
				}
				if win[rel + 1] == 0x80 && (win[rel + 2] == 0xa8 || win[rel + 2] == 0xa9) {
					rel += 3
					continue
				}
				return base + rel
			}
			return base + rel
		}
		next_pos := base + rel
		if next_pos <= pos {
			txt := cache.text_for(sf)
			return skip_trivia(txt, start_pos)
		}
		pos = next_pos
	}
	return text_len
}

@[inline]
fn skip_trivia_cached_pos(sf &ast.SourceFileData, pos int, mut cache ErrorTextCache) int {
	return skip_trivia_cached(sf, pos, mut cache)
}

@[inline]
fn get_range_of_token_cached(sf &ast.SourceFileData, pos int, mut cache ErrorTextCache) ast.TextRange {
	text_len := if sf.text.len > 0 { sf.text.len } else { int(sf.text_len_cached) }
	win, base := cache.window_at(sf, pos, 256)
	if win.len == 0 {
		return ast.TextRange{
			pos: i32(pos)
			end: i32(pos)
		}
	}
	tr := get_range_of_token_in_text(sf, win, pos - base)
	if base + int(tr.end) >= base + win.len - 3 && base + win.len < text_len {
		win2, base2 := cache.window_at_ex(sf, pos, err_win_view_max, true)
		if win2.len > 0 {
			tr2 := get_range_of_token_in_text(sf, win2, pos - base2)
			if int(tr2.end) < win2.len - 3 || base2 + win2.len >= text_len {
				return ast.TextRange{
					pos: i32(base2) + tr2.pos
					end: i32(base2) + tr2.end
				}
			}
		}
		txt := cache.text_for(sf)
		return get_range_of_token_in_text(sf, txt, pos)
	}
	return ast.TextRange{
		pos: i32(base) + tr.pos
		end: i32(base) + tr.end
	}
}

@[inline]
fn (mut c ErrorTextCache) text_for(sf &ast.SourceFileData) string {
	if sf.text.len > 0 {
		return sf.text
	}
	if sf.file_id != mem.nil_file_id && c.file_id == sf.file_id && c.text.len > 0 {
		return c.text
	}
	if sf.text_len_cached > 0 && sf.file_name.len > 0 {
		if txt := released_text_fs.read_file(sf.file_name) {
			if c.text.len > 0 {
				unsafe {
					c.text.free()
				}
			}
			c.file_id = sf.file_id
			c.text = txt
			return c.text
		}
	}
	return ''
}

@[inline]
fn (mut h ReleasedTextHolder) text_for(sf &ast.SourceFileData) string {
	if sf.text.len > 0 {
		return sf.text
	}
	if h.buf.len > 0 {
		return h.buf
	}
	if sf.text_len_cached > 0 && sf.file_name.len > 0 {
		if txt := released_text_fs.read_file(sf.file_name) {
			h.buf = txt
			return h.buf
		}
	}
	return ''
}

@[inline]
fn (mut h ReleasedTextHolder) free() {
	if h.buf.len > 0 {
		unsafe {
			h.buf.free()
		}
		h.buf = ''
	}
}

fn get_range_of_token_in_text(sf &ast.SourceFileData, txt string, pos int) ast.TextRange {
	mut sc := scanner.new_scanner(txt, sf.language_variant, .es_next, sf.tree.atoms)
	sc.reset_state(pos)
	sc.scan()
	start := sc.token_start()
	end := sc.token_end()
	sc.free()
	return ast.TextRange{
		pos: i32(start)
		end: i32(end)
	}
}

// ============================================================================
// Trivia & Error Span Helpers (matching TS7 internal/scanner/scanner.go)
// ============================================================================

pub fn skip_trivia(text string, start_pos int) int {
	if start_pos < 0 {
		return 0
	}
	mut pos := start_pos
	n := text.len
	for pos < n {
		c := text[pos]
		if c == ` ` || c == `\t` || c == `\r` || c == `\n` || c == 0x0b || c == 0x0c {
			pos++
			continue
		}
		if c == `/` && pos + 1 < n {
			c2 := text[pos + 1]
			if c2 == `/` {
				pos += 2
				for pos < n && text[pos] != `\n` && text[pos] != `\r` {
					pos++
				}
				continue
			}
			if c2 == `*` {
				pos += 2
				for pos + 1 < n && !(text[pos] == `*` && text[pos + 1] == `/`) {
					pos++
				}
				if pos + 1 < n {
					pos += 2
				} else {
					pos = n
				}
				continue
			}
		}
		// UTF-8 BOM (EF BB BF) or NBSP / U+2028 / U+2029
		if c == 0xef && pos + 2 < n && text[pos + 1] == 0xbb && text[pos + 2] == 0xbf {
			pos += 3
			continue
		}
		if c == 0xc2 && pos + 1 < n && text[pos + 1] == 0xa0 {
			pos += 2
			continue
		}
		if c == 0xe2 && pos + 2 < n && text[pos + 1] == 0x80 && (text[pos + 2] == 0xa8 || text[pos + 2] == 0xa9) {
			pos += 3
			continue
		}
		break
	}
	return pos
}

pub fn get_range_of_token_at_position(sf &ast.SourceFileData, pos int) ast.TextRange {
	mut cache := ErrorTextCache{
		borrowed_ring: true
	}
	tr := get_range_of_token_cached(sf, pos, mut cache)
	cache.free()
	return tr
}

pub fn get_error_range_for_node(sf &ast.SourceFileData, node mem.NodeId) ast.TextRange {
	mut cache := ErrorTextCache{
		borrowed_ring: true
	}
	tr := get_error_range_for_node_cached(sf, node, mut cache)
	cache.free()
	return tr
}

@[inline]
fn node_fast_non_trivia_pos(sf &ast.SourceFileData, start_node mem.NodeId, pos int) int {
	mut cur := start_node
	for _ in 0 .. 8 {
		if cur == mem.nil_node_id || sf.tree.node_is_missing(cur) || int(sf.pos(cur)) != pos {
			return -1
		}
		cur_k := sf.kind(cur)
		cur_end := int(sf.end(cur))
		cur_flags := sf.tree.flags(cur)
		if cur_k == .identifier || cur_k == .private_identifier {
			ilen := sf.tree.identifier_text(cur).len
			if ilen > 0
				&& (cur_flags & (ast.nf_identifier_has_unicode_escape | ast.nf_reparsed | ast.nf_synthesized | ast.nf_jsdoc | ast.nf_this_node_has_error)) == 0
				&& cur_end - pos >= ilen {
				return cur_end - ilen
			}
			if cur_end - pos == ilen {
				return pos
			}
			return -1
		}
		if cur_k == .numeric_literal {
			if cur_end - pos == sf.tree.literal_text(cur).len {
				return pos
			}
			return -1
		}
		if cur_k == .string_literal || cur_k == .no_substitution_template_literal {
			if cur_end - pos == sf.tree.literal_text(cur).len + 2 {
				return pos
			}
			return -1
		}
		kw_len := match cur_k {
			.in_keyword, .of_keyword {
				2
			}
			.dot_dot_dot_token, .any_keyword, .out_keyword, .get_keyword, .set_keyword,
			.let_keyword, .var_keyword {
				3
			}
			.true_keyword, .null_keyword, .this_keyword, .this_type, .void_keyword,
			.type_keyword, .from_keyword {
				4
			}
			.false_keyword, .super_keyword, .never_keyword, .async_keyword, .const_keyword,
			.class_keyword, .yield_keyword, .await_keyword {
				5
			}
			.string_keyword, .number_keyword, .object_keyword, .symbol_keyword,
			.big_int_keyword, .export_keyword, .public_keyword, .static_keyword,
			.return_keyword, .import_keyword, .type_of_keyword, .delete_keyword {
				6
			}
			.boolean_keyword, .unknown_keyword, .asserts_keyword, .private_keyword,
			.declare_keyword, .default_keyword, .extends_keyword, .package_keyword,
			.require_keyword {
				7
			}
			.abstract_keyword, .readonly_keyword, .override_keyword, .accessor_keyword,
			.function_keyword {
				8
			}
			.undefined_keyword, .protected_keyword, .interface_keyword, .namespace_keyword {
				9
			}
			else {
				0
			}
		}
		if kw_len > 0 {
			if (cur_flags & (ast.nf_identifier_has_unicode_escape | ast.nf_reparsed | ast.nf_synthesized | ast.nf_jsdoc | ast.nf_this_node_has_error)) == 0
				&& cur_end - pos >= kw_len {
				return cur_end - kw_len
			}
			if cur_end - pos == kw_len {
				return pos
			}
			return -1
		}
		clean_no_err := (cur_flags & (ast.nf_reparsed | ast.nf_synthesized | ast.nf_jsdoc | ast.nf_this_node_has_error)) == 0
			&& sf.parse_diagnostics.len == 0
		match cur_k {
			.object_literal_expression {
				if clean_no_err {
					props := sf.tree.get_list_field_row(cur, &ast.slot_properties)
					if sf.tree.list_len(props) > 0 {
						p0 := sf.tree.list_at(props, 0)
						if p0 != mem.nil_node_id && int(sf.pos(p0)) > pos {
							return int(sf.pos(p0)) - 1
						}
					} else if cur_end - pos == 2 {
						return pos
					}
				}
				return -1
			}
			.array_literal_expression {
				if clean_no_err {
					elems := sf.tree.get_list_field_row(cur, &ast.slot_elements)
					if sf.tree.list_len(elems) > 0 {
						e0 := sf.tree.list_at(elems, 0)
						if e0 != mem.nil_node_id && int(sf.pos(e0)) > pos {
							return int(sf.pos(e0)) - 1
						}
					} else if cur_end - pos == 2 {
						return pos
					}
				}
				return -1
			}
			.new_expression {
				if clean_no_err {
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) >= pos + 3 {
						return int(sf.pos(expr)) - 3
					}
				}
				return -1
			}
			.await_expression {
				if clean_no_err {
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) >= pos + 5 {
						return int(sf.pos(expr)) - 5
					}
				}
				return -1
			}
			.delete_expression, .type_of_expression {
				if clean_no_err {
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) >= pos + 6 {
						return int(sf.pos(expr)) - 6
					}
				}
				return -1
			}
			.void_expression {
				if clean_no_err {
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) >= pos + 4 {
						return int(sf.pos(expr)) - 4
					}
				}
				return -1
			}
			.block {
				if clean_no_err {
					stmts := fast_stmts_of(sf, cur)
					if sf.tree.list_len(stmts) > 0 {
						s0 := sf.tree.list_at(stmts, 0)
						if s0 != mem.nil_node_id && int(sf.pos(s0)) > pos {
							return int(sf.pos(s0)) - 1
						}
					} else if cur_end - pos == 2 {
						return pos
					}
				}
				return -1
			}
			.jsx_element {
				opening := sf.tree.get_node_field_row(cur, &ast.slot_opening_element)
				if opening != mem.nil_node_id {
					cur = opening
					continue
				}
				return -1
			}
			.jsx_opening_element, .jsx_self_closing_element {
				if clean_no_err {
					tag := sf.tree.get_node_field_row(cur, &ast.slot_tag_name)
					if tag != mem.nil_node_id && int(sf.pos(tag)) > pos {
						return int(sf.pos(tag)) - 1
					}
				}
				return -1
			}
			.parenthesized_expression {
				if clean_no_err {
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) > pos {
						return int(sf.pos(expr)) - 1
					}
				}
				return -1
			}
			.parenthesized_type, .type_assertion_expression {
				if clean_no_err {
					tnode := sf.tree.get_node_field_row(cur, &ast.slot_type)
					if tnode != mem.nil_node_id && int(sf.pos(tnode)) > pos {
						return int(sf.pos(tnode)) - 1
					}
				}
				return -1
			}
			.spread_element, .spread_assignment {
				if clean_no_err {
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) >= pos + 3 {
						return int(sf.pos(expr)) - 3
					}
				}
				return -1
			}
			.tuple_type {
				if clean_no_err {
					elems := sf.tree.get_list_field_row(cur, &ast.slot_elements)
					if sf.tree.list_len(elems) > 0 {
						e0 := sf.tree.list_at(elems, 0)
						if e0 != mem.nil_node_id && int(sf.pos(e0)) > pos {
							return int(sf.pos(e0)) - 1
						}
					}
				}
				return -1
			}
			.type_literal {
				if clean_no_err {
					members := sf.tree.get_list_field_row(cur, &ast.slot_members)
					if sf.tree.list_len(members) > 0 {
						m0 := sf.tree.list_at(members, 0)
						if m0 != mem.nil_node_id && int(sf.pos(m0)) > pos {
							return int(sf.pos(m0)) - 1
						}
					}
				}
				return -1
			}
			.arrow_function {
				mods := sf.tree.get_list_field_row(cur, &ast.slot_modifiers)
				if sf.tree.list_len(mods) > 0 {
					cur = sf.tree.list_at(mods, 0)
					continue
				}
				tparams := sf.tree.get_list_field_row(cur, &ast.slot_type_parameters)
				if sf.tree.list_len(tparams) > 0 {
					if clean_no_err {
						tp0 := sf.tree.list_at(tparams, 0)
						if tp0 != mem.nil_node_id && int(sf.pos(tp0)) > pos {
							return int(sf.pos(tp0)) - 1
						}
					}
					return -1
				}
				params := sf.tree.get_list_field_row(cur, &ast.slot_parameters)
				if sf.tree.list_len(params) > 0 {
					p0 := sf.tree.list_at(params, 0)
					if p0 != mem.nil_node_id {
						if int(sf.pos(p0)) == pos {
							cur = p0
							continue
						}
						if clean_no_err && int(sf.pos(p0)) > pos {
							return int(sf.pos(p0)) - 1
						}
					}
				}
				return -1
			}
			else {}
		}
		cur = match cur_k {
			.property_access_expression, .element_access_expression, .call_expression,
			.tagged_template_expression, .postfix_unary_expression, .as_expression,
			.satisfies_expression, .non_null_expression, .expression_statement,
			.expression_with_type_arguments {
				fast_expr_of(sf, cur)
			}
			.binary_expression, .qualified_name {
				fast_left_of(sf, cur)
			}
			.type_reference {
				fast_type_name_of(sf, cur)
			}
			.conditional_expression {
				sf.tree.get_node_field_row(cur, &ast.slot_condition)
			}
			.conditional_type {
				sf.tree.get_node_field_row(cur, &ast.slot_check_type)
			}
			.type_predicate {
				asserts_mod := sf.tree.get_node_field_row(cur, &ast.slot_asserts_modifier)
				if asserts_mod != mem.nil_node_id {
					asserts_mod
				} else {
					sf.tree.get_node_field_row(cur, &ast.slot_parameter_name)
				}
			}
			.parameter, .named_tuple_member {
				if cur_k == .parameter {
					mods := sf.tree.get_list_field_row(cur, &ast.slot_modifiers)
					if sf.tree.list_len(mods) > 0 {
						m0 := sf.tree.list_at(mods, 0)
						if m0 != mem.nil_node_id {
							cur = m0
							continue
						}
					}
				}
				ddd := sf.tree.get_node_field_row(cur, &ast.slot_dot_dot_dot_token)
				if ddd != mem.nil_node_id {
					ddd
				} else {
					fast_name_of(sf, cur)
				}
			}
			.shorthand_property_assignment, .property_assignment, .jsx_attribute {
				fast_name_of(sf, cur)
			}
			.jsx_closing_element {
				if clean_no_err {
					tag := sf.tree.get_node_field_row(cur, &ast.slot_tag_name)
					if tag != mem.nil_node_id && int(sf.pos(tag)) >= pos + 2 {
						return int(sf.pos(tag)) - 2
					}
				}
				return -1
			}
			.jsx_closing_fragment {
				if clean_no_err && cur_end - pos == 3 {
					return pos
				}
				return -1
			}
			.call_signature, .construct_signature {
				if clean_no_err {
					if cur_k == .call_signature {
						tparams := sf.tree.get_list_field_row(cur, &ast.slot_type_parameters)
						if sf.tree.list_len(tparams) > 0 {
							tp0 := sf.tree.list_at(tparams, 0)
							if tp0 != mem.nil_node_id && int(sf.pos(tp0)) > pos {
								return int(sf.pos(tp0)) - 1
							}
						}
						params := sf.tree.get_list_field_row(cur, &ast.slot_parameters)
						if sf.tree.list_len(params) > 0 {
							p0 := sf.tree.list_at(params, 0)
							if p0 != mem.nil_node_id && int(sf.pos(p0)) > pos {
								return int(sf.pos(p0)) - 1
							}
						}
					}
				}
				return -1
			}
			.named_imports, .named_exports {
				if clean_no_err {
					elems := sf.tree.get_list_field_row(cur, &ast.slot_elements)
					if sf.tree.list_len(elems) > 0 {
						e0 := sf.tree.list_at(elems, 0)
						if e0 != mem.nil_node_id && int(sf.pos(e0)) > pos {
							return int(sf.pos(e0)) - 1
						}
					} else if cur_end - pos == 2 {
						return pos
					}
				}
				return -1
			}
			.type_parameter {
				mods := sf.tree.get_list_field_row(cur, &ast.slot_modifiers)
				if sf.tree.list_len(mods) > 0 {
					m0 := sf.tree.list_at(mods, 0)
					if m0 != mem.nil_node_id {
						cur = m0
						continue
					}
				}
				fast_name_of(sf, cur)
			}
			.import_specifier, .export_specifier {
				if !sf.tree.has_bit(cur, ast.nb_is_type_only) {
					prop := sf.tree.get_node_field_row(cur, &ast.slot_property_name)
					if prop != mem.nil_node_id { prop } else { fast_name_of(sf, cur) }
				} else {
					mem.nil_node_id
				}
			}
			.array_type {
				sf.tree.get_node_field_row(cur, &ast.slot_element_type)
			}
			.indexed_access_type {
				sf.tree.get_node_field_row(cur, &ast.slot_object_type)
			}
			.union_type, .intersection_type {
				sf.tree.list_at(sf.tree.get_list_field_row(cur, &ast.slot_types), 0)
			}
			.computed_property_name {
				if clean_no_err {
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) > pos {
						return int(sf.pos(expr)) - 1
					}
				}
				return -1
			}
			.object_binding_pattern, .array_binding_pattern {
				if clean_no_err {
					elems := sf.tree.get_list_field_row(cur, &ast.slot_elements)
					if sf.tree.list_len(elems) > 0 {
						e0 := sf.tree.list_at(elems, 0)
						if e0 != mem.nil_node_id && int(sf.pos(e0)) > pos {
							return int(sf.pos(e0)) - 1
						}
					} else if cur_end - pos == 2 {
						return pos
					}
				}
				return -1
			}
			.throw_statement {
				if clean_no_err {
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) >= pos + 5 {
						return int(sf.pos(expr)) - 5
					}
				}
				return -1
			}
			.jsx_expression {
				if clean_no_err {
					ddd := sf.tree.get_node_field_row(cur, &ast.slot_dot_dot_dot_token)
					if ddd != mem.nil_node_id && int(sf.pos(ddd)) > pos {
						return int(sf.pos(ddd)) - 1
					}
					expr := fast_expr_of(sf, cur)
					if expr != mem.nil_node_id && int(sf.pos(expr)) > pos {
						return int(sf.pos(expr)) - 1
					}
				}
				return -1
			}
			.jsx_fragment {
				opening := sf.tree.get_node_field_row(cur, &ast.slot_opening_fragment)
				if opening != mem.nil_node_id {
					cur = opening
					continue
				}
				return -1
			}
			.jsx_opening_fragment {
				if clean_no_err && cur_end - pos == 2 {
					return pos
				}
				return -1
			}
			.variable_statement {
				if clean_no_err {
					mods := fast_mods_of(sf, cur)
					if sf.tree.list_len(mods) > 0 {
						m0 := sf.tree.list_at(mods, 0)
						if m0 != mem.nil_node_id {
							cur = m0
							continue
						}
					}
					dl := fast_decl_list_of(sf, cur)
					if dl != mem.nil_node_id {
						cur = dl
						continue
					}
				}
				return -1
			}
			.variable_declaration_list {
				if clean_no_err {
					decls := fast_decls_of(sf, cur)
					if sf.tree.list_len(decls) > 0 {
						d0 := sf.tree.list_at(decls, 0)
						bf := cur_flags & ast.nf_block_scoped
						vlen := if bf == 0 || bf == ast.nf_let {
							3
						} else if bf == ast.nf_const || bf == ast.nf_using {
							5
						} else {
							0
						}
						if vlen > 0 && d0 != mem.nil_node_id && int(sf.pos(d0)) >= pos + vlen {
							return int(sf.pos(d0)) - vlen
						}
					}
				}
				return -1
			}
			.import_declaration {
				if clean_no_err && sf.tree.list_len(fast_mods_of(sf, cur)) == 0 {
					ic := fast_import_clause_of(sf, cur)
					if ic != mem.nil_node_id && int(sf.pos(ic)) >= pos + 6 {
						return int(sf.pos(ic)) - 6
					}
					ms := fast_mod_spec_of(sf, cur)
					if ms != mem.nil_node_id && int(sf.pos(ms)) >= pos + 6 {
						return int(sf.pos(ms)) - 6
					}
				}
				return -1
			}
			.import_equals_declaration {
				if clean_no_err && sf.tree.list_len(fast_mods_of(sf, cur)) == 0
					&& !sf.tree.has_bit(cur, ast.nb_is_type_only) {
					nm := fast_name_of(sf, cur)
					if nm != mem.nil_node_id && int(sf.pos(nm)) >= pos + 6 {
						return int(sf.pos(nm)) - 6
					}
				}
				return -1
			}
			.literal_type {
				lit := sf.tree.get_node_field_row(cur, &ast.slot_literal)
				if lit != mem.nil_node_id {
					cur = lit
					continue
				}
				return -1
			}
			.prefix_unary_expression {
				if clean_no_err {
					operand := sf.tree.get_node_field_row(cur, &ast.slot_operand)
					op_kind := unsafe { ast.SyntaxKind(sf.tree.get_field_row(cur, &ast.slot_operator)) }
					op_len := if op_kind == .plus_plus_token || op_kind == .minus_minus_token {
						2
					} else if op_kind == .plus_token || op_kind == .minus_token
						|| op_kind == .tilde_token || op_kind == .exclamation_token {
						1
					} else {
						0
					}
					if op_len > 0 && operand != mem.nil_node_id && int(sf.pos(operand)) >= pos + op_len {
						return int(sf.pos(operand)) - op_len
					}
				}
				return -1
			}
			else {
				mem.nil_node_id
			}
		}
	}
	return -1
}

pub fn get_error_range_for_node_cached(sf &ast.SourceFileData, node mem.NodeId, mut cache ErrorTextCache) ast.TextRange {
	if node == mem.nil_node_id {
		return ast.TextRange{
			pos: 0
			end: 0
		}
	}
	k := sf.kind(node)
	if k == .source_file {
		pos := skip_trivia_cached(sf, 0, mut cache)
		txt_len := if sf.text.len > 0 { sf.text.len } else { int(sf.text_len_cached) }
		if txt_len > 0 && pos >= txt_len {
			return ast.TextRange{
				pos: 0
				end: 0
			}
		}
		return get_range_of_token_cached(sf, pos, mut cache)
	}
	mut error_node := node
	flags := sf.tree.flags(node)
	match k {
		.function_declaration, .method_declaration {
			if (flags & ast.nf_reparsed) == 0 {
				error_node = get_name_of_declaration(sf, node)
			}
		}
		.variable_declaration, .binding_element, .class_declaration, .interface_declaration,
		.module_declaration, .enum_declaration, .enum_member, .function_expression,
		.get_accessor, .set_accessor, .type_alias_declaration, .js_type_alias_declaration,
		.property_declaration, .property_signature, .namespace_import, .jsdoc_typedef_tag,
		.jsdoc_callback_tag {
			error_node = get_name_of_declaration(sf, node)
		}
		.class_expression {
			error_node = fast_name_of(sf, node)
		}
		.case_clause, .default_clause {
			start := skip_trivia_cached(sf, int(sf.pos(node)), mut cache)
			mut end := int(sf.end(node))
			stmts := fast_stmts_of(sf, node)
			if sf.tree.list_len(stmts) > 0 {
				end = int(sf.pos(sf.tree.list_at(stmts, 0)))
			}
			return ast.TextRange{
				pos: i32(start)
				end: i32(end)
			}
		}
		.return_statement {
			if sf.parse_diagnostics.len == 0
				&& (flags & (ast.nf_reparsed | ast.nf_synthesized | ast.nf_jsdoc | ast.nf_this_node_has_error)) == 0 {
				expr := fast_expr_of(sf, node)
				if expr != mem.nil_node_id && int(sf.pos(expr)) >= int(sf.pos(node)) + 6 {
					ep := sf.pos(expr)
					return ast.TextRange{
						pos: i32(int(ep) - 6)
						end: ep
					}
				}
				if expr == mem.nil_node_id && int(sf.end(node)) - int(sf.pos(node)) == 7 {
					np := sf.pos(node)
					return ast.TextRange{
						pos: np
						end: i32(int(np) + 6)
					}
				}
			}
			pos := skip_trivia_cached(sf, int(sf.pos(node)), mut cache)
			return get_range_of_token_cached(sf, pos, mut cache)
		}
		.yield_expression {
			if sf.parse_diagnostics.len == 0
				&& (flags & (ast.nf_reparsed | ast.nf_synthesized | ast.nf_jsdoc | ast.nf_this_node_has_error)) == 0 {
				ast_tok := fast_asterisk_of(sf, node)
				expr := fast_expr_of(sf, node)
				first_after := if ast_tok != mem.nil_node_id { ast_tok } else { expr }
				if first_after != mem.nil_node_id
					&& int(sf.pos(first_after)) >= int(sf.pos(node)) + 5 {
					fp := sf.pos(first_after)
					return ast.TextRange{
						pos: i32(int(fp) - 5)
						end: fp
					}
				}
				if first_after == mem.nil_node_id && int(sf.end(node)) - int(sf.pos(node)) == 5 {
					np := sf.pos(node)
					return ast.TextRange{
						pos: np
						end: i32(int(np) + 5)
					}
				}
			}
			pos := skip_trivia_cached(sf, int(sf.pos(node)), mut cache)
			return get_range_of_token_cached(sf, pos, mut cache)
		}
		.constructor {
			if (flags & ast.nf_reparsed) == 0 {
				text_len := if sf.text.len > 0 { sf.text.len } else { int(sf.text_len_cached) }
				mut cur_pos := skip_trivia_cached(sf, int(sf.pos(node)), mut cache)
				node_end := int(sf.end(node))
				for cur_pos < node_end {
					win, base := cache.window_at(sf, cur_pos, 256)
					if win.len == 0 {
						break
					}
					mut sc := scanner.new_scanner(win, sf.language_variant, .es_next, sf.tree.atoms)
					sc.reset_state(cur_pos - base)
					mut tok := sc.scan()
					mut hit_boundary := false
					for tok != .constructor_keyword && tok != .string_literal && tok != .end_of_file {
						if base + sc.token_end() >= base + win.len - 3 && base + win.len < text_len {
							hit_boundary = true
							break
						}
						tok = sc.scan()
					}
					if tok == .constructor_keyword || tok == .string_literal {
						if base + sc.token_end() < base + win.len - 3 || base + win.len >= text_len {
							tr := ast.TextRange{
								pos: i32(base + sc.token_start())
								end: i32(base + sc.token_end())
							}
							sc.free()
							return tr
						}
						hit_boundary = true
					}
					tstart := base + sc.token_start()
					tend := base + sc.token_end()
					sc.free()
					if (tok == .end_of_file || hit_boundary) && base + win.len < text_len {
						next_start := if tstart > cur_pos {
							tstart
						} else if tend > cur_pos {
							tend
						} else {
							cur_pos
						}
						win2, base2 := cache.window_at_ex(sf, next_start, err_win_view_max, true)
						if win2.len > 0 {
							mut sc2 := scanner.new_scanner(win2, sf.language_variant, .es_next,
								sf.tree.atoms)
							sc2.reset_state(next_start - base2)
							mut tok2 := sc2.scan()
							if (tok2 == .constructor_keyword || tok2 == .string_literal)
								&& (sc2.token_end() < win2.len - 3 || base2 + win2.len >= text_len) {
								tr2 := ast.TextRange{
									pos: i32(base2 + sc2.token_start())
									end: i32(base2 + sc2.token_end())
								}
								sc2.free()
								return tr2
							}
							if tok2 != .end_of_file && sc2.token_end() < win2.len - 3
								&& base2 + sc2.token_end() > cur_pos {
								next_pos := base2 + sc2.token_end()
								sc2.free()
								cur_pos = skip_trivia_cached(sf, next_pos, mut cache)
								continue
							}
							sc2.free()
						}
						txt := cache.text_for(sf)
						mut sc3 := scanner.new_scanner(txt, sf.language_variant, .es_next,
							sf.tree.atoms)
						sc3.reset_state(int(sf.pos(node)))
						mut tok3 := sc3.scan()
						for tok3 != .constructor_keyword && tok3 != .string_literal
							&& tok3 != .end_of_file {
							tok3 = sc3.scan()
						}
						tr3 := ast.TextRange{
							pos: i32(sc3.token_start())
							end: i32(sc3.token_end())
						}
						sc3.free()
						return tr3
					}
					return ast.TextRange{
						pos: i32(tstart)
						end: i32(tend)
					}
				}
				return get_range_of_token_cached(sf, cur_pos, mut cache)
			}
		}
		else {}
	}
	if error_node == mem.nil_node_id {
		return get_range_of_token_cached(sf, int(sf.pos(node)), mut cache)
	}
	mut pos := int(sf.pos(error_node))
	end := int(sf.end(error_node))
	ek := sf.kind(error_node)
	if pos < end && !sf.tree.node_is_missing(error_node) && ek != .jsx_text
		&& ek != .jsx_text_all_white_spaces {
		fast_pos := node_fast_non_trivia_pos(sf, error_node, pos)
		if fast_pos >= 0 {
			pos = fast_pos
		} else {
			pos = skip_trivia_cached_pos(sf, pos, mut cache)
		}
	}
	return ast.TextRange{
		pos: i32(pos)
		end: i32(if end < pos { pos } else { end })
	}
}

// ============================================================================
// Modifier, Flag, & Tree Navigation Helpers
// ============================================================================

@[inline]
pub fn has_syntactic_modifier(sf &ast.SourceFileData, node mem.NodeId, flag ast.ModifierFlags) bool {
	return (fast_mod_flags(sf, node) & flag) != 0
}

pub fn get_root_declaration(sf &ast.SourceFileData, node_in mem.NodeId) mem.NodeId {
	mut node := node_in
	for node != mem.nil_node_id && sf.kind(node) == .binding_element {
		parent := sf.tree.parent(node) // BindingPattern
		if parent == mem.nil_node_id {
			break
		}
		grandparent := sf.tree.parent(parent) // VariableDeclaration | Parameter | BindingElement
		if grandparent == mem.nil_node_id {
			break
		}
		node = grandparent
	}
	return node
}

pub fn get_combined_modifier_flags(sf &ast.SourceFileData, node_in mem.NodeId) ast.ModifierFlags {
	mut node := get_root_declaration(sf, node_in)
	mut flags := fast_mod_flags(sf, node)
	if sf.kind(node) == .module_declaration && (sf.tree.flags(node) & ast.nf_nested_namespace) != 0 {
		flags |= ast.mf_export
	}
	if sf.kind(node) == .variable_declaration {
		node = sf.tree.parent(node) // VariableDeclarationList
	}
	if node != mem.nil_node_id && sf.kind(node) == .variable_declaration_list {
		parent := sf.tree.parent(node) // VariableStatement or ForStatement
		if parent != mem.nil_node_id {
			flags |= fast_mod_flags(sf, parent)
		}
	}
	return flags
}

pub fn get_combined_node_flags(sf &ast.SourceFileData, node_in mem.NodeId) ast.NodeFlags {
	mut node := get_root_declaration(sf, node_in)
	mut flags := sf.tree.flags(node)
	if sf.kind(node) == .variable_declaration {
		node = sf.tree.parent(node) // VariableDeclarationList
	}
	if node != mem.nil_node_id && sf.kind(node) == .variable_declaration_list {
		flags |= sf.tree.flags(node)
		parent := sf.tree.parent(node)
		if parent != mem.nil_node_id {
			flags |= sf.tree.flags(parent)
		}
	}
	return flags
}

pub fn skip_parentheses(sf &ast.SourceFileData, node_in mem.NodeId) mem.NodeId {
	mut node := node_in
	for node != mem.nil_node_id && sf.kind(node) == .parenthesized_expression {
		node = fast_expr_of(sf, node)
	}
	return node
}

pub fn walk_up_parenthesized_expressions(sf &ast.SourceFileData, node_in mem.NodeId) mem.NodeId {
	mut node := node_in
	for node != mem.nil_node_id && sf.kind(node) == .parenthesized_expression {
		node = sf.tree.parent(node)
	}
	return node
}

pub fn find_ancestor(sf &ast.SourceFileData, node_in mem.NodeId, pred fn (&ast.SourceFileData, mem.NodeId) bool) mem.NodeId {
	mut node := node_in
	for node != mem.nil_node_id {
		if pred(sf, node) {
			return node
		}
		node = sf.tree.parent(node)
	}
	return mem.nil_node_id
}

pub fn is_class_like(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	return k == .class_declaration || k == .class_expression
}

pub fn is_in_js_file(sf &ast.SourceFileData, node mem.NodeId) bool {
	return (sf.tree.flags(node) & ast.nf_java_script_file) != 0 || sf.is_js()
}

pub fn is_static(sf &ast.SourceFileData, node mem.NodeId) bool {
	return (fast_mod_flags(sf, node) & ast.mf_static) != 0
}

pub fn is_enum_const(sf &ast.SourceFileData, node mem.NodeId) bool {
	return (get_combined_modifier_flags(sf, node) & ast.mf_const) != 0
}

pub fn is_auto_accessor_property_declaration(sf &ast.SourceFileData, node mem.NodeId) bool {
	return sf.kind(node) == .property_declaration
		&& (fast_mod_flags(sf, node) & ast.mf_accessor) != 0
}

pub fn is_object_literal_method(sf &ast.SourceFileData, node mem.NodeId) bool {
	return node != mem.nil_node_id && sf.kind(node) == .method_declaration
		&& sf.kind(sf.tree.parent(node)) == .object_literal_expression
}

pub fn is_object_literal_or_class_expression_method_or_accessor(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	if k == .method_declaration || k == .get_accessor || k == .set_accessor {
		pk := sf.kind(sf.tree.parent(node))
		return pk == .object_literal_expression || pk == .class_expression
	}
	return false
}

pub fn is_async_function(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	return (k == .function_declaration || k == .function_expression || k == .arrow_function
		|| k == .method_declaration) && (fast_mod_flags(sf, node) & ast.mf_async) != 0
}

pub fn is_binding_pattern(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	return k == .object_binding_pattern || k == .array_binding_pattern
}

pub fn is_catch_clause_variable_declaration_or_binding_element(sf &ast.SourceFileData, decl mem.NodeId) bool {
	root := get_root_declaration(sf, decl)
	return sf.kind(root) == .variable_declaration && sf.kind(sf.tree.parent(root)) == .catch_clause
}

pub fn is_block_or_catch_scoped(sf &ast.SourceFileData, decl mem.NodeId) bool {
	return (get_combined_node_flags(sf, decl) & ast.nf_block_scoped) != 0
		|| is_catch_clause_variable_declaration_or_binding_element(sf, decl)
}

pub fn is_part_of_parameter_declaration(sf &ast.SourceFileData, node mem.NodeId) bool {
	return sf.kind(get_root_declaration(sf, node)) == .parameter
}

pub fn is_parameter_property_declaration(sf &ast.SourceFileData, node mem.NodeId, parent mem.NodeId) bool {
	return sf.kind(node) == .parameter
		&& has_syntactic_modifier(sf, node, ast.mf_parameter_property_modifier)
		&& sf.kind(parent) == .constructor
}

pub fn is_property_name_literal(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	return k == .identifier || k == .string_literal || k == .no_substitution_template_literal
		|| k == .numeric_literal
}

pub fn is_string_literal_like(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	return k == .string_literal || k == .no_substitution_template_literal
}

pub fn is_string_or_numeric_literal_like(sf &ast.SourceFileData, node mem.NodeId) bool {
	return is_string_literal_like(sf, node) || sf.kind(node) == .numeric_literal
}

pub fn is_signed_numeric_literal(sf &ast.SourceFileData, node mem.NodeId) bool {
	if sf.kind(node) == .prefix_unary_expression {
		op := fast_op_kind(sf, node)
		operand := fast_operand_of(sf, node)
		return (op == .plus_token || op == .minus_token) && sf.kind(operand) == .numeric_literal
	}
	return false
}

pub fn is_private_identifier_class_element_declaration(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	if k == .property_declaration || k == .method_declaration || k == .get_accessor
		|| k == .set_accessor {
		return sf.kind(fast_name_of(sf, node)) == .private_identifier
	}
	return false
}

pub fn get_containing_class(sf &ast.SourceFileData, node mem.NodeId) mem.NodeId {
	return find_ancestor(sf, sf.tree.parent(node), is_class_like)
}

// ============================================================================
// JS / CommonJS / Expando / Declaration Name Helpers
// ============================================================================

pub enum JSDeclarationKind as u8 {
	none_
	module_exports
	exports_property
	this_property
	property
	object_define_property_value
	object_define_property_exports
}

@[inline]
pub fn is_exports_identifier(sf &ast.SourceFileData, node mem.NodeId) bool {
	return sf.kind(node) == .identifier && sf.tree.identifier_text(node) == 'exports'
}

@[inline]
pub fn is_exports_identifier_atom(sf &ast.SourceFileData, node mem.NodeId, exports_atom mem.AtomId) bool {
	return exports_atom != mem.empty_atom_id && sf.kind(node) == .identifier
		&& fast_ident_atom(sf, node) == exports_atom
}

@[inline]
pub fn is_module_identifier(sf &ast.SourceFileData, node mem.NodeId) bool {
	return sf.kind(node) == .identifier && sf.tree.identifier_text(node) == 'module'
}

@[inline]
pub fn is_module_identifier_atom(sf &ast.SourceFileData, node mem.NodeId, module_atom mem.AtomId) bool {
	return module_atom != mem.empty_atom_id && sf.kind(node) == .identifier
		&& fast_ident_atom(sf, node) == module_atom
}

pub fn is_access_expression(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	return k == .property_access_expression || k == .element_access_expression
}

pub fn get_element_or_property_access_name(sf &ast.SourceFileData, node mem.NodeId) mem.NodeId {
	k := sf.kind(node)
	if k == .property_access_expression {
		name := fast_name_of(sf, node)
		if sf.kind(name) == .identifier {
			return name
		}
		return mem.nil_node_id
	}
	if k == .element_access_expression {
		arg := skip_parentheses(sf, fast_arg_expr_of(sf, node))
		if is_string_or_numeric_literal_like(sf, arg) {
			return arg
		}
		return mem.nil_node_id
	}
	return mem.nil_node_id
}

pub fn is_module_exports_access_expression(sf &ast.SourceFileData, node mem.NodeId) bool {
	if is_access_expression(sf, node) && is_module_identifier(sf, fast_expr_of(sf, node)) {
		name := get_element_or_property_access_name(sf, node)
		return name != mem.nil_node_id && sf.tree.text_of(name) == 'exports'
	}
	return false
}

pub fn is_module_exports_access_expression_atom(sf &ast.SourceFileData, node mem.NodeId, module_atom mem.AtomId, exports_atom mem.AtomId) bool {
	if module_atom == mem.empty_atom_id || exports_atom == mem.empty_atom_id {
		return false
	}
	if is_access_expression(sf, node)
		&& is_module_identifier_atom(sf, fast_expr_of(sf, node), module_atom) {
		name := get_element_or_property_access_name(sf, node)
		if name == mem.nil_node_id {
			return false
		}
		if sf.kind(name) == .identifier {
			return fast_ident_atom(sf, name) == exports_atom
		}
		return sf.tree.text_of(name) == 'exports'
	}
	return false
}

pub fn is_entity_name_expression(sf &ast.SourceFileData, node mem.NodeId) bool {
	return is_entity_name_expression_ex(sf, node, false)
}

pub fn is_entity_name_expression_ex(sf &ast.SourceFileData, node mem.NodeId, allow_js bool) bool {
	k := sf.kind(node)
	if k == .identifier {
		return true
	}
	if k == .property_access_expression {
		return sf.kind(fast_name_of(sf, node)) == .identifier
			&& is_entity_name_expression_ex(sf, fast_expr_of(sf, node), allow_js)
	}
	if allow_js {
		if k == .this_keyword {
			return true
		}
		if k == .element_access_expression {
			arg := fast_arg_expr_of(sf, node)
			return is_string_or_numeric_literal_like(sf, arg)
				&& is_entity_name_expression_ex(sf, fast_expr_of(sf, node), allow_js)
		}
	}
	return false
}

pub fn is_bindable_static_name_expression(sf &ast.SourceFileData, node mem.NodeId, exclude_this bool) bool {
	if is_entity_name_expression(sf, node) {
		return true
	}
	if !exclude_this && sf.kind(node) == .this_keyword {
		return true
	}
	if sf.kind(node) == .property_access_expression {
		expr := fast_expr_of(sf, node)
		return (!exclude_this && sf.kind(expr) == .this_keyword)
			|| is_bindable_static_name_expression(sf, expr, true)
	}
	if sf.kind(node) == .element_access_expression {
		expr := fast_expr_of(sf, node)
		arg := skip_parentheses(sf, fast_arg_expr_of(sf, node))
		return is_string_or_numeric_literal_like(sf, arg)
			&& ((!exclude_this && sf.kind(expr) == .this_keyword)
				|| is_bindable_static_name_expression(sf, expr, true))
	}
	return false
}

pub fn is_bindable_object_define_property_call(sf &ast.SourceFileData, node mem.NodeId) bool {
	args_id := fast_args_of(sf, node)
	if sf.tree.list_len(args_id) == 3 {
		expr := fast_expr_of(sf, node)
		if sf.kind(expr) == .property_access_expression {
			obj := fast_expr_of(sf, expr)
			prop := fast_name_of(sf, expr)
			if sf.kind(obj) == .identifier && sf.tree.identifier_text(obj) == 'Object'
				&& sf.tree.text_of(prop) == 'defineProperty' {
				arg0 := sf.tree.list_at(args_id, 0)
				arg1 := sf.tree.list_at(args_id, 1)
				return is_string_or_numeric_literal_like(sf, arg1)
					&& is_bindable_static_name_expression(sf, arg0, true)
			}
		}
	}
	return false
}

pub fn is_bindable_object_define_property_call_atoms(sf &ast.SourceFileData, node mem.NodeId, object_atom mem.AtomId, define_prop_atom mem.AtomId) bool {
	if object_atom == mem.empty_atom_id || define_prop_atom == mem.empty_atom_id {
		return false
	}
	args_id := fast_args_of(sf, node)
	if sf.tree.list_len(args_id) == 3 {
		expr := fast_expr_of(sf, node)
		if sf.kind(expr) == .property_access_expression {
			obj := fast_expr_of(sf, expr)
			prop := fast_name_of(sf, expr)
			if sf.kind(obj) == .identifier && fast_ident_atom(sf, obj) == object_atom
				&& sf.kind(prop) == .identifier && fast_ident_atom(sf, prop) == define_prop_atom {
				arg0 := sf.tree.list_at(args_id, 0)
				arg1 := sf.tree.list_at(args_id, 1)
				return is_string_or_numeric_literal_like(sf, arg1)
					&& is_bindable_static_name_expression(sf, arg0, true)
			}
		}
	}
	return false
}

pub fn get_assignment_declaration_kind(sf &ast.SourceFileData, node mem.NodeId) JSDeclarationKind {
	k := sf.kind(node)
	if k == .binary_expression {
		op := sf.kind(fast_op_tok_of(sf, node))
		left := fast_left_of(sf, node)
		right := fast_right_of(sf, node)
		if op == .equals_token && is_access_expression(sf, left) {
			in_js := is_in_js_file(sf, left)
			if in_js {
				if is_module_exports_access_expression(sf, left)
					&& !is_exports_identifier(sf, right) {
					return .module_exports
				}
				left_expr := fast_expr_of(sf, left)
				if (is_module_exports_access_expression(sf, left_expr)
					|| is_exports_identifier(sf, left_expr))
					&& get_element_or_property_access_name(sf, left) != mem.nil_node_id {
					return .exports_property
				}
				if sf.kind(left_expr) == .this_keyword {
					return .this_property
				}
			}
			left_expr := fast_expr_of(sf, left)
			lk := sf.kind(left)
			if (lk == .property_access_expression
				&& is_entity_name_expression_ex(sf, left_expr, in_js)
				&& sf.kind(fast_name_of(sf, left)) == .identifier)
				|| (lk == .element_access_expression
					&& is_entity_name_expression_ex(sf, left_expr, in_js)) {
				return .property
			}
		}
	} else if k == .call_expression {
		if is_in_js_file(sf, node) && is_bindable_object_define_property_call(sf, node) {
			entity_name := sf.tree.list_at(fast_args_of(sf, node), 0)
			if is_exports_identifier(sf, entity_name)
				|| is_module_exports_access_expression(sf, entity_name) {
				return .object_define_property_exports
			}
			return .object_define_property_value
		}
	}
	return .none_
}

pub fn get_assignment_declaration_kind_atoms(sf &ast.SourceFileData, node mem.NodeId, module_atom mem.AtomId, exports_atom mem.AtomId, object_atom mem.AtomId, define_prop_atom mem.AtomId) JSDeclarationKind {
	k := sf.kind(node)
	if k == .binary_expression {
		op := sf.kind(fast_op_tok_of(sf, node))
		if op != .equals_token {
			return .none_
		}
		left := fast_left_of(sf, node)
		if !is_access_expression(sf, left) {
			return .none_
		}
		right := fast_right_of(sf, node)
		in_js := is_in_js_file(sf, left)
		if in_js {
			if is_module_exports_access_expression_atom(sf, left, module_atom, exports_atom)
				&& !is_exports_identifier_atom(sf, right, exports_atom) {
				return .module_exports
			}
			left_expr := fast_expr_of(sf, left)
			if (is_module_exports_access_expression_atom(sf, left_expr, module_atom,
				exports_atom) || is_exports_identifier_atom(sf, left_expr, exports_atom))
				&& get_element_or_property_access_name(sf, left) != mem.nil_node_id {
				return .exports_property
			}
			if sf.kind(left_expr) == .this_keyword {
				return .this_property
			}
		}
		left_expr := fast_expr_of(sf, left)
		lk := sf.kind(left)
		if (lk == .property_access_expression
			&& is_entity_name_expression_ex(sf, left_expr, in_js)
			&& sf.kind(fast_name_of(sf, left)) == .identifier)
			|| (lk == .element_access_expression
				&& is_entity_name_expression_ex(sf, left_expr, in_js)) {
			return .property
		}
	} else if k == .call_expression {
		if is_in_js_file(sf, node)
			&& is_bindable_object_define_property_call_atoms(sf, node, object_atom, define_prop_atom) {
			entity_name := sf.tree.list_at(fast_args_of(sf, node), 0)
			if is_exports_identifier_atom(sf, entity_name, exports_atom)
				|| is_module_exports_access_expression_atom(sf, entity_name, module_atom,
					exports_atom) {
				return .object_define_property_exports
			}
			return .object_define_property_value
		}
	}
	return .none_
}

pub fn is_dynamic_name(sf &ast.SourceFileData, name mem.NodeId) bool {
	k := sf.kind(name)
	mut expr := mem.nil_node_id
	if k == .computed_property_name {
		expr = fast_expr_of(sf, name)
	} else if k == .element_access_expression {
		expr = skip_parentheses(sf, fast_arg_expr_of(sf, name))
	} else {
		return false
	}
	return !is_string_or_numeric_literal_like(sf, expr) && !is_signed_numeric_literal(sf, expr)
}

pub fn has_dynamic_name(sf &ast.SourceFileData, decl mem.NodeId) bool {
	name := get_name_of_declaration(sf, decl)
	return name != mem.nil_node_id && is_dynamic_name(sf, name)
}

pub fn get_non_assigned_name_of_declaration(sf &ast.SourceFileData, decl mem.NodeId) mem.NodeId {
	k := sf.kind(decl)
	if k == .binary_expression || k == .call_expression {
		match get_assignment_declaration_kind(sf, decl) {
			.property, .this_property, .exports_property {
				left := fast_left_of(sf, decl)
				name := get_element_or_property_access_name(sf, left)
				if name != mem.nil_node_id {
					return name
				}
				return left
			}
			.object_define_property_value, .object_define_property_exports {
				return sf.tree.list_at(fast_args_of(sf, decl), 1)
			}
			else {}
		}
		return mem.nil_node_id
	}
	if k == .export_assignment {
		expr := fast_expr_of(sf, decl)
		if sf.kind(expr) == .identifier {
			return expr
		}
		return mem.nil_node_id
	}
	return fast_name_of(sf, decl)
}

pub fn get_assigned_name(sf &ast.SourceFileData, node mem.NodeId) mem.NodeId {
	parent := sf.tree.parent(node)
	if parent == mem.nil_node_id {
		return mem.nil_node_id
	}
	match sf.kind(parent) {
		.property_assignment {
			return fast_name_of(sf, parent)
		}
		.binding_element {
			return fast_name_of(sf, parent)
		}
		.binary_expression {
			if node == fast_right_of(sf, parent) {
				left := fast_left_of(sf, parent)
				lk := sf.kind(left)
				if lk == .identifier {
					return left
				}
				if lk == .property_access_expression {
					return fast_name_of(sf, left)
				}
				if lk == .element_access_expression {
					arg := skip_parentheses(sf, fast_arg_expr_of(sf, left))
					if is_string_or_numeric_literal_like(sf, arg) {
						return arg
					}
				}
			}
		}
		.variable_declaration {
			name := fast_name_of(sf, parent)
			if sf.kind(name) == .identifier {
				return name
			}
		}
		else {}
	}
	return mem.nil_node_id
}

pub fn get_name_of_declaration(sf &ast.SourceFileData, decl mem.NodeId) mem.NodeId {
	if decl == mem.nil_node_id {
		return mem.nil_node_id
	}
	non_assigned := get_non_assigned_name_of_declaration(sf, decl)
	if non_assigned != mem.nil_node_id {
		return non_assigned
	}
	k := sf.kind(decl)
	if k == .function_expression || k == .arrow_function || k == .class_expression {
		return get_assigned_name(sf, decl)
	}
	return mem.nil_node_id
}

pub fn declaration_name_to_string(sf &ast.SourceFileData, name mem.NodeId) string {
	if name == mem.nil_node_id {
		return '(Missing)'
	}
	k := sf.kind(name)
	if k == .computed_property_name {
		expr := fast_expr_of(sf, name)
		if is_string_or_numeric_literal_like(sf, expr) {
			return sf.tree.text_of(expr)
		}
		if is_signed_numeric_literal(sf, expr) {
			op := fast_op_kind(sf, expr)
			operand := fast_operand_of(sf, expr)
			return ast.token_to_string(op) + sf.tree.text_of(operand)
		}
		s := int(sf.pos(name))
		e := int(sf.end(name))
		if sf.text.len == 0 && s >= 0 && e >= s && e - s <= err_win_bytes && sf.text_len_cached > 0 {
			mut cache := ErrorTextCache{
				borrowed_ring: true
			}
			win, base := cache.window_at_ex(sf, s, e - s, true)
			if win.len > 0 && s >= base && e <= base + win.len {
				res := win[s - base..e - base].trim_space().clone()
				cache.free()
				return res
			}
			cache.free()
		}
		mut h := ReleasedTextHolder{}
		txt := h.text_for(sf)
		if s >= 0 && e <= txt.len && s <= e {
			trimmed := txt[s..e].trim_space()
			res := if h.buf.len > 0 { trimmed.clone() } else { trimmed }
			h.free()
			return res
		}
		h.free()
		return '(computed)'
	}
	if k == .qualified_name {
		left := declaration_name_to_string(sf, fast_left_of(sf, name))
		right := declaration_name_to_string(sf, fast_right_of(sf, name))
		return '${left}.${right}'
	}
	if k == .jsx_namespaced_name {
		ns := sf.tree.text_of(fast_ns_of(sf, name))
		nm := sf.tree.text_of(fast_name_of(sf, name))
		return '${ns}:${nm}'
	}
	txt := sf.tree.text_of(name)
	if txt.len > 0 {
		return txt
	}
	return '(Missing)'
}

pub fn module_export_name_is_default(sf &ast.SourceFileData, name mem.NodeId) bool {
	if name == mem.nil_node_id {
		return false
	}
	k := sf.kind(name)
	if k == .identifier {
		return sf.tree.identifier_text(name) == 'default'
	}
	if is_string_literal_like(sf, name) {
		return fast_literal_text(sf, name) == 'default'
	}
	return false
}

pub fn module_export_name_is_default_atom(sf &ast.SourceFileData, name mem.NodeId, default_atom mem.AtomId) bool {
	if name == mem.nil_node_id {
		return false
	}
	k := sf.kind(name)
	if k == .identifier {
		return default_atom != mem.empty_atom_id && fast_ident_atom(sf, name) == default_atom
	}
	if is_string_literal_like(sf, name) {
		return fast_literal_text(sf, name) == 'default'
	}
	return false
}

// ============================================================================
// Module, Ambient Module, Augmentation & Instance State Helpers
// ============================================================================

@[direct_array_access]
pub fn range_contains_ascii(haystack string, start int, end int, needle string) bool {
	if needle == '' {
		return true
	}
	s := if start < 0 { 0 } else { start }
	e := if end > haystack.len { haystack.len } else { end }
	limit := e - needle.len
	if limit < s {
		return false
	}
	first := needle[0]
	nlen := needle.len
	if e - s >= 16 {
		mut pos := s
		for pos <= limit {
			idx := mem.find_byte_str_simd(haystack, pos, first)
			if idx < 0 || idx > limit {
				return false
			}
			if nlen == 1 || unsafe { mem.mem_eq_simd(haystack.str + idx + 1, needle.str + 1, nlen - 1) } {
				return true
			}
			pos = idx + 1
		}
		return false
	}
	for i := s; i <= limit; i++ {
		if haystack[i] == first {
			if nlen == 1 || unsafe { mem.mem_eq_simd(haystack.str + i + 1, needle.str + 1, nlen - 1) } {
				return true
			}
		}
	}
	return false
}

@[direct_array_access; inline]
pub fn slice_eq_ascii(haystack string, start int, end int, target string) bool {
	if start < 0 || end > haystack.len || end - start != target.len {
		return false
	}
	if target.len == 0 {
		return true
	}
	return unsafe { mem.mem_eq_simd(haystack.str + start, target.str, target.len) }
}

pub fn is_global_scope_augmentation(sf &ast.SourceFileData, node mem.NodeId) bool {
	if sf.kind(node) != .module_declaration {
		return false
	}
	kw := fast_keyword_kind(sf, node)
	if kw == .global_keyword {
		return true
	}
	// Kestrel parser sets slot_keyword = .namespace_keyword for `declare global { ... }`
	// while setting name to identifier("global"). Distinguish `declare global` from
	// `declare namespace global` by checking whether `namespace` appears before `global`.
	name := fast_name_of(sf, node)
	if kw == .namespace_keyword && sf.kind(name) == .identifier
		&& sf.tree.identifier_text(name) == 'global' {
		npos := int(sf.pos(node))
		name_pos := int(sf.pos(name))
		if npos >= 0 && name_pos >= npos {
			if name_pos <= sf.text.len {
				if name_pos == npos {
					return true
				}
				return !range_contains_ascii(sf.text, npos, name_pos, 'namespace')
					&& !range_contains_ascii(sf.text, npos, name_pos, 'module')
			}
			if sf.text.len == 0 {
				// Warm .klib snapshots drop sf.text; match binder_merge.v (71747d5) so leading
				// trivia before `declare global` does not fail a byte-distance heuristic.
				return true
			}
		}
	}
	return false
}

pub fn is_global_scope_augmentation_atom(sf &ast.SourceFileData, node mem.NodeId, global_atom mem.AtomId) bool {
	if sf.kind(node) != .module_declaration {
		return false
	}
	kw := fast_keyword_kind(sf, node)
	if kw == .global_keyword {
		return true
	}
	if global_atom != mem.empty_atom_id && kw == .namespace_keyword {
		name := fast_name_of(sf, node)
		if sf.kind(name) == .identifier && fast_ident_atom(sf, name) == global_atom {
			npos := int(sf.pos(node))
			name_pos := int(sf.pos(name))
			if npos >= 0 && name_pos >= npos {
				if name_pos <= sf.text.len {
					if name_pos == npos {
						return true
					}
					return !range_contains_ascii(sf.text, npos, name_pos, 'namespace')
						&& !range_contains_ascii(sf.text, npos, name_pos, 'module')
				}
				if sf.text.len == 0 {
					return true
				}
			}
		}
	}
	return false
}

pub fn is_ambient_module(sf &ast.SourceFileData, node mem.NodeId) bool {
	if sf.kind(node) != .module_declaration {
		return false
	}
	name := fast_name_of(sf, node)
	return sf.kind(name) == .string_literal || is_global_scope_augmentation(sf, node)
}

@[inline]
pub fn is_ambient_module_atom(sf &ast.SourceFileData, node mem.NodeId, global_atom mem.AtomId) bool {
	if sf.kind(node) != .module_declaration {
		return false
	}
	name := fast_name_of(sf, node)
	return sf.kind(name) == .string_literal || is_global_scope_augmentation_atom(sf, node, global_atom)
}

pub fn is_external_module(sf &ast.SourceFileData) bool {
	return sf.external_module_indicator != mem.nil_node_id
}

pub fn is_module_augmentation_external(sf &ast.SourceFileData, node mem.NodeId) bool {
	parent := sf.tree.parent(node)
	pk := sf.kind(parent)
	if pk == .source_file {
		return is_external_module(sf)
	}
	if pk == .module_block {
		gp := sf.tree.parent(parent)
		return is_ambient_module(sf, gp) && sf.kind(sf.tree.parent(gp)) == .source_file
			&& !is_external_module(sf)
	}
	return false
}

pub enum ModuleInstanceState as u8 {
	unknown          = 0
	non_instantiated = 1
	const_enum_only  = 2
	instantiated     = 3
}

pub fn get_module_instance_state(sf &ast.SourceFileData, node mem.NodeId) ModuleInstanceState {
	mut visited := new_unmanaged_map_u32(8)
	mut ancestors := []mem.NodeId{}
	res := get_module_instance_state_unmanaged(sf, node, mut ancestors, mut visited)
	unsafe {
		if ancestors.cap > 0 {
			ancestors.free()
		}
	}
	visited.free()
	return res
}

pub fn get_module_instance_state_unmanaged(sf &ast.SourceFileData, node mem.NodeId, mut ancestors []mem.NodeId, mut visited UnmanagedMapU32) ModuleInstanceState {
	body := fast_body_of(sf, node)
	if body != mem.nil_node_id {
		ancestors << node
		res := get_module_instance_state_cached_u(sf, body, mut ancestors, mut visited)
		ancestors.pop()
		return res
	}
	return .instantiated
}

fn get_module_instance_state_cached_u(sf &ast.SourceFileData, node mem.NodeId, mut ancestors []mem.NodeId, mut visited UnmanagedMapU32) ModuleInstanceState {
	if existing := visited.get(u32(node)) {
		st := unsafe { ModuleInstanceState(u8(existing)) }
		if st != .unknown {
			return st
		}
		return .non_instantiated
	}
	visited.set(u32(node), u32(ModuleInstanceState.unknown))
	res := get_module_instance_state_worker_u(sf, node, mut ancestors, mut visited)
	visited.set(u32(node), u32(res))
	return res
}

fn get_module_instance_state_worker_u(sf &ast.SourceFileData, node mem.NodeId, mut ancestors []mem.NodeId, mut visited UnmanagedMapU32) ModuleInstanceState {
	k := sf.kind(node)
	match k {
		.interface_declaration, .type_alias_declaration, .js_type_alias_declaration {
			return .non_instantiated
		}
		.enum_declaration {
			if is_enum_const(sf, node) {
				return .const_enum_only
			}
			return .instantiated
		}
		.import_declaration, .js_import_declaration, .import_equals_declaration {
			if !has_syntactic_modifier(sf, node, ast.mf_export) {
				return .non_instantiated
			}
			return .instantiated
		}
		.export_declaration {
			mod_spec := fast_mod_spec_of(sf, node)
			exp_clause := fast_export_clause_of(sf, node)
			if mod_spec == mem.nil_node_id && exp_clause != mem.nil_node_id
				&& sf.kind(exp_clause) == .named_exports {
				mut state := ModuleInstanceState.non_instantiated
				ancestors << node
				ancestors << exp_clause
				elems := fast_elems_of(sf, exp_clause)
				for spec in sf.tree.list_slice(elems) {
					st := get_module_instance_state_for_alias_target_u(sf, spec, mut ancestors,
						mut visited)
					if u8(st) > u8(state) {
						state = st
					}
					if state == .instantiated {
						ancestors.pop()
						ancestors.pop()
						return state
					}
				}
				ancestors.pop()
				ancestors.pop()
				return state
			}
			return .instantiated
		}
		.module_block {
			mut state := ModuleInstanceState.non_instantiated
			ancestors << node
			stmts := fast_stmts_of(sf, node)
			for st in sf.tree.list_slice(stmts) {
				child_state := get_module_instance_state_cached_u(sf, st, mut ancestors,
					mut visited)
				if child_state == .const_enum_only {
					if state == .non_instantiated {
						state = .const_enum_only
					}
				} else if child_state == .instantiated {
					ancestors.pop()
					return .instantiated
				}
			}
			ancestors.pop()
			return state
		}
		.module_declaration {
			return get_module_instance_state_unmanaged(sf, node, mut ancestors, mut visited)
		}
		else {
			return .instantiated
		}
	}
}

fn get_module_instance_state_for_alias_target_u(sf &ast.SourceFileData, spec mem.NodeId, mut ancestors []mem.NodeId, mut visited UnmanagedMapU32) ModuleInstanceState {
	mut name := fast_prop_name_of(sf, spec)
	if name == mem.nil_node_id {
		name = fast_name_of(sf, spec)
	}
	if sf.kind(name) != .identifier {
		return .instantiated
	}
	target_atom := fast_ident_atom(sf, name)
	for i := ancestors.len - 1; i >= 0; i-- {
		p := ancestors[i]
		pk := sf.kind(p)
		if pk == .block || pk == .module_block || pk == .source_file {
			mut found := ModuleInstanceState.unknown
			mut st_anc := []mem.NodeId{}
			mut st_anc_init := false
			stmts := fast_stmts_of(sf, p)
			for stmt in sf.tree.list_slice(stmts) {
				if node_has_name_atom(sf, stmt, target_atom) {
					if !st_anc_init {
						st_anc = ancestors[..i + 1].clone()
						st_anc_init = true
					}
					st := get_module_instance_state_cached_u(sf, stmt, mut st_anc, mut visited)
					if found == .unknown || u8(st) > u8(found) {
						found = st
					}
					if found == .instantiated {
						unsafe {
							if st_anc.cap > 0 {
								st_anc.free()
							}
						}
						return found
					}
					if sf.kind(stmt) == .import_equals_declaration {
						found = .instantiated
					}
				}
			}
			unsafe {
				if st_anc.cap > 0 {
					st_anc.free()
				}
			}
			if found != .unknown {
				return found
			}
		}
	}
	return .instantiated
}

pub fn get_module_instance_state_with(sf &ast.SourceFileData, node mem.NodeId, mut ancestors []mem.NodeId, mut visited mem.FlatMapU32) ModuleInstanceState {
	body := fast_body_of(sf, node)
	if body != mem.nil_node_id {
		ancestors << node
		res := get_module_instance_state_cached(sf, body, mut ancestors, mut visited)
		ancestors.pop()
		return res
	}
	return .instantiated
}

fn get_module_instance_state_cached(sf &ast.SourceFileData, node mem.NodeId, mut ancestors []mem.NodeId, mut visited mem.FlatMapU32) ModuleInstanceState {
	if existing := visited.get(u32(node)) {
		st := unsafe { ModuleInstanceState(u8(existing)) }
		if st != .unknown {
			return st
		}
		return .non_instantiated
	}
	visited.set(u32(node), u32(ModuleInstanceState.unknown))
	res := get_module_instance_state_worker(sf, node, mut ancestors, mut visited)
	visited.set(u32(node), u32(res))
	return res
}

fn get_module_instance_state_worker(sf &ast.SourceFileData, node mem.NodeId, mut ancestors []mem.NodeId, mut visited mem.FlatMapU32) ModuleInstanceState {
	k := sf.kind(node)
	match k {
		.interface_declaration, .type_alias_declaration, .js_type_alias_declaration {
			return .non_instantiated
		}
		.enum_declaration {
			if is_enum_const(sf, node) {
				return .const_enum_only
			}
			return .instantiated
		}
		.import_declaration, .js_import_declaration, .import_equals_declaration {
			if !has_syntactic_modifier(sf, node, ast.mf_export) {
				return .non_instantiated
			}
			return .instantiated
		}
		.export_declaration {
			mod_spec := fast_mod_spec_of(sf, node)
			exp_clause := fast_export_clause_of(sf, node)
			if mod_spec == mem.nil_node_id && exp_clause != mem.nil_node_id
				&& sf.kind(exp_clause) == .named_exports {
				mut state := ModuleInstanceState.non_instantiated
				ancestors << node
				ancestors << exp_clause
				elems := fast_elems_of(sf, exp_clause)
				for spec in sf.tree.list_slice(elems) {
					st := get_module_instance_state_for_alias_target(sf, spec, mut ancestors,
						mut visited)
					if u8(st) > u8(state) {
						state = st
					}
					if state == .instantiated {
						ancestors.pop()
						ancestors.pop()
						return state
					}
				}
				ancestors.pop()
				ancestors.pop()
				return state
			}
			return .instantiated
		}
		.module_block {
			mut state := ModuleInstanceState.non_instantiated
			ancestors << node
			stmts := fast_stmts_of(sf, node)
			for st in sf.tree.list_slice(stmts) {
				child_state := get_module_instance_state_cached(sf, st, mut ancestors, mut visited)
				if child_state == .const_enum_only {
					if state == .non_instantiated {
						state = .const_enum_only
					}
				} else if child_state == .instantiated {
					ancestors.pop()
					return .instantiated
				}
			}
			ancestors.pop()
			return state
		}
		.module_declaration {
			return get_module_instance_state_with(sf, node, mut ancestors, mut visited)
		}
		else {
			return .instantiated
		}
	}
}

fn get_module_instance_state_for_alias_target(sf &ast.SourceFileData, spec mem.NodeId, mut ancestors []mem.NodeId, mut visited mem.FlatMapU32) ModuleInstanceState {
	mut name := fast_prop_name_of(sf, spec)
	if name == mem.nil_node_id {
		name = fast_name_of(sf, spec)
	}
	if sf.kind(name) != .identifier {
		return .instantiated
	}
	target_atom := fast_ident_atom(sf, name)
	for i := ancestors.len - 1; i >= 0; i-- {
		p := ancestors[i]
		pk := sf.kind(p)
		if pk == .block || pk == .module_block || pk == .source_file {
			mut found := ModuleInstanceState.unknown
			mut st_anc := []mem.NodeId{}
			mut st_anc_init := false
			stmts := fast_stmts_of(sf, p)
			for stmt in sf.tree.list_slice(stmts) {
				if node_has_name_atom(sf, stmt, target_atom) {
					if !st_anc_init {
						st_anc = ancestors[..i + 1].clone()
						st_anc_init = true
					}
					st := get_module_instance_state_cached(sf, stmt, mut st_anc, mut visited)
					if found == .unknown || u8(st) > u8(found) {
						found = st
					}
					if found == .instantiated {
						unsafe {
							if st_anc.cap > 0 {
								st_anc.free()
							}
						}
						return found
					}
					if sf.kind(stmt) == .import_equals_declaration {
						found = .instantiated
					}
				}
			}
			unsafe {
				if st_anc.cap > 0 {
					st_anc.free()
				}
			}
			if found != .unknown {
				return found
			}
		}
	}
	return .instantiated
}

fn node_has_name_atom(sf &ast.SourceFileData, stmt mem.NodeId, target mem.AtomId) bool {
	k := sf.kind(stmt)
	if k == .variable_statement {
		decl_list := fast_decl_list_of(sf, stmt)
		decls := fast_decls_of(sf, decl_list)
		for d in sf.tree.list_slice(decls) {
			dn := fast_name_of(sf, d)
			if sf.kind(dn) == .identifier && fast_ident_atom(sf, dn) == target {
				return true
			}
		}
		return false
	}
	sn := fast_name_of(sf, stmt)
	return sn != mem.nil_node_id && sf.kind(sn) == .identifier
		&& fast_ident_atom(sf, sn) == target
}

// ============================================================================
// Require, Alias, Expando & JSDoc Export Helpers
// ============================================================================

pub fn is_require_call(sf &ast.SourceFileData, node mem.NodeId, require_string_literal_like_arg bool) bool {
	if sf.kind(node) != .call_expression {
		return false
	}
	expr := fast_expr_of(sf, node)
	if sf.kind(expr) != .identifier || sf.tree.identifier_text(expr) != 'require' {
		return false
	}
	args := fast_args_of(sf, node)
	if sf.tree.list_len(args) != 1 {
		return false
	}
	if require_string_literal_like_arg {
		return is_string_literal_like(sf, sf.tree.list_at(args, 0))
	}
	return true
}

pub fn is_require_call_atom(sf &ast.SourceFileData, node mem.NodeId, require_string_literal_like_arg bool, require_atom mem.AtomId) bool {
	if require_atom == mem.empty_atom_id || sf.kind(node) != .call_expression {
		return false
	}
	expr := fast_expr_of(sf, node)
	if sf.kind(expr) != .identifier || fast_ident_atom(sf, expr) != require_atom {
		return false
	}
	args := fast_args_of(sf, node)
	if sf.tree.list_len(args) != 1 {
		return false
	}
	if require_string_literal_like_arg {
		return is_string_literal_like(sf, sf.tree.list_at(args, 0))
	}
	return true
}

pub fn is_variable_declaration_initialized_to_require(sf &ast.SourceFileData, node_in mem.NodeId) bool {
	mut node := node_in
	if sf.kind(node) == .binding_element {
		parent := sf.tree.parent(node)
		if parent == mem.nil_node_id {
			return false
		}
		node = sf.tree.parent(parent)
	}
	if !is_in_js_file(sf, node) || sf.kind(node) != .variable_declaration {
		return false
	}
	init := fast_init_of(sf, node)
	if init == mem.nil_node_id {
		return false
	}
	// Must not be exported and must not have a type annotation
	vlist := sf.tree.parent(node)
	vstmt := if vlist != mem.nil_node_id { sf.tree.parent(vlist) } else { mem.nil_node_id }
	if vstmt != mem.nil_node_id && has_syntactic_modifier(sf, vstmt, ast.mf_export) {
		return false
	}
	if fast_type_of(sf, node) != mem.nil_node_id {
		return false
	}
	return is_require_call(sf, init, true)
}

@[inline]
pub fn is_variable_declaration_initialized_to_require_atom(sf &ast.SourceFileData, node_in mem.NodeId, require_atom mem.AtomId) bool {
	if require_atom == mem.empty_atom_id {
		return false
	}
	mut node := node_in
	if sf.kind(node) == .binding_element {
		parent := sf.tree.parent(node)
		if parent == mem.nil_node_id {
			return false
		}
		node = sf.tree.parent(parent)
	}
	if !is_in_js_file(sf, node) || sf.kind(node) != .variable_declaration {
		return false
	}
	init := fast_init_of(sf, node)
	if init == mem.nil_node_id {
		return false
	}
	vlist := sf.tree.parent(node)
	vstmt := if vlist != mem.nil_node_id { sf.tree.parent(vlist) } else { mem.nil_node_id }
	if vstmt != mem.nil_node_id && has_syntactic_modifier(sf, vstmt, ast.mf_export) {
		return false
	}
	if fast_type_of(sf, node) != mem.nil_node_id {
		return false
	}
	return is_require_call_atom(sf, init, true, require_atom)
}

pub fn is_expando_initializer(sf &ast.SourceFileData, decl mem.NodeId, init mem.NodeId) bool {
	if init == mem.nil_node_id {
		return false
	}
	k := sf.kind(init)
	if k == .function_expression || k == .arrow_function {
		return true
	}
	if is_in_js_file(sf, init) {
		if k == .class_expression {
			return true
		}
		if k == .object_literal_expression
			&& sf.tree.list_len(fast_props_of(sf, init)) == 0
			&& fast_type_of(sf, decl) == mem.nil_node_id {
			return true
		}
	}
	return false
}

pub fn expression_is_alias(sf &ast.SourceFileData, node mem.NodeId) bool {
	return is_entity_name_expression(sf, node) || sf.kind(node) == .class_expression
}

pub fn is_implicitly_exported_js_doc_declaration(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	parent := sf.tree.parent(node)
	if k == .jsdoc_typedef_tag || k == .jsdoc_callback_tag {
		// Parent of JSDoc tag is the .jsdoc comment node; top-level check is via binder context
		return parent == mem.nil_node_id || sf.kind(parent) == .jsdoc
			|| sf.kind(parent) == .source_file
	}
	if parent != mem.nil_node_id && sf.kind(parent) != .source_file {
		return false
	}
	if k == .js_type_alias_declaration {
		return true
	}
	return k == .module_declaration && (sf.tree.flags(node) & ast.nf_reparsed) != 0
}

// ============================================================================
// Control-Flow & Narrowing Helpers
// ============================================================================

pub fn is_optional_chain(sf &ast.SourceFileData, node mem.NodeId) bool {
	if (sf.tree.flags(node) & ast.nf_optional_chain) == 0 {
		return false
	}
	k := sf.kind(node)
	return k == .property_access_expression || k == .element_access_expression
		|| k == .call_expression || k == .non_null_expression
}

pub fn is_optional_chain_root(sf &ast.SourceFileData, node mem.NodeId) bool {
	return is_optional_chain(sf, node) && sf.kind(node) != .non_null_expression
		&& fast_q_dot_of(sf, node) != mem.nil_node_id
}

pub fn is_outermost_optional_chain(sf &ast.SourceFileData, node mem.NodeId) bool {
	parent := sf.tree.parent(node)
	return !is_optional_chain(sf, parent) || is_optional_chain_root(sf, parent)
		|| node != fast_expr_of(sf, parent)
}

pub fn is_expression_of_optional_chain_root(sf &ast.SourceFileData, node mem.NodeId) bool {
	parent := sf.tree.parent(node)
	return is_optional_chain_root(sf, parent) && fast_expr_of(sf, parent) == node
}

pub fn is_nullish_coalesce(sf &ast.SourceFileData, node mem.NodeId) bool {
	return sf.kind(node) == .binary_expression
		&& sf.kind(fast_op_tok_of(sf, node)) == .question_question_token
}

pub fn is_assignment_expression(sf &ast.SourceFileData, node mem.NodeId, exclude_compound bool) bool {
	if sf.kind(node) != .binary_expression {
		return false
	}
	op := sf.kind(fast_op_tok_of(sf, node))
	if exclude_compound {
		return op == .equals_token
	}
	return ast.is_assignment_operator_kind(op)
}

pub fn is_destructuring_assignment(sf &ast.SourceFileData, node mem.NodeId) bool {
	if is_assignment_expression(sf, node, true) {
		lk := sf.kind(fast_left_of(sf, node))
		return lk == .object_literal_expression || lk == .array_literal_expression
	}
	return false
}

pub fn is_assignment_target(sf &ast.SourceFileData, node_in mem.NodeId) bool {
	mut node := node_in
	for {
		parent := sf.tree.parent(node)
		if parent == mem.nil_node_id {
			return false
		}
		match sf.kind(parent) {
			.binary_expression {
				op := sf.kind(fast_op_tok_of(sf, parent))
				return ast.is_assignment_operator_kind(op)
					&& fast_left_of(sf, parent) == node
			}
			.prefix_unary_expression, .postfix_unary_expression {
				op := fast_op_kind(sf, parent)
				return op == .plus_plus_token || op == .minus_minus_token
			}
			.for_in_statement, .for_of_statement {
				return fast_init_of(sf, parent) == node
			}
			.parenthesized_expression, .array_literal_expression, .spread_element,
			.non_null_expression {
				node = parent
			}
			.spread_assignment {
				node = sf.tree.parent(parent)
			}
			.shorthand_property_assignment {
				if fast_name_of(sf, parent) != node {
					return false
				}
				node = sf.tree.parent(parent)
			}
			.property_assignment {
				if fast_name_of(sf, parent) == node {
					return false
				}
				node = sf.tree.parent(parent)
			}
			else {
				return false
			}
		}
	}
	return false
}

pub fn is_logical_binary_operator(op ast.SyntaxKind) bool {
	return op == .bar_bar_token || op == .ampersand_ampersand_token
}

pub fn is_logical_or_coalescing_binary_operator(op ast.SyntaxKind) bool {
	return is_logical_binary_operator(op) || op == .question_question_token
}

pub fn is_logical_or_coalescing_binary_expression(sf &ast.SourceFileData, expr mem.NodeId) bool {
	if sf.kind(expr) != .binary_expression {
		return false
	}
	op := sf.kind(fast_op_tok_of(sf, expr))
	return is_logical_or_coalescing_binary_operator(op)
}

pub fn is_logical_or_coalescing_assignment_expression(sf &ast.SourceFileData, expr mem.NodeId) bool {
	if sf.kind(expr) != .binary_expression {
		return false
	}
	op := sf.kind(fast_op_tok_of(sf, expr))
	return ast.is_logical_or_coalescing_assignment_operator_kind(op)
}

pub fn is_logical_expression(sf &ast.SourceFileData, node_in mem.NodeId) bool {
	mut node := node_in
	for node != mem.nil_node_id {
		k := sf.kind(node)
		if k == .parenthesized_expression {
			node = fast_expr_of(sf, node)
		} else if k == .prefix_unary_expression
			&& fast_op_kind(sf, node) == .exclamation_token {
			node = fast_operand_of(sf, node)
		} else {
			return is_logical_or_coalescing_binary_expression(sf, node)
		}
	}
	return false
}

pub fn is_dotted_name(sf &ast.SourceFileData, node mem.NodeId) bool {
	match sf.kind(node) {
		.identifier, .this_keyword, .super_keyword, .meta_property {
			return true
		}
		.property_access_expression, .parenthesized_expression {
			return is_dotted_name(sf, fast_expr_of(sf, node))
		}
		else {
			return false
		}
	}
}

pub fn is_left_hand_side_expression(sf &ast.SourceFileData, node mem.NodeId) bool {
	mut cur := node
	for cur != mem.nil_node_id && sf.kind(cur) == .partially_emitted_expression {
		cur = fast_expr_of(sf, cur)
	}
	return match sf.kind(cur) {
		.property_access_expression, .element_access_expression, .new_expression,
		.call_expression, .jsx_element, .jsx_self_closing_element, .jsx_fragment,
		.tagged_template_expression, .array_literal_expression, .parenthesized_expression,
		.object_literal_expression, .class_expression, .function_expression, .identifier,
		.private_identifier, .regular_expression_literal, .numeric_literal, .big_int_literal,
		.string_literal, .no_substitution_template_literal, .template_expression,
		.false_keyword, .null_keyword, .this_keyword, .true_keyword, .super_keyword,
		.non_null_expression, .expression_with_type_arguments, .meta_property,
		.import_keyword, .missing_declaration {
			true
		}
		else {
			false
		}
	}
}

pub fn is_push_or_unshift_identifier(sf &ast.SourceFileData, node mem.NodeId) bool {
	if sf.kind(node) != .identifier {
		return false
	}
	t := sf.tree.identifier_text(node)
	return t == 'push' || t == 'unshift'
}

@[inline]
pub fn is_push_or_unshift_identifier_atom(sf &ast.SourceFileData, node mem.NodeId, push_atom mem.AtomId, unshift_atom mem.AtomId) bool {
	if (push_atom == mem.empty_atom_id && unshift_atom == mem.empty_atom_id)
		|| sf.kind(node) != .identifier {
		return false
	}
	a := fast_ident_atom(sf, node)
	return (push_atom != mem.empty_atom_id && a == push_atom)
		|| (unshift_atom != mem.empty_atom_id && a == unshift_atom)
}

pub fn is_potentially_executable_node(sf &ast.SourceFileData, node mem.NodeId) bool {
	k := sf.kind(node)
	if u16(k) >= u16(ast.kind_first_statement) && u16(k) <= u16(ast.kind_last_statement) {
		if k == .variable_statement {
			decl_list := fast_decl_list_of(sf, node)
			if (get_combined_node_flags(sf, decl_list) & ast.nf_block_scoped) != 0 {
				return true
			}
			decls := fast_decls_of(sf, decl_list)
			for d in sf.tree.list_slice(decls) {
				if fast_init_of(sf, d) != mem.nil_node_id {
					return true
				}
			}
			return false
		}
		return true
	}
	return k == .class_declaration || k == .enum_declaration || k == .module_declaration
}

pub fn is_declaration_statement(sf &ast.SourceFileData, node mem.NodeId) bool {
	return match sf.kind(node) {
		.function_declaration, .missing_declaration, .class_declaration, .interface_declaration,
		.type_alias_declaration, .js_type_alias_declaration, .enum_declaration,
		.module_declaration, .import_declaration, .js_import_declaration,
		.import_equals_declaration, .export_declaration, .export_assignment,
		.namespace_export_declaration {
			true
		}
		else {
			false
		}
	}
}

pub fn is_immediately_invoked_function_expression(sf &ast.SourceFileData, fn_node mem.NodeId) mem.NodeId {
	k := sf.kind(fn_node)
	if k != .function_expression && k != .arrow_function {
		return mem.nil_node_id
	}
	mut prev := fn_node
	mut parent := sf.tree.parent(fn_node)
	for parent != mem.nil_node_id && sf.kind(parent) == .parenthesized_expression {
		prev = parent
		parent = sf.tree.parent(parent)
	}
	if parent != mem.nil_node_id && sf.kind(parent) == .call_expression
		&& fast_expr_of(sf, parent) == prev {
		return parent
	}
	return mem.nil_node_id
}

pub fn is_identifier_name(sf &ast.SourceFileData, node mem.NodeId) bool {
	parent := sf.tree.parent(node)
	if parent == mem.nil_node_id {
		return false
	}
	match sf.kind(parent) {
		.property_declaration, .property_signature, .method_declaration, .method_signature,
		.get_accessor, .set_accessor, .enum_member, .property_assignment,
		.property_access_expression {
			return fast_name_of(sf, parent) == node
		}
		.qualified_name {
			return fast_right_of(sf, parent) == node
		}
		.binding_element, .import_specifier {
			return fast_prop_name_of(sf, parent) == node
		}
		.export_specifier, .jsx_attribute, .jsx_self_closing_element, .jsx_opening_element,
		.jsx_closing_element {
			return true
		}
		else {
			return false
		}
	}
}

pub fn is_in_top_level_context(sf &ast.SourceFileData, node_in mem.NodeId) bool {
	mut node := node_in
	if sf.kind(node) == .identifier {
		parent := sf.tree.parent(node)
		pk := sf.kind(parent)
		if (pk == .class_declaration || pk == .function_declaration)
			&& fast_name_of(sf, parent) == node {
			node = parent
		}
	}
	mut cur := sf.tree.parent(node)
	for cur != mem.nil_node_id {
		k := sf.kind(cur)
		match k {
			.computed_property_name {
				cur = sf.tree.parent(cur)
				if cur != mem.nil_node_id {
					cur = sf.tree.parent(cur)
				}
				continue
			}
			.decorator {
				p := sf.tree.parent(cur)
				if sf.kind(p) == .parameter {
					cur = sf.tree.parent(p)
				} else {
					cur = p
				}
			}
			.arrow_function, .function_declaration, .function_expression, .module_declaration,
			.class_static_block_declaration, .property_declaration, .property_signature,
			.method_declaration, .method_signature, .constructor, .get_accessor,
			.set_accessor, .call_signature, .construct_signature, .index_signature,
			.enum_declaration, .source_file {
				return k == .source_file
			}
			else {}
		}
		cur = sf.tree.parent(cur)
	}
	return false
}

pub fn is_part_of_type_query(sf &ast.SourceFileData, node_in mem.NodeId) bool {
	mut node := node_in
	for node != mem.nil_node_id
		&& (sf.kind(node) == .qualified_name || sf.kind(node) == .identifier) {
		node = sf.tree.parent(node)
	}
	return sf.kind(node) == .type_query
}

pub fn get_symbol_name_for_private_identifier(containing_class_sym mem.SymbolId, description string) string {
	return '${internal_symbol_name_prefix}#${u32(containing_class_sym)}@${description}'
}

pub fn is_locals_container(sf &ast.SourceFileData, node mem.NodeId) bool {
	return (get_container_flags(sf, node) & container_has_locals) != 0
}
