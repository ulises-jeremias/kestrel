module program

import fs
import mem
import module as tsmod
import os
import sync
import sync.stdatomic

$if linux && !freestanding && !syscalls {
	#include <fcntl.h>
	#include <sys/syscall.h>
	#include <unistd.h>

	fn C.openat(dirfd int, pathname &char, flags int, ...int) int
	fn C.read(int, voidptr, u32) int
	fn C.close(int) int
	fn C.syscall(number i64, args ...voidptr) i64
}

const vfs_cache_shards = 64
const vfs_shard_mask = u32(vfs_cache_shards - 1)
const vfs_kind_missing = u8(1)
const vfs_kind_file = u8(2)
const vfs_kind_dir = u8(3)
const vfs_kind_not_file = u8(4)
const vfs_kind_not_dir = u8(5)
const vfs_kind_symlink = u8(6)
const vfs_kind_sym_file = u8(7)
const vfs_kind_sym_dir = u8(8)
const vfs_kind_sym_broken = u8(9)

@[inline]
fn vfs_kind_is_dir(k u8) bool {
	return k == vfs_kind_dir || k == vfs_kind_sym_dir
}

@[inline]
fn vfs_kind_is_file(k u8) bool {
	return k == vfs_kind_file || k == vfs_kind_sym_file
}

@[inline]
fn vfs_kind_matches(k u8, want_dir bool) bool {
	return if want_dir { vfs_kind_is_dir(k) } else { vfs_kind_is_file(k) }
}

const vfs_dt_unknown = u8(0)
const vfs_dt_dir = u8(4)
const vfs_dt_reg = u8(8)
const vfs_dt_lnk = u8(10)

struct UnmanagedDirView {
	ptr &u8 = unsafe { nil }
	len u32
}

struct UnmanagedStrSlot {
mut:
	hash    u64
	ptr     &u8 = unsafe { nil }
	dir_idx u32
	len     u16
	val     u8
}

// UnmanagedStrU8Map is an open-addressed string -> u8 hash table backed by C.calloc
// and non-moving 64 KiB string arena chunks so VFS path caches incur zero text realloc/memcpy
// and zero GC pointer scanning.
struct UnmanagedStrU8Map {
mut:
	slots        []UnmanagedStrSlot
	arena_chunks [][]u8
	dir_views    []UnmanagedDirView
	chunk_pos    int
	mask         u32
	len          int
	grow         int
}

@[ignore_overflow; inline; noalloc]
fn hash_bytes_64(ptr &u8, n int) u64 {
	mut h := u64(0xcbf29ce484222325)
	mut i := 0
	unsafe {
		for i + 8 <= n {
			w := u64(ptr[i]) | (u64(ptr[i + 1]) << 8) | (u64(ptr[i + 2]) << 16) | (u64(ptr[i + 3]) << 24) | (u64(ptr[i + 4]) << 32) | (u64(ptr[i + 5]) << 40) | (u64(ptr[i + 6]) << 48) | (u64(ptr[i + 7]) << 56)
			h ^= w
			h *= u64(0x9e3779b97f4a7c15)
			h ^= h >> 29
			i += 8
		}
		for i < n {
			h ^= u64(ptr[i])
			h *= u64(0x100000001b3)
			i++
		}
	}
	h ^= h >> 33
	h *= u64(0xff51afd7ed558ccd)
	h ^= h >> 33
	return h | u64(1)
}

@[ignore_overflow; inline; noalloc]
fn hash_dir_prefix_64(dir_ptr &u8, dir_len int) (u64, int) {
	mut h := u64(0xcbf29ce484222325)
	mut i := 0
	unsafe {
		for i + 8 <= dir_len {
			w := u64(dir_ptr[i]) | (u64(dir_ptr[i + 1]) << 8) | (u64(dir_ptr[i + 2]) << 16) | (u64(dir_ptr[i + 3]) << 24) | (u64(dir_ptr[i + 4]) << 32) | (u64(dir_ptr[i + 5]) << 40) | (u64(dir_ptr[i + 6]) << 48) | (u64(dir_ptr[i + 7]) << 56)
			h ^= w
			h *= u64(0x9e3779b97f4a7c15)
			h ^= h >> 29
			i += 8
		}
	}
	return h, i
}

@[ignore_overflow; inline; noalloc]
fn hash_joined_bytes_with_prefix_64(prefix_h u64, prefix_i int, dir_ptr &u8, dir_len int, has_sep bool, name_ptr &u8, name_len int) u64 {
	name_start := dir_len + (if has_sep { 0 } else { 1 })
	full_len := name_start + name_len
	mut h := prefix_h
	mut i := prefix_i
	unsafe {
		if i + 8 <= full_len && i < name_start {
			mut w := u64(0)
			for k in 0 .. 8 {
				vp := i + k
				b := if vp < dir_len {
					dir_ptr[vp]
				} else if !has_sep && vp == dir_len {
					u8(`/`)
				} else {
					name_ptr[vp - name_start]
				}
				w |= u64(b) << (k * 8)
			}
			h ^= w
			h *= u64(0x9e3779b97f4a7c15)
			h ^= h >> 29
			i += 8
		}
		if i >= name_start {
			mut j := i - name_start
			for j + 8 <= name_len {
				w := u64(name_ptr[j]) | (u64(name_ptr[j + 1]) << 8) | (u64(name_ptr[j + 2]) << 16) | (u64(name_ptr[j + 3]) << 24) | (u64(name_ptr[j + 4]) << 32) | (u64(name_ptr[j + 5]) << 40) | (u64(name_ptr[j + 6]) << 48) | (u64(name_ptr[j + 7]) << 56)
				h ^= w
				h *= u64(0x9e3779b97f4a7c15)
				h ^= h >> 29
				j += 8
			}
			i = name_start + j
		}
		for i < full_len {
			b := if i < dir_len {
				dir_ptr[i]
			} else if !has_sep && i == dir_len {
				u8(`/`)
			} else {
				name_ptr[i - name_start]
			}
			h ^= u64(b)
			h *= u64(0x100000001b3)
			i++
		}
	}
	h ^= h >> 33
	h *= u64(0xff51afd7ed558ccd)
	h ^= h >> 33
	return h | u64(1)
}

@[ignore_overflow; inline; noalloc]
fn hash_joined_bytes_64(dir_ptr &u8, dir_len int, has_sep bool, name_ptr &u8, name_len int) u64 {
	prefix_h, prefix_i := hash_dir_prefix_64(dir_ptr, dir_len)
	return hash_joined_bytes_with_prefix_64(prefix_h, prefix_i, dir_ptr, dir_len, has_sep,
		name_ptr, name_len)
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

@[direct_array_access; inline]
fn (mut m UnmanagedStrU8Map) arena_alloc_bytes(need int) &u8 {
	if m.arena_chunks.len == 0 || m.chunk_pos + need > m.arena_chunks[m.arena_chunks.len - 1].len {
		base_sz := if m.arena_chunks.len == 0 {
			2048
		} else {
			prev := m.arena_chunks[m.arena_chunks.len - 1].len
			if prev < 32768 {
				prev * 2
			} else {
				65536
			}
		}
		cap_sz := if need > base_sz { need } else { base_sz }
		mut chunk := []u8{}
		$if !gcboehm ? {
			chunk = mem.make_unmanaged_array_raw[u8](cap_sz, cap_sz)
		} $else {
			chunk = []u8{len: cap_sz}
		}
		m.arena_chunks << chunk
		m.chunk_pos = need
		return unsafe { &u8(chunk.data) }
	}
	off := m.chunk_pos
	m.chunk_pos = off + need
	return unsafe { &u8(m.arena_chunks[m.arena_chunks.len - 1].data) + off }
}

@[direct_array_access; inline]
fn slot_matches_key(dir_views []UnmanagedDirView, s UnmanagedStrSlot, key string) bool {
	if s.dir_idx == 0 {
		return int(s.len) == key.len && unsafe { mem.mem_eq_simd(s.ptr, key.str, key.len) }
	}
	dv := dir_views[s.dir_idx - 1]
	dv_is_root := dv.len == 1 && unsafe { dv.ptr[0] == `/` }
	n_off := int(dv.len) + (if dv_is_root { 0 } else { 1 })
	if key.len != n_off + int(s.len) {
		return false
	}
	if !dv_is_root && unsafe { key.str[int(dv.len)] != `/` } {
		return false
	}
	return unsafe {
		mem.mem_eq_simd(key.str + n_off, s.ptr, int(s.len))
			&& mem.mem_eq_simd(key.str, dv.ptr, int(dv.len))
	}
}

@[direct_array_access; inline]
fn (m &UnmanagedStrU8Map) get_with_hash(key string, h u64) u8 {
	if m.slots.len == 0 || key.len == 0 || key.len > 65535 {
		return 0
	}
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			return 0
		}
		if s.hash == h && slot_matches_key(m.dir_views, s, key) {
			return s.val
		}
		idx = (idx + 1) & m.mask
	}
	return 0
}

@[direct_array_access; inline]
fn (m &UnmanagedStrU8Map) get_with_split_hash(norm string, parent_len int, h u64) u8 {
	if m.slots.len == 0 || norm.len == 0 || norm.len > 65535 {
		return 0
	}
	base_off := if parent_len == 1 && norm[0] == `/` { 1 } else { parent_len + 1 }
	if base_off >= norm.len {
		return m.get_with_hash(norm, h)
	}
	base_len := norm.len - base_off
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			return 0
		}
		if s.hash == h {
			if s.dir_idx == 0 {
				if int(s.len) == norm.len
					&& unsafe { mem.mem_eq_simd(s.ptr, norm.str, norm.len) } {
					return s.val
				}
			} else if int(s.len) == base_len {
				unsafe {
					if mem.mem_eq_simd(s.ptr, norm.str + base_off, base_len) {
						dv := m.dir_views[s.dir_idx - 1]
						if dv.len == u32(parent_len)
							&& mem.mem_eq_simd(dv.ptr, norm.str, parent_len) {
							return s.val
						}
					}
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
	return 0
}

@[direct_array_access]
fn (m &UnmanagedStrU8Map) get(key string) u8 {
	if m.slots.len == 0 || key.len == 0 {
		return 0
	}
	return m.get_with_hash(key, hash_bytes_64(key.str, key.len))
}

@[direct_array_access]
fn (mut m UnmanagedStrU8Map) set(key string, val u8) {
	if key.len == 0 {
		return
	}
	m.set_with_hash(key, hash_bytes_64(key.str, key.len), val)
}

@[direct_array_access]
fn (mut m UnmanagedStrU8Map) set_with_hash(key string, h u64, val u8) {
	if key.len == 0 || key.len > 65535 {
		return
	}
	if m.slots.len == 0 {
		m.rehash(64)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len * 2)
	}
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			dst := m.arena_alloc_bytes(key.len)
			unsafe {
				if key.len <= 24 {
					for ki in 0 .. key.len {
						dst[ki] = key[ki]
					}
				} else {
					C.memcpy(dst, key.str, key.len)
				}
			}
			m.slots[idx] = UnmanagedStrSlot{
				hash:    h
				ptr:     dst
				dir_idx: 0
				len:     u16(key.len)
				val:     val
			}
			m.len++
			return
		}
		if s.hash == h && slot_matches_key(m.dir_views, s, key) {
			m.slots[idx].val = val
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access]
fn (m &UnmanagedStrU8Map) find_dir_view_idx(dir string) u32 {
	eff_len := if dir.len > 1 && dir[dir.len - 1] == `/` { dir.len - 1 } else { dir.len }
	if eff_len <= 0 || m.dir_views.len == 0 {
		return 0
	}
	for i := m.dir_views.len - 1; i >= 0; i-- {
		dv := m.dir_views[i]
		if int(dv.len) == eff_len && unsafe { mem.mem_eq_simd(dv.ptr, dir.str, eff_len) } {
			return u32(i + 1)
		}
	}
	return 0
}

@[direct_array_access]
fn (mut m UnmanagedStrU8Map) intern_dir_view(dir string) u32 {
	eff_len := if dir.len > 1 && dir[dir.len - 1] == `/` { dir.len - 1 } else { dir.len }
	if eff_len <= 0 || eff_len > 65535 {
		return 0
	}
	existing := m.find_dir_view_idx(dir)
	if existing != 0 {
		return existing
	}
	dst := m.arena_alloc_bytes(eff_len)
	unsafe {
		if eff_len <= 24 {
			for i in 0 .. eff_len {
				dst[i] = dir[i]
			}
		} else {
			C.memcpy(dst, dir.str, eff_len)
		}
	}
	if m.dir_views.len >= m.dir_views.cap {
		new_cap := if m.dir_views.cap == 0 { 16 } else { m.dir_views.cap * 2 }
		mut next := mem.make_unmanaged_array_raw[UnmanagedDirView](new_cap, m.dir_views.len)
		if m.dir_views.len > 0 {
			unsafe {
				C.memcpy(next.data, m.dir_views.data, uint(m.dir_views.len) * uint(sizeof(UnmanagedDirView)))
			}
		}
		if m.dir_views.cap > 0 {
			mem.free_unmanaged_array(mut m.dir_views)
		}
		m.dir_views = next
	}
	unsafe {
		idx := m.dir_views.len
		m.dir_views.len = idx + 1
		m.dir_views[idx] = UnmanagedDirView{
			ptr: dst
			len: u32(eff_len)
		}
		return u32(idx + 1)
	}
}

@[direct_array_access; inline]
fn (mut m UnmanagedStrU8Map) set_joined_with_dir_idx(dir string, dir_idx u32, has_sep bool, prefix_h u64, prefix_i int, name_ptr &u8, name_len int, val u8) {
	if dir == '' || name_len == 0 || name_len > 65535 || dir_idx == 0 {
		return
	}
	h := hash_joined_bytes_with_prefix_64(prefix_h, prefix_i, dir.str, dir.len, has_sep,
		name_ptr, name_len)
	if m.slots.len == 0 {
		m.rehash(64)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len * 2)
	}
	eff_dir_len := if has_sep && dir.len > 1 { dir.len - 1 } else { dir.len }
	full_len := eff_dir_len + (if eff_dir_len == 1 && dir[0] == `/` { 0 } else { 1 }) + name_len
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			dst := m.arena_alloc_bytes(name_len)
			unsafe {
				if name_len <= 24 {
					for ni in 0 .. name_len {
						dst[ni] = name_ptr[ni]
					}
				} else {
					C.memcpy(dst, name_ptr, name_len)
				}
			}
			m.slots[idx] = UnmanagedStrSlot{
				hash:    h
				ptr:     dst
				dir_idx: dir_idx
				len:     u16(name_len)
				val:     val
			}
			m.len++
			return
		}
		if s.hash == h {
			if s.dir_idx == dir_idx {
				if int(s.len) == name_len && unsafe { mem.mem_eq_simd(s.ptr, name_ptr, name_len) } {
					m.slots[idx].val = val
					return
				}
			} else if s.dir_idx == 0 {
				if int(s.len) == full_len {
					unsafe {
						base := s.ptr
						if mem.mem_eq_simd(base, dir.str, dir.len) {
							sep_ok := if has_sep { true } else { base[dir.len] == `/` }
							if sep_ok {
								n_off := dir.len + (if has_sep { 0 } else { 1 })
								if mem.mem_eq_simd(base + n_off, name_ptr, name_len) {
									m.slots[idx].val = val
									return
								}
							}
						}
					}
				}
			} else if int(s.len) == name_len {
				dv := m.dir_views[s.dir_idx - 1]
				if int(dv.len) == eff_dir_len && unsafe {
					mem.mem_eq_simd(s.ptr, name_ptr, name_len)
						&& mem.mem_eq_simd(dv.ptr, dir.str, eff_dir_len)
				} {
					m.slots[idx].val = val
					return
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access]
fn (mut m UnmanagedStrU8Map) set_symlink_joined_with_dir_idx(dir string, dir_idx u32, has_sep bool, prefix_h u64, prefix_i int, name_ptr &u8, name_len int) {
	if dir == '' || name_len == 0 || name_len > 65535 || dir_idx == 0 {
		return
	}
	h := hash_joined_bytes_with_prefix_64(prefix_h, prefix_i, dir.str, dir.len, has_sep,
		name_ptr, name_len)
	if m.slots.len == 0 {
		m.rehash(64)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len * 2)
	}
	eff_dir_len := if has_sep && dir.len > 1 { dir.len - 1 } else { dir.len }
	full_len := eff_dir_len + (if eff_dir_len == 1 && dir[0] == `/` { 0 } else { 1 }) + name_len
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			dst := m.arena_alloc_bytes(name_len)
			unsafe {
				if name_len <= 24 {
					for ni in 0 .. name_len {
						dst[ni] = name_ptr[ni]
					}
				} else {
					C.memcpy(dst, name_ptr, name_len)
				}
			}
			m.slots[idx] = UnmanagedStrSlot{
				hash:    h
				ptr:     dst
				dir_idx: dir_idx
				len:     u16(name_len)
				val:     vfs_kind_symlink
			}
			m.len++
			return
		}
		if s.hash == h {
			mut matched := false
			if s.dir_idx == dir_idx {
				matched = int(s.len) == name_len
					&& unsafe { mem.mem_eq_simd(s.ptr, name_ptr, name_len) }
			} else if s.dir_idx == 0 {
				if int(s.len) == full_len {
					unsafe {
						base := s.ptr
						if mem.mem_eq_simd(base, dir.str, dir.len) {
							sep_ok := if has_sep { true } else { base[dir.len] == `/` }
							if sep_ok {
								n_off := dir.len + (if has_sep { 0 } else { 1 })
								matched = mem.mem_eq_simd(base + n_off, name_ptr, name_len)
							}
						}
					}
				}
			} else if int(s.len) == name_len {
				dv := m.dir_views[s.dir_idx - 1]
				matched = int(dv.len) == eff_dir_len && unsafe {
					mem.mem_eq_simd(s.ptr, name_ptr, name_len)
						&& mem.mem_eq_simd(dv.ptr, dir.str, eff_dir_len)
				}
			}
			if matched {
				m.slots[idx].val = if s.val == vfs_kind_dir {
					vfs_kind_sym_dir
				} else if s.val == vfs_kind_file {
					vfs_kind_sym_file
				} else {
					vfs_kind_symlink
				}
				return
			}
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access; inline]
fn (mut m UnmanagedStrU8Map) set_joined_hashed(dir string, has_sep bool, h u64, name_ptr &u8, name_len int, val u8) {
	full_len := dir.len + (if has_sep { 0 } else { 1 }) + name_len
	if full_len > 65535 {
		return
	}
	if m.slots.len == 0 {
		m.rehash(64)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len * 2)
	}
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			dst := m.arena_alloc_bytes(full_len)
			unsafe {
				if dir.len <= 24 {
					for di in 0 .. dir.len {
						dst[di] = dir[di]
					}
				} else {
					C.memcpy(dst, dir.str, dir.len)
				}
				mut p := dir.len
				if !has_sep {
					dst[p] = `/`
					p++
				}
				if name_len <= 24 {
					ndst := dst + p
					for ni in 0 .. name_len {
						ndst[ni] = name_ptr[ni]
					}
				} else {
					C.memcpy(dst + p, name_ptr, name_len)
				}
			}
			m.slots[idx] = UnmanagedStrSlot{
				hash:    h
				ptr:     dst
				dir_idx: 0
				len:     u16(full_len)
				val:     val
			}
			m.len++
			return
		}
		if s.hash == h && s.dir_idx == 0 && int(s.len) == full_len {
			unsafe {
				base := s.ptr
				if mem.mem_eq_simd(base, dir.str, dir.len) {
					sep_ok := if has_sep { true } else { base[dir.len] == `/` }
					if sep_ok {
						n_off := dir.len + (if has_sep { 0 } else { 1 })
						if mem.mem_eq_simd(base + n_off, name_ptr, name_len) {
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

@[direct_array_access; inline]
fn (mut m UnmanagedStrU8Map) set_joined_with_prefix(dir string, has_sep bool, prefix_h u64, prefix_i int, name_ptr &u8, name_len int, val u8) {
	if dir == '' || name_len == 0 {
		return
	}
	h := hash_joined_bytes_with_prefix_64(prefix_h, prefix_i, dir.str, dir.len, has_sep,
		name_ptr, name_len)
	m.set_joined_hashed(dir, has_sep, h, name_ptr, name_len, val)
}

@[direct_array_access]
fn (mut m UnmanagedStrU8Map) set_joined(dir string, name_ptr &u8, name_len int, val u8) {
	if dir == '' || name_len == 0 {
		return
	}
	has_sep := dir[dir.len - 1] == `/`
	h := hash_joined_bytes_64(dir.str, dir.len, has_sep, name_ptr, name_len)
	m.set_joined_hashed(dir, has_sep, h, name_ptr, name_len, val)
}

fn (mut m UnmanagedStrU8Map) reserve_additional(add int, est_entry_len int) {
	if add <= 0 {
		return
	}
	want_entries := m.len + add
	if m.slots.len == 0 || want_entries > m.grow {
		mut cap := if m.slots.len > 64 { m.slots.len } else { 64 }
		target := want_entries + (want_entries >> 1) + 16
		for cap < target {
			cap <<= 1
		}
		if cap > m.slots.len {
			m.rehash(cap)
		}
	}
	if est_entry_len > 0 {
		need_bytes := add * est_entry_len
		if m.arena_chunks.len == 0 || m.chunk_pos + need_bytes > m.arena_chunks[m.arena_chunks.len - 1].len {
			base_sz := if m.arena_chunks.len == 0 {
				2048
			} else {
				prev := m.arena_chunks[m.arena_chunks.len - 1].len
				if prev < 32768 {
					prev * 2
				} else {
					65536
				}
			}
			capped_need := if need_bytes > 65536 { 65536 } else { need_bytes }
			cap_sz := if capped_need > base_sz { capped_need } else { base_sz }
			mut chunk := []u8{}
			$if !gcboehm ? {
				chunk = mem.make_unmanaged_array_raw[u8](cap_sz, cap_sz)
			} $else {
				chunk = []u8{len: cap_sz}
			}
			m.arena_chunks << chunk
			m.chunk_pos = 0
		}
	}
}

fn (mut m UnmanagedStrU8Map) clear() {
	mem.free_unmanaged_array(mut m.slots)
	if m.dir_views.cap > 0 {
		mem.free_unmanaged_array(mut m.dir_views)
	}
	$if !gcboehm ? {
		for i in 0 .. m.arena_chunks.len {
			mem.free_unmanaged_array(mut m.arena_chunks[i])
		}
		unsafe {
			(&array(voidptr(&m.arena_chunks))).free()
		}
	}
	m.arena_chunks = [][]u8{}
	m.dir_views = []UnmanagedDirView{}
	m.chunk_pos = 0
	m.mask = 0
	m.len = 0
	m.grow = 0
}

struct UnmanagedStrI32Slot {
mut:
	hash u64
	off  u32
	len  u32
	val  i32
}

// UnmanagedStrI32Map maps string -> i32 in C-heap memory with zero Boehm GC allocations.
// A stored slot has `hash != 0`; `get_or` returns `missing_val` when absent.
struct UnmanagedStrI32Map {
mut:
	slots      []UnmanagedStrI32Slot
	text_arena []u8
	mask       u32
	len        int
	grow       int
}

@[direct_array_access]
fn (mut m UnmanagedStrI32Map) rehash(new_cap int) {
	mut old := unsafe { m.slots }
	mut next := mem.make_unmanaged_array[UnmanagedStrI32Slot](new_cap, new_cap)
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
fn (mut m UnmanagedStrI32Map) reserve(entries int) {
	mut cap := 64
	target := entries + (entries >> 1) + 16
	for cap < target {
		cap <<= 1
	}
	if cap > m.slots.len {
		m.rehash(cap)
	}
	want_arena := if entries * 64 < 4096 {
		4096
	} else if entries * 64 > 1048576 {
		1048576
	} else {
		entries * 64
	}
	if want_arena > m.text_arena.cap {
		mem.grow_unmanaged_array_raw(mut m.text_arena, want_arena)
	}
}

@[direct_array_access]
fn (m &UnmanagedStrI32Map) get_or(key string, missing_val i32) i32 {
	if m.slots.len == 0 {
		return missing_val
	}
	h := hash_bytes_64(key.str, key.len)
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			return missing_val
		}
		if s.hash == h && s.len == u32(key.len) {
			unsafe {
				if key == '' || mem.mem_eq_simd(&m.text_arena[s.off], key.str, key.len) {
					return s.val
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
	return missing_val
}

@[direct_array_access]
fn (mut m UnmanagedStrI32Map) set(key string, val i32) {
	if m.slots.len == 0 {
		m.rehash(64)
		if m.text_arena.cap < 1024 {
			mem.grow_unmanaged_array_raw(mut m.text_arena, 1024)
		}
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
				mem.grow_unmanaged_array_raw(mut m.text_arena, need)
			}
			unsafe {
				if key != '' {
					C.memcpy(&m.text_arena[off], key.str, key.len)
				}
				m.text_arena.len = need
			}
			m.slots[idx] = UnmanagedStrI32Slot{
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
				if key == '' || C.memcmp(&m.text_arena[s.off], key.str, key.len) == 0 {
					m.slots[idx].val = val
					return
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
}

// insert_if_absent inserts `val` if `key` is not present and returns true when inserted.
@[direct_array_access]
fn (mut m UnmanagedStrI32Map) insert_if_absent(key string, val i32) bool {
	if m.slots.len == 0 {
		m.rehash(64)
		if m.text_arena.cap < 1024 {
			mem.grow_unmanaged_array_raw(mut m.text_arena, 1024)
		}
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
				mem.grow_unmanaged_array_raw(mut m.text_arena, need)
			}
			unsafe {
				if key != '' {
					C.memcpy(&m.text_arena[off], key.str, key.len)
				}
				m.text_arena.len = need
			}
			m.slots[idx] = UnmanagedStrI32Slot{
				hash: h
				off:  off
				len:  u32(key.len)
				val:  val
			}
			m.len++
			return true
		}
		if s.hash == h && s.len == u32(key.len) {
			unsafe {
				if key == '' || C.memcmp(&m.text_arena[s.off], key.str, key.len) == 0 {
					return false
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

fn (m &UnmanagedStrI32Map) clone_unmanaged() UnmanagedStrI32Map {
	if m.slots.len == 0 {
		return UnmanagedStrI32Map{}
	}
	mut next_slots := mem.make_unmanaged_array[UnmanagedStrI32Slot](m.slots.len, m.slots.len)
	unsafe {
		C.memcpy(next_slots.data, m.slots.data, uint(m.slots.len) * sizeof(UnmanagedStrI32Slot))
	}
	mut next_arena := []u8{}
	if m.text_arena.len > 0 {
		next_arena = mem.make_unmanaged_array[u8](m.text_arena.len, m.text_arena.len)
		unsafe {
			C.memcpy(next_arena.data, m.text_arena.data, uint(m.text_arena.len))
		}
	}
	return UnmanagedStrI32Map{
		slots:      next_slots
		text_arena: next_arena
		mask:       m.mask
		len:        m.len
		grow:       m.grow
	}
}

fn (mut m UnmanagedStrI32Map) clear() {
	mem.free_unmanaged_array(mut m.slots)
	mem.free_unmanaged_array(mut m.text_arena)
	m.mask = 0
	m.len = 0
	m.grow = 0
}

struct UnmanagedPtrStrSlot {
mut:
	hash u64
	ptr  &u8 = unsafe { nil }
	len  u32
}

// UnmanagedPtrStrU8Set is a zero-copy C-heap hash set referencing caller-pinned strings.
struct UnmanagedPtrStrU8Set {
mut:
	slots []UnmanagedPtrStrSlot
	mask  u32
	len   int
	grow  int
}

@[direct_array_access]
fn (mut m UnmanagedPtrStrU8Set) rehash(new_cap int) {
	mut old := unsafe { m.slots }
	$if gcboehm ? {
		// Slots hold raw pointers to GC-managed strings (e.g. rr.job.canon_path);
		// keep the backing array GC-scanned so Boehm never reclaims live keys.
		m.slots = []UnmanagedPtrStrSlot{len: new_cap}
	} $else {
		mut next := mem.make_unmanaged_array[UnmanagedPtrStrSlot](new_cap, new_cap)
		m.slots = next
	}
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
	$if !gcboehm ? {
		mem.free_unmanaged_array(mut old)
	}
}

@[direct_array_access]
fn (mut m UnmanagedPtrStrU8Set) insert_if_absent(key string) bool {
	if key == '' {
		return false
	}
	if m.slots.len == 0 {
		m.rehash(128)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len * 2)
	}
	h := hash_bytes_64(key.str, key.len)
	mut idx := u32(h) & m.mask
	for {
		s := m.slots[idx]
		if s.hash == 0 {
			m.slots[idx] = UnmanagedPtrStrSlot{
				hash: h
				ptr:  key.str
				len:  u32(key.len)
			}
			m.len++
			return true
		}
		if s.hash == h && s.len == u32(key.len) {
			unsafe {
				if C.memcmp(s.ptr, key.str, key.len) == 0 {
					return false
				}
			}
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

fn (mut m UnmanagedPtrStrU8Set) clear() {
	$if gcboehm ? {
		m.slots = []UnmanagedPtrStrSlot{}
	} $else {
		mem.free_unmanaged_array(mut m.slots)
	}
	m.mask = 0
	m.len = 0
	m.grow = 0
}

struct CachedAccessibleEntries {
mut:
	entries fs.AccessibleEntries
	sorted  bool
	fs_gen  u64
}

@[heap]
struct VfsExtraMaps {
mut:
	entries_  map[string]CachedAccessibleEntries
	realpath_ map[string]string
	stat_     map[string]fs.FileStat
}

struct VfsCacheShard {
mut:
	mu           sync.RwMutex
	scan_mu      sync.Mutex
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
	base            fs.VFS
	is_os_fs        bool
	single_threaded bool
	enabled         u64 = 1
	fs_gen          u64 = 1
	shards          [vfs_cache_shards]VfsCacheShard
}

// fs_generation returns the current monotonic filesystem mutation generation.
@[inline]
pub fn (c &ShardedDirCache) fs_generation() u64 {
	return stdatomic.load_u64(&unsafe { c }.fs_gen)
}

// fs_generation_ptr returns a pointer to the monotonic filesystem mutation generation counter.
@[inline]
pub fn (c &ShardedDirCache) fs_generation_ptr() &u64 {
	return &unsafe { c }.fs_gen
}

// set_single_threaded disables shard mutex locking when the caller guarantees single-threaded access.
@[inline]
pub fn (mut c ShardedDirCache) set_single_threaded(v bool) {
	c.single_threaded = v
}

@[inline]
fn (c &ShardedDirCache) shard_rlock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].mu.rlock()
	}
}

@[inline]
fn (c &ShardedDirCache) shard_runlock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].mu.runlock()
	}
}

@[inline]
fn (c &ShardedDirCache) shard_lock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].mu.lock()
	}
}

@[inline]
fn (c &ShardedDirCache) shard_unlock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].mu.unlock()
	}
}

@[inline]
fn (c &ShardedDirCache) shard_scan_lock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].scan_mu.lock()
	}
}

@[inline]
fn (c &ShardedDirCache) shard_scan_unlock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].scan_mu.unlock()
	}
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
	return int(u32(hash_bytes_64(path.str, path.len)) & vfs_shard_mask)
}

@[ignore_overflow; inline; noalloc]
fn finalize_fnv64(h_in u64) u64 {
	mut h := h_in
	h ^= h >> 33
	h *= u64(0xff51afd7ed558ccd)
	h ^= h >> 33
	return h | u64(1)
}

// split_parent_and_hash finds `parent` of `norm` (after `trim_trailing_sep_fast`), checks
// cleanliness (`\` / `/./` / `/../`), and computes `(parent_hash, full_hash)` matching
// `hash_bytes_64` bit-for-bit in a single forward pass.
@[direct_array_access; ignore_overflow; inline]
fn split_parent_and_hash(norm string) (int, bool, u64, u64) {
	n := norm.len
	if n == 0 || (n >= 2 && norm[1] == `:`) {
		return 0, false, 0, hash_bytes_64(norm.str, n)
	}
	mut last_slash := -1
	mut has_special := false
	mut k := n - 1
	for k >= 0 {
		c := norm[k]
		if c == `/` {
			last_slash = k
			break
		}
		if c == `\\` || c == `.` {
			has_special = true
		}
		k--
	}
	if last_slash < 0 {
		return 0, false, 0, hash_bytes_64(norm.str, n)
	}
	parent_len := if last_slash == 0 { 1 } else { last_slash }
	if parent_len == 0 || parent_len == n {
		return 0, false, 0, hash_bytes_64(norm.str, n)
	}
	mut h := u64(0xcbf29ce484222325)
	mut i := 0
	unsafe {
		ptr := norm.str
		for i + 8 <= parent_len {
			w := u64(ptr[i]) | (u64(ptr[i + 1]) << 8) | (u64(ptr[i + 2]) << 16) | (u64(ptr[i + 3]) << 24) | (u64(ptr[i + 4]) << 32) | (u64(ptr[i + 5]) << 40) | (u64(ptr[i + 6]) << 48) | (u64(ptr[i + 7]) << 56)
			if !has_special {
				x_bs := w ^ u64(0x5c5c5c5c5c5c5c5c)
				x_dot := w ^ u64(0x2e2e2e2e2e2e2e2e)
				if (((x_bs - u64(0x0101010101010101)) & ~x_bs) | ((x_dot - u64(0x0101010101010101)) & ~x_dot)) & u64(0x8080808080808080) != 0 {
					has_special = true
				}
			}
			h ^= w
			h *= u64(0x9e3779b97f4a7c15)
			h ^= h >> 29
			i += 8
		}
		mut ph := h
		mut pi := i
		for pi < parent_len {
			b := ptr[pi]
			if b == `\\` || b == `.` {
				has_special = true
			}
			ph ^= u64(b)
			ph *= u64(0x100000001b3)
			pi++
		}
		parent_hash := finalize_fnv64(ph)
		for i + 8 <= n {
			w := u64(ptr[i]) | (u64(ptr[i + 1]) << 8) | (u64(ptr[i + 2]) << 16) | (u64(ptr[i + 3]) << 24) | (u64(ptr[i + 4]) << 32) | (u64(ptr[i + 5]) << 40) | (u64(ptr[i + 6]) << 48) | (u64(ptr[i + 7]) << 56)
			h ^= w
			h *= u64(0x9e3779b97f4a7c15)
			h ^= h >> 29
			i += 8
		}
		for i < n {
			h ^= u64(ptr[i])
			h *= u64(0x100000001b3)
			i++
		}
		full_hash := finalize_fnv64(h)
		if !has_special {
			return parent_len, true, parent_hash, full_hash
		}
		for j := 0; j < n; j++ {
			c := norm[j]
			if c == `\\` {
				return 0, false, parent_hash, full_hash
			}
			if c == `/` && j + 1 < n && norm[j + 1] == `.` {
				if j + 2 == n || norm[j + 2] == `/` {
					return 0, false, parent_hash, full_hash
				}
				if norm[j + 2] == `.` && (j + 3 == n || norm[j + 3] == `/`) {
					return 0, false, parent_hash, full_hash
				}
			}
		}
		return parent_len, true, parent_hash, full_hash
	}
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
	stdatomic.add_u64(&c.fs_gen, 1)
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
	stdatomic.add_u64(&c.fs_gen, 1)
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
		c.shards[nsi].dirs_scanned.set(norm, 0)
		if !isnil(c.shards[nsi].extra) {
			c.shards[nsi].extra.entries_.delete(norm)
			c.shards[nsi].extra.entries_.delete(path)
			c.shards[nsi].extra.realpath_.delete(path)
			c.shards[nsi].extra.stat_.delete(path)
		}
		c.shards[nsi].mu.unlock()
	} else {
		c.shards[nsi].mu.lock()
		c.shards[nsi].dirs_scanned.set(norm, 0)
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

struct SingleLocalIoState {
mut:
	val u64
}

const g_single_local_io_state = &SingleLocalIoState{}

@[inline]
fn path_is_under_mount(p string, mp string) bool {
	return p.len >= mp.len && unsafe { C.memcmp(p.str, mp.str, mp.len) == 0 }
		&& (p.len == mp.len || p[mp.len] == `/`)
}

@[inline]
fn is_pseudo_or_sys_path(p string) bool {
	return path_is_under_mount(p, '/proc') || path_is_under_mount(p, '/sys')
		|| path_is_under_mount(p, '/dev') || path_is_under_mount(p, '/run')
		|| path_is_under_mount(p, '/boot')
}

@[inline]
fn fstype_is_local_block_or_tmpfs(ft string) bool {
	return ft == 'ext4' || ft == 'ext3' || ft == 'ext2' || ft == 'xfs' || ft == 'btrfs'
		|| ft == 'tmpfs'
}

@[noinline]
fn init_single_local_io_state() u64 {
	$if linux && !freestanding && !syscalls {
		fd := openat_retry_eintr(c'/proc/self/mounts', C.O_RDONLY | C.O_CLOEXEC)
		if fd < 0 {
			stdatomic.store_u64(&unsafe { g_single_local_io_state }.val, 2)
			return 2
		}
		buf := unsafe { &u8(mem.alloc_noscan_raw(32768)) }
		if isnil(buf) {
			_ = close_fd(fd)
			stdatomic.store_u64(&unsafe { g_single_local_io_state }.val, 2)
			return 2
		}
		total, hit_eof, read_err := read_fd_into_buf_eintr(fd, buf, 32767)
		_ = close_fd(fd)
		mut res_v := u64(2)
		if read_err == 0 && hit_eof && total > 0 {
			unsafe {
				buf[total] = 0
			}
			content := unsafe { tos(buf, total) }
			mut saw_valid_root := false
			mut all_ok := true
			for line in content.split_into_lines() {
				parts := line.fields()
				if parts.len < 3 {
					continue
				}
				mp := parts[1]
				ft := parts[2]
				if is_pseudo_or_sys_path(mp) {
					continue
				}
				if !fstype_is_local_block_or_tmpfs(ft) {
					all_ok = false
					break
				}
				if mp == '/' || mp == '/home' || mp == '/tmp' {
					saw_valid_root = true
				}
			}
			if all_ok && saw_valid_root {
				res_v = 1
			}
		}
		unsafe {
			mem.free_noscan(buf)
		}
		stdatomic.store_u64(&unsafe { g_single_local_io_state }.val, res_v)
		return res_v
	}
	return 2
}

// can_use_single_local_io reports whether `path` resides outside pseudo/system/boot mounts
// on a host whose non-pseudo mounts are all local block/tmpfs filesystems (ext2/3/4, xfs,
// btrfs, tmpfs), verified once via /proc/self/mounts with read_fd_into_buf_eintr.
// Callers opening files must pair this with O_NOFOLLOW (falling back to full EOF loop on ELOOP).
@[inline]
pub fn can_use_single_local_io(path string) bool {
	$if linux && !freestanding && !syscalls {
		if path.len < 2 || path[0] != `/` {
			return false
		}
		// Fast reject /proc, /sys, /dev, /run, /boot without touching the mount cache.
		c1 := path[1]
		if (c1 == `p` || c1 == `s` || c1 == `d` || c1 == `r` || c1 == `b`)
			&& is_pseudo_or_sys_path(path) {
			return false
		}
		mut v := stdatomic.load_u64(&unsafe { g_single_local_io_state }.val)
		if v == 0 {
			v = init_single_local_io_state()
		}
		return v == 1
	}
	_ = path
	return false
}

// read_fd_single_or_eintr reads from `fd` into `dst[..cap]`, returning immediately
// on a short read when `single_read_local` confirms a non-symlink file on a verified
// local block/tmpfs filesystem (still retrying EINTR and falling back on cap-full reads).
// Otherwise delegates to read_fd_into_buf_eintr.
pub fn read_fd_single_or_eintr(fd int, dst &u8, cap int, single_read_local bool) (int, bool, int) {
	$if linux && !freestanding && !syscalls {
		if !single_read_local {
			return read_fd_into_buf_eintr(fd, dst, cap)
		}
		if isnil(dst) || cap <= 0 {
			return 0, false, 0
		}
		for {
			n := unsafe { C.read(fd, voidptr(dst), u32(cap)) }
			if n < 0 {
				err_no := C.errno
				if err_no == C.EINTR {
					continue
				}
				return 0, false, err_no
			}
			return n, n < cap, 0
		}
	}
	_ = fd
	_ = dst
	_ = cap
	_ = single_read_local
	return 0, false, 0
}

@[inline]
fn close_fd(fd int) int {
	$if linux && !freestanding && !syscalls {
		return unsafe { C.close(fd) }
	}
	_ = fd
	return 0
}

@[inline]
fn openat_dirfd_retry_eintr(dirfd int, path &u8, flags int) int {
	$if linux && !freestanding && !syscalls {
		mut fd := -1
		for {
			fd = unsafe { C.openat(dirfd, &char(path), flags, 0) }
			if fd >= 0 || C.errno != C.EINTR {
				return fd
			}
		}
		return fd
	}
	_ = dirfd
	_ = path
	_ = flags
	return -1
}

@[inline]
fn openat_retry_eintr(path &u8, flags int) int {
	return openat_dirfd_retry_eintr(-100, path, flags)
}

// read_fd_into_buf_eintr reads from `fd` into `dst[..cap]`, retrying `EINTR`
// until EOF (`hit_eof == true`), the buffer is full (`total == cap`), or a
// non-`EINTR` error occurs (`err_no != 0`).
pub fn read_fd_into_buf_eintr(fd int, dst &u8, cap int) (int, bool, int) {
	$if linux && !freestanding && !syscalls {
		if isnil(dst) || cap <= 0 {
			return 0, false, 0
		}
		mut total := 0
		for total < cap {
			n := unsafe { C.read(fd, voidptr(dst + total), u32(cap - total)) }
			if n < 0 {
				err_no := C.errno
				if err_no == C.EINTR {
					continue
				}
				return total, false, err_no
			}
			if n == 0 {
				return total, true, 0
			}
			total += n
		}
		return total, false, 0
	}
	_ = fd
	_ = dst
	_ = cap
	return 0, false, 0
}

@[noinline]
fn linux_newfstatat_nonnul(path string, st &C.stat, flags int) int {
	$if linux && !freestanding && !syscalls {
		tls_ptr := fs.get_os_read_tls_scratch()
		if !isnil(tls_ptr) && path.len < 65536 {
			unsafe {
				C.memcpy(tls_ptr, path.str, path.len)
				tls_ptr[path.len] = 0
				return int(C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(tls_ptr),
					voidptr(st), voidptr(i64(flags))))
			}
		}
		buf := unsafe { &u8(mem.alloc_noscan_raw(uint(path.len + 1))) }
		if isnil(buf) {
			return -1
		}
		unsafe {
			C.memcpy(buf, path.str, path.len)
			buf[path.len] = 0
		}
		rc := int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(buf), voidptr(st), voidptr(i64(flags))) })
		unsafe {
			mem.free_noscan(buf)
		}
		return rc
	}
	_ = path
	_ = st
	_ = flags
	return -1
}

@[noinline]
fn linux_readlinkat_nonnul(path string, link_buf &u8, cap int) int {
	$if linux && !freestanding && !syscalls {
		tls_ptr := fs.get_os_read_tls_scratch()
		if !isnil(tls_ptr) && path.len < 65536 {
			unsafe {
				C.memcpy(tls_ptr, path.str, path.len)
				tls_ptr[path.len] = 0
				return int(C.syscall(C.SYS_readlinkat, voidptr(i64(-100)), voidptr(tls_ptr),
					voidptr(link_buf), voidptr(i64(cap))))
			}
		}
		buf := unsafe { &u8(mem.alloc_noscan_raw(uint(path.len + 1))) }
		if isnil(buf) {
			return -1
		}
		unsafe {
			C.memcpy(buf, path.str, path.len)
			buf[path.len] = 0
		}
		rc := int(unsafe { C.syscall(C.SYS_readlinkat, voidptr(i64(-100)), voidptr(buf), voidptr(link_buf), voidptr(i64(cap))) })
		unsafe {
			mem.free_noscan(buf)
		}
		return rc
	}
	_ = path
	_ = link_buf
	_ = cap
	return -1
}

fn (c &ShardedDirCache) probe_os_kind(path string) u8 {
	if path.len == 0 {
		return vfs_kind_missing
	}
	$if linux && !freestanding && !syscalls {
		mut s := C.stat{}
		rc := if unsafe { path.str[path.len] == 0 } {
			int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&s), voidptr(i64(0x100))) })
		} else {
			linux_newfstatat_nonnul(path, &s, 0x100)
		}
		if rc != 0 {
			return vfs_kind_missing
		}
		m := s.st_mode & os.s_ifmt
		if m == os.s_ifdir {
			return vfs_kind_dir
		}
		if m == os.s_ifreg {
			return vfs_kind_file
		}
		if m == os.s_iflnk {
			rc2 := if unsafe { path.str[path.len] == 0 } {
				int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&s), voidptr(i64(0))) })
			} else {
				linux_newfstatat_nonnul(path, &s, 0)
			}
			if rc2 != 0 {
				return vfs_kind_sym_broken
			}
			m2 := s.st_mode & os.s_ifmt
			if m2 == os.s_ifdir {
				return vfs_kind_sym_dir
			}
			if m2 == os.s_ifreg {
				return vfs_kind_sym_file
			}
			return vfs_kind_sym_broken
		}
		return vfs_kind_missing
	}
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

@[noinline]
fn (c &ShardedDirCache) probe_os_kind_symlink_target(path string) u8 {
	if path.len == 0 {
		return vfs_kind_missing
	}
	$if linux && !freestanding && !syscalls {
		mut s := C.stat{}
		rc := if unsafe { path.str[path.len] == 0 } {
			int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&s), voidptr(i64(0))) })
		} else {
			linux_newfstatat_nonnul(path, &s, 0)
		}
		if rc != 0 {
			mut lst := C.stat{}
			lrc := if unsafe { path.str[path.len] == 0 } {
				int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&lst), voidptr(i64(0x100))) })
			} else {
				linux_newfstatat_nonnul(path, &lst, 0x100)
			}
			if lrc == 0 && (lst.st_mode & os.s_ifmt) == os.s_iflnk {
				return vfs_kind_sym_broken
			}
			return vfs_kind_missing
		}
		m := s.st_mode & os.s_ifmt
		if m == os.s_ifdir {
			return vfs_kind_sym_dir
		}
		if m == os.s_ifreg {
			return vfs_kind_sym_file
		}
		return vfs_kind_missing
	}
	st := os.stat(path) or {
		if flst := os.lstat(path) {
			if flst.get_filetype() == .symbolic_link {
				return vfs_kind_sym_broken
			}
		}
		return vfs_kind_missing
	}
	return match st.get_filetype() {
		.directory { vfs_kind_sym_dir }
		.regular { vfs_kind_sym_file }
		else { vfs_kind_missing }
	}
}

fn apply_getdents64_chunk(dir string, buf &u8, nread int, mut sh VfsCacheShard) {
	if nread <= 0 || dir.len == 0 {
		return
	}
	est := (nread / 28) + 2
	sh.kind_.reserve_additional(est, 24)
	dir_idx := sh.kind_.intern_dir_view(dir)
	has_sep := dir[dir.len - 1] == `/`
	prefix_h, prefix_i := hash_dir_prefix_64(dir.str, dir.len)
	mut bpos := 0
	for bpos + 19 <= nread {
		reclen := unsafe { int(u16(buf[bpos + 16]) | (u16(buf[bpos + 17]) << 8)) }
		if reclen < 20 || bpos + reclen > nread {
			break
		}
		dt := unsafe { buf[bpos + 18] }
		unsafe {
			np := buf + bpos + 19
			max_nlen := reclen - 19
			mut nlen := 0
			for nlen < max_nlen && np[nlen] != 0 {
				nlen++
			}
			if nlen > 0 && !((nlen == 1 && np[0] == `.`)
				|| (nlen == 2 && np[0] == `.` && np[1] == `.`)) {
				k := if dt == vfs_dt_reg {
					vfs_kind_file
				} else if dt == vfs_dt_dir {
					vfs_kind_dir
				} else if dt == vfs_dt_lnk || dt == vfs_dt_unknown {
					vfs_kind_symlink
				} else {
					vfs_kind_missing
				}
				sh.kind_.set_joined_with_dir_idx(dir, dir_idx, has_sep, prefix_h, prefix_i,
					np, nlen, k)
			}
		}
		bpos += reclen
	}
}

fn read_os_dir_raw_linux(dir string, mut overflow []u8) (&u8, int, u8, bool) {
	$if linux && !freestanding && !syscalls {
		if dir.ends_with('/.pnpm') || dir.len == 0 {
			return unsafe { nil }, 0, 0, false
		}
		tls_ptr := fs.get_os_read_tls_scratch()
		owns_head := isnil(tls_ptr)
		head_cap := if owns_head { 16384 } else { 65536 }
		head_ptr := if owns_head {
			unsafe { &u8(mem.alloc_noscan_raw(uint(head_cap))) }
		} else {
			tls_ptr
		}
		mut fd := -1
		open_flags := C.O_RDONLY | C.O_DIRECTORY | C.O_CLOEXEC
		unsafe {
			if dir.str[dir.len] == 0 {
				fd = openat_retry_eintr(dir.str, open_flags)
			} else if dir.len < 4096 {
				C.memcpy(head_ptr, dir.str, dir.len)
				head_ptr[dir.len] = 0
				fd = openat_retry_eintr(head_ptr, open_flags)
			} else {
				dir_z := dir.clone()
				fd = openat_retry_eintr(dir_z.str, open_flags)
				dir_z.free()
			}
		}
		if fd < 0 {
			err_no := C.errno
			if owns_head {
				unsafe {
					mem.free_noscan(head_ptr)
				}
			}
			if err_no == C.ENOENT || err_no == C.ENOTDIR {
				return unsafe { nil }, 0, 2, false
			}
			return unsafe { nil }, 0, 0, false
		}
		single_ok := head_cap >= 16384 && can_use_single_local_io(dir)
		mut n1 := 0
		mut eof := false
		for head_cap - n1 >= 512 {
			nr := int(unsafe { C.syscall(C.SYS_getdents64, voidptr(i64(fd)), voidptr(head_ptr + n1), voidptr(i64(head_cap - n1))) })
			if nr == 0 {
				eof = true
				break
			}
			if nr < 0 {
				err_no := C.errno
				if err_no == C.EINTR {
					continue
				}
				if err_no == C.EINVAL && n1 > 0 {
					break
				}
				unsafe {
					_ = close_fd(fd)
					if owns_head {
						mem.free_noscan(head_ptr)
					}
				}
				return unsafe { nil }, 0, 0, false
			}
			n1 += nr
			if single_ok && head_cap - n1 >= 1024 {
				eof = true
				break
			}
		}
		if n1 <= 0 && eof {
			unsafe {
				_ = close_fd(fd)
				if owns_head {
					mem.free_noscan(head_ptr)
				}
			}
			return unsafe { nil }, 0, 1, false
		}
		if !eof {
			tbuf := unsafe { &u8(mem.alloc_noscan_raw(65536)) }
			for {
				nr := int(unsafe { C.syscall(C.SYS_getdents64, voidptr(i64(fd)), voidptr(tbuf), voidptr(i64(65536))) })
				if nr == 0 {
					break
				}
				if nr < 0 {
					if C.errno == C.EINTR {
						continue
					}
					unsafe {
						_ = close_fd(fd)
						mem.free_noscan(tbuf)
						if owns_head {
							mem.free_noscan(head_ptr)
						}
					}
					overflow.clear()
					return unsafe { nil }, 0, 0, false
				}
				old_len := overflow.len
				unsafe {
					overflow.grow_len(nr)
					C.memcpy(&u8(overflow.data) + old_len, tbuf, nr)
				}
			}
			unsafe {
				mem.free_noscan(tbuf)
			}
		}
		_ = close_fd(fd)
		return head_ptr, n1, 1, owns_head
	}
	_ = dir
	_ = overflow
	return unsafe { nil }, 0, 0, false
}

@[noinline]
fn (self &ShardedDirCache) is_parent_known_absent(parent string) bool {
	mut cur := parent
	for _ in 0 .. 6 {
		anc_len, anc_can, anc_h, cur_full_h := split_parent_and_hash(cur)
		if !anc_can {
			return false
		}
		anc := if anc_len > 0 {
			unsafe {
				string{
					str:    cur.str
					len:    anc_len
					is_lit: 1
				}
			}
		} else {
			''
		}
		asi := int(u32(anc_h) & vfs_shard_mask)
		self.shard_rlock(asi)
		akind := self.shards[asi].kind_.get_with_split_hash(cur, anc_len, cur_full_h)
		ads := if akind == 0 {
			self.shards[asi].dirs_scanned.get_with_hash(anc, anc_h)
		} else {
			u8(0)
		}
		self.shard_runlock(asi)
		if akind == vfs_kind_missing || vfs_kind_is_file(akind) || akind == vfs_kind_not_dir
			|| (akind == 0 && (ads == 1 || ads == 2)) {
			return true
		}
		if akind != 0 || ads != 0 {
			return false
		}
		cur = anc
	}
	return false
}

@[noinline]
fn (mut self ShardedDirCache) scan_and_lookup_kind(parent string, norm string, si int, parent_h u64, full_h u64, want_dir bool) (bool, bool) {
	self.shard_scan_lock(si)
	self.shard_rlock(si)
	mut prev := self.shards[si].kind_.get_with_split_hash(norm, parent.len, full_h)
	if prev == 0 {
		ds_chk := self.shards[si].dirs_scanned.get_with_hash(parent, parent_h)
		if ds_chk == 1 || ds_chk == 2 {
			self.shard_runlock(si)
			self.shard_scan_unlock(si)
			return true, false
		}
	} else if prev != vfs_kind_symlink {
		self.shard_runlock(si)
		self.shard_scan_unlock(si)
		return true, vfs_kind_matches(prev, want_dir)
	}
	self.shard_runlock(si)

	if prev == 0 && self.is_parent_known_absent(parent) {
		self.shard_lock(si)
		if self.shards[si].kind_.get_with_split_hash(norm, parent.len, full_h) == 0
			&& self.shards[si].dirs_scanned.get_with_hash(parent, parent_h) == 0 {
			self.shards[si].dirs_scanned.set_with_hash(parent, parent_h, 2)
		}
		self.shard_unlock(si)
		self.shard_scan_unlock(si)
		return true, false
	}

	mut overflow := []u8{}
	mut head_ptr := unsafe { &u8(nil) }
	mut n1 := 0
	mut scan_status := u8(0)
	mut owns_head := false
	if prev == 0 {
		head_ptr, n1, scan_status, owns_head = read_os_dir_raw_linux(parent, mut overflow)
	}
	self.shard_lock(si)
	prev = self.shards[si].kind_.get_with_split_hash(norm, parent.len, full_h)
	if prev == 0 {
		ds2 := self.shards[si].dirs_scanned.get_with_hash(parent, parent_h)
		if ds2 == 0 {
			if scan_status == 1 {
				if n1 > 0 && !isnil(head_ptr) {
					apply_getdents64_chunk(parent, head_ptr, n1, mut self.shards[si])
				}
				if overflow.len > 0 {
					apply_getdents64_chunk(parent, &u8(overflow.data), overflow.len, mut
						self.shards[si])
				}
				self.shards[si].dirs_scanned.set_with_hash(parent, parent_h, 1)
				prev = self.shards[si].kind_.get_with_split_hash(norm, parent.len, full_h)
				if prev == 0 {
					self.shard_unlock(si)
					self.shard_scan_unlock(si)
					if owns_head && !isnil(head_ptr) {
						unsafe {
							mem.free_noscan(head_ptr)
						}
					}
					if overflow.cap > 0 {
						unsafe {
							overflow.free()
						}
					}
					return true, false
				}
			} else if scan_status == 2 {
				self.shards[si].dirs_scanned.set_with_hash(parent, parent_h, 2)
				self.shard_unlock(si)
				self.shard_scan_unlock(si)
				if owns_head && !isnil(head_ptr) {
					unsafe {
						mem.free_noscan(head_ptr)
					}
				}
				if overflow.cap > 0 {
					unsafe {
						overflow.free()
					}
				}
				return true, false
			}
		} else {
			self.shard_unlock(si)
			self.shard_scan_unlock(si)
			if owns_head && !isnil(head_ptr) {
				unsafe {
					mem.free_noscan(head_ptr)
				}
			}
			if overflow.cap > 0 {
				unsafe {
					overflow.free()
				}
			}
			return true, false
		}
	}
	if owns_head && !isnil(head_ptr) {
		unsafe {
			mem.free_noscan(head_ptr)
		}
	}
	if overflow.cap > 0 {
		unsafe {
			overflow.free()
		}
	}
	if prev == vfs_kind_symlink {
		stored := self.probe_os_kind_symlink_target(norm)
		self.shards[si].kind_.set_with_hash(norm, full_h, stored)
		self.shard_unlock(si)
		self.shard_scan_unlock(si)
		return true, vfs_kind_matches(stored, want_dir)
	}
	if prev != 0 {
		self.shard_unlock(si)
		self.shard_scan_unlock(si)
		return true, vfs_kind_matches(prev, want_dir)
	}
	self.shard_unlock(si)
	self.shard_scan_unlock(si)
	return false, false
}

@[direct_array_access; inline]
fn is_package_json_probe(norm string) bool {
	if norm.len == 12 {
		return norm == 'package.json'
	}
	if norm.len > 13 && norm[norm.len - 13] == `/` {
		unsafe {
			return C.memcmp(norm.str + norm.len - 12, c'package.json', 12) == 0
		}
	}
	return false
}

@[direct_array_access; inline]
fn is_node_modules_probe(norm string) bool {
	if norm.len == 12 {
		return norm == 'node_modules'
	}
	if norm.len > 13 && norm[norm.len - 13] == `/` {
		unsafe {
			return C.memcmp(norm.str + norm.len - 12, c'node_modules', 12) == 0
		}
	}
	return false
}

@[direct_array_access; inline]
fn is_at_types_probe(norm string) bool {
	if norm.len == 6 {
		return norm == '@types'
	}
	if norm.len > 7 && norm[norm.len - 7] == `/` {
		unsafe {
			return C.memcmp(norm.str + norm.len - 6, c'@types', 6) == 0
		}
	}
	return false
}

fn (c &ShardedDirCache) lookup_kind(path string, want_dir bool) bool {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	norm := trim_trailing_sep_fast(path)
	if !en {
		if self.is_os_fs {
			k := self.probe_os_kind(norm)
			return vfs_kind_matches(k, want_dir)
		}
		return if want_dir {
			self.base.directory_exists(path)
		} else {
			self.base.file_exists(path)
		}
	}

	mut parent_len := 0
	mut can_dir_scan := false
	mut parent_h := u64(0)
	mut full_h := u64(0)
	if self.is_os_fs {
		parent_len, can_dir_scan, parent_h, full_h = split_parent_and_hash(norm)
	} else {
		full_h = hash_bytes_64(norm.str, norm.len)
	}
	parent := if parent_len > 0 {
		unsafe {
			string{
				str:    norm.str
				len:    parent_len
				is_lit: 1
			}
		}
	} else {
		''
	}
	shard_h := if can_dir_scan { parent_h } else { full_h }
	si := int(u32(shard_h) & vfs_shard_mask)

	self.shard_rlock(si)
	mut prev := self.shards[si].kind_.get_with_split_hash(norm, parent.len, full_h)
	if vfs_kind_is_file(prev) {
		self.shard_runlock(si)
		return !want_dir
	}
	if vfs_kind_is_dir(prev) {
		self.shard_runlock(si)
		return want_dir
	}
	if prev == vfs_kind_missing || prev == vfs_kind_sym_broken {
		self.shard_runlock(si)
		return false
	}
	if (prev == vfs_kind_not_file && !want_dir) || (prev == vfs_kind_not_dir && want_dir) {
		self.shard_runlock(si)
		return false
	}
	mut ds := u8(0)
	if can_dir_scan && prev == 0 {
		ds = self.shards[si].dirs_scanned.get_with_hash(parent, parent_h)
		if ds == 1 || ds == 2 {
			self.shard_runlock(si)
			return false
		}
	}
	self.shard_runlock(si)

	if can_dir_scan && prev == 0 {
		if !(want_dir && (is_node_modules_probe(norm) || is_at_types_probe(norm)))
			&& !(!want_dir && is_package_json_probe(norm)) {
			handled, res := self.scan_and_lookup_kind(parent, norm, si, parent_h, full_h,
				want_dir)
			if handled {
				return res
			}
		} else if self.is_parent_known_absent(parent) {
			self.shard_lock(si)
			if self.shards[si].kind_.get_with_split_hash(norm, parent_len, full_h) == 0
				&& self.shards[si].dirs_scanned.get_with_hash(parent, parent_h) == 0 {
				self.shards[si].dirs_scanned.set_with_hash(parent, parent_h, 2)
			}
			self.shard_unlock(si)
			return false
		}
	}

	mut kind := u8(0)
	mut res := false
	if self.is_os_fs {
		self.shard_scan_lock(si)
		self.shard_rlock(si)
		prev = if can_dir_scan {
			self.shards[si].kind_.get_with_split_hash(norm, parent.len, full_h)
		} else {
			self.shards[si].kind_.get_with_hash(norm, full_h)
		}
		if vfs_kind_is_file(prev) {
			self.shard_runlock(si)
			self.shard_scan_unlock(si)
			return !want_dir
		}
		if vfs_kind_is_dir(prev) {
			self.shard_runlock(si)
			self.shard_scan_unlock(si)
			return want_dir
		}
		if prev == vfs_kind_missing || prev == vfs_kind_sym_broken
			|| (prev == vfs_kind_not_file && !want_dir)
			|| (prev == vfs_kind_not_dir && want_dir) {
			self.shard_runlock(si)
			self.shard_scan_unlock(si)
			return false
		}
		if can_dir_scan && prev == 0 {
			ds2 := self.shards[si].dirs_scanned.get_with_hash(parent, parent_h)
			if ds2 == 1 || ds2 == 2 {
				self.shard_runlock(si)
				self.shard_scan_unlock(si)
				return false
			}
			self.shard_runlock(si)
			if self.is_parent_known_absent(parent) {
				self.shard_lock(si)
				if self.shards[si].kind_.get_with_split_hash(norm, parent_len, full_h) == 0
					&& self.shards[si].dirs_scanned.get_with_hash(parent, parent_h) == 0 {
					self.shards[si].dirs_scanned.set_with_hash(parent, parent_h, 2)
				}
				self.shard_unlock(si)
				self.shard_scan_unlock(si)
				return false
			}
		} else {
			self.shard_runlock(si)
		}
		kind = self.probe_os_kind(norm)
		res = vfs_kind_matches(kind, want_dir)
		self.shard_lock(si)
		self.shards[si].kind_.set_with_hash(norm, full_h, kind)
		self.shard_unlock(si)
		self.shard_scan_unlock(si)
		return res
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
	self.shard_lock(si)
	self.shards[si].kind_.set_with_hash(norm, full_h, kind)
	self.shard_unlock(si)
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

@[noinline]
fn read_os_file_raw_linux(path string) (string, u8) {
	$if linux && !freestanding && !syscalls {
		if path.len == 0 || path.starts_with('/proc/') || path.starts_with('/sys/')
			|| path.starts_with('/dev/') {
			return '', 0
		}
		tls_ptr := fs.get_os_read_tls_scratch()
		if isnil(tls_ptr) {
			return '', 0
		}
		mut use_single := can_use_single_local_io(path)
		mut fd := -1
		open_flags_base := C.O_RDONLY | C.O_CLOEXEC
		open_flags := if use_single { open_flags_base | C.O_NOFOLLOW } else { open_flags_base }
		unsafe {
			if path.str[path.len] == 0 {
				fd = openat_retry_eintr(path.str, open_flags)
				if fd < 0 && use_single && C.errno == C.ELOOP {
					use_single = false
					fd = openat_retry_eintr(path.str, open_flags_base)
				}
			} else if path.len < 4096 {
				C.memcpy(tls_ptr, path.str, path.len)
				tls_ptr[path.len] = 0
				fd = openat_retry_eintr(tls_ptr, open_flags)
				if fd < 0 && use_single && C.errno == C.ELOOP {
					use_single = false
					fd = openat_retry_eintr(tls_ptr, open_flags_base)
				}
			} else {
				pz := path.clone()
				fd = openat_retry_eintr(pz.str, open_flags)
				if fd < 0 && use_single && C.errno == C.ELOOP {
					use_single = false
					fd = openat_retry_eintr(pz.str, open_flags_base)
				}
				pz.free()
			}
		}
		if fd < 0 {
			err_no := C.errno
			if err_no == C.ENOENT || err_no == C.ENOTDIR {
				return '', 2
			}
			return '', 3
		}
		mut total, hit_eof, read_err := read_fd_single_or_eintr(fd, tls_ptr, 65536, use_single)
		if read_err != 0 {
			_ = close_fd(fd)
			if read_err == C.EISDIR {
				return '', 4
			}
			return '', 3
		}
		if hit_eof {
			_ = close_fd(fd)
			return decode_scratch_bytes_exact(tls_ptr, total), 1
		}
		mut st := C.stat{}
		if unsafe { C.fstat(fd, &st) } != 0 {
			_ = close_fd(fd)
			return '', 3
		}
		ft := st.st_mode & os.s_ifmt
		if ft != os.s_ifreg {
			_ = close_fd(fd)
			if ft == os.s_ifdir {
				return '', 4
			}
			return '', 3
		}
		sz := int(st.st_size)
		if sz <= total {
			_ = close_fd(fd)
			return decode_scratch_bytes_exact(tls_ptr, total), 1
		}
		mut buf := unsafe { malloc_noscan(sz + 1) }
		if isnil(buf) {
			_ = close_fd(fd)
			return '', 0
		}
		unsafe {
			vmemcpy(buf, tls_ptr, total)
		}
		rem, _, slow_err := read_fd_into_buf_eintr(fd, unsafe { &u8(buf) + total }, sz - total)
		if slow_err != 0 {
			_ = close_fd(fd)
			unsafe {
				free(buf)
			}
			return '', 3
		}
		total += rem
		_ = close_fd(fd)
		if total >= 3 && unsafe { buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF } {
			unsafe {
				vmemmove(buf, buf + 3, total - 3)
				buf[total - 3] = 0
				return tos(buf, total - 3), 1
			}
		}
		if _unlikely_(total >= 2 && unsafe {
			(buf[0] == 0xFF && buf[1] == 0xFE) || (buf[0] == 0xFE && buf[1] == 0xFF)
		}) {
			decoded := decode_utf16_bytes(unsafe { &u8(buf) }, total)
			unsafe {
				free(buf)
			}
			return decoded, 1
		}
		unsafe {
			buf[total] = 0
			return tos(buf, total), 1
		}
	}
	return '', 0
}

// read_os_file_direct reads a UTF-8/UTF-16 source file on Linux using raw syscalls.
pub fn read_os_file_direct(path string) ?string {
	$if linux && !freestanding && !syscalls {
		if path.len > 0 && !path.starts_with('/proc/') && !path.starts_with('/sys/') {
			txt, st := read_os_file_raw_linux(path)
			if st == 1 {
				return txt
			}
			if st >= 2 {
				return none
			}
		}
	}
	return os.read_file(path) or { return none }
}

// read_file reads the UTF-8 decoded contents of `path` from the underlying VFS.
pub fn (c &ShardedDirCache) read_file(path string) ?string {
	cache_on := c.is_os_fs && stdatomic.load_u64(&c.enabled) != 0 && path.len > 0
	mut norm := ''
	mut parent_len := 0
	mut can_dir_scan := false
	mut parent_h := u64(0)
	mut full_h := u64(0)
	mut si := 0
	mut prev := u8(0)
	if cache_on {
		norm = trim_trailing_sep_fast(path)
		parent_len, can_dir_scan, parent_h, full_h = split_parent_and_hash(norm)
		shard_h := if can_dir_scan { parent_h } else { full_h }
		si = int(u32(shard_h) & vfs_shard_mask)
		mut known_absent := false
		parent := if parent_len > 0 {
			unsafe {
				string{
					str:    norm.str
					len:    parent_len
					is_lit: 1
				}
			}
		} else {
			''
		}
		c.shard_rlock(si)
		prev = if can_dir_scan {
			c.shards[si].kind_.get_with_split_hash(norm, parent_len, full_h)
		} else {
			c.shards[si].kind_.get_with_hash(norm, full_h)
		}
		if vfs_kind_is_dir(prev) || prev == vfs_kind_missing || prev == vfs_kind_sym_broken
			|| prev == vfs_kind_not_file {
			known_absent = true
		} else if can_dir_scan && prev == 0 {
			ds := c.shards[si].dirs_scanned.get_with_hash(parent, parent_h)
			if ds == 1 || ds == 2 {
				known_absent = true
			}
		}
		c.shard_runlock(si)
		if known_absent {
			return none
		}
		if can_dir_scan && prev == 0 && c.is_parent_known_absent(parent) {
			mut self := unsafe { c }
			self.shard_lock(si)
			if self.shards[si].kind_.get_with_split_hash(norm, parent_len, full_h) == 0
				&& self.shards[si].dirs_scanned.get_with_hash(parent, parent_h) == 0 {
				self.shards[si].dirs_scanned.set_with_hash(parent, parent_h, 2)
			}
			self.shard_unlock(si)
			return none
		}
	}
	$if linux && !freestanding && !syscalls {
		if c.is_os_fs && path.len > 0 && !path.starts_with('/proc/') && !path.starts_with('/sys/') {
			txt, st := read_os_file_raw_linux(path)
			if st == 1 {
				if cache_on && prev == 0 {
					mut self := unsafe { c }
					self.shard_lock(si)
					cur_k := if can_dir_scan {
						self.shards[si].kind_.get_with_split_hash(norm, parent_len, full_h)
					} else {
						self.shards[si].kind_.get_with_hash(norm, full_h)
					}
					if cur_k == 0 {
						self.shards[si].kind_.set_with_hash(norm, full_h, vfs_kind_file)
					}
					self.shard_unlock(si)
				}
				return txt
			}
			if st == 2 {
				if cache_on && prev == 0 {
					mut self := unsafe { c }
					self.shard_lock(si)
					cur_k := if can_dir_scan {
						self.shards[si].kind_.get_with_split_hash(norm, parent_len, full_h)
					} else {
						self.shards[si].kind_.get_with_hash(norm, full_h)
					}
					if cur_k == 0 {
						self.shards[si].kind_.set_with_hash(norm, full_h, vfs_kind_missing)
					}
					self.shard_unlock(si)
				}
				return none
			}
			if st == 4 {
				if cache_on && prev == 0 {
					mut self := unsafe { c }
					self.shard_lock(si)
					cur_k := if can_dir_scan {
						self.shards[si].kind_.get_with_split_hash(norm, parent_len, full_h)
					} else {
						self.shards[si].kind_.get_with_hash(norm, full_h)
					}
					if cur_k == 0 {
						self.shards[si].kind_.set_with_hash(norm, full_h, vfs_kind_not_file)
					}
					self.shard_unlock(si)
				}
				return none
			}
			if st == 3 {
				return none
			}
		}
	}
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

@[direct_array_access]
fn build_vfs_cpath_buf(buf_ptr &u8, buf_cap int, dir string, has_slash bool, bptr &u8, nlen int) bool {
	need_slash := if has_slash { 0 } else { 1 }
	if dir.len + need_slash + nlen + 1 > buf_cap {
		return false
	}
	unsafe {
		vmemcpy(buf_ptr, dir.str, dir.len)
		mut pos := dir.len
		if !has_slash {
			buf_ptr[pos] = `/`
			pos++
		}
		vmemcpy(buf_ptr + pos, bptr, nlen)
		buf_ptr[pos + nlen] = 0
	}
	return true
}

@[noinline]
fn append_vfs_special_entry(mut res fs.AccessibleEntries, dir string, has_slash bool, name string, d_type u8, bptr &u8, nlen int, mut cbuf_ptr &u8) {
	if isnil(cbuf_ptr) {
		unsafe {
			cbuf_ptr = &u8(mem.alloc_noscan_raw(4096))
		}
	}
	cptr := cbuf_ptr
	mut st := C.stat{}
	mut lst := C.stat{}
	if d_type == vfs_dt_lnk {
		res.symlinks << name
		if !isnil(cptr) && build_vfs_cpath_buf(cptr, 4096, dir, has_slash, bptr, nlen) {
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
			full := if has_slash { dir + name } else { dir + '/' + name }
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
	if !isnil(cptr) && build_vfs_cpath_buf(cptr, 4096, dir, has_slash, bptr, nlen) {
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
		full := if has_slash { dir + name } else { dir + '/' + name }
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
fn append_getdents64_accessible_chunk(mut res fs.AccessibleEntries, dir string, has_slash bool, buf &u8, nread int, mut cbuf_ptr &u8) {
	mut bpos := 0
	for bpos + 19 <= nread {
		reclen := unsafe { int(u16(buf[bpos + 16]) | (u16(buf[bpos + 17]) << 8)) }
		if reclen < 20 || bpos + reclen > nread {
			break
		}
		dt := unsafe { buf[bpos + 18] }
		bptr := unsafe { buf + bpos + 19 }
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
		sptr := unsafe { malloc_noscan(nlen + 1) }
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
		if dt == vfs_dt_reg {
			if res.files.len == 0 {
				est := if nread > 256 { (nread >> 5) + 4 } else { 8 }
				res.files = []string{cap: est}
			}
			res.files << name
		} else if dt == vfs_dt_dir {
			if res.directories.len == 0 {
				d_est := if nread > 1024 { 16 } else { 8 }
				res.directories = []string{cap: d_est}
			}
			res.directories << name
		} else {
			append_vfs_special_entry(mut res, dir, has_slash, name, dt, bptr, nlen, mut
				cbuf_ptr)
		}
	}
}

@[noinline]
fn get_accessible_entries_raw_linux(dir string) (fs.AccessibleEntries, u8) {
	$if linux && !freestanding && !syscalls {
		if dir == '' || dir.ends_with('/.pnpm') {
			return fs.AccessibleEntries{}, 0
		}
		mut overflow := []u8{}
		head_ptr, n1, scan_status, owns_head := read_os_dir_raw_linux(dir, mut overflow)
		if scan_status == 2 {
			if owns_head && !isnil(head_ptr) {
				unsafe {
					mem.free_noscan(head_ptr)
				}
			}
			if overflow.cap > 0 {
				unsafe {
					overflow.free()
				}
			}
			return fs.AccessibleEntries{}, 2
		}
		if scan_status != 1 {
			if owns_head && !isnil(head_ptr) {
				unsafe {
					mem.free_noscan(head_ptr)
				}
			}
			if overflow.cap > 0 {
				unsafe {
					overflow.free()
				}
			}
			return fs.AccessibleEntries{}, 0
		}
		mut res := fs.AccessibleEntries{}
		has_slash := dir[dir.len - 1] == `/` || dir[dir.len - 1] == `\\`
		mut cbuf_ptr := unsafe { &u8(nil) }
		if n1 > 0 && !isnil(head_ptr) {
			append_getdents64_accessible_chunk(mut res, dir, has_slash, head_ptr, n1, mut
				cbuf_ptr)
		}
		if overflow.len > 0 {
			append_getdents64_accessible_chunk(mut res, dir, has_slash, &u8(overflow.data),
				overflow.len, mut cbuf_ptr)
		}
		if !isnil(cbuf_ptr) {
			unsafe {
				mem.free_noscan(cbuf_ptr)
			}
		}
		if owns_head && !isnil(head_ptr) {
			unsafe {
				mem.free_noscan(head_ptr)
			}
		}
		if overflow.cap > 0 {
			unsafe {
				overflow.free()
			}
		}
		return res, 1
	}
	return fs.AccessibleEntries{}, 0
}

@[noinline]
fn (c &ShardedDirCache) probe_os_entry_for_accessible(path string) (u8, bool, bool, bool) {
	if path.len == 0 {
		return vfs_kind_missing, false, false, false
	}
	$if linux && !freestanding && !syscalls {
		mut st := C.stat{}
		rc := if unsafe { path.str[path.len] == 0 } {
			int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&st), voidptr(i64(0x100))) })
		} else {
			linux_newfstatat_nonnul(path, &st, 0x100)
		}
		if rc != 0 {
			return vfs_kind_missing, false, false, false
		}
		m := st.st_mode & os.s_ifmt
		if m == os.s_iflnk {
			rc2 := if unsafe { path.str[path.len] == 0 } {
				int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&st), voidptr(i64(0))) })
			} else {
				linux_newfstatat_nonnul(path, &st, 0)
			}
			if rc2 == 0 {
				m2 := st.st_mode & os.s_ifmt
				if m2 == os.s_ifdir {
					return vfs_kind_sym_dir, true, true, false
				}
				if m2 == os.s_ifreg {
					return vfs_kind_sym_file, true, false, true
				}
			}
			return vfs_kind_sym_broken, true, false, false
		}
		if m == os.s_ifdir {
			return vfs_kind_dir, false, true, false
		}
		if m == os.s_ifreg {
			return vfs_kind_file, false, false, true
		}
		return vfs_kind_missing, false, false, false
	}
	if flst := os.lstat(path) {
		lft := flst.get_filetype()
		if lft == .symbolic_link {
			if fst := os.stat(path) {
				ft := fst.get_filetype()
				if ft == .directory {
					return vfs_kind_sym_dir, true, true, false
				}
				if ft == .regular {
					return vfs_kind_sym_file, true, false, true
				}
			}
			return vfs_kind_sym_broken, true, false, false
		}
		if lft == .directory {
			return vfs_kind_dir, false, true, false
		}
		if lft == .regular {
			return vfs_kind_file, false, false, true
		}
	}
	return vfs_kind_missing, false, false, false
}

@[direct_array_access]
fn sort_accessible_entries_inplace(mut res fs.AccessibleEntries) {
	if res.files.len > 1 {
		res.files.sort()
	}
	if res.directories.len > 1 {
		res.directories.sort()
	}
	if res.symlinks.len > 1 {
		res.symlinks.sort()
	}
}

@[direct_array_access]
fn build_accessible_entries_from_kind(mut c ShardedDirCache, norm string, si int, need_sorted bool, fs_gen u64) fs.AccessibleEntries {
	mut res := fs.AccessibleEntries{}
	mut unresolved := []string{}
	eff_norm_len := if norm.len > 1 && norm[norm.len - 1] == `/` { norm.len - 1 } else { norm.len }
	is_root := eff_norm_len == 1 && norm[0] == `/`

	c.shard_rlock(si)
	didx := c.shards[si].kind_.find_dir_view_idx(norm)
	n_slots := c.shards[si].kind_.slots.len
	for i in 0 .. n_slots {
		s := c.shards[si].kind_.slots[i]
		if s.hash == 0 {
			continue
		}
		v := s.val
		if v == 0 || v == vfs_kind_missing || v == vfs_kind_not_file || v == vfs_kind_not_dir {
			continue
		}
		mut name_ptr := unsafe { &u8(nil) }
		mut name_len := 0
		if didx != 0 && s.dir_idx == didx {
			name_ptr = s.ptr
			name_len = int(s.len)
		} else if s.dir_idx == 0 {
			slen := int(s.len)
			if is_root {
				if slen > 1 && unsafe { s.ptr[0] == `/` } {
					mut has_inner := false
					for j in 1 .. slen {
						if unsafe { s.ptr[j] == `/` } {
							has_inner = true
							break
						}
					}
					if !has_inner {
						name_ptr = unsafe { s.ptr + 1 }
						name_len = slen - 1
					}
				}
			} else if slen > eff_norm_len + 1
				&& unsafe { s.ptr[eff_norm_len] == `/` && mem.mem_eq_simd(s.ptr, norm.str, eff_norm_len) } {
				start := eff_norm_len + 1
				mut has_inner := false
				for j in start .. slen {
					if unsafe { s.ptr[j] == `/` } {
						has_inner = true
						break
					}
				}
				if !has_inner {
					name_ptr = unsafe { s.ptr + start }
					name_len = slen - start
				}
			}
		}
		if name_len <= 0 || isnil(name_ptr) {
			continue
		}
		sptr := unsafe { malloc_noscan(name_len + 1) }
		if isnil(sptr) {
			continue
		}
		unsafe {
			if name_len <= 24 {
				for ni in 0 .. name_len {
					sptr[ni] = name_ptr[ni]
				}
			} else {
				vmemcpy(sptr, name_ptr, name_len)
			}
			sptr[name_len] = 0
		}
		name := unsafe { tos(sptr, name_len) }
		if v == vfs_kind_file {
			res.files << name
		} else if v == vfs_kind_dir {
			res.directories << name
		} else if v == vfs_kind_sym_file {
			res.symlinks << name
			res.files << name
		} else if v == vfs_kind_sym_dir {
			res.symlinks << name
			res.directories << name
		} else if v == vfs_kind_sym_broken {
			res.symlinks << name
		} else if v == vfs_kind_symlink {
			unresolved << name
		}
	}
	c.shard_runlock(si)

	mut resolved_kinds := []u8{}
	if unresolved.len > 0 {
		has_slash := norm[norm.len - 1] == `/`
		resolved_kinds = []u8{cap: unresolved.len}
		for uname in unresolved {
			full := if has_slash { norm + uname } else { norm + '/' + uname }
			nk, is_sym, is_dir, is_file := c.probe_os_entry_for_accessible(full)
			resolved_kinds << nk
			if is_sym {
				res.symlinks << uname
			}
			if is_dir {
				res.directories << uname
			} else if is_file {
				res.files << uname
			}
		}
	}
	if need_sorted {
		sort_accessible_entries_inplace(mut res)
	}
	c.shard_lock(si)
	if unresolved.len > 0 {
		has_slash := norm[norm.len - 1] == `/`
		prefix_h, prefix_i := hash_dir_prefix_64(norm.str, norm.len)
		upd_didx := if didx != 0 { didx } else { c.shards[si].kind_.find_dir_view_idx(norm) }
		for ui, uname in unresolved {
			nk := resolved_kinds[ui]
			if nk != 0 && nk != vfs_kind_symlink {
				if upd_didx != 0 {
					c.shards[si].kind_.set_joined_with_dir_idx(norm, upd_didx, has_slash,
						prefix_h, prefix_i, uname.str, uname.len, nk)
				} else {
					full := if has_slash { norm + uname } else { norm + '/' + uname }
					c.shards[si].kind_.set(full, nk)
				}
			}
		}
	}
	mut ex := c.shards[si].ensure_extra()
	cached_val := CachedAccessibleEntries{
		entries: res
		sorted:  need_sorted
		fs_gen:  fs_gen
	}
	if norm !in ex.entries_ {
		ex.entries_[norm.clone()] = cached_val
	} else {
		ex.entries_[norm] = cached_val
	}
	c.shard_unlock(si)
	return res
}

// get_accessible_entries returns cached directory listings for `path`, sorting lazily when ordered enumeration is requested.
pub fn (mut c ShardedDirCache) get_accessible_entries(path string) fs.AccessibleEntries {
	return c.get_accessible_entries_ex(path, true)
}

// get_accessible_entries_unsorted returns cached directory listings for `path` without eagerly sorting entry slices.
pub fn (mut c ShardedDirCache) get_accessible_entries_unsorted(path string) fs.AccessibleEntries {
	return c.get_accessible_entries_ex(path, false)
}

fn (mut c ShardedDirCache) get_accessible_entries_ex(path string, need_sorted bool) fs.AccessibleEntries {
	en := stdatomic.load_u64(&c.enabled) != 0
	if !en {
		return c.base.get_accessible_entries(path)
	}
	cur_gen := c.fs_generation()
	norm := trim_trailing_sep_fast(path)
	mut known_dir := false
	mut parent_len := 0
	mut can_dir := false
	mut parent_h := u64(0)
	mut norm_h := u64(0)
	$if linux && !freestanding && !syscalls {
		if c.is_os_fs && norm != '' {
			parent_len, can_dir, parent_h, norm_h = split_parent_and_hash(norm)
		} else {
			norm_h = hash_bytes_64(norm.str, norm.len)
		}
	} $else {
		norm_h = hash_bytes_64(norm.str, norm.len)
	}
	si := int(u32(norm_h) & vfs_shard_mask)
	c.shard_rlock(si)
	if c.shards[si].dirs_scanned.get_with_hash(norm, norm_h) == 2 {
		c.shard_runlock(si)
		return fs.AccessibleEntries{}
	}
	mut needs_sort_upgrade := false
	if !isnil(c.shards[si].extra) {
		if v := c.shards[si].extra.entries_[norm] {
			if v.fs_gen == cur_gen {
				if !need_sorted || v.sorted {
					c.shard_runlock(si)
					return v.entries
				}
				needs_sort_upgrade = true
			}
		}
	}
	c.shard_runlock(si)

	if needs_sort_upgrade {
		c.shard_lock(si)
		if !isnil(c.shards[si].extra) && norm in c.shards[si].extra.entries_ {
			mut ent := c.shards[si].extra.entries_[norm]
			if ent.fs_gen == cur_gen {
				if !ent.sorted {
					mut sorted_e := fs.AccessibleEntries{
						files:       ent.entries.files.clone()
						directories: ent.entries.directories.clone()
						symlinks:    ent.entries.symlinks.clone()
					}
					sort_accessible_entries_inplace(mut sorted_e)
					ent.entries = sorted_e
					ent.sorted = true
					c.shards[si].extra.entries_[norm] = ent
				}
				out := ent.entries
				c.shard_unlock(si)
				return out
			}
		}
		c.shard_unlock(si)
	}

	$if linux && !freestanding && !syscalls {
		if can_dir {
			parent := unsafe {
				string{
					str:    norm.str
					len:    parent_len
					is_lit: 1
				}
			}
			psi := int(u32(parent_h) & vfs_shard_mask)
			c.shard_rlock(psi)
			pkind := c.shards[psi].kind_.get_with_split_hash(norm, parent_len, norm_h)
			pds := if pkind == 0 {
				c.shards[psi].dirs_scanned.get_with_hash(parent, parent_h)
			} else {
				u8(0)
			}
			c.shard_runlock(psi)
			if vfs_kind_is_dir(pkind) {
				known_dir = true
			} else if pkind == vfs_kind_missing || pkind == vfs_kind_sym_broken
				|| vfs_kind_is_file(pkind) || (pkind == 0 && (pds == 1 || pds == 2)) {
				return fs.AccessibleEntries{}
			} else if pkind == 0 && c.is_parent_known_absent(parent) {
				c.shard_lock(si)
				if c.shards[si].dirs_scanned.get_with_hash(norm, norm_h) == 0 {
					c.shards[si].dirs_scanned.set_with_hash(norm, norm_h, 2)
				}
				c.shard_unlock(si)
				return fs.AccessibleEntries{}
			}
		}
	}

	c.shard_scan_lock(si)
	c.shard_rlock(si)
	ds_cur := c.shards[si].dirs_scanned.get_with_hash(norm, norm_h)
	if ds_cur == 2 {
		c.shard_runlock(si)
		c.shard_scan_unlock(si)
		return fs.AccessibleEntries{}
	}
	mut needs_sort_locked := false
	if !isnil(c.shards[si].extra) {
		if v := c.shards[si].extra.entries_[norm] {
			if v.fs_gen == cur_gen {
				if !need_sorted || v.sorted {
					c.shard_runlock(si)
					c.shard_scan_unlock(si)
					return v.entries
				}
				needs_sort_locked = true
			}
		}
	}
	c.shard_runlock(si)
	if needs_sort_locked {
		c.shard_lock(si)
		if !isnil(c.shards[si].extra) && norm in c.shards[si].extra.entries_ {
			mut ent := c.shards[si].extra.entries_[norm]
			if ent.fs_gen == cur_gen {
				if !ent.sorted {
					mut sorted_e := fs.AccessibleEntries{
						files:       ent.entries.files.clone()
						directories: ent.entries.directories.clone()
						symlinks:    ent.entries.symlinks.clone()
					}
					sort_accessible_entries_inplace(mut sorted_e)
					ent.entries = sorted_e
					ent.sorted = true
					c.shards[si].extra.entries_[norm] = ent
				}
				out := ent.entries
				c.shard_unlock(si)
				c.shard_scan_unlock(si)
				return out
			}
		}
		c.shard_unlock(si)
	}
	if ds_cur == 1 && c.is_os_fs && norm != '' && !needs_path_norm(norm) {
		cached_entries := build_accessible_entries_from_kind(mut c, norm, si, need_sorted,
			cur_gen)
		c.shard_scan_unlock(si)
		return cached_entries
	}

	mut res := fs.AccessibleEntries{}
	mut raw_status := u8(0)
	$if linux && !freestanding && !syscalls {
		if c.is_os_fs && norm != '' && !needs_path_norm(norm) {
			res, raw_status = get_accessible_entries_raw_linux(norm)
		}
	}
	mut is_missing_dir := false
	if raw_status == 2 {
		is_missing_dir = true
	} else if raw_status == 0 {
		res = c.base.get_accessible_entries(path)
		is_missing_dir = !known_dir && res.files.len == 0 && res.directories.len == 0
			&& res.symlinks.len == 0 && c.is_os_fs && c.probe_os_kind(norm) != vfs_kind_dir
	}
	if !is_missing_dir && need_sorted {
		sort_accessible_entries_inplace(mut res)
	}
	c.shard_lock(si)
	if is_missing_dir {
		c.shards[si].dirs_scanned.set_with_hash(norm, norm_h, 2)
	} else {
		mut ex := c.shards[si].ensure_extra()
		cached_val := CachedAccessibleEntries{
			entries: res
			sorted:  need_sorted
			fs_gen:  cur_gen
		}
		if norm !in ex.entries_ {
			ex.entries_[norm.clone()] = cached_val
		} else {
			ex.entries_[norm] = cached_val
		}
		if c.is_os_fs && norm != '' && !needs_path_norm(norm)
			&& c.shards[si].dirs_scanned.get_with_hash(norm, norm_h) == 0 {
			add_n := res.files.len + res.directories.len + res.symlinks.len
			if add_n > 0 {
				c.shards[si].kind_.reserve_additional(add_n, 24)
			}
			dir_idx := c.shards[si].kind_.intern_dir_view(norm)
			has_sep := norm[norm.len - 1] == `/`
			prefix_h, prefix_i := hash_dir_prefix_64(norm.str, norm.len)
			for fn_name in res.files {
				if fn_name.len > 0 {
					c.shards[si].kind_.set_joined_with_dir_idx(norm, dir_idx, has_sep,
						prefix_h, prefix_i, fn_name.str, fn_name.len, vfs_kind_file)
				}
			}
			for dn_name in res.directories {
				if dn_name.len > 0 {
					c.shards[si].kind_.set_joined_with_dir_idx(norm, dir_idx, has_sep,
						prefix_h, prefix_i, dn_name.str, dn_name.len, vfs_kind_dir)
				}
			}
			for sn_name in res.symlinks {
				if sn_name.len > 0 {
					c.shards[si].kind_.set_symlink_joined_with_dir_idx(norm, dir_idx,
						has_sep, prefix_h, prefix_i, sn_name.str, sn_name.len)
				}
			}
			c.shards[si].dirs_scanned.set_with_hash(norm, norm_h, 1)
		}
	}
	c.shard_unlock(si)
	c.shard_scan_unlock(si)
	$if linux && !freestanding && !syscalls {
		if is_missing_dir && c.is_os_fs && can_dir && !needs_path_norm(norm) {
			psi := int(u32(parent_h) & vfs_shard_mask)
			c.shard_lock(psi)
			if c.shards[psi].kind_.get_with_split_hash(norm, parent_len, norm_h) == 0 {
				c.shards[psi].kind_.set_with_hash(norm, norm_h, vfs_kind_missing)
			}
			c.shard_unlock(psi)
		}
	}
	return res
}

@[direct_array_access; inline]
fn realpath_target_has_inner_dotdot(buf &u8, n int) bool {
	mut seen_normal := false
	mut i := 0
	for i < n {
		for i < n && unsafe { buf[i] } == `/` {
			i++
		}
		if i >= n {
			break
		}
		start := i
		for i < n && unsafe { buf[i] } != `/` {
			i++
		}
		seg_len := i - start
		if seg_len == 1 && unsafe { buf[start] } == `.` {
			continue
		}
		if seg_len == 2 && unsafe { buf[start] == `.` && buf[start + 1] == `.` } {
			if seen_normal {
				return true
			}
			continue
		}
		seen_normal = true
	}
	return false
}

@[noinline]
fn readlink_target_linux(path string) ?string {
	$if linux && !freestanding && !syscalls {
		tls_ptr := fs.get_os_read_tls_scratch()
		owns_lbuf := isnil(tls_ptr) || path.len >= 4096
		lbuf := if owns_lbuf {
			unsafe { &u8(mem.alloc_noscan_raw(4096)) }
		} else {
			unsafe { tls_ptr + 4096 }
		}
		if isnil(lbuf) {
			return none
		}
		nlink := if unsafe { path.str[path.len] == 0 } {
			int(unsafe { C.syscall(C.SYS_readlinkat, voidptr(i64(-100)), voidptr(path.str), voidptr(lbuf), voidptr(i64(4095))) })
		} else {
			linux_readlinkat_nonnul(path, lbuf, 4095)
		}
		if nlink <= 0 || nlink >= 4095 || realpath_target_has_inner_dotdot(lbuf, nlink) {
			if owns_lbuf {
				unsafe {
					mem.free_noscan(lbuf)
				}
			}
			return none
		}
		out_ptr := unsafe { malloc_noscan(nlink + 1) }
		if isnil(out_ptr) {
			if owns_lbuf {
				unsafe {
					mem.free_noscan(lbuf)
				}
			}
			return none
		}
		unsafe {
			if nlink <= 24 {
				for i in 0 .. nlink {
					out_ptr[i] = lbuf[i]
				}
			} else {
				vmemcpy(out_ptr, lbuf, nlink)
			}
			out_ptr[nlink] = 0
		}
		if owns_lbuf {
			unsafe {
				mem.free_noscan(lbuf)
			}
		}
		return unsafe { tos(out_ptr, nlink) }
	}
	_ = path
	return none
}

@[inline]
fn vfs_heap_clone(s string) string {
	if s.len == 0 {
		return ''
	}
	unsafe {
		buf := malloc_noscan(s.len + 1)
		if isnil(buf) {
			return s
		}
		vmemcpy(buf, s.str, s.len)
		buf[s.len] = 0
		return tos(buf, s.len)
	}
}

@[noinline]
fn (c &ShardedDirCache) resolve_realpath_symlink_linux(path string, key_owned string, si int, psi int, parent_len int, full_h u64, orig_kind u8, depth int) ?string {
	$if linux && !freestanding && !syscalls {
		target_s := readlink_target_linux(path) or { return none }
		mut self := unsafe { c }
		norm_target := if target_s[0] == `/` {
			fs.normalize_path(target_s)
		} else {
			mut real_parent := ''
			if parent_len == 1 {
				real_parent = '/'
			} else {
				parent_view := unsafe {
					string{
						str:    path.str
						len:    parent_len
						is_lit: 1
					}
				}
				p_si := vfs_shard_idx(parent_view)
				self.shard_rlock(p_si)
				if !isnil(self.shards[p_si].extra) {
					if pv := self.shards[p_si].extra.realpath_[parent_view] {
						real_parent = pv
					}
				}
				self.shard_runlock(p_si)
				if real_parent == '' {
					parent_owned := vfs_heap_clone(path[..parent_len])
					real_parent = self.resolve_realpath_fast_linux(parent_owned, depth + 1) or {
						return none
					}
				}
			}
			joined := if real_parent == '/' {
				'/' + target_s
			} else {
				real_parent + '/' + target_s
			}
			fs.normalize_path(joined)
		}
		res := self.resolve_realpath_fast_linux(norm_target, depth + 1) or { return none }
		if orig_kind == vfs_kind_symlink {
			t_plen, t_can, t_ph, t_fh := split_parent_and_hash(norm_target)
			if t_can {
				t_psi := int(u32(t_ph) & vfs_shard_mask)
				self.shard_rlock(t_psi)
				tk := self.shards[t_psi].kind_.get_with_split_hash(norm_target, t_plen,
					t_fh)
				self.shard_runlock(t_psi)
				if tk != 0 {
					upgraded := if vfs_kind_is_dir(tk) {
						vfs_kind_sym_dir
					} else if vfs_kind_is_file(tk) {
						vfs_kind_sym_file
					} else {
						u8(0)
					}
					if upgraded != 0 {
						self.shard_lock(psi)
						if self.shards[psi].kind_.get_with_split_hash(key_owned, parent_len,
							full_h) == vfs_kind_symlink {
							self.shards[psi].kind_.set_with_hash(key_owned, full_h, upgraded)
						}
						self.shard_unlock(psi)
					}
				}
			}
		}
		ex_key := vfs_heap_clone(key_owned)
		ex_res := if res.str == key_owned.str { ex_key } else { vfs_heap_clone(res) }
		self.shard_lock(si)
		mut ex := self.shards[si].ensure_extra()
		ex.realpath_[ex_key] = ex_res
		self.shard_unlock(si)
		return ex_res
	}
	_ = path
	_ = key_owned
	_ = si
	_ = psi
	_ = parent_len
	_ = full_h
	_ = orig_kind
	_ = depth
	return none
}

fn (c &ShardedDirCache) resolve_realpath_fast_linux(path string, depth int) ?string {
	$if linux && !freestanding && !syscalls {
		if depth > 32 || !c.is_os_fs || path.len <= 1 || path[0] != `/` || needs_path_norm(path) {
			return none
		}
		mut self := unsafe { c }
		si := vfs_shard_idx(path)
		self.shard_rlock(si)
		if !isnil(self.shards[si].extra) {
			if v := self.shards[si].extra.realpath_[path] {
				self.shard_runlock(si)
				return v
			}
		}
		self.shard_runlock(si)

		parent_len, can_dir, parent_h, full_h := split_parent_and_hash(path)
		if !can_dir || parent_len <= 0 {
			return none
		}
		psi := int(u32(parent_h) & vfs_shard_mask)
		pview := unsafe {
			string{
				str:    path.str
				len:    parent_len
				is_lit: 1
			}
		}
		self.shard_rlock(psi)
		mut kind := self.shards[psi].kind_.get_with_split_hash(path, parent_len, full_h)
		mut ds := if kind == 0 {
			self.shards[psi].dirs_scanned.get_with_hash(pview, parent_h)
		} else {
			u8(0)
		}
		self.shard_runlock(psi)
		if kind == vfs_kind_missing || (kind == 0 && (ds == 1 || ds == 2)) {
			return none
		}
		mut probed_stat := fs.FileStat{}
		if kind == 0 {
			self.shard_scan_lock(psi)
			self.shard_rlock(psi)
			kind = self.shards[psi].kind_.get_with_split_hash(path, parent_len, full_h)
			ds = if kind == 0 {
				self.shards[psi].dirs_scanned.get_with_hash(pview, parent_h)
			} else {
				u8(0)
			}
			self.shard_runlock(psi)
			if kind == 0 && (ds == 1 || ds == 2) {
				self.shard_scan_unlock(psi)
				return none
			}
			if kind == 0 {
				mut lst := C.stat{}
				rc := if unsafe { path.str[path.len] == 0 } {
					int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&lst), voidptr(i64(0x100))) })
				} else {
					linux_newfstatat_nonnul(path, &lst, 0x100)
				}
				if rc != 0 {
					err_no := C.errno
					if err_no == C.ENOENT || err_no == C.ENOTDIR {
						miss_key := if unsafe { path.str[path.len] != 0 } {
							path.clone()
						} else {
							path
						}
						self.shard_lock(psi)
						if self.shards[psi].kind_.get_with_split_hash(miss_key, parent_len,
							full_h) == 0 {
							self.shards[psi].kind_.set_with_hash(miss_key, full_h, vfs_kind_missing)
						}
						self.shard_unlock(psi)
					}
					self.shard_scan_unlock(psi)
					return none
				}
				lm := lst.st_mode & os.s_ifmt
				if lm == os.s_ifdir {
					kind = vfs_kind_dir
					probed_stat = fs.FileStat{
						exists:     true
						is_dir:     true
						is_file:    false
						is_symlink: false
						size:       u64(lst.st_size)
						mtime_sec:  i64(lst.st_mtime)
						mtime_ns:   0
					}
				} else if lm == os.s_ifreg {
					kind = vfs_kind_file
					probed_stat = fs.FileStat{
						exists:     true
						is_dir:     false
						is_file:    true
						is_symlink: false
						size:       u64(lst.st_size)
						mtime_sec:  i64(lst.st_mtime)
						mtime_ns:   0
					}
				} else if lm == os.s_iflnk {
					kind = vfs_kind_symlink
				} else {
					self.shard_scan_unlock(psi)
					return none
				}
				pk_key := if unsafe { path.str[path.len] != 0 } { path.clone() } else { path }
				self.shard_lock(psi)
				if self.shards[psi].kind_.get_with_split_hash(pk_key, parent_len, full_h) == 0 {
					self.shards[psi].kind_.set_with_hash(pk_key, full_h, kind)
				}
				self.shard_unlock(psi)
			}
			self.shard_scan_unlock(psi)
		}
		if kind == vfs_kind_missing {
			return none
		}

		key_owned := if path.is_lit != 0 || unsafe { path.str[path.len] != 0 } {
			vfs_heap_clone(path)
		} else {
			path
		}

		if kind == vfs_kind_file || kind == vfs_kind_dir {
			mut real_parent := ''
			if parent_len == 1 {
				real_parent = '/'
			} else {
				parent_view := unsafe {
					string{
						str:    path.str
						len:    parent_len
						is_lit: 1
					}
				}
				p_si := vfs_shard_idx(parent_view)
				self.shard_rlock(p_si)
				if !isnil(self.shards[p_si].extra) {
					if pv := self.shards[p_si].extra.realpath_[parent_view] {
						real_parent = pv
					}
				}
				self.shard_runlock(p_si)
				if real_parent == '' {
					parent_owned := vfs_heap_clone(path[..parent_len])
					real_parent = self.resolve_realpath_fast_linux(parent_owned, depth) or {
						return none
					}
				}
			}
			res := if parent_len == 1 || (real_parent.len == parent_len
				&& unsafe { C.memcmp(real_parent.str, path.str, parent_len) == 0 }) {
				key_owned
			} else if real_parent.len == 1 && real_parent[0] == `/` {
				vfs_heap_clone(unsafe { path[parent_len..] })
			} else {
				base_part := unsafe {
					string{
						str:    path.str + parent_len
						len:    path.len - parent_len
						is_lit: 1
					}
				}
				real_parent + base_part
			}
			if kind != vfs_kind_file {
				self.shard_lock(si)
				mut ex := self.shards[si].ensure_extra()
				ex_key := if key_owned in ex.realpath_ {
					key_owned
				} else {
					vfs_heap_clone(key_owned)
				}
				ex_res := if res.str == key_owned.str { ex_key } else { res }
				ex.realpath_[ex_key] = ex_res
				if probed_stat.exists && ex_key !in ex.stat_ {
					ex.stat_[ex_key] = probed_stat
				}
				self.shard_unlock(si)
				return ex_res
			}
			return res
		}

		if kind == vfs_kind_symlink || kind == vfs_kind_sym_dir || kind == vfs_kind_sym_file {
			return self.resolve_realpath_symlink_linux(path, key_owned, si, psi, parent_len,
				full_h, kind, depth)
		}
	}
	_ = path
	_ = depth
	return none
}

// realpath returns the cached canonical real path for `path`.
pub fn (c &ShardedDirCache) realpath(path string) string {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	mut si := 0
	if en {
		si = vfs_shard_idx(path)
		self.shard_rlock(si)
		if !isnil(self.shards[si].extra) {
			if v := self.shards[si].extra.realpath_[path] {
				self.shard_runlock(si)
				return v
			}
		}
		self.shard_runlock(si)
		if fast_res := self.resolve_realpath_fast_linux(path, 0) {
			return fast_res
		}
	}
	base_path := if path.is_lit != 0 || (path.len > 0 && unsafe { path.str[path.len] != 0 }) {
		vfs_heap_clone(path)
	} else {
		path
	}
	if en {
		self.shard_scan_lock(si)
		self.shard_rlock(si)
		if !isnil(self.shards[si].extra) {
			if v := self.shards[si].extra.realpath_[base_path] {
				self.shard_runlock(si)
				self.shard_scan_unlock(si)
				return v
			}
		}
		self.shard_runlock(si)
		res := self.base.realpath(base_path)
		ex_key := vfs_heap_clone(base_path)
		ex_res := if res.str == base_path.str { ex_key } else { vfs_heap_clone(res) }
		self.shard_lock(si)
		mut ex := self.shards[si].ensure_extra()
		ex.realpath_[ex_key] = ex_res
		self.shard_unlock(si)
		self.shard_scan_unlock(si)
		return ex_res
	}
	return self.base.realpath(base_path)
}

// stat returns cached file metadata for `path`.
pub fn (c &ShardedDirCache) stat(path string) fs.FileStat {
	mut self := unsafe { c }
	en := stdatomic.load_u64(&self.enabled) != 0
	mut si := 0
	if en {
		si = vfs_shard_idx(path)
		self.shard_rlock(si)
		if !isnil(self.shards[si].extra) {
			if v := self.shards[si].extra.stat_[path] {
				self.shard_runlock(si)
				return v
			}
		}
		self.shard_runlock(si)
	}
	mut res := fs.FileStat{}
	$if linux && !freestanding && !syscalls {
		if self.is_os_fs && path.len > 0 {
			mut norm := ''
			mut parent_len := 0
			mut can_dir := false
			mut parent_h := u64(0)
			mut full_h := u64(0)
			mut psi := 0
			mut k_known := u8(0)
			if en {
				norm = trim_trailing_sep_fast(path)
				if !needs_path_norm(norm) {
					parent_len, can_dir, parent_h, full_h = split_parent_and_hash(norm)
					if can_dir {
						psi = int(u32(parent_h) & vfs_shard_mask)
						parent_view := unsafe {
							string{
								str:    norm.str
								len:    parent_len
								is_lit: 1
							}
						}
						self.shard_rlock(psi)
						k_known = self.shards[psi].kind_.get_with_split_hash(norm, parent_len,
							full_h)
						ds := if k_known == 0 {
							self.shards[psi].dirs_scanned.get_with_hash(parent_view, parent_h)
						} else {
							u8(0)
						}
						self.shard_runlock(psi)
						if k_known == vfs_kind_missing || (k_known == 0 && (ds == 1 || ds == 2)) {
							return fs.FileStat{}
						}
					}
				}
			}
			mut kind_val := u8(0)
			mut miss_errno := 0
			mut ok_stat := false
			mut is_broken_sym := false
			if k_known == vfs_kind_symlink || k_known == vfs_kind_sym_dir
				|| k_known == vfs_kind_sym_file || k_known == vfs_kind_sym_broken {
				mut st := C.stat{}
				rc := if unsafe { path.str[path.len] == 0 } {
					int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&st), voidptr(i64(0))) })
				} else {
					linux_newfstatat_nonnul(path, &st, 0)
				}
				if rc == 0 {
					ok_stat = true
					m := st.st_mode & os.s_ifmt
					kind_val = if m == os.s_ifdir {
						vfs_kind_sym_dir
					} else if m == os.s_ifreg {
						vfs_kind_sym_file
					} else {
						vfs_kind_symlink
					}
					res = fs.FileStat{
						exists:     true
						is_dir:     m == os.s_ifdir
						is_file:    m == os.s_ifreg
						is_symlink: true
						size:       u64(st.st_size)
						mtime_sec:  i64(st.st_mtime)
						mtime_ns:   0
					}
				} else {
					// Symlink may be dangling/broken or race-removed; verify via lstat
					mut lst_b := C.stat{}
					lrc_b := if unsafe { path.str[path.len] == 0 } {
						int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&lst_b), voidptr(i64(0x100))) })
					} else {
						linux_newfstatat_nonnul(path, &lst_b, 0x100)
					}
					if lrc_b == 0 {
						is_broken_sym = true
						kind_val = vfs_kind_symlink
						res = fs.FileStat{
							exists:     true
							is_symlink: true
							size:       u64(lst_b.st_size)
							mtime_sec:  i64(lst_b.st_mtime)
							mtime_ns:   0
						}
					} else {
						miss_errno = C.errno
					}
				}
			} else {
				mut lst := C.stat{}
				lrc := if unsafe { path.str[path.len] == 0 } {
					int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&lst), voidptr(i64(0x100))) })
				} else {
					linux_newfstatat_nonnul(path, &lst, 0x100)
				}
				if lrc == 0 {
					ok_stat = true
					lm := lst.st_mode & os.s_ifmt
					if lm == os.s_iflnk {
						mut st := C.stat{}
						rc := if unsafe { path.str[path.len] == 0 } {
							int(unsafe { C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str), voidptr(&st), voidptr(i64(0))) })
						} else {
							linux_newfstatat_nonnul(path, &st, 0)
						}
						if rc == 0 {
							m := st.st_mode & os.s_ifmt
							kind_val = if m == os.s_ifdir {
								vfs_kind_sym_dir
							} else if m == os.s_ifreg {
								vfs_kind_sym_file
							} else {
								vfs_kind_symlink
							}
							res = fs.FileStat{
								exists:     true
								is_dir:     m == os.s_ifdir
								is_file:    m == os.s_ifreg
								is_symlink: true
								size:       u64(st.st_size)
								mtime_sec:  i64(st.st_mtime)
								mtime_ns:   0
							}
						} else {
							is_broken_sym = true
							kind_val = vfs_kind_sym_broken
							res = fs.FileStat{
								exists:     true
								is_symlink: true
								size:       u64(lst.st_size)
								mtime_sec:  i64(lst.st_mtime)
								mtime_ns:   0
							}
						}
					} else {
						kind_val = if lm == os.s_ifdir {
							vfs_kind_dir
						} else if lm == os.s_ifreg {
							vfs_kind_file
						} else {
							u8(0)
						}
						res = fs.FileStat{
							exists:     true
							is_dir:     lm == os.s_ifdir
							is_file:    lm == os.s_ifreg
							is_symlink: false
							size:       u64(lst.st_size)
							mtime_sec:  i64(lst.st_mtime)
							mtime_ns:   0
						}
					}
				} else {
					miss_errno = C.errno
				}
			}
			if en {
				self.shard_lock(si)
				mut ex := self.shards[si].ensure_extra()
				stat_key := if path in ex.stat_ { path } else { path.clone() }
				ex.stat_[stat_key] = res
				self.shard_unlock(si)
				if can_dir {
					final_k := if ok_stat || is_broken_sym {
						kind_val
					} else if miss_errno == C.ENOENT || miss_errno == C.ENOTDIR {
						vfs_kind_missing
					} else {
						u8(0)
					}
					if final_k != 0 {
						self.shard_lock(psi)
						cur_k := self.shards[psi].kind_.get_with_split_hash(norm, parent_len,
							full_h)
						if cur_k == 0 || (cur_k == vfs_kind_symlink && final_k != vfs_kind_symlink) {
							self.shards[psi].kind_.set_with_hash(norm, full_h, final_k)
						}
						self.shard_unlock(psi)
					}
				}
			}
			return res
		}
	}
	res = self.base.stat(path)
	if en {
		self.shard_lock(si)
		mut ex := self.shards[si].ensure_extra()
		stat_key := if path in ex.stat_ { path } else { path.clone() }
		ex.stat_[stat_key] = res
		self.shard_unlock(si)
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
	single_threaded bool
	shards          [vfs_cache_shards]DirResModeShard
}

@[inline]
fn (c &DirResModeCache) shard_rlock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].mu.rlock()
	}
}

@[inline]
fn (c &DirResModeCache) shard_runlock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].mu.runlock()
	}
}

@[inline]
fn (c &DirResModeCache) shard_lock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].mu.lock()
	}
}

@[inline]
fn (c &DirResModeCache) shard_unlock(si int) {
	if !c.single_threaded {
		mut self := unsafe { c }
		self.shards[si].mu.unlock()
	}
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
	mut last_slash := -1
	mut has_bs := false
	for i := file_name.len - 1; i >= 0; i-- {
		ch := file_name[i]
		if ch == `/` {
			last_slash = i
			break
		}
		if ch == `\\` || ch == `:` {
			has_bs = true
			break
		}
	}
	mut dir := ''
	mut alloc_dir := false
	if !has_bs && last_slash >= 0 {
		dlen := if last_slash == 0 { 1 } else { last_slash }
		dir = unsafe {
			string{
				str:    file_name.str
				len:    dlen
				is_lit: 1
			}
		}
	} else {
		dir = fs.get_directory_path(file_name)
		alloc_dir = true
	}
	res := c.get_or_resolve_dir(file_name, dir, resolver, mk, mr)
	if alloc_dir && dir.len > 0 && dir.is_lit == 0 {
		unsafe {
			dir.free()
		}
	}
	return res
}

fn (mut c DirResModeCache) get_or_resolve_dir(file_name string, dir string, resolver &tsmod.ModuleResolver, mk tsmod.ModuleKind, mr tsmod.ModuleResolutionKind) tsmod.ResolutionMode {
	resolved, _ := c.get_or_resolve_dir_with_scope(file_name, dir, resolver, mk, mr)
	return resolved
}

@[noinline]
fn (mut c DirResModeCache) get_or_resolve_dir_with_scope(file_name string, dir string, resolver &tsmod.ModuleResolver, mk tsmod.ModuleKind, mr tsmod.ModuleResolutionKind) (tsmod.ResolutionMode, string) {
	if has_esm_extension_fast(file_name) {
		return .esnext, ''
	}
	if has_cjs_extension_fast(file_name) {
		return .commonjs, ''
	}
	if !(int(mk) >= int(tsmod.ModuleKind.node16) && int(mk) <= int(tsmod.ModuleKind.nodenext))
		&& mr != .node16 && mr != .nodenext {
		if mk.is_non_node_esm() || mk == .preserve {
			return .esnext, ''
		}
		return .commonjs, ''
	}
	si := vfs_shard_idx(dir)
	c.shard_rlock(si)
	cached := c.shards[si].modes.get(dir)
	c.shard_runlock(si)
	if cached != 0 {
		return unsafe { tsmod.ResolutionMode(cached - 1) }, ''
	}

	mut mut_res := unsafe { resolver }
	resolved, scope_dir := mut_res.get_default_resolution_mode_and_scope_dir(file_name)
	mode_val := u8(resolved) + 1
	c.shard_lock(si)
	c.shards[si].modes.set(dir, mode_val)
	c.shard_unlock(si)

	if scope_dir != '' && dir.len > scope_dir.len && dir.starts_with(scope_dir)
		&& (scope_dir == '/' || dir[scope_dir.len] == `/`) {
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
			asi := vfs_shard_idx(cur)
			c.shard_rlock(asi)
			already := c.shards[asi].modes.get(cur)
			c.shard_runlock(asi)
			if already == mode_val {
				break
			}
			c.shard_lock(asi)
			c.shards[asi].modes.set(cur, mode_val)
			c.shard_unlock(asi)
			if cur == scope_dir || cur == '/' {
				break
			}
		}
	}
	return resolved, scope_dir
}
