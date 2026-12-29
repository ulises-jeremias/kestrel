module mem

import math.bits
import simd

@[noalloc]
fn C.kestrel_prefetch_read(p voidptr)

@[noalloc]
fn C.kestrel_prefetch_write(p voidptr)

@[inline; noalloc]
pub fn prefetch_read(p voidptr) {
	C.kestrel_prefetch_read(p)
}

@[inline; noalloc]
pub fn prefetch_write(p voidptr) {
	C.kestrel_prefetch_write(p)
}

const empty_key_u32 = u32(0xffff_ffff)
const tombstone_key_u32 = u32(0xffff_fffe)

struct FlatSlotU32 {
mut:
	key u32
	val u32
}

// FlatMapU32 is a power-of-2 open-addressing u32 -> u32 hash map.
// Handles all 2^32 u32 keys including sentinel bit patterns.
// Backed by unmanaged C-heap memory (zero Boehm GC overhead).
pub struct FlatMapU32 {
mut:
	slots         []FlatSlotU32
	mask          u32
	len           int
	tombstones    int
	grow          int
	has_empty_key bool
	empty_key_val u32
	has_tomb_key  bool
	tomb_key_val  u32
}

fn make_flat_slots_u32(cap int) []FlatSlotU32 {
	bytes := uint(cap) * uint(sizeof(FlatSlotU32))
	ptr := alloc_noscan_raw(bytes)
	if cap <= 32 {
		mut wp := unsafe { &u64(ptr) }
		for i in 0 .. cap {
			unsafe {
				wp[i] = u64(0xffff_ffff_ffff_ffff)
			}
		}
	} else {
		unsafe {
			C.memset(ptr, 0xff, bytes)
		}
	}
	return unsafe {
		array{
			data:         ptr
			len:          cap
			cap:          cap
			element_size: int(sizeof(FlatSlotU32))
			flags:        .noscan_data
		}
	}
}

// new_flat_map_u32 allocates an unmanaged u32 -> u32 open-addressing map.
@[must_use]
pub fn new_flat_map_u32(initial_cap int) FlatMapU32 {
	if initial_cap <= 0 {
		return FlatMapU32{}
	}
	mut cap := 16
	target := if initial_cap < 8 { 16 } else { initial_cap * 2 }
	for cap < target {
		cap <<= 1
	}
	return FlatMapU32{
		slots:      make_flat_slots_u32(cap)
		mask:       u32(cap - 1)
		len:        0
		tombstones: 0
		grow:       (cap * 3) >> 2
	}
}

// hash_u32 mixes a 32-bit integer key via Murmur3 finalizer.
@[ignore_overflow; inline; noalloc]
pub fn hash_u32(x u32) u32 {
	mut h := x
	h ^= h >> 16
	h *= u32(0x7feb352d)
	h ^= h >> 15
	h *= u32(0x846ca68b)
	h ^= h >> 16
	return h
}

@[direct_array_access; noinline]
fn (mut m FlatMapU32) rehash(new_cap int) {
	old := m.slots
	m.slots = make_flat_slots_u32(new_cap)
	m.mask = u32(new_cap - 1)
	m.grow = (new_cap * 3) >> 2
	mut active := 0
	if m.has_empty_key {
		active++
	}
	if m.has_tomb_key {
		active++
	}
	m.len = active
	m.tombstones = 0
	for i in 0 .. old.len {
		k := old[i].key
		if k != empty_key_u32 && k != tombstone_key_u32 {
			mut idx := hash_u32(k) & m.mask
			for m.slots[idx].key != empty_key_u32 {
				idx = (idx + 1) & m.mask
			}
			m.slots[idx].key = k
			m.slots[idx].val = old[i].val
			m.len++
		}
	}
	free_noscan(old.data)
}

// set inserts or updates `key -> val` in the map.
@[direct_array_access; inline]
pub fn (mut m FlatMapU32) set(key u32, val u32) {
	if m.slots.len == 0 {
		m.rehash(16)
	}
	if key == empty_key_u32 {
		if !m.has_empty_key {
			m.has_empty_key = true
			m.len++
		}
		m.empty_key_val = val
		return
	}
	if key == tombstone_key_u32 {
		if !m.has_tomb_key {
			m.has_tomb_key = true
			m.len++
		}
		m.tomb_key_val = val
		return
	}
	if _unlikely_(m.len + m.tombstones >= m.grow) {
		next_cap := if m.tombstones > m.len { m.slots.len } else { m.slots.len * 2 }
		m.rehash(next_cap)
	}
	mut idx := hash_u32(key) & m.mask
	mut first_tomb := -1
	for {
		k := m.slots[idx].key
		if k == empty_key_u32 {
			target := if first_tomb >= 0 { u32(first_tomb) } else { idx }
			if first_tomb >= 0 {
				m.tombstones--
			}
			m.slots[target].key = key
			m.slots[target].val = val
			m.len++
			return
		}
		if k == tombstone_key_u32 {
			if first_tomb < 0 {
				first_tomb = int(idx)
			}
		} else if k == key {
			m.slots[idx].val = val
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access; noinline]
fn (m &FlatMapU32) get_probe(start_idx u32, key u32) ?u32 {
	mut idx := start_idx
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
	return none
}

// get retrieves the value mapped to `key`, or none if absent.
@[direct_array_access; inline; noalloc]
pub fn (m &FlatMapU32) get(key u32) ?u32 {
	if _unlikely_(m.len == 0) {
		return none
	}
	if _unlikely_(key == empty_key_u32) {
		return if m.has_empty_key { m.empty_key_val } else { none }
	}
	if _unlikely_(key == tombstone_key_u32) {
		return if m.has_tomb_key { m.tomb_key_val } else { none }
	}
	if _unlikely_(m.slots.len == 0) {
		return none
	}
	idx := hash_u32(key) & m.mask
	k := m.slots[idx].key
	if _likely_(k == key) {
		return m.slots[idx].val
	}
	if _likely_(k == empty_key_u32) {
		return none
	}
	return m.get_probe((idx + 1) & m.mask, key)
}

@[direct_array_access; noinline]
fn (m &FlatMapU32) get_or_default_probe(start_idx u32, key u32, default_val u32) u32 {
	mut idx := start_idx
	for {
		k := m.slots[idx].key
		if k == key {
			return m.slots[idx].val
		}
		if k == empty_key_u32 {
			return default_val
		}
		idx = (idx + 1) & m.mask
	}
	return default_val
}

// get_or_default returns the mapped value for `key` or `default_val` if absent.
@[direct_array_access; inline; noalloc]
pub fn (m &FlatMapU32) get_or_default(key u32, default_val u32) u32 {
	if _unlikely_(m.len == 0) {
		return default_val
	}
	if _unlikely_(key == empty_key_u32) {
		return if m.has_empty_key { m.empty_key_val } else { default_val }
	}
	if _unlikely_(key == tombstone_key_u32) {
		return if m.has_tomb_key { m.tomb_key_val } else { default_val }
	}
	if _unlikely_(m.slots.len == 0) {
		return default_val
	}
	idx := hash_u32(key) & m.mask
	k := m.slots[idx].key
	if _likely_(k == key) {
		return m.slots[idx].val
	}
	if _likely_(k == empty_key_u32) {
		return default_val
	}
	return m.get_or_default_probe((idx + 1) & m.mask, key, default_val)
}

// contains returns true if `key` exists in the map.
@[inline; noalloc]
pub fn (m &FlatMapU32) contains(key u32) bool {
	if _ := m.get(key) {
		return true
	}
	return false
}

// delete removes `key` from the map and returns true if it was present.
@[direct_array_access]
pub fn (mut m FlatMapU32) delete(key u32) bool {
	if m.len == 0 {
		return false
	}
	if key == empty_key_u32 {
		if m.has_empty_key {
			m.has_empty_key = false
			m.empty_key_val = 0
			m.len--
			return true
		}
		return false
	}
	if key == tombstone_key_u32 {
		if m.has_tomb_key {
			m.has_tomb_key = false
			m.tomb_key_val = 0
			m.len--
			return true
		}
		return false
	}
	if m.slots.len == 0 {
		return false
	}
	mut idx := hash_u32(key) & m.mask
	for {
		k := m.slots[idx].key
		if k == key {
			m.slots[idx].key = tombstone_key_u32
			m.slots[idx].val = 0
			m.len--
			m.tombstones++
			return true
		}
		if k == empty_key_u32 {
			return false
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

// count returns the number of active key/value pairs.
@[inline; noalloc]
pub fn (m &FlatMapU32) count() int {
	return m.len
}

// clear resets all entries without freeing the backing buffer.
@[direct_array_access]
pub fn (mut m FlatMapU32) clear() {
	if m.len == 0 && m.tombstones == 0 {
		return
	}
	if m.slots.len > 0 && m.slots.data != unsafe { nil } {
		unsafe {
			C.memset(m.slots.data, 0xff, uint(m.slots.len) * uint(sizeof(FlatSlotU32)))
		}
	}
	m.has_empty_key = false
	m.empty_key_val = 0
	m.has_tomb_key = false
	m.tomb_key_val = 0
	m.len = 0
	m.tombstones = 0
}

// shrink_to_fit reduces slot capacity to fit current entries when over-allocated.
pub fn (mut m FlatMapU32) shrink_to_fit() {
	if m.slots.len <= 16 {
		return
	}
	mut cap := 16
	target := if m.len < 8 { 16 } else { m.len * 2 }
	for cap < target {
		cap <<= 1
	}
	if cap < m.slots.len {
		m.rehash(cap)
	}
}

// free releases the unmanaged slot buffer.
pub fn (mut m FlatMapU32) free() {
	free_unmanaged_array(mut m.slots)
	m.has_empty_key = false
	m.empty_key_val = 0
	m.has_tomb_key = false
	m.tomb_key_val = 0
	m.mask = 0
	m.grow = 0
	m.len = 0
	m.tombstones = 0
}

// Generic FlatMap[V] mapping u32 -> V with SwissTable 16-byte SIMD H2 control-byte probing.
const swiss_empty = u8(0x80)
const swiss_tomb = u8(0xfe)

@[nocopy]
pub struct FlatMap[V] {
mut:
	ctrl       []u8 // len = cap + 16, mirrored [0..16) -> [cap..cap+16)
	keys       []u32
	vals       []V
	mask       u32
	len        int
	tombstones int
	grow       int
}

@[direct_array_access; inline]
fn (mut m FlatMap[V]) set_ctrl(idx u32, tag u8) {
	m.ctrl[idx] = tag
	if idx < 16 {
		m.ctrl[int(m.mask) + 1 + int(idx)] = tag
	}
}

// new_flat_map allocates a generic u32 -> V SwissTable open-addressing map.
@[must_use]
pub fn new_flat_map[V](initial_cap int) FlatMap[V] {
	mut cap := 16
	target := if initial_cap < 8 { 16 } else { (initial_cap * 8) / 7 + 1 }
	for cap < target {
		cap <<= 1
	}
	return FlatMap[V]{
		ctrl:       []u8{len: cap + 16, init: swiss_empty}
		keys:       []u32{len: cap}
		vals:       []V{len: cap}
		mask:       u32(cap - 1)
		len:        0
		tombstones: 0
		grow:       (cap * 7) >> 3
	}
}

@[direct_array_access; noinline]
fn (mut m FlatMap[V]) rehash(new_cap int) {
	old_ctrl := m.ctrl
	old_keys := m.keys
	old_vals := m.vals
	old_cap := old_keys.len
	m.ctrl = []u8{len: new_cap + 16, init: swiss_empty}
	m.keys = []u32{len: new_cap}
	m.vals = []V{len: new_cap}
	m.mask = u32(new_cap - 1)
	m.grow = (new_cap * 7) >> 3
	m.len = 0
	m.tombstones = 0
	splat_zero := simd.I8x16{}
	for i in 0 .. old_cap {
		tag := old_ctrl[i]
		if tag < swiss_empty {
			k := old_keys[i]
			h := hash_u32(k)
			h2 := u8(h & 0x7f)
			mut pos := (h >> 7) & m.mask
			mut step := u32(0)
			for {
				grp := load_u8x16(m.ctrl, int(pos))
				avail := grp.to_i8x16().lt(splat_zero).bitmask()
				if avail != 0 {
					target := (pos + u32(bits.trailing_zeros_16(avail))) & m.mask
					m.set_ctrl(target, h2)
					m.keys[target] = k
					m.vals[target] = old_vals[i]
					m.len++
					break
				}
				step += 16
				pos = (pos + step) & m.mask
			}
		}
	}
	unsafe {
		old_ctrl.free()
		old_keys.free()
		old_vals.free()
	}
}

// set inserts or updates `key -> val`.
@[direct_array_access]
pub fn (mut m FlatMap[V]) set(key u32, val V) {
	if m.keys.len == 0 {
		m.rehash(16)
	} else if _unlikely_(m.len + m.tombstones >= m.grow) {
		next_cap := if m.tombstones > m.len { m.keys.len } else { m.keys.len * 2 }
		m.rehash(next_cap)
	}
	h := hash_u32(key)
	h2 := u8(h & 0x7f)
	splat_h2 := splat_u8x16_fast(h2)
	splat_empty := splat_u8x16_fast(swiss_empty)
	mut pos := (h >> 7) & m.mask
	mut step := u32(0)
	mut first_avail := -1
	splat_zero := simd.I8x16{}
	for {
		grp := load_u8x16(m.ctrl, int(pos))
		mut eq_mask := grp.eq(splat_h2).bitmask()
		for eq_mask != 0 {
			bit := bits.trailing_zeros_16(eq_mask)
			idx := (pos + u32(bit)) & m.mask
			if m.keys[idx] == key {
				m.vals[idx] = val
				return
			}
			eq_mask &= eq_mask - 1
		}
		avail := grp.to_i8x16().lt(splat_zero).bitmask()
		if avail != 0 {
			if first_avail < 0 {
				first_avail = int((pos + u32(bits.trailing_zeros_16(avail))) & m.mask)
			}
			if grp.eq(splat_empty).bitmask() != 0 {
				target := u32(first_avail)
				if m.ctrl[target] == swiss_tomb {
					m.tombstones--
				}
				m.set_ctrl(target, h2)
				m.keys[target] = key
				m.vals[target] = val
				m.len++
				return
			}
		}
		step += 16
		pos = (pos + step) & m.mask
	}
}

@[direct_array_access; noinline]
fn (m &FlatMap[V]) get_slow(h u32, key u32) ?V {
	h2 := u8(h & 0x7f)
	splat_h2 := splat_u8x16_fast(h2)
	splat_empty := splat_u8x16_fast(swiss_empty)
	mut pos := (h >> 7) & m.mask
	mut step := u32(0)
	for {
		grp := load_u8x16(m.ctrl, int(pos))
		mut eq_mask := grp.eq(splat_h2).bitmask()
		for eq_mask != 0 {
			bit := bits.trailing_zeros_16(eq_mask)
			idx := (pos + u32(bit)) & m.mask
			if m.keys[idx] == key {
				return m.vals[idx]
			}
			eq_mask &= eq_mask - 1
		}
		if grp.eq(splat_empty).bitmask() != 0 {
			return none
		}
		step += 16
		pos = (pos + step) & m.mask
	}
	return none
}

// get returns the value mapped to `key`, or none if absent.
@[direct_array_access; inline]
pub fn (m &FlatMap[V]) get(key u32) ?V {
	if _unlikely_(m.len == 0 || m.keys.len == 0) {
		return none
	}
	h := hash_u32(key)
	h2 := u8(h & 0x7f)
	splat_h2 := splat_u8x16_fast(h2)
	pos := (h >> 7) & m.mask
	grp := load_u8x16(m.ctrl, int(pos))
	eq_mask := grp.eq(splat_h2).bitmask()
	if _likely_(eq_mask != 0) {
		bit := bits.trailing_zeros_16(eq_mask)
		idx := (pos + u32(bit)) & m.mask
		if _likely_(m.keys[idx] == key) {
			return m.vals[idx]
		}
		if (eq_mask & (eq_mask - 1)) == 0 && grp.eq(splat_u8x16_fast(swiss_empty)).bitmask() != 0 {
			return none
		}
		return m.get_slow(h, key)
	}
	if _likely_(grp.eq(splat_u8x16_fast(swiss_empty)).bitmask() != 0) {
		return none
	}
	return m.get_slow(h, key)
}

// delete removes `key` and returns true if present.
@[direct_array_access]
pub fn (mut m FlatMap[V]) delete(key u32) bool {
	if m.len == 0 || m.keys.len == 0 {
		return false
	}
	h := hash_u32(key)
	h2 := u8(h & 0x7f)
	splat_h2 := splat_u8x16_fast(h2)
	splat_empty := splat_u8x16_fast(swiss_empty)
	mut pos := (h >> 7) & m.mask
	mut step := u32(0)
	for {
		grp := load_u8x16(m.ctrl, int(pos))
		mut eq_mask := grp.eq(splat_h2).bitmask()
		for eq_mask != 0 {
			bit := bits.trailing_zeros_16(eq_mask)
			idx := (pos + u32(bit)) & m.mask
			if m.keys[idx] == key {
				m.set_ctrl(idx, swiss_tomb)
				m.vals[idx] = V{}
				m.len--
				m.tombstones++
				return true
			}
			eq_mask &= eq_mask - 1
		}
		if grp.eq(splat_empty).bitmask() != 0 {
			return false
		}
		step += 16
		pos = (pos + step) & m.mask
	}
	return false
}

// count returns the number of active key/value pairs.
@[inline; noalloc]
pub fn (m &FlatMap[V]) count() int {
	return m.len
}

// clear resets all entries in place.
@[direct_array_access]
pub fn (mut m FlatMap[V]) clear() {
	if m.len == 0 && m.tombstones == 0 {
		return
	}
	$if V !is $int && V !is $float && V !is bool {
		for i in 0 .. m.keys.len {
			if m.ctrl[i] < swiss_empty {
				m.vals[i] = V{}
			}
		}
	}
	if m.ctrl.len > 0 && m.ctrl.data != unsafe { nil } {
		unsafe {
			C.memset(m.ctrl.data, int(swiss_empty), uint(m.ctrl.len))
		}
	}
	m.len = 0
	m.tombstones = 0
}

// shrink_to_fit releases unused capacity when entries are much fewer than slots.
pub fn (mut m FlatMap[V]) shrink_to_fit() {
	if m.keys.len <= 16 {
		return
	}
	mut cap := 16
	target := if m.len < 8 { 16 } else { (m.len * 8) / 7 + 1 }
	for cap < target {
		cap <<= 1
	}
	if cap < m.keys.len {
		m.rehash(cap)
	}
}

// free releases internal slices.
pub fn (mut m FlatMap[V]) free() {
	unsafe {
		m.ctrl.free()
		m.keys.free()
		m.vals.free()
	}
	m.mask = 0
	m.grow = 0
	m.len = 0
	m.tombstones = 0
}

// ============================================================================
// FlatMapU64[V]: Zero-GC-pointer unmanaged C-heap open-addressing u64 -> V map
// Single packed C.malloc allocation [states(u16) | keys(u64) | vals(V)], only
// zeroing `states` (2 * cap B) with O(1) generation-tagged clear().
// ============================================================================

// hash_u64 mixes a 64-bit integer key via SplitMix64 finalizer.
@[ignore_overflow; inline; noalloc]
pub fn hash_u64(x u64) u64 {
	mut h := x
	h ^= h >> 30
	h *= u64(0xbf58_476d_1ce4_e5b9)
	h ^= h >> 27
	h *= u64(0x94d0_49bb_1331_11eb)
	h ^= h >> 31
	return h
}

pub struct FlatMapU64[V] {
mut:
	states     &u16 = unsafe { nil } // base pointer for single [states | keys | vals] allocation
	keys       &u64 = unsafe { nil }
	vals       &V   = unsafe { nil }
	cap        int
	mask       u64
	len        int
	tombstones int
	grow       int
	gen        u16 = 1
}

@[inline]
fn alloc_flat_u64_buf[V](cap int) (&u16, &u64, &V) {
	states_bytes := uint(cap) * 2
	keys_bytes := uint(cap) * 8
	v_sz := if uint(sizeof(V)) == 0 { uint(1) } else { uint(sizeof(V)) }
	vals_bytes := uint(cap) * v_sz
	buf := alloc_noscan_raw(states_bytes + keys_bytes + vals_bytes)
	if cap <= 32 {
		words := int(states_bytes >> 3)
		mut wp := unsafe { &u64(buf) }
		for i in 0 .. words {
			unsafe {
				wp[i] = 0
			}
		}
	} else {
		unsafe {
			C.memset(buf, 0, states_bytes)
		}
	}
	states := unsafe { &u16(buf) }
	keys := unsafe { &u64(&u8(buf) + states_bytes) }
	vals := unsafe { &V(&u8(buf) + states_bytes + keys_bytes) }
	return states, keys, vals
}

// new_flat_map_u64 allocates a zero-GC C-heap open-addressing u64 -> V map.
@[must_use]
pub fn new_flat_map_u64[V](initial_cap int) FlatMapU64[V] {
	if initial_cap <= 0 {
		return FlatMapU64[V]{
			gen: 1
		}
	}
	mut cap := 16
	target := initial_cap * 2
	for cap < target {
		cap <<= 1
	}
	states, keys, vals := alloc_flat_u64_buf[V](cap)
	return FlatMapU64[V]{
		states:     states
		keys:       keys
		vals:       vals
		cap:        cap
		mask:       u64(cap - 1)
		len:        0
		tombstones: 0
		grow:       (cap * 3) >> 2
		gen:        1
	}
}

@[noinline]
fn (mut m FlatMapU64[V]) rehash(new_cap int) {
	old_states := m.states
	old_keys := m.keys
	old_vals := m.vals
	old_cap := m.cap
	old_gen := if m.gen == 0 { u16(1) } else { m.gen }
	old_live := u16(old_gen << 1)

	states, keys, vals := alloc_flat_u64_buf[V](new_cap)
	m.states = states
	m.keys = keys
	m.vals = vals
	m.cap = new_cap
	m.mask = u64(new_cap - 1)
	m.len = 0
	m.tombstones = 0
	m.grow = (new_cap * 3) >> 2
	m.gen = 1
	new_live := u16(2)

	if old_states != unsafe { nil } {
		for i in 0 .. old_cap {
			if unsafe { old_states[i] } == old_live {
				k := unsafe { old_keys[i] }
				mut idx := hash_u64(k) & m.mask
				for unsafe { m.states[idx] } == new_live {
					idx = (idx + 1) & m.mask
				}
				unsafe {
					m.states[idx] = new_live
					m.keys[idx] = k
					m.vals[idx] = old_vals[i]
				}
				m.len++
			}
		}
		free_noscan(old_states)
	}
}

// set inserts or updates `key -> val`.
@[inline]
pub fn (mut m FlatMapU64[V]) set(key u64, val V) {
	if _unlikely_(m.cap == 0) {
		m.rehash(16)
	} else if _unlikely_(m.len + m.tombstones >= m.grow) {
		next_cap := if m.tombstones > m.len { m.cap } else { m.cap * 2 }
		m.rehash(next_cap)
	}
	if _unlikely_(m.gen == 0) {
		m.gen = 1
	}
	live := u16(m.gen << 1)
	tomb := live | u16(1)
	mut idx := hash_u64(key) & m.mask
	mut first_tomb := -1
	for {
		st := unsafe { m.states[idx] }
		if st < live {
			target := if first_tomb >= 0 { u64(first_tomb) } else { idx }
			if first_tomb >= 0 {
				m.tombstones--
			}
			unsafe {
				m.states[target] = live
				m.keys[target] = key
				m.vals[target] = val
			}
			m.len++
			return
		}
		if st == tomb {
			if first_tomb < 0 {
				first_tomb = int(idx)
			}
		} else if unsafe { m.keys[idx] } == key {
			unsafe {
				m.vals[idx] = val
			}
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access; noinline]
fn (m &FlatMapU64[V]) get_probe(start_idx u64, live u16, key u64) ?V {
	mut idx := start_idx
	for {
		st := unsafe { m.states[idx] }
		if st < live {
			return none
		}
		if st == live && unsafe { m.keys[idx] } == key {
			return unsafe { m.vals[idx] }
		}
		idx = (idx + 1) & m.mask
	}
	return none
}

// get returns the value mapped to `key`, or none if absent.
@[direct_array_access; inline]
pub fn (m &FlatMapU64[V]) get(key u64) ?V {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return none
	}
	live := u16(m.gen << 1)
	idx := hash_u64(key) & m.mask
	st := unsafe { m.states[idx] }
	if st < live {
		return none
	}
	if _likely_(st == live && unsafe { m.keys[idx] } == key) {
		return unsafe { m.vals[idx] }
	}
	return m.get_probe((idx + 1) & m.mask, live, key)
}

@[direct_array_access; noinline]
fn (m &FlatMapU64[V]) get_or_default_probe(start_idx u64, live u16, key u64, default_val V) V {
	mut idx := start_idx
	for {
		st := unsafe { m.states[idx] }
		if st < live {
			return default_val
		}
		if st == live && unsafe { m.keys[idx] } == key {
			return unsafe { m.vals[idx] }
		}
		idx = (idx + 1) & m.mask
	}
	return default_val
}

// get_or_default returns the value mapped to `key`, or `default_val` if absent.
@[direct_array_access; inline]
pub fn (m &FlatMapU64[V]) get_or_default(key u64, default_val V) V {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return default_val
	}
	live := u16(m.gen << 1)
	idx := hash_u64(key) & m.mask
	st := unsafe { m.states[idx] }
	if st < live {
		return default_val
	}
	if _likely_(st == live && unsafe { m.keys[idx] } == key) {
		return unsafe { m.vals[idx] }
	}
	return m.get_or_default_probe((idx + 1) & m.mask, live, key, default_val)
}

@[direct_array_access; noinline]
fn (m &FlatMapU64[V]) contains_probe(start_idx u64, live u16, key u64) bool {
	mut idx := start_idx
	for {
		st := unsafe { m.states[idx] }
		if st < live {
			return false
		}
		if st == live && unsafe { m.keys[idx] } == key {
			return true
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

// contains returns true if `key` exists in the map.
@[direct_array_access; inline]
pub fn (m &FlatMapU64[V]) contains(key u64) bool {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return false
	}
	live := u16(m.gen << 1)
	idx := hash_u64(key) & m.mask
	st := unsafe { m.states[idx] }
	if st < live {
		return false
	}
	if _likely_(st == live && unsafe { m.keys[idx] } == key) {
		return true
	}
	return m.contains_probe((idx + 1) & m.mask, live, key)
}

// delete removes `key` and returns true if it was present.
pub fn (mut m FlatMapU64[V]) delete(key u64) bool {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return false
	}
	live := u16(m.gen << 1)
	tomb := live | u16(1)
	mut idx := hash_u64(key) & m.mask
	for {
		st := unsafe { m.states[idx] }
		if st < live {
			return false
		}
		if st == live && unsafe { m.keys[idx] } == key {
			unsafe {
				m.states[idx] = tomb
				m.vals[idx] = V{}
			}
			m.len--
			m.tombstones++
			return true
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

// count returns the number of active entries.
@[inline; noalloc]
pub fn (m &FlatMapU64[V]) count() int {
	return m.len
}

// clear invalidates all slots in O(1) via generation increment (only zeroing
// the u16 state buffer once every 32,766 clears on wraparound).
@[inline]
pub fn (mut m FlatMapU64[V]) clear() {
	if _unlikely_(m.len == 0 && m.tombstones == 0) {
		return
	}
	if m.cap > 0 && m.states != unsafe { nil } {
		if _unlikely_(m.gen >= 32767 || m.gen == 0) {
			unsafe {
				C.memset(m.states, 0, uint(m.cap) * 2)
			}
			m.gen = 1
		} else {
			m.gen++
		}
	}
	m.len = 0
	m.tombstones = 0
}

// shrink_to_fit reduces the packed C-heap buffer to fit current entries.
pub fn (mut m FlatMapU64[V]) shrink_to_fit() {
	if m.cap <= 16 {
		return
	}
	mut cap := 16
	target := if m.len < 8 { 16 } else { m.len * 2 }
	for cap < target {
		cap <<= 1
	}
	if cap < m.cap {
		m.rehash(cap)
	}
}

// free releases the single packed C-heap backing buffer.
pub fn (mut m FlatMapU64[V]) free() {
	free_noscan(m.states)
	m.states = unsafe { nil }
	m.keys = unsafe { nil }
	m.vals = unsafe { nil }
	m.cap = 0
	m.mask = 0
	m.len = 0
	m.tombstones = 0
	m.grow = 0
	m.gen = 1
}

// ============================================================================
// SwissMapU64[V]: Zero-GC unmanaged C-heap SwissTable u64 -> V map
// Uses 16-byte Mask8x16 H2 probing for ~2.8x faster persistent lookups than
// linear probing (while FlatMapU64[V] preserves O(1) epoch clear() for scratch).
// ============================================================================

pub struct SwissMapU64[V] {
mut:
	ctrl       &u8  = unsafe { nil } // base pointer for single [ctrl(cap+16) | keys(u64) | vals(V)]
	keys       &u64 = unsafe { nil }
	vals       &V   = unsafe { nil }
	cap        int
	mask       u64
	len        int
	tombstones int
	grow       int
}

@[inline]
fn alloc_swiss_u64_buf[V](cap int) (&u8, &u64, &V) {
	ctrl_bytes := uint(cap + 16) // cap is pow2 >= 16, so ctrl_bytes is 16-byte aligned
	keys_bytes := uint(cap) * 8
	v_sz := if uint(sizeof(V)) == 0 { uint(1) } else { uint(sizeof(V)) }
	vals_bytes := uint(cap) * v_sz
	buf := alloc_noscan_raw(ctrl_bytes + keys_bytes + vals_bytes)
	if cap <= 64 {
		// Inline u64 fill avoids libc:memset PLT call for small SwissMapU64 capacities (16/32/64)
		words := int(ctrl_bytes >> 3)
		mut wp := unsafe { &u64(buf) }
		for i in 0 .. words {
			unsafe {
				wp[i] = u64(0x8080_8080_8080_8080)
			}
		}
	} else {
		unsafe {
			C.memset(buf, int(swiss_empty), ctrl_bytes)
		}
	}
	ctrl := unsafe { &u8(buf) }
	keys := unsafe { &u64(&u8(buf) + ctrl_bytes) }
	vals := unsafe { &V(&u8(buf) + ctrl_bytes + keys_bytes) }
	return ctrl, keys, vals
}

// new_swiss_map_u64 allocates an unmanaged C-heap SwissTable u64 -> V map.
@[must_use]
pub fn new_swiss_map_u64[V](initial_cap int) SwissMapU64[V] {
	if initial_cap <= 0 {
		return SwissMapU64[V]{}
	}
	mut cap := 16
	target := (initial_cap * 8) / 7 + 1
	for cap < target {
		cap <<= 1
	}
	ctrl, keys, vals := alloc_swiss_u64_buf[V](cap)
	return SwissMapU64[V]{
		ctrl: ctrl
		keys: keys
		vals: vals
		cap:  cap
		mask: u64(cap - 1)
		grow: (cap * 7) >> 3
	}
}

@[inline]
fn (mut m SwissMapU64[V]) set_ctrl(idx u64, tag u8) {
	unsafe {
		m.ctrl[idx] = tag
		if idx < 16 {
			m.ctrl[u64(m.cap) + idx] = tag
		}
	}
}

@[noinline]
fn (mut m SwissMapU64[V]) rehash(new_cap int) {
	old_ctrl := m.ctrl
	old_keys := m.keys
	old_vals := m.vals
	old_cap := m.cap
	new_ctrl, new_keys, new_vals := alloc_swiss_u64_buf[V](new_cap)
	new_mask := u64(new_cap - 1)
	new_cap_u64 := u64(new_cap)
	m.ctrl = new_ctrl
	m.keys = new_keys
	m.vals = new_vals
	m.cap = new_cap
	m.mask = new_mask
	m.tombstones = 0
	m.grow = (new_cap * 7) >> 3
	mut new_len := 0
	if old_ctrl != unsafe { nil } {
		splat_zero := simd.I8x16{}
		if new_cap >= 4096 {
			mut base := 0
			for base + 16 <= old_cap {
				if base + 32 <= old_cap {
					C.kestrel_prefetch_read(unsafe { old_keys + base + 16 })
				}
				old_grp := load_u8x16_ptr(unsafe { old_ctrl + base })
				mut live := old_grp.to_i8x16().lt(splat_zero).bitmask() ^ u16(0xffff)
				mut pf := live
				for pf != 0 {
					bit := bits.trailing_zeros_16(pf)
					k := unsafe { old_keys[base + bit] }
					h := hash_u64(k)
					pos := (h >> 7) & new_mask
					C.kestrel_prefetch_write(unsafe { new_ctrl + pos })
					C.kestrel_prefetch_write(unsafe { new_keys + pos })
					C.kestrel_prefetch_write(unsafe { new_vals + pos })
					pf &= pf - 1
				}
				for live != 0 {
					bit := bits.trailing_zeros_16(live)
					i := base + bit
					k := unsafe { old_keys[i] }
					h := hash_u64(k)
					h2 := u8(h & 0x7f)
					mut pos := (h >> 7) & new_mask
					if _likely_(unsafe { new_ctrl[pos] } == swiss_empty) {
						unsafe {
							new_ctrl[pos] = h2
							if _unlikely_(pos < 16) {
								new_ctrl[new_cap_u64 + pos] = h2
							}
							new_keys[pos] = k
							new_vals[pos] = old_vals[i]
						}
						new_len++
						live &= live - 1
						continue
					}
					mut step := u64(0)
					for {
						grp := load_u8x16_ptr(unsafe { new_ctrl + pos })
						avail := grp.to_i8x16().lt(splat_zero).bitmask()
						if avail != 0 {
							target := (pos + u64(bits.trailing_zeros_16(avail))) & new_mask
							unsafe {
								new_ctrl[target] = h2
								if _unlikely_(target < 16) {
									new_ctrl[new_cap_u64 + target] = h2
								}
								new_keys[target] = k
								new_vals[target] = old_vals[i]
							}
							new_len++
							break
						}
						step += 16
						pos = (pos + step) & new_mask
					}
					live &= live - 1
				}
				base += 16
			}
		} else {
			mut base := 0
			for base + 16 <= old_cap {
				old_grp := load_u8x16_ptr(unsafe { old_ctrl + base })
				mut live := old_grp.to_i8x16().lt(splat_zero).bitmask() ^ u16(0xffff)
				for live != 0 {
					bit := bits.trailing_zeros_16(live)
					i := base + bit
					k := unsafe { old_keys[i] }
					h := hash_u64(k)
					h2 := u8(h & 0x7f)
					mut pos := (h >> 7) & new_mask
					if _likely_(unsafe { new_ctrl[pos] } == swiss_empty) {
						unsafe {
							new_ctrl[pos] = h2
							if _unlikely_(pos < 16) {
								new_ctrl[new_cap_u64 + pos] = h2
							}
							new_keys[pos] = k
							new_vals[pos] = old_vals[i]
						}
						new_len++
						live &= live - 1
						continue
					}
					mut step := u64(0)
					for {
						grp := load_u8x16_ptr(unsafe { new_ctrl + pos })
						avail := grp.to_i8x16().lt(splat_zero).bitmask()
						if avail != 0 {
							target := (pos + u64(bits.trailing_zeros_16(avail))) & new_mask
							unsafe {
								new_ctrl[target] = h2
								if _unlikely_(target < 16) {
									new_ctrl[new_cap_u64 + target] = h2
								}
								new_keys[target] = k
								new_vals[target] = old_vals[i]
							}
							new_len++
							break
						}
						step += 16
						pos = (pos + step) & new_mask
					}
					live &= live - 1
				}
				base += 16
			}
		}
		free_noscan(old_ctrl)
	}
	m.len = new_len
}

// reserve ensures the SwissMapU64 can hold at least `min_entries` entries without rehashing.
pub fn (mut m SwissMapU64[V]) reserve(min_entries int) {
	if min_entries <= m.grow {
		return
	}
	mut cap := if m.cap > 16 { m.cap } else { 16 }
	target := (min_entries * 8) / 7 + 1
	for cap < target {
		cap <<= 1
	}
	if cap > m.cap {
		m.rehash(cap)
	}
}

// set inserts or updates `key -> val`.
@[inline]
pub fn (mut m SwissMapU64[V]) set(key u64, val V) {
	if _unlikely_(m.cap == 0) {
		m.rehash(16)
	} else if _unlikely_(m.len + m.tombstones >= m.grow) {
		next_cap := if m.tombstones > m.len { m.cap } else { m.cap * 2 }
		m.rehash(next_cap)
	}
	h := hash_u64(key)
	h2 := u8(h & 0x7f)
	splat_h2 := splat_u8x16_fast(h2)
	mut pos := (h >> 7) & m.mask
	mut step := u64(0)
	mut first_avail := i64(-1)
	splat_zero := simd.I8x16{}
	for {
		grp := load_u8x16_ptr(unsafe { m.ctrl + pos })
		mut eq_mask := grp.eq(splat_h2).bitmask()
		for eq_mask != 0 {
			bit := bits.trailing_zeros_16(eq_mask)
			idx := (pos + u64(bit)) & m.mask
			if unsafe { m.keys[idx] } == key {
				unsafe {
					m.vals[idx] = val
				}
				return
			}
			eq_mask &= eq_mask - 1
		}
		avail := grp.to_i8x16().lt(splat_zero).bitmask()
		if avail != 0 {
			if m.tombstones == 0 {
				target := (pos + u64(bits.trailing_zeros_16(avail))) & m.mask
				m.set_ctrl(target, h2)
				unsafe {
					m.keys[target] = key
					m.vals[target] = val
				}
				m.len++
				return
			}
			if first_avail < 0 {
				first_avail = i64((pos + u64(bits.trailing_zeros_16(avail))) & m.mask)
			}
			if grp.eq(splat_u8x16_fast(swiss_empty)).bitmask() != 0 {
				target := u64(first_avail)
				if unsafe { m.ctrl[target] } == swiss_tomb {
					m.tombstones--
				}
				m.set_ctrl(target, h2)
				unsafe {
					m.keys[target] = key
					m.vals[target] = val
				}
				m.len++
				return
			}
		}
		step += 16
		pos = (pos + step) & m.mask
	}
}

@[direct_array_access; noinline]
fn (m &SwissMapU64[V]) get_slow(h u64, key u64) ?V {
	h2 := u8(h & 0x7f)
	splat_h2 := splat_u8x16_fast(h2)
	splat_empty := splat_u8x16_fast(swiss_empty)
	mut pos := (h >> 7) & m.mask
	mut step := u64(0)
	for {
		grp := load_u8x16_ptr(unsafe { m.ctrl + pos })
		mut eq_mask := grp.eq(splat_h2).bitmask()
		for eq_mask != 0 {
			bit := bits.trailing_zeros_16(eq_mask)
			idx := (pos + u64(bit)) & m.mask
			if unsafe { m.keys[idx] } == key {
				return unsafe { m.vals[idx] }
			}
			eq_mask &= eq_mask - 1
		}
		if grp.eq(splat_empty).bitmask() != 0 {
			return none
		}
		step += 16
		pos = (pos + step) & m.mask
	}
	return none
}

// get returns the value mapped to `key`, or none if absent.
@[direct_array_access; inline]
pub fn (m &SwissMapU64[V]) get(key u64) ?V {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return none
	}
	h := hash_u64(key)
	h2 := u8(h & 0x7f)
	pos := (h >> 7) & m.mask
	C.kestrel_prefetch_read(unsafe { m.keys + pos })
	splat_h2 := splat_u8x16_fast(h2)
	grp := load_u8x16_ptr(unsafe { m.ctrl + pos })
	eq_mask := grp.eq(splat_h2).bitmask()
	if _likely_(eq_mask != 0) {
		bit := bits.trailing_zeros_16(eq_mask)
		idx := (pos + u64(bit)) & m.mask
		if _likely_(unsafe { m.keys[idx] } == key) {
			return unsafe { m.vals[idx] }
		}
		if (eq_mask & (eq_mask - 1)) == 0 && grp.eq(splat_u8x16_fast(swiss_empty)).bitmask() != 0 {
			return none
		}
		return m.get_slow(h, key)
	}
	if _likely_(grp.eq(splat_u8x16_fast(swiss_empty)).bitmask() != 0) {
		return none
	}
	return m.get_slow(h, key)
}

// get_or_default returns the value mapped to `key`, or `default_val` if absent.
@[inline]
pub fn (m &SwissMapU64[V]) get_or_default(key u64, default_val V) V {
	if val := m.get(key) {
		return val
	}
	return default_val
}

// contains returns true if `key` exists in the map.
@[inline]
pub fn (m &SwissMapU64[V]) contains(key u64) bool {
	if _ := m.get(key) {
		return true
	}
	return false
}

// delete removes `key` and returns true if it was present.
pub fn (mut m SwissMapU64[V]) delete(key u64) bool {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return false
	}
	h := hash_u64(key)
	h2 := u8(h & 0x7f)
	splat_h2 := splat_u8x16_fast(h2)
	splat_empty := splat_u8x16_fast(swiss_empty)
	mut pos := (h >> 7) & m.mask
	mut step := u64(0)
	for {
		grp := load_u8x16_ptr(unsafe { m.ctrl + pos })
		mut eq_mask := grp.eq(splat_h2).bitmask()
		for eq_mask != 0 {
			bit := bits.trailing_zeros_16(eq_mask)
			idx := (pos + u64(bit)) & m.mask
			if unsafe { m.keys[idx] } == key {
				m.set_ctrl(idx, swiss_tomb)
				unsafe {
					m.vals[idx] = V{}
				}
				m.len--
				m.tombstones++
				return true
			}
			eq_mask &= eq_mask - 1
		}
		if grp.eq(splat_empty).bitmask() != 0 {
			return false
		}
		step += 16
		pos = (pos + step) & m.mask
	}
	return false
}

// count returns the number of active entries.
@[inline; noalloc]
pub fn (m &SwissMapU64[V]) count() int {
	return m.len
}

// clear resets all entries in place.
@[inline]
pub fn (mut m SwissMapU64[V]) clear() {
	if _unlikely_(m.len == 0 && m.tombstones == 0) {
		return
	}
	if m.cap > 0 && m.ctrl != unsafe { nil } {
		unsafe {
			C.memset(m.ctrl, int(swiss_empty), uint(m.cap + 16))
		}
	}
	m.len = 0
	m.tombstones = 0
}

// shrink_to_fit reduces the packed C-heap buffer to fit current entries.
pub fn (mut m SwissMapU64[V]) shrink_to_fit() {
	if m.cap <= 16 {
		return
	}
	mut cap := 16
	target := if m.len < 8 { 16 } else { (m.len * 8) / 7 + 1 }
	for cap < target {
		cap <<= 1
	}
	if cap < m.cap {
		m.rehash(cap)
	}
}

// free releases the single packed C-heap backing buffer.
pub fn (mut m SwissMapU64[V]) free() {
	free_noscan(m.ctrl)
	m.ctrl = unsafe { nil }
	m.keys = unsafe { nil }
	m.vals = unsafe { nil }
	m.cap = 0
	m.mask = 0
	m.len = 0
	m.tombstones = 0
	m.grow = 0
}
