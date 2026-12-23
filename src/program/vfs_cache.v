module program

import fs
import module as tsmod
import sync
import sync.stdatomic

const vfs_cache_shards = 64

struct VfsCacheShard {
mut:
	mu           sync.RwMutex
	file_exists_ map[string]bool
	dir_exists_  map[string]bool
	entries_     map[string]fs.AccessibleEntries
	realpath_    map[string]string
	stat_        map[string]fs.FileStat
}

// ShardedDirCache implements fs.VFS with 64-way lock striping so multi-threaded
// BFS module resolution and config discovery never contend on a single global mutex.
@[heap]
pub struct ShardedDirCache {
mut:
	base    fs.VFS
	enabled u64 = 1
	shards  [vfs_cache_shards]VfsCacheShard
}

pub fn new_sharded_dir_cache(base fs.VFS) &ShardedDirCache {
	return &ShardedDirCache{
		base: base
		enabled: 1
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

pub fn (mut c ShardedDirCache) enable() {
	stdatomic.store_u64(&c.enabled, 1)
}

pub fn (mut c ShardedDirCache) disable_and_clear() {
	stdatomic.store_u64(&c.enabled, 0)
	c.clear()
}

pub fn (mut c ShardedDirCache) clear() {
	for i in 0 .. vfs_cache_shards {
		c.shards[i].mu.lock()
		c.shards[i].file_exists_.clear()
		c.shards[i].dir_exists_.clear()
		c.shards[i].entries_.clear()
		c.shards[i].realpath_.clear()
		c.shards[i].stat_.clear()
		c.shards[i].mu.unlock()
	}
}

pub fn (mut c ShardedDirCache) invalidate(path string) {
	si := vfs_shard_idx(path)
	c.shards[si].mu.lock()
	c.shards[si].file_exists_.delete(path)
	c.shards[si].dir_exists_.delete(path)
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

pub fn (c &ShardedDirCache) use_case_sensitive_file_names() bool {
	return c.base.use_case_sensitive_file_names()
}

pub fn (c &ShardedDirCache) file_exists(path string) bool {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.rlock()
		if v := self.shards[si].file_exists_[path] {
			self.shards[si].mu.runlock()
			return v
		}
		if d := self.shards[si].dir_exists_[path] {
			if d {
				self.shards[si].mu.runlock()
				return false
			}
		}
		self.shards[si].mu.runlock()
	}
	res := self.base.file_exists(path)
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.lock()
		self.shards[si].file_exists_[path] = res
		self.shards[si].mu.unlock()
	}
	return res
}

pub fn (c &ShardedDirCache) directory_exists(path string) bool {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.rlock()
		if v := self.shards[si].dir_exists_[path] {
			self.shards[si].mu.runlock()
			return v
		}
		if f := self.shards[si].file_exists_[path] {
			if f {
				self.shards[si].mu.runlock()
				return false
			}
		}
		self.shards[si].mu.runlock()
	}
	res := self.base.directory_exists(path)
	if en {
		si := vfs_shard_idx(path)
		self.shards[si].mu.lock()
		self.shards[si].dir_exists_[path] = res
		self.shards[si].mu.unlock()
	}
	return res
}

pub fn (c &ShardedDirCache) read_file(path string) ?string {
	return c.base.read_file(path)
}

pub fn (mut c ShardedDirCache) write_file(path string, data string) ! {
	c.base.write_file(path, data)!
	c.invalidate(path)
}

pub fn (mut c ShardedDirCache) remove(path string) ! {
	c.base.remove(path)!
	c.invalidate(path)
}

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
	if fs.file_extension_is_one_of(file_name, [fs.ext_mjs, fs.ext_mts, fs.ext_dmts]) {
		return .esnext
	}
	if fs.file_extension_is_one_of(file_name, [fs.ext_cjs, fs.ext_cts, fs.ext_dcts]) {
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
