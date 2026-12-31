module program

import ast
import binder
import checker
import diag
import emit
import fs
import mem
import module as tsmod
import os
import parser
import runtime
import scanner
import sync
import sync.stdatomic
import time
import x.json2

pub const fallback_minimal_lib_dts = '
interface Boolean {}
interface Function {}
interface IArguments {}
interface Number {}
interface Object {}
interface RegExp {}
interface String {}
interface Array<T> { length: number; push(...items: T[]): number; [n: number]: T; }
interface ReadonlyArray<T> { readonly length: number; readonly [n: number]: T; }
interface Promise<T> { then<TResult1 = T, TResult2 = never>(onfulfilled?: ((value: T) => TResult1 | PromiseLike<TResult1>) | undefined | null): Promise<TResult1 | TResult2>; }
interface PromiseLike<T> { then<TResult1 = T, TResult2 = never>(onfulfilled?: ((value: T) => TResult1 | PromiseLike<TResult1>) | undefined | null): PromiseLike<TResult1 | TResult2>; }
type Partial<T> = { [P in keyof T]?: T[P]; };
type Required<T> = { [P in keyof T]-?: T[P]; };
type Readonly<T> = { readonly [P in keyof T]: T[P]; };
type Record<K extends keyof any, T> = { [P in K]: T; };
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;
type Exclude<T, U> = T extends U ? never : T;
type Extract<T, U> = T extends U ? T : never;
type NonNullable<T> = T & {};
type ReturnType<T extends (...args: any) => any> = T extends (...args: any) => infer R ? R : any;
type Parameters<T extends (...args: any) => any> = T extends (...args: infer P) => any ? P : never;
declare var undefined: undefined;
declare var NaN: number;
declare var Infinity: number;
declare var console: { log(...data: any[]): void; error(...data: any[]): void; warn(...data: any[]): void; };
'

pub struct CachedProgramFile {
pub:
	path         string
	mtime_sec    i64
	size         u64
	content_hash string
	sf           &ast.SourceFileData = unsafe { nil }
	bf           &binder.BoundFile   = unsafe { nil }
}

pub struct ProgramFileCache {
pub mut:
	mu    sync.RwMutex
	atoms &mem.AtomTable = mem.new_preseeded_atom_table()
	files map[string]CachedProgramFile
}

// new_program_file_cache creates an empty incremental SourceFile/BoundFile cache.
pub fn new_program_file_cache() &ProgramFileCache {
	return &ProgramFileCache{
		atoms: mem.new_preseeded_atom_table()
	}
}

// invalidate evicts a single normalized file path from the program file cache.
pub fn (mut c ProgramFileCache) invalidate(path string) {
	c.mu.lock()
	c.files.delete(fs.normalize_path(path))
	c.mu.unlock()
}

// clear releases all cached BoundFile and SourceFileData entries.
pub fn (mut c ProgramFileCache) clear() {
	c.mu.lock()
	for _, mut entry in c.files {
		if !isnil(entry.bf) {
			unsafe { entry.bf.free() }
		}
		if !isnil(entry.sf) {
			unsafe { entry.sf.free() }
		}
	}
	c.files.clear()
	c.mu.unlock()
}

// free clears cached files and releases the shared AtomTable.
pub fn (mut c ProgramFileCache) free() {
	c.clear()
	if !isnil(c.atoms) {
		c.atoms.free()
	}
}

pub struct ProgramOptions {
pub mut:
	root_names                      []string
	literal_file_names_len          int = -1
	options                         tsmod.CompilerOptions
	fsys                            fs.VFS           = fs.new_os_fs()
	sharded_fs_cache                &ShardedDirCache = unsafe { nil }
	current_dir                     string
	lib_dir                         string
	lib_cache                       &LibSnapshotStore = unsafe { nil }
	file_cache                      &ProgramFileCache = unsafe { nil }
	cancel                          &mem.CancelToken  = unsafe { nil }
	config_diagnostics              []diag.Diagnostic
	project_references              []tsmod.ProjectReference
	config_time_ns                  u64
	build_info_read_time_ns         u64
	changes_compute_time_ns         u64
	ignore_incremental_skip         bool
	explain_files                   bool = true
	drop_slabs_on_no_check          bool
	release_non_pretty_no_emit_text bool
	release_no_emit_text_for_cli    bool
	skip_teardown                   bool
}

// default_lib_cache_dir returns the default XDG or `~/.cache/kestrel/libs` snapshot directory.
pub fn default_lib_cache_dir() string {
	xdg := os.getenv('XDG_CACHE_HOME')
	if xdg != '' {
		return fs.combine_paths(xdg, 'kestrel/libs')
	}
	home := os.home_dir()
	if home != '' {
		return fs.combine_paths(home, '.cache/kestrel/libs')
	}
	return ''
}

pub struct ProgramStatistics {
pub mut:
	is_aggregate              bool
	projects_in_scope         int
	projects_built            int
	timestamp_updates         int
	files                     int
	lines                     int
	identifiers               i64
	symbols                   int
	types                     int
	instantiations            int
	assignability_cache_size  u64
	identity_cache_size       u64
	subtype_cache_size        u64
	strict_subtype_cache_size u64
	memory_used_bytes         u64
	memory_allocs             u64
	config_time_ns            u64
	build_info_read_time_ns   u64
	parse_time_ns             u64
	bind_time_ns              u64
	check_time_ns             u64
	emit_time_ns              u64
	changes_compute_time_ns   u64
	total_time_ns             u64
}

// aggregate folds per-project statistics into an aggregate build summary.
pub fn (mut s ProgramStatistics) aggregate(other &ProgramStatistics) {
	s.is_aggregate = true
	s.files += other.files
	s.lines += other.lines
	s.identifiers += other.identifiers
	s.symbols += other.symbols
	s.types += other.types
	s.instantiations += other.instantiations
	s.assignability_cache_size += other.assignability_cache_size
	s.identity_cache_size += other.identity_cache_size
	s.subtype_cache_size += other.subtype_cache_size
	s.strict_subtype_cache_size += other.strict_subtype_cache_size
	s.memory_used_bytes += other.memory_used_bytes
	s.memory_allocs += other.memory_allocs
	s.config_time_ns += other.config_time_ns
	s.build_info_read_time_ns += other.build_info_read_time_ns
	s.parse_time_ns += other.parse_time_ns
	s.bind_time_ns += other.bind_time_ns
	s.check_time_ns += other.check_time_ns
	s.emit_time_ns += other.emit_time_ns
	s.changes_compute_time_ns += other.changes_compute_time_ns
}

pub struct FileOrigin {
pub:
	file_name string
	reason    string
}

struct PendingFileJob {
	file_name       string
	canon_path      string
	is_lib          bool
	is_replaced_lib bool
	is_root         bool
	reason          string
	lib_base        string
	depth           int
	package_id_key  string
mut:
	pool_idx i32 = -1
}

struct ResolvedRefJob {
	job         PendingFileJob
	is_import   bool
	imp_node    mem.NodeId
	imp_pos     i32 = -1
	imp_len     i32
	is_file_dep bool
mut:
	dst_pool_idx i32 = -1
}

struct MissingRefDiagInfo {
	pos   i32
	len   i32
	path  string
	path2 string
	code  u32 = 6053
}

struct ParsedFileJobResult {
mut:
	job             PendingFileJob
	ok              bool
	missing         bool
	unreadable      bool
	read_error      bool
	sf              &ast.SourceFileData = unsafe { nil }
	bf              &binder.BoundFile   = unsafe { nil }
	content_hash    string
	implied_format  tsmod.ResolutionMode = .commonjs
	parse_ns        u64
	bind_ns         u64
	resolve_ns      u64
	read_ns         u64
	snap_ns         u64
	mode_ns         u64
	imp_ns          u64
	extra_ns        u64
	next_refs       []ResolvedRefJob
	missing_refs    []MissingRefDiagInfo
	diag_dep_canons []string
	traces          []string
	no_check_allocs u64
	no_check_lines  u32
}

struct IncomingImportRef {
	src_fid  mem.FileId
	imp_node mem.NodeId
	imp_pos  i32 = -1
	imp_len  i32
}

const wmr_flag_resolved = u8(1)
const wmr_flag_external = u8(2)
const wmr_flag_check_diag = u8(4)
const wmr_flag_is_js = u8(8)
const wmr_flag_is_js_nm = u8(16)

struct WorkerModResCacheEntry {
	target_abs     string
	target_canon   string
	package_id_key string
	diag_idx       i32 = -1
	flags          u8
}

@[inline]
fn (e &WorkerModResCacheEntry) is_resolved() bool {
	return (e.flags & wmr_flag_resolved) != 0
}

@[inline]
fn (e &WorkerModResCacheEntry) is_external() bool {
	return (e.flags & wmr_flag_external) != 0
}

@[inline]
fn (e &WorkerModResCacheEntry) check_res_diag() bool {
	return (e.flags & wmr_flag_check_diag) != 0
}

@[inline]
fn (e &WorkerModResCacheEntry) is_js() bool {
	return (e.flags & wmr_flag_is_js) != 0
}

@[inline]
fn (e &WorkerModResCacheEntry) is_js_from_nm() bool {
	return (e.flags & wmr_flag_is_js_nm) != 0
}

struct WorkerModResSlot {
mut:
	hash      u64
	spec_off  u32
	dir_idx   u16
	spec_len  u16
	mode      u8
	entry_idx i32
}

struct WorkerModResDir {
	hash u64
	off  u32
	len  u16
mut:
	mode u8
}

// WorkerModResCache is a per-worker unmanaged open-addressed module resolution cache
// that deduplicates `file_dir` strings in `key_arena` and keys by `(dir_idx, spec, mode)`
// directly from byte pointers without allocating V strings on cache hits.
struct WorkerModResCache {
mut:
	slots            []WorkerModResSlot
	key_arena        []u8
	dirs             []WorkerModResDir
	dir_slots        []u32
	dir_mask         u32
	dir_grow         int
	last_dir_idx     i32 = -1
	entries          []WorkerModResCacheEntry
	diag_resolved    []tsmod.ResolvedModule
	scratch_resolved tsmod.ResolvedModule
	mask             u32
	len              int
	grow             int
}

@[ignore_overflow; inline; noalloc]
fn hash_mod_res_key(dir string, spec string, mode u8) u64 {
	mut h := u64(0xcbf29ce484222325) ^ u64(mode)
	h *= u64(0x100000001b3)
	unsafe {
		dp := dir.str
		mut i := 0
		for i + 8 <= dir.len {
			w := u64(dp[i]) | (u64(dp[i + 1]) << 8) | (u64(dp[i + 2]) << 16) | (u64(dp[i + 3]) << 24) | (u64(dp[i + 4]) << 32) | (u64(dp[i + 5]) << 40) | (u64(dp[i + 6]) << 48) | (u64(dp[i + 7]) << 56)
			h ^= w
			h *= u64(0x9e3779b97f4a7c15)
			h ^= h >> 29
			i += 8
		}
		for i < dir.len {
			h ^= u64(dp[i])
			h *= u64(0x100000001b3)
			i++
		}
		h ^= u64(0xff)
		h *= u64(0x100000001b3)
		sp := spec.str
		mut j := 0
		for j + 8 <= spec.len {
			w := u64(sp[j]) | (u64(sp[j + 1]) << 8) | (u64(sp[j + 2]) << 16) | (u64(sp[j + 3]) << 24) | (u64(sp[j + 4]) << 32) | (u64(sp[j + 5]) << 40) | (u64(sp[j + 6]) << 48) | (u64(sp[j + 7]) << 56)
			h ^= w
			h *= u64(0x9e3779b97f4a7c15)
			h ^= h >> 29
			j += 8
		}
		for j < spec.len {
			h ^= u64(sp[j])
			h *= u64(0x100000001b3)
			j++
		}
	}
	h ^= h >> 33
	h *= u64(0xff51afd7ed558ccd)
	h ^= h >> 33
	return h | u64(1)
}

@[ignore_overflow; inline; noalloc]
fn hash_dir_bytes(dir string) u64 {
	mut h := u64(0xcbf29ce484222325)
	unsafe {
		dp := dir.str
		mut i := 0
		for i + 8 <= dir.len {
			w := u64(dp[i]) | (u64(dp[i + 1]) << 8) | (u64(dp[i + 2]) << 16) | (u64(dp[i + 3]) << 24) | (u64(dp[i + 4]) << 32) | (u64(dp[i + 5]) << 40) | (u64(dp[i + 6]) << 48) | (u64(dp[i + 7]) << 56)
			h ^= w
			h *= u64(0x9e3779b97f4a7c15)
			h ^= h >> 29
			i += 8
		}
		for i < dir.len {
			h ^= u64(dp[i])
			h *= u64(0x100000001b3)
			i++
		}
	}
	h ^= h >> 33
	h *= u64(0xff51afd7ed558ccd)
	h ^= h >> 33
	return h | u64(1)
}

@[direct_array_access]
fn (mut c WorkerModResCache) rehash_dirs(new_cap int) {
	mut old := unsafe { c.dir_slots }
	mut next := mem.make_unmanaged_array[u32](new_cap, new_cap)
	c.dir_slots = next
	c.dir_mask = u32(new_cap - 1)
	c.dir_grow = (new_cap * 3) >> 2
	for i in 0 .. old.len {
		idx1 := old[i]
		if idx1 != 0 {
			d := c.dirs[idx1 - 1]
			mut si := u32(d.hash) & c.dir_mask
			for c.dir_slots[si] != 0 {
				si = (si + 1) & c.dir_mask
			}
			c.dir_slots[si] = idx1
		}
	}
	mem.free_unmanaged_array(mut old)
}

@[direct_array_access]
fn (mut c WorkerModResCache) append_arena_bytes(s string) u32 {
	off := u32(c.key_arena.len)
	if s.len == 0 {
		return off
	}
	need := c.key_arena.len + s.len
	if need > c.key_arena.cap {
		mem.grow_unmanaged_array_raw(mut c.key_arena, need)
	}
	unsafe {
		if s.len <= 24 {
			dst := &c.key_arena[off]
			for i in 0 .. s.len {
				dst[i] = s[i]
			}
		} else {
			C.memcpy(&c.key_arena[off], s.str, s.len)
		}
		c.key_arena.len = need
	}
	return off
}

@[direct_array_access]
fn (mut c WorkerModResCache) intern_dir_idx(dir string) i32 {
	if c.last_dir_idx >= 0 {
		d := unsafe { &c.dirs[c.last_dir_idx] }
		if int(d.len) == dir.len
			&& (dir.len == 0 || unsafe { mem.mem_eq_simd(&c.key_arena[d.off], dir.str, dir.len) }) {
			return c.last_dir_idx
		}
	}
	if c.dirs.len >= 65534 {
		return -1
	}
	if c.dir_slots.len == 0 {
		c.rehash_dirs(64)
		if c.dirs.cap == 0 {
			c.dirs = mem.make_unmanaged_array_raw[WorkerModResDir](64, 0)
		}
	} else if c.dirs.len >= c.dir_grow {
		c.rehash_dirs(c.dir_slots.len * 2)
	}
	dh := hash_dir_bytes(dir)
	mut si := u32(dh) & c.dir_mask
	for {
		idx1 := c.dir_slots[si]
		if idx1 == 0 {
			di := i32(c.dirs.len)
			doff := c.append_arena_bytes(dir)
			if c.dirs.len >= c.dirs.cap {
				mem.grow_unmanaged_array_raw(mut c.dirs, c.dirs.len + 1)
			}
			unsafe {
				mut dp := &WorkerModResDir(c.dirs.data)
				dp[c.dirs.len] = WorkerModResDir{
					hash: dh
					off:  doff
					len:  u16(dir.len)
				}
				mut a := &array(&c.dirs)
				a.len++
			}
			c.dir_slots[si] = u32(di + 1)
			c.last_dir_idx = di
			return di
		}
		di := i32(idx1 - 1)
		d := unsafe { &c.dirs[di] }
		if d.hash == dh && int(d.len) == dir.len
			&& (dir.len == 0 || unsafe { mem.mem_eq_simd(&c.key_arena[d.off], dir.str, dir.len) }) {
			c.last_dir_idx = di
			return di
		}
		si = (si + 1) & c.dir_mask
	}
	return -1
}

@[direct_array_access]
fn (mut c WorkerModResCache) get_dir_mode(dir string) u8 {
	if dir.len > 65535 {
		return 0
	}
	if c.last_dir_idx >= 0 {
		d := unsafe { &c.dirs[c.last_dir_idx] }
		if int(d.len) == dir.len
			&& (dir.len == 0 || unsafe { mem.mem_eq_simd(&c.key_arena[d.off], dir.str, dir.len) }) {
			return d.mode
		}
	}
	if c.dir_slots.len == 0 {
		return 0
	}
	dh := hash_dir_bytes(dir)
	mut si := u32(dh) & c.dir_mask
	for {
		idx1 := c.dir_slots[si]
		if idx1 == 0 {
			return 0
		}
		di := i32(idx1 - 1)
		d := unsafe { &c.dirs[di] }
		if d.hash == dh && int(d.len) == dir.len
			&& (dir.len == 0 || unsafe { mem.mem_eq_simd(&c.key_arena[d.off], dir.str, dir.len) }) {
			c.last_dir_idx = di
			return d.mode
		}
		si = (si + 1) & c.dir_mask
	}
	return 0
}

@[direct_array_access; noinline]
fn (mut c WorkerModResCache) set_dir_mode(dir string, mode tsmod.ResolutionMode) {
	if dir.len > 65535 {
		return
	}
	di := c.intern_dir_idx(dir)
	if di >= 0 {
		unsafe {
			c.dirs[di].mode = u8(mode) + 1
		}
	}
}

@[direct_array_access; noinline]
fn (mut c WorkerModResCache) set_dir_mode_chain(dir string, scope_dir string, mode tsmod.ResolutionMode) {
	c.set_dir_mode(dir, mode)
	if scope_dir == '' || dir.len <= scope_dir.len || !dir.starts_with(scope_dir)
		|| (scope_dir != '/' && dir[scope_dir.len] != `/`) {
		return
	}
	mode_val := u8(mode) + 1
	mut cur := dir
	for cur.len > scope_dir.len {
		last_slash := cur.last_index_u8(`/`)
		if last_slash < 0 {
			break
		}
		cur = if last_slash == 0 { '/' } else { cur[..last_slash] }
		if cur.len < scope_dir.len {
			break
		}
		if cur.len > scope_dir.len && scope_dir != '/' && cur[scope_dir.len] != `/` {
			break
		}
		base_tail := if last_slash == 0 {
			'/'
		} else {
			cur[cur.last_index_u8(`/`) + 1..]
		}
		if cur != scope_dir
			&& (base_tail == 'node_modules' || base_tail == '.pnpm' || base_tail == '@types') {
			break
		}
		if c.get_dir_mode(cur) == mode_val {
			break
		}
		c.set_dir_mode(cur, mode)
		if cur == scope_dir || cur == '/' {
			break
		}
	}
}

@[direct_array_access]
fn (mut c WorkerModResCache) rehash(new_cap int) {
	mut old := unsafe { c.slots }
	mut next := mem.make_unmanaged_array[WorkerModResSlot](new_cap, new_cap)
	c.slots = next
	c.mask = u32(new_cap - 1)
	c.grow = (new_cap * 3) >> 2
	c.len = 0
	for i in 0 .. old.len {
		s := old[i]
		if s.hash != 0 {
			mut idx := u32(s.hash) & c.mask
			for c.slots[idx].hash != 0 {
				idx = (idx + 1) & c.mask
			}
			c.slots[idx] = s
			c.len++
		}
	}
	mem.free_unmanaged_array(mut old)
}

@[direct_array_access]
fn (c &WorkerModResCache) get_idx_hashed(dir string, spec string, mode u8, h u64) i32 {
	if c.slots.len == 0 || dir.len > 65535 || spec.len > 65535 {
		return -1
	}
	mut idx := u32(h) & c.mask
	for {
		s := c.slots[idx]
		if s.hash == 0 {
			return -1
		}
		if s.hash == h && s.mode == mode && s.spec_len == u16(spec.len)
			&& int(s.dir_idx) < c.dirs.len {
			d := unsafe { &c.dirs[s.dir_idx] }
			if int(d.len) == dir.len {
				unsafe {
					if (dir.len == 0 || mem.mem_eq_simd(&c.key_arena[d.off], dir.str, dir.len))
						&& (spec.len == 0
							|| mem.mem_eq_simd(&c.key_arena[s.spec_off], spec.str, spec.len)) {
						return s.entry_idx
					}
				}
			}
		}
		idx = (idx + 1) & c.mask
	}
	return -1
}

@[direct_array_access]
fn (mut c WorkerModResCache) alloc_entry_slot() i32 {
	idx := i32(c.entries.len)
	$if !gcboehm ? {
		if c.entries.cap == 0 {
			c.entries = mem.make_unmanaged_array_raw[WorkerModResCacheEntry](256, 0)
		} else if c.entries.len >= c.entries.cap {
			mem.grow_unmanaged_array_raw(mut c.entries, c.entries.len + 1)
		}
		unsafe {
			mut a := &array(&c.entries)
			a.len++
		}
	} $else {
		if c.entries.cap == 0 {
			c.entries = []WorkerModResCacheEntry{cap: 256}
		}
		c.entries << WorkerModResCacheEntry{}
	}
	return idx
}

@[direct_array_access]
fn (mut c WorkerModResCache) put_hashed(dir string, spec string, mode u8, h u64, entry &WorkerModResCacheEntry) i32 {
	return c.put_hashed_fields(dir, spec, mode, h, entry.target_abs, entry.target_canon,
		entry.package_id_key, entry.diag_idx, entry.flags)
}

@[direct_array_access]
fn (mut c WorkerModResCache) put_hashed_fields(dir string, spec string, mode u8, h u64, target_abs string, target_canon string, package_id_key string, diag_idx i32, flags u8) i32 {
	if dir.len > 65535 || spec.len > 65535 {
		e_idx := c.alloc_entry_slot()
		unsafe {
			mut dst := &(&WorkerModResCacheEntry(c.entries.data))[e_idx]
			dst.target_abs = target_abs
			dst.target_canon = target_canon
			dst.package_id_key = package_id_key
			dst.diag_idx = diag_idx
			dst.flags = flags
		}
		return e_idx
	}
	if c.slots.len == 0 {
		c.rehash(256)
		if c.key_arena.cap < 16384 {
			mem.grow_unmanaged_array_raw(mut c.key_arena, 16384)
		}
		if c.entries.cap < 256 {
			$if !gcboehm ? {
				c.entries = mem.make_unmanaged_array_raw[WorkerModResCacheEntry](256,
					0)
			} $else {
				c.entries = []WorkerModResCacheEntry{cap: 256}
			}
		}
	} else if c.len >= c.grow {
		c.rehash(c.slots.len * 2)
	}
	dir_idx := c.intern_dir_idx(dir)
	if dir_idx < 0 {
		e_idx := c.alloc_entry_slot()
		unsafe {
			mut dst := &(&WorkerModResCacheEntry(c.entries.data))[e_idx]
			dst.target_abs = target_abs
			dst.target_canon = target_canon
			dst.package_id_key = package_id_key
			dst.diag_idx = diag_idx
			dst.flags = flags
		}
		return e_idx
	}
	mut idx := u32(h) & c.mask
	for {
		s := c.slots[idx]
		if s.hash == 0 {
			e_idx := c.alloc_entry_slot()
			unsafe {
				mut dst := &(&WorkerModResCacheEntry(c.entries.data))[e_idx]
				dst.target_abs = target_abs
				dst.target_canon = target_canon
				dst.package_id_key = package_id_key
				dst.diag_idx = diag_idx
				dst.flags = flags
			}
			spec_off := c.append_arena_bytes(spec)
			c.slots[idx] = WorkerModResSlot{
				hash:      h
				spec_off:  spec_off
				dir_idx:   u16(dir_idx)
				spec_len:  u16(spec.len)
				mode:      mode
				entry_idx: e_idx
			}
			c.len++
			return e_idx
		}
		if s.hash == h && s.mode == mode && s.dir_idx == u16(dir_idx)
			&& s.spec_len == u16(spec.len) {
			unsafe {
				if spec.len == 0
					|| mem.mem_eq_simd(&c.key_arena[s.spec_off], spec.str, spec.len) {
					mut dst := &(&WorkerModResCacheEntry(c.entries.data))[s.entry_idx]
					dst.target_abs = target_abs
					dst.target_canon = target_canon
					dst.package_id_key = package_id_key
					dst.diag_idx = diag_idx
					dst.flags = flags
					return s.entry_idx
				}
			}
		}
		idx = (idx + 1) & c.mask
	}
	return -1
}

fn (mut c WorkerModResCache) reserve_init(slots_cap int) {
	if c.slots.len != 0 || slots_cap <= 0 {
		return
	}
	mut pow2 := 256
	for pow2 < slots_cap {
		pow2 <<= 1
	}
	c.rehash(pow2)
	if c.key_arena.cap < 16384 {
		mem.grow_unmanaged_array_raw(mut c.key_arena, 16384)
	}
	ent_cap := (pow2 * 3) >> 2
	if c.entries.cap < ent_cap {
		$if !gcboehm ? {
			c.entries = mem.make_unmanaged_array_raw[WorkerModResCacheEntry](ent_cap, 0)
		} $else {
			c.entries = []WorkerModResCacheEntry{cap: ent_cap}
		}
	}
}

fn (mut c WorkerModResCache) free() {
	mem.free_unmanaged_array(mut c.slots)
	mem.free_unmanaged_array(mut c.key_arena)
	mem.free_unmanaged_array(mut c.dirs)
	mem.free_unmanaged_array(mut c.dir_slots)
	c.mask = 0
	c.len = 0
	c.grow = 0
	c.dir_mask = 0
	c.dir_grow = 0
	c.last_dir_idx = -1
	$if !gcboehm ? {
		mem.free_unmanaged_array(mut c.entries)
		if c.diag_resolved.cap > 0 {
			unsafe {
				c.diag_resolved.free()
			}
		}
	} $else {
		unsafe {
			c.entries.free()
			c.diag_resolved.free()
		}
	}
	c.diag_resolved = []tsmod.ResolvedModule{}
	c.scratch_resolved = tsmod.ResolvedModule{}
}

struct PendingImportLink {
	src_idx  int
	node     mem.NodeId
	dst_path string
	is_dep   bool
}

pub struct Program {
pub:
	current_dir string
	lib_dir     string
	options     tsmod.CompilerOptions
pub mut:
	fsys                      fs.VFS
	dir_cache                 &ShardedDirCache = unsafe { nil }
	owns_dir_cache            bool
	is_os_fs                  bool
	atoms                     &mem.AtomTable        = unsafe { nil }
	owns_atoms                bool                  = true
	file_cache                &ProgramFileCache     = unsafe { nil }
	resolver                  &tsmod.ModuleResolver = unsafe { nil }
	lib_cache                 &LibSnapshotStore     = unsafe { nil }
	cancel                    &mem.CancelToken      = unsafe { nil }
	files                     []&ast.SourceFileData
	bound_files               []&binder.BoundFile
	file_by_path              map[string]int // canonical path -> index in files
	resolved_imports          map[u64]mem.FileId
	file_origins              []FileOrigin
	trace_lines               []string
	config_diagnostics        []diag.Diagnostic
	project_references        []tsmod.ProjectReference
	program_diagnostics       []diag.Diagnostic
	semantic_diagnostics      []diag.Diagnostic
	emit_diagnostics          []diag.Diagnostic
	all_diagnostics           []diag.Diagnostic
	emitted_files             []emit.EmittedFile
	stats                     ProgramStatistics
	common_source_dir         string
	default_lib_files         map[u32]bool
	replaced_lib_files        map[u32]bool
	root_file_ids             map[u32]bool
	file_implied_formats      map[u32]tsmod.ResolutionMode
	file_deps                 map[u32][]u32
	inc_package_jsons         []string
	inc_missing_package_jsons []string
	written_dts_files         []string
	has_option_errors         bool
	emit_skipped              bool = true
	outputs_emitted           bool
	cancelled                 bool
	ignore_incremental_skip   bool
	cached_no_check_allocs    u64
	file_hashes               map[string]string
	dts_signatures            map[u32]string
	leaf_release_allowed      []bool
	scc_release_plan          &checker.SccReleasePlan = unsafe { nil }
	elided_side_effect_locs   []u64
	release_cli_no_emit_text  bool
	skip_teardown             bool
}

@[inline]
fn join_clean_child(dir string, child string) string {
	if dir != '' && child != '' && child[0] != `/` && !child.contains('/')
		&& !child.contains('\\') && !needs_path_norm(dir) {
		n := dir.len + 1 + child.len
		unsafe {
			buf := malloc_noscan(n + 1)
			C.memcpy(buf, dir.str, dir.len)
			buf[dir.len] = `/`
			C.memcpy(buf + dir.len + 1, child.str, child.len)
			buf[n] = 0
			return tos(buf, n)
		}
	}
	return fs.combine_paths(dir, child)
}

@[direct_array_access; inline; noalloc]
fn is_clean_dot_slash_rel(rel string) bool {
	if rel.len < 3 || rel[0] != `.` || rel[1] != `/` || rel[rel.len - 1] == `/` {
		return false
	}
	for i := 2; i < rel.len; i++ {
		c := rel[i]
		if c == `\\` {
			return false
		}
		if c == `/` && i + 1 < rel.len && (rel[i + 1] == `.` || rel[i + 1] == `/`) {
			return false
		}
	}
	return true
}

@[inline]
fn fast_join_clean_rel(dir string, rel string) string {
	if dir != '' && is_clean_dot_slash_rel(rel) && !needs_path_norm(dir) {
		n := dir.len + rel.len - 1
		unsafe {
			buf := malloc_noscan(n + 1)
			C.memcpy(buf, dir.str, dir.len)
			C.memcpy(buf + dir.len, &u8(rel.str) + 1, rel.len - 1)
			buf[n] = 0
			return tos(buf, n)
		}
	}
	return fs.get_normalized_absolute_path(rel, dir)
}

@[inline]
fn os_reg_file_exists_direct(path string) bool {
	$if linux && !freestanding && !syscalls {
		mut st := C.stat{}
		unsafe {
			if C.stat(&char(path.str), &st) != 0 {
				return false
			}
			return (st.st_mode & os.s_ifmt) == os.s_ifreg
		}
	}
	return os.is_file(path)
}

fn has_lib_files(dir string, fsys fs.VFS) bool {
	if dir == '' {
		return false
	}
	es5 := join_clean_child(dir, 'lib.es5.d.ts')
	libd := join_clean_child(dir, 'lib.d.ts')
	if fsys is fs.OsFS {
		return os_reg_file_exists_direct(es5) || os_reg_file_exists_direct(libd)
	}
	if fsys is ShardedDirCache && fsys.is_os_fs {
		return os_reg_file_exists_direct(es5) || os_reg_file_exists_direct(libd)
	}
	return fsys.file_exists(es5) || fsys.file_exists(libd)
}

// resolve_default_lib_dir locates the directory containing default `lib.*.d.ts` files.
pub fn resolve_default_lib_dir(explicit string, fsys fs.VFS, current_dir string) string {
	if explicit != '' && has_lib_files(explicit, fsys) {
		return if needs_path_norm(explicit) { fs.normalize_path(explicit) } else { explicit }
	}
	exe := os.executable()
	if exe != '' {
		raw_exe_dir := os.dir(exe)
		exe_dir := if needs_path_norm(raw_exe_dir) {
			fs.normalize_path(raw_exe_dir)
		} else {
			raw_exe_dir
		}
		adj_lib := join_clean_child(exe_dir, 'lib')
		if has_lib_files(adj_lib, fsys) {
			return adj_lib
		}
		if has_lib_files(exe_dir, fsys) {
			return exe_dir
		}
		mut cur := fs.get_directory_path(exe_dir)
		for _ in 0 .. 5 {
			if cur == '' || cur == exe_dir {
				break
			}
			cand := join_clean_child(cur, 'lib')
			if has_lib_files(cand, fsys) {
				return cand
			}
			parent := fs.get_directory_path(cur)
			if parent == cur || parent == '' {
				break
			}
			cur = parent
		}
	}
	wd := os.getwd()
	wd_norm := if needs_path_norm(wd) { fs.normalize_path(wd) } else { wd }
	for s_idx, start in [current_dir, wd_norm] {
		if start == '' || (s_idx == 1 && start == current_dir) {
			continue
		}
		mut cur := if needs_path_norm(start) { fs.normalize_path(start) } else { start }
		for _ in 0 .. 8 {
			cand := join_clean_child(cur, 'lib')
			if has_lib_files(cand, fsys) {
				return cand
			}
			parent := fs.get_directory_path(cur)
			if parent == cur || parent == '' {
				break
			}
			cur = parent
		}
	}
	return ''
}

// read_process_memory_bytes returns current GC or OS resident memory usage in bytes.
pub fn read_process_memory_bytes() u64 {
	gc_mem := u64(gc_memory_use())
	if gc_mem > 0 {
		return gc_mem
	}
	// Fallback: read RSS from /proc/self/statm (pages * 4096)
	if statm := os.read_file('/proc/self/statm') {
		parts := statm.trim_space().split(' ')
		if parts.len >= 2 {
			rss_pages := parts[1].u64()
			if rss_pages > 0 {
				return rss_pages * 4096
			}
		}
	}
	return 0
}

// read_memory_allocs_estimate estimates heap allocation count from GC stats or AST/Binder counts.
pub fn read_memory_allocs_estimate(files []&ast.SourceFileData, bound []&binder.BoundFile, types_count int) u64 {
	mut allocs := u64(0)
	usage := gc_heap_usage()
	if usage.total_bytes > 0 {
		allocs = u64(usage.total_bytes) / 64
	}
	if allocs == 0 {
		for sf in files {
			allocs += u64(sf.node_count) + u64(sf.tree.list_metas.len) + 4
		}
		for bf in bound {
			allocs += u64(bf.symbol_count) + u64(bf.flow_count) + 4
		}
		allocs += u64(types_count)
	}
	return allocs
}

struct PhysicalCpuCache {
mut:
	val i64
}

const g_phys_cpus = &PhysicalCpuCache{}

fn parse_cpu_siblings_count(buf &u8, n int) int {
	if n <= 0 {
		return 0
	}
	mut total := 0
	mut cur := -1
	mut range_start := -1
	for i := 0; i <= n; i++ {
		c := if i < n { unsafe { buf[i] } } else { u8(`,`) }
		if c >= `0` && c <= `9` {
			if cur < 0 {
				cur = int(c - `0`)
			} else {
				cur = cur * 10 + int(c - `0`)
			}
		} else if c == `-` {
			range_start = cur
			cur = -1
		} else if c == `,` || c == `\n` || c == `\r` || i == n {
			if cur >= 0 {
				if range_start >= 0 && cur >= range_start {
					total += (cur - range_start + 1)
				} else {
					total++
				}
			}
			cur = -1
			range_start = -1
		}
	}
	return total
}

// detect_physical_cpu_count returns cached physical core count so worker pools
// align to physical cores without oversubscribing SMT threads.
fn detect_physical_cpu_count() int {
	cached := stdatomic.load_i64(&unsafe { g_phys_cpus }.val)
	if cached > 0 {
		return int(cached)
	}
	logical := runtime.nr_cpus()
	mut phys := if logical > 12 {
		logical / 2
	} else if logical > 1 {
		logical
	} else {
		1
	}
	$if linux && !freestanding && !syscalls {
		fd := int(unsafe { C.syscall(C.SYS_openat, voidptr(i64(-100)), c'/sys/devices/system/cpu/cpu0/topology/thread_siblings_list', voidptr(i64(C.O_RDONLY | C.O_CLOEXEC)), voidptr(i64(0))) })
		if fd >= 0 {
			mut buf := [64]u8{}
			n := int(unsafe { C.syscall(C.SYS_read, voidptr(i64(fd)), voidptr(&buf[0]), voidptr(i64(63))) })
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			if n > 0 {
				sibs := parse_cpu_siblings_count(&buf[0], n)
				if sibs >= 1 && sibs <= logical && logical % sibs == 0 {
					phys = logical / sibs
				}
			}
		}
	}
	if phys < 1 {
		phys = 1
	} else if phys > 16 {
		phys = 16
	}
	stdatomic.store_i64(&unsafe { g_phys_cpus }.val, i64(phys))
	return phys
}

@[noinline]
fn collect_initial_jobs_for_program(opts &ProgramOptions, mut prog Program, eff_fs fs.VFS, cur_dir string, lib_dir string, is_os_fs bool, case_sensitive bool, allow_js bool, explain bool, trace_res bool, mut seen_pool UnmanagedStrI32Map) []PendingFileJob {
	mut initial_queue := []PendingFileJob{cap: opts.root_names.len + 128}
	resolve_json := prog.options.get_resolve_json_module()
	trust_wildcard_roots := opts.literal_file_names_len >= 0 && !isnil(opts.sharded_fs_cache)
		&& is_os_fs && case_sensitive
	validate_limit := if trust_wildcard_roots {
		opts.literal_file_names_len
	} else {
		opts.root_names.len
	}
	mut pre_root_abs := []string{}
	mut pre_root_exists := []bool{}
	if is_os_fs && !prog.options.single_threaded.is_true() && validate_limit >= 512 {
		rn := validate_limit
		pre_root_abs = []string{len: rn}
		pre_root_exists = []bool{len: rn}
		rw := detect_physical_cpu_count()
		if rw > 1 {
			chunk := (rn + rw - 1) / rw
			mut rthreads := []thread{cap: rw}
			for wi in 0 .. rw {
				s_i := wi * chunk
				if s_i >= rn {
					break
				}
				e_i := if s_i + chunk < rn { s_i + chunk } else { rn }
				rthreads << spawn fn (roots []string, s_i int, e_i int, cur_dir string, eff_fs fs.VFS, mut out_abs []string, mut out_ex []bool) {
					for i in s_i .. e_i {
						raw_root := roots[i]
						abs := if raw_root.len > 0 && raw_root[0] == `/`
							&& !needs_path_norm(raw_root) {
							raw_root
						} else {
							fs.get_normalized_absolute_path(raw_root, cur_dir)
						}
						out_abs[i] = abs
						out_ex[i] = eff_fs.file_exists(abs)
					}
				}(opts.root_names, s_i, e_i, cur_dir, eff_fs, mut pre_root_abs, mut
					pre_root_exists)
			}
			for th in rthreads {
				th.wait()
			}
		}
	}
	for idx, raw_root in opts.root_names {
		if trust_wildcard_roots && idx >= opts.literal_file_names_len {
			abs := if raw_root.len > 0 && raw_root[0] == `/` && !needs_path_norm(raw_root) {
				raw_root
			} else {
				fs.get_normalized_absolute_path(raw_root, cur_dir)
			}
			p_slot := i32(initial_queue.len)
			if seen_pool.insert_if_absent(abs, p_slot) {
				initial_queue << PendingFileJob{
					file_name:  abs
					canon_path: abs
					is_root:    true
					pool_idx:   p_slot
					reason:     if explain { 'Root file specified for compilation' } else { '' }
				}
			}
			continue
		}
		from_tsconfig_files := opts.literal_file_names_len >= 0
			&& idx < opts.literal_file_names_len
		abs := if pre_root_abs.len == validate_limit && idx < validate_limit
			&& pre_root_abs[idx] != '' {
			pre_root_abs[idx]
		} else if raw_root.len > 0 && raw_root[0] == `/` && !needs_path_norm(raw_root) {
			raw_root
		} else {
			fs.get_normalized_absolute_path(raw_root, cur_dir)
		}
		display_path := if from_tsconfig_files { abs } else { raw_root }
		reason_code := if from_tsconfig_files { u32(1409) } else { u32(1427) }
		canon := if case_sensitive { abs } else { fs.get_canonical_file_name(abs, case_sensitive) }
		exists := if pre_root_exists.len == validate_limit && idx < validate_limit {
			pre_root_exists[idx]
		} else {
			eff_fs.file_exists(abs)
		}
		if pre_root_abs.len == validate_limit && idx < validate_limit {
			pre_root_abs[idx] = ''
		}
		if !exists {
			is_dir := eff_fs.directory_exists(abs)
			if is_dir && (fs.has_ts_file_extension(abs) || fs.has_js_file_extension(abs)) {
				prog.program_diagnostics << make_root_file_diag_with_reason(reason_code, 6053,
					display_path)
			} else if is_dir || fs.extension(abs) == '' {
				prog.program_diagnostics << make_root_file_diag_with_reason(reason_code, 6231,
					display_path, "'.ts', '.tsx', '.d.ts', '.cts', '.d.cts', '.mts', '.d.mts'")
			} else {
				prog.program_diagnostics << make_root_file_diag_with_reason(reason_code, 6053,
					display_path)
			}
			continue
		}
		if fs.has_js_file_extension(abs) && !allow_js {
			prog.program_diagnostics << make_root_file_diag_with_reason(reason_code, 6504,
				display_path)
			continue
		}
		is_json := fs.has_json_file_extension(abs)
		if !fs.has_ts_file_extension(abs) && !fs.has_js_file_extension(abs)
			&& !(resolve_json && is_json) {
			if fs.extension(abs) == '' {
				prog.program_diagnostics << make_root_file_diag_with_reason(reason_code, 6231,
					display_path, "'.ts', '.tsx', '.d.ts', '.cts', '.d.cts', '.mts', '.d.mts'")
			} else {
				prog.program_diagnostics << make_root_file_diag_with_reason(reason_code, 6054,
					display_path, "'.ts', '.tsx', '.d.ts', '.cts', '.d.cts', '.mts', '.d.mts'")
			}
			continue
		}
		p_slot := i32(initial_queue.len)
		if seen_pool.insert_if_absent(canon, p_slot) {
			initial_queue << PendingFileJob{
				file_name:  abs
				canon_path: canon
				is_root:    true
				pool_idx:   p_slot
				reason:     if explain {
					if from_tsconfig_files {
						"Part of 'files' list in tsconfig.json"
					} else {
						'Root file specified for compilation'
					}
				} else {
					''
				}
			}
		}
	}
	if pre_root_abs.cap > 0 {
		unsafe {
			C.memset(pre_root_abs.data, 0, uint(pre_root_abs.len) * sizeof(string))
			pre_root_abs.free()
		}
	}
	if pre_root_exists.cap > 0 {
		unsafe {
			pre_root_exists.free()
		}
	}

	// 2. Initial default / --lib declaration files (matching TS7 fileloader.go order)
	if !prog.options.no_lib.is_true() {
		mut lib_files := []string{}
		if explicit_libs := prog.options.lib {
			for l in explicit_libs {
				mapped := tsmod.get_lib_file_name(l) or { l }
				if mapped !in lib_files {
					lib_files << mapped
				}
			}
		} else {
			lib_files << tsmod.get_default_lib_file_name(&prog.options)
		}
		for lf in lib_files {
			mut is_replaced := false
			mut full := if lib_dir != '' {
				join_clean_child(lib_dir, lf)
			} else {
				join_clean_child(cur_dir, '__kestrel_builtin_lib__/' + lf)
			}
			if prog.options.lib_replacement.is_true() && lf != 'lib.d.ts' {
				rpath, ok_rep := resolve_replaced_lib_file(lf, &prog.options, mut prog.resolver,
					cur_dir)
				if ok_rep {
					full = rpath
					is_replaced = true
				}
			}
			canon := if case_sensitive {
				full
			} else {
				fs.get_canonical_file_name(full, case_sensitive)
			}
			p_slot := i32(initial_queue.len)
			if seen_pool.insert_if_absent(canon, p_slot) {
				initial_queue << PendingFileJob{
					file_name:       full
					canon_path:      canon
					is_lib:          true
					is_replaced_lib: is_replaced
					lib_base:        lf
					pool_idx:        p_slot
					reason:          if explain {
						"Default library for target '${prog.options.get_emit_script_target().str()}'"
					} else {
						''
					}
				}
			}
		}
	}

	// 3. Automatic @types directives (after root files + libs, matching TS7 fileloader.go)
	if !prog.options.no_resolve.is_true() && opts.root_names.len > 0 {
		type_names := prog.resolver.get_automatic_type_directive_names(&prog.options,
			cur_dir)
		dummy_containing := join_clean_child(cur_dir, '__inferred type names__.ts')
		mut has_explicit_types := false
		if _ := prog.options.types {
			has_explicit_types = true
		}
		for tname in type_names {
			resolved, t_traces := prog.resolver.resolve_type_reference_directive(tname,
				dummy_containing, .commonjs, none)
			if trace_res {
				for te in t_traces {
					prog.trace_lines << te.format()
				}
			}
			if resolved.is_resolved() {
				abs := if needs_path_norm(resolved.resolved_file_name) {
					fs.normalize_path(resolved.resolved_file_name)
				} else {
					resolved.resolved_file_name
				}
				canon := if case_sensitive {
					abs
				} else {
					fs.get_canonical_file_name(abs, case_sensitive)
				}
				p_slot := i32(initial_queue.len)
				if seen_pool.insert_if_absent(canon, p_slot) {
					initial_queue << PendingFileJob{
						file_name:  abs
						canon_path: canon
						pool_idx:   p_slot
						reason:     if explain {
							"Entry point for implicit type library '${tname}'"
						} else {
							''
						}
					}
				}
			} else if has_explicit_types {
				reason_code := if !prog.options.uses_wildcard_types() {
					u32(1417)
				} else {
					u32(1420)
				}
				mut d2688 := diag.new_diagnostic_by_code(0, '', 0, 0, 2688, tname)
				mut chain := diag.new_diagnostic_by_code(0, '', 0, 0, 1430)
				chain.message_chain << diag.new_diagnostic_by_code(0, '', 0, 0, reason_code,
					tname)
				d2688.message_chain << chain
				prog.program_diagnostics << d2688
			}
		}
	}
	return initial_queue
}

@[noinline]
fn run_single_threaded_bfs_cold(opts &ProgramOptions, mut prog Program, eff_fs fs.VFS, atoms &mem.AtomTable, target_int int, eff_lib_cache &LibSnapshotStore, mut res_mode_cache DirResModeCache, lib_dir string, case_sensitive bool, allow_js bool, is_inc bool, explain bool, is_os_fs bool, drop_no_check_slabs bool, release_ts_text bool, timing_mode u8, initial_queue []PendingFileJob, mut seen_pool UnmanagedStrI32Map, mut parsed_pool ParsedResultPool) {
	res_mode_cache.single_threaded = true
	prog.resolver.set_single_threaded(true)
	if prog.owns_dir_cache && !isnil(prog.dir_cache) {
		prog.dir_cache.set_single_threaded(true)
	}
	defer {
		res_mode_cache.single_threaded = false
		prog.resolver.set_single_threaded(false)
		if prog.owns_dir_cache && !isnil(prog.dir_cache) {
			prog.dir_cache.set_single_threaded(false)
		}
	}
	mut queue := new_pending_job_queue(initial_queue.len + 256)
	if prog.options.trace_resolution.is_true() {
		mr := prog.options.get_module_resolution_kind()
		if mr == .node16 || mr == .nodenext {
			for j in initial_queue {
				if j.is_lib || j.file_name == '' {
					continue
				}
				fdir := fs.get_directory_path(j.file_name)
				if fdir != '' {
					_ = prog.resolver.get_package_scope_for_path(fdir)
				}
			}
		}
	}
	for qi, j in initial_queue {
		is_heavy := j.is_lib
			&& (j.lib_base.starts_with('lib.dom') || j.lib_base.starts_with('lib.webworker'))
		queue.push_idx(i32(qi), j.is_lib, is_heavy)
	}
	mut local_res := WorkerModResCache{}
	local_res.reserve_init(if initial_queue.len > 512 { 2048 } else { 512 })
	mut worker_nc := scanner.acquire_name_cache(atoms)
	mut klib_scratch := []u8{}
	mut dyn_remap_buf := []mem.AtomId{}
	read_scratch := unsafe { &u8(mem.alloc_noscan_raw(262145)) }
	mut q_head := 0
	for q_head < queue.len {
		if !isnil(prog.cancel) && prog.cancel.is_cancelled() {
			prog.cancelled = true
			break
		}
		q_item := queue.at(q_head)
		q_head++
		p_idx := int(q_item & q_pool_idx_mask)
		mut r := parsed_pool.slot_ptr(p_idx)
		process_single_file_job(eff_fs, atoms, &prog.options, target_int, eff_lib_cache,
			opts.file_cache, prog.resolver, &res_mode_cache, mut local_res, mut worker_nc,
			mut klib_scratch, mut dyn_remap_buf, read_scratch, 262144, lib_dir, case_sensitive,
			allow_js, is_inc, explain, is_os_fs, drop_no_check_slabs, release_ts_text,
			timing_mode, prog.cancel, mut r)
		if r.ok {
			for mut rr in r.next_refs {
				cand_idx := i32(parsed_pool.len)
				if seen_pool.insert_if_absent(rr.job.canon_path, cand_idx) {
					next_idx := parsed_pool.alloc_slot()
					rr.dst_pool_idx = next_idx
					mut next_slot := parsed_pool.slot_ptr(int(next_idx))
					next_slot.job = rr.job
					next_slot.job.pool_idx = next_idx
					is_heavy := rr.job.is_lib && (rr.job.lib_base.starts_with('lib.dom')
						|| rr.job.lib_base.starts_with('lib.webworker'))
					queue.push_idx(next_idx, rr.job.is_lib, is_heavy)
				} else {
					rr.dst_pool_idx = seen_pool.get_or(rr.job.canon_path, -1)
				}
			}
		}
	}
	queue.free()
	local_res.free()
	scanner.release_name_cache(mut worker_nc, atoms)
	if klib_scratch.cap > 0 {
		$if !gcboehm ? {
			mem.free_unmanaged_array(mut klib_scratch)
		} $else {
			unsafe {
				klib_scratch.free()
			}
		}
	}
	unsafe {
		if !isnil(read_scratch) {
			mem.free_noscan(read_scratch)
		}
	}
	if dyn_remap_buf.cap > 0 {
		mem.free_unmanaged_array(mut dyn_remap_buf)
	}
}

@[noinline]
fn finalize_program_graph_cold(opts &ProgramOptions, mut prog Program, cur_dir string, lib_dir_canon string, case_sensitive bool, is_inc bool, dedup_pkgs bool, explain bool, trace_res bool, owns_dir_cache bool, mut initial_queue []PendingFileJob, mut seen_pool UnmanagedStrI32Map, mut parsed_pool ParsedResultPool) i64 {
	// Deterministic post-order DFS collection + PackageId deduplication (matching TS7 filesParser.getProcessedFiles)
	mut dfs_state := DfsCollectState{
		visited_pool:        []bool{len: parsed_pool.len}
		lib_pool_idxs:       []int{cap: 128}
		usr_pool_idxs:       []int{cap: parsed_pool.len}
		record_pre_order:    trace_res
		pre_order_pool_idxs: if trace_res { []int{cap: parsed_pool.len} } else { []int{} }
	}
	for job in initial_queue {
		collect_dfs_job(job, mut parsed_pool, &seen_pool, lib_dir_canon, dedup_pkgs, prog.owns_atoms, mut
			dfs_state)
	}
	t_dfs_done := time.sys_mono_now()
	for mj in dfs_state.missing_roots {
		prog.program_diagnostics << make_root_file_diag(6053, mj.file_name)
	}
	for uj in dfs_state.unreadable_errors {
		prog.program_diagnostics << make_root_file_diag(5083, uj.file_name)
	}

	// Sort lib files by TS7 priority and place libs before non-lib files (matching TS7 sortLibs)
	dfs_state.lib_pool_idxs.sort_with_compare(fn [parsed_pool, lib_dir_canon, case_sensitive] (a &int, b &int) int {
		sa := parsed_pool.slot_ptr(*a)
		sb := parsed_pool.slot_ptr(*b)
		pa := if sa.job.is_replaced_lib {
			tsmod.lib_map_entries.len + 2
		} else {
			default_lib_file_priority(sa.sf.file_name, lib_dir_canon, case_sensitive)
		}
		pb := if sb.job.is_replaced_lib {
			tsmod.lib_map_entries.len + 2
		} else {
			default_lib_file_priority(sb.sf.file_name, lib_dir_canon, case_sensitive)
		}
		if pa < pb {
			return -1
		}
		if pa > pb {
			return 1
		}
		ia := if sa.job.pool_idx >= 0 { int(sa.job.pool_idx) } else { *a + 1_000_000 }
		ib := if sb.job.pool_idx >= 0 { int(sb.job.pool_idx) } else { *b + 1_000_000 }
		if ia < ib {
			return -1
		}
		if ia > ib {
			return 1
		}
		return 0
	})

	mut ordered_pool_idxs := []int{cap: dfs_state.lib_pool_idxs.len + dfs_state.usr_pool_idxs.len}
	ordered_pool_idxs << dfs_state.lib_pool_idxs
	ordered_pool_idxs << dfs_state.usr_pool_idxs
	total_files_n := ordered_pool_idxs.len
	prog.files = []&ast.SourceFileData{cap: total_files_n}
	prog.bound_files = []&binder.BoundFile{cap: total_files_n}
	if explain {
		prog.file_origins = []FileOrigin{cap: total_files_n}
	}

	mut pool_to_file_p1 := mem.make_unmanaged_array[i32](parsed_pool.len, parsed_pool.len)
	collect_incoming := prog.options.composite.is_true() && prog.options.config_file_path != ''
	need_path_maps := !(prog.options.no_check.is_true() && prog.options.no_emit.is_true()
		&& !is_inc && isnil(opts.file_cache))
	mut total_lines := 0
	mut total_idents := i64(0)
	mut total_syms := 0
	for p_idx in ordered_pool_idxs {
		r := parsed_pool.slot_ptr(p_idx)
		f_idx := prog.files.len
		fid := mem.FileId(f_idx + 1)
		pool_to_file_p1[p_idx] = i32(f_idx + 1)
		mut sf := r.sf
		mut bf := r.bf
		sf.file_id = fid
		total_lines += if r.no_check_lines > 0 {
			int(r.no_check_lines)
		} else {
			sf.line_map.line_count()
		}
		total_idents += i64(sf.identifier_count)
		if !isnil(bf) {
			total_syms += int(bf.symbol_count)
		}
		if sf.identifiers.cap > 0 {
			unsafe {
				sf.identifiers.free()
				sf.identifiers = []mem.AtomId{}
			}
		}
		for mut d in sf.parse_diagnostics {
			d.file_id = fid
			d.file_name = sf.file_name
		}
		for mut d in sf.js_diagnostics {
			d.file_id = fid
			d.file_name = sf.file_name
		}
		for mut d in sf.jsdoc_diagnostics {
			d.file_id = fid
			d.file_name = sf.file_name
		}
		if !isnil(bf) {
			for mut d in bf.bind_diagnostics {
				d.file_id = fid
				d.file_name = sf.file_name
			}
		}
		prog.files << sf
		prog.bound_files << bf
		if r.no_check_allocs > 0 {
			prog.cached_no_check_allocs += r.no_check_allocs
		}
		if need_path_maps {
			prog.file_by_path[r.job.canon_path] = f_idx
			if is_inc || !isnil(opts.file_cache) || r.implied_format != .commonjs {
				prog.file_implied_formats[u32(fid)] = r.implied_format
			}
			if r.job.is_lib || (lib_dir_canon != '' && r.job.canon_path.starts_with(lib_dir_canon))
				|| sf.file_name.contains('__kestrel_builtin_lib__') {
				prog.default_lib_files[u32(fid)] = true
				if r.job.is_replaced_lib {
					prog.replaced_lib_files[u32(fid)] = true
				}
			}
		}
		if r.job.is_root && (need_path_maps || collect_incoming) {
			prog.root_file_ids[u32(fid)] = true
		}
		if explain {
			prog.file_origins << FileOrigin{
				file_name: sf.file_name
				reason:    r.job.reason
			}
		}
		if trace_res && dfs_state.pre_order_pool_idxs.len == 0 && r.traces.len > 0 {
			for tl in r.traces {
				prog.trace_lines << tl.clone()
			}
		}
		if r.content_hash != '' {
			prog.file_hashes[r.job.canon_path] = r.content_hash
		}
		for mr in r.missing_refs {
			if mr.code == 0 {
				prog.elided_side_effect_locs << (u64(fid) << 32) | u64(u32(mr.pos))
				continue
			}
			if mr.path2 != '' {
				prog.program_diagnostics << diag.new_diagnostic_by_code(fid, sf.file_name,
					mr.pos, mr.len, mr.code, mr.path, mr.path2)
			} else {
				prog.program_diagnostics << diag.new_diagnostic_by_code(fid, sf.file_name,
					mr.pos, mr.len, mr.code, mr.path)
			}
		}
	}
	if trace_res && dfs_state.pre_order_pool_idxs.len > 0 {
		for po_idx in dfs_state.pre_order_pool_idxs {
			pr := parsed_pool.slot_ptr(po_idx)
			for tl in pr.traces {
				prog.trace_lines << tl.clone()
			}
		}
	}

	for red in dfs_state.redirects {
		if need_path_maps {
			if target_idx := prog.file_by_path[red[1]] {
				prog.file_by_path[red[0]] = target_idx
			}
		}
		p0 := seen_pool.get_or(red[0], -1)
		p1 := seen_pool.get_or(red[1], -1)
		if p0 >= 0 && p1 >= 0 && pool_to_file_p1[p1] > 0 {
			pool_to_file_p1[p0] = pool_to_file_p1[p1]
		}
	}

	// Free temporary FS/directory caches accumulated during BFS graph resolution
	if prog.owns_dir_cache && !isnil(prog.dir_cache) {
		prog.dir_cache.clear()
	}

	// Wire resolved_imports map and file_deps using final FileIds
	mut incoming_by_dst := map[u32][]IncomingImportRef{}
	collect_inc_arg := collect_incoming
	prog.wire_program_imports_and_leaves_cold(opts, &ordered_pool_idxs, &seen_pool,
		&parsed_pool, &pool_to_file_p1, collect_inc_arg, is_inc, mut incoming_by_dst)

	// Free temporary BFS pools promptly to keep peak RSS lean before checking
	mem.free_unmanaged_array(mut pool_to_file_p1)
	seen_pool.clear()
	parsed_pool.free()
	unsafe {
		initial_queue.free()
		ordered_pool_idxs.free()
		dfs_state.visited_pool.free()
		dfs_state.lib_pool_idxs.free()
		dfs_state.usr_pool_idxs.free()
		dfs_state.pre_order_pool_idxs.free()
		dfs_state.pkg_to_canon.free()
		dfs_state.redirects.free()
		dfs_state.missing_roots.free()
		dfs_state.unreadable_errors.free()
		dfs_state.missing_seen.free()
	}

	// Populate base work metrics
	prog.stats.files = prog.files.len
	prog.stats.lines = total_lines
	prog.stats.identifiers = total_idents
	prog.stats.symbols = total_syms
	if is_inc && prog.options.config_file_path != '' && !isnil(prog.resolver) {
		prog.inc_package_jsons, prog.inc_missing_package_jsons = prog.resolver.collect_package_json_paths()
	}
	if isnil(opts.file_cache) && !isnil(prog.resolver) {
		prog.resolver.clear_caches()
	}
	// Defer dirty-page purge until once right after build_program_env + post-merge frees
	// (before check_program_with_env) to avoid double-purge #PF refaults.
	_ = owns_dir_cache
	prog.common_source_dir = compute_common_source_dir(prog.files, &prog.options, cur_dir,
		case_sensitive)
	prog.validate_program_options()
	if collect_incoming {
		prog.validate_composite_file_list(&incoming_by_dst)
		unsafe {
			incoming_by_dst.free()
		}
	}
	if prog.options.no_check.is_true() && prog.options.no_emit.is_true() && !is_inc
		&& isnil(opts.file_cache) {
		unsafe {
			if prog.file_by_path.len > 0 {
				prog.file_by_path.free()
				prog.file_by_path = map[string]int{}
			}
			if prog.root_file_ids.len > 0 {
				prog.root_file_ids.free()
				prog.root_file_ids = map[u32]bool{}
			}
			if prog.file_implied_formats.len > 0 {
				prog.file_implied_formats.free()
				prog.file_implied_formats = map[u32]tsmod.ResolutionMode{}
			}
		}
	}
	return t_dfs_done
}

@[noinline]
fn (mut prog Program) wire_program_imports_and_leaves_cold(opts &ProgramOptions, ordered_pool_idxs &[]int, seen_pool &UnmanagedStrI32Map, parsed_pool &ParsedResultPool, pool_to_file_p1 &[]i32, collect_incoming bool, is_inc bool, mut incoming_by_dst map[u32][]IncomingImportRef) {
	need_resolved_imports := !(prog.options.list_files_only.is_true()
		|| (prog.options.no_check.is_true() && !is_inc && isnil(opts.file_cache)))
	track_leaf_release := isnil(opts.file_cache) && prog.options.no_emit.is_true() && !is_inc
		&& !prog.options.list_files_only.is_true() && !prog.options.no_check.is_true()
	n_files := prog.files.len
	mut importer_counts := if track_leaf_release { []u32{len: n_files} } else { []u32{} }
	mut edge_offs := if track_leaf_release { []int{len: n_files + 1} } else { []int{} }
	mut edge_dsts := if track_leaf_release { []int{cap: n_files * 2} } else { []int{} }
	mut seen_stamp := if track_leaf_release { []int{len: n_files} } else { []int{} }
	if need_resolved_imports || collect_incoming || is_inc || track_leaf_release {
		for f_idx, p_idx in *ordered_pool_idxs {
			if track_leaf_release && f_idx < n_files {
				edge_offs[f_idx] = edge_dsts.len
			}
			stamp := f_idx + 1
			r := parsed_pool.slot_ptr(p_idx)
			src_fid := prog.files[f_idx].file_id
			for rr in r.next_refs {
				if rr.is_import || rr.is_file_dep {
					dst_p_idx := if rr.dst_pool_idx >= 0 {
						int(rr.dst_pool_idx)
					} else {
						seen_pool.get_or(rr.job.canon_path, -1)
					}
					if dst_p_idx >= 0 {
						dst_fp1 := (*pool_to_file_p1)[dst_p_idx]
						if dst_fp1 > 0 {
							dst_idx := int(dst_fp1) - 1
							dst_fid := prog.files[dst_idx].file_id
							if track_leaf_release && dst_idx != f_idx && dst_idx >= 0
								&& dst_idx < n_files && seen_stamp[dst_idx] != stamp {
								seen_stamp[dst_idx] = stamp
								importer_counts[dst_idx]++
								edge_dsts << dst_idx
							}
							if need_resolved_imports && rr.imp_node != mem.nil_node_id {
								key := (u64(src_fid) << 32) | u64(rr.imp_node)
								prog.resolved_imports[key] = dst_fid
							}
							if collect_incoming {
								incoming_by_dst[u32(dst_fid)] << IncomingImportRef{
									src_fid:  src_fid
									imp_node: rr.imp_node
									imp_pos:  rr.imp_pos
									imp_len:  rr.imp_len
								}
							}
							if is_inc {
								prog.file_deps[u32(src_fid)] << u32(dst_fid)
							}
						}
					}
				}
			}
			if is_inc && r.diag_dep_canons.len > 0 {
				for dc in r.diag_dep_canons {
					dst_p_idx := seen_pool.get_or(dc, -1)
					if dst_p_idx >= 0 {
						dst_fp1 := (*pool_to_file_p1)[dst_p_idx]
						if dst_fp1 > 0 {
							dst_idx := int(dst_fp1) - 1
							dst_fid := prog.files[dst_idx].file_id
							prog.file_deps[u32(src_fid)] << u32(dst_fid)
						}
					}
				}
			}
		}
		if track_leaf_release {
			edge_offs[n_files] = edge_dsts.len
		}
	}
	if track_leaf_release && n_files > 0 {
		mut leaves := []bool{len: n_files}
		mut releasable := []bool{len: n_files}
		mut global_emitter := []bool{len: n_files}
		for i, sf in prog.files {
			has_bf := i < prog.bound_files.len && !isnil(prog.bound_files[i])
			mut is_global := u32(sf.file_id) in prog.default_lib_files
				|| sf.module_augmentations.len > 0 || sf.ambient_module_names.len > 0 || !has_bf
			if has_bf {
				bf := prog.bound_files[i]
				if !bf.is_external_module() || bf.has_global_aug
					|| bf.module_augmentations.len > 0 || bf.ambient_modules.len > 0
					|| bf.pattern_ambient_modules.len > 0
					|| bf.global_exports != binder.nil_symbol_table_id {
					is_global = true
				}
			}
			global_emitter[i] = is_global
			if !sf.is_declaration_file && !is_global {
				releasable[i] = true
				if importer_counts[i] == 0 {
					leaves[i] = true
				}
			}
		}
		prog.leaf_release_allowed = leaves
		prog.scc_release_plan = checker.build_scc_release_plan(n_files, edge_offs, edge_dsts,
			releasable, global_emitter)
		unsafe {
			releasable.free()
			global_emitter.free()
		}
	}
	unsafe {
		if importer_counts.cap > 0 {
			importer_counts.free()
		}
		if edge_offs.cap > 0 {
			edge_offs.free()
		}
		if edge_dsts.cap > 0 {
			edge_dsts.free()
		}
		if seen_stamp.cap > 0 {
			seen_stamp.free()
		}
	}
}

fn vfs_unsorted_entries_hook(ctx voidptr, path string) fs.AccessibleEntries {
	mut dc := unsafe { &ShardedDirCache(ctx) }
	return dc.get_accessible_entries_unsorted(path)
}

// create_program discovers, parses, binds, and orders all files in a TypeScript program.
pub fn create_program(opts ProgramOptions) &Program {
	t_start := time.sys_mono_now()
	trace := os.getenv('KESTREL_TRACE_TIMINGS') == '1'
	cur_dir := if opts.current_dir != '' {
		if needs_path_norm(opts.current_dir) {
			fs.normalize_path(opts.current_dir)
		} else {
			opts.current_dir
		}
	} else {
		wd := os.getwd()
		if needs_path_norm(wd) {
			fs.normalize_path(wd)
		} else {
			wd
		}
	}
	mut dir_cache := opts.sharded_fs_cache
	owns_dir_cache := isnil(dir_cache)
	mut eff_fs := opts.fsys
	if owns_dir_cache {
		dir_cache = new_sharded_dir_cache(opts.fsys)
		eff_fs = fs.VFS(dir_cache)
	}
	lib_dir := resolve_default_lib_dir(opts.lib_dir, eff_fs, cur_dir)
	owns_atoms := isnil(opts.file_cache)
	atoms := if !isnil(opts.file_cache) {
		unsafe { opts.file_cache.atoms }
	} else {
		mem.new_preseeded_atom_table()
	}
	mut resolver := tsmod.new_module_resolver(eff_fs, cur_dir, opts.options)
	if !isnil(dir_cache) {
		resolver.set_fs_generation_ptr(dir_cache.fs_generation_ptr())
		resolver.set_unsorted_entries_hook(voidptr(dir_cache), vfs_unsorted_entries_hook)
	}
	eff_lib_cache := if isnil(opts.lib_cache) {
		new_lib_snapshot_store('')
	} else {
		unsafe { opts.lib_cache }
	}
	t_init_done := time.sys_mono_now()

	is_os_fs := (dir_cache != unsafe { nil } && dir_cache.is_os_fs) || eff_fs is fs.OsFS
	mut prog := &Program{
		current_dir:              cur_dir
		lib_dir:                  lib_dir
		options:                  opts.options.clone()
		fsys:                     eff_fs
		dir_cache:                dir_cache
		owns_dir_cache:           owns_dir_cache
		is_os_fs:                 is_os_fs
		release_cli_no_emit_text: opts.release_no_emit_text_for_cli && is_os_fs
			&& !opts.options.is_incremental() && isnil(opts.file_cache)
		skip_teardown:            opts.skip_teardown && !opts.options.is_incremental()
			&& isnil(opts.file_cache)
		atoms:                    atoms
		owns_atoms:               owns_atoms
		file_cache:               unsafe { opts.file_cache }
		resolver:                 resolver
		lib_cache:                eff_lib_cache
		cancel:                   unsafe { opts.cancel }
		config_diagnostics:       if opts.config_diagnostics.len > 0 {
			opts.config_diagnostics.clone()
		} else {
			[]diag.Diagnostic{}
		}
		project_references:       if opts.project_references.len > 0 {
			opts.project_references.clone()
		} else {
			[]tsmod.ProjectReference{}
		}
		ignore_incremental_skip:  opts.ignore_incremental_skip
	}
	prog.stats.config_time_ns = opts.config_time_ns
	prog.stats.build_info_read_time_ns = opts.build_info_read_time_ns
	prog.stats.changes_compute_time_ns = opts.changes_compute_time_ns

	case_sensitive := eff_fs.use_case_sensitive_file_names()
	explain := opts.explain_files
	trace_res := prog.options.trace_resolution.is_true()
	mut seen_pool := UnmanagedStrI32Map{}
	seen_cap_hint := if opts.root_names.len > 512 {
		opts.root_names.len * 2 + 1536
	} else {
		opts.root_names.len * 10 + 1536
	}
	seen_pool.reserve(seen_cap_hint)
	allow_js := prog.options.get_allow_js()

	mut initial_queue := collect_initial_jobs_for_program(&opts, mut prog, eff_fs, cur_dir,
		lib_dir, is_os_fs, case_sensitive, allow_js, explain, trace_res, mut seen_pool)

	// 4. Parallel BFS waves: read + parse + bind across worker threads
	lib_dir_canon := if lib_dir != '' {
		fs.ensure_trailing_directory_separator(fs.get_canonical_file_name(lib_dir, case_sensitive))
	} else {
		''
	}
	is_inc := prog.options.is_incremental() && !prog.options.no_emit.is_true()
	timing_mode := if trace {
		u8(2)
	} else if prog.options.diagnostics.is_true() || prog.options.extended_diagnostics.is_true() {
		u8(1)
	} else {
		u8(0)
	}
	dedup_pkgs := !prog.options.deduplicate_packages.is_false()
	drop_no_check_slabs := (opts.drop_slabs_on_no_check || !isnil(opts.sharded_fs_cache))
		&& prog.options.no_check.is_true()
		&& prog.options.no_emit.is_true() && !is_inc && isnil(opts.file_cache)
	mut workers := if prog.options.single_threaded.is_true() || trace_res {
		1
	} else {
		phys := detect_physical_cpu_count()
		if drop_no_check_slabs || prog.options.list_files_only.is_true() {
			if initial_queue.len > 0 && initial_queue.len < 32 && phys > 4 {
				4
			} else {
				phys
			}
		} else if phys > 8 {
			8
		} else {
			phys
		}
	}
	if w_env := os.getenv_opt('KESTREL_PARSE_WORKERS') {
		w_val := w_env.int()
		if w_val >= 1 {
			workers = w_val
		}
	}
	target_int := int(prog.options.get_emit_script_target())
	mut parsed_pool := new_parsed_result_pool(initial_queue.len)
	for qi, j in initial_queue {
		parsed_pool.slot_ptr(qi).job = j
	}
	mut res_mode_cache := DirResModeCache{}
	wave_cnt := 1
	t_roots_done := time.sys_mono_now()

	if trace {
		eprintln('[TRACE create_program] roots=${initial_queue.len} in ${f64(t_roots_done - t_init_done) / 1e6:.1f}ms')
	}
	allow_pretty_release := opts.release_no_emit_text_for_cli && is_os_fs
	release_ts_text := (opts.release_non_pretty_no_emit_text || allow_pretty_release) && !is_inc
		&& isnil(opts.file_cache) && prog.options.no_emit.is_true()
		&& (!prog.options.pretty.is_true() || allow_pretty_release)
	if workers <= 1 || initial_queue.len == 0 {
		run_single_threaded_bfs_cold(&opts, mut prog, eff_fs, atoms, target_int, eff_lib_cache, mut
			res_mode_cache, lib_dir, case_sensitive, allow_js, is_inc, explain, is_os_fs,
			drop_no_check_slabs, release_ts_text, timing_mode, initial_queue, mut seen_pool, mut
			parsed_pool)
	} else {
		mut worker_pool := new_program_worker_pool(workers, eff_fs, atoms, &prog.options,
			target_int, eff_lib_cache, opts.file_cache, prog.resolver, &res_mode_cache,
			lib_dir, case_sensitive, allow_js, is_inc, explain, is_os_fs, drop_no_check_slabs,
			release_ts_text, timing_mode, prog.cancel, initial_queue, seen_pool, parsed_pool)
		worker_pool.run()
		if !isnil(prog.cancel) && prog.cancel.is_cancelled() {
			prog.cancelled = true
		}
		parsed_pool = worker_pool.parsed_pool
		seen_pool = worker_pool.seen_pool
		worker_pool.close()
	}
	res_mode_cache.free()

	t_bfs_done := time.sys_mono_now()
	timing_sums := collect_program_timing_sums(&parsed_pool, timing_mode)
	t_dfs_done := finalize_program_graph_cold(&opts, mut prog, cur_dir, lib_dir_canon,
		case_sensitive, is_inc, dedup_pkgs, explain, trace_res, owns_dir_cache, mut initial_queue, mut
		seen_pool, mut parsed_pool)
	finish_create_program_timings_cold(mut prog, timing_sums, t_start, t_init_done,
		t_roots_done, t_bfs_done, t_dfs_done, wave_cnt, trace)
	return prog
}

struct ProgramTimingSums {
	parse_ns u64
	bind_ns  u64
	res_ns   u64
	read_ns  u64
	snap_ns  u64
	mode_ns  u64
	imp_ns   u64
	extra_ns u64
}

fn collect_program_timing_sums(parsed_pool &ParsedResultPool, timing_mode u8) ProgramTimingSums {
	if timing_mode == 0 {
		return ProgramTimingSums{}
	}
	mut sum_parse := u64(0)
	mut sum_bind := u64(0)
	mut sum_res := u64(0)
	mut total_read_ns := u64(0)
	mut total_snap_ns := u64(0)
	mut total_mode_ns := u64(0)
	mut total_imp_ns := u64(0)
	mut total_extra_ns := u64(0)
	mut pool := unsafe { parsed_pool }
	for p_i in 0 .. pool.len {
		r := pool.slot_ptr(p_i)
		sum_parse += r.parse_ns
		sum_bind += r.bind_ns
		sum_res += r.resolve_ns
		total_read_ns += r.read_ns
		total_snap_ns += r.snap_ns
		total_mode_ns += r.mode_ns
		total_imp_ns += r.imp_ns
		total_extra_ns += r.extra_ns
	}
	return ProgramTimingSums{
		parse_ns: sum_parse
		bind_ns:  sum_bind
		res_ns:   sum_res
		read_ns:  total_read_ns
		snap_ns:  total_snap_ns
		mode_ns:  total_mode_ns
		imp_ns:   total_imp_ns
		extra_ns: total_extra_ns
	}
}

@[noinline]
fn finish_create_program_timings_cold(mut prog Program, sums ProgramTimingSums, t_start i64, t_init_done i64, t_roots_done i64, t_bfs_done i64, t_dfs_done i64, wave_cnt int, trace bool) {
	mut total_parse_ns := u64(0)
	mut total_bind_ns := u64(0)
	mut total_res_ns := u64(0)
	bfs_elapsed := u64(t_bfs_done - t_roots_done)
	total_work := sums.parse_ns + sums.bind_ns + sums.res_ns
	if total_work > 0 {
		total_parse_ns = u64(f64(bfs_elapsed) * (f64(sums.parse_ns) / f64(total_work)))
		total_bind_ns = u64(f64(bfs_elapsed) * (f64(sums.bind_ns) / f64(total_work)))
		total_res_ns = u64(f64(bfs_elapsed) * (f64(sums.res_ns) / f64(total_work)))
	} else {
		total_parse_ns = bfs_elapsed
	}
	prog.stats.parse_time_ns = total_parse_ns
	prog.stats.bind_time_ns = total_bind_ns
	t_end := time.sys_mono_now()
	if trace {
		eprintln('[TRACE create_program] init=${f64(t_init_done - t_start) / 1e6:.1f}ms roots=${f64(t_roots_done - t_init_done) / 1e6:.1f}ms waves(${wave_cnt})=${f64(t_bfs_done - t_roots_done) / 1e6:.1f}ms (parse=${f64(total_parse_ns) / 1e6:.1f}ms bind=${f64(total_bind_ns) / 1e6:.1f}ms res=${f64(total_res_ns) / 1e6:.1f}ms) [sum: read=${f64(sums.read_ns) / 1e6:.1f}ms snap=${f64(sums.snap_ns) / 1e6:.1f}ms mode=${f64(sums.mode_ns) / 1e6:.1f}ms imp=${f64(sums.imp_ns) / 1e6:.1f}ms extra=${f64(sums.extra_ns) / 1e6:.1f}ms] dfs=${f64(t_dfs_done - t_bfs_done) / 1e6:.1f}ms post=${f64(t_end - t_dfs_done) / 1e6:.1f}ms total=${f64(t_end - t_start) / 1e6:.1f}ms files=${prog.files.len}')
	}
	prog.stats.total_time_ns = t_end - t_start
}

const prog_pool_chunk_shift = 8
const prog_pool_chunk_size = 1 << prog_pool_chunk_shift
const prog_pool_chunk_mask = prog_pool_chunk_size - 1

struct ParsedResultPool {
mut:
	chunks [][]ParsedFileJobResult
	len    int
}

fn new_parsed_result_pool(init_len int) ParsedResultPool {
	req_chunks := (init_len + prog_pool_chunk_mask) >> prog_pool_chunk_shift
	alloc_chunks := req_chunks
	cap_chunks := if alloc_chunks < 16 { 16 } else { alloc_chunks * 2 }
	mut p := ParsedResultPool{
		chunks: [][]ParsedFileJobResult{cap: cap_chunks}
		len:    init_len
	}
	for _ in 0 .. alloc_chunks {
		p.chunks << []ParsedFileJobResult{len: prog_pool_chunk_size}
	}
	return p
}

@[inline]
fn (mut p ParsedResultPool) alloc_slot() i32 {
	idx := p.len
	if (idx & prog_pool_chunk_mask) == 0 && (idx >> prog_pool_chunk_shift) >= p.chunks.len {
		p.chunks << []ParsedFileJobResult{len: prog_pool_chunk_size}
	}
	p.len++
	return i32(idx)
}

@[inline]
fn (p &ParsedResultPool) slot_ptr(idx int) &ParsedFileJobResult {
	return unsafe { &p.chunks[idx >> prog_pool_chunk_shift][idx & prog_pool_chunk_mask] }
}

fn (mut p ParsedResultPool) free() {
	for c_idx in 0 .. p.chunks.len {
		base := c_idx << prog_pool_chunk_shift
		end := if base + prog_pool_chunk_size < p.len {
			prog_pool_chunk_size
		} else {
			p.len - base
		}
		mut ch := unsafe { p.chunks[c_idx] }
		for i in 0 .. end {
			mut r := unsafe { &ch[i] }
			unsafe {
				if r.next_refs.cap > 0 {
					r.next_refs.free()
				}
				if r.missing_refs.cap > 0 {
					r.missing_refs.free()
				}
				if r.traces.cap > 0 {
					r.traces.free()
				}
			}
		}
		unsafe {
			ch.free()
		}
	}
	unsafe {
		p.chunks.free()
	}
	p.len = 0
}

const q_flag_is_lib = u32(1) << 31
const q_flag_heavy_lib = u32(1) << 30
const q_pool_idx_mask = (u32(1) << 30) - 1
const q_chunk_shift = 8
const q_chunk_size = 1 << q_chunk_shift
const q_chunk_mask = q_chunk_size - 1

struct PendingJobQueue {
mut:
	chunks [][]u32
	len    int
	head   int
}

fn new_pending_job_queue(cap_hint int) PendingJobQueue {
	init_chunks := (cap_hint + q_chunk_mask) >> q_chunk_shift
	cap_chunks := if init_chunks < 16 { 16 } else { init_chunks }
	mut q := PendingJobQueue{
		chunks: [][]u32{cap: cap_chunks}
	}
	if cap_hint >= 1024 {
		pre := if init_chunks > 4 { 4 } else { init_chunks }
		for _ in 0 .. pre {
			q.chunks << []u32{len: q_chunk_size}
		}
	}
	return q
}

@[inline]
fn encode_q_item(pool_idx i32, is_lib bool, is_heavy bool) u32 {
	mut v := u32(pool_idx) & q_pool_idx_mask
	if is_lib {
		v |= q_flag_is_lib
	}
	if is_heavy {
		v |= q_flag_heavy_lib
	}
	return v
}

@[inline]
fn (mut q PendingJobQueue) push_idx(pool_idx i32, is_lib bool, is_heavy bool) {
	idx := q.len
	if (idx & q_chunk_mask) == 0 && (idx >> q_chunk_shift) >= q.chunks.len {
		q.chunks << []u32{len: q_chunk_size}
	}
	q.chunks[idx >> q_chunk_shift][idx & q_chunk_mask] = encode_q_item(pool_idx, is_lib,
		is_heavy)
	q.len++
}

@[inline]
fn (q &PendingJobQueue) at(idx int) u32 {
	return q.chunks[idx >> q_chunk_shift][idx & q_chunk_mask]
}

@[inline]
fn (mut q PendingJobQueue) set_at(idx int, v u32) {
	q.chunks[idx >> q_chunk_shift][idx & q_chunk_mask] = v
}

fn (mut q PendingJobQueue) free() {
	for mut ch in q.chunks {
		unsafe {
			ch.free()
		}
	}
	unsafe {
		q.chunks.free()
	}
	q.len = 0
	q.head = 0
}

struct DfsCollectState {
mut:
	visited_pool        []bool
	pkg_to_canon        map[string]string
	redirects           [][2]string
	lib_pool_idxs       []int
	usr_pool_idxs       []int
	record_pre_order    bool
	pre_order_pool_idxs []int
	missing_roots       []PendingFileJob
	unreadable_errors   []PendingFileJob
	missing_seen        map[string]bool
}

fn default_lib_file_priority(file_name string, lib_dir_canon string, case_sensitive bool) int {
	base := fs.get_base_file_name(file_name).to_lower()
	if base == 'lib.d.ts' || base == 'lib.es6.d.ts' {
		return 0
	}
	_ = lib_dir_canon
	_ = case_sensitive
	for idx, entry in tsmod.lib_map_entries {
		if entry[1] == base {
			return idx + 1
		}
	}
	return tsmod.lib_map_entries.len + 2
}

fn collect_dfs_job(job PendingFileJob, mut parsed_pool ParsedResultPool, canon_to_pool_idx &UnmanagedStrI32Map, lib_dir_canon string, dedup_pkgs bool, owns_atoms bool, mut st DfsCollectState) {
	p_idx := if job.pool_idx >= 0 {
		int(job.pool_idx)
	} else {
		int(canon_to_pool_idx.get_or(job.canon_path, -2))
	}
	if p_idx < 0 || p_idx >= parsed_pool.len {
		return
	}
	if st.visited_pool[p_idx] {
		return
	}
	collect_dfs_job_idx(p_idx, job, mut parsed_pool, canon_to_pool_idx, lib_dir_canon,
		dedup_pkgs, owns_atoms, mut st)
}

fn collect_dfs_job_idx(p_idx int, job PendingFileJob, mut parsed_pool ParsedResultPool, canon_to_pool_idx &UnmanagedStrI32Map, lib_dir_canon string, dedup_pkgs bool, owns_atoms bool, mut st DfsCollectState) {
	mut r := parsed_pool.slot_ptr(p_idx)
	if r.unreadable {
		if r.read_error && job.canon_path !in st.missing_seen {
			st.missing_seen[job.canon_path] = true
			st.unreadable_errors << job
		}
		return
	}
	if r.missing {
		if job.is_root && job.canon_path !in st.missing_seen {
			st.missing_seen[job.canon_path] = true
			st.missing_roots << job
		}
		return
	}
	if !r.ok || isnil(r.sf) {
		return
	}
	if st.visited_pool[p_idx] {
		return
	}
	st.visited_pool[p_idx] = true
	eff_pkg := if job.package_id_key != '' { job.package_id_key } else { r.job.package_id_key }
	if dedup_pkgs && eff_pkg != '' {
		if existing_canon := st.pkg_to_canon[eff_pkg] {
			st.redirects << [job.canon_path, existing_canon]!
			if owns_atoms {
				if !isnil(r.bf) {
					mut bf_dup := r.bf
					bf_dup.free()
				}
				mut sf_dup := r.sf
				sf_dup.free()
			}
			r.ok = false
			return
		}
		st.pkg_to_canon[eff_pkg] = job.canon_path
	}
	if st.record_pre_order {
		st.pre_order_pool_idxs << p_idx
	}
	for mut rr in r.next_refs {
		mut dst_idx := int(rr.dst_pool_idx)
		if dst_idx < 0 {
			dst_idx = int(canon_to_pool_idx.get_or(rr.job.canon_path, -2))
			if dst_idx >= 0 {
				rr.dst_pool_idx = i32(dst_idx)
			}
		}
		if dst_idx >= 0 && dst_idx < parsed_pool.len && !st.visited_pool[dst_idx] {
			collect_dfs_job_idx(dst_idx, rr.job, mut parsed_pool, canon_to_pool_idx,
				lib_dir_canon, dedup_pkgs, owns_atoms, mut st)
		}
	}
	is_lib_entry := r.job.is_lib
		|| (lib_dir_canon != '' && r.job.canon_path.starts_with(lib_dir_canon))
		|| r.sf.file_name.contains('__kestrel_builtin_lib__')
	if is_lib_entry {
		st.lib_pool_idxs << p_idx
	} else {
		st.usr_pool_idxs << p_idx
	}
}

fn is_side_effect_import_spec(sf &ast.SourceFileData, imp_node mem.NodeId) bool {
	if sf.kind(imp_node) == .import_declaration {
		return sf.tree.get_node_field_row(imp_node, &ast.slot_import_clause) == mem.nil_node_id
	}
	p_node := sf.tree.parent(imp_node)
	return p_node != mem.nil_node_id && sf.kind(p_node) == .import_declaration
		&& sf.tree.get_node_field_row(p_node, &ast.slot_import_clause) == mem.nil_node_id
}

fn extract_import_specifier_and_node(sf &ast.SourceFileData, imp_node mem.NodeId) (string, mem.NodeId) {
	k := sf.kind(imp_node)
	if k == .string_literal || k == .no_substitution_template_literal {
		return sf.tree.literal_text(imp_node), imp_node
	}
	ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
	if ms != mem.nil_node_id {
		return sf.tree.literal_text(ms), ms
	}
	if k == .import_equals_declaration {
		mref := sf.tree.get_node_field_row(imp_node, &ast.slot_module_reference)
		if sf.kind(mref) == .external_module_reference {
			expr := sf.tree.expression_of(mref)
			if expr != mem.nil_node_id {
				return sf.tree.literal_text(expr), expr
			}
		}
	}
	return '', mem.nil_node_id
}

@[noinline]
fn is_js_require_call_arg(sf &ast.SourceFileData, arg_node mem.NodeId) bool {
	if !sf.is_js() {
		return false
	}
	k := sf.kind(arg_node)
	if k != .string_literal && k != .no_substitution_template_literal {
		return false
	}
	mut i := int(sf.tree.pos(arg_node)) - 1
	for i >= 0 && (sf.text[i] == ` ` || sf.text[i] == `\t` || sf.text[i] == `\r`
		|| sf.text[i] == `\n`) {
		i--
	}
	if i < 0 || sf.text[i] != `(` {
		return false
	}
	i--
	for i >= 0 && (sf.text[i] == ` ` || sf.text[i] == `\t` || sf.text[i] == `\r`
		|| sf.text[i] == `\n`) {
		i--
	}
	if i < 6 {
		return false
	}
	unsafe {
		return sf.text[i - 6] == `r` && sf.text[i - 5] == `e` && sf.text[i - 4] == `q`
			&& sf.text[i - 3] == `u` && sf.text[i - 2] == `i` && sf.text[i - 1] == `r`
			&& sf.text[i] == `e`
	}
}

struct ProgramWorkerPool {
	workers         int
	fsys            fs.VFS
	atoms           &mem.AtomTable         = unsafe { nil }
	opts            &tsmod.CompilerOptions = unsafe { nil }
	target          int
	lib_cache       &LibSnapshotStore     = unsafe { nil }
	file_cache      &ProgramFileCache     = unsafe { nil }
	resolver        &tsmod.ModuleResolver = unsafe { nil }
	res_mode_cache  &DirResModeCache      = unsafe { nil }
	lib_dir         string
	case_sensitive  bool
	allow_js        bool
	compute_hash    bool
	explain_files   bool
	is_os_fs        bool
	drop_no_check   bool
	release_ts_text bool
	timing_mode     u8
	init_pool_len   int
	cancel          &mem.CancelToken = unsafe { nil }
mut:
	work_state       u64
	queue_mu         sync.Mutex
	wake_sem         &sync.Semaphore = unsafe { nil }
	queue            PendingJobQueue
	in_flight        int
	idle_waiters     int
	bfs_done         bool
	seen_pool        UnmanagedStrI32Map
	initial_seen     UnmanagedStrI32Map
	parsed_pool      ParsedResultPool
	threads          []thread
	single_res_cache WorkerModResCache
}

@[inline]
fn (mut p ProgramWorkerPool) publish_work_state() {
	avail := p.queue.len - p.queue.head
	val := u64(if avail > 0 { avail } else { 0 }) | if p.bfs_done {
		u64(1) << 63
	} else {
		u64(0)
	}
	stdatomic.store_u64(&p.work_state, val)
}

fn new_program_worker_pool(workers int, fsys fs.VFS, atoms &mem.AtomTable, opts &tsmod.CompilerOptions, target int, lib_cache &LibSnapshotStore, file_cache &ProgramFileCache, resolver &tsmod.ModuleResolver, res_mode_cache &DirResModeCache, lib_dir string, case_sensitive bool, allow_js bool, compute_hash bool, explain_files bool, is_os_fs bool, drop_no_check bool, release_ts_text bool, timing_mode u8, cancel &mem.CancelToken, initial_queue []PendingFileJob, seen_pool UnmanagedStrI32Map, parsed_pool ParsedResultPool) &ProgramWorkerPool {
	mut queue := new_pending_job_queue(initial_queue.len + 1024)
	// Start heavy lib.dom*/lib.webworker* jobs first in the worker queue so they overlap
	// with root files cleanly without changing deterministic `initial_queue` DFS order.
	for j in initial_queue {
		if j.is_lib && (j.lib_base.starts_with('lib.dom') || j.lib_base.starts_with('lib.webworker')) {
			queue.push_idx(j.pool_idx, true, true)
		}
	}
	for j in initial_queue {
		if j.is_lib && !(j.lib_base.starts_with('lib.dom') || j.lib_base.starts_with('lib.webworker')) {
			queue.push_idx(j.pool_idx, true, false)
		}
	}
	for j in initial_queue {
		if !j.is_lib {
			queue.push_idx(j.pool_idx, false, false)
		}
	}
	mut pool := &ProgramWorkerPool{
		workers:         workers
		fsys:            fsys
		atoms:           unsafe { atoms }
		opts:            unsafe { opts }
		target:          target
		lib_cache:       unsafe { lib_cache }
		file_cache:      unsafe { file_cache }
		resolver:        unsafe { resolver }
		res_mode_cache:  unsafe { res_mode_cache }
		lib_dir:         lib_dir
		case_sensitive:  case_sensitive
		allow_js:        allow_js
		compute_hash:    compute_hash
		explain_files:   explain_files
		is_os_fs:        is_os_fs
		drop_no_check:   drop_no_check
		release_ts_text: release_ts_text
		timing_mode:     timing_mode
		init_pool_len:   parsed_pool.len
		cancel:          unsafe { cancel }
		work_state:      u64(queue.len)
		wake_sem:        sync.new_semaphore()
		queue:           queue
		seen_pool:       seen_pool
		initial_seen:    if workers > 1 && initial_queue.len >= 64 {
			seen_pool.clone_unmanaged()
		} else {
			UnmanagedStrI32Map{}
		}
		parsed_pool:     parsed_pool
	}
	return pool
}

@[direct_array_access]
fn (mut p ProgramWorkerPool) drain_bfs_queue(mut local_res WorkerModResCache) {
	if p.init_pool_len > 512 {
		local_res.reserve_init(2048)
	}
	mut slot_ptrs := unsafe { [8]&ParsedFileJobResult{} }
	mut push_refs := []u32{cap: 512}
	mut lib_push_refs := []u32{cap: 128}
	mut overflow_jobs := []PendingFileJob{}
	mut local_seen := UnmanagedPtrStrU8Set{}
	local_seen.rehash(if p.init_pool_len > 512 { 1024 } else { 256 })
	mut worker_nc := scanner.acquire_name_cache(p.atoms)
	read_scratch := unsafe { &u8(mem.alloc_noscan_raw(262145)) }
	klib_scratch_raw := unsafe {
		array{
			data:         read_scratch
			len:          0
			cap:          262144
			element_size: 1
			flags:        .nofree
		}
	}
	mut klib_scratch := *unsafe { &[]u8(&klib_scratch_raw) }
	mut dyn_remap_buf := []mem.AtomId{}
	defer {
		local_seen.clear()
		scanner.release_name_cache(mut worker_nc, p.atoms)
		unsafe {
			if klib_scratch.cap > 0 && klib_scratch.data != read_scratch {
				$if !gcboehm ? {
					mem.free_unmanaged_array(mut klib_scratch)
				} $else {
					klib_scratch.free()
				}
			}
			if !isnil(read_scratch) {
				mem.free_noscan(read_scratch)
			}
			push_refs.free()
			lib_push_refs.free()
			if overflow_jobs.cap > 0 {
				overflow_jobs.free()
			}
		}
		if dyn_remap_buf.cap > 0 {
			mem.free_unmanaged_array(mut dyn_remap_buf)
		}
	}
	for {
		if !isnil(p.cancel) && p.cancel.is_cancelled() {
			p.queue_mu.lock()
			p.bfs_done = true
			p.publish_work_state()
			w := p.idle_waiters
			p.idle_waiters = 0
			p.queue_mu.unlock()
			for _ in 0 .. w {
				p.wake_sem.post()
			}
			break
		}

		mut bcount := 0
		mut should_wait := false
		mut can_spin := false
		p.queue_mu.lock()
		if p.bfs_done {
			p.queue_mu.unlock()
			break
		}
		avail := p.queue.len - p.queue.head
		if avail > 0 {
			head_item := p.queue.at(p.queue.head)
			batch := if (head_item & q_flag_is_lib) != 0 {
				if (head_item & q_flag_heavy_lib) != 0 {
					1
				} else if avail > 32 {
					8
				} else if avail > 12 {
					4
				} else if avail > 4 {
					2
				} else {
					1
				}
			} else if avail > 256 {
				8
			} else if avail > 64 {
				4
			} else if avail > 16 {
				2
			} else {
				1
			}
			end := if p.queue.head + batch < p.queue.len {
				p.queue.head + batch
			} else {
				p.queue.len
			}
			for idx in p.queue.head .. end {
				q_item := p.queue.at(idx)
				slot_ptrs[bcount] = p.parsed_pool.slot_ptr(int(q_item & q_pool_idx_mask))
				bcount++
			}
			p.queue.head = end
			p.in_flight += bcount
			p.publish_work_state()
		} else if p.in_flight == 0 {
			p.bfs_done = true
			p.publish_work_state()
			w := p.idle_waiters
			p.idle_waiters = 0
			p.queue_mu.unlock()
			for _ in 0 .. w {
				p.wake_sem.post()
			}
			break
		} else {
			p.publish_work_state()
			can_spin = true
		}
		p.queue_mu.unlock()

		if can_spin {
			mut woke_early := false
			for _ in 0 .. 512 {
				if stdatomic.load_u64(&p.work_state) != 0 {
					woke_early = true
					break
				}
			}
			if woke_early {
				continue
			}
			p.queue_mu.lock()
			if p.bfs_done {
				p.queue_mu.unlock()
				break
			}
			if p.queue.len - p.queue.head > 0 {
				p.queue_mu.unlock()
				continue
			}
			if p.in_flight == 0 {
				p.bfs_done = true
				p.publish_work_state()
				w := p.idle_waiters
				p.idle_waiters = 0
				p.queue_mu.unlock()
				for _ in 0 .. w {
					p.wake_sem.post()
				}
				break
			}
			p.idle_waiters++
			should_wait = true
			p.queue_mu.unlock()
		}

		if should_wait {
			p.wake_sem.wait()
			continue
		}

		push_refs.clear()
		lib_push_refs.clear()
		overflow_jobs.clear()
		for i in 0 .. bcount {
			mut r := slot_ptrs[i]
			process_single_file_job(p.fsys, p.atoms, p.opts, p.target, p.lib_cache,
				p.file_cache, p.resolver, p.res_mode_cache, mut local_res, mut worker_nc,
				mut klib_scratch, mut dyn_remap_buf, read_scratch, 262144, p.lib_dir,
				p.case_sensitive, p.allow_js, p.compute_hash, p.explain_files, p.is_os_fs,
				p.drop_no_check, p.release_ts_text, p.timing_mode, p.cancel, mut r)
			if r.ok {
				has_init_seen := p.initial_seen.slots.len > 0
				nrefs := r.next_refs.len
				if nrefs < 65536 {
					hi := u32(i) << 16
					if r.job.is_lib {
						for j in 0 .. nrefs {
							mut rr := unsafe { &(&ResolvedRefJob(r.next_refs.data))[j] }
							if has_init_seen {
								init_idx := p.initial_seen.get_or(rr.job.canon_path,
									-1)
								if init_idx >= 0 {
									rr.dst_pool_idx = init_idx
									continue
								}
							}
							if local_seen.insert_if_absent(rr.job.canon_path) {
								lib_push_refs << (hi | u32(j))
							}
						}
					} else {
						for j in 0 .. nrefs {
							mut rr := unsafe { &(&ResolvedRefJob(r.next_refs.data))[j] }
							if has_init_seen {
								init_idx := p.initial_seen.get_or(rr.job.canon_path,
									-1)
								if init_idx >= 0 {
									rr.dst_pool_idx = init_idx
									continue
								}
							}
							if local_seen.insert_if_absent(rr.job.canon_path) {
								push_refs << (hi | u32(j))
							}
						}
					}
				} else {
					for j in 0 .. nrefs {
						mut rr := unsafe { &(&ResolvedRefJob(r.next_refs.data))[j] }
						if has_init_seen {
							init_idx := p.initial_seen.get_or(rr.job.canon_path, -1)
							if init_idx >= 0 {
								rr.dst_pool_idx = init_idx
								continue
							}
						}
						if local_seen.insert_if_absent(rr.job.canon_path) {
							overflow_jobs << rr.job
						}
					}
				}
			}
		}

		p.queue_mu.lock()
		if lib_push_refs.len > 0 {
			push_start := p.queue.len
			for pk in lib_push_refs {
				bi := int(pk >> 16)
				rj := int(pk & 0xffff)
				mut rref := unsafe { &(&ResolvedRefJob(slot_ptrs[bi].next_refs.data))[rj] }
				lj := &rref.job
				cand_idx := i32(p.parsed_pool.len)
				if p.seen_pool.insert_if_absent(lj.canon_path, cand_idx) {
					next_idx := p.parsed_pool.alloc_slot()
					if next_idx != cand_idx {
						p.seen_pool.set(lj.canon_path, next_idx)
					}
					rref.dst_pool_idx = next_idx
					mut next_slot := p.parsed_pool.slot_ptr(int(next_idx))
					next_slot.job = *lj
					next_slot.job.pool_idx = next_idx
					is_heavy := lj.lib_base.starts_with('lib.dom')
						|| lj.lib_base.starts_with('lib.webworker')
					p.queue.push_idx(next_idx, lj.is_lib, is_heavy)
				} else {
					rref.dst_pool_idx = p.seen_pool.get_or(lj.canon_path, -1)
				}
			}
			// Schedule lib.dom*.d.ts immediately at front of unclaimed queue so it never stalls the tail
			if p.queue.len - push_start > 4 {
				mut q_front := p.queue.head
				for qi in push_start .. p.queue.len {
					qi_val := p.queue.at(qi)
					if (qi_val & q_flag_heavy_lib) != 0 && q_front < p.queue.len {
						if qi != q_front {
							qf_val := p.queue.at(q_front)
							p.queue.set_at(q_front, qi_val)
							p.queue.set_at(qi, qf_val)
						}
						q_front++
					}
				}
			}
		}
		for pk in push_refs {
			bi := int(pk >> 16)
			rj := int(pk & 0xffff)
			mut rref := unsafe { &(&ResolvedRefJob(slot_ptrs[bi].next_refs.data))[rj] }
			nj := &rref.job
			cand_idx := i32(p.parsed_pool.len)
			if p.seen_pool.insert_if_absent(nj.canon_path, cand_idx) {
				next_idx := p.parsed_pool.alloc_slot()
				if next_idx != cand_idx {
					p.seen_pool.set(nj.canon_path, next_idx)
				}
				rref.dst_pool_idx = next_idx
				mut next_slot := p.parsed_pool.slot_ptr(int(next_idx))
				next_slot.job = *nj
				next_slot.job.pool_idx = next_idx
				is_heavy := nj.is_lib
					&& (nj.lib_base.starts_with('lib.dom') || nj.lib_base.starts_with('lib.webworker'))
				p.queue.push_idx(next_idx, nj.is_lib, is_heavy)
			} else {
				rref.dst_pool_idx = p.seen_pool.get_or(nj.canon_path, -1)
			}
		}
		for oj in overflow_jobs {
			cand_idx := i32(p.parsed_pool.len)
			if p.seen_pool.insert_if_absent(oj.canon_path, cand_idx) {
				next_idx := p.parsed_pool.alloc_slot()
				mut next_slot := p.parsed_pool.slot_ptr(int(next_idx))
				next_slot.job = oj
				next_slot.job.pool_idx = next_idx
				is_heavy := oj.is_lib
					&& (oj.lib_base.starts_with('lib.dom') || oj.lib_base.starts_with('lib.webworker'))
				p.queue.push_idx(next_idx, oj.is_lib, is_heavy)
			}
		}
		p.in_flight -= bcount
		new_avail := p.queue.len - p.queue.head
		mut to_wake := 0
		if new_avail > 0 && p.idle_waiters > 0 {
			if new_avail <= 1 {
				to_wake = 0
			} else {
				needed := if new_avail <= 4 {
					new_avail - 1
				} else if new_avail <= 16 {
					(new_avail >> 2)
				} else {
					(new_avail + 3) >> 2
				}
				to_wake = if needed < p.idle_waiters { needed } else { p.idle_waiters }
				p.idle_waiters -= to_wake
			}
		} else if new_avail == 0 && p.in_flight == 0 {
			p.bfs_done = true
			to_wake = p.idle_waiters
			p.idle_waiters = 0
		}
		p.publish_work_state()
		p.queue_mu.unlock()
		for _ in 0 .. to_wake {
			p.wake_sem.post()
		}
	}
}

fn (mut p ProgramWorkerPool) run() {
	if p.workers > 1 && p.queue.len > 1 {
		extra := p.workers - 1
		p.threads = []thread{cap: extra}
		for _ in 0 .. extra {
			p.threads << spawn fn (mut pool ProgramWorkerPool) {
				mut local_res := WorkerModResCache{}
				pool.drain_bfs_queue(mut local_res)
				local_res.free()
			}(mut p)
		}
	}
	p.drain_bfs_queue(mut p.single_res_cache)
	for th in p.threads {
		th.wait()
	}
	p.threads.clear()
}

fn (mut p ProgramWorkerPool) close() {
	for th in p.threads {
		th.wait()
	}
	unsafe {
		p.threads.free()
	}
	if !isnil(p.wake_sem) {
		p.wake_sem.destroy()
	}
	p.queue.free()
	p.initial_seen.clear()
	p.single_res_cache.free()
}

fn extract_jsx_pragma_value(text string, tag string) string {
	idx := text.index(tag) or { return '' }
	mut p := idx + tag.len
	for p < text.len && (text[p] == ` ` || text[p] == `\t`) {
		p++
	}
	mut e := p
	for e < text.len && text[e] != ` ` && text[e] != `\t` && text[e] != `\r`
		&& text[e] != `\n` && text[e] != `*` {
		e++
	}
	if e > p {
		return text[p..e].trim_space()
	}
	return ''
}

@[direct_array_access; inline]
fn fast_script_kind_from_file_name(file_name string) ast.ScriptKind {
	n := file_name.len
	if n >= 3 {
		c1 := file_name[n - 1]
		c2 := file_name[n - 2]
		c3 := file_name[n - 3]
		if c3 == `.` && c2 == `t` && c1 == `s` {
			return .ts
		}
		if c3 == `.` && c2 == `j` && c1 == `s` {
			return .js
		}
		if n >= 4 {
			c4 := file_name[n - 4]
			if c4 == `.` {
				if c3 == `t` && c2 == `s` && c1 == `x` {
					return .tsx
				}
				if c3 == `j` && c2 == `s` && c1 == `x` {
					return .jsx
				}
				if (c3 == `m` || c3 == `c`) && c2 == `t` && c1 == `s` {
					return .ts
				}
				if (c3 == `m` || c3 == `c`) && c2 == `j` && c1 == `s` {
					return .js
				}
			}
			if n >= 5 && file_name[n - 5] == `.` && c4 == `j` && c3 == `s` && c2 == `o`
				&& c1 == `n` {
				return .json
			}
		}
	}
	return ast.script_kind_from_file_name(file_name)
}

@[noinline]
fn get_jsx_runtime_specifier(sf &ast.SourceFileData, opts &tsmod.CompilerOptions) string {
	if sf.is_declaration_file {
		return ''
	}
	sk := fast_script_kind_from_file_name(sf.file_name)
	if sk != .tsx && sk != .jsx && sk != .js {
		return ''
	}
	mut rt_mode := ''
	mut imp_src := ''
	for p in sf.pragmas {
		if p.name == 'jsxruntime' && p.args.len > 0 {
			rt_mode = p.args[0].value
		} else if p.name == 'jsximportsource' && p.args.len > 0 {
			imp_src = p.args[0].value
		}
	}
	if sf.text.contains('@jsx') {
		if sf.text.contains('@jsxRuntime') {
			last := sf.text.last_index('@jsxRuntime') or { -1 }
			if last >= 0 {
				val := extract_jsx_pragma_value(sf.text[last..], '@jsxRuntime')
				if val != '' {
					rt_mode = val
				}
			}
		}
		if sf.text.contains('@jsxImportSource') {
			last := sf.text.last_index('@jsxImportSource') or { -1 }
			if last >= 0 {
				val := extract_jsx_pragma_value(sf.text[last..], '@jsxImportSource')
				if val != '' {
					imp_src = val
				}
			}
		}
	}
	if rt_mode == 'classic' {
		return ''
	}
	if opts.jsx != .react_jsx && opts.jsx != .react_jsxdev && opts.jsx_import_source == ''
		&& imp_src == '' && rt_mode != 'automatic' {
		return ''
	}
	base := if imp_src != '' {
		imp_src
	} else if opts.jsx_import_source != '' {
		opts.jsx_import_source
	} else {
		'react'
	}
	suffix := if opts.jsx == .react_jsxdev { 'jsx-dev-runtime' } else { 'jsx-runtime' }
	return '${base}/${suffix}'
}

fn compute_ref_attr_span(sf &ast.SourceFileData, tref ast.FileReference, attr string) (i32, i32) {
	start := int(tref.range.pos)
	end := int(tref.range.end)
	if start >= 0 && end <= sf.text.len && start < end {
		slice := sf.text[start..end]
		if idx := slice.index(attr) {
			mut i := idx + attr.len
			for i < slice.len && (slice[i] == ` ` || slice[i] == `\t`) {
				i++
			}
			if i < slice.len && slice[i] == `=` {
				i++
				for i < slice.len && (slice[i] == ` ` || slice[i] == `\t`) {
					i++
				}
				if i < slice.len && (slice[i] == `"` || slice[i] == `'`) {
					q := slice[i]
					vstart := i + 1
					vend_rel := slice[vstart..].index_u8(q)
					if vend_rel >= 0 {
						return i32(start + vstart), i32(vend_rel)
					}
				}
			}
		}
	}
	return tref.range.pos, tref.range.end - tref.range.pos
}

@[inline]
fn should_elide_or_skip_resolved_module(is_from_nm bool, resolved_extra_ext bool, target_abs string, opts &tsmod.CompilerOptions, job_depth int, allow_js bool) (bool, int) {
	next_depth := if is_from_nm { job_depth + 1 } else { job_depth }
	resolve_json := opts.resolve_json_module.is_true()
	is_js := !resolved_extra_ext && !fs.has_ts_file_extension(target_abs)
		&& !(resolve_json && fs.has_json_file_extension(target_abs))
	is_js_from_nm := is_from_nm && is_js && target_abs.contains('/node_modules/')
	max_depth := opts.max_node_module_js_depth or { 0 }
	if is_js_from_nm && next_depth > max_depth {
		return true, next_depth
	}
	if is_js && !allow_js {
		return true, next_depth
	}
	return false, next_depth
}

@[inline]
fn push_next_ref(mut res ParsedFileJobResult, cap_hint int, item ResolvedRefJob) {
	if res.next_refs.cap == 0 && cap_hint > 0 {
		res.next_refs = []ResolvedRefJob{cap: cap_hint}
	}
	res.next_refs << item
}

@[noinline]
fn format_import_reason(explain_files bool, kind string, mod_spec string, file_name string) string {
	if !explain_files {
		return ''
	}
	return "${kind} '${mod_spec}' from file '${file_name}'"
}

@[noinline]
fn emit_side_effect_elided(sf &ast.SourceFileData, spec_node mem.NodeId, mut res ParsedFileJobResult) {
	sp_rng := binder.get_error_range_for_node(sf, spec_node)
	res.missing_refs << MissingRefDiagInfo{
		pos:  sp_rng.pos
		code: 0
	}
}

@[noinline]
fn emit_cached_import_res_diag(sf &ast.SourceFileData, spec_node mem.NodeId, opts &tsmod.CompilerOptions, resolved &tsmod.ResolvedModule, mod_spec string, target_abs string, case_sensitive bool, mut res ParsedFileJobResult) bool {
	if res_code := tsmod.get_resolution_diagnostic_code(opts, resolved, sf.is_declaration_file) {
		if res_code == 6263 || res_code == 7042 {
			sp_rng := binder.get_error_range_for_node(sf, spec_node)
			res.missing_refs << MissingRefDiagInfo{
				pos:   sp_rng.pos
				len:   sp_rng.end - sp_rng.pos
				path:  mod_spec
				path2: target_abs
				code:  res_code
			}
			if target_abs != '' {
				t_canon := if case_sensitive {
					target_abs
				} else {
					fs.get_canonical_file_name(target_abs, false)
				}
				res.diag_dep_canons << t_canon
			}
			return true
		}
	}
	return false
}

@[noinline]
fn resolve_and_cache_import_miss(eff_res &tsmod.ModuleResolver, mut local_res WorkerModResCache, opts &tsmod.CompilerOptions, sf &ast.SourceFileData, file_dir string, mod_spec string, imp_mode tsmod.ResolutionMode, res_h u64, case_sensitive bool) int {
	mut mres := unsafe { eff_res }
	if mres.resolve_module_name_into(mod_spec, sf.file_name, imp_mode, none, mut local_res.scratch_resolved) {
		resolved_m := &local_res.scratch_resolved
		t_abs := if needs_path_norm(resolved_m.resolved_file_name) {
			fs.normalize_path(resolved_m.resolved_file_name)
		} else {
			resolved_m.resolved_file_name
		}
		t_canon := if case_sensitive {
			t_abs
		} else {
			fs.get_canonical_file_name(t_abs, case_sensitive)
		}
		pkg_k := if resolved_m.package_id.name.len > 0 {
			resolved_m.package_id.str()
		} else {
			''
		}
		ext := resolved_m.extension
		check_diag := !resolved_m.resolved_using_extra_ext && ext != fs.ext_ts && ext != fs.ext_dts
			&& ext != fs.ext_mts && ext != fs.ext_dmts && ext != fs.ext_cts && ext != fs.ext_dcts
		resolve_json := opts.resolve_json_module.is_true()
		is_js := !resolved_m.resolved_using_extra_ext && !fs.has_ts_file_extension(t_abs)
			&& !(resolve_json && fs.has_json_file_extension(t_abs))
		is_js_from_nm := resolved_m.is_external_library_import && is_js
			&& t_abs.contains('/node_modules/')
		mut flags := wmr_flag_resolved
		mut d_idx := i32(-1)
		if resolved_m.is_external_library_import {
			flags |= wmr_flag_external
		}
		if check_diag {
			flags |= wmr_flag_check_diag
			d_idx = i32(local_res.diag_resolved.len)
			local_res.diag_resolved << *resolved_m
			local_res.scratch_resolved = tsmod.ResolvedModule{}
		}
		if is_js {
			flags |= wmr_flag_is_js
		}
		if is_js_from_nm {
			flags |= wmr_flag_is_js_nm
		}
		return local_res.put_hashed_fields(file_dir, mod_spec, u8(imp_mode), res_h,
			t_abs, t_canon, pkg_k, d_idx, flags)
	}
	return local_res.put_hashed_fields(file_dir, mod_spec, u8(imp_mode), res_h, '', '',
		'', -1, 0)
}

@[noinline]
fn find_first_imported_helper_node(sf &ast.SourceFileData, opts &tsmod.CompilerOptions) mem.NodeId {
	target := int(opts.get_emit_script_target())
	stmts := sf.statement_nodes()
	if stmts.len == 0 {
		return mem.nil_node_id
	}
	mut stack := []mem.NodeId{cap: stmts.len * 2}
	defer {
		unsafe {
			stack.free()
		}
	}
	for i := stmts.len - 1; i >= 0; i-- {
		if stmts[i] != mem.nil_node_id {
			stack << stmts[i]
		}
	}
	mut child_buf := []mem.NodeId{cap: 16}
	defer {
		unsafe {
			child_buf.free()
		}
	}
	for stack.len > 0 {
		node := stack.pop()
		if node == mem.nil_node_id {
			continue
		}
		if (sf.tree.flags(node) & ast.nf_ambient) != 0 {
			continue
		}
		k := sf.kind(node)
		if k in [.interface_declaration, .type_alias_declaration, .type_literal, .type_reference,
			.mapped_type, .conditional_type, .function_type, .constructor_type] {
			continue
		}
		mod_list := sf.tree.get_list_field_row(node, &ast.slot_modifiers)
		mflags := if mod_list != mem.nil_node_list_id && mod_list > mem.empty_node_list_id {
			sf.tree.list_modifier_flags(mod_list)
		} else {
			u32(0)
		}
		if (mflags & ast.mf_ambient) != 0 {
			continue
		}
		if k == .decorator {
			return node
		}
		if k == .private_identifier && target < int(tsmod.ScriptTarget.es2022) {
			return node
		}
		if k == .spread_assignment && target < int(tsmod.ScriptTarget.es2018) {
			return node
		}
		if k == .variable_declaration_list && (sf.tree.flags(node) & ast.nf_using) != 0
			&& target < int(tsmod.ScriptTarget.esnext) {
			return node
		}
		if k == .for_of_statement
			&& sf.tree.get_node_field_row(node, &ast.slot_await_modifier) != mem.nil_node_id
			&& target < int(tsmod.ScriptTarget.es2018) {
			return node
		}
		if k in [.class_declaration, .class_expression] && target < int(tsmod.ScriptTarget.es2015) {
			hlist := sf.tree.get_list_field_row(node, &ast.slot_heritage_clauses)
			if hlist != mem.nil_node_list_id && hlist > mem.empty_node_list_id {
				for hc in sf.tree.list_slice(hlist) {
					if sf.tree.kind(hc) == .heritage_clause
						&& unsafe { ast.SyntaxKind(u16(sf.tree.get_field_row(hc, &ast.slot_token))) } == .extends_keyword {
						return node
					}
				}
			}
		}
		if k in [.function_declaration, .function_expression, .method_declaration, .arrow_function]
			&& (mflags & ast.mf_async) != 0 {
			is_gen := sf.tree.get_node_field_row(node, &ast.slot_asterisk_token) != mem.nil_node_id
			if (is_gen && target < int(tsmod.ScriptTarget.es2018))
				|| (!is_gen && target < int(tsmod.ScriptTarget.es2017)) {
				return node
			}
		}
		child_buf.clear()
		cls := sf.tree.class(node)
		mut walk := ast.class_walk[cls]
		mut slot_idx := 0
		for walk != 0 {
			code := u8(walk & 0xf)
			val := sf.tree.slot(node, slot_idx)
			if val != 0 {
				if code == ast.walk_node_list || code == ast.walk_modifier_list
					|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
					list_id := mem.NodeListId(val)
					if list_id > mem.empty_node_list_id {
						meta := sf.tree.list_meta(list_id)
						start := int(meta.start)
						end := start + int(meta.len)
						for li in start .. end {
							ch := sf.tree.list_nodes[li]
							if ch != mem.nil_node_id {
								child_buf << ch
							}
						}
					}
				} else if code != ast.walk_stop {
					ch := mem.NodeId(val)
					if ch != mem.nil_node_id {
						child_buf << ch
					}
				}
			}
			walk >>= 4
			slot_idx++
		}
		for ci := child_buf.len - 1; ci >= 0; ci-- {
			stack << child_buf[ci]
		}
	}
	return mem.nil_node_id
}

@[noinline]
fn populate_triple_slash_and_synthetic_refs(mut res ParsedFileJobResult, fsys fs.VFS, opts &tsmod.CompilerOptions, mut eff_res tsmod.ModuleResolver, res_mode tsmod.ResolutionMode, file_dir string, jsx_spec string, cap_refs int, lib_dir string, case_sensitive bool, allow_js bool, explain_files bool, trace_res bool) {
	sf := res.sf
	job := res.job
	// Triple-slash /// <reference path="..." />
	for ref in sf.referenced_files {
		if ref.file_name == '' {
			continue
		}
		target_abs := fast_join_clean_rel(file_dir, ref.file_name)
		target_canon := if case_sensitive {
			target_abs
		} else {
			fs.get_canonical_file_name(target_abs, case_sensitive)
		}
		if fsys.file_exists(target_abs) {
			push_next_ref(mut res, cap_refs, ResolvedRefJob{
				job:         PendingFileJob{
					file_name:  target_abs
					canon_path: target_canon
					is_lib:     job.is_lib
					lib_base:   if job.is_lib {
						fs.get_base_file_name(target_abs)
					} else {
						''
					}
					depth:      job.depth
					reason:     format_import_reason(explain_files, 'Referenced via',
						ref.file_name, sf.file_name)
				}
				is_file_dep: true
			})
		} else {
			dpos, dlen := compute_ref_attr_span(sf, ref, 'path')
			res.missing_refs << MissingRefDiagInfo{
				pos:  dpos
				len:  dlen
				path: target_abs
			}
		}
	}

	// Triple-slash /// <reference types="..." />
	for tref in sf.type_reference_directives {
		if tref.file_name == '' {
			continue
		}
		rmode := if tref.resolution_mode == .esm {
			tsmod.ResolutionMode.esnext
		} else if tref.resolution_mode == .commonjs {
			tsmod.ResolutionMode.commonjs
		} else {
			res_mode
		}
		resolved_t, t_traces := eff_res.resolve_type_reference_directive(tref.file_name, sf.file_name,
			rmode, none)
		if trace_res {
			for te in t_traces {
				res.traces << te.format()
			}
		}
		if resolved_t.is_resolved() {
			target_abs := if needs_path_norm(resolved_t.resolved_file_name) {
				fs.normalize_path(resolved_t.resolved_file_name)
			} else {
				resolved_t.resolved_file_name
			}
			target_canon := if case_sensitive {
				target_abs
			} else {
				fs.get_canonical_file_name(target_abs, case_sensitive)
			}
			t_depth := if resolved_t.is_external_library_import {
				job.depth + 1
			} else {
				job.depth
			}
			push_next_ref(mut res, cap_refs, ResolvedRefJob{
				job:         PendingFileJob{
					file_name:      target_abs
					canon_path:     target_canon
					depth:          t_depth
					package_id_key: if resolved_t.package_id.name != '' {
						resolved_t.package_id.str()
					} else {
						''
					}
					reason:         format_import_reason(explain_files, 'Type library referenced via',
						tref.file_name, sf.file_name)
				}
				is_file_dep: true
			})
		} else {
			dpos, dlen := compute_ref_attr_span(sf, tref, 'types')
			res.missing_refs << MissingRefDiagInfo{
				pos:  dpos
				len:  dlen
				path: tref.file_name
				code: 2688
			}
		}
	}

	// Triple-slash /// <reference lib="..." />
	if !opts.no_lib.is_true() && lib_dir != '' {
		for lref in sf.lib_directives {
			if lref.file_name == '' {
				continue
			}
			if mapped := tsmod.get_lib_file_name(lref.file_name) {
				mut target_abs := join_clean_child(lib_dir, mapped)
				mut is_rep := false
				if opts.lib_replacement.is_true() && mapped != 'lib.d.ts' {
					rpath, ok_rep := resolve_replaced_lib_file(mapped, opts, mut eff_res,
						eff_res.current_directory)
					if ok_rep {
						target_abs = rpath
						is_rep = true
					}
				}
				target_canon := if case_sensitive {
					target_abs
				} else {
					fs.get_canonical_file_name(target_abs, case_sensitive)
				}
				push_next_ref(mut res, cap_refs, ResolvedRefJob{
					job: PendingFileJob{
						file_name:       target_abs
						canon_path:      target_canon
						is_lib:          true
						is_replaced_lib: is_rep
						lib_base:        mapped
						depth:           job.depth
						reason:          format_import_reason(explain_files, 'Library referenced via',
							lref.file_name, sf.file_name)
					}
				})
			}
		}
	}

	// Synthetic tslib import when --importHelpers is enabled (matching TS7 fileloader.go)
	if opts.import_helpers.is_true() {
		is_js := fs.has_js_file_extension(sf.file_name)
		is_ext_mod := sf.external_module_indicator != mem.nil_node_id
		if is_js || (!sf.is_declaration_file && (opts.get_isolated_modules() || is_ext_mod)) {
			resolved_tslib, tslib_traces := eff_res.resolve_module_name('tslib', sf.file_name,
				res_mode, none)
			if trace_res {
				for te in tslib_traces {
					res.traces << te.format()
				}
			}
			if resolved_tslib.is_resolved() {
				target_abs := if needs_path_norm(resolved_tslib.resolved_file_name) {
					fs.normalize_path(resolved_tslib.resolved_file_name)
				} else {
					resolved_tslib.resolved_file_name
				}
				skip, next_depth := should_elide_or_skip_resolved_module(resolved_tslib.is_external_library_import,
					resolved_tslib.resolved_using_extra_ext, target_abs, opts, job.depth,
					allow_js)
				if !skip {
					target_canon := if case_sensitive {
						target_abs
					} else {
						fs.get_canonical_file_name(target_abs, case_sensitive)
					}
					push_next_ref(mut res, cap_refs, ResolvedRefJob{
						job:         PendingFileJob{
							file_name:      target_abs
							canon_path:     target_canon
							depth:          next_depth
							package_id_key: if resolved_tslib.package_id.name != '' {
								resolved_tslib.package_id.str()
							} else {
								''
							}
							reason:         format_import_reason(explain_files, 'Imported via',
								'tslib', sf.file_name)
						}
						is_file_dep: true
					})
				}
			} else if !sf.is_declaration_file && (opts.get_isolated_modules() || is_ext_mod) {
				helper_node := find_first_imported_helper_node(sf, opts)
				if helper_node != mem.nil_node_id {
					h_rng := binder.get_error_range_for_node(sf, helper_node)
					res.missing_refs << MissingRefDiagInfo{
						pos:  h_rng.pos
						len:  h_rng.end - h_rng.pos
						path: 'tslib'
						code: 2354
					}
				}
			}
		}
	}

	// Synthetic JSX runtime import (react/jsx-runtime, @emotion/react/jsx-runtime, etc.)
	if jsx_spec != '' {
		resolved_jsx, jsx_traces := eff_res.resolve_module_name(jsx_spec, sf.file_name,
			res_mode, none)
		if trace_res {
			for te in jsx_traces {
				res.traces << te.format()
			}
		}
		if resolved_jsx.is_resolved() {
			target_abs := if needs_path_norm(resolved_jsx.resolved_file_name) {
				fs.normalize_path(resolved_jsx.resolved_file_name)
			} else {
				resolved_jsx.resolved_file_name
			}
			skip, next_depth := should_elide_or_skip_resolved_module(resolved_jsx.is_external_library_import,
				resolved_jsx.resolved_using_extra_ext, target_abs, opts, job.depth,
				allow_js)
			if !skip {
				target_canon := if case_sensitive {
					target_abs
				} else {
					fs.get_canonical_file_name(target_abs, case_sensitive)
				}
				push_next_ref(mut res, cap_refs, ResolvedRefJob{
					job:         PendingFileJob{
						file_name:      target_abs
						canon_path:     target_canon
						depth:          next_depth
						package_id_key: if resolved_jsx.package_id.name != '' {
							resolved_jsx.package_id.str()
						} else {
							''
						}
						reason:         format_import_reason(explain_files, 'Imported via',
							jsx_spec, sf.file_name)
					}
					is_file_dep: true
				})
			}
		}
	}
}

@[noinline]
fn populate_imports_trace_cold(mut res ParsedFileJobResult, opts &tsmod.CompilerOptions, mut eff_res tsmod.ModuleResolver, res_mode tsmod.ResolutionMode, cap_refs int, case_sensitive bool, allow_js bool, explain_files bool, precompute_imp_spans bool) {
	sf := res.sf
	job := res.job
	for imp_node in sf.imports {
		mod_spec, spec_node := extract_import_specifier_and_node(sf, imp_node)
		if mod_spec == '' {
			continue
		}
		imp_mode := if sf.kind(imp_node) == .import_equals_declaration
			|| (sf.is_js() && is_js_require_call_arg(sf, imp_node)) {
			tsmod.ResolutionMode.commonjs
		} else {
			res_mode
		}
		resolved_m, m_traces := eff_res.resolve_module_name(mod_spec, sf.file_name, imp_mode,
			none)
		for te in m_traces {
			res.traces << te.format()
		}
		if resolved_m.is_resolved() {
			t_abs := if needs_path_norm(resolved_m.resolved_file_name) {
				fs.normalize_path(resolved_m.resolved_file_name)
			} else {
				resolved_m.resolved_file_name
			}
			if emit_cached_import_res_diag(sf, spec_node, opts, &resolved_m, mod_spec,
				t_abs, case_sensitive, mut res) {
				continue
			}
			skip, next_depth := should_elide_or_skip_resolved_module(resolved_m.is_external_library_import,
				resolved_m.resolved_using_extra_ext, t_abs, opts, job.depth, allow_js)
			if skip {
				if is_side_effect_import_spec(sf, imp_node) {
					emit_side_effect_elided(sf, spec_node, mut res)
				}
				continue
			}
			t_canon := if case_sensitive {
				t_abs
			} else {
				fs.get_canonical_file_name(t_abs, case_sensitive)
			}
			pkg_k := if resolved_m.package_id.name != '' {
				resolved_m.package_id.str()
			} else {
				''
			}
			mut imp_pos := i32(-1)
			mut imp_len := i32(0)
			if precompute_imp_spans && spec_node != mem.nil_node_id {
				sp_rng := binder.get_error_range_for_node(sf, spec_node)
				imp_pos = sp_rng.pos
				imp_len = sp_rng.end - sp_rng.pos
			}
			push_next_ref(mut res, cap_refs, ResolvedRefJob{
				job:       PendingFileJob{
					file_name:      t_abs
					canon_path:     t_canon
					depth:          next_depth
					package_id_key: pkg_k
					reason:         format_import_reason(explain_files, 'Imported via',
						mod_spec, sf.file_name)
				}
				is_import: true
				imp_node:  imp_node
				imp_pos:   imp_pos
				imp_len:   imp_len
			})
		}
	}
}

@[noinline]
fn populate_job_refs(mut res ParsedFileJobResult, fsys fs.VFS, opts &tsmod.CompilerOptions, resolver &tsmod.ModuleResolver, res_mode_cache &DirResModeCache, mut local_res WorkerModResCache, lib_dir string, case_sensitive bool, allow_js bool, explain_files bool, trace_timings bool) {
	if isnil(res.sf) {
		return
	}
	t0 := if trace_timings { time.sys_mono_now() } else { i64(0) }
	sf := res.sf
	job := res.job
	mut eff_res := unsafe { resolver }
	mut rmc := unsafe { res_mode_cache }
	trace_res := opts.trace_resolution.is_true()
	precompute_imp_spans := opts.composite.is_true() && opts.no_check.is_true()
		&& opts.no_emit.is_true()

	mut last_slash := -1
	mut has_bs := false
	for i := sf.file_name.len - 1; i >= 0; i-- {
		ch := sf.file_name[i]
		if ch == `/` {
			last_slash = i
			break
		}
		if ch == `\\` || ch == `:` {
			has_bs = true
			break
		}
	}
	mut file_dir := ''
	mut alloc_dir := false
	if !has_bs && last_slash >= 0 {
		dlen := if last_slash == 0 { 1 } else { last_slash }
		file_dir = unsafe {
			string{
				str:    sf.file_name.str
				len:    dlen
				is_lit: 1
			}
		}
	} else {
		file_dir = fs.get_directory_path(sf.file_name)
		alloc_dir = true
	}
	defer {
		if alloc_dir && file_dir.len > 0 && file_dir.is_lit == 0 {
			unsafe {
				file_dir.free()
			}
		}
	}

	mk := opts.get_emit_module_kind()
	mr := opts.get_module_resolution_kind()
	is_node_res := (int(mk) >= int(tsmod.ModuleKind.node16) && int(mk) <= int(tsmod.ModuleKind.nodenext))
		|| mr == .node16 || mr == .nodenext
	res_mode := if job.is_lib {
		tsmod.ResolutionMode.commonjs
	} else if has_esm_extension_fast(sf.file_name) {
		tsmod.ResolutionMode.esnext
	} else if has_cjs_extension_fast(sf.file_name) {
		tsmod.ResolutionMode.commonjs
	} else if !is_node_res {
		if mk.is_non_node_esm() || mk == .preserve {
			tsmod.ResolutionMode.esnext
		} else {
			tsmod.ResolutionMode.commonjs
		}
	} else {
		cached_local := local_res.get_dir_mode(file_dir)
		if cached_local != 0 {
			unsafe { tsmod.ResolutionMode(cached_local - 1) }
		} else {
			resolved, scope_dir := rmc.get_or_resolve_dir_with_scope(sf.file_name, file_dir,
				eff_res, mk, mr)
			if scope_dir != '' {
				local_res.set_dir_mode_chain(file_dir, scope_dir, resolved)
			} else {
				local_res.set_dir_mode(file_dir, resolved)
			}
			resolved
		}
	}
	if trace_timings {
		t_mode1 := time.sys_mono_now()
		res.mode_ns += u64(t_mode1 - t0)
	}
	res.implied_format = if has_esm_extension_fast(sf.file_name) {
		tsmod.ResolutionMode.esnext
	} else if has_cjs_extension_fast(sf.file_name) {
		tsmod.ResolutionMode.commonjs
	} else if mr == .node16 || mr == .nodenext {
		res_mode
	} else {
		tsmod.ResolutionMode.commonjs
	}

	if opts.no_resolve.is_true() {
		if trace_timings {
			res.resolve_ns += time.sys_mono_now() - t0
		}
		return
	}
	jsx_spec := if !sf.is_declaration_file { get_jsx_runtime_specifier(sf, opts) } else { '' }
	if sf.referenced_files.len == 0 && sf.type_reference_directives.len == 0
		&& sf.lib_directives.len == 0 && sf.imports.len == 0 && !opts.import_helpers.is_true()
		&& jsx_spec == '' {
		if trace_timings {
			res.resolve_ns += time.sys_mono_now() - t0
		}
		return
	}
	if _unlikely_(trace_res && !job.is_lib && file_dir != '' && mr != .node16 && mr != .nodenext) {
		_ = eff_res.get_package_scope_for_path(file_dir)
	}
	cap_refs := sf.imports.len + sf.referenced_files.len + sf.type_reference_directives.len +
		sf.lib_directives.len + (if jsx_spec != '' { 1 } else { 0 }) +
		(if opts.import_helpers.is_true() { 1 } else { 0 })

	if _unlikely_(sf.referenced_files.len > 0 || sf.type_reference_directives.len > 0
		|| sf.lib_directives.len > 0 || opts.import_helpers.is_true() || jsx_spec != '') {
		populate_triple_slash_and_synthetic_refs(mut res, fsys, opts, mut eff_res, res_mode,
			file_dir, jsx_spec, cap_refs, lib_dir, case_sensitive, allow_js, explain_files,
			trace_res)
	}

	// Module imports / exports / import=require / dynamic import() / import('...') type / CJS require()
	t_imp0 := if trace_timings { time.sys_mono_now() } else { i64(0) }
	if _unlikely_(trace_res) {
		populate_imports_trace_cold(mut res, opts, mut eff_res, res_mode, cap_refs, case_sensitive,
			allow_js, explain_files, precompute_imp_spans)
		if trace_timings {
			t_end_res := time.sys_mono_now()
			res.imp_ns += u64(t_end_res - t_imp0)
			res.resolve_ns += u64(t_end_res - t0)
		}
		return
	}
	max_depth := opts.max_node_module_js_depth or { 0 }
	for imp_node in sf.imports {
		mod_spec, spec_node := extract_import_specifier_and_node(sf, imp_node)
		if mod_spec == '' {
			continue
		}
		imp_mode := if sf.kind(imp_node) == .import_equals_declaration
			|| (sf.is_js() && is_js_require_call_arg(sf, imp_node)) {
			tsmod.ResolutionMode.commonjs
		} else {
			res_mode
		}
		res_h := hash_mod_res_key(file_dir, mod_spec, u8(imp_mode))
		mut e_idx := local_res.get_idx_hashed(file_dir, mod_spec, u8(imp_mode), res_h)
		if e_idx < 0 {
			e_idx = resolve_and_cache_import_miss(eff_res, mut local_res, opts, sf, file_dir,
				mod_spec, imp_mode, res_h, case_sensitive)
		}
		cached_entry := unsafe { &local_res.entries[e_idx] }
		if cached_entry.is_resolved() {
			if _unlikely_(cached_entry.check_res_diag()) {
				d_idx := int(cached_entry.diag_idx)
				if d_idx >= 0 && d_idx < local_res.diag_resolved.len {
					if emit_cached_import_res_diag(sf, spec_node, opts, &local_res.diag_resolved[d_idx],
						mod_spec, cached_entry.target_abs, case_sensitive, mut res) {
						continue
					}
				}
			}
			next_depth := if cached_entry.is_external() {
				job.depth + 1
			} else {
				job.depth
			}
			if _unlikely_((cached_entry.is_js_from_nm() && next_depth > max_depth)
				|| (cached_entry.is_js() && !allow_js)) {
				if is_side_effect_import_spec(sf, imp_node) {
					emit_side_effect_elided(sf, spec_node, mut res)
				}
				continue
			}
			mut imp_pos := i32(-1)
			mut imp_len := i32(0)
			if _unlikely_(precompute_imp_spans && spec_node != mem.nil_node_id) {
				sp_rng := binder.get_error_range_for_node(sf, spec_node)
				imp_pos = sp_rng.pos
				imp_len = sp_rng.end - sp_rng.pos
			}
			push_next_ref(mut res, cap_refs, ResolvedRefJob{
				job:       PendingFileJob{
					file_name:      cached_entry.target_abs
					canon_path:     cached_entry.target_canon
					depth:          next_depth
					package_id_key: cached_entry.package_id_key
					reason:         if _unlikely_(explain_files) {
						format_import_reason(true, 'Imported via', mod_spec, sf.file_name)
					} else {
						''
					}
				}
				is_import: true
				imp_node:  imp_node
				imp_pos:   imp_pos
				imp_len:   imp_len
			})
		}
	}
	if trace_timings {
		t_end_res := time.sys_mono_now()
		res.imp_ns += u64(t_end_res - t_imp0)
		res.resolve_ns += u64(t_end_res - t0)
	}
}

@[direct_array_access; inline; noalloc]
fn needs_path_norm(p string) bool {
	if p.len == 0 {
		return false
	}
	for i in 0 .. p.len {
		c := p[i]
		if c == `\\` {
			return true
		}
		if c == `/` && i + 1 < p.len {
			nx := p[i + 1]
			if nx == `/` {
				return true
			}
			if nx == `.` {
				if i + 2 == p.len || p[i + 2] == `/` {
					return true
				}
				if p[i + 2] == `.` && (i + 3 == p.len || p[i + 3] == `/`) {
					return true
				}
			}
		}
	}
	return p.len > 1 && p[p.len - 1] == `/`
}

fn drop_no_check_slabs_for_job(mut res ParsedFileJobResult, drop_lines bool, borrowed_text bool) {
	if isnil(res.sf) {
		return
	}
	mut sf := res.sf
	mut bf := res.bf
	bf_allocs := if !isnil(bf) { u64(bf.symbol_count) + u64(bf.flow_count) + 4 } else { u64(0) }
	res.no_check_allocs = u64(sf.node_count) + u64(sf.tree.list_metas.len) + 4 + bf_allocs
	if sf.identifiers.cap > 0 {
		unsafe {
			sf.identifiers.free()
			sf.identifiers = []mem.AtomId{}
		}
	}
	has_diags := sf.parse_diagnostics.len > 0 || sf.js_diagnostics.len > 0
		|| sf.jsdoc_diagnostics.len > 0 || (!isnil(bf) && bf.bind_diagnostics.len > 0)
		|| res.missing_refs.len > 0
	res.no_check_lines = if !isnil(sf.line_map.line_starts.data) && sf.line_map.line_starts.len > 0 {
		u32(sf.line_map.line_count())
	} else {
		res.no_check_lines
	}
	if !has_diags {
		if drop_lines {
			unsafe {
				ls_ptr := sf.line_starts.data
				lm_ptr := sf.line_map.line_starts.data
				if sf.line_starts.cap > 0 && !isnil(ls_ptr) {
					sf.line_starts.free()
				}
				sf.line_starts = []
				if sf.line_map.line_starts.cap > 0 && !isnil(lm_ptr) && lm_ptr != ls_ptr {
					sf.line_map.line_starts.free()
				}
				sf.line_map.line_starts = []
			}
		}
		sf.free_tree_only()
		if sf.text_len_cached == 0 && sf.text.len > 0 {
			sf.text_len_cached = u32(sf.text.len)
		}
		unsafe {
			if sf.amd_dependencies.cap > 0 {
				sf.amd_dependencies.free()
				sf.amd_dependencies = []string{}
			}
			if sf.referenced_files.cap > 0 {
				sf.referenced_files.free()
				sf.referenced_files = []ast.FileReference{}
			}
			if sf.type_reference_directives.cap > 0 {
				sf.type_reference_directives.free()
				sf.type_reference_directives = []ast.FileReference{}
			}
			if sf.lib_directives.cap > 0 {
				sf.lib_directives.free()
				sf.lib_directives = []ast.FileReference{}
			}
			if sf.comment_directives.cap > 0 {
				sf.comment_directives.free()
				sf.comment_directives = []ast.CommentDirective{}
			}
			if sf.pragmas.cap > 0 {
				sf.pragmas.free()
				sf.pragmas = []ast.Pragma{}
			}
			if !borrowed_text && sf.text.len > 0 && sf.text.str != fallback_minimal_lib_dts.str
				&& !sf.file_name.contains('__kestrel_builtin_lib__') {
				sf.text.free()
			}
			sf.text = ''
			if sf.imports.cap > 0 {
				sf.imports.free()
				sf.imports = []mem.NodeId{}
			}
			if sf.module_augmentations.cap > 0 {
				sf.module_augmentations.free()
				sf.module_augmentations = []mem.NodeId{}
			}
			if sf.ambient_module_names.cap > 0 {
				sf.ambient_module_names.free()
				sf.ambient_module_names = []string{}
			}
		}
	} else {
		if borrowed_text && sf.text.len > 0 {
			materialize_borrowed_text(mut sf, mut bf)
		}
		if !sf.frozen {
			sf.freeze()
		}
	}
	if !isnil(bf) {
		bf.free_unmanaged()
		unsafe {
			if bf.ambient_modules.cap > 0 {
				bf.ambient_modules.free()
				bf.ambient_modules = []binder.AmbientModuleInfo{}
			}
			if bf.pattern_ambient_modules.cap > 0 {
				bf.pattern_ambient_modules.free()
				bf.pattern_ambient_modules = []binder.PatternAmbientModule{}
			}
			if bf.module_augmentations.cap > 0 {
				bf.module_augmentations.free()
				bf.module_augmentations = []mem.NodeId{}
			}
			if bf.module_export_symbols.cap > 0 {
				bf.module_export_symbols.free()
				bf.module_export_symbols = []mem.SymbolId{}
			}
			if bf.js_doc_throws.cap > 0 {
				bf.js_doc_throws.free()
				bf.js_doc_throws = []binder.JSDocThrowsInfo{}
			}
			if bf.assignments.cap > 0 {
				bf.assignments.free()
				bf.assignments = []binder.AssignmentInfo{}
			}
			if bf.private_name_classes.cap > 0 {
				bf.private_name_classes.free()
				bf.private_name_classes = []mem.NodeId{}
			}
		}
	}
}

@[inline]
fn decode_scratch_bytes_exact(src &u8, total int) string {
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
		return decode_utf16_bytes(src, total)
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

@[inline]
fn borrow_scratch_bytes_exact(src &u8, total int) (string, bool) {
	if total <= 0 {
		return '', false
	}
	if total >= 3 && unsafe { src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF } {
		n := total - 3
		if n <= 0 {
			return '', false
		}
		unsafe {
			src[total] = 0
			return tos(src + 3, n), true
		}
	}
	if _unlikely_(total >= 2 && unsafe {
		(src[0] == 0xFF && src[1] == 0xFE) || (src[0] == 0xFE && src[1] == 0xFF)
	}) {
		return decode_utf16_bytes(src, total), false
	}
	unsafe {
		src[total] = 0
		return tos(src, total), true
	}
}

@[noinline]
fn read_os_source_slow_fd(fd int, scratch &u8, initial_total int) (u8, string, bool) {
	$if linux && !freestanding && !syscalls {
		mut st := C.stat{}
		if unsafe { C.fstat(fd, &st) } != 0 {
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			return 4, '', false
		}
		ft := st.st_mode & os.s_ifmt
		if ft != os.s_ifreg {
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			if ft == os.s_ifdir {
				return 2, '', false
			}
			return 0, '', false
		}
		sz := int(st.st_size)
		if initial_total > 0 && sz <= initial_total {
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			return 1, decode_scratch_bytes_exact(scratch, initial_total), false
		}
		if sz <= 0 {
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			return 1, '', false
		}
		mut buf := unsafe { malloc_noscan(sz + 1) }
		if isnil(buf) {
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			return 4, '', false
		}
		mut total := initial_total
		if total > 0 && !isnil(scratch) {
			unsafe {
				vmemcpy(buf, scratch, total)
			}
		}
		rem, _, read_err := read_fd_into_buf_eintr(fd, unsafe { &u8(buf) + total }, sz - total)
		if read_err != 0 {
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
				free(buf)
			}
			return 4, '', false
		}
		total += rem
		unsafe {
			C.syscall(C.SYS_close, voidptr(i64(fd)))
		}
		if total >= 3 && unsafe { buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF } {
			unsafe {
				vmemmove(buf, buf + 3, total - 3)
				buf[total - 3] = 0
				return 1, tos(buf, total - 3), false
			}
		}
		if _unlikely_(total >= 2 && unsafe {
			(buf[0] == 0xFF && buf[1] == 0xFE) || (buf[0] == 0xFE && buf[1] == 0xFF)
		}) {
			out := decode_utf16_bytes(unsafe { &u8(buf) }, total)
			unsafe {
				free(buf)
			}
			return 1, out, false
		}
		unsafe {
			buf[total] = 0
			return 1, tos(buf, total), false
		}
	}
	return 0, '', false
}

@[noinline]
fn read_os_source_fast_buf_opt(path string, scratch &u8, scratch_cap int, borrow_small bool, local_reg_file bool) (u8, string, bool) {
	$if linux && !freestanding && !syscalls {
		if path.len == 0 {
			return 2, '', false
		}
		mut use_single := local_reg_file
		open_flags_base := C.O_RDONLY | C.O_CLOEXEC
		mut fd := openat_retry_eintr(path.str, if use_single {
			open_flags_base | C.O_NOFOLLOW
		} else {
			open_flags_base
		})
		if fd < 0 && use_single && C.errno == C.ELOOP {
			use_single = false
			fd = openat_retry_eintr(path.str, open_flags_base)
		}
		if fd < 0 {
			err_no := C.errno
			if err_no == C.ENOENT || err_no == C.ENOTDIR {
				return 2, '', false
			}
			if err_no == C.EACCES || err_no == C.EPERM {
				return 3, '', false
			}
			return 4, '', false
		}
		if !isnil(scratch) && scratch_cap > 0 {
			total, hit_eof, read_err := read_fd_single_or_eintr(fd, scratch, scratch_cap,
				use_single)
			if read_err != 0 {
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				if read_err == C.EISDIR {
					return 2, '', false
				}
				if read_err == C.EACCES || read_err == C.EPERM {
					return 3, '', false
				}
				return 4, '', false
			}
			if hit_eof {
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				if borrow_small {
					s_b, is_b := borrow_scratch_bytes_exact(scratch, total)
					return 1, s_b, is_b
				}
				return 1, decode_scratch_bytes_exact(scratch, total), false
			}
			return read_os_source_slow_fd(fd, scratch, total)
		}
		return read_os_source_slow_fd(fd, unsafe { &u8(nil) }, 0)
	}
	return 0, '', false
}

@[noinline]
fn handle_lib_fast_snapshot_job(fsys fs.VFS, atoms &mem.AtomTable, opts &tsmod.CompilerOptions, target int, lib_cache &LibSnapshotStore, resolver &tsmod.ModuleResolver, res_mode_cache &DirResModeCache, mut local_res WorkerModResCache, mut klib_scratch []u8, mut dyn_remap_buf []mem.AtomId, lib_dir string, case_sensitive bool, allow_js bool, compute_hash bool, explain_files bool, drop_no_check bool, release_ts_text bool, want_diag_times bool, trace_timings bool, mut res ParsedFileJobResult) bool {
	if dyn_remap_buf.cap == 0 {
		dyn_remap_buf = mem.make_unmanaged_array_raw[mem.AtomId](512, 0)
	}
	job := &res.job
	t0 := if want_diag_times { time.sys_mono_now() } else { i64(0) }
	mut lc := unsafe { lib_cache }
	// Skip eager disk reads of lib*.d.ts on .klib hits whenever hashes aren't needed and
	// either lib checking is skipped (libs are never emitted) or the CLI caller lazy-loads
	// diagnostic snippets from disk (release_ts_text == true).
	skip_lib_text := !compute_hash && (opts.list_files_only.is_true() || opts.no_check.is_true()
		|| opts.skip_lib_check.is_true() || opts.skip_default_lib_check.is_true()
		|| release_ts_text)
		&& fs.is_declaration_file_name(job.file_name)
	skip_lib_flows := opts.list_files_only.is_true() || opts.no_check.is_true()
		|| opts.skip_lib_check.is_true() || opts.skip_default_lib_check.is_true()
	list_only := opts.list_files_only.is_true() || drop_no_check
	if sf_snap, bf_snap, _, chash, klib_lines := lc.try_instantiate_fast_ex_buf_with_lines(job.lib_base,
		job.file_name, job.canon_path, target, atoms, 0, compute_hash, skip_lib_text,
		skip_lib_flows, list_only, mut klib_scratch, mut dyn_remap_buf) {
		res.ok = true
		res.sf = sf_snap
		res.bf = bf_snap
		res.content_hash = chash
		if klib_lines > 0 {
			res.no_check_lines = klib_lines
		}
		if want_diag_times {
			dt := time.sys_mono_now() - t0
			res.parse_ns = dt
			if trace_timings {
				res.snap_ns = dt
			}
		}
		populate_job_refs(mut res, fsys, opts, resolver, res_mode_cache, mut local_res,
			lib_dir, case_sensitive, allow_js, explain_files, trace_timings)
		if drop_no_check {
			drop_no_check_slabs_for_job(mut res, !opts.pretty.is_true(), false)
		}
		return true
	}
	return false
}

@[noinline]
fn read_source_fallback_or_vfs(os_status u8, fsys fs.VFS, job &PendingFileJob) (u8, string, bool) {
	if os_status == 3 {
		return 3, '', false
	}
	if os_status == 2 {
		if job.is_lib && (job.lib_base == 'lib.d.ts' || job.lib_base.starts_with('lib.es')) {
			return 1, fallback_minimal_lib_dts, true
		}
		return 2, '', false
	}
	if txt := fsys.read_file(job.file_name) {
		return 1, txt, false
	}
	if job.is_lib && (job.lib_base == 'lib.d.ts' || job.lib_base.starts_with('lib.es')) {
		return 1, fallback_minimal_lib_dts, true
	}
	if fsys.file_exists(job.file_name) {
		if os_status == 4 {
			return 4, '', false
		}
		// File exists on disk but is unreadable (e.g. chmod 000 EACCES) -> skip silently matching tsc
		return 3, '', false
	}
	return 2, '', false
}

@[noinline]
fn try_watch_file_cache_hit(fsys fs.VFS, opts &tsmod.CompilerOptions, file_cache &ProgramFileCache, resolver &tsmod.ModuleResolver, res_mode_cache &DirResModeCache, mut local_res WorkerModResCache, text string, lib_dir string, case_sensitive bool, allow_js bool, explain_files bool, trace_timings bool, mut res ParsedFileJobResult) bool {
	job := &res.job
	st := fsys.stat(job.file_name)
	mut fc := unsafe { file_cache }
	fc.mu.rlock()
	if cached := fc.files[job.canon_path] {
		if st.exists && st.size == cached.size && st.mtime_sec == cached.mtime_sec
			&& !isnil(cached.sf) && !isnil(cached.bf) && cached.sf.text == text {
			fc.mu.runlock()
			res.ok = true
			res.sf = cached.sf
			res.bf = cached.bf
			populate_job_refs(mut res, fsys, opts, resolver, res_mode_cache, mut local_res,
				lib_dir, case_sensitive, allow_js, explain_files, trace_timings)
			return true
		}
	}
	fc.mu.runlock()
	return false
}

@[noinline]
fn try_lib_snapshot_text_hit(fsys fs.VFS, atoms &mem.AtomTable, opts &tsmod.CompilerOptions, target int, lib_cache &LibSnapshotStore, resolver &tsmod.ModuleResolver, res_mode_cache &DirResModeCache, mut local_res WorkerModResCache, text string, lib_dir string, case_sensitive bool, allow_js bool, explain_files bool, drop_no_check bool, borrowed_text bool, want_diag_times bool, trace_timings bool, mut res ParsedFileJobResult) bool {
	job := &res.job
	t0 := if want_diag_times { time.sys_mono_now() } else { i64(0) }
	mut lc := unsafe { lib_cache }
	if sf_snap, bf_snap := lc.try_instantiate(job.lib_base, job.file_name, job.canon_path,
		text, target, atoms, 0) {
		res.ok = true
		res.sf = sf_snap
		res.bf = bf_snap
		if want_diag_times {
			dt := time.sys_mono_now() - t0
			res.parse_ns = dt
			if trace_timings {
				res.snap_ns = dt
			}
		}
		populate_job_refs(mut res, fsys, opts, resolver, res_mode_cache, mut local_res,
			lib_dir, case_sensitive, allow_js, explain_files, trace_timings)
		if drop_no_check {
			drop_no_check_slabs_for_job(mut res, !opts.pretty.is_true(), borrowed_text)
		}
		return true
	}
	return false
}

@[noinline]
fn save_job_caches_cold(fsys fs.VFS, target int, lib_cache &LibSnapshotStore, file_cache &ProgramFileCache, is_os_fs bool, used_fallback bool, text string, sf_ptr &ast.SourceFileData, bf_ptr &binder.BoundFile, res &ParsedFileJobResult) {
	job := &res.job
	if job.is_lib && !isnil(lib_cache) && !used_fallback {
		mut lc := unsafe { lib_cache }
		lc.save_snapshot_with_stat(job.lib_base, if is_os_fs { job.file_name } else { '' },
			text, res.content_hash, target, sf_ptr, bf_ptr)
	} else if !isnil(file_cache) && !used_fallback {
		st := fsys.stat(job.file_name)
		mut fc := unsafe { file_cache }
		fc.mu.lock()
		unsafe {
			fc.files[job.canon_path] = CachedProgramFile{
				path:      job.canon_path
				mtime_sec: st.mtime_sec
				size:      st.size
				sf:        sf_ptr
				bf:        bf_ptr
			}
		}
		fc.mu.unlock()
	}
}

@[noinline]
fn materialize_borrowed_text(mut sf ast.SourceFileData, mut bf binder.BoundFile) {
	if sf.text.len == 0 {
		return
	}
	unsafe {
		base := u64(sf.text.str)
		end := base + u64(sf.text.len)
		if !isnil(bf) {
			for i in 0 .. bf.ambient_modules.len {
				am := bf.ambient_modules[i]
				bf.ambient_modules[i] = binder.AmbientModuleInfo{
					name:   clone_if_sliced_into(am.name, base, end)
					node:   am.node
					symbol: am.symbol
				}
			}
			for i in 0 .. bf.pattern_ambient_modules.len {
				pam := bf.pattern_ambient_modules[i]
				bf.pattern_ambient_modules[i] = binder.PatternAmbientModule{
					pattern: tsmod.Pattern{
						text:       clone_if_sliced_into(pam.pattern.text, base, end)
						star_index: pam.pattern.star_index
					}
					symbol:  pam.symbol
				}
			}
		}
		for i in 0 .. sf.tree.texts.len {
			sf.tree.texts[i] = clone_if_sliced_into(sf.tree.texts[i], base, end)
		}
		for i in 0 .. sf.ambient_module_names.len {
			sf.ambient_module_names[i] = clone_if_sliced_into(sf.ambient_module_names[i],
				base, end)
		}
		for i in 0 .. sf.amd_dependencies.len {
			sf.amd_dependencies[i] = clone_if_sliced_into(sf.amd_dependencies[i], base,
				end)
		}
		for i in 0 .. sf.referenced_files.len {
			rf := sf.referenced_files[i]
			sf.referenced_files[i] = ast.FileReference{
				range:           rf.range
				file_name:       clone_if_sliced_into(rf.file_name, base, end)
				resolution_mode: rf.resolution_mode
			}
		}
		for i in 0 .. sf.type_reference_directives.len {
			tf := sf.type_reference_directives[i]
			sf.type_reference_directives[i] = ast.FileReference{
				range:           tf.range
				file_name:       clone_if_sliced_into(tf.file_name, base, end)
				resolution_mode: tf.resolution_mode
			}
		}
		for i in 0 .. sf.lib_directives.len {
			lf := sf.lib_directives[i]
			sf.lib_directives[i] = ast.FileReference{
				range:           lf.range
				file_name:       clone_if_sliced_into(lf.file_name, base, end)
				resolution_mode: lf.resolution_mode
			}
		}
		sf.text = decode_scratch_bytes_exact(sf.text.str, sf.text.len)
	}
}

@[inline]
fn has_top_level_module_decl(sf &ast.SourceFileData) bool {
	stmts := sf.statement_nodes()
	for st in stmts {
		if sf.kind(st) == .module_declaration {
			return true
		}
	}
	return false
}

@[noinline]
fn cleanup_post_job_cold(opts &tsmod.CompilerOptions, is_lib bool, is_os_fs bool, used_fallback bool, drop_no_check bool, release_ts_text bool, borrowed_text bool, compute_hash bool, has_file_cache bool, mut sf_ptr ast.SourceFileData, mut bf_ptr binder.BoundFile, mut res ParsedFileJobResult) {
	if !has_file_cache && sf_ptr.jsdoc_cache.len > 0 {
		unsafe {
			for _, v in sf_ptr.jsdoc_cache {
				if v.cap > 0 {
					v.free()
				}
			}
			sf_ptr.jsdoc_cache.free()
			sf_ptr.jsdoc_cache = ast.empty_jsdoc_cache
		}
	}
	if drop_no_check {
		drop_no_check_slabs_for_job(mut res, !opts.pretty.is_true() || release_ts_text,
			borrowed_text)
	} else {
		if !has_file_cache && sf_ptr.is_declaration_file {
			drop_unused_flow_data(mut bf_ptr)
		}
		if !compute_hash && !has_file_cache && opts.no_emit.is_true() {
			can_free_buf := is_os_fs && !used_fallback && !borrowed_text
			if opts.no_check.is_true() {
				drop_unused_flow_data(mut bf_ptr)
				if sf_ptr.parse_diagnostics.len == 0 && sf_ptr.js_diagnostics.len == 0
					&& sf_ptr.jsdoc_diagnostics.len == 0 && bf_ptr.bind_diagnostics.len == 0
					&& res.missing_refs.len == 0 {
					release_text_safely(mut sf_ptr, mut bf_ptr, true, can_free_buf)
				}
			} else if sf_ptr.is_declaration_file
				&& (opts.skip_lib_check.is_true()
					|| (is_lib && opts.skip_default_lib_check.is_true())) {
				if !bf_ptr.has_global_aug && bf_ptr.module_augmentations.len == 0
					&& bf_ptr.ambient_modules.len == 0 && sf_ptr.module_augmentations.len == 0
					&& sf_ptr.parse_diagnostics.len == 0 && sf_ptr.js_diagnostics.len == 0
					&& sf_ptr.jsdoc_diagnostics.len == 0 && bf_ptr.bind_diagnostics.len == 0
					&& res.missing_refs.len == 0 {
					release_text_safely(mut sf_ptr, mut bf_ptr, true, can_free_buf)
				}
			} else if release_ts_text && !is_lib && !sf_ptr.is_js()
				&& sf_ptr.parse_diagnostics.len == 0 && sf_ptr.js_diagnostics.len == 0
				&& sf_ptr.jsdoc_diagnostics.len == 0 && bf_ptr.bind_diagnostics.len == 0
				&& res.missing_refs.len == 0 && sf_ptr.comment_directives.len == 0
				&& !bf_ptr.has_global_aug && bf_ptr.module_augmentations.len == 0
				&& bf_ptr.ambient_modules.len == 0 && sf_ptr.module_augmentations.len == 0
				&& sf_ptr.ambient_module_names.len == 0 && !has_top_level_module_decl(sf_ptr) {
				release_text_safely(mut sf_ptr, mut bf_ptr, false, can_free_buf)
			}
		}
	}
	if borrowed_text && sf_ptr.text.len > 0 {
		materialize_borrowed_text(mut sf_ptr, mut bf_ptr)
	}
}

@[noinline]
fn parse_source_file_job_into(job &PendingFileJob, text string, atoms &mem.AtomTable, mut worker_nc mem.NameCache, cancel &mem.CancelToken, store_comments bool) &ast.SourceFileData {
	sk := fast_script_kind_from_file_name(job.file_name)
	mut sf_ptr := unsafe { &ast.SourceFileData(malloc(int(sizeof(ast.SourceFileData)))) }
	parser.parse_source_file_into_with_cache_ex(mut sf_ptr, ast.SourceFileParseOptions{
		file_name: job.file_name
		path:      job.canon_path
	}, text, sk, atoms, mut worker_nc, cancel, store_comments)
	if !sf_ptr.line_map.is_ascii && !sf_ptr.line_map.has_non_ascii_bounds {
		sf_ptr.line_map.ensure_non_ascii_bounds(text)
	}
	return sf_ptr
}

@[noinline]
fn bind_source_file_job_into(sf_ptr &ast.SourceFileData, opts &tsmod.CompilerOptions) &binder.BoundFile {
	mut bf_ptr := unsafe { &binder.BoundFile(malloc(int(sizeof(binder.BoundFile)))) }
	binder.bind_source_file_into_uninit_ref(mut bf_ptr, sf_ptr, opts)
	return bf_ptr
}

@[noinline]
fn parse_and_bind_source_file_job(job &PendingFileJob, text string, atoms &mem.AtomTable, opts &tsmod.CompilerOptions, mut worker_nc mem.NameCache, cancel &mem.CancelToken, drop_no_check bool, want_diag_times bool) (&ast.SourceFileData, &binder.BoundFile, u64, u64) {
	tp0 := if want_diag_times { time.sys_mono_now() } else { i64(0) }
	sf_ptr := parse_source_file_job_into(job, text, atoms, mut worker_nc, cancel,
		!drop_no_check || job.is_lib)
	tp1 := if want_diag_times { time.sys_mono_now() } else { i64(0) }

	skip_bind := drop_no_check && !job.is_lib
	mut bf_ptr := unsafe { &binder.BoundFile(nil) }
	mut tb1 := tp1
	if !skip_bind {
		bf_ptr = bind_source_file_job_into(sf_ptr, opts)
		tb1 = if want_diag_times { time.sys_mono_now() } else { i64(0) }
	}
	return sf_ptr, bf_ptr, if want_diag_times { u64(tp1 - tp0) } else { u64(0) }, if want_diag_times {
		u64(tb1 - tp1)
	} else {
		u64(0)
	}
}

fn process_single_file_job(fsys fs.VFS, atoms &mem.AtomTable, opts &tsmod.CompilerOptions, target int, lib_cache &LibSnapshotStore, file_cache &ProgramFileCache, resolver &tsmod.ModuleResolver, res_mode_cache &DirResModeCache, mut local_res WorkerModResCache, mut worker_nc mem.NameCache, mut klib_scratch []u8, mut dyn_remap_buf []mem.AtomId, read_scratch &u8, read_scratch_cap int, lib_dir string, case_sensitive bool, allow_js bool, compute_hash bool, explain_files bool, is_os_fs bool, drop_no_check bool, release_ts_text bool, timing_mode u8, cancel &mem.CancelToken, mut res ParsedFileJobResult) {
	res.implied_format = .commonjs
	job := &res.job
	want_diag_times := timing_mode >= 1
	trace_timings := timing_mode >= 2

	if _unlikely_(job.is_lib && is_os_fs && !isnil(lib_cache)) {
		if handle_lib_fast_snapshot_job(fsys, atoms, opts, target, lib_cache, resolver,
			res_mode_cache, mut local_res, mut klib_scratch, mut dyn_remap_buf, lib_dir,
			case_sensitive, allow_js, compute_hash, explain_files, drop_no_check, release_ts_text,
			want_diag_times, trace_timings, mut res) {
			return
		}
	}

	tr0 := if trace_timings { time.sys_mono_now() } else { i64(0) }
	mut text := ''
	mut borrowed_text := false
	mut used_fallback := false
	mut os_status := u8(0)
	if is_os_fs {
		can_borrow := !job.is_lib && !compute_hash && isnil(file_cache) && (drop_no_check
			|| release_ts_text || (opts.no_emit.is_true() && !opts.pretty.is_true()
			&& fs.is_declaration_file_name(job.file_name) && opts.skip_lib_check.is_true()))
		local_reg := can_use_single_local_io(job.file_name)
		os_status, text, borrowed_text = read_os_source_fast_buf_opt(job.file_name,
			read_scratch, read_scratch_cap, can_borrow, local_reg)
	}
	if _unlikely_(os_status != 1) {
		st_fb, txt_fb, fb_used := read_source_fallback_or_vfs(os_status, fsys, job)
		if st_fb == 3 {
			res.unreadable = true
			return
		}
		if st_fb == 4 {
			res.unreadable = true
			res.read_error = true
			return
		}
		if st_fb != 1 {
			res.missing = true
			return
		}
		text = txt_fb
		used_fallback = fb_used
	}
	if trace_timings {
		res.read_ns = u64(time.sys_mono_now() - tr0)
	}

	if _unlikely_(compute_hash) {
		res.content_hash = emit.compute_content_hash(text)
	}

	if _unlikely_(!isnil(file_cache) && !used_fallback) {
		if try_watch_file_cache_hit(fsys, opts, file_cache, resolver, res_mode_cache, mut
			local_res, text, lib_dir, case_sensitive, allow_js, explain_files, trace_timings, mut
			res) {
			return
		}
	}

	if _unlikely_(job.is_lib && !isnil(lib_cache) && !used_fallback) {
		if try_lib_snapshot_text_hit(fsys, atoms, opts, target, lib_cache, resolver, res_mode_cache, mut
			local_res, text, lib_dir, case_sensitive, allow_js, explain_files, drop_no_check,
			borrowed_text, want_diag_times, trace_timings, mut res) {
			return
		}
	}

	// Full parse + bind directly into caller-owned heap structs (zero ABI struct-return memcpy)
	mut sf_ptr, mut bf_ptr, parse_ns, bind_ns := parse_and_bind_source_file_job(job,
		text, atoms, opts, mut worker_nc, cancel, drop_no_check, want_diag_times)

	res.ok = true
	res.sf = sf_ptr
	res.bf = bf_ptr
	if want_diag_times {
		res.parse_ns = parse_ns
		res.bind_ns = bind_ns
	}

	if _unlikely_((job.is_lib && !isnil(lib_cache) && !used_fallback)
		|| (!isnil(file_cache) && !used_fallback)) {
		save_job_caches_cold(fsys, target, lib_cache, file_cache, is_os_fs, used_fallback,
			text, sf_ptr, bf_ptr, &res)
	}

	populate_job_refs(mut res, fsys, opts, resolver, res_mode_cache, mut local_res,
		lib_dir, case_sensitive, allow_js, explain_files, trace_timings)

	has_file_cache := !isnil(file_cache)
	if drop_no_check || _unlikely_((!has_file_cache && sf_ptr.jsdoc_cache.len > 0)
		|| (!compute_hash && !has_file_cache && opts.no_emit.is_true())) {
		cleanup_post_job_cold(opts, job.is_lib, is_os_fs, used_fallback, drop_no_check,
			release_ts_text, borrowed_text, compute_hash, has_file_cache, mut sf_ptr, mut
			bf_ptr, mut res)
	}
}

fn compute_common_source_dir_of_files(file_names []string, current_dir string, case_sensitive bool) string {
	mut prefix := ''
	mut has_any := false
	for fn_str in file_names {
		norm := fs.normalize_slashes(fn_str)
		dir := fs.remove_trailing_directory_separator(fs.get_directory_path(norm))
		if !has_any {
			prefix = dir
			has_any = true
			continue
		}
		min_len := if prefix.len < dir.len { prefix.len } else { dir.len }
		mut last_slash := -1
		mut eq_all := true
		for i in 0 .. min_len {
			a := prefix[i]
			b := dir[i]
			same := if case_sensitive {
				a == b
			} else {
				to_lower_ascii(a) == to_lower_ascii(b)
			}
			if !same {
				eq_all = false
				break
			}
			if a == `/` {
				last_slash = i
			}
		}
		if eq_all {
			if prefix.len == dir.len {
				continue
			}
			if prefix.len < dir.len && dir[prefix.len] == `/` {
				continue
			}
			if dir.len < prefix.len && prefix[dir.len] == `/` {
				prefix = dir
				continue
			}
		}
		if last_slash < 0 {
			return ''
		}
		prefix = prefix[..last_slash]
	}
	if !has_any || prefix.len == 0 {
		return if has_any && prefix == '' {
			'/'
		} else {
			fs.ensure_trailing_directory_separator(current_dir)
		}
	}
	return fs.ensure_trailing_directory_separator(prefix)
}

@[inline]
fn to_lower_ascii(c u8) u8 {
	return if c >= `A` && c <= `Z` { c + 32 } else { c }
}

@[noinline]
fn compute_common_source_dir(files []&ast.SourceFileData, opts &tsmod.CompilerOptions, current_dir string, case_sensitive bool) string {
	if opts.root_dir != '' {
		return fs.ensure_trailing_directory_separator(fs.normalize_slashes(opts.root_dir))
	}
	if opts.config_file_path != '' {
		cfg_dir := fs.get_directory_path(fs.normalize_slashes(opts.config_file_path))
		if cfg_dir != '' {
			return fs.ensure_trailing_directory_separator(cfg_dir)
		}
		return fs.ensure_trailing_directory_separator(current_dir)
	}
	mut prefix := ''
	mut has_any := false
	for sf in files {
		if sf.is_declaration_file {
			continue
		}
		norm := fs.normalize_slashes(sf.file_name)
		dir := fs.remove_trailing_directory_separator(fs.get_directory_path(norm))
		if !has_any {
			prefix = dir
			has_any = true
			continue
		}
		min_len := if prefix.len < dir.len { prefix.len } else { dir.len }
		mut last_slash := -1
		mut eq_all := true
		for i in 0 .. min_len {
			a := prefix[i]
			b := dir[i]
			same := if case_sensitive {
				a == b
			} else {
				to_lower_ascii(a) == to_lower_ascii(b)
			}
			if !same {
				eq_all = false
				break
			}
			if a == `/` {
				last_slash = i
			}
		}
		if eq_all {
			if prefix.len == dir.len {
				continue
			}
			if prefix.len < dir.len && dir[prefix.len] == `/` {
				continue
			}
			if dir.len < prefix.len && prefix[dir.len] == `/` {
				prefix = dir
				continue
			}
		}
		if last_slash < 0 {
			prefix = ''
			break
		}
		prefix = prefix[..last_slash]
	}
	if !has_any || prefix.len == 0 {
		if has_any && prefix == '' {
			return '/'
		}
		return fs.ensure_trailing_directory_separator(current_dir)
	}
	return fs.ensure_trailing_directory_separator(prefix)
}

fn (p &Program) find_tsconfig_option_span(option1 string, option2 string, on_key bool, fallback_to_co bool) (string, i32, i32) {
	if p.options.config_file_path == '' {
		return '', 0, 0
	}
	text := p.fsys.read_file(p.options.config_file_path) or { return '', 0, 0 }
	parsed := tsmod.parse_jsonc(text, tsmod.JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		allow_duplicate_keys:  true
		file_name:             p.options.config_file_path
	})
	if parsed.root.kind != .object_kind {
		return '', 0, 0
	}
	if co := parsed.root.get('compilerOptions') {
		if co.kind == .object_kind {
			for name in [option1, option2] {
				if name == '' {
					continue
				}
				for i := co.properties.len - 1; i >= 0; i-- {
					prop := co.properties[i]
					if prop.key == name {
						if on_key {
							return p.options.config_file_path, prop.key_pos, prop.key_end - prop.key_pos
						}
						return p.options.config_file_path, prop.value.pos, prop.value.end - prop.value.pos
					}
				}
			}
		}
	}
	if fallback_to_co {
		for i := parsed.root.properties.len - 1; i >= 0; i-- {
			prop := parsed.root.properties[i]
			if prop.key == 'compilerOptions' {
				return p.options.config_file_path, prop.key_pos, prop.key_end - prop.key_pos
			}
		}
	}
	return '', 0, 0
}

fn make_root_file_diag_with_reason(reason_code u32, code u32, args ...string) diag.Diagnostic {
	mut d := diag.new_diagnostic_by_code(0, '', 0, 0, code, ...args)
	mut chain := diag.new_diagnostic_by_code(0, '', 0, 0, 1430)
	chain.message_chain << diag.new_diagnostic_by_code(0, '', 0, 0, reason_code)
	d.message_chain << chain
	return d
}

fn make_root_file_diag(code u32, args ...string) diag.Diagnostic {
	return make_root_file_diag_with_reason(1427, code, ...args)
}

fn (mut p Program) add_option_diagnostic_ex(on_key bool, opt1 string, opt2 string, fallback_to_co bool, code u32, args ...string) int {
	file_name, start, len := p.find_tsconfig_option_span(opt1, opt2, on_key, fallback_to_co)
	d := diag.new_diagnostic_by_code(0, file_name, start, len, code, ...args)
	p.program_diagnostics << d
	p.has_option_errors = true
	return p.program_diagnostics.len - 1
}

fn (mut p Program) add_option_diagnostic(on_key bool, opt1 string, opt2 string, code u32, args ...string) int {
	return p.add_option_diagnostic_ex(on_key, opt1, opt2, false, code, ...args)
}

fn (mut p Program) add_removed_option_diagnostic(name string, value string, use_instead string) {
	idx := if value == '' {
		p.add_option_diagnostic(true, name, '', 5102, name)
	} else {
		p.add_option_diagnostic(false, name, '', 5108, name, value)
	}
	if use_instead != '' && idx >= 0 && idx < p.program_diagnostics.len {
		p.program_diagnostics[idx].message_chain << diag.new_diagnostic_by_code(0, '',
			0, 0, 5106, use_instead)
	}
}

fn module_resolution_supports_pkg_exports(mr tsmod.ModuleResolutionKind) bool {
	return mr == .node16 || mr == .nodenext || mr == .bundler
}

fn is_non_node_esm_module_kind(mk tsmod.ModuleKind) bool {
	return int(mk) >= int(tsmod.ModuleKind.es2015) && int(mk) <= int(tsmod.ModuleKind.esnext)
}

@[noinline]
fn (mut p Program) validate_program_options() {
	opts := &p.options
	case_sensitive := p.fsys.use_case_sensitive_file_names()
	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: case_sensitive
		current_directory:             p.current_dir
	}

	// TS7 removed options (TS5102 / TS5108)
	if opts.base_url != '' {
		mut use_instead := ''
		if opts.config_file_path != '' {
			mut rel := fs.get_relative_path_from_file(opts.config_file_path, opts.base_url,
				cmp_opts)
			if !rel.starts_with('./') && !rel.starts_with('../') {
				rel = './' + rel
			}
			suggestion := fs.combine_paths(rel, '*')
			escaped := suggestion.replace('\\', '\\\\').replace('"', '\\"')
			use_instead = '"paths": {"*": ["${escaped}"]}'
		}
		p.add_removed_option_diagnostic('baseUrl', '', use_instead)
	}

	if opts.out_file != '' {
		p.add_removed_option_diagnostic('outFile', '', '')
	}

	if opts.target == .es5 {
		p.add_removed_option_diagnostic('target', 'ES5', '')
	}

	if opts.module == .amd {
		p.add_removed_option_diagnostic('module', 'AMD', '')
	} else if opts.module == .system {
		p.add_removed_option_diagnostic('module', 'System', '')
	} else if opts.module == .umd {
		p.add_removed_option_diagnostic('module', 'UMD', '')
	}

	if opts.module_resolution == .classic {
		p.add_removed_option_diagnostic('moduleResolution', 'Classic', '')
	} else if opts.module_resolution == .node10 {
		p.add_removed_option_diagnostic('moduleResolution', 'node10', '')
	}

	if opts.always_strict.is_false() {
		p.add_removed_option_diagnostic('alwaysStrict', 'false', '')
	}

	if opts.es_module_interop.is_false() {
		p.add_removed_option_diagnostic('esModuleInterop', 'false', '')
	}

	if opts.allow_synthetic_default_imports.is_false() {
		p.add_removed_option_diagnostic('allowSyntheticDefaultImports', 'false', '')
	}

	if opts.downlevel_iteration != .unknown {
		p.add_removed_option_diagnostic('downlevelIteration', '', '')
	}

	mk := opts.get_emit_module_kind()
	mr := opts.get_module_resolution_kind()

	if mr == .bundler && !is_non_node_esm_module_kind(mk) && mk != .preserve
		&& mk != .commonjs {
		p.add_option_diagnostic(false, 'moduleResolution', '', 5095, 'bundler')
	}

	if int(mk) >= int(tsmod.ModuleKind.node16) && int(mk) <= int(tsmod.ModuleKind.nodenext)
		&& !(int(mr) >= int(tsmod.ModuleResolutionKind.node16)
			&& int(mr) <= int(tsmod.ModuleResolutionKind.nodenext)) {
		mr_name := if mk == .nodenext { 'NodeNext' } else { 'Node16' }
		p.add_option_diagnostic(false, 'moduleResolution', '', 5109, mr_name, mk.str())
	} else if int(mr) >= int(tsmod.ModuleResolutionKind.node16)
		&& int(mr) <= int(tsmod.ModuleResolutionKind.nodenext)
		&& !(int(mk) >= int(tsmod.ModuleKind.node16)
			&& int(mk) <= int(tsmod.ModuleKind.nodenext)) {
		p.add_option_diagnostic(false, 'module', '', 5110, mr.str(), mr.str())
	}

	if !opts.no_emit.is_true() && !opts.composite.is_true() && opts.root_dir == ''
		&& opts.config_file_path != ''
		&& (opts.out_dir != ''
			|| (opts.get_emit_declarations() && opts.declaration_dir != '') || opts.out_file != '') {
		mut non_dts := []string{cap: p.files.len}
		for sf in p.files {
			if !sf.is_declaration_file {
				non_dts << sf.file_name
			}
		}
		if non_dts.len > 0 {
			dir59 := compute_common_source_dir_of_files(non_dts, p.current_dir, case_sensitive)
			if dir59 != '' {
				canon_dir := fs.get_canonical_file_name(p.common_source_dir, case_sensitive)
				canon_59 := fs.get_canonical_file_name(dir59, case_sensitive)
				if canon_dir != canon_59 {
					opt1 := if opts.out_file != '' {
						'outFile'
					} else if opts.out_dir != '' {
						'outDir'
					} else {
						'declarationDir'
					}
					opt2 := if opts.out_file == '' && opts.out_dir != '' {
						'declarationDir'
					} else {
						''
					}
					rel59 := fs.get_relative_path_from_file(opts.config_file_path,
						fs.remove_trailing_directory_separator(dir59), cmp_opts)
					idx5011 := p.add_option_diagnostic_ex(true, opt1, opt2, true, 5011,
						fs.get_base_file_name(opts.config_file_path), rel59)
					if idx5011 >= 0 && idx5011 < p.program_diagnostics.len {
						p.program_diagnostics[idx5011].message_chain << diag.new_diagnostic_by_code(0,
							'', 0, 0, 5111)
					}
				}
			}
		}
	}

	if opts.ts_build_info_file == '' && opts.incremental.is_true() && opts.config_file_path == '' {
		p.program_diagnostics << diag.new_diagnostic_by_code(0, '', 0, 0, 5074)
		p.has_option_errors = true
	}

	_ = module_resolution_supports_pkg_exports(mr)
}

fn (mut p Program) validate_composite_file_list(incoming_by_dst &map[u32][]IncomingImportRef) {
	if !p.options.composite.is_true() || p.options.config_file_path == '' {
		return
	}
	case_sensitive := p.fsys.use_case_sensitive_file_names()
	mut ref_dirs := []string{cap: p.project_references.len}
	for ref in p.project_references {
		ref_cfg := tsmod.resolve_project_reference_path(&ref)
		ref_dir := fs.ensure_trailing_directory_separator(fs.get_canonical_file_name(fs.get_directory_path(ref_cfg),
			case_sensitive))
		if ref_dir != '' {
			ref_dirs << ref_dir
		}
	}
	no_emit_js := p.options.no_emit_for_js_files.is_true()
	for sf in p.files {
		if sf.is_declaration_file || (no_emit_js && sf.is_js()) {
			continue
		}
		if u32(sf.file_id) in p.root_file_ids {
			continue
		}
		if ref_dirs.len > 0 {
			sf_canon := fs.get_canonical_file_name(sf.file_name, case_sensitive)
			mut in_ref_proj := false
			for rd in ref_dirs {
				if sf_canon.starts_with(rd) {
					in_ref_proj = true
					break
				}
			}
			if in_ref_proj {
				continue
			}
		}
		refs := (*incoming_by_dst)[u32(sf.file_id)] or { []IncomingImportRef{} }
		mut emitted := false
		for ir in refs {
			if ir.imp_node == mem.nil_node_id {
				continue
			}
			src_idx := int(ir.src_fid) - 1
			if src_idx < 0 || src_idx >= p.files.len {
				continue
			}
			src_sf := p.files[src_idx]
			if ir.imp_pos >= 0 {
				p.program_diagnostics << diag.new_diagnostic_by_code(ir.src_fid, src_sf.file_name,
					ir.imp_pos, ir.imp_len, 6307, sf.file_name, p.options.config_file_path)
				emitted = true
				continue
			}
			if src_sf.tree_freed || src_sf.tree.pool.words.len == 0 {
				continue
			}
			_, spec_node := extract_import_specifier_and_node(src_sf, ir.imp_node)
			if spec_node == mem.nil_node_id {
				continue
			}
			sp_rng := binder.get_error_range_for_node(src_sf, spec_node)
			p.program_diagnostics << diag.new_diagnostic_by_code(ir.src_fid, src_sf.file_name,
				sp_rng.pos, sp_rng.end - sp_rng.pos, 6307, sf.file_name, p.options.config_file_path)
			emitted = true
		}
		if !emitted {
			p.program_diagnostics << diag.new_diagnostic_by_code(0, '', 0, 0, 6307, sf.file_name,
				p.options.config_file_path)
		}
	}
}

@[inline]
fn clone_if_sliced_into(s string, base u64, end u64) string {
	if s == '' {
		return s
	}
	p := u64(s.str)
	if p >= base && p < end {
		return s.clone()
	}
	return s
}

@[inline]
fn release_dts_text_safely(mut sf ast.SourceFileData, mut bf binder.BoundFile) {
	release_text_safely(mut sf, mut bf, true, true)
}

@[direct_array_access]
fn release_text_safely(mut sf ast.SourceFileData, mut bf binder.BoundFile, free_directives bool, can_free_text bool) {
	if sf.text.len == 0 || (sf.is_declaration_file && sf.file_name.contains('__kestrel_builtin_lib__')) {
		return
	}
	if sf.text_len_cached == 0 {
		sf.text_len_cached = u32(sf.text.len)
	}
	unsafe {
		base := u64(sf.text.str)
		end := base + u64(sf.text.len)
		if !isnil(bf) {
			for i in 0 .. bf.ambient_modules.len {
				am := &(&binder.AmbientModuleInfo(bf.ambient_modules.data))[i]
				(&binder.AmbientModuleInfo(bf.ambient_modules.data))[i].name = clone_if_sliced_into(am.name,
					base, end)
			}
			for i in 0 .. bf.pattern_ambient_modules.len {
				pam := &(&binder.PatternAmbientModule(bf.pattern_ambient_modules.data))[i]
				(&binder.PatternAmbientModule(bf.pattern_ambient_modules.data))[i].pattern = tsmod.Pattern{
					text:       clone_if_sliced_into(pam.pattern.text, base, end)
					star_index: pam.pattern.star_index
				}
			}
		}
		for i in 0 .. sf.tree.texts.len {
			(&string(sf.tree.texts.data))[i] = clone_if_sliced_into((&string(sf.tree.texts.data))[i],
				base, end)
		}
		for i in 0 .. sf.ambient_module_names.len {
			(&string(sf.ambient_module_names.data))[i] = clone_if_sliced_into((&string(sf.ambient_module_names.data))[i],
				base, end)
		}
		if sf.amd_dependencies.cap > 0 {
			sf.amd_dependencies.free()
			sf.amd_dependencies = []string{}
		}
		if sf.referenced_files.cap > 0 {
			sf.referenced_files.free()
			sf.referenced_files = []ast.FileReference{}
		}
		if sf.type_reference_directives.cap > 0 {
			sf.type_reference_directives.free()
			sf.type_reference_directives = []ast.FileReference{}
		}
		if sf.lib_directives.cap > 0 {
			sf.lib_directives.free()
			sf.lib_directives = []ast.FileReference{}
		}
		if free_directives && sf.comment_directives.cap > 0 {
			sf.comment_directives.free()
			sf.comment_directives = []ast.CommentDirective{}
		}
		if sf.pragmas.cap > 0 {
			sf.pragmas.free()
			sf.pragmas = []ast.Pragma{}
		}
		if can_free_text && sf.text.str != fallback_minimal_lib_dts.str {
			sf.text.free()
		}
		sf.text = ''
	}
}

fn drop_unused_flow_data(mut bf binder.BoundFile) {
	bf.flows.free()
	bf.u_local_sym.free()
	bf.u_next_cont.free()
	bf.u_flow.free()
	bf.u_end_flow.free()
	bf.u_ret_flow.free()
	bf.u_fall_flow.free()
	bf.u_add_flags.free()
	bf.u_clr_flags.free()
	if (bf.lazy_init_mask & binder.bf_lazy_sentinel) != 0 {
		bf.lazy_init_mask &= ~(binder.bf_map_local_symbol | binder.bf_map_next_container | binder.bf_map_flow | binder.bf_map_end_flow | binder.bf_map_return_flow | binder.bf_map_fallthrough_flow | binder.bf_map_added_flags | binder.bf_map_cleared_flags)
	}
	unsafe {
		if bf.js_doc_throws.cap > 0 {
			bf.js_doc_throws.free()
			bf.js_doc_throws = []binder.JSDocThrowsInfo{}
		}
		if (bf.lazy_init_mask & binder.bf_map_jsdoc_throws) != 0 && bf.node_to_jsdoc_throws.count() > 0 {
			bf.node_to_jsdoc_throws.free()
		}
		if bf.assignments.cap > 0 {
			bf.assignments.free()
			bf.assignments = []binder.AssignmentInfo{}
		}
		if bf.private_name_classes.cap > 0 {
			bf.private_name_classes.free()
			bf.private_name_classes = []mem.NodeId{}
		}
	}
	bf.unreachable_flow = mem.nil_flow_id
}

fn (p &Program) should_skip_type_check(sf &ast.SourceFileData) bool {
	if isnil(sf) {
		return false
	}
	if p.options.no_check.is_true() {
		return true
	}
	if p.options.skip_lib_check.is_true() && sf.is_declaration_file {
		return true
	}
	if p.options.skip_default_lib_check.is_true() && (u32(sf.file_id) in p.default_lib_files) {
		return true
	}
	return false
}

fn (p &Program) should_skip_type_check_by_id(fid mem.FileId) bool {
	if fid == mem.nil_file_id {
		return false
	}
	idx := int(fid) - 1
	if idx < 0 || idx >= p.files.len {
		return false
	}
	return p.should_skip_type_check(p.files[idx])
}

fn has_error_diag_in_list(diags []diag.Diagnostic) bool {
	for d in diags {
		if d.category == .error {
			return true
		}
	}
	return false
}

// resolve_build_info_file_path returns the `.tsbuildinfo` path for incremental/composite builds, or empty when invalid.
pub fn resolve_build_info_file_path(opts &tsmod.CompilerOptions, current_dir string) string {
	if opts.ts_build_info_file != '' {
		return fs.get_normalized_absolute_path(opts.ts_build_info_file, current_dir)
	}
	if opts.config_file_path != '' {
		cfg_dir := fs.get_directory_path(opts.config_file_path)
		if opts.out_dir != '' {
			if opts.root_dir != '' {
				cmp_opts := fs.ComparePathsOptions{
					use_case_sensitive_file_names: true
					current_directory:             current_dir
				}
				cfg_no_ext := fs.remove_any_file_extension(opts.config_file_path)
				rel := fs.get_relative_path_from_directory(opts.root_dir, cfg_no_ext, cmp_opts)
				return fs.get_normalized_absolute_path(rel, opts.out_dir) + '.tsbuildinfo'
			}
			base := fs.remove_any_file_extension(fs.get_base_file_name(opts.config_file_path))
			return fs.combine_paths(opts.out_dir, '${base}.tsbuildinfo')
		}
		base := fs.remove_any_file_extension(fs.get_base_file_name(opts.config_file_path))
		return fs.combine_paths(cfg_dir, '${base}.tsbuildinfo')
	}
	return ''
}

// check_and_emit runs type checking (when applicable) and emits JS/d.ts/sourcemaps/tsbuildinfo.
pub fn (mut p Program) check_and_emit(emit_enabled bool) []diag.Diagnostic {
	t_total_start := time.sys_mono_now()

	// Collect config + syntactic diagnostics (matching TS7 GetDiagnosticsOfAnyProgram)
	mut all_diags := p.config_diagnostics.clone()
	mut has_global_or_syntax_error := p.has_option_errors || has_error_diag_in_list(p.config_diagnostics)
	mut has_global_program_error := p.has_option_errors
	mut has_syntactic := false
	for sf in p.files {
		for d in sf.parse_diagnostics {
			all_diags << d
			if d.category == .error {
				has_syntactic = true
				has_global_or_syntax_error = true
			}
		}
		for d in sf.js_diagnostics {
			all_diags << d
			if d.category == .error {
				has_syntactic = true
				has_global_or_syntax_error = true
			}
		}
	}
	mut bind_and_sem_diags := []diag.Diagnostic{}
	mut res_diag_locs := map[u64]bool{}
	for loc in p.elided_side_effect_locs {
		res_diag_locs[loc] = true
	}
	if !has_syntactic {
		for d in p.program_diagnostics {
			if d.file_id != mem.nil_file_id && p.should_skip_type_check_by_id(d.file_id) {
				continue
			}
			all_diags << d
			is_per_file_res := d.file_id != mem.nil_file_id
				&& (d.code == 6263 || d.code == 7042 || d.code == 2307 || d.code == 2688
					|| d.code == 2882)
			if d.category == .error && !is_per_file_res {
				has_global_or_syntax_error = true
			}
			if d.category == .error && d.file_id == mem.nil_file_id && d.code != 6307 {
				has_global_program_error = true
			}
			if d.code == 6263 || d.code == 7042 {
				bind_and_sem_diags << d
				if d.file_id != mem.nil_file_id {
					res_diag_locs[(u64(d.file_id) << 32) | u64(u32(d.start))] = true
				}
			}
		}
		if !p.has_option_errors && !p.options.no_check.is_true() {
			for sf in p.files {
				for d in sf.jsdoc_diagnostics {
					all_diags << d
				}
			}
			for i, bf in p.bound_files {
				if isnil(bf) || p.should_skip_type_check(p.files[i]) {
					continue
				}
				for d in bf.bind_diagnostics {
					all_diags << d
					bind_and_sem_diags << d
				}
			}
		}
	}

	if p.options.list_files_only.is_true() {
		p.emit_skipped = true
		p.outputs_emitted = false
		p.finalize_diagnostics(mut all_diags)
		p.stats.total_time_ns += time.sys_mono_now() - t_total_start
		return p.all_diagnostics
	}

	// BuildInfo incremental read (when --incremental is set)
	mut prev_build_info := ?emit.BuildInfo(none)
	bi_path := if p.options.is_incremental() && emit_enabled && !p.options.no_emit.is_true() {
		resolve_build_info_file_path(&p.options, p.current_dir)
	} else {
		''
	}
	if bi_path != '' {
		bi_t0 := time.sys_mono_now()
		if raw_bi := p.fsys.read_file(bi_path) {
			if parsed_bi := emit.parse_build_info(raw_bi) {
				prev_build_info = parsed_bi
			}
		}
		p.stats.build_info_read_time_ns += time.sys_mono_now() - bi_t0
	}

	// Type Checking: matches TS7 GetDiagnosticsOfAnyProgram — skip semantic checking when
	// syntactic parse diagnostics or blocking program/CLI option errors exist.
	mut env := unsafe { &checker.ProgramEnv(nil) }
	mut check_res := checker.CheckResult{}
	mut t_env_ns := i64(0)
	mut t_chk_ns := i64(0)
	no_emit_only := bi_path == '' && isnil(p.file_cache)
		&& (!emit_enabled || p.options.no_emit.is_true())
	if !has_syntactic && !p.options.no_check.is_true() && !has_global_program_error {
		if isnil(p.file_cache) {
			for i, sf in p.files {
				if p.should_skip_type_check(sf) || sf.is_declaration_file {
					mut bf := p.bound_files[i]
					if !isnil(bf) {
						drop_unused_flow_data(mut bf)
					}
				}
			}
			if p.files.len >= 500 && !isnil(p.resolver) {
				p.resolver.clear_caches()
			}
		}
		if os.getenv('KESTREL_TRACE_MEM') != '' {
			trace_prog_memory('before_env', p.files, p.bound_files, p.atoms, p.leaf_release_allowed)
		}
		t_e0 := time.sys_mono_now()
		env = checker.build_program_env(p.files, p.bound_files, p.options, p.resolved_imports)
		t_e1 := time.sys_mono_now()
		t_env_ns = t_e1 - t_e0
		if no_emit_only {
			if p.resolved_imports.len > 0 {
				unsafe {
					p.resolved_imports.free()
					p.resolved_imports = map[u64]mem.FileId{}
				}
			}
			unsafe {
				if p.file_by_path.len > 0 {
					p.file_by_path.free()
					p.file_by_path = map[string]int{}
				}
				if p.file_hashes.len > 0 {
					p.file_hashes.free()
					p.file_hashes = map[string]string{}
				}
				if p.file_implied_formats.len > 0 {
					p.file_implied_formats.free()
					p.file_implied_formats = map[u32]tsmod.ResolutionMode{}
				}
				if p.root_file_ids.len > 0 {
					p.root_file_ids.free()
					p.root_file_ids = map[u32]bool{}
				}
			}
		}
		if no_emit_only {
			for i, mut bf in p.bound_files {
				if !isnil(bf) {
					bf.free_post_merge_tables()
					unsafe {
						if bf.ambient_modules.cap > 0 {
							bf.ambient_modules.free()
							bf.ambient_modules = []binder.AmbientModuleInfo{}
						}
						if bf.pattern_ambient_modules.cap > 0 {
							bf.pattern_ambient_modules.free()
							bf.pattern_ambient_modules = []binder.PatternAmbientModule{}
						}
						if bf.module_augmentations.cap > 0 {
							bf.module_augmentations.free()
							bf.module_augmentations = []mem.NodeId{}
						}
						if bf.bind_diagnostics.cap > 0 {
							bf.bind_diagnostics.free()
							bf.bind_diagnostics = []diag.Diagnostic{}
						}
					}
				}
				if i < p.files.len {
					mut sf := p.files[i]
					unsafe {
						if sf.parse_diagnostics.cap > 0 {
							sf.parse_diagnostics.free()
							sf.parse_diagnostics = []diag.Diagnostic{}
						}
						if sf.js_diagnostics.cap > 0 {
							sf.js_diagnostics.free()
							sf.js_diagnostics = []diag.Diagnostic{}
						}
						if sf.jsdoc_diagnostics.cap > 0 {
							sf.jsdoc_diagnostics.free()
							sf.jsdoc_diagnostics = []diag.Diagnostic{}
						}
						if sf.referenced_files.cap > 0 {
							sf.referenced_files.free()
							sf.referenced_files = []ast.FileReference{}
						}
						if sf.type_reference_directives.cap > 0 {
							sf.type_reference_directives.free()
							sf.type_reference_directives = []ast.FileReference{}
						}
						if sf.lib_directives.cap > 0 {
							sf.lib_directives.free()
							sf.lib_directives = []ast.FileReference{}
						}
						if sf.amd_dependencies.cap > 0 {
							sf.amd_dependencies.free()
							sf.amd_dependencies = []string{}
						}
						if sf.pragmas.cap > 0 {
							sf.pragmas.free()
							sf.pragmas = []ast.Pragma{}
						}
						if sf.module_augmentations.cap > 0 {
							sf.module_augmentations.free()
							sf.module_augmentations = []mem.NodeId{}
						}
						if sf.ambient_module_names.cap > 0 {
							sf.ambient_module_names.free()
							sf.ambient_module_names = []string{}
						}
					}
				}
			}
		}
		if no_emit_only
			&& (p.options.skip_lib_check.is_true() || p.options.skip_default_lib_check.is_true()) {
			skip_all_dts := p.options.skip_lib_check.is_true()
			skip_def_dts := p.options.skip_default_lib_check.is_true()
			for i, mut sf in p.files {
				if sf.is_declaration_file && sf.text.len > 0
					&& (skip_all_dts || (skip_def_dts && u32(sf.file_id) in p.default_lib_files)) {
					mut bf := if i < p.bound_files.len {
						p.bound_files[i]
					} else {
						unsafe { &binder.BoundFile(nil) }
					}
					release_text_safely(mut sf, mut bf, true, p.is_os_fs)
				}
			}
		}
		if no_emit_only && p.is_os_fs
			&& (!p.options.pretty.is_true() || p.release_cli_no_emit_text) {
			p.release_non_pretty_source_texts_ex(false, p.release_cli_no_emit_text)
		}
		if isnil(p.file_cache) {
			purge_allocator_pages()
		}
		if os.getenv('KESTREL_TRACE_MEM') != '' {
			trace_prog_memory('pre_check', p.files, p.bound_files, p.atoms, p.leaf_release_allowed)
		}
		mut pool_opts := checker.resolve_pool_options(p.options, p.cancel)
		if no_emit_only {
			pool_opts.leaf_release_allowed = p.leaf_release_allowed
			pool_opts.release_flows_after_check = true
			pool_opts.clear_leaf_text = p.is_os_fs
				&& (!p.options.pretty.is_true() || p.release_cli_no_emit_text)
			pool_opts.skip_teardown = p.skip_teardown
		}
		has_scc := no_emit_only && !isnil(p.scc_release_plan)
		if has_scc {
			checker.register_scc_release_plan(env, p.scc_release_plan)
		}
		t_chk0 := time.sys_mono_now()
		check_res = checker.check_program_with_env(env, pool_opts)
		if has_scc && !checker.clear_scc_release_plan(env) {
			p.scc_release_plan = unsafe { nil }
		}
		chk_ns := time.sys_mono_now() - t_chk0
		t_chk_ns = chk_ns
		if os.getenv('KESTREL_TRACE_MEM') != '' {
			trace_prog_memory('post_check', p.files, p.bound_files, p.atoms, p.leaf_release_allowed)
		}
		if no_emit_only && !p.options.pretty.is_true() && !p.is_os_fs {
			p.release_non_pretty_source_texts(false)
		}
		if check_res.cancelled {
			p.cancelled = true
		}
		for d in check_res.diagnostics {
			if p.should_skip_type_check_by_id(d.file_id) {
				continue
			}
			if (d.code == 2307 || d.code == 2882) && d.file_id != mem.nil_file_id
				&& ((u64(d.file_id) << 32) | u64(u32(d.start))) in res_diag_locs {
				continue
			}
			p.semantic_diagnostics << d
			all_diags << d
			bind_and_sem_diags << d
		}
		p.stats.symbols = int(check_res.stats.symbols)
		p.stats.types = int(check_res.stats.types)
		p.stats.instantiations = int(check_res.stats.instantiations)
		p.stats.assignability_cache_size = check_res.stats.assignability_cache_size
		p.stats.identity_cache_size = check_res.stats.identity_cache_size
		p.stats.subtype_cache_size = check_res.stats.subtype_cache_size
		p.stats.strict_subtype_cache_size = check_res.stats.strict_subtype_cache_size
		p.stats.check_time_ns = chk_ns
	} else if p.files.len >= 1500 && isnil(p.file_cache) && !no_emit_only {
		if !isnil(p.resolver) {
			p.resolver.clear_caches()
		}
		if no_emit_only {
			if p.resolved_imports.len > 0 {
				unsafe {
					p.resolved_imports.free()
					p.resolved_imports = map[u64]mem.FileId{}
				}
			}
			for i, mut sf in p.files {
				if p.should_skip_type_check(sf) {
					mut bf := if i < p.bound_files.len {
						p.bound_files[i]
					} else {
						unsafe { &binder.BoundFile(nil) }
					}
					if !isnil(bf) {
						drop_unused_flow_data(mut bf)
					}
					if sf.is_declaration_file && sf.text.len > 0 {
						release_dts_text_safely(mut sf, mut bf)
					}
				}
			}
		}
		if p.files.len >= 8000 {
			purge_allocator_pages()
		}
	}

	// Emit phase
	mut should_emit := false
	if emit_enabled && !p.options.no_emit.is_true() && !p.cancelled {
		should_emit = p.emit_outputs_and_build_info_cold(mut all_diags, &bind_and_sem_diags,
			env, bi_path, prev_build_info, has_global_or_syntax_error, emit_enabled)
	} else {
		emit_blocked := !emit_enabled || p.cancelled
		p.emit_skipped = emit_blocked
		p.outputs_emitted = !emit_blocked
		if bi_path != '' && !p.options.no_emit.is_true() && !p.cancelled {
			_ = p.emit_outputs_and_build_info_cold(mut all_diags, &bind_and_sem_diags,
				env, bi_path, prev_build_info, has_global_or_syntax_error, emit_enabled)
		}
	}

	t_ef0 := time.sys_mono_now()
	if !isnil(env) && !p.skip_teardown {
		env.free()
		if p.files.len >= 8000 && (should_emit || bi_path != '') {
			purge_allocator_pages()
		}
	}
	t_fin0 := time.sys_mono_now()
	p.finalize_diagnostics(mut all_diags)
	t_mem0 := time.sys_mono_now()
	p.stats.memory_used_bytes = read_process_memory_bytes()
	p.stats.memory_allocs = if p.cached_no_check_allocs > 0 {
		p.cached_no_check_allocs + u64(p.stats.types)
	} else {
		read_memory_allocs_estimate(p.files, p.bound_files, p.stats.types)
	}
	t_ce_end := time.sys_mono_now()
	if os.getenv('KESTREL_TRACE_TIMINGS') == '1' {
		eprintln('[TRACE check_and_emit] env=${f64(t_env_ns) / 1e6:.1f}ms check=${f64(t_chk_ns) / 1e6:.1f}ms env_free=${f64(t_fin0 - t_ef0) / 1e6:.1f}ms finalize=${f64(t_mem0 - t_fin0) / 1e6:.1f}ms mem_stat=${f64(t_ce_end - t_mem0) / 1e6:.1f}ms total=${f64(t_ce_end - t_total_start) / 1e6:.1f}ms')
	}
	p.stats.total_time_ns += t_ce_end - t_total_start
	return p.all_diagnostics
}

@[noinline]
fn (mut p Program) emit_outputs_and_build_info_cold(mut all_diags []diag.Diagnostic, bind_and_sem_diags &[]diag.Diagnostic, env &checker.ProgramEnv, bi_path string, prev_build_info ?emit.BuildInfo, has_global_or_syntax_error bool, emit_enabled bool) bool {
	has_error := has_error_diag_in_list(all_diags)

	mut incremental_up_to_date := false
	if bi_path != '' && emit_enabled && !p.options.no_emit.is_true() && !p.cancelled
		&& !p.ignore_incremental_skip && !(p.options.no_emit_on_error.is_true() && has_error) {
		if prev := prev_build_info {
			incremental_up_to_date = p.can_skip_incremental_emit(bi_path, &prev, bind_and_sem_diags,
				has_global_or_syntax_error)
		}
	}

	should_emit := emit_enabled && !p.options.no_emit.is_true() && !p.cancelled
		&& !(p.options.no_emit_on_error.is_true() && has_error) && !incremental_up_to_date

	prev_file_versions, need_changed_dts_sig := p.build_prev_file_versions_for_inc(bi_path,
		prev_build_info)

	if should_emit {
		t_emit0 := time.sys_mono_now()
		plan := p.compute_incremental_emit_plan(bi_path, prev_build_info, bind_and_sem_diags)
		mut any_need_emit := !plan.active
		if plan.active {
			for k in plan.per_file_kind {
				if k != 0 {
					any_need_emit = true
					break
				}
			}
		}
		mut emit_checker := unsafe { &checker.Checker(nil) }
		if (any_need_emit || need_changed_dts_sig) && !isnil(env)
			&& (p.options.get_emit_declarations() || !p.options.no_check.is_true()) {
			mut empty_rels := [5]checker.RelationCache{}
			emit_checker = checker.new_checker(env, unsafe { nil }, empty_rels, unsafe { nil },
				.single_threaded, false, 0, p.cancel)
		}
		mut sig_opts := p.options.clone()
		sig_opts.declaration = .ts_true
		sig_opts.declaration_map = .ts_false
		sig_case_sensitive := p.fsys.use_case_sensitive_file_names()

		for fi, sf in p.files {
			if !isnil(p.cancel) && p.cancel.is_cancelled() {
				p.cancelled = true
				break
			}
			if sf.is_declaration_file {
				continue
			}
			file_mask := if plan.active && fi < plan.per_file_kind.len {
				plan.per_file_kind[fi]
			} else {
				emit.file_emit_all
			}
			mut resolver_opt := ?emit.EmitResolver(none)
			if file_mask != 0 {
				if !isnil(emit_checker) {
					resolver_opt = emit.EmitResolver(checker.new_checker_emit_resolver(emit_checker,
						sf.file_id))
				}
				p.emit_single_file_with_plan(sf, resolver_opt, file_mask, &plan, mut all_diags)
			}
			if need_changed_dts_sig && u32(sf.file_id) !in p.dts_signatures {
				p.emit_changed_dts_sig_cold(sf, &sig_opts, emit_checker, mut resolver_opt,
					&prev_file_versions, sig_case_sensitive)
			}
		}

		if !isnil(emit_checker) {
			emit_checker.store.free()
			emit_checker.free()
		}
		p.stats.emit_time_ns = time.sys_mono_now() - t_emit0
	}

	emit_blocked := !emit_enabled || p.cancelled || (!p.options.no_emit.is_true()
		&& p.options.no_emit_on_error.is_true() && has_error_diag_in_list(all_diags))
	p.emit_skipped = emit_blocked
	p.outputs_emitted = !emit_blocked

	if bi_path != '' && !p.options.no_emit.is_true() && !p.cancelled && !incremental_up_to_date {
		bi := p.build_incremental_info(bi_path, prev_build_info, bind_and_sem_diags,
			has_global_or_syntax_error)
		bi_json := bi.to_json()
		mut write_ok := true
		p.fsys.write_file(bi_path, bi_json) or { write_ok = false }
		if write_ok {
			p.emitted_files << emit.EmittedFile{
				file_name: bi_path
				text:      bi_json
			}
		}
	}
	return should_emit
}

fn trace_prog_memory(tag string, files []&ast.SourceFileData, bound_files []&binder.BoundFile, atoms &mem.AtomTable, leaves []bool) {
	mut ts_text := u64(0)
	mut dts_text := u64(0)
	mut line_starts_b := u64(0)
	mut ts_words_b := u64(0)
	mut ts_words_used_b := u64(0)
	mut dts_words_b := u64(0)
	mut tree_lists_b := u64(0)
	mut tree_lists_used_b := u64(0)
	mut tree_texts_b := u64(0)
	mut sf_other_b := u64(0)
	mut sf_texts_heap_b := u64(0)
	mut sf_lm_dup_b := u64(0)
	mut bf_misc_b := u64(0)
	mut bf_syms_b := u64(0)
	mut bf_decl_b := u64(0)
	mut bf_stbl_meta_b := u64(0)
	mut bf_stbl_arena_b := u64(0)
	mut bf_stbl_ov_b := u64(0)
	mut bf_flows_b := u64(0)
	mut bf_u_sym_b := u64(0)
	mut bf_u_locals_b := u64(0)
	mut bf_u_flow_only_b := u64(0)
	mut bf_u_flow_cnt := u64(0)
	mut bf_u_sym_cnt := u64(0)
	mut bf_u_add_b := u64(0)
	mut bf_u_flow_misc_b := u64(0)
	mut bf_u_other_b := u64(0)
	mut leaf_cnt := 0
	mut leaf_bytes := u64(0)
	for i, sf in files {
		if isnil(sf) {
			continue
		}
		is_leaf := i < leaves.len && leaves[i]
		if is_leaf {
			leaf_cnt++
		}
		mut file_b := u64(0)
		if sf.is_declaration_file {
			dts_text += u64(sf.text.len)
		} else {
			ts_text += u64(sf.text.len)
			file_b += u64(sf.text.len)
		}
		line_starts_b += u64(sf.line_starts.cap) * 4
		if !sf.tree_freed {
			wb := u64(sf.tree.pool.words.cap) * 4
			wbu := u64(sf.tree.pool.words.len) * 4
			if sf.is_declaration_file {
				dts_words_b += wb
			} else {
				ts_words_b += wb
				ts_words_used_b += wbu
			}
			lb := u64(sf.tree.list_metas.cap) * u64(sizeof(ast.NodeListMeta)) +
				u64(sf.tree.list_nodes.cap) * 4
			lbu := u64(sf.tree.list_metas.len) * u64(sizeof(ast.NodeListMeta)) +
				u64(sf.tree.list_nodes.len) * 4
			tb := u64(sf.tree.texts.cap) * u64(sizeof(string))
			tree_lists_b += lb
			tree_lists_used_b += lbu
			tree_texts_b += tb
			file_b += wb + lb + tb
			base := u64(sf.text.str)
			end := base + u64(sf.text.len)
			for s in sf.tree.texts {
				p_s := u64(s.str)
				if s.len > 0 && (base == 0 || p_s < base || p_s >= end) {
					sf_texts_heap_b += u64(s.len)
				}
			}
		}
		if !isnil(sf.line_map.line_starts.data) && sf.line_map.line_starts.data != sf.line_starts.data {
			sf_lm_dup_b += u64(sf.line_map.line_starts.cap) * 4
		}
		sf_other_b += u64(sf.identifiers.cap) * 4 + u64(sf.imports.cap) * 4 +
			u64(sf.module_augmentations.cap) * 4 +
			u64(sf.referenced_files.cap) * u64(sizeof(ast.FileReference)) +
			u64(sf.comment_directives.cap) * u64(sizeof(ast.CommentDirective)) +
			u64(sf.pragmas.cap) * u64(sizeof(ast.Pragma))
		if i < bound_files.len && !isnil(bound_files[i]) {
			bf := bound_files[i]
			b_misc := u64(bf.assignments.cap) * u64(sizeof(binder.AssignmentInfo)) +
				u64(bf.js_doc_throws.cap) * u64(sizeof(binder.JSDocThrowsInfo)) +
				u64(bf.private_name_classes.cap) * 4 +
				u64(bf.ambient_modules.cap) * u64(sizeof(binder.AmbientModuleInfo)) +
				u64(bf.module_augmentations.cap) * 4 +
				u64(bf.module_export_symbols.cap) * 4
			b_syms := u64(bf.symbols.items.cap) * u64(sizeof(binder.SymbolData))
			b_decl := u64(bf.decl_arena.cap) * 4
			b_stbl_m := u64(bf.symbol_tables.tables.cap) * u64(sizeof(binder.SymbolTableData)) +
				u64(bf.symbol_tables.overflow.cap) * u64(sizeof(binder.UnmanagedSymbolTableOverflow))
			b_stbl_a := u64(bf.symbol_tables.arena_keys.cap) * 4 +
				u64(bf.symbol_tables.arena_vals.cap) * 4
			mut b_stbl_o := u64(0)
			for ov in bf.symbol_tables.overflow {
				b_stbl_o += ov.u_entries.alloc_bytes() + u64(ov.u_keys.cap) * 4
			}
			b_flows := u64(bf.flows.nodes.cap) * u64(sizeof(binder.FlowNode)) +
				u64(bf.flows.list_buf.cap) * 4
			b_usym := bf.u_sym.alloc_bytes()
			b_uloc := bf.u_locals.alloc_bytes()
			b_uflow := bf.u_flow.alloc_bytes()
			b_uadd := bf.u_add_flags.alloc_bytes() + bf.u_clr_flags.alloc_bytes()
			b_ufm := bf.u_end_flow.alloc_bytes() + bf.u_ret_flow.alloc_bytes() +
				bf.u_fall_flow.alloc_bytes()
			b_uoth := bf.u_local_sym.alloc_bytes() + bf.u_next_cont.alloc_bytes()
			bf_misc_b += b_misc
			bf_syms_b += b_syms
			bf_decl_b += b_decl
			bf_stbl_meta_b += b_stbl_m
			bf_stbl_arena_b += b_stbl_a
			bf_stbl_ov_b += b_stbl_o
			bf_flows_b += b_flows
			bf_u_sym_b += b_usym
			bf_u_sym_cnt += u64(bf.u_sym.count())
			bf_u_locals_b += b_uloc
			bf_u_flow_only_b += b_uflow
			bf_u_flow_cnt += u64(bf.u_flow.count())
			bf_u_add_b += b_uadd
			bf_u_flow_misc_b += b_ufm
			bf_u_other_b += b_uoth
			file_b += b_misc + b_syms + b_decl + b_stbl_m + b_stbl_a + b_stbl_o + b_flows +
				b_usym + b_uloc + b_uflow + b_uadd + b_ufm + b_uoth
		}
		if is_leaf {
			leaf_bytes += file_b
		}
	}
	sf_sum := ts_text + dts_text + line_starts_b + ts_words_b + dts_words_b + tree_lists_b +
		tree_texts_b + sf_other_b + sf_texts_heap_b + sf_lm_dup_b
	bf_sum := bf_syms_b + bf_decl_b + bf_stbl_meta_b + bf_stbl_arena_b + bf_stbl_ov_b +
		bf_flows_b + bf_u_sym_b + bf_u_locals_b + bf_u_flow_only_b + bf_u_add_b +
		bf_u_flow_misc_b + bf_u_other_b + bf_misc_b
	structs_b := u64(files.len) * u64(sizeof(ast.SourceFileData) + sizeof(binder.BoundFile))
	rss_b := read_process_memory_bytes()
	je_alloc, je_act, je_res := mem.allocator_mem_stats()
	atoms_b := if !isnil(atoms) { atoms.allocated_bytes() } else { u64(0) }
	mb := f64(1024 * 1024)
	eprintln('[MEM_TRACE_PROG ${tag}] files=${files.len} leaf=${leaf_cnt}/${f64(leaf_bytes) / mb:.1f}M rss=${f64(rss_b) / mb:.1f}M je(alloc=${f64(je_alloc) / mb:.1f}M act=${f64(je_act) / mb:.1f}M res=${f64(je_res) / mb:.1f}M) atoms=${f64(atoms_b) / mb:.1f}M structs=${f64(structs_b) / mb:.1f}M | sf_total=${f64(sf_sum) / mb:.1f}M (ts_txt=${f64(ts_text) / mb:.1f} dts_txt=${f64(dts_text) / mb:.1f} ls=${f64(line_starts_b) / mb:.1f} lm_dup=${f64(sf_lm_dup_b) / mb:.1f} ts_w=${f64(ts_words_b) / mb:.1f}/${f64(ts_words_used_b) / mb:.1f} dts_w=${f64(dts_words_b) / mb:.1f} lists=${f64(tree_lists_b) / mb:.1f}/${f64(tree_lists_used_b) / mb:.1f} texts=${f64(tree_texts_b) / mb:.1f} txt_h=${f64(sf_texts_heap_b) / mb:.1f} other=${f64(sf_other_b) / mb:.1f}) | bf_total=${f64(bf_sum) / mb:.1f}M (syms=${f64(bf_syms_b) / mb:.1f} decl=${f64(bf_decl_b) / mb:.1f} stbl=${f64(bf_stbl_meta_b + bf_stbl_arena_b + bf_stbl_ov_b) / mb:.1f} flows=${f64(bf_flows_b) / mb:.1f} u_sym=${f64(bf_u_sym_b) / mb:.1f}/${bf_u_sym_cnt} u_loc=${f64(bf_u_locals_b) / mb:.1f} u_flow=${f64(bf_u_flow_only_b) / mb:.1f}/${bf_u_flow_cnt} u_add=${f64(bf_u_add_b) / mb:.1f} u_fmisc=${f64(bf_u_flow_misc_b) / mb:.1f} u_oth=${f64(bf_u_other_b) / mb:.1f} misc=${f64(bf_misc_b) / mb:.1f})')
}

fn rel_to_build_info(bi_dir string, path string, cmp_opts fs.ComparePathsOptions) string {
	if path == '' {
		return ''
	}
	return fs.ensure_path_is_non_module_name(fs.get_relative_path_from_directory(bi_dir,
		path, cmp_opts))
}

fn file_affects_global_scope(sf &ast.SourceFileData) bool {
	if sf.root == mem.nil_node_id || fs.has_json_file_extension(sf.file_name) {
		return false
	}
	stmts := sf.tree.get_list_field_row(sf.root, &ast.slot_statements)
	if stmts == mem.nil_node_list_id {
		return false
	}
	n := sf.tree.list_len(stmts)
	for aug in sf.module_augmentations {
		if binder.is_global_scope_augmentation(sf, aug) {
			return true
		}
	}
	for i in 0 .. n {
		st := sf.tree.list_at(stmts, i)
		if binder.is_global_scope_augmentation(sf, st) {
			return true
		}
	}
	if sf.external_module_indicator != mem.nil_node_id
		|| sf.common_js_module_indicator != mem.nil_node_id {
		return false
	}
	for i in 0 .. n {
		st := sf.tree.list_at(stmts, i)
		if sf.kind(st) != .module_declaration {
			return true
		}
		name_id := sf.tree.name_of(st)
		if sf.kind(name_id) != .string_literal {
			return true
		}
	}
	return false
}

fn strip_dts_source_map_comment(text string) string {
	if idx := text.last_index('//# sourceMappingURL=') {
		return text[..idx]
	}
	return text
}

@[noinline]
fn (p &Program) build_prev_file_versions_for_inc(bi_path string, prev_build_info ?emit.BuildInfo) (map[string]string, bool) {
	mut prev_file_versions := map[string]string{}
	mut need_changed_dts_sig := false
	if bi_path != '' && !p.options.get_emit_declarations() {
		if prev := prev_build_info {
			if prev_prog := prev.program {
				need_changed_dts_sig = true
				bi_dir := fs.get_directory_path(bi_path)
				case_sensitive := p.fsys.use_case_sensitive_file_names()
				for i, fname in prev_prog.file_names {
					if i < prev_prog.file_infos.len {
						is_lib_name := fs.get_base_file_name(fname).starts_with('lib.')
							&& !fname.contains('/')
						abs_fname := if is_lib_name {
							fname
						} else {
							fs.get_normalized_absolute_path(fname, bi_dir)
						}
						canon := fs.get_canonical_file_name(fs.normalize_path(abs_fname),
							case_sensitive)
						prev_file_versions[canon] = prev_prog.file_infos[i].version
					}
				}
			}
		}
	}
	return prev_file_versions, need_changed_dts_sig
}

@[noinline]
fn (mut p Program) emit_changed_dts_sig_cold(sf &ast.SourceFileData, sig_opts &tsmod.CompilerOptions, emit_checker &checker.Checker, mut resolver_opt ?emit.EmitResolver, prev_file_versions &map[string]string, sig_case_sensitive bool) {
	canon := fs.get_canonical_file_name(fs.normalize_path(sf.file_name), sig_case_sensitive)
	cur_h := p.file_hashes[canon] or { emit.compute_content_hash(sf.text) }
	prev_h := (*prev_file_versions)[canon] or { '' }
	if cur_h != prev_h {
		if resolver_opt == none && !isnil(emit_checker) {
			resolver_opt = emit.EmitResolver(checker.new_checker_emit_resolver(emit_checker,
				sf.file_id))
		}
		sres := emit.emit_file(sf, sig_opts, resolver_opt, .dts, p.common_source_dir)
		for ef in sres.emitted_files {
			if fs.is_declaration_file_name(ef.file_name) {
				mut sig_buf := strip_dts_source_map_comment(ef.text)
				if sres.diagnostics.len > 0 {
					for d in sres.diagnostics {
						sig_buf += '\n(${d.start},${d.length}): ${int(d.category)} ${d.code}: ${d.message}'
					}
				}
				p.dts_signatures[u32(sf.file_id)] = emit.compute_content_hash(sig_buf)
				break
			}
		}
	}
}

@[noinline]
fn lib_file_name_to_pkg(lib_file_name string) string {
	components := lib_file_name.split('.')
	mut pkg := '@typescript/lib-'
	if components.len > 1 {
		pkg += components[1]
	}
	mut i := 2
	for i < components.len && components[i] != '' && components[i] != 'd' {
		if i == 2 {
			pkg += '/'
		} else {
			pkg += '-'
		}
		pkg += components[i]
		i++
	}
	return pkg
}

@[noinline]
fn resolve_replaced_lib_file(lib_file_name string, opts &tsmod.CompilerOptions, mut res tsmod.ModuleResolver, fallback_dir string) (string, bool) {
	pkg_name := lib_file_name_to_pkg(lib_file_name)
	base_dir := if opts.config_file_path != '' {
		fs.get_directory_path(opts.config_file_path)
	} else {
		fallback_dir
	}
	resolve_from := join_clean_child(base_dir, '__lib_node_modules_lookup_${lib_file_name}__.ts')
	rmod, _ := res.resolve_module_name(pkg_name, resolve_from, .commonjs, none)
	if !rmod.is_resolved() {
		return '', false
	}
	rpath := if needs_path_norm(rmod.resolved_file_name) {
		fs.normalize_path(rmod.resolved_file_name)
	} else {
		rmod.resolved_file_name
	}
	return rpath, true
}

struct IncrementalEmitPlan {
	active              bool
	per_file_kind       []emit.FileEmitKind
	prev_emit_sigs      map[u32]string
	prev_emit_diff_opts map[u32]bool
	old_decl_map        bool
	new_decl_map        bool
}

const incremental_affect_emit_keys = [
	'assumeChangesOnlyAffectDirectDependencies',
	'target',
	'module',
	'jsx',
	'jsxFactory',
	'jsxFragmentFactory',
	'strictNullChecks',
	'customConditions',
	'allowArbitraryExtensions',
	'deduplicatePackages',
	'allowImportingTsExtensions',
	'paths',
	'pathsBasePath',
	'baseUrl',
	'moduleResolution',
	'resolveJsonModule',
	'moduleDetection',
	'outFile',
	'outDir',
	'rootDir',
	'tsBuildInfoFile',
	'removeComments',
	'importHelpers',
	'downlevelIteration',
	'verbatimModuleSyntax',
	'alwaysStrict',
	'esModuleInterop',
	'sourceRoot',
	'mapRoot',
	'inlineSources',
	'experimentalDecorators',
	'emitDecoratorMetadata',
	'jsxImportSource',
	'reactNamespace',
	'emitBOM',
	'newLine',
	'stripInternal',
	'noEmitHelpers',
	'noEmitOnError',
	'preserveConstEnums',
	'declarationDir',
	'useDefineForClassFields',
]!

fn json_any_eq_str(v json2.Any) string {
	return v.json_str()
}

fn incremental_options_affect_emit(old_opts map[string]json2.Any, new_opts map[string]json2.Any) bool {
	for k in incremental_affect_emit_keys {
		has_old := k in old_opts
		has_new := k in new_opts
		if has_old != has_new {
			return true
		}
		if has_old {
			ov := old_opts[k] or { continue }
			nv := new_opts[k] or { continue }
			if json_any_eq_str(ov) != json_any_eq_str(nv) {
				return true
			}
		}
	}
	return false
}

fn get_build_info_bool_opt(opts map[string]json2.Any, key string) bool {
	if v := opts[key] {
		return v.bool()
	}
	return false
}

fn get_program_file_emit_kind_from_map(opts map[string]json2.Any) emit.FileEmitKind {
	is_comp := get_build_info_bool_opt(opts, 'composite')
	is_decl := is_comp || get_build_info_bool_opt(opts, 'declaration')
	is_decl_only := get_build_info_bool_opt(opts, 'emitDeclarationOnly')
	mut res := emit.file_emit_js
	if get_build_info_bool_opt(opts, 'sourceMap') {
		res |= emit.file_emit_js_map
	}
	if get_build_info_bool_opt(opts, 'inlineSourceMap') {
		res |= emit.file_emit_js_inline_map
	}
	if is_decl {
		res |= emit.file_emit_dts
	}
	if get_build_info_bool_opt(opts, 'declarationMap') {
		res |= emit.file_emit_dts_map
	}
	if is_decl_only {
		res &= emit.file_emit_all_dts
	}
	return res
}

fn get_program_file_emit_kind(opts &tsmod.CompilerOptions) emit.FileEmitKind {
	mut res := emit.file_emit_js
	if opts.source_map.is_true() {
		res |= emit.file_emit_js_map
	}
	if opts.inline_source_map.is_true() {
		res |= emit.file_emit_js_inline_map
	}
	if opts.get_emit_declarations() {
		res |= emit.file_emit_dts
	}
	if opts.declaration_map.is_true() {
		res |= emit.file_emit_dts_map
	}
	if opts.emit_declaration_only.is_true() {
		res &= emit.file_emit_all_dts
	}
	return res
}

fn get_pending_file_emit_kind(old_opts map[string]json2.Any, cur_opts &tsmod.CompilerOptions) emit.FileEmitKind {
	old_kind := get_program_file_emit_kind_from_map(old_opts)
	new_kind := get_program_file_emit_kind(cur_opts)
	if old_kind == new_kind {
		return emit.file_emit_none
	}
	if old_kind == 0 || new_kind == 0 {
		return new_kind
	}
	diff := old_kind ^ new_kind
	mut res := emit.file_emit_none
	if (diff & emit.file_emit_all_js) != 0 {
		res |= new_kind & emit.file_emit_all_js
	}
	if (diff & emit.file_emit_dts) != 0 {
		res |= new_kind & emit.file_emit_all_dts
	} else if (diff & emit.file_emit_dts_map) != 0 {
		res |= new_kind & emit.file_emit_dts_map
	}
	return res
}

fn resolve_prev_bi_abs_path(fname string, bi_dir string, lib_dir string, cur_dir string) string {
	is_bare_lib := !fname.contains('/') && !fname.contains('\\')
		&& fs.get_base_file_name(fname).starts_with('lib.')
	if is_bare_lib {
		if lib_dir != '' {
			return join_clean_child(lib_dir, fname)
		}
		return join_clean_child(cur_dir, '__kestrel_builtin_lib__/' + fname)
	}
	return fs.get_normalized_absolute_path(fname, bi_dir)
}

@[noinline]
fn (p &Program) collect_inc_option_sem_changes(prev_prog &emit.BuildInfoProgram, prev_canon_to_idx &map[string]int, bind_and_sem_diags &[]diag.Diagnostic, bi_dir string, cmp_opts fs.ComparePathsOptions, case_sensitive bool) (bool, map[u32]bool) {
	mut diag_changed_fids := map[u32]bool{}
	mut graph_changed := prev_prog.file_names.len != p.files.len
		|| prev_prog.package_jsons.len != p.inc_package_jsons.len
		|| prev_prog.missing_package_jsons.len != p.inc_missing_package_jsons.len
	if !graph_changed {
		for i, sf in p.files {
			fid := u32(i + 1)
			rel_name := if fid in p.default_lib_files && fid !in p.replaced_lib_files {
				fs.get_base_file_name(sf.file_name)
			} else {
				rel_to_build_info(bi_dir, sf.file_name, cmp_opts)
			}
			if prev_prog.file_names[i] != rel_name {
				graph_changed = true
				break
			}
		}
	}
	if !graph_changed {
		for i, pj in p.inc_package_jsons {
			if rel_to_build_info(bi_dir, pj, cmp_opts) != prev_prog.package_jsons[i] {
				graph_changed = true
				break
			}
		}
	}
	if !graph_changed {
		for i, mpj in p.inc_missing_package_jsons {
			if rel_to_build_info(bi_dir, mpj, cmp_opts) != prev_prog.missing_package_jsons[i] {
				graph_changed = true
				break
			}
		}
	}
	mut prev_sem_by_idx := map[int][]emit.BuildInfoDiagnostic{}
	for sd in prev_prog.semantic_diagnostics_per_file {
		if d := sd.diagnostics {
			if int(d.file_id) > 0 {
				prev_sem_by_idx[int(d.file_id) - 1] = d.diagnostics
			}
		}
	}
	cur_sem := p.build_sem_diags_by_file(bind_and_sem_diags)
	mut cur_sem_by_fid := map[u32][]emit.BuildInfoDiagnostic{}
	for sd in cur_sem {
		if d := sd.diagnostics {
			cur_sem_by_fid[u32(d.file_id)] = d.diagnostics
		}
	}
	for i, sf in p.files {
		fid := u32(i + 1)
		canon := fs.get_canonical_file_name(fs.normalize_path(sf.file_name), case_sensitive)
		pidx := (*prev_canon_to_idx)[canon] or {
			diag_changed_fids[fid] = true
			continue
		}
		ods := prev_sem_by_idx[pidx] or { []emit.BuildInfoDiagnostic{} }
		cds := cur_sem_by_fid[fid] or { []emit.BuildInfoDiagnostic{} }
		if ods.len != cds.len {
			diag_changed_fids[fid] = true
			continue
		}
		for di, od in ods {
			cd := cds[di]
			if od.code != cd.code || od.pos != cd.pos || od.end != cd.end
				|| od.message_text != cd.message_text {
				diag_changed_fids[fid] = true
				break
			}
		}
	}
	return graph_changed, diag_changed_fids
}

@[noinline]
fn (p &Program) compute_incremental_emit_plan(bi_path string, prev_build_info ?emit.BuildInfo, bind_and_sem_diags &[]diag.Diagnostic) IncrementalEmitPlan {
	if p.ignore_incremental_skip || bi_path == '' {
		return IncrementalEmitPlan{}
	}
	prev := prev_build_info or { return IncrementalEmitPlan{} }
	if prev.version != emit.kestrel_compiler_version {
		return IncrementalEmitPlan{}
	}
	prev_prog := prev.program or { return IncrementalEmitPlan{} }
	case_sensitive := p.fsys.use_case_sensitive_file_names()
	bi_dir := fs.get_directory_path(bi_path)
	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: case_sensitive
		current_directory:             p.current_dir
	}
	cur_opts := build_relative_build_info_options(&p.options, bi_dir, cmp_opts)
	opts_affect_emit := incremental_options_affect_emit(prev_prog.options, cur_opts)
	old_decl_map := get_build_info_bool_opt(prev_prog.options, 'declarationMap')
	new_decl_map := p.options.declaration_map.is_true()
	cur_full_kind := get_program_file_emit_kind(&p.options)
	opt_pending_kind := if opts_affect_emit {
		cur_full_kind
	} else {
		get_pending_file_emit_kind(prev_prog.options, &p.options)
	}

	mut prev_canon_to_idx := map[string]int{}
	mut prev_esig_by_idx := map[int]emit.BuildInfoEmitSignature{}
	for es in prev_prog.emit_signatures {
		if int(es.file_id) > 0 {
			prev_esig_by_idx[int(es.file_id) - 1] = es
		}
	}
	mut prev_change_idx := map[int]bool{}
	for cid in prev_prog.change_file_set {
		if int(cid) > 0 {
			prev_change_idx[int(cid) - 1] = true
		}
	}
	mut prev_pending_idx := map[int]emit.FileEmitKind{}
	for pe in prev_prog.affected_files_pending_emit {
		if int(pe.file_id) > 0 {
			prev_pending_idx[int(pe.file_id) - 1] = pe.emit_kind
		}
	}

	for i, fname in prev_prog.file_names {
		abs_p := resolve_prev_bi_abs_path(fname, bi_dir, p.lib_dir, p.current_dir)
		canon := fs.get_canonical_file_name(fs.normalize_path(abs_p), case_sensitive)
		prev_canon_to_idx[canon] = i
	}

	graph_changed, diag_changed_fids := p.collect_inc_option_sem_changes(&prev_prog,
		&prev_canon_to_idx, bind_and_sem_diags, bi_dir, cmp_opts, case_sensitive)

	mut global_changed := graph_changed
	if !global_changed {
		for i, _ in prev_prog.file_names {
			if i >= prev_prog.file_infos.len {
				continue
			}
			pfi := prev_prog.file_infos[i]
			abs_p := resolve_prev_bi_abs_path(prev_prog.file_names[i], bi_dir, p.lib_dir,
				p.current_dir)
			canon := fs.get_canonical_file_name(fs.normalize_path(abs_p), case_sensitive)
			cur_idx := p.file_by_path[canon] or { -1 }
			if cur_idx < 0 {
				if pfi.affects_global_scope {
					global_changed = true
					break
				}
				continue
			}
			if pfi.affects_global_scope && !file_affects_global_scope(p.files[cur_idx]) {
				global_changed = true
				break
			}
			if i in prev_change_idx && pfi.affects_global_scope {
				global_changed = true
				break
			}
		}
	}

	mut per_file := []emit.FileEmitKind{len: p.files.len}
	mut prev_emit_sigs := map[u32]string{}
	mut prev_emit_diff_opts := map[u32]bool{}
	mut changed_fids := []u32{}

	for i, sf in p.files {
		fid := u32(i + 1)
		canon := fs.get_canonical_file_name(fs.normalize_path(sf.file_name), case_sensitive)
		pidx := prev_canon_to_idx[canon] or { -1 }
		cur_global := file_affects_global_scope(sf)
		if pidx < 0 || pidx >= prev_prog.file_infos.len {
			if cur_global {
				global_changed = true
			}
			if !sf.is_declaration_file {
				per_file[i] = cur_full_kind
				changed_fids << fid
			}
			continue
		}
		pfi := prev_prog.file_infos[pidx]
		if es := prev_esig_by_idx[pidx] {
			if es.signature != '' {
				prev_emit_sigs[fid] = es.signature
			}
			if es.differs_only_in_dts_map || es.differs_in_options {
				prev_emit_diff_opts[fid] = true
			}
		} else if pfi.signature != '' {
			prev_emit_sigs[fid] = pfi.signature
		}

		cur_h := p.file_hashes[canon] or { emit.compute_content_hash(sf.text) }
		fmt := p.file_implied_formats[fid] or { tsmod.ResolutionMode.commonjs }
		file_modified := cur_h != pfi.version || cur_global != pfi.affects_global_scope
			|| fmt != pfi.implied_node_format || pidx in prev_change_idx
			|| fid in diag_changed_fids
		if file_modified && cur_global {
			global_changed = true
		}
		if sf.is_declaration_file {
			continue
		}
		if file_modified {
			per_file[i] = cur_full_kind
			changed_fids << fid
		} else if pk := prev_pending_idx[pidx] {
			per_file[i] = if pk == 0 { cur_full_kind } else { pk }
		} else {
			per_file[i] = opt_pending_kind
		}
	}

	if global_changed {
		for i, sf in p.files {
			if !sf.is_declaration_file {
				per_file[i] = cur_full_kind
			}
		}
		return IncrementalEmitPlan{
			active:              true
			per_file_kind:       per_file
			prev_emit_sigs:      prev_emit_sigs
			prev_emit_diff_opts: prev_emit_diff_opts
			old_decl_map:        old_decl_map
			new_decl_map:        new_decl_map
		}
	}

	// Propagate file changes across reverse dependencies in file_deps
	if changed_fids.len > 0 {
		mut rev_deps := map[u32][]u32{}
		for src_fid, deps in p.file_deps {
			for d in deps {
				rev_deps[d] << src_fid
			}
		}
		mut visited := map[u32]bool{}
		mut queue := changed_fids.clone()
		for c in changed_fids {
			visited[c] = true
		}
		for qi := 0; qi < queue.len; qi++ {
			cur := queue[qi]
			if !p.options.assume_changes_only_affect_direct_dependencies.is_true() || cur in changed_fids {
				for dep_src in rev_deps[cur] {
					if dep_src !in visited {
						visited[dep_src] = true
						queue << dep_src
						idx := int(dep_src) - 1
						if idx >= 0 && idx < per_file.len && !p.files[idx].is_declaration_file {
							per_file[idx] = cur_full_kind
						}
					}
				}
			}
		}
	}

	// If an unchanged file is missing any expected output on disk, emit that kind
	for i, sf in p.files {
		if sf.is_declaration_file || (per_file[i] & cur_full_kind) == cur_full_kind {
			continue
		}
		paths := emit.get_output_paths_for_source_file(sf.file_name, &p.options,
			p.common_source_dir)
		if !p.options.emit_declaration_only.is_true() && paths.js_file_path != ''
			&& !p.fsys.file_exists(paths.js_file_path) {
			per_file[i] |= emit.file_emit_js
		}
		if paths.source_map_file_path != '' && !p.fsys.file_exists(paths.source_map_file_path) {
			per_file[i] |= emit.file_emit_js_map
		}
		if paths.declaration_file_path != ''
			&& !p.fsys.file_exists(paths.declaration_file_path) {
			per_file[i] |= emit.file_emit_dts
		}
		if paths.declaration_map_file_path != ''
			&& !p.fsys.file_exists(paths.declaration_map_file_path) {
			per_file[i] |= emit.file_emit_dts_map
		}
	}

	return IncrementalEmitPlan{
		active:              true
		per_file_kind:       per_file
		prev_emit_sigs:      prev_emit_sigs
		prev_emit_diff_opts: prev_emit_diff_opts
		old_decl_map:        old_decl_map
		new_decl_map:        new_decl_map
	}
}

fn classify_emitted_file_kind(file_name string) emit.FileEmitKind {
	if fs.is_declaration_file_name(file_name) {
		return emit.file_emit_dts
	}
	if file_name.ends_with('.map') {
		base := file_name[..file_name.len - 4]
		if fs.is_declaration_file_name(base) {
			return emit.file_emit_dts_map
		}
		return emit.file_emit_js_map
	}
	return emit.file_emit_js
}

@[noinline]
fn (mut p Program) emit_single_file_with_plan(sf &ast.SourceFileData, resolver_opt ?emit.EmitResolver, file_mask emit.FileEmitKind, plan &IncrementalEmitPlan, mut all_diags []diag.Diagnostic) {
	eres := emit.emit_file(sf, &p.options, resolver_opt, .all, p.common_source_dir)
	for d in eres.diagnostics {
		p.emit_diagnostics << d
		all_diags << d
	}
	if eres.emit_skipped {
		return
	}
	fid := u32(sf.file_id)
	mut skipped_dts := false
	for ef in eres.emitted_files {
		fkind := classify_emitted_file_kind(ef.file_name)
		if (fkind & file_mask) == 0 {
			continue
		}
		if fkind == emit.file_emit_dts_map && skipped_dts {
			continue
		}
		out_text := if ef.write_bom && !ef.text.starts_with('\xef\xbb\xbf') {
			'\xef\xbb\xbf' + ef.text
		} else {
			ef.text
		}
		if p.options.get_emit_declarations() && fkind == emit.file_emit_dts {
			dts_sig_clean := emit.compute_content_hash(strip_dts_source_map_comment(out_text))
			mut sig_buf := strip_dts_source_map_comment(out_text)
			if eres.diagnostics.len > 0 {
				for d in eres.diagnostics {
					sig_buf += '\n(${d.start},${d.length}): ${int(d.category)} ${d.code}: ${d.message}'
				}
			}
			p.dts_signatures[fid] = emit.compute_content_hash(sig_buf)
			if p.options.composite.is_true() && plan.active {
				old_sig := plan.prev_emit_sigs[fid] or { '' }
				same_map := plan.old_decl_map == plan.new_decl_map && !plan.prev_emit_diff_opts[fid]
				if old_sig != '' && dts_sig_clean == old_sig && same_map
					&& p.fsys.file_exists(ef.file_name) {
					skipped_dts = true
					continue
				}
			}
		}
		mut write_failed := false
		mut write_err_msg := ''
		p.fsys.write_file(ef.file_name, out_text) or {
			write_failed = true
			write_err_msg = err.msg()
		}
		if !write_failed && out_text.len > 0 {
			st := p.fsys.stat(ef.file_name)
			if !st.exists || st.size < u64(out_text.len) {
				write_failed = true
				write_err_msg = 'file too large or write truncated'
			}
		}
		if write_failed {
			err_diag := diag.new_diagnostic_by_code(0, '', 0, 0, 5033, ef.file_name,
				write_err_msg)
			p.emit_diagnostics << err_diag
			all_diags << err_diag
			continue
		}
		p.emitted_files << ef
		if fkind == emit.file_emit_dts {
			p.written_dts_files << ef.file_name
		}
	}
}

fn build_relative_build_info_options(opts &tsmod.CompilerOptions, bi_dir string, cmp_opts fs.ComparePathsOptions) map[string]json2.Any {
	mut rel_opts := opts.clone()
	if rel_opts.out_dir != '' {
		rel_opts.out_dir = rel_to_build_info(bi_dir, rel_opts.out_dir, cmp_opts)
	}
	if rel_opts.root_dir != '' {
		rel_opts.root_dir = rel_to_build_info(bi_dir, rel_opts.root_dir, cmp_opts)
	}
	if rel_opts.declaration_dir != '' {
		rel_opts.declaration_dir = rel_to_build_info(bi_dir, rel_opts.declaration_dir, cmp_opts)
	}
	if rel_opts.ts_build_info_file != '' {
		rel_opts.ts_build_info_file = rel_to_build_info(bi_dir, rel_opts.ts_build_info_file,
			cmp_opts)
	}
	if rel_opts.paths_base_path != '' {
		rel_opts.paths_base_path = rel_to_build_info(bi_dir, rel_opts.paths_base_path, cmp_opts)
	}
	return emit.compiler_options_to_build_info_map(&rel_opts)
}

fn (p &Program) build_sem_diags_by_file(sem_diags_src &[]diag.Diagnostic) []emit.BuildInfoSemanticDiagnostic {
	mut diags_by_file := map[int][]emit.BuildInfoDiagnostic{}
	for d in *sem_diags_src {
		fid := int(d.file_id)
		diags_by_file[fid] << emit.BuildInfoDiagnostic{
			file:         0
			no_file:      fid == 0
			pos:          int(d.start)
			end:          int(d.start + d.length)
			code:         i32(d.code)
			category:     int(d.category)
			source:       d.source
			message_text: d.message
		}
	}
	mut sem_diags := []emit.BuildInfoSemanticDiagnostic{}
	for i in 0 .. p.files.len {
		fid := i + 1
		if ds := diags_by_file[fid] {
			sem_diags << emit.BuildInfoSemanticDiagnostic{
				diagnostics: emit.BuildInfoDiagnosticsOfFile{
					file_id:     fid
					diagnostics: ds
				}
			}
		}
	}
	return sem_diags
}

fn (p &Program) build_roots_and_refs() ([]emit.BuildInfoRoot, [][]emit.BuildInfoFileId, []emit.BuildInfoReferenceMapEntry) {
	mut roots := []emit.BuildInfoRoot{}
	mut run_start := 0
	mut run_end := 0
	for i in 0 .. p.files.len {
		fid := i + 1
		if u32(fid) in p.root_file_ids {
			if run_start == 0 {
				run_start = fid
				run_end = fid
			} else if fid == run_end + 1 {
				run_end = fid
			} else {
				roots << emit.BuildInfoRoot{
					start: emit.BuildInfoFileId(run_start)
					end:   if run_end > run_start { emit.BuildInfoFileId(run_end) } else { 0 }
				}
				run_start = fid
				run_end = fid
			}
		}
	}
	if run_start != 0 {
		roots << emit.BuildInfoRoot{
			start: emit.BuildInfoFileId(run_start)
			end:   if run_end > run_start { emit.BuildInfoFileId(run_end) } else { 0 }
		}
	}

	mut file_ids_list := [][]emit.BuildInfoFileId{}
	mut referenced_map := []emit.BuildInfoReferenceMapEntry{}
	mut list_key_to_id := map[string]int{}
	case_sensitive := p.fsys.use_case_sensitive_file_names()
	mut ref_keys := []RefSortEntry{cap: p.file_deps.len}
	for i in 0 .. p.files.len {
		fid := u32(i + 1)
		raw_deps := p.file_deps[fid] or { continue }
		if raw_deps.len == 0 {
			continue
		}
		mut deduped := []emit.BuildInfoFileId{cap: raw_deps.len}
		if raw_deps.len == 1 {
			if raw_deps[0] != fid {
				deduped << emit.BuildInfoFileId(raw_deps[0])
			}
		} else {
			mut sorted_deps := raw_deps.clone()
			sorted_deps.sort()
			mut prev := u32(0)
			for d_id in sorted_deps {
				if d_id != prev && d_id != fid {
					deduped << emit.BuildInfoFileId(d_id)
					prev = d_id
				}
			}
		}
		if deduped.len == 0 {
			continue
		}
		canon := fs.get_canonical_file_name(fs.normalize_path(p.files[i].file_name),
			case_sensitive)
		ref_keys << RefSortEntry{
			canon:   canon
			fid:     fid
			deduped: deduped
		}
	}
	if ref_keys.len > 1 {
		ref_keys.sort(a.canon < b.canon)
	}
	for entry in ref_keys {
		mut key_parts := []string{cap: entry.deduped.len}
		for did in entry.deduped {
			key_parts << '${did}'
		}
		key := key_parts.join(',')
		list_id := list_key_to_id[key] or {
			new_id := file_ids_list.len + 1
			file_ids_list << entry.deduped
			list_key_to_id[key] = new_id
			new_id
		}
		referenced_map << emit.BuildInfoReferenceMapEntry{
			file_id:         emit.BuildInfoFileId(entry.fid)
			file_id_list_id: emit.BuildInfoFileIdListId(list_id)
		}
	}
	return roots, file_ids_list, referenced_map
}

struct RefSortEntry {
	canon   string
	fid     u32
	deduped []emit.BuildInfoFileId
}

fn (p &Program) can_skip_incremental_emit(bi_path string, prev &emit.BuildInfo, sem_diags_src &[]diag.Diagnostic, has_global_or_syntax_error bool) bool {
	if prev.version != emit.kestrel_compiler_version {
		return false
	}
	prev_prog := prev.program or { return false }
	if prev_prog.affected_files_pending_emit.len > 0 || prev_prog.change_file_set.len > 0 {
		return false
	}
	if prev_prog.errors != has_global_or_syntax_error {
		return false
	}
	if prev_prog.file_names.len != p.files.len || prev_prog.file_infos.len != p.files.len {
		return false
	}

	case_sensitive := p.fsys.use_case_sensitive_file_names()
	bi_dir := fs.get_directory_path(bi_path)
	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: case_sensitive
		current_directory:             p.current_dir
	}
	cur_opts := build_relative_build_info_options(&p.options, bi_dir, cmp_opts)
	if cur_opts.len != prev_prog.options.len {
		return false
	}
	for k, v in cur_opts {
		pv := prev_prog.options[k] or { return false }
		if pv.json_str() != v.json_str() {
			return false
		}
	}

	for i, sf in p.files {
		fid := i + 1
		rel_name := if u32(fid) in p.default_lib_files && u32(fid) !in p.replaced_lib_files {
			fs.get_base_file_name(sf.file_name)
		} else {
			rel_to_build_info(bi_dir, sf.file_name, cmp_opts)
		}
		if prev_prog.file_names[i] != rel_name {
			return false
		}
		canon := fs.get_canonical_file_name(fs.normalize_path(sf.file_name), case_sensitive)
		h := p.file_hashes[canon] or { emit.compute_content_hash(sf.text) }
		pfi := prev_prog.file_infos[i]
		if pfi.version != h || pfi.affects_global_scope != file_affects_global_scope(sf) {
			return false
		}
		fmt := p.file_implied_formats[u32(fid)] or { tsmod.ResolutionMode.commonjs }
		if pfi.implied_node_format != fmt {
			return false
		}
	}

	if p.inc_package_jsons.len != prev_prog.package_jsons.len
		|| p.inc_missing_package_jsons.len != prev_prog.missing_package_jsons.len {
		return false
	}
	for i, pj in p.inc_package_jsons {
		if rel_to_build_info(bi_dir, pj, cmp_opts) != prev_prog.package_jsons[i] {
			return false
		}
	}
	for i, mpj in p.inc_missing_package_jsons {
		if rel_to_build_info(bi_dir, mpj, cmp_opts) != prev_prog.missing_package_jsons[i] {
			return false
		}
	}

	roots, file_ids_list, referenced_map := p.build_roots_and_refs()
	if roots.len != prev_prog.root.len {
		return false
	}
	for i, r in roots {
		pr := prev_prog.root[i]
		if r.start != pr.start || r.end != pr.end || r.non_incremental != pr.non_incremental {
			return false
		}
	}
	if file_ids_list.len != prev_prog.file_ids_list.len
		|| referenced_map.len != prev_prog.referenced_map.len {
		return false
	}
	for i, list in file_ids_list {
		if list != prev_prog.file_ids_list[i] {
			return false
		}
	}
	for i, entry in referenced_map {
		pe := prev_prog.referenced_map[i]
		if entry.file_id != pe.file_id || entry.file_id_list_id != pe.file_id_list_id {
			return false
		}
	}

	sem_diags := p.build_sem_diags_by_file(sem_diags_src)
	if sem_diags.len != prev_prog.semantic_diagnostics_per_file.len {
		return false
	}
	for i, sd in sem_diags {
		psd := prev_prog.semantic_diagnostics_per_file[i]
		if sd.file_id != psd.file_id {
			return false
		}
		if d := sd.diagnostics {
			pd := psd.diagnostics or { return false }
			if d.file_id != pd.file_id || d.diagnostics.len != pd.diagnostics.len {
				return false
			}
			for j, dd in d.diagnostics {
				pdd := pd.diagnostics[j]
				if dd.file != pdd.file || dd.pos != pdd.pos || dd.end != pdd.end
					|| dd.code != pdd.code || dd.category != pdd.category
					|| dd.message_text != pdd.message_text {
					return false
				}
			}
		} else if _ := psd.diagnostics {
			return false
		}
	}

	for sf in p.files {
		if sf.is_declaration_file {
			continue
		}
		paths := emit.get_output_paths_for_source_file(sf.file_name, &p.options,
			p.common_source_dir)
		if !p.options.emit_declaration_only.is_true() && paths.js_file_path != ''
			&& !p.fsys.file_exists(paths.js_file_path) {
			return false
		}
		if paths.source_map_file_path != '' && !p.fsys.file_exists(paths.source_map_file_path) {
			return false
		}
		if paths.declaration_file_path != '' && !p.fsys.file_exists(paths.declaration_file_path) {
			return false
		}
		if paths.declaration_map_file_path != ''
			&& !p.fsys.file_exists(paths.declaration_map_file_path) {
			return false
		}
	}

	return true
}

fn (p &Program) build_incremental_info(bi_path string, prev_build_info ?emit.BuildInfo, sem_diags_src &[]diag.Diagnostic, has_global_or_syntax_error bool) emit.BuildInfo {
	mut file_names := []string{cap: p.files.len}
	mut file_infos := []emit.BuildInfoFileInfo{cap: p.files.len}
	case_sensitive := p.fsys.use_case_sensitive_file_names()
	bi_dir := fs.get_directory_path(bi_path)
	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: case_sensitive
		current_directory:             p.current_dir
	}
	mut prev_sigs := map[string]string{}
	if prev := prev_build_info {
		if prev_prog := prev.program {
			for i, fname in prev_prog.file_names {
				if i < prev_prog.file_infos.len {
					pfi := prev_prog.file_infos[i]
					if pfi.signature != '' && pfi.signature != pfi.version {
						prev_sigs[fname + '\x00' + pfi.version] = pfi.signature
					}
				}
			}
		}
	}
	for i, sf in p.files {
		fid := i + 1
		rel_name := if u32(fid) in p.default_lib_files && u32(fid) !in p.replaced_lib_files {
			fs.get_base_file_name(sf.file_name)
		} else {
			rel_to_build_info(bi_dir, sf.file_name, cmp_opts)
		}
		file_names << rel_name
		canon := fs.get_canonical_file_name(fs.normalize_path(sf.file_name), case_sensitive)
		h := p.file_hashes[canon] or { emit.compute_content_hash(sf.text) }
		sig := p.dts_signatures[u32(fid)] or {
			prev_sigs[rel_name + '\x00' + h] or { h }
		}
		fmt := p.file_implied_formats[u32(fid)] or { tsmod.ResolutionMode.commonjs }
		file_infos << emit.BuildInfoFileInfo{
			version:              h
			signature:            sig
			affects_global_scope: file_affects_global_scope(sf)
			implied_node_format:  fmt
		}
	}

	roots, file_ids_list, referenced_map := p.build_roots_and_refs()
	sem_diags := p.build_sem_diags_by_file(sem_diags_src)

	mut latest_dts := ''
	if p.options.composite.is_true() {
		if p.written_dts_files.len > 0 {
			latest_dts = rel_to_build_info(bi_dir, p.written_dts_files[p.written_dts_files.len - 1],
				cmp_opts)
		} else if prev := prev_build_info {
			if prev_prog := prev.program {
				latest_dts = prev_prog.latest_changed_dts_file
			}
		}
	}

	mut pkg_jsons := []string{cap: p.inc_package_jsons.len}
	for pj in p.inc_package_jsons {
		pkg_jsons << rel_to_build_info(bi_dir, pj, cmp_opts)
	}
	mut miss_pkg_jsons := []string{cap: p.inc_missing_package_jsons.len}
	for mpj in p.inc_missing_package_jsons {
		miss_pkg_jsons << rel_to_build_info(bi_dir, mpj, cmp_opts)
	}

	return emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			file_names:                    file_names
			file_infos:                    file_infos
			root:                          roots
			package_jsons:                 pkg_jsons
			missing_package_jsons:         miss_pkg_jsons
			options:                       build_relative_build_info_options(&p.options, bi_dir, cmp_opts)
			file_ids_list:                 file_ids_list
			referenced_map:                referenced_map
			semantic_diagnostics_per_file: sem_diags
			latest_changed_dts_file:       latest_dts
			errors:                        has_global_or_syntax_error
		}
	}
}

fn (mut p Program) finalize_diagnostics(mut sorted []diag.Diagnostic) {
	if sorted.len <= 1 {
		p.all_diagnostics = sorted
		return
	}
	mut all_seq := true
	for i, sf in p.files {
		if sf.file_id != mem.FileId(i + 1) {
			all_seq = false
			break
		}
	}
	mut file_order := map[u32]int{}
	if !all_seq {
		for i, sf in p.files {
			file_order[u32(sf.file_id)] = i
		}
	}
	diag.sort_diagnostics(mut sorted, file_order)
	// Linear-time deduplication over sorted diagnostics (duplicates are adjacent per (file_id, start))
	mut out := []diag.Diagnostic{cap: sorted.len}
	for d in sorted {
		mut dup := false
		for idx := out.len - 1; idx >= 0; idx-- {
			prev := out[idx]
			if prev.file_id != d.file_id || prev.start != d.start {
				break
			}
			if diag.equal_diagnostics(&prev, &d) {
				dup = true
				break
			}
		}
		if !dup {
			out << d
		}
	}
	p.all_diagnostics = out
}

// get_source_file returns the parsed SourceFileData matching `file_name`, if present in the program.
pub fn (p &Program) get_source_file(file_name string) ?&ast.SourceFileData {
	norm := if needs_path_norm(file_name) { fs.normalize_path(file_name) } else { file_name }
	canon := if p.fsys.use_case_sensitive_file_names() {
		norm
	} else {
		fs.get_canonical_file_name(norm, false)
	}
	if idx := p.file_by_path[canon] {
		return p.files[idx]
	}
	return none
}

// release_non_pretty_source_texts frees sf.text (preserving line_map and text_len_cached)
// across all source files eligible for text release under non-pretty --noEmit mode.
pub fn (mut p Program) release_non_pretty_source_texts(include_comment_directives bool) {
	p.release_non_pretty_source_texts_ex(include_comment_directives, false)
}

fn (mut p Program) release_non_pretty_source_texts_ex(include_comment_directives bool, allow_pretty bool) {
	if !isnil(p.file_cache) || !p.options.no_emit.is_true()
		|| (p.options.pretty.is_true() && !allow_pretty) {
		return
	}
	for i, mut sf in p.files {
		if sf.text.len == 0 || sf.is_js() {
			continue
		}
		if !include_comment_directives && sf.comment_directives.len > 0 {
			continue
		}
		mut bf := if i < p.bound_files.len {
			p.bound_files[i]
		} else {
			unsafe { &binder.BoundFile(nil) }
		}
		if sf.parse_diagnostics.len > 0 || sf.js_diagnostics.len > 0
			|| sf.jsdoc_diagnostics.len > 0
			|| (!isnil(bf) && bf.bind_diagnostics.len > 0) {
			continue
		}
		release_text_safely(mut sf, mut bf, false, p.is_os_fs)
	}
}

// release_checked_file frees AST/BoundFile/text buffers for a verified leaf external module
// after its final typecheck pass completes, keeping line_map/file_name for diagnostics.
// Thread-safe when called at most once per distinct file index `fi` after checking finishes `fi`.
pub fn (mut p Program) release_checked_file(fi int) {
	if fi < 0 || fi >= p.leaf_release_allowed.len || !p.leaf_release_allowed[fi] {
		return
	}
	if fi < p.bound_files.len {
		mut bf := p.bound_files[fi]
		if !isnil(bf) {
			bf.free()
		}
	}
	if fi < p.files.len {
		mut sf := p.files[fi]
		if !isnil(sf) && !sf.tree_freed {
			can_clear := p.is_os_fs && unsafe { sf.text.str != fallback_minimal_lib_dts.str }
			sf.free_post_check_leaf(can_clear)
		}
	}
}

// free releases all unmanaged AST/Binder/VFS/Resolver buffers owned by this Program.
pub fn (mut p Program) free() {
	if p.owns_atoms {
		for mut bf in p.bound_files {
			if !isnil(bf) {
				bf.free()
			}
		}
		for mut sf in p.files {
			if !isnil(sf) {
				sf.free()
			}
		}
		if !isnil(p.atoms) {
			p.atoms.free()
			p.atoms = unsafe { nil }
		}
	}
	if p.owns_dir_cache && !isnil(p.dir_cache) {
		p.dir_cache.free()
	}
	if !isnil(p.resolver) {
		p.resolver.clear_caches()
	}
	unsafe {
		p.file_by_path.free()
		p.resolved_imports.free()
		p.default_lib_files.free()
		p.replaced_lib_files.free()
		p.root_file_ids.free()
		p.file_implied_formats.free()
		p.file_deps.free()
		p.file_hashes.free()
		p.dts_signatures.free()
		p.files.free()
		p.bound_files.free()
		if p.leaf_release_allowed.cap > 0 {
			p.leaf_release_allowed.free()
			p.leaf_release_allowed = []bool{}
		}
		if !isnil(p.scc_release_plan) {
			p.scc_release_plan.free()
			$if !gcboehm ? {
				free(p.scc_release_plan)
			}
			p.scc_release_plan = unsafe { nil }
		}
		if p.elided_side_effect_locs.cap > 0 {
			p.elided_side_effect_locs.free()
			p.elided_side_effect_locs = []u64{}
		}
	}
}
