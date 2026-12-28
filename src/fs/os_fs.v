module fs

import os
import sync
import sync.stdatomic

$if linux && !freestanding && !syscalls {
	#include <pthread.h>
	#include <sys/syscall.h>

	fn C.syscall(number i64, args ...voidptr) i64
	fn C.pthread_key_create(key &C.pthread_key_t, dtor voidptr) i32
	fn C.pthread_getspecific(key C.pthread_key_t) voidptr
	fn C.pthread_setspecific(key C.pthread_key_t, val voidptr) i32
}

$if linux && !freestanding && !syscalls {
	struct OsReadTlsState {
	mut:
		init_state u32
		key        C.pthread_key_t
	}

	const g_os_read_tls = &OsReadTlsState{}

	fn os_read_tls_dtor(ptr voidptr) {
		if !isnil(ptr) {
			unsafe {
				C.free(ptr)
			}
		}
	}

	@[inline]
	pub fn get_os_read_tls_scratch() &u8 {
		mut st := unsafe { g_os_read_tls }
		for {
			cur := stdatomic.load_u32(&st.init_state)
			if cur == 2 {
				break
			}
			if cur == 0 && stdatomic.compare_and_swap_u32(&st.init_state, 0, 1) {
				rc := unsafe { C.pthread_key_create(&st.key, voidptr(os_read_tls_dtor)) }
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
			return unsafe { &u8(ptr) }
		}
		buf := unsafe { C.malloc(65536) }
		if isnil(buf) {
			return unsafe { nil }
		}
		if unsafe { C.pthread_setspecific(st.key, buf) } != 0 {
			unsafe {
				C.free(buf)
			}
			return unsafe { nil }
		}
		return unsafe { &u8(buf) }
	}
}

fn detect_case_sensitivity() bool {
	$if windows {
		return false
	}
	exe := os.executable()
	if exe == '' {
		return true
	}
	// Swap case of basename to detect case-insensitive filesystems (e.g. macOS APFS/HFS+)
	dir := os.dir(exe)
	base := os.base(exe)
	mut swapped := []u8{len: base.len}
	mut changed := false
	for i in 0 .. base.len {
		c := base[i]
		if c >= `a` && c <= `z` {
			swapped[i] = c - (`a` - `A`)
			changed = true
		} else if c >= `A` && c <= `Z` {
			swapped[i] = c + (`a` - `A`)
			changed = true
		} else {
			swapped[i] = c
		}
	}
	if !changed {
		return true
	}
	probe := os.join_path(dir, swapped.bytestr())
	return !os.exists(probe)
}

pub struct OsFS {
pub:
	case_sensitive bool
}

$if linux {
	fn C.opendir(&char) voidptr
	fn C.readdir(voidptr) &C.dirent
	fn C.closedir(voidptr) i32
}

pub fn new_os_fs() &OsFS {
	return &OsFS{
		case_sensitive: detect_case_sensitivity()
	}
}

pub fn new_os_fs_with_case(case_sensitive bool) &OsFS {
	return &OsFS{
		case_sensitive: case_sensitive
	}
}

pub fn (f &OsFS) use_case_sensitive_file_names() bool {
	return f.case_sensitive
}

@[inline]
fn os_linux_newfstatat(path string, st &C.stat, flags int) int {
	$if linux && !freestanding && !syscalls {
		if path.len == 0 {
			return -1
		}
		if unsafe { path.str[path.len] == 0 } {
			return int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(st), voidptr(i64(flags))) })
		}
		tls_ptr := get_os_read_tls_scratch()
		if !isnil(tls_ptr) && path.len < 65536 {
			unsafe {
				C.memcpy(tls_ptr, path.str, path.len)
				tls_ptr[path.len] = 0
				return int(C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(tls_ptr),
					voidptr(st), voidptr(i64(flags))))
			}
		}
		buf := unsafe { malloc_noscan(path.len + 1) }
		if isnil(buf) {
			return -1
		}
		unsafe {
			C.memcpy(buf, path.str, path.len)
			buf[path.len] = 0
		}
		rc := int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(buf), voidptr(st), voidptr(i64(flags))) })
		unsafe {
			free(buf)
		}
		return rc
	}
	return -1
}

pub fn (f &OsFS) file_exists(path string) bool {
	$if linux && !freestanding && !syscalls {
		if path == '' {
			return false
		}
		mut st := C.stat{}
		return os_linux_newfstatat(path, &st, 0) == 0 && (st.st_mode & os.s_ifmt) == os.s_ifreg
	}
	return os.is_file(path)
}

pub fn (f &OsFS) directory_exists(path string) bool {
	$if linux && !freestanding && !syscalls {
		if path == '' {
			return false
		}
		mut st := C.stat{}
		return os_linux_newfstatat(path, &st, 0) == 0 && (st.st_mode & os.s_ifmt) == os.s_ifdir
	}
	return os.is_dir(path)
}

@[inline]
fn decode_os_scratch_bytes(src &u8, total int) string {
	if total <= 0 {
		return ''
	}
	if total >= 3 && unsafe { src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF } {
		n := total - 3
		mut out := unsafe { malloc_noscan(n + 1) }
		if isnil(out) {
			return ''
		}
		unsafe {
			if n > 0 {
				vmemcpy(out, src + 3, n)
			}
			out[n] = 0
			return tos(out, n)
		}
	}
	if _unlikely_(total >= 2 && unsafe {
		(src[0] == 0xFF && src[1] == 0xFE) || (src[0] == 0xFE && src[1] == 0xFF)
	}) {
		return decode_utf16_source_bytes(unsafe { tos(src, total) })
	}
	mut out := unsafe { malloc_noscan(total + 1) }
	if isnil(out) {
		return ''
	}
	unsafe {
		vmemcpy(out, src, total)
		out[total] = 0
		return tos(out, total)
	}
}

pub fn (f &OsFS) read_file(path string) ?string {
	$if linux && !freestanding && !syscalls {
		if path.len == 0 {
			return none
		}
		if !path.starts_with('/proc/') && !path.starts_with('/sys/') {
			fd := unsafe { C.open(&char(path.str), C.O_RDONLY | C.O_CLOEXEC, 0) }
			if fd < 0 {
				return none
			}
			tls_ptr := get_os_read_tls_scratch()
			if !isnil(tls_ptr) {
				mut total := 0
				for total < 65536 {
					n := unsafe { C.read(fd, tls_ptr + total, 65536 - total) }
					if n < 0 {
						if C.errno == C.EINTR {
							continue
						}
						unsafe {
							C.close(fd)
						}
						return none
					}
					if n == 0 {
						unsafe {
							C.close(fd)
						}
						return decode_os_scratch_bytes(tls_ptr, total)
					}
					total += int(n)
					if total < 65536 {
						unsafe {
							C.close(fd)
						}
						return decode_os_scratch_bytes(tls_ptr, total)
					}
				}
				mut st := C.stat{}
				if unsafe { C.fstat(fd, &st) } != 0 {
					unsafe {
						C.close(fd)
					}
					return none
				}
				if (st.st_mode & os.s_ifmt) != os.s_ifreg {
					unsafe {
						C.close(fd)
					}
					return none
				}
				sz := int(st.st_size)
				if sz <= total {
					unsafe {
						C.close(fd)
					}
					return decode_os_scratch_bytes(tls_ptr, total)
				}
				mut buf := unsafe { malloc_noscan(sz + 1) }
				if isnil(buf) {
					unsafe {
						C.close(fd)
					}
					return none
				}
				unsafe {
					vmemcpy(buf, tls_ptr, total)
				}
				for total < sz {
					n := unsafe { C.read(fd, &u8(buf) + total, sz - total) }
					if n < 0 {
						if C.errno == C.EINTR {
							continue
						}
						unsafe {
							C.close(fd)
							free(buf)
						}
						return none
					}
					if n == 0 {
						break
					}
					total += int(n)
				}
				unsafe {
					C.close(fd)
				}
				if total >= 3 && unsafe { buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF } {
					unsafe {
						vmemmove(buf, buf + 3, total - 3)
						buf[total - 3] = 0
						return tos(buf, total - 3)
					}
				}
				if total >= 2 && unsafe {
					(buf[0] == 0xFF && buf[1] == 0xFE) || (buf[0] == 0xFE && buf[1] == 0xFF)
				} {
					raw := unsafe { tos(buf, total) }
					decoded := decode_utf16_source_bytes(raw)
					unsafe {
						free(buf)
					}
					return decoded
				}
				unsafe {
					buf[total] = 0
					return tos(buf, total)
				}
			}
			sptr := unsafe { &u8(malloc_noscan(4096)) }
			if isnil(sptr) {
				unsafe {
					C.close(fd)
				}
				return none
			}
			mut total := 0
			for total < 4096 {
				n := unsafe { C.read(fd, sptr + total, 4096 - total) }
				if n < 0 {
					if C.errno == C.EINTR {
						continue
					}
					unsafe {
						C.close(fd)
						free(sptr)
					}
					return none
				}
				if n == 0 {
					unsafe {
						C.close(fd)
					}
					out := decode_os_scratch_bytes(sptr, total)
					unsafe {
						free(sptr)
					}
					return out
				}
				total += int(n)
				if total < 4096 {
					unsafe {
						C.close(fd)
					}
					out := decode_os_scratch_bytes(sptr, total)
					unsafe {
						free(sptr)
					}
					return out
				}
			}
			mut st := C.stat{}
			if unsafe { C.fstat(fd, &st) } != 0 {
				unsafe {
					C.close(fd)
					free(sptr)
				}
				return none
			}
			if (st.st_mode & os.s_ifmt) != os.s_ifreg {
				unsafe {
					C.close(fd)
					free(sptr)
				}
				return none
			}
			sz := int(st.st_size)
			if sz <= total {
				unsafe {
					C.close(fd)
				}
				out := decode_os_scratch_bytes(sptr, total)
				unsafe {
					free(sptr)
				}
				return out
			}
			mut buf := unsafe { malloc_noscan(sz + 1) }
			if isnil(buf) {
				unsafe {
					C.close(fd)
					free(sptr)
				}
				return none
			}
			unsafe {
				vmemcpy(buf, sptr, total)
				free(sptr)
			}
			for total < sz {
				n := unsafe { C.read(fd, &u8(buf) + total, sz - total) }
				if n < 0 {
					if C.errno == C.EINTR {
						continue
					}
					unsafe {
						C.close(fd)
						free(buf)
					}
					return none
				}
				if n == 0 {
					break
				}
				total += int(n)
			}
			unsafe {
				C.close(fd)
			}
			if total >= 3 && unsafe { buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF } {
				unsafe {
					vmemmove(buf, buf + 3, total - 3)
					buf[total - 3] = 0
					return tos(buf, total - 3)
				}
			}
			if total >= 2 && unsafe {
				(buf[0] == 0xFF && buf[1] == 0xFE) || (buf[0] == 0xFE && buf[1] == 0xFF)
			} {
				raw := unsafe { tos(buf, total) }
				decoded := decode_utf16_source_bytes(raw)
				unsafe {
					free(buf)
				}
				return decoded
			}
			unsafe {
				buf[total] = 0
				return tos(buf, total)
			}
		}
		content := os.read_file(path) or { return none }
		return decode_source_bytes(content)
	}
	content := os.read_file(path) or { return none }
	return decode_source_bytes(content)
}

@[direct_array_access]
fn decode_source_bytes(raw string) string {
	if raw.len >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF {
		trimmed := raw[3..].clone()
		unsafe { raw.free() }
		return trimmed
	}
	if _unlikely_(raw.len >= 2 && ((raw[0] == 0xFF && raw[1] == 0xFE) || (raw[0] == 0xFE && raw[1] == 0xFF))) {
		decoded := decode_utf16_source_bytes(raw)
		unsafe { raw.free() }
		return decoded
	}
	return raw
}

@[direct_array_access; noinline]
fn decode_utf16_source_bytes(raw string) string {
	is_le := raw[0] == 0xFF
	mut out := []u8{cap: raw.len}
	mut i := 2
	for i + 1 < raw.len {
		code := if is_le {
			u32(raw[i]) | (u32(raw[i + 1]) << 8)
		} else {
			(u32(raw[i]) << 8) | u32(raw[i + 1])
		}
		i += 2
		mut cp := code
		if code >= 0xD800 && code <= 0xDBFF {
			if i + 1 < raw.len {
				low := if is_le {
					u32(raw[i]) | (u32(raw[i + 1]) << 8)
				} else {
					(u32(raw[i]) << 8) | u32(raw[i + 1])
				}
				if low >= 0xDC00 && low <= 0xDFFF {
					cp = 0x10000 + (((code - 0xD800) << 10) | (low - 0xDC00))
					i += 2
				} else {
					cp = 0xFFFD
				}
			} else {
				cp = 0xFFFD
			}
		} else if code >= 0xDC00 && code <= 0xDFFF {
			cp = 0xFFFD
		}
		if cp < 0x80 {
			out << u8(cp)
		} else if cp < 0x800 {
			out << u8(0xC0 | (cp >> 6))
			out << u8(0x80 | (cp & 0x3F))
		} else if cp < 0x10000 {
			out << u8(0xE0 | (cp >> 12))
			out << u8(0x80 | ((cp >> 6) & 0x3F))
			out << u8(0x80 | (cp & 0x3F))
		} else {
			out << u8(0xF0 | (cp >> 18))
			out << u8(0x80 | ((cp >> 12) & 0x3F))
			out << u8(0x80 | ((cp >> 6) & 0x3F))
			out << u8(0x80 | (cp & 0x3F))
		}
	}
	return out.bytestr()
}

pub fn (mut f OsFS) write_file(path string, data string) ! {
	dir := os.dir(path)
	if dir != '' && dir != '.' && !os.is_dir(dir) {
		os.mkdir_all(dir)!
	}
	os.write_file(path, data)!
}

pub fn (mut f OsFS) remove(path string) ! {
	if os.is_dir(path) {
		os.rmdir_all(path)!
	} else if os.exists(path) {
		os.rm(path)!
	}
}

@[direct_array_access]
fn build_cpath_buf(buf_ptr &u8, buf_cap int, dir string, has_slash bool, bptr &u8) bool {
	mut buf := unsafe { buf_ptr }
	mut n := 0
	if dir.len + 2 >= buf_cap {
		return false
	}
	unsafe {
		vmemcpy(buf, dir.str, dir.len)
	}
	n = dir.len
	if !has_slash {
		unsafe {
			buf[n] = `/`
		}
		n++
	}
	mut j := 0
	for {
		c := unsafe { bptr[j] }
		if c == 0 {
			break
		}
		if n + 1 >= buf_cap {
			return false
		}
		unsafe {
			buf[n] = c
		}
		n++
		j++
	}
	unsafe {
		buf[n] = 0
	}
	return true
}

@[noinline]
fn append_accessible_special_entry(mut res AccessibleEntries, path string, has_slash bool, name string, d_type u8, bptr &u8, mut cbuf_ptr &u8) {
	if isnil(cbuf_ptr) {
		unsafe {
			cbuf_ptr = &u8(malloc_noscan(4096))
		}
	}
	cptr := cbuf_ptr
	mut st := C.stat{}
	mut lst := C.stat{}
	if d_type == 10 {
		// DT_LNK: symlink -> 1 stat call for target type (zero heap path alloc)
		res.symlinks << name
		if !isnil(cptr) && build_cpath_buf(cptr, 4096, path, has_slash, bptr) {
			$if linux && !freestanding && !syscalls {
				if unsafe {
					C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(cptr),
						voidptr(&st), voidptr(i64(0)))
				} == 0 {
					m := st.st_mode & os.s_ifmt
					if m == os.s_ifdir {
						res.directories << name
					} else if m == os.s_ifreg {
						res.files << name
					}
				}
			} $else {
				cpath := unsafe { &char(cptr) }
				if unsafe { C.stat(cpath, &st) } == 0 {
					m := st.st_mode & os.s_ifmt
					if m == os.s_ifdir {
						res.directories << name
					} else if m == os.s_ifreg {
						res.files << name
					}
				}
			}
		} else {
			full := if has_slash { path + name } else { path + '/' + name }
			if fst := os.stat(full) {
				ft := fst.get_filetype()
				if ft == .directory {
					res.directories << name
				} else if ft == .regular {
					res.files << name
				}
			}
		}
		return
	}
	// DT_UNKNOWN or other: 1 lstat (+ 1 stat only if symlink)
	if !isnil(cptr) && build_cpath_buf(cptr, 4096, path, has_slash, bptr) {
		$if linux && !freestanding && !syscalls {
			if unsafe {
				C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(cptr), voidptr(&lst),
					voidptr(i64(0x100)))
			} == 0 {
				lm := lst.st_mode & os.s_ifmt
				if lm == os.s_iflnk {
					res.symlinks << name
					if unsafe {
						C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(cptr),
							voidptr(&st), voidptr(i64(0)))
					} == 0 {
						m := st.st_mode & os.s_ifmt
						if m == os.s_ifdir {
							res.directories << name
						} else if m == os.s_ifreg {
							res.files << name
						}
					}
				} else if lm == os.s_ifdir {
					res.directories << name
				} else if lm == os.s_ifreg {
					res.files << name
				}
			}
		} $else {
			cpath := unsafe { &char(cptr) }
			if unsafe { C.lstat(cpath, &lst) } == 0 {
				lm := lst.st_mode & os.s_ifmt
				if lm == os.s_iflnk {
					res.symlinks << name
					if unsafe { C.stat(cpath, &st) } == 0 {
						m := st.st_mode & os.s_ifmt
						if m == os.s_ifdir {
							res.directories << name
						} else if m == os.s_ifreg {
							res.files << name
						}
					}
				} else if lm == os.s_ifdir {
					res.directories << name
				} else if lm == os.s_ifreg {
					res.files << name
				}
			}
		}
	} else {
		full := if has_slash { path + name } else { path + '/' + name }
		if flst := os.lstat(full) {
			lft := flst.get_filetype()
			if lft == .symbolic_link {
				res.symlinks << name
				if fst := os.stat(full) {
					ft := fst.get_filetype()
					if ft == .directory {
						res.directories << name
					} else if ft == .regular {
						res.files << name
					}
				}
			} else if lft == .directory {
				res.directories << name
			} else if lft == .regular {
				res.files << name
			}
		}
	}
}

@[direct_array_access]
pub fn (mut f OsFS) get_accessible_entries(path string) AccessibleEntries {
	mut res := AccessibleEntries{}
	$if linux && !freestanding && !syscalls {
		if path == '' {
			return res
		}
		has_slash := path[path.len - 1] == `/` || path[path.len - 1] == `\\`
		tls_ptr := get_os_read_tls_scratch()
		owns_dptr := isnil(tls_ptr)
		dbuf_cap := if owns_dptr { 16384 } else { 65536 }
		dptr := if owns_dptr { unsafe { &u8(malloc_noscan(dbuf_cap)) } } else { tls_ptr }
		if isnil(dptr) {
			return res
		}
		mut special_cbuf := unsafe { &u8(nil) }
		defer {
			if !isnil(special_cbuf) {
				unsafe {
					free(special_cbuf)
				}
			}
			if owns_dptr {
				unsafe {
					free(dptr)
				}
			}
		}
		mut fd := -1
		unsafe {
			if path.str[path.len] == 0 {
				fd = int(C.syscall(C.SYS_openat, voidptr(i64(-100)), voidptr(path.str),
					voidptr(i64(C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)), voidptr(i64(0))))
			} else if path.len < dbuf_cap {
				C.memcpy(dptr, path.str, path.len)
				dptr[path.len] = 0
				fd = int(C.syscall(C.SYS_openat, voidptr(i64(-100)), voidptr(dptr),
					voidptr(i64(C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)), voidptr(i64(0))))
			} else {
				pz := path.clone()
				fd = int(C.syscall(C.SYS_openat, voidptr(i64(-100)), voidptr(pz.str),
					voidptr(i64(C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC)), voidptr(i64(0))))
				pz.free()
			}
		}
		if fd < 0 {
			return res
		}
		for {
			nr := int(unsafe { C.syscall(C.SYS_getdents64, voidptr(i64(fd)), voidptr(dptr), voidptr(i64(dbuf_cap))) })
			if nr == 0 {
				break
			}
			if nr < 0 {
				if C.errno == C.EINTR {
					continue
				}
				break
			}
			mut bpos := 0
			for bpos + 19 <= nr {
				reclen := unsafe { int(u16(dptr[bpos + 16]) | (u16(dptr[bpos + 17]) << 8)) }
				if reclen < 20 || bpos + reclen > nr {
					break
				}
				d_type := unsafe { dptr[bpos + 18] }
				bptr := unsafe { dptr + bpos + 19 }
				max_nlen := reclen - 19
				mut nlen := 0
				for nlen < max_nlen && unsafe { bptr[nlen] } != 0 {
					nlen++
				}
				bpos += reclen
				if nlen == 0 || (nlen == 1 && unsafe { bptr[0] } == `.`)
					|| (nlen == 2 && unsafe { bptr[0] == `.` && bptr[1] == `.` }) {
					continue
				}
				mut sptr := unsafe { malloc_noscan(nlen + 1) }
				if isnil(sptr) {
					continue
				}
				unsafe {
					if nlen <= 24 {
						for ni in 0 .. nlen {
							sptr[ni] = bptr[ni]
						}
					} else {
						vmemcpy(sptr, bptr, nlen)
					}
					sptr[nlen] = 0
				}
				name := unsafe { tos(sptr, nlen) }
				if d_type == 8 {
					// DT_REG: regular file, not a symlink (0 stat calls)
					if res.files.len == 0 {
						est := if nr > 256 { (nr >> 5) + 4 } else { 8 }
						res.files = []string{cap: est}
					}
					res.files << name
				} else if d_type == 4 {
					// DT_DIR: directory, not a symlink (0 stat calls)
					if res.directories.len == 0 {
						d_est := if nr > 1024 { 16 } else { 4 }
						res.directories = []string{cap: d_est}
					}
					res.directories << name
				} else {
					append_accessible_special_entry(mut res, path, has_slash, name, d_type,
						bptr, mut special_cbuf)
				}
			}
		}
		unsafe {
			C.syscall(C.SYS_close, voidptr(i64(fd)))
		}
	} $else {
		names := os.ls(path) or { return res }
		for name in names {
			full := os.join_path(path, name)
			if lst := os.lstat(full) {
				lft := lst.get_filetype()
				if lft == .symbolic_link {
					res.symlinks << name
					if st := os.stat(full) {
						ft := st.get_filetype()
						if ft == .directory {
							res.directories << name
						} else if ft == .regular {
							res.files << name
						}
					}
				} else if lft == .directory {
					res.directories << name
				} else if lft == .regular {
					res.files << name
				}
			}
		}
	}
	if res.files.len > 1 {
		res.files.sort()
	}
	if res.directories.len > 1 {
		res.directories.sort()
	}
	if res.symlinks.len > 1 {
		res.symlinks.sort()
	}
	return res
}

pub fn (f &OsFS) realpath(path string) string {
	rp := os.real_path(path)
	if rp == '' {
		return normalize_slashes(path)
	}
	return normalize_slashes(rp)
}

pub fn (f &OsFS) stat(path string) FileStat {
	$if linux && !freestanding && !syscalls {
		if path == '' {
			return FileStat{}
		}
		mut lst := C.stat{}
		if os_linux_newfstatat(path, &lst, 0x100) != 0 {
			return FileStat{}
		}
		lm := lst.st_mode & os.s_ifmt
		if lm == os.s_iflnk {
			mut st := C.stat{}
			if os_linux_newfstatat(path, &st, 0) != 0 {
				return FileStat{
					exists:     true
					is_symlink: true
					size:       u64(lst.st_size)
					mtime_sec:  i64(lst.st_mtime)
					mtime_ns:   0
				}
			}
			m := st.st_mode & os.s_ifmt
			return FileStat{
				exists:     true
				is_dir:     m == os.s_ifdir
				is_file:    m == os.s_ifreg
				is_symlink: true
				size:       u64(st.st_size)
				mtime_sec:  i64(st.st_mtime)
				mtime_ns:   0
			}
		}
		return FileStat{
			exists:     true
			is_dir:     lm == os.s_ifdir
			is_file:    lm == os.s_ifreg
			is_symlink: false
			size:       u64(lst.st_size)
			mtime_sec:  i64(lst.st_mtime)
			mtime_ns:   0
		}
	}
	lst := os.lstat(path) or { return FileStat{} }
	lft := lst.get_filetype()
	if lft == .symbolic_link {
		st := os.stat(path) or {
			return FileStat{
				exists:     true
				is_symlink: true
				size:       lst.size
				mtime_sec:  i64(lst.mtime)
				mtime_ns:   0
			}
		}
		ft := st.get_filetype()
		return FileStat{
			exists:     true
			is_dir:     ft == .directory
			is_file:    ft == .regular
			is_symlink: true
			size:       st.size
			mtime_sec:  i64(st.mtime)
			mtime_ns:   0
		}
	}
	return FileStat{
		exists:     true
		is_dir:     lft == .directory
		is_file:    lft == .regular
		is_symlink: false
		size:       lst.size
		mtime_sec:  i64(lst.mtime)
		mtime_ns:   0
	}
}

// DirCache is a thread-safe cached VFS wrapper (directory entries, existence, realpath, stat).
pub struct DirCache {
mut:
	base         VFS
	enabled      u64 = 1
	gen          u64
	mu           sync.RwMutex
	file_exists_ map[string]bool
	dir_exists_  map[string]bool
	entries_     map[string]AccessibleEntries
	realpath_    map[string]string
	stat_        map[string]FileStat
}

pub fn new_dir_cache(base VFS) &DirCache {
	return &DirCache{
		base:    base
		enabled: 1
	}
}

pub fn (mut c DirCache) enable() {
	stdatomic.store_u64(&c.enabled, 1)
}

pub fn (mut c DirCache) disable_and_clear() {
	stdatomic.store_u64(&c.enabled, 0)
	c.clear()
}

pub fn (mut c DirCache) clear() {
	c.mu.lock()
	c.gen++
	unsafe {
		c.file_exists_.free()
		c.dir_exists_.free()
		c.entries_.free()
		c.realpath_.free()
		c.stat_.free()
	}
	c.file_exists_ = map[string]bool{}
	c.dir_exists_ = map[string]bool{}
	c.entries_ = map[string]AccessibleEntries{}
	c.realpath_ = map[string]string{}
	c.stat_ = map[string]FileStat{}
	c.mu.unlock()
}

pub fn (mut c DirCache) invalidate(path string) {
	c.mu.lock()
	c.gen++
	c.file_exists_.delete(path)
	c.dir_exists_.delete(path)
	c.entries_.delete(path)
	c.realpath_.delete(path)
	c.stat_.delete(path)
	parent := get_directory_path(path)
	if parent != '' {
		c.entries_.delete(parent)
	}
	c.mu.unlock()
}

pub fn (c &DirCache) use_case_sensitive_file_names() bool {
	return c.base.use_case_sensitive_file_names()
}

@[direct_array_access]
fn sorted_str_contains(arr []string, target string) bool {
	mut lo := 0
	mut hi := arr.len - 1
	for lo <= hi {
		mid := int(u32(lo + hi) >> 1)
		v := arr[mid]
		if v == target {
			return true
		}
		if v < target {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return false
}

pub fn (c &DirCache) file_exists(path string) bool {
	mut self := unsafe { c }
	mut g := u64(0)
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		self.mu.rlock()
		g = self.gen
		if v := self.file_exists_[path] {
			self.mu.runlock()
			return v
		}
		if self.entries_.len > 0 && c.base.use_case_sensitive_file_names() {
			parent := get_directory_path(path)
			base := get_base_file_name(path)
			if base != '' && parent != '' && parent != path {
				if ent := self.entries_[parent] {
					res := sorted_str_contains(ent.files, base)
					self.mu.runlock()
					return res
				}
			}
		}
		self.mu.runlock()
	}
	res := self.base.file_exists(path)
	if en && stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.lock()
		if self.gen == g {
			self.file_exists_[path.clone()] = res
		}
		self.mu.unlock()
	}
	return res
}

pub fn (c &DirCache) directory_exists(path string) bool {
	mut self := unsafe { c }
	mut g := u64(0)
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		self.mu.rlock()
		g = self.gen
		if v := self.dir_exists_[path] {
			self.mu.runlock()
			return v
		}
		if self.entries_.len > 0 && c.base.use_case_sensitive_file_names() {
			trimmed := remove_trailing_directory_separator(path)
			parent := get_directory_path(trimmed)
			base := get_base_file_name(trimmed)
			if base != '' && parent != '' && parent != trimmed {
				if ent := self.entries_[parent] {
					res := sorted_str_contains(ent.directories, base)
					self.mu.runlock()
					return res
				}
			}
		}
		self.mu.runlock()
	}
	res := self.base.directory_exists(path)
	if en && stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.lock()
		if self.gen == g {
			self.dir_exists_[path.clone()] = res
		}
		self.mu.unlock()
	}
	return res
}

pub fn (c &DirCache) read_file(path string) ?string {
	return c.base.read_file(path)
}

pub fn (mut c DirCache) write_file(path string, data string) ! {
	c.base.write_file(path, data)!
	c.invalidate(path)
}

pub fn (mut c DirCache) remove(path string) ! {
	c.base.remove(path)!
	c.invalidate(path)
}

pub fn (mut c DirCache) get_accessible_entries(path string) AccessibleEntries {
	mut g := u64(0)
	en := stdatomic.load_u64(&c.enabled) != 0
	if en {
		c.mu.rlock()
		g = c.gen
		if v := c.entries_[path] {
			c.mu.runlock()
			return v
		}
		c.mu.runlock()
	}
	res := c.base.get_accessible_entries(path)
	if en && stdatomic.load_u64(&c.enabled) != 0 {
		c.mu.lock()
		if c.gen == g {
			c.entries_[path.clone()] = res
		}
		c.mu.unlock()
	}
	return res
}

pub fn (c &DirCache) realpath(path string) string {
	mut self := unsafe { c }
	mut g := u64(0)
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		self.mu.rlock()
		g = self.gen
		if v := self.realpath_[path] {
			self.mu.runlock()
			return v
		}
		self.mu.runlock()
	}
	res := self.base.realpath(path)
	if en && stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.lock()
		if self.gen == g {
			self.realpath_[path.clone()] = res
		}
		self.mu.unlock()
	}
	return res
}

pub fn (c &DirCache) stat(path string) FileStat {
	mut self := unsafe { c }
	mut g := u64(0)
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		self.mu.rlock()
		g = self.gen
		if v := self.stat_[path] {
			self.mu.runlock()
			return v
		}
		self.mu.runlock()
	}
	res := self.base.stat(path)
	if en && stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.lock()
		if self.gen == g {
			self.stat_[path.clone()] = res
		}
		self.mu.unlock()
	}
	return res
}
