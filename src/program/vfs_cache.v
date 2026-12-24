module program

import fs
import mem
import module as tsmod
import os
import sync
import sync.stdatomic

const vfs_cache_shards = 16
const vfs_shard_mask = u32(vfs_cache_shards - 1)
const vfs_kind_missing = u8(1)
const vfs_kind_file = u8(2)
const vfs_kind_dir = u8(3)
const vfs_kind_not_file = u8(4)
const vfs_kind_not_dir = u8(5)
const vfs_kind_symlink = u8(6)

const vfs_dt_unknown = u8(0)
const vfs_dt_dir = u8(4)
const vfs_dt_reg = u8(8)
const vfs_dt_lnk = u8(10)

struct UnmanagedStrSlot {
mut:
	hash u64
	off  u32
	len  u32
	val  u8
}

// UnmanagedStrU8Map is an open-addressed string -> u8 hash table backed by C.calloc
// so VFS path caches incur zero Boehm GC allocations and zero GC pointer scanning.
struct UnmanagedStrU8Map {
mut:
	slots      []UnmanagedStrSlot
	text_arena []u8
	mask       u32
	len        int
	grow       int
}

@[ignore_overflow; inline; noalloc]
fn hash_bytes_64(ptr &u8, n int) u64 {
	mut h := u64(0xcbf29ce484222325)
	unsafe {
		for i in 0 .. n {
			h ^= u64(ptr[i])
			h *= u64(0x100000001b3)
		}
	}
	h ^= h >> 33
	h *= u64(0xff51afd7ed558ccd)
	h ^= h >> 33
	return h | u64(1)
}

@[ignore_overflow; inline; noalloc]
fn hash_joined_bytes_64(dir_ptr &u8, dir_len int, has_sep bool, name_ptr &u8, name_len int) u64 {
	mut h := u64(0xcbf29ce484222325)
	unsafe {
		for i in 0 .. dir_len {
			h ^= u64(dir_ptr[i])
			h *= u64(0x100000001b3)
		}
		if !has_sep {
			h ^= u64(`/`)
			h *= u64(0x100000001b3)
		}
		for i in 0 .. name_len {
			h ^= u64(name_ptr[i])
			h *= u64(0x100000001b3)
		}
	}
	h ^= h >> 33
	h *= u64(0xff51afd7ed558ccd)
	h ^= h >> 33
	return h | u64(1)
}

@[direct_array_access]
fn (mut m UnmanagedStrU8Map) rehash(new_cap int) {
	mut old := unsafe { m.slots }
	mut next := mem.make_unmanaged_array[UnmanagedStrSlot](new_cap, new_cap)
	m.slots = next
	m.mask = u32(new_cap - 1)
	m.grow = (new_cap * 3) >> 2
	m.len = 0
	for i in 0 .. old.len {
		s := old[i]
		if s.hash != 0 {
			mut idx := u32(s.hash) & m.mask
			for m.slots[idx].hash != 0 {
				idx = (idx + 1) & m.mask
			}
			m.slots[idx] = s
			m.len++
		}
	}
	mem.free_unmanaged_array(mut old)
}

@[direct_array_access]
fn (m &UnmanagedStrU8Map) get(key string) u8 {
	if m.slots.len == 0 || key == '' {
		return 0
	}
	h := hash_bytes_64(key.str, key.len)
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			return 0
		}
		if s.hash == h && s.len == u32(key.len) {
			unsafe {
				if C.memcmp(&m.text_arena[s.off], key.str, key.len) == 0 {
					return s.val
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
	return 0
}

@[direct_array_access]
fn (mut m UnmanagedStrU8Map) set(key string, val u8) {
	if key == '' {
		return
	}
	if m.slots.len == 0 {
		m.rehash(64)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len * 2)
	}
	h := hash_bytes_64(key.str, key.len)
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			off := u32(m.text_arena.len)
			need := m.text_arena.len + key.len
			if need > m.text_arena.cap {
				mem.grow_unmanaged_array(mut m.text_arena, need)
			}
			unsafe {
				C.memcpy(&m.text_arena[off], key.str, key.len)
				m.text_arena.len = need
			}
			m.slots[idx] = UnmanagedStrSlot{
				hash: h
				off:  off
				len:  u32(key.len)
				val:  val
			}
			m.len++
			return
		}
		if s.hash == h && s.len == u32(key.len) {
			unsafe {
				if C.memcmp(&m.text_arena[s.off], key.str, key.len) == 0 {
					m.slots[idx].val = val
					return
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access]
fn (mut m UnmanagedStrU8Map) set_joined(dir string, name_ptr &u8, name_len int, val u8) {
	if dir == '' || name_len == 0 {
		return
	}
	has_sep := dir[dir.len - 1] == `/`
	full_len := dir.len + (if has_sep { 0 } else { 1 }) + name_len
	if m.slots.len == 0 {
		m.rehash(128)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len * 2)
	}
	h := hash_joined_bytes_64(dir.str, dir.len, has_sep, name_ptr, name_len)
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			off := u32(m.text_arena.len)
			need := m.text_arena.len + full_len
			if need > m.text_arena.cap {
				mem.grow_unmanaged_array(mut m.text_arena, need)
			}
			unsafe {
				C.memcpy(&m.text_arena[off], dir.str, dir.len)
				mut p := int(off) + dir.len
				if !has_sep {
					m.text_arena[p] = `/`
					p++
				}
				C.memcpy(&m.text_arena[p], name_ptr, name_len)
				m.text_arena.len = need
			}
			m.slots[idx] = UnmanagedStrSlot{
				hash: h
				off:  off
				len:  u32(full_len)
				val:  val
			}
			m.len++
			return
		}
		if s.hash == h && s.len == u32(full_len) {
			unsafe {
				base := &m.text_arena[s.off]
				if C.memcmp(base, dir.str, dir.len) == 0 {
					sep_ok := if has_sep { true } else { base[dir.len] == `/` }
					if sep_ok {
						n_off := dir.len + (if has_sep { 0 } else { 1 })
						if C.memcmp(base + n_off, name_ptr, name_len) == 0 {
							m.slots[idx].val = val
							return
						}
					}
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
}

fn (mut m UnmanagedStrU8Map) clear() {
	mem.free_unmanaged_array(mut m.slots)
	mem.free_unmanaged_array(mut m.text_arena)
	m.mask = 0
	m.len = 0
	m.grow = 0
}

@[heap]
struct VfsExtraMaps {
mut:
	entries_  map[string]fs.AccessibleEntries
	realpath_ map[string]string
	stat_     map[string]fs.FileStat
}

struct VfsCacheShard {
mut:
	mu           sync.RwMutex
	kind_        UnmanagedStrU8Map
	dirs_scanned UnmanagedStrU8Map
	extra        &VfsExtraMaps = unsafe { nil }
}

fn (mut sh VfsCacheShard) ensure_extra() &VfsExtraMaps {
	if isnil(sh.extra) {
		sh.extra = &VfsExtraMaps{}
	}
	return sh.extra
}

// ShardedDirCache implements fs.VFS with 16-way lock striping, unmanaged C-heap
// path/kind hash tables (zero Boehm GC maps), and single-opendir directory pre-caching.
@[heap]
pub struct ShardedDirCache {
mut:
	base     fs.VFS
	is_os_fs bool
	enabled  u64 = 1
	shards   [vfs_cache_shards]VfsCacheShard
}

// new_sharded_dir_cache creates a thread-safe 16-shard directory and stat cache wrapping `base`.
pub fn new_sharded_dir_cache(base fs.VFS) &ShardedDirCache {
	return &ShardedDirCache{
		base:     base
		is_os_fs: base is fs.OsFS
		enabled:  1
	}
}

@[ignore_overflow; inline; noalloc]
fn vfs_shard_idx(path string) int {
	mut h := u32(2166136261)
	for i in 0 .. path.len {
		h ^= u32(path[i])
		h *= u32(16777619)
	}
	return int(h & vfs_shard_mask)
}

@[inline; noalloc]
fn trim_trailing_sep_fast(path string) string {
	if path.len > 1 && path[path.len - 1] == `/` {
		return path[..path.len - 1]
	}
	return path
}

// enable turns on caching in ShardedDirCache.
pub fn (mut c ShardedDirCache) enable() {
	stdatomic.store_u64(&c.enabled, 1)
}

// disable_and_clear disables caching and clears all cached VFS entries.
pub fn (mut c ShardedDirCache) disable_and_clear() {
	stdatomic.store_u64(&c.enabled, 0)
	c.clear()
}

// clear removes all cached entries and frees unmanaged shard tables.
pub fn (mut c ShardedDirCache) clear() {
	for i in 0 .. vfs_cache_shards {
		c.shards[i].mu.lock()
		c.shards[i].kind_.clear()
		c.shards[i].dirs_scanned.clear()
		if !isnil(c.shards[i].extra) {
			unsafe {
				c.shards[i].extra.entries_.free()
				c.shards[i].extra.realpath_.free()
				c.shards[i].extra.stat_.free()
				c.shards[i].extra = nil
			}
		}
		c.shards[i].mu.unlock()
	}
}

// free releases all unmanaged memory held by ShardedDirCache.
pub fn (mut c ShardedDirCache) free() {
	c.clear()
}

// invalidate evicts cached entries for `path` and its parent directory.
pub fn (mut c ShardedDirCache) invalidate(path string) {
	norm := trim_trailing_sep_fast(path)
	parent := fs.get_directory_path(norm)
	kdir := if parent != '' && parent != norm { parent } else { norm }
	si := vfs_shard_idx(kdir)
	c.shards[si].mu.lock()
	c.shards[si].kind_.set(norm, 0)
	if parent != '' {
		c.shards[si].dirs_scanned.set(parent, 0)
	}
	if !isnil(c.shards[si].extra) {
		c.shards[si].extra.realpath_.delete(path)
		c.shards[si].extra.realpath_.delete(norm)
		c.shards[si].extra.stat_.delete(path)
		c.shards[si].extra.stat_.delete(norm)
	}
	c.shards[si].mu.unlock()

	if parent != '' {
		pnorm := trim_trailing_sep_fast(parent)
		psi := vfs_shard_idx(pnorm)
		c.shards[psi].mu.lock()
		if !isnil(c.shards[psi].extra) {
			c.shards[psi].extra.entries_.delete(parent)
			c.shards[psi].extra.entries_.delete(pnorm)
		}
		c.shards[psi].mu.unlock()
	}
	nsi := vfs_shard_idx(norm)
	if nsi != si {
		c.shards[nsi].mu.lock()
		if !isnil(c.shards[nsi].extra) {
			c.shards[nsi].extra.entries_.delete(norm)
			c.shards[nsi].extra.entries_.delete(path)
			c.shards[nsi].extra.realpath_.delete(path)
			c.shards[nsi].extra.stat_.delete(path)
		}
		c.shards[nsi].mu.unlock()
	} else {
		c.shards[nsi].mu.lock()
		if !isnil(c.shards[nsi].extra) {
			c.shards[nsi].extra.entries_.delete(norm)
			c.shards[nsi].extra.entries_.delete(path)
		}
		c.shards[nsi].mu.unlock()
	}
}

// use_case_sensitive_file_names reports whether the underlying VFS is case-sensitive.
pub fn (c &ShardedDirCache) use_case_sensitive_file_names() bool {
	return c.base.use_case_sensitive_file_names()
}

fn (c &ShardedDirCache) probe_os_kind(path string) u8 {
	$if !windows && !freestanding && !syscalls {
		mut s := C.stat{}
		unsafe {
			if C.stat(&char(path.str), &s) != 0 {
				return vfs_kind_missing
			}
			m := s.st_mode & os.s_ifmt
			if m == os.s_ifdir {
				return vfs_kind_dir
			}
			if m == os.s_ifreg {
				return vfs_kind_file
			}
			return vfs_kind_missing
		}
	}
	st := os.stat(path) or { return vfs_kind_missing }
	return match st.get_filetype() {
		.directory { vfs_kind_dir }
		.regular { vfs_kind_file }
		else { vfs_kind_missing }
	}
}

fn scan_os_dir_into_shard(dir string, mut sh VfsCacheShard) bool {
	$if linux && !freestanding && !syscalls {
		dir_ptr := unsafe { C.opendir(&char(dir.str)) }
		if isnil(dir_ptr) {
			err_no := C.errno
			if err_no == C.ENOENT || err_no == C.ENOTDIR {
				sh.dirs_scanned.set(dir, 2)
			}
			return false
		}
		for {
			ent := C.readdir(dir_ptr)
			if isnil(ent) {
				break
			}
			unsafe {
				np := &u8(&ent.d_name[0])
				mut nlen := 0
				for nlen < 255 && np[nlen] != 0 {
					nlen++
				}
				if nlen == 0 || (nlen == 1 && np[0] == `.`)
					|| (nlen == 2 && np[0] == `.` && np[1] == `.`) {
					continue
				}
				dt := ent.d_type
				k := if dt == vfs_dt_reg {
					vfs_kind_file
				} else if dt == vfs_dt_dir {
					vfs_kind_dir
				} else if dt == vfs_dt_lnk || dt == vfs_dt_unknown {
					vfs_kind_symlink
				} else {
					vfs_kind_missing
				}
				sh.kind_.set_joined(dir, np, nlen, k)
			}
		}
		C.closedir(dir_ptr)
		sh.dirs_scanned.set(dir, 1)
		return true
	}
	_ = dir
	_ = sh
	return false
}

fn (c &ShardedDirCache) lookup_kind(path string, want_dir bool) bool {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	norm := trim_trailing_sep_fast(path)
	if !en {
		if self.is_os_fs {
			k := self.probe_os_kind(norm)
			return if want_dir { k == vfs_kind_dir } else { k == vfs_kind_file }
		}
		return if want_dir {
			self.base.directory_exists(path)
		} else {
			self.base.file_exists(path)
		}
	}

	parent := fs.get_directory_path(norm)
	can_dir_scan := self.is_os_fs && parent != '' && parent != norm && !norm.contains('\\')
		&& !norm.contains('/./') && !norm.contains('/../')
	shard_key := if can_dir_scan { parent } else { norm }
	si := vfs_shard_idx(shard_key)

	self.shards[si].mu.rlock()
	mut prev := self.shards[si].kind_.get(norm)
	if prev == vfs_kind_file {
		self.shards[si].mu.runlock()
		return !want_dir
	}
	if prev == vfs_kind_dir {
		self.shards[si].mu.runlock()
		return want_dir
	}
	if prev == vfs_kind_missing {
		self.shards[si].mu.runlock()
		return false
	}
	if (prev == vfs_kind_not_file && !want_dir) || (prev == vfs_kind_not_dir && want_dir) {
		self.shards[si].mu.runlock()
		return false
	}
	mut ds := u8(0)
	if can_dir_scan && prev == 0 {
		ds = self.shards[si].dirs_scanned.get(parent)
		if ds == 1 || ds == 2 {
			self.shards[si].mu.runlock()
			return false
		}
	}
	self.shards[si].mu.runlock()

	if can_dir_scan && prev == 0 {
		self.shards[si].mu.lock()
		prev = self.shards[si].kind_.get(norm)
		if prev == 0 {
			ds2 := self.shards[si].dirs_scanned.get(parent)
			if ds2 == 0 {
				if scan_os_dir_into_shard(parent, mut self.shards[si]) {
					prev = self.shards[si].kind_.get(norm)
					if prev == 0 {
						self.shards[si].mu.unlock()
						return false
					}
				} else if self.shards[si].dirs_scanned.get(parent) == 2 {
					self.shards[si].mu.unlock()
					return false
				}
			} else {
				self.shards[si].mu.unlock()
				return false
			}
		}
		if prev == vfs_kind_symlink {
			probed := self.probe_os_kind(norm)
			self.shards[si].kind_.set(norm, probed)
			self.shards[si].mu.unlock()
			return if want_dir { probed == vfs_kind_dir } else { probed == vfs_kind_file }
		}
		if prev != 0 {
			self.shards[si].mu.unlock()
			return if want_dir { prev == vfs_kind_dir } else { prev == vfs_kind_file }
		}
		self.shards[si].mu.unlock()
	}

	mut kind := u8(0)
	mut res := false
	if self.is_os_fs {
		kind = self.probe_os_kind(norm)
		res = if want_dir { kind == vfs_kind_dir } else { kind == vfs_kind_file }
	} else if want_dir {
		res = self.base.directory_exists(path)
		kind = if res {
			vfs_kind_dir
		} else if prev == vfs_kind_not_file {
			vfs_kind_missing
		} else {
			vfs_kind_not_dir
		}
	} else {
		res = self.base.file_exists(path)
		kind = if res {
			vfs_kind_file
		} else if prev == vfs_kind_not_dir {
			vfs_kind_missing
		} else {
			vfs_kind_not_file
		}
	}
	self.shards[si].mu.lock()
	self.shards[si].kind_.set(norm, kind)
	self.shards[si].mu.unlock()
	return res
}

// file_exists checks whether `path` exists as a regular file, caching missing/file/dir status.
pub fn (c &ShardedDirCache) file_exists(path string) bool {
	return c.lookup_kind(path, false)
}

// directory_exists checks whether `path` exists as a directory, caching missing/file/dir status.
pub fn (c &ShardedDirCache) directory_exists(path string) bool {
	return c.lookup_kind(path, true)
}

// read_file reads the UTF-8 decoded contents of `path` from the underlying VFS.
pub fn (c &ShardedDirCache) read_file(path string) ?string {
	return c.base.read_file(path)
}

// write_file writes `data` to `path` and invalidates cached metadata for `path`.
pub fn (mut c ShardedDirCache) write_file(path string, data string) ! {
	c.base.write_file(path, data)!
	c.invalidate(path)
}

// remove deletes `path` and invalidates cached metadata for `path`.
pub fn (mut c ShardedDirCache) remove(path string) ! {
	c.base.remove(path)!
	c.invalidate(path)
}

// get_accessible_entries returns cached directory listings for `path`.
pub fn (mut c ShardedDirCache) get_accessible_entries(path string) fs.AccessibleEntries {
	en := stdatomic.load_u64(&c.enabled) != 0
	if !en {
		return c.base.get_accessible_entries(path)
	}
	norm := trim_trailing_sep_fast(path)
	$if linux && !freestanding && !syscalls {
		if c.is_os_fs && norm != '' {
			parent := fs.get_directory_path(norm)
			if parent != '' && parent != norm && !norm.contains('\\')
				&& !norm.contains('/./') && !norm.contains('/../') {
				psi := vfs_shard_idx(parent)
				c.shards[psi].mu.rlock()
				pkind := c.shards[psi].kind_.get(norm)
				pds := if pkind == 0 { c.shards[psi].dirs_scanned.get(parent) } else { u8(0) }
				c.shards[psi].mu.runlock()
				if pkind == vfs_kind_missing || pkind == vfs_kind_file
					|| (pkind == 0 && (pds == 1 || pds == 2)) {
					return fs.AccessibleEntries{}
				}
			}
		}
	}
	si := vfs_shard_idx(norm)
	c.shards[si].mu.rlock()
	if c.shards[si].dirs_scanned.get(norm) == 2 {
		c.shards[si].mu.runlock()
		return fs.AccessibleEntries{}
	}
	if !isnil(c.shards[si].extra) {
		if v := c.shards[si].extra.entries_[norm] {
			c.shards[si].mu.runlock()
			return v
		}
	}
	c.shards[si].mu.runlock()

	res := c.base.get_accessible_entries(path)
	is_missing_dir := res.files.len == 0 && res.directories.len == 0 && res.symlinks.len == 0
		&& c.is_os_fs && c.probe_os_kind(norm) != vfs_kind_dir
	c.shards[si].mu.lock()
	if is_missing_dir {
		c.shards[si].dirs_scanned.set(norm, 2)
	} else {
		mut ex := c.shards[si].ensure_extra()
		ex.entries_[norm] = res
	}
	c.shards[si].mu.unlock()
	return res
}

// realpath returns the cached canonical real path for `path`.
pub fn (c &ShardedDirCache) realpath(path string) string {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.rlock()
		if !isnil(self.shards[si].extra) {
			if v := self.shards[si].extra.realpath_[path] {
				self.shards[si].mu.runlock()
				return v
			}
		}
		self.shards[si].mu.runlock()
	}
	res := self.base.realpath(path)
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.lock()
		mut ex := self.shards[si].ensure_extra()
		ex.realpath_[path] = res
		self.shards[si].mu.unlock()
	}
	return res
}

// stat returns cached file metadata for `path`.
pub fn (c &ShardedDirCache) stat(path string) fs.FileStat {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.rlock()
		if !isnil(self.shards[si].extra) {
			if v := self.shards[si].extra.stat_[path] {
				self.shards[si].mu.runlock()
				return v
			}
		}
		self.shards[si].mu.runlock()
	}
	res := self.base.stat(path)
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.lock()
		mut ex := self.shards[si].ensure_extra()
		ex.stat_[path] = res
		self.shards[si].mu.unlock()
	}
	return res
}

@[inline; noalloc]
fn ascii_lower(b u8) u8 {
	return if b >= `A` && b <= `Z` { b + 32 } else { b }
}

@[inline; noalloc]
fn has_esm_extension_fast(p string) bool {
	n := p.len
	if n < 4 || p[n - 4] != `.` {
		return false
	}
	c1 := ascii_lower(p[n - 3])
	c2 := ascii_lower(p[n - 2])
	c3 := ascii_lower(p[n - 1])
	return c1 == `m` && (c2 == `t` || c2 == `j`) && c3 == `s`
}

@[inline; noalloc]
fn has_cjs_extension_fast(p string) bool {
	n := p.len
	if n < 4 || p[n - 4] != `.` {
		return false
	}
	c1 := ascii_lower(p[n - 3])
	c2 := ascii_lower(p[n - 2])
	c3 := ascii_lower(p[n - 1])
	return c1 == `c` && (c2 == `t` || c2 == `j`) && c3 == `s`
}

struct DirResModeShard {
mut:
	mu    sync.RwMutex
	modes UnmanagedStrU8Map
}

// DirResModeCache memoizes default resolution mode per directory using unmanaged
// hash maps so 10,000+ files sharing directories avoid Boehm GC maps and package.json walks.
@[heap]
struct DirResModeCache {
mut:
	shards [vfs_cache_shards]DirResModeShard
}

fn (mut c DirResModeCache) free() {
	for i in 0 .. vfs_cache_shards {
		c.shards[i].mu.lock()
		c.shards[i].modes.clear()
		c.shards[i].mu.unlock()
	}
}

fn (mut c DirResModeCache) get_or_resolve(file_name string, resolver &tsmod.ModuleResolver, mk tsmod.ModuleKind, mr tsmod.ModuleResolutionKind) tsmod.ResolutionMode {
	if has_esm_extension_fast(file_name) {
		return .esnext
	}
	if has_cjs_extension_fast(file_name) {
		return .commonjs
	}
	if !(int(mk) >= int(tsmod.ModuleKind.node16) && int(mk) <= int(tsmod.ModuleKind.nodenext))
		&& mr != .node16 && mr != .nodenext {
		if mk.is_non_node_esm() || mk == .preserve {
			return .esnext
		}
		return .commonjs
	}
	dir := fs.get_directory_path(file_name)
	si := vfs_shard_idx(dir)
	c.shards[si].mu.rlock()
	cached := c.shards[si].modes.get(dir)
	c.shards[si].mu.runlock()
	if cached != 0 {
		return unsafe { tsmod.ResolutionMode(cached - 1) }
	}

	mut mut_res := unsafe { resolver }
	resolved := mut_res.get_default_resolution_mode_for_file(file_name)
	c.shards[si].mu.lock()
	c.shards[si].modes.set(dir, u8(resolved) + 1)
	c.shards[si].mu.unlock()
	return resolved
}
