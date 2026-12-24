module program

import fs
import module as tsmod
import os
import sync
import sync.stdatomic

const vfs_cache_shards = 64
const vfs_kind_missing = u8(1)
const vfs_kind_file = u8(2)
const vfs_kind_dir = u8(3)
const vfs_kind_not_file = u8(4)
const vfs_kind_not_dir = u8(5)

struct VfsCacheShard {
mut:
	mu        sync.RwMutex
	kind_     map[string]u8
	entries_  map[string]fs.AccessibleEntries
	realpath_ map[string]string
	stat_     map[string]fs.FileStat
}

// ShardedDirCache implements fs.VFS with 64-way lock striping so multi-threaded
// BFS module resolution and config discovery never contend on a single global mutex.
@[heap]
pub struct ShardedDirCache {
mut:
	base     fs.VFS
	is_os_fs bool
	enabled  u64 = 1
	shards   [vfs_cache_shards]VfsCacheShard
}

// new_sharded_dir_cache creates a thread-safe 64-shard directory and stat cache wrapping `base`.
pub fn new_sharded_dir_cache(base fs.VFS) &ShardedDirCache {
	return &ShardedDirCache{
		base:     base
		is_os_fs: base is fs.OsFS
		enabled:  1
	}
}

@[inline]
fn vfs_shard_idx(path string) int {
	mut h := u32(2166136261)
	for i in 0 .. path.len {
		h ^= u32(path[i])
		h *= u32(16777619)
	}
	return int(h & u32(vfs_cache_shards - 1))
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

// clear removes all cached entries from every shard.
pub fn (mut c ShardedDirCache) clear() {
	for i in 0 .. vfs_cache_shards {
		c.shards[i].mu.lock()
		c.shards[i].kind_.clear()
		c.shards[i].entries_.clear()
		c.shards[i].realpath_.clear()
		c.shards[i].stat_.clear()
		c.shards[i].mu.unlock()
	}
}

// invalidate evicts cached entries for `path` and its parent directory.
pub fn (mut c ShardedDirCache) invalidate(path string) {
	si := vfs_shard_idx(path)
	c.shards[si].mu.lock()
	c.shards[si].kind_.delete(path)
	c.shards[si].entries_.delete(path)
	c.shards[si].realpath_.delete(path)
	c.shards[si].stat_.delete(path)
	c.shards[si].mu.unlock()

	parent := fs.get_directory_path(path)
	if parent != '' {
		psi := vfs_shard_idx(parent)
		c.shards[psi].mu.lock()
		c.shards[psi].entries_.delete(parent)
		c.shards[psi].mu.unlock()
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

// file_exists checks whether `path` exists as a regular file, caching missing/file/dir status in one probe.
pub fn (c &ShardedDirCache) file_exists(path string) bool {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	mut prev := u8(0)
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.rlock()
		prev = self.shards[si].kind_[path] or { u8(0) }
		self.shards[si].mu.runlock()
		if prev == vfs_kind_file {
			return true
		}
		if prev == vfs_kind_missing || prev == vfs_kind_dir || prev == vfs_kind_not_file {
			return false
		}
	}
	mut kind := u8(0)
	mut res := false
	if self.is_os_fs {
		kind = self.probe_os_kind(path)
		res = kind == vfs_kind_file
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
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.lock()
		self.shards[si].kind_[path] = kind
		self.shards[si].mu.unlock()
	}
	return res
}

// directory_exists checks whether `path` exists as a directory, caching missing/file/dir status in one probe.
pub fn (c &ShardedDirCache) directory_exists(path string) bool {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	mut prev := u8(0)
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.rlock()
		prev = self.shards[si].kind_[path] or { u8(0) }
		self.shards[si].mu.runlock()
		if prev == vfs_kind_dir {
			return true
		}
		if prev == vfs_kind_missing || prev == vfs_kind_file || prev == vfs_kind_not_dir {
			return false
		}
	}
	mut kind := u8(0)
	mut res := false
	if self.is_os_fs {
		kind = self.probe_os_kind(path)
		res = kind == vfs_kind_dir
	} else {
		res = self.base.directory_exists(path)
		kind = if res {
			vfs_kind_dir
		} else if prev == vfs_kind_not_file {
			vfs_kind_missing
		} else {
			vfs_kind_not_dir
		}
	}
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.lock()
		self.shards[si].kind_[path] = kind
		self.shards[si].mu.unlock()
	}
	return res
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
	if en {
		si := vfs_shard_idx(path)
		c.shards[si].mu.rlock()
		if v := c.shards[si].entries_[path] {
			c.shards[si].mu.runlock()
			return v
		}
		c.shards[si].mu.runlock()
	}
	res := c.base.get_accessible_entries(path)
	if en {
		si := vfs_shard_idx(path)
		c.shards[si].mu.lock()
		c.shards[si].entries_[path] = res
		c.shards[si].mu.unlock()
	}
	return res
}

// realpath returns the cached canonical real path for `path`.
pub fn (c &ShardedDirCache) realpath(path string) string {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.rlock()
		if v := self.shards[si].realpath_[path] {
			self.shards[si].mu.runlock()
			return v
		}
		self.shards[si].mu.runlock()
	}
	res := self.base.realpath(path)
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.lock()
		self.shards[si].realpath_[path] = res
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
		if v := self.shards[si].stat_[path] {
			self.shards[si].mu.runlock()
			return v
		}
		self.shards[si].mu.runlock()
	}
	res := self.base.stat(path)
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.lock()
		self.shards[si].stat_[path] = res
		self.shards[si].mu.unlock()
	}
	return res
}

struct DirResModeShard {
mut:
	mu    sync.RwMutex
	modes map[string]tsmod.ResolutionMode
}

// DirResModeCache memoizes default resolution mode per directory so 10,000+ files
// sharing directories avoid repeated ancestor package.json lookups.
@[heap]
struct DirResModeCache {
mut:
	shards [vfs_cache_shards]DirResModeShard
}

fn (mut c DirResModeCache) get_or_resolve(file_name string, resolver &tsmod.ModuleResolver, mk tsmod.ModuleKind, mr tsmod.ModuleResolutionKind) tsmod.ResolutionMode {
	esm_exts := [fs.ext_mjs, fs.ext_mts, fs.ext_dmts]!
	if fs.file_extension_is_one_of(file_name, esm_exts[..]) {
		return .esnext
	}
	cjs_exts := [fs.ext_cjs, fs.ext_cts, fs.ext_dcts]!
	if fs.file_extension_is_one_of(file_name, cjs_exts[..]) {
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
	if m := c.shards[si].modes[dir] {
		c.shards[si].mu.runlock()
		return m
	}
	c.shards[si].mu.runlock()

	mut mut_res := unsafe { resolver }
	resolved := mut_res.get_default_resolution_mode_for_file(file_name)
	c.shards[si].mu.lock()
	c.shards[si].modes[dir] = resolved
	c.shards[si].mu.unlock()
	return resolved
}
