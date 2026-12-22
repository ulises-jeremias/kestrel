module core

import simd
import sync
import sync.stdatomic

// ============================================================================
// 1. Flat BumpArena & SlabPool (32-bit handle-indexed, zero V-managed ptrs)
// ============================================================================

pub struct BumpArena {
pub mut:
	data []u8
	used u64
}

pub fn new_bump_arena(initial_cap u64) BumpArena {
	cap := if initial_cap < 4096 { u64(4096) } else { initial_cap }
	return BumpArena{
		data: []u8{len: int(cap), cap: int(cap)}
		used: 0
	}
}

@[inline]
pub fn (mut a BumpArena) alloc_bytes(n u64, align u64) u32 {
	mask := align - 1
	aligned := (a.used + mask) & ~mask
	end := aligned + n
	if end > u64(a.data.len) {
		mut new_cap := u64(a.data.len) * 2
		if new_cap < end {
			new_cap = end + (end >> 1)
		}
		unsafe {
			a.data.grow_len(int(new_cap) - a.data.len)
		}
	}
	a.used = end
	return u32(aligned)
}

@[inline]
pub fn (mut a BumpArena) alloc_u32_slice(count int) u32 {
	return a.alloc_bytes(u64(count) * 4, 4) >> 2
}

@[inline]
pub fn (mut a BumpArena) reset() {
	a.used = 0
}

pub fn (mut a BumpArena) free() {
	unsafe {
		a.data.free()
	}
	a.used = 0
}

// FlatNode mimics Kestrel's 24-byte NodeHeader + 2 u32 slots = 32 bytes/node.
pub struct FlatNode {
pub mut:
	kind   u16
	class  u8
	bits   u8
	flags  u32
	parent u32
	pos    i32
	end    i32
	id     u32
	slot0  u32
	slot1  u32
}

pub struct NodeSlabPool {
pub mut:
	nodes []FlatNode
}

pub fn new_node_slab_pool(initial_cap int) NodeSlabPool {
	mut nodes := []FlatNode{cap: initial_cap}
	// Slot 0 = NIL node
	nodes << FlatNode{}
	return NodeSlabPool{
		nodes: nodes
	}
}

@[inline]
pub fn (mut p NodeSlabPool) push(n FlatNode) u32 {
	idx := u32(p.nodes.len)
	p.nodes << n
	return idx
}

pub fn (mut p NodeSlabPool) free() {
	unsafe {
		p.nodes.free()
	}
}

// ============================================================================
// 2. FlatMapU32: Open-addressing power-of-2 linear-probing u32->u32 hash map
//    Sentinel empty key = 0xFFFF_FFFF
// ============================================================================

const empty_key_u32 = u32(0xffff_ffff)

struct FlatSlotU32 {
mut:
	key u32
	val u32
}

pub struct FlatMapU32 {
mut:
	slots []FlatSlotU32
	mask  u32
	len   int
	grow  int
}

pub fn new_flat_map_u32(initial_cap int) FlatMapU32 {
	mut cap := 16
	for cap < initial_cap * 2 {
		cap <<= 1
	}
	mut slots := []FlatSlotU32{len: cap, init: FlatSlotU32{
		key: empty_key_u32
		val: 0
	}}
	return FlatMapU32{
		slots: slots
		mask: u32(cap - 1)
		len: 0
		grow: (cap * 3) >> 2
	}
}

@[inline]
fn hash_u32(x u32) u32 {
	mut h := x
	h ^= h >> 16
	h *= u32(0x7feb352d)
	h ^= h >> 15
	h *= u32(0x846ca68b)
	h ^= h >> 16
	return h
}

@[direct_array_access]
fn (mut m FlatMapU32) rehash() {
	old := m.slots
	new_cap := old.len * 2
	m.slots = []FlatSlotU32{len: new_cap, init: FlatSlotU32{
		key: empty_key_u32
		val: 0
	}}
	m.mask = u32(new_cap - 1)
	m.grow = (new_cap * 3) >> 2
	m.len = 0
	for i in 0 .. old.len {
		k := old[i].key
		if k != empty_key_u32 {
			m.set(k, old[i].val)
		}
	}
	unsafe {
		old.free()
	}
}

@[direct_array_access; inline]
pub fn (mut m FlatMapU32) set(key u32, val u32) {
	if m.len >= m.grow {
		m.rehash()
	}
	mut idx := hash_u32(key) & m.mask
	for {
		k := m.slots[idx].key
		if k == empty_key_u32 {
			m.slots[idx].key = key
			m.slots[idx].val = val
			m.len++
			return
		}
		if k == key {
			m.slots[idx].val = val
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access; inline]
pub fn (m &FlatMapU32) get(key u32) ?u32 {
	mut idx := hash_u32(key) & m.mask
	for {
		k := m.slots[idx].key
		if k == key {
			return m.slots[idx].val
		}
		if k == empty_key_u32 {
			return none
		}
		idx = (idx + 1) & m.mask
	}
}

pub fn (mut m FlatMapU32) free() {
	unsafe {
		m.slots.free()
	}
}

// ============================================================================
// 3. SIMD (vlib/simd) vs Pure-V u64 SWAR Byte Scanners
// ============================================================================

const swar_ones = u64(0x0101_0101_0101_0101)
const swar_highs = u64(0x8080_8080_8080_8080)

@[inline]
fn has_zero_byte(x u64) bool {
	return ((x - swar_ones) & ~x & swar_highs) != 0
}

@[inline]
fn has_byte(x u64, splat u64) bool {
	return has_zero_byte(x ^ splat)
}

@[direct_array_access; inline]
fn load_u64_le(buf []u8, pos int) u64 {
	mut w := u64(0)
	unsafe {
		C.memcpy(&w, &buf[pos], 8)
	}
	return w
}

// Count newlines / find newline positions (representative of LineMap + line comment scan)
@[direct_array_access; noinline]
pub fn scan_newlines_swar(buf []u8) int {
	mut count := 0
	mut i := 0
	n := buf.len
	nl_splat := u64(0x0a0a_0a0a_0a0a_0a0a)
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		mut eq := ((w ^ nl_splat) - swar_ones) & ~(w ^ nl_splat) & swar_highs
		for eq != 0 {
			count++
			eq &= eq - 1
		}
		i += 8
	}
	for i < n {
		if buf[i] == `\n` {
			count++
		}
		i++
	}
	return count
}

@[direct_array_access; noinline]
pub fn scan_newlines_simd(buf []u8) int {
	mut count := 0
	mut i := 0
	n := buf.len
	nl := simd.splat_u8x16(`\n`)
	for i + 16 <= n {
		v := simd.load_u8x16_at(buf, i)
		m := v.eq(nl)
		if m.any() {
			count += m.count()
		}
		i += 16
	}
	for i < n {
		if buf[i] == `\n` {
			count++
		}
		i++
	}
	return count
}

// Scan to end of double-quoted string (or backslash escape / newline / EOF)
@[direct_array_access; noinline]
pub fn find_string_end_swar(buf []u8, start int) int {
	mut i := start
	n := buf.len
	quote_splat := u64(0x2222_2222_2222_2222) // '"'
	bs_splat := u64(0x5c5c_5c5c_5c5c_5c5c) // '\\'
	nl_splat := u64(0x0a0a_0a0a_0a0a_0a0a) // '\n'
	cr_splat := u64(0x0d0d_0d0d_0d0d_0d0d) // '\r'
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		if has_byte(w, quote_splat) || has_byte(w, bs_splat) || has_byte(w, nl_splat)
			|| has_byte(w, cr_splat) {
			for k in 0 .. 8 {
				c := buf[i + k]
				if c == `"` || c == `\\` || c == `\n` || c == `\r` {
					return i + k
				}
			}
		}
		i += 8
	}
	for i < n {
		c := buf[i]
		if c == `"` || c == `\\` || c == `\n` || c == `\r` {
			return i
		}
		i++
	}
	return n
}

@[direct_array_access; noinline]
pub fn find_string_end_simd(buf []u8, start int) int {
	mut i := start
	n := buf.len
	q := simd.splat_u8x16(`"`)
	bs := simd.splat_u8x16(`\\`)
	nl := simd.splat_u8x16(`\n`)
	cr := simd.splat_u8x16(`\r`)
	for i + 16 <= n {
		v := simd.load_u8x16_at(buf, i)
		m := v.eq(q).or(v.eq(bs)).or(v.eq(nl)).or(v.eq(cr))
		if m.any() {
			for k in 0 .. 16 {
				c := buf[i + k]
				if c == `"` || c == `\\` || c == `\n` || c == `\r` {
					return i + k
				}
			}
		}
		i += 16
	}
	for i < n {
		c := buf[i]
		if c == `"` || c == `\\` || c == `\n` || c == `\r` {
			return i
		}
		i++
	}
	return n
}

// Scan block comment until '*/'
@[direct_array_access; noinline]
pub fn find_block_comment_end_swar(buf []u8, start int) int {
	mut i := start
	n := buf.len
	star_splat := u64(0x2a2a_2a2a_2a2a_2a2a)
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		if has_byte(w, star_splat) {
			for k in 0 .. 8 {
				pos := i + k
				if buf[pos] == `*` && pos + 1 < n && buf[pos + 1] == `/` {
					return pos + 2
				}
			}
		}
		i += 8
	}
	for i + 1 < n {
		if buf[i] == `*` && buf[i + 1] == `/` {
			return i + 2
		}
		i++
	}
	return n
}

@[direct_array_access; noinline]
pub fn find_block_comment_end_simd(buf []u8, start int) int {
	mut i := start
	n := buf.len
	star := simd.splat_u8x16(`*`)
	for i + 16 <= n {
		v := simd.load_u8x16_at(buf, i)
		if v.eq(star).any() {
			for k in 0 .. 16 {
				pos := i + k
				if buf[pos] == `*` && pos + 1 < n && buf[pos + 1] == `/` {
					return pos + 2
				}
			}
		}
		i += 16
	}
	for i + 1 < n {
		if buf[i] == `*` && buf[i + 1] == `/` {
			return i + 2
		}
		i++
	}
	return n
}

// Scan ASCII identifier continuation run [A-Za-z0-9_$]
// Table-driven scalar vs SWAR ASCII range check
pub fn make_ident_table() [256]u8 {
	mut t := [256]u8{}
	for c in `a` .. (`z` + 1) {
		t[c] = 1
	}
	for c in `A` .. (`Z` + 1) {
		t[c] = 1
	}
	for c in `0` .. (`9` + 1) {
		t[c] = 1
	}
	t[`_`] = 1
	t[`$`] = 1
	return t
}

@[direct_array_access; noinline]
pub fn scan_ident_table(buf []u8, start int, tbl &[256]u8) int {
	mut i := start
	n := buf.len
	for i < n && tbl[buf[i]] != 0 {
		i++
	}
	return i
}

// SWAR ASCII identifier fast-path: checks 8 bytes at once for common [a-zA-Z0-9_] ranges,
// falling back to table for '$' or non-ASCII / boundary.
@[direct_array_access; noinline]
pub fn scan_ident_swar(buf []u8, start int, tbl &[256]u8) int {
	mut i := start
	n := buf.len
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		// Any byte >= 0x80 fails fast
		if (w & swar_highs) != 0 {
			break
		}
		// Check 8 bytes via unrolled table lookup when ASCII; compare cost against scalar loop
		if tbl[u8(w)] == 0 {
			return i
		}
		if tbl[u8(w >> 8)] == 0 {
			return i + 1
		}
		if tbl[u8(w >> 16)] == 0 {
			return i + 2
		}
		if tbl[u8(w >> 24)] == 0 {
			return i + 3
		}
		if tbl[u8(w >> 32)] == 0 {
			return i + 4
		}
		if tbl[u8(w >> 40)] == 0 {
			return i + 5
		}
		if tbl[u8(w >> 48)] == 0 {
			return i + 6
		}
		if tbl[u8(w >> 56)] == 0 {
			return i + 7
		}
		i += 8
	}
	for i < n && tbl[buf[i]] != 0 {
		i++
	}
	return i
}

// ============================================================================
// 4. Concurrent Shared Slots: stdatomic u64 vs AtomicVal[u64] vs 64-shard Mutex
// ============================================================================

pub struct RawAtomicSlots {
pub mut:
	slots []u64
	mask  u64
}

pub fn new_raw_atomic_slots(cap_pow2 int) RawAtomicSlots {
	return RawAtomicSlots{
		slots: []u64{len: cap_pow2}
		mask: u64(cap_pow2 - 1)
	}
}

@[direct_array_access; inline]
pub fn (mut s RawAtomicSlots) insert_or_get(key u32, val u32) u32 {
	mut idx := u64(hash_u32(key)) & s.mask
	packed := (u64(key) << 32) | u64(val)
	for {
		cur := stdatomic.load_u64(&s.slots[idx])
		if cur == 0 {
			if stdatomic.compare_and_swap_u64(&s.slots[idx], 0, packed) {
				return val
			}
			continue
		}
		if u32(cur >> 32) == key {
			return u32(cur)
		}
		idx = (idx + 1) & s.mask
	}
	return 0
}

@[direct_array_access; inline]
pub fn (s &RawAtomicSlots) lookup(key u32) u32 {
	mut idx := u64(hash_u32(key)) & s.mask
	for {
		cur := stdatomic.load_u64(&s.slots[idx])
		if cur == 0 {
			return 0
		}
		if u32(cur >> 32) == key {
			return u32(cur)
		}
		idx = (idx + 1) & s.mask
	}
	return 0
}

pub fn (mut s RawAtomicSlots) free() {
	unsafe {
		s.slots.free()
	}
}

pub struct AtomicValSlots {
pub mut:
	slots []stdatomic.AtomicVal[u64]
	mask  u64
}

pub fn new_atomic_val_slots(cap_pow2 int) AtomicValSlots {
	return AtomicValSlots{
		slots: []stdatomic.AtomicVal[u64]{len: cap_pow2, init: stdatomic.atomic_value[u64](0)}
		mask: u64(cap_pow2 - 1)
	}
}

@[direct_array_access; inline]
pub fn (mut s AtomicValSlots) insert_or_get(key u32, val u32) u32 {
	mut idx := u64(hash_u32(key)) & s.mask
	packed := (u64(key) << 32) | u64(val)
	for {
		cur := s.slots[idx].load()
		if cur == 0 {
			if s.slots[idx].compare_and_swap(0, packed) {
				return val
			}
			continue
		}
		if u32(cur >> 32) == key {
			return u32(cur)
		}
		idx = (idx + 1) & s.mask
	}
	return 0
}

pub struct ShardedMutexMap {
pub mut:
	mu   [64]sync.Mutex
	maps [64]FlatMapU32
}

pub fn new_sharded_mutex_map(per_shard_cap int) &ShardedMutexMap {
	mut m := &ShardedMutexMap{}
	for i in 0 .. 64 {
		m.maps[i] = new_flat_map_u32(per_shard_cap)
	}
	return m
}

pub fn (mut m ShardedMutexMap) insert_or_get(key u32, val u32) u32 {
	shard := int(hash_u32(key) & 63)
	m.mu[shard].lock()
	defer {
		m.mu[shard].unlock()
	}
	if existing := m.maps[shard].get(key) {
		return existing
	}
	m.maps[shard].set(key, val)
	return val
}

pub fn (mut m ShardedMutexMap) lookup(key u32) u32 {
	shard := int(hash_u32(key) & 63)
	m.mu[shard].lock()
	defer {
		m.mu[shard].unlock()
	}
	if existing := m.maps[shard].get(key) {
		return existing
	}
	return 0
}
