module mem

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
	grow          int
	has_empty_key bool
	empty_key_val u32
	has_tomb_key  bool
	tomb_key_val  u32
}

@[must_use]
pub fn new_flat_map_u32(initial_cap int) FlatMapU32 {
	mut cap := 16
	target := if initial_cap < 8 { 16 } else { initial_cap * 2 }
	for cap < target {
		cap <<= 1
	}
	mut slots := make_unmanaged_array[FlatSlotU32](cap, cap)
	unsafe {
		C.memset(slots.data, 0xff, uint(cap) * uint(sizeof(FlatSlotU32)))
	}
	return FlatMapU32{
		slots: slots
		mask: u32(cap - 1)
		len: 0
		grow: (cap * 3) >> 2
	}
}

@[inline; noalloc; ignore_overflow]
pub fn hash_u32(x u32) u32 {
	mut h := x
	h ^= h >> 16
	h *= u32(0x7feb352d)
	h ^= h >> 15
	h *= u32(0x846ca68b)
	h ^= h >> 16
	return h
}

@[direct_array_access]
fn (mut m FlatMapU32) rehash(new_cap int) {
	old := m.slots
	mut next := make_unmanaged_array[FlatSlotU32](new_cap, new_cap)
	unsafe {
		C.memset(next.data, 0xff, uint(new_cap) * uint(sizeof(FlatSlotU32)))
	}
	m.slots = next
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
	if _unlikely_(m.len >= m.grow) {
		m.rehash(m.slots.len * 2)
	}
	mut idx := hash_u32(key) & m.mask
	mut first_tomb := -1
	for {
		k := m.slots[idx].key
		if k == empty_key_u32 {
			target := if first_tomb >= 0 { u32(first_tomb) } else { idx }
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

@[direct_array_access; inline]
pub fn (m &FlatMapU32) get(key u32) ?u32 {
	if m.len == 0 {
		return none
	}
	if key == empty_key_u32 {
		return if m.has_empty_key { m.empty_key_val } else { none }
	}
	if key == tombstone_key_u32 {
		return if m.has_tomb_key { m.tomb_key_val } else { none }
	}
	if m.slots.len == 0 {
		return none
	}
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
	return none
}

@[direct_array_access; inline]
pub fn (m &FlatMapU32) get_or_default(key u32, default_val u32) u32 {
	if m.len == 0 {
		return default_val
	}
	if key == empty_key_u32 {
		return if m.has_empty_key { m.empty_key_val } else { default_val }
	}
	if key == tombstone_key_u32 {
		return if m.has_tomb_key { m.tomb_key_val } else { default_val }
	}
	if m.slots.len == 0 {
		return default_val
	}
	mut idx := hash_u32(key) & m.mask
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

@[inline]
pub fn (m &FlatMapU32) contains(key u32) bool {
	if _ := m.get(key) {
		return true
	}
	return false
}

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
			return true
		}
		if k == empty_key_u32 {
			return false
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

@[inline; noalloc]
pub fn (m &FlatMapU32) count() int {
	return m.len
}

@[direct_array_access]
pub fn (mut m FlatMapU32) clear() {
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
}

pub fn (mut m FlatMapU32) free() {
	free_unmanaged_array(mut m.slots)
	m.has_empty_key = false
	m.empty_key_val = 0
	m.has_tomb_key = false
	m.tomb_key_val = 0
	m.mask = 0
	m.grow = 0
	m.len = 0
}

// Generic FlatMap[V] mapping u32 -> V with flat value slab storage.
const slot_empty = u8(0)
const slot_filled = u8(1)
const slot_tomb = u8(2)

@[nocopy]
pub struct FlatMap[V] {
mut:
	states []u8
	keys   []u32
	vals   []V
	mask   u32
	len    int
	grow   int
}

@[must_use]
pub fn new_flat_map[V](initial_cap int) FlatMap[V] {
	mut cap := 16
	target := if initial_cap < 8 { 16 } else { initial_cap * 2 }
	for cap < target {
		cap <<= 1
	}
	return FlatMap[V]{
		states: []u8{len: cap}
		keys: []u32{len: cap}
		vals: []V{len: cap}
		mask: u32(cap - 1)
		len: 0
		grow: (cap * 3) >> 2
	}
}

@[direct_array_access]
fn (mut m FlatMap[V]) rehash(new_cap int) {
	old_states := m.states
	old_keys := m.keys
	old_vals := m.vals
	m.states = []u8{len: new_cap}
	m.keys = []u32{len: new_cap}
	m.vals = []V{len: new_cap}
	m.mask = u32(new_cap - 1)
	m.grow = (new_cap * 3) >> 2
	m.len = 0
	for i in 0 .. old_states.len {
		if old_states[i] == slot_filled {
			k := old_keys[i]
			mut idx := hash_u32(k) & m.mask
			for m.states[idx] == slot_filled {
				idx = (idx + 1) & m.mask
			}
			m.states[idx] = slot_filled
			m.keys[idx] = k
			m.vals[idx] = old_vals[i]
			m.len++
		}
	}
	unsafe {
		old_states.free()
		old_keys.free()
		old_vals.free()
	}
}

@[direct_array_access]
pub fn (mut m FlatMap[V]) set(key u32, val V) {
	if m.len >= m.grow {
		m.rehash(m.states.len * 2)
	}
	mut idx := hash_u32(key) & m.mask
	mut first_tomb := -1
	for {
		st := m.states[idx]
		if st == slot_empty {
			target := if first_tomb >= 0 { u32(first_tomb) } else { idx }
			m.states[target] = slot_filled
			m.keys[target] = key
			m.vals[target] = val
			m.len++
			return
		}
		if st == slot_tomb {
			if first_tomb < 0 {
				first_tomb = int(idx)
			}
		} else if m.keys[idx] == key {
			m.vals[idx] = val
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access]
pub fn (m &FlatMap[V]) get(key u32) ?V {
	if m.len == 0 || m.states.len == 0 {
		return none
	}
	mut idx := hash_u32(key) & m.mask
	for {
		st := m.states[idx]
		if st == slot_empty {
			return none
		}
		if st == slot_filled && m.keys[idx] == key {
			return m.vals[idx]
		}
		idx = (idx + 1) & m.mask
	}
	return none
}

@[direct_array_access]
pub fn (mut m FlatMap[V]) delete(key u32) bool {
	mut idx := hash_u32(key) & m.mask
	for {
		st := m.states[idx]
		if st == slot_empty {
			return false
		}
		if st == slot_filled && m.keys[idx] == key {
			m.states[idx] = slot_tomb
			m.vals[idx] = V{}
			m.len--
			return true
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

@[inline; noalloc]
pub fn (m &FlatMap[V]) count() int {
	return m.len
}

@[direct_array_access]
pub fn (mut m FlatMap[V]) clear() {
	for i in 0 .. m.states.len {
		m.states[i] = slot_empty
		m.keys[i] = 0
		m.vals[i] = V{}
	}
	m.len = 0
}

pub fn (mut m FlatMap[V]) free() {
	unsafe {
		m.states.free()
		m.keys.free()
		m.vals.free()
	}
	m.len = 0
}

// ============================================================================
// FlatMapU64[V]: Zero-GC-pointer unmanaged C-heap open-addressing u64 -> V map
// Backed by alloc_noscan_zero (C.calloc) / free_noscan (C.free).
// ============================================================================

@[inline; noalloc; ignore_overflow]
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
	states     &u8  = unsafe { nil }
	keys       &u64 = unsafe { nil }
	vals       &V   = unsafe { nil }
	cap        int
	mask       u64
	len        int
	tombstones int
	grow       int
}

@[must_use]
pub fn new_flat_map_u64[V](initial_cap int) FlatMapU64[V] {
	if initial_cap <= 0 {
		return FlatMapU64[V]{}
	}
	mut cap := 16
	target := initial_cap * 2
	for cap < target {
		cap <<= 1
	}
	return FlatMapU64[V]{
		states: &u8(alloc_noscan_zero(uint(cap)))
		keys: alloc_noscan_array[u64](cap)
		vals: alloc_noscan_array[V](cap)
		cap: cap
		mask: u64(cap - 1)
		len: 0
		tombstones: 0
		grow: (cap * 3) >> 2
	}
}

fn (mut m FlatMapU64[V]) rehash(new_cap int) {
	old_states := m.states
	old_keys := m.keys
	old_vals := m.vals
	old_cap := m.cap

	m.states = &u8(alloc_noscan_zero(uint(new_cap)))
	m.keys = alloc_noscan_array[u64](new_cap)
	m.vals = alloc_noscan_array[V](new_cap)
	m.cap = new_cap
	m.mask = u64(new_cap - 1)
	m.len = 0
	m.tombstones = 0
	m.grow = (new_cap * 3) >> 2

	if old_states != unsafe { nil } {
		for i in 0 .. old_cap {
			if unsafe { old_states[i] } == slot_filled {
				k := unsafe { old_keys[i] }
				mut idx := hash_u64(k) & m.mask
				for unsafe { m.states[idx] } == slot_filled {
					idx = (idx + 1) & m.mask
				}
				unsafe {
					m.states[idx] = slot_filled
					m.keys[idx] = k
					m.vals[idx] = old_vals[i]
				}
				m.len++
			}
		}
		free_noscan(old_states)
		free_noscan(old_keys)
		free_noscan(old_vals)
	}
}

@[inline]
pub fn (mut m FlatMapU64[V]) set(key u64, val V) {
	if m.cap == 0 {
		m.rehash(16)
	} else if m.len + m.tombstones >= m.grow {
		next_cap := if m.tombstones > m.len { m.cap } else { m.cap * 2 }
		m.rehash(next_cap)
	}
	mut idx := hash_u64(key) & m.mask
	mut first_tomb := -1
	for {
		st := unsafe { m.states[idx] }
		if st == slot_empty {
			target := if first_tomb >= 0 { u64(first_tomb) } else { idx }
			if first_tomb >= 0 {
				m.tombstones--
			}
			unsafe {
				m.states[target] = slot_filled
				m.keys[target] = key
				m.vals[target] = val
			}
			m.len++
			return
		}
		if st == slot_tomb {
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

@[inline]
pub fn (m &FlatMapU64[V]) get(key u64) ?V {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return none
	}
	mut idx := hash_u64(key) & m.mask
	for {
		st := unsafe { m.states[idx] }
		if st == slot_empty {
			return none
		}
		if st == slot_filled && unsafe { m.keys[idx] } == key {
			return unsafe { m.vals[idx] }
		}
		idx = (idx + 1) & m.mask
	}
	return none
}

@[inline]
pub fn (m &FlatMapU64[V]) get_or_default(key u64, default_val V) V {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return default_val
	}
	mut idx := hash_u64(key) & m.mask
	for {
		st := unsafe { m.states[idx] }
		if st == slot_empty {
			return default_val
		}
		if st == slot_filled && unsafe { m.keys[idx] } == key {
			return unsafe { m.vals[idx] }
		}
		idx = (idx + 1) & m.mask
	}
	return default_val
}

@[inline]
pub fn (m &FlatMapU64[V]) contains(key u64) bool {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return false
	}
	mut idx := hash_u64(key) & m.mask
	for {
		st := unsafe { m.states[idx] }
		if st == slot_empty {
			return false
		}
		if st == slot_filled && unsafe { m.keys[idx] } == key {
			return true
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

pub fn (mut m FlatMapU64[V]) delete(key u64) bool {
	if _unlikely_(m.len == 0 || m.cap == 0) {
		return false
	}
	mut idx := hash_u64(key) & m.mask
	for {
		st := unsafe { m.states[idx] }
		if st == slot_empty {
			return false
		}
		if st == slot_filled && unsafe { m.keys[idx] } == key {
			unsafe {
				m.states[idx] = slot_tomb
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

@[inline; noalloc]
pub fn (m &FlatMapU64[V]) count() int {
	return m.len
}

// clear zeroes slot states in place without freeing backing buffers.
@[inline]
pub fn (mut m FlatMapU64[V]) clear() {
	if m.cap > 0 && m.states != unsafe { nil } && (m.len > 0 || m.tombstones > 0) {
		unsafe {
			C.memset(m.states, 0, uint(m.cap))
		}
	}
	m.len = 0
	m.tombstones = 0
}

pub fn (mut m FlatMapU64[V]) free() {
	free_noscan(m.states)
	free_noscan(m.keys)
	free_noscan(m.vals)
	m.states = unsafe { nil }
	m.keys = unsafe { nil }
	m.vals = unsafe { nil }
	m.cap = 0
	m.mask = 0
	m.len = 0
	m.tombstones = 0
	m.grow = 0
}
