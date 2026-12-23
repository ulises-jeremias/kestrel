module fs

import os
import sync
import sync.stdatomic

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

pub fn (f &OsFS) file_exists(path string) bool {
	return os.is_file(path)
}

pub fn (f &OsFS) directory_exists(path string) bool {
	return os.is_dir(path)
}

pub fn (f &OsFS) read_file(path string) ?string {
	content := os.read_file(path) or { return none }
	return decode_source_bytes(content)
}

fn decode_source_bytes(raw string) string {
	if raw.len >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF {
		return raw[3..]
	}
	if raw.len >= 2 && ((raw[0] == 0xFF && raw[1] == 0xFE) || (raw[0] == 0xFE && raw[1] == 0xFF)) {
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
	return raw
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

pub fn (mut f OsFS) get_accessible_entries(path string) AccessibleEntries {
	mut res := AccessibleEntries{}
	names := os.ls(path) or { return res }
	for name in names {
		full := os.join_path(path, name)
		is_link := os.is_link(full)
		if is_link {
			res.symlinks << name
		}
		if os.is_dir(full) {
			res.directories << name
		} else if os.is_file(full) {
			res.files << name
		}
	}
	res.files.sort()
	res.directories.sort()
	res.symlinks.sort()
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
	st := os.stat(path) or { return FileStat{} }
	is_link := os.is_link(path)
	is_dir := os.is_dir(path)
	is_file := os.is_file(path)
	return FileStat{
		exists: true
		is_dir: is_dir
		is_file: is_file
		is_symlink: is_link
		size: st.size
		mtime_sec: i64(st.mtime)
		mtime_ns: 0
	}
}

// DirCache is a thread-safe cached VFS wrapper (directory entries, existence, realpath, stat).
pub struct DirCache {
mut:
	base         VFS
	enabled      u64 = 1
	mu           sync.RwMutex
	file_exists_ map[string]bool
	dir_exists_  map[string]bool
	entries_     map[string]AccessibleEntries
	realpath_    map[string]string
	stat_        map[string]FileStat
}

pub fn new_dir_cache(base VFS) &DirCache {
	return &DirCache{
		base: base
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
	c.file_exists_.clear()
	c.dir_exists_.clear()
	c.entries_.clear()
	c.realpath_.clear()
	c.stat_.clear()
	c.mu.unlock()
}

pub fn (mut c DirCache) invalidate(path string) {
	c.mu.lock()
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

pub fn (c &DirCache) file_exists(path string) bool {
	mut self := unsafe { c }
	if stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.rlock()
		if v := self.file_exists_[path] {
			self.mu.runlock()
			return v
		}
		self.mu.runlock()
	}
	res := self.base.file_exists(path)
	if stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.lock()
		self.file_exists_[path] = res
		self.mu.unlock()
	}
	return res
}

pub fn (c &DirCache) directory_exists(path string) bool {
	mut self := unsafe { c }
	if stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.rlock()
		if v := self.dir_exists_[path] {
			self.mu.runlock()
			return v
		}
		self.mu.runlock()
	}
	res := self.base.directory_exists(path)
	if stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.lock()
		self.dir_exists_[path] = res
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
	if stdatomic.load_u64(&c.enabled) != 0 {
		c.mu.rlock()
		if v := c.entries_[path] {
			c.mu.runlock()
			return v
		}
		c.mu.runlock()
	}
	res := c.base.get_accessible_entries(path)
	if stdatomic.load_u64(&c.enabled) != 0 {
		c.mu.lock()
		c.entries_[path] = res
		c.mu.unlock()
	}
	return res
}

pub fn (c &DirCache) realpath(path string) string {
	mut self := unsafe { c }
	if stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.rlock()
		if v := self.realpath_[path] {
			self.mu.runlock()
			return v
		}
		self.mu.runlock()
	}
	res := self.base.realpath(path)
	if stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.lock()
		self.realpath_[path] = res
		self.mu.unlock()
	}
	return res
}

pub fn (c &DirCache) stat(path string) FileStat {
	mut self := unsafe { c }
	if stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.rlock()
		if v := self.stat_[path] {
			self.mu.runlock()
			return v
		}
		self.mu.runlock()
	}
	res := self.base.stat(path)
	if stdatomic.load_u64(&self.enabled) != 0 {
		self.mu.lock()
		self.stat_[path] = res
		self.mu.unlock()
	}
	return res
}
