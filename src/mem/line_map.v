module mem

import math.bits
import simd

// 64-byte cache-line-aligned, append-only flat hash maps (inspired by ts-rattle's
// `goport_cell::lines::Lines`).
//
// Why LineMap exists alongside SwissMapU64[V]:
// - SwissMapU64[V] stores [ctrl | keys | vals] in three separate arrays (2-3 cache-line
//   fetches per hit when a cache overflows L2/L3).
// - LineMap packs tags/metadata, keys, and values inside the SAME 64-byte aligned
//   cache line, so a hit costs a single DRAM fetch with zero dependent pointer chase.
// - No delete() is supported; entries stay densely packed at slots [0..used) per line
//   and probing stops at the first non-full line.
//
// Follow-up checker integration candidates (read-only audit, not wired in this patch):
// 1. `Checker.instantiation_cache` (`src/checker/checker.v:336`, `TypeId -> TypeId`,
//    initialized at `src/checker/fast_check.v:4620,5142,5145`, pruned at
//    `src/checker/checker.v:1594-1596`, `fast_check.v:5329-5331,5490-5492`,
//    hot lookups at `src/checker/checker_types.v:16030,16080,16203,16220,16372,16438`).
//    Drop-in target for `LineMapU64U32` (never calls delete(); u32 cast on TypeId).
// 2. `Checker.sig_inst_cache` (`src/checker/checker.v:337`, `(SignatureId, MapperId) -> SignatureId`,
//    initialized at `src/checker/fast_check.v:4621,5143,5146`, pruned at
//    `src/checker/checker.v:1598-1600`, `fast_check.v:5333-5335,5494-5496`,
//    hot lookups at `src/checker/checker_types.v:20755,21030,21043,21266,21279,21310,21318,21343`).
//    Drop-in target for `LineMapU64U32` (never calls delete(); u32 cast on SignatureId).
// 3. `Checker.fast_node_types` (`src/checker/checker.v:320`, `(FileId, NodeId) -> TypeId`,
//    initialized at `src/checker/checker.v:862`, pruned at `fast_check.v:5308-5310,5321-5323,5482-5484`,
//    hot lookups at `checker_types.v:4929,4945,4976` and `checker_expr.v:10562,11517,11812`).
//    Drop-in target for `LineMapU64U32`.
// 4. `RelationCache.local_map` (`src/checker/relater.v:263`, `(TypeId, TypeId) -> u8` Ternary,
//    read/write at `src/checker/relater.v:511,519,627,663,685-686,742,769`; never cleared/deleted).
//    Exact 1-line drop-in target for `LineMapU64U8` (single-threaded / non-shared relation cache).
// 5. Additional grow-only `u64 -> u32` candidates: `UnionPropStore.local_map`
//    (`src/checker/type_store.v:2212,2225,2250,2335,2369,2382`, already raw `u32`),
//    `Checker.evaluated_mapped_types` (`src/checker/checker.v:333`, `checker_types.v:3501,6634`),
//    `Checker.expanded_alias_cache` (`src/checker/checker.v:448`, `checker_types.v:1410,1427`),
//    `Checker.object_prop_cache` (`src/checker/checker.v:447`, `checker_expr.v:14367,14388-14389,14397`;
//    small/L1-resident so lower priority than 1-4).
// 6. Additional grow-only `u64 -> u8` candidates: `Checker.has_tp_cache` (`checker.v:367`),
//    `Checker.outer_tp_cache` (`checker.v:366`), `Checker.object_has_tp_cache` (`checker.v:338`),
//    `Checker.object_free_tp_cache` (`checker.v:339`).
//    Note: `Checker.symbol_links` (`checker.v:321`, `types.v:849`) stores ~40B `SymbolLinks`
//    structs and must stay on `SwissMapU64[SymbolLinks]`.
//
// Byte-size comparison (per slot / at max load factor):
// - `SwissMapU64[u32]`: 1B ctrl + 8B key + 4B val = 13 B/slot (14.86 B/entry at 7/8 max load)
// - `LineMapU64U32`:    4-way 64B line = 16 B/slot (21.33 B/entry at 3/4 max load; 1 fetch on hit)
// - `SwissMapU64[u8]`:  1B ctrl + 8B key + 1B val = 10 B/slot (11.43 B/entry at 7/8 max load)
// - `LineMapU64U8`:     7-way 64B line = 9.14 B/slot (12.80 B/entry at 5/7 max load; 1 fetch on hit)

$if (linux || macos) && !freestanding && !syscalls {
	#include <stdlib.h>

	fn C.posix_memalign(memptr &voidptr, alignment uint, size uint) i32
}

const line_golden_mul = u64(0x9e37_79b9_7f4a_7c15)
const line_max_cap_lines = 1 << 24 // 1 GiB max backing table (48M u32 / 80M u8 entries)
const line_u32_max_gen = u32(0xffff_fffe)

// mix_line_key applies an invertible golden-ratio multiply and high-to-low fold.
// Because line_golden_mul is odd and (t -> t ^ (t >> 32)) is an involution,
// mix_line_key is a bijection over all 2^64 u64 keys.
@[ignore_overflow; inline; noalloc]
pub fn mix_line_key(x u64) u64 {
	t := x * line_golden_mul
	return t ^ (t >> 32)
}

@[inline; must_use; returns_owned: 'free_noscan']
fn alloc_aligned64_zero(bytes uint) voidptr {
	sz := if bytes == 0 { uint(64) } else { bytes }
	$if (linux || macos) && !freestanding && !syscalls {
		mut raw := voidptr(nil)
		if unsafe { C.posix_memalign(&raw, uint(64), sz) } == 0 && !isnil(raw) {
			unsafe {
				C.memset(raw, 0, sz)
			}
			return raw
		}
		panic('alloc_aligned64_zero: out of memory')
	}
	return alloc_noscan_zero(sz)
}

// ============================================================================
// LineMapU64U32: 4-way 64B cache-line-aligned append-only u64 -> u32 hash map
// ============================================================================

// Exact 64-byte cache-line bucket (4-way associative, SoA layout):
//   [0..16)  hi   [4]u32  high 32 bits of mix_line_key(key) (SIMD-compared)
//   [16..32) lo   [4]u32  low 32 bits of mix_line_key(key) (home line index on rehash)
//   [32..48) meta [4]u32  0 = empty; == gen means live in current generation
//   [48..64) vals [4]u32  stored 32-bit value
// All fields are naturally 4-byte aligned; backing array is 64-byte aligned via
// posix_memalign so every bucket occupies exactly one 64B cache line.
struct LineBucketU64U32 {
mut:
	hi   [4]u32
	lo   [4]u32
	meta [4]u32
	vals [4]u32
}

// line_bucket_u64_u32_bytes returns sizeof(LineBucketU64U32) (64 bytes).
@[inline; noalloc]
pub fn line_bucket_u64_u32_bytes() int {
	return int(sizeof(LineBucketU64U32))
}

@[inline]
fn splat_u32x4_fast(x u32) simd.U32x4 {
	pair := u64(x) | (u64(x) << 32)
	mut v := simd.U32x4{}
	unsafe {
		C.memcpy(&v, &pair, 8)
		C.memcpy(&u8(&v) + 8, &pair, 8)
	}
	return v
}

@[inline]
fn line_eq_hi4(ln &LineBucketU64U32, splat_hi simd.U32x4) u16 {
	mut v_hi := simd.U32x4{}
	unsafe {
		C.memcpy(&v_hi, &ln.hi[0], 16)
	}
	m32 := v_hi.eq(splat_hi)
	mut m8 := simd.Mask8x16{}
	unsafe {
		C.memcpy(&m8, &m32, 16)
	}
	return m8.bitmask()
}

pub struct LineMapU64U32 {
mut:
	lines     &LineBucketU64U32 = unsafe { nil }
	cap_lines int
	mask      u32
	len       int
	grow      int
	gen       u32 = 1
}

// new_line_map_u64_u32 allocates a 64B-aligned append-only u64 -> u32 LineMap.
// Passing initial_cap <= 0 defers allocation until the first set() or reserve().
@[must_use]
pub fn new_line_map_u64_u32(initial_cap int) LineMapU64U32 {
	if initial_cap <= 0 {
		return LineMapU64U32{
			gen: 1
		}
	}
	mut cap_lines := 1
	target_lines := (initial_cap + 2) / 3
	for cap_lines < target_lines {
		cap_lines <<= 1
	}
	if cap_lines > line_max_cap_lines {
		panic('new_line_map_u64_u32: capacity overflow')
	}
	lines := unsafe { &LineBucketU64U32(alloc_aligned64_zero(uint(cap_lines) * uint(64))) }
	return LineMapU64U32{
		lines:     lines
		cap_lines: cap_lines
		mask:      u32(cap_lines - 1)
		grow:      cap_lines * 3
		gen:       1
	}
}

@[direct_array_access; noinline]
fn (mut m LineMapU64U32) rehash(new_cap_lines int) {
	if new_cap_lines <= 0 || new_cap_lines > line_max_cap_lines {
		panic('LineMapU64U32.rehash: capacity overflow')
	}
	old_lines := m.lines
	old_cap := m.cap_lines
	old_gen := if m.gen == 0 { u32(1) } else { m.gen }
	new_lines := unsafe { &LineBucketU64U32(alloc_aligned64_zero(uint(new_cap_lines) * uint(64))) }
	new_mask := u32(new_cap_lines - 1)
	if !isnil(old_lines) {
		for li in 0 .. old_cap {
			old_ln := unsafe { &old_lines[li] }
			for i in 0 .. 4 {
				if old_ln.meta[i] != old_gen {
					break
				}
				mut at := old_ln.lo[i] & new_mask
				for {
					mut dst := unsafe { &new_lines[at] }
					cnt := int(dst.meta[0] == 1) + int(dst.meta[1] == 1) + int(dst.meta[2] == 1) +
						int(dst.meta[3] == 1)
					if cnt < 4 {
						dst.hi[cnt] = old_ln.hi[i]
						dst.lo[cnt] = old_ln.lo[i]
						dst.meta[cnt] = 1
						dst.vals[cnt] = old_ln.vals[i]
						break
					}
					at = (at + 1) & new_mask
				}
			}
		}
		free_noscan(old_lines)
	}
	m.lines = new_lines
	m.cap_lines = new_cap_lines
	m.mask = new_mask
	m.grow = new_cap_lines * 3
	m.gen = 1
}

@[direct_array_access; noinline]
fn (mut m LineMapU64U32) insert_new(hi u32, lo u32, val u32) {
	g := m.gen
	mut at := lo & m.mask
	for {
		mut ln := unsafe { &m.lines[at] }
		cnt := int(ln.meta[0] == g) + int(ln.meta[1] == g) + int(ln.meta[2] == g) +
			int(ln.meta[3] == g)
		if cnt < 4 {
			ln.hi[cnt] = hi
			ln.lo[cnt] = lo
			ln.meta[cnt] = g
			ln.vals[cnt] = val
			m.len++
			return
		}
		at = (at + 1) & m.mask
	}
}

// reserve ensures the map can hold at least `min_entries` entries without rehashing.
pub fn (mut m LineMapU64U32) reserve(min_entries int) {
	if min_entries <= m.grow {
		return
	}
	mut cap_lines := if m.cap_lines > 1 { m.cap_lines } else { 1 }
	target_lines := (min_entries + 2) / 3
	for cap_lines < target_lines {
		cap_lines <<= 1
	}
	if cap_lines > m.cap_lines {
		m.rehash(cap_lines)
	}
}

// set inserts or overwrites `key -> val`. Supports all 2^64 u64 keys (including 0 and max_u64).
@[direct_array_access; inline]
pub fn (mut m LineMapU64U32) set(key u64, val u32) {
	if _unlikely_(m.cap_lines == 0) {
		m.rehash(1)
	}
	h := mix_line_key(key)
	hi := u32(h >> 32)
	lo := u32(h)
	g := m.gen
	splat_hi := splat_u32x4_fast(hi)
	mut at := lo & m.mask
	for {
		mut ln := unsafe { &m.lines[at] }
		mut bm := line_eq_hi4(ln, splat_hi)
		for bm != 0 {
			i := bits.trailing_zeros_16(bm) >> 2
			if ln.lo[i] == lo && ln.meta[i] == g {
				ln.vals[i] = val
				return
			}
			bm &= u16(0xffff) ^ (u16(0xf) << u16(i << 2))
		}
		if _likely_(ln.meta[3] != g) {
			if _unlikely_(m.len >= m.grow) {
				m.rehash(m.cap_lines * 2)
				m.insert_new(hi, lo, val)
				return
			}
			cnt := int(ln.meta[0] == g) + int(ln.meta[1] == g) + int(ln.meta[2] == g)
			ln.hi[cnt] = hi
			ln.lo[cnt] = lo
			ln.meta[cnt] = g
			ln.vals[cnt] = val
			m.len++
			return
		}
		at = (at + 1) & m.mask
	}
}

@[direct_array_access; noinline]
fn (m &LineMapU64U32) get_slow(splat_hi simd.U32x4, lo u32, g u32, start_at u32, start_bm u16) ?u32 {
	mut at := start_at
	mut bm := start_bm
	for {
		ln := unsafe { &m.lines[at] }
		for bm != 0 {
			i := bits.trailing_zeros_16(bm) >> 2
			if ln.lo[i] == lo && ln.meta[i] == g {
				return ln.vals[i]
			}
			bm &= u16(0xffff) ^ (u16(0xf) << u16(i << 2))
		}
		if ln.meta[3] != g {
			return none
		}
		at = (at + 1) & m.mask
		bm = line_eq_hi4(unsafe { &m.lines[at] }, splat_hi)
	}
	return none
}

// get returns the value mapped to `key`, or none if absent.
@[direct_array_access; inline]
pub fn (m &LineMapU64U32) get(key u64) ?u32 {
	if _unlikely_(m.len == 0 || m.cap_lines == 0) {
		return none
	}
	h := mix_line_key(key)
	hi := u32(h >> 32)
	lo := u32(h)
	g := m.gen
	at := lo & m.mask
	ln := unsafe { &m.lines[at] }
	splat_hi := splat_u32x4_fast(hi)
	mut bm := line_eq_hi4(ln, splat_hi)
	if _likely_(bm != 0) {
		i := bits.trailing_zeros_16(bm) >> 2
		if _likely_(ln.lo[i] == lo && ln.meta[i] == g) {
			return ln.vals[i]
		}
		bm &= u16(0xffff) ^ (u16(0xf) << u16(i << 2))
		if bm == 0 && ln.meta[3] != g {
			return none
		}
		return m.get_slow(splat_hi, lo, g, at, bm)
	}
	if _likely_(ln.meta[3] != g) {
		return none
	}
	next_at := (at + 1) & m.mask
	return m.get_slow(splat_hi, lo, g, next_at, line_eq_hi4(unsafe { &m.lines[next_at] },
		splat_hi))
}

// get_or_default returns the value mapped to `key`, or `default_val` if absent.
@[inline]
pub fn (m &LineMapU64U32) get_or_default(key u64, default_val u32) u32 {
	if val := m.get(key) {
		return val
	}
	return default_val
}

// contains returns true if `key` exists in the map.
@[inline]
pub fn (m &LineMapU64U32) contains(key u64) bool {
	if _ := m.get(key) {
		return true
	}
	return false
}

// count returns the number of live entries.
@[inline; noalloc]
pub fn (m &LineMapU64U32) count() int {
	return m.len
}

// alloc_bytes returns the size in bytes of the 64B-aligned backing buffer.
@[inline; noalloc]
pub fn (m &LineMapU64U32) alloc_bytes() u64 {
	return u64(m.cap_lines) * 64
}

// data_ptr returns the backing buffer pointer (guaranteed 64-byte aligned when non-nil).
@[inline; noalloc]
pub fn (m &LineMapU64U32) data_ptr() voidptr {
	return voidptr(m.lines)
}

// clear invalidates all entries in O(1) via generation increment, only zeroing
// the backing buffer once every 2^32 - 2 clears on wraparound.
@[inline]
pub fn (mut m LineMapU64U32) clear() {
	if _unlikely_(m.len == 0) {
		return
	}
	if m.cap_lines > 0 && !isnil(m.lines) {
		if _unlikely_(m.gen >= line_u32_max_gen || m.gen == 0) {
			unsafe {
				C.memset(m.lines, 0, uint(m.cap_lines) * uint(64))
			}
			m.gen = 1
		} else {
			m.gen++
		}
	}
	m.len = 0
}

// shrink_to_fit reduces the backing buffer to fit the current live entries.
// When empty, releases the backing buffer completely.
pub fn (mut m LineMapU64U32) shrink_to_fit() {
	if m.cap_lines <= 1 {
		if m.len == 0 && !isnil(m.lines) {
			m.free()
		}
		return
	}
	if m.len == 0 {
		m.free()
		return
	}
	mut cap_lines := 1
	target_lines := (m.len + 2) / 3
	for cap_lines < target_lines {
		cap_lines <<= 1
	}
	if cap_lines < m.cap_lines {
		m.rehash(cap_lines)
	}
}

// free releases the 64B-aligned backing buffer. Safe to call repeatedly and reuse afterward.
pub fn (mut m LineMapU64U32) free() {
	free_noscan(m.lines)
	m.lines = unsafe { nil }
	m.cap_lines = 0
	m.mask = 0
	m.len = 0
	m.grow = 0
	m.gen = 1
}

// ============================================================================
// LineMapU64U8: 7-way 64B cache-line-aligned append-only u64 -> u8 hash map
// ============================================================================

// Exact 64-byte cache-line bucket (7-way associative):
//   [0..56)  keys [7]u64  raw 64-bit keys (zero sentinel restrictions; 0 & max_u64 valid)
//   [56..63) vals [7]u8   stored 8-bit values
//   [63..64) used u8      occupied slot count (0..7), packed from slot 0
// Backing array is zero-initialized on alloc/clear so keys[used..7] are always initialized.
struct LineBucketU64U8 {
mut:
	keys [7]u64
	vals [7]u8
	used u8
}

// line_bucket_u64_u8_bytes returns sizeof(LineBucketU64U8) (64 bytes).
@[inline; noalloc]
pub fn line_bucket_u64_u8_bytes() int {
	return int(sizeof(LineBucketU64U8))
}

@[inline; noalloc]
fn line_match_u64_7(ln &LineBucketU64U8, key u64, cnt int) u32 {
	valid := (u32(1) << (u32(cnt) & u32(7))) - 1
	return (u32(ln.keys[0] == key) | (u32(ln.keys[1] == key) << 1) | (u32(ln.keys[2] == key) << 2) | (u32(ln.keys[3] == key) << 3) | (u32(ln.keys[4] == key) << 4) | (u32(ln.keys[5] == key) << 5) | (u32(ln.keys[6] == key) << 6)) & valid
}

pub struct LineMapU64U8 {
mut:
	lines     &LineBucketU64U8 = unsafe { nil }
	cap_lines int
	mask      u32
	len       int
	grow      int
}

// new_line_map_u64_u8 allocates a 64B-aligned append-only u64 -> u8 LineMap.
// Passing initial_cap <= 0 defers allocation until the first set() or reserve().
@[must_use]
pub fn new_line_map_u64_u8(initial_cap int) LineMapU64U8 {
	if initial_cap <= 0 {
		return LineMapU64U8{}
	}
	mut cap_lines := 1
	target_lines := (initial_cap + 4) / 5
	for cap_lines < target_lines {
		cap_lines <<= 1
	}
	if cap_lines > line_max_cap_lines {
		panic('new_line_map_u64_u8: capacity overflow')
	}
	lines := unsafe { &LineBucketU64U8(alloc_aligned64_zero(uint(cap_lines) * uint(64))) }
	return LineMapU64U8{
		lines:     lines
		cap_lines: cap_lines
		mask:      u32(cap_lines - 1)
		grow:      cap_lines * 5
	}
}

@[direct_array_access; noinline]
fn (mut m LineMapU64U8) rehash(new_cap_lines int) {
	if new_cap_lines <= 0 || new_cap_lines > line_max_cap_lines {
		panic('LineMapU64U8.rehash: capacity overflow')
	}
	old_lines := m.lines
	old_cap := m.cap_lines
	new_lines := unsafe { &LineBucketU64U8(alloc_aligned64_zero(uint(new_cap_lines) * uint(64))) }
	new_mask := u32(new_cap_lines - 1)
	if !isnil(old_lines) {
		for li in 0 .. old_cap {
			old_ln := unsafe { &old_lines[li] }
			cnt := int(old_ln.used)
			for i in 0 .. cnt {
				k := old_ln.keys[i]
				mut at := u32(mix_line_key(k)) & new_mask
				for {
					mut dst := unsafe { &new_lines[at] }
					dc := int(dst.used)
					if dc < 7 {
						dst.keys[dc] = k
						dst.vals[dc] = old_ln.vals[i]
						dst.used = u8(dc + 1)
						break
					}
					at = (at + 1) & new_mask
				}
			}
		}
		free_noscan(old_lines)
	}
	m.lines = new_lines
	m.cap_lines = new_cap_lines
	m.mask = new_mask
	m.grow = new_cap_lines * 5
}

@[direct_array_access; noinline]
fn (mut m LineMapU64U8) insert_new(key u64, lo u32, val u8) {
	mut at := lo & m.mask
	for {
		mut ln := unsafe { &m.lines[at] }
		cnt := int(ln.used)
		if cnt < 7 {
			ln.keys[cnt] = key
			ln.vals[cnt] = val
			ln.used = u8(cnt + 1)
			m.len++
			return
		}
		at = (at + 1) & m.mask
	}
}

// reserve ensures the map can hold at least `min_entries` entries without rehashing.
pub fn (mut m LineMapU64U8) reserve(min_entries int) {
	if min_entries <= m.grow {
		return
	}
	mut cap_lines := if m.cap_lines > 1 { m.cap_lines } else { 1 }
	target_lines := (min_entries + 4) / 5
	for cap_lines < target_lines {
		cap_lines <<= 1
	}
	if cap_lines > m.cap_lines {
		m.rehash(cap_lines)
	}
}

// set inserts or overwrites `key -> val`. Supports all 2^64 u64 keys (including 0 and max_u64).
@[direct_array_access; inline]
pub fn (mut m LineMapU64U8) set(key u64, val u8) {
	if _unlikely_(m.cap_lines == 0) {
		m.rehash(1)
	}
	h := mix_line_key(key)
	lo := u32(h)
	mut at := lo & m.mask
	for {
		mut ln := unsafe { &m.lines[at] }
		cnt := int(ln.used)
		if cnt > 0 {
			bm := line_match_u64_7(ln, key, cnt)
			if bm != 0 {
				ln.vals[bits.trailing_zeros_32(bm)] = val
				return
			}
		}
		if _likely_(cnt < 7) {
			if _unlikely_(m.len >= m.grow) {
				m.rehash(m.cap_lines * 2)
				m.insert_new(key, lo, val)
				return
			}
			ln.keys[cnt] = key
			ln.vals[cnt] = val
			ln.used = u8(cnt + 1)
			m.len++
			return
		}
		at = (at + 1) & m.mask
	}
}

@[direct_array_access; noinline]
fn (m &LineMapU64U8) get_slow(key u64, start_at u32) ?u8 {
	mut at := start_at
	for {
		ln := unsafe { &m.lines[at] }
		cnt := int(ln.used)
		if cnt == 0 {
			return none
		}
		bm := line_match_u64_7(ln, key, cnt)
		if bm != 0 {
			return ln.vals[bits.trailing_zeros_32(bm)]
		}
		if cnt < 7 {
			return none
		}
		at = (at + 1) & m.mask
	}
	return none
}

// get returns the value mapped to `key`, or none if absent.
@[direct_array_access; inline]
pub fn (m &LineMapU64U8) get(key u64) ?u8 {
	if _unlikely_(m.len == 0 || m.cap_lines == 0) {
		return none
	}
	at := u32(mix_line_key(key)) & m.mask
	ln := unsafe { &m.lines[at] }
	cnt := int(ln.used)
	if _unlikely_(cnt == 0) {
		return none
	}
	bm := line_match_u64_7(ln, key, cnt)
	if _likely_(bm != 0) {
		return ln.vals[bits.trailing_zeros_32(bm)]
	}
	if _likely_(cnt < 7) {
		return none
	}
	return m.get_slow(key, (at + 1) & m.mask)
}

// get_or_default returns the value mapped to `key`, or `default_val` if absent.
@[inline]
pub fn (m &LineMapU64U8) get_or_default(key u64, default_val u8) u8 {
	if val := m.get(key) {
		return val
	}
	return default_val
}

// contains returns true if `key` exists in the map.
@[inline]
pub fn (m &LineMapU64U8) contains(key u64) bool {
	if _ := m.get(key) {
		return true
	}
	return false
}

// count returns the number of live entries.
@[inline; noalloc]
pub fn (m &LineMapU64U8) count() int {
	return m.len
}

// alloc_bytes returns the size in bytes of the 64B-aligned backing buffer.
@[inline; noalloc]
pub fn (m &LineMapU64U8) alloc_bytes() u64 {
	return u64(m.cap_lines) * 64
}

// data_ptr returns the backing buffer pointer (guaranteed 64-byte aligned when non-nil).
@[inline; noalloc]
pub fn (m &LineMapU64U8) data_ptr() voidptr {
	return voidptr(m.lines)
}

// clear zeroes the backing buffer and resets count to 0 while keeping capacity.
@[inline]
pub fn (mut m LineMapU64U8) clear() {
	if _unlikely_(m.len == 0) {
		return
	}
	if m.cap_lines > 0 && !isnil(m.lines) {
		unsafe {
			C.memset(m.lines, 0, uint(m.cap_lines) * uint(64))
		}
	}
	m.len = 0
}

// shrink_to_fit reduces the backing buffer to fit the current live entries.
// When empty, releases the backing buffer completely.
pub fn (mut m LineMapU64U8) shrink_to_fit() {
	if m.cap_lines <= 1 {
		if m.len == 0 && !isnil(m.lines) {
			m.free()
		}
		return
	}
	if m.len == 0 {
		m.free()
		return
	}
	mut cap_lines := 1
	target_lines := (m.len + 4) / 5
	for cap_lines < target_lines {
		cap_lines <<= 1
	}
	if cap_lines < m.cap_lines {
		m.rehash(cap_lines)
	}
}

// free releases the 64B-aligned backing buffer. Safe to call repeatedly and reuse afterward.
pub fn (mut m LineMapU64U8) free() {
	free_noscan(m.lines)
	m.lines = unsafe { nil }
	m.cap_lines = 0
	m.mask = 0
	m.len = 0
	m.grow = 0
}
