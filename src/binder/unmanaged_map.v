module binder

import mem

struct UnmanagedSlotU32 {
mut:
	key u32
	val u32
}

// UnmanagedMapU32 is a C-heap backed open-addressing u32 -> u32 hash map
// with zero Boehm GC allocations or scanning. Key 0 uses an inline fast slot.
pub struct UnmanagedMapU32 {
mut:
	slots    &UnmanagedSlotU32 = unsafe { nil }
	mask     u32
	len      u32
	grow     u32
	has_zero bool
	zero_val u32
}

@[inline]
fn alloc_zeroed_u32_slots(cap int) &UnmanagedSlotU32 {
	if cap <= 32 {
		raw := mem.alloc_noscan_raw(uint(cap) * uint(sizeof(UnmanagedSlotU32)))
		p := unsafe { &u64(raw) }
		for i := 0; i < cap; i++ {
			unsafe {
				p[i] = 0
			}
		}
		return &UnmanagedSlotU32(raw)
	}
	if cap <= 2048 {
		raw := mem.alloc_noscan_raw(uint(cap) * uint(sizeof(UnmanagedSlotU32)))
		unsafe {
			C.memset(raw, 0, uint(cap) * uint(sizeof(UnmanagedSlotU32)))
		}
		return &UnmanagedSlotU32(raw)
	}
	return mem.alloc_noscan_array[UnmanagedSlotU32](cap)
}

@[inline]
pub fn new_unmanaged_map_u32(initial_cap int) UnmanagedMapU32 {
	mut cap := 8
	target := if initial_cap <= 4 { 8 } else { initial_cap + (initial_cap >> 1) }
	for cap < target {
		cap <<= 1
	}
	return UnmanagedMapU32{
		slots: alloc_zeroed_u32_slots(cap)
		mask:  u32(cap - 1)
		grow:  u32((cap * 3) >> 2)
	}
}

@[inline; noalloc]
fn um_hash_u32(x u32) u32 {
	mut h := x ^ (x >> 15)
	h *= u32(0x85ebca6b)
	h ^= h >> 13
	return h
}

@[noinline]
fn (mut m UnmanagedMapU32) rehash(new_cap int) {
	old := m.slots
	old_cap := if !isnil(old) { int(m.mask) + 1 } else { 0 }
	m.slots = alloc_zeroed_u32_slots(new_cap)
	m.mask = u32(new_cap - 1)
	m.grow = u32((new_cap * 3) >> 2)
	for i := 0; i < old_cap; i++ {
		s := unsafe { old[i] }
		if s.key != 0 {
			mut idx := um_hash_u32(s.key) & m.mask
			for unsafe { m.slots[idx].key != 0 } {
				idx = (idx + 1) & m.mask
			}
			unsafe {
				m.slots[idx].key = s.key
				m.slots[idx].val = s.val
			}
		}
	}
	if !isnil(old) {
		mem.free_noscan(old)
	}
}

@[inline]
pub fn (m &UnmanagedMapU32) get_or_zero(key u32) u32 {
	if _unlikely_(key == 0) {
		return if m.has_zero { m.zero_val } else { u32(0) }
	}
	if _unlikely_(isnil(m.slots)) {
		return 0
	}
	mut idx := um_hash_u32(key) & m.mask
	for {
		k := unsafe { m.slots[idx].key }
		if k == 0 {
			return 0
		}
		if _likely_(k == key) {
			return unsafe { m.slots[idx].val }
		}
		idx = (idx + 1) & m.mask
	}
	return 0
}

@[inline]
pub fn (m &UnmanagedMapU32) get(key u32) ?u32 {
	if key == 0 {
		if m.has_zero {
			return m.zero_val
		}
		return none
	}
	if isnil(m.slots) {
		return none
	}
	mut idx := um_hash_u32(key) & m.mask
	for {
		k := unsafe { m.slots[idx].key }
		if k == 0 {
			return none
		}
		if k == key {
			return unsafe { m.slots[idx].val }
		}
		idx = (idx + 1) & m.mask
	}
	return none
}

@[noinline]
fn (mut m UnmanagedMapU32) set_zero_key(val u32) {
	if !m.has_zero {
		m.has_zero = true
		m.len++
	}
	m.zero_val = val
}

@[noinline]
fn (mut m UnmanagedMapU32) ensure_insert_room() {
	if isnil(m.slots) {
		m.rehash(8)
	} else {
		m.rehash((int(m.mask) + 1) * 2)
	}
}

@[inline]
pub fn (mut m UnmanagedMapU32) set(key u32, val u32) {
	if _unlikely_(key == 0) {
		m.set_zero_key(val)
		return
	}
	m.set_nonzero(key, val)
}

@[inline]
pub fn (mut m UnmanagedMapU32) set_nonzero(key u32, val u32) {
	if _unlikely_(isnil(m.slots) || m.len >= m.grow) {
		m.ensure_insert_room()
	}
	mut idx := um_hash_u32(key) & m.mask
	for {
		k := unsafe { m.slots[idx].key }
		if k == 0 {
			unsafe {
				m.slots[idx].key = key
				m.slots[idx].val = val
			}
			m.len++
			return
		}
		if k == key {
			unsafe {
				m.slots[idx].val = val
			}
			return
		}
		idx = (idx + 1) & m.mask
	}
}

// insert_absent_nonzero inserts `(key, val)` assuming `key != 0` and `key` is known absent.
@[inline]
pub fn (mut m UnmanagedMapU32) insert_absent_nonzero(key u32, val u32) {
	if _unlikely_(isnil(m.slots) || m.len >= m.grow) {
		m.ensure_insert_room()
	}
	mut idx := um_hash_u32(key) & m.mask
	for unsafe { m.slots[idx].key != 0 } {
		idx = (idx + 1) & m.mask
	}
	unsafe {
		m.slots[idx].key = key
		m.slots[idx].val = val
	}
	m.len++
}

@[inline]
pub fn (mut m UnmanagedMapU32) set_returning_inserted(key u32, val u32) bool {
	if _unlikely_(key == 0) {
		inserted := !m.has_zero
		if inserted {
			m.has_zero = true
			m.len++
		}
		m.zero_val = val
		return inserted
	}
	if _unlikely_(isnil(m.slots) || m.len >= m.grow) {
		m.ensure_insert_room()
	}
	mut idx := um_hash_u32(key) & m.mask
	for {
		k := unsafe { m.slots[idx].key }
		if k == 0 {
			unsafe {
				m.slots[idx].key = key
				m.slots[idx].val = val
			}
			m.len++
			return true
		}
		if k == key {
			unsafe {
				m.slots[idx].val = val
			}
			return false
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

@[inline]
pub fn (mut m UnmanagedMapU32) set_if_absent(key u32, val u32) bool {
	if key == 0 {
		if m.has_zero {
			return false
		}
		m.has_zero = true
		m.zero_val = val
		m.len++
		return true
	}
	if isnil(m.slots) {
		m.rehash(8)
	} else if m.len >= m.grow {
		m.rehash((int(m.mask) + 1) * 2)
	}
	mut idx := um_hash_u32(key) & m.mask
	for {
		k := unsafe { m.slots[idx].key }
		if k == 0 {
			unsafe {
				m.slots[idx].key = key
				m.slots[idx].val = val
			}
			m.len++
			return true
		}
		if k == key {
			return false
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

@[inline]
pub fn (mut m UnmanagedMapU32) clear_val(key u32) {
	if _unlikely_(key == 0) {
		if m.has_zero {
			m.has_zero = false
			m.zero_val = 0
			m.len--
		}
		return
	}
	if _unlikely_(isnil(m.slots)) {
		return
	}
	mut idx := um_hash_u32(key) & m.mask
	for {
		k := unsafe { m.slots[idx].key }
		if k == 0 {
			return
		}
		if _likely_(k == key) {
			unsafe {
				m.slots[idx].val = 0
			}
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[inline; noalloc]
pub fn (m &UnmanagedMapU32) count() int {
	return int(m.len)
}

@[inline; noalloc]
pub fn (m &UnmanagedMapU32) alloc_bytes() u64 {
	if isnil(m.slots) {
		return 0
	}
	return (u64(m.mask) + 1) * u64(sizeof(UnmanagedSlotU32))
}

pub fn (mut m UnmanagedMapU32) shrink_to_fit() {
	if isnil(m.slots) {
		return
	}
	cur_cap := int(m.mask) + 1
	if cur_cap <= 8 {
		return
	}
	if cur_cap == 16 {
		if m.len <= 4 {
			m.rehash(8)
		}
		return
	}
	if int(m.len) * 3 >= cur_cap {
		return
	}
	mut new_cap := cur_cap
	target := if int(m.len) <= 5 { 8 } else { int(m.len) + (int(m.len) >> 1) }
	for new_cap > 8 && (new_cap >> 1) >= target {
		new_cap >>= 1
	}
	if new_cap < cur_cap {
		m.rehash(new_cap)
	}
}

// shrink_to_fit_readonly compacts an open-addressing map that will no longer be mutated
// (e.g. post-bind BoundFile tables), freeing empty tables while keeping probe chains
// fast (<= ~68.75% load) and skipping tiny <= 32-slot maps to avoid churn.
@[inline]
pub fn (mut m UnmanagedMapU32) shrink_to_fit_readonly() {
	m.shrink_to_fit_readonly_floor(32)
}

pub fn (mut m UnmanagedMapU32) shrink_to_fit_readonly_floor(min_cap int) {
	if isnil(m.slots) {
		return
	}
	if m.len == 0 || (m.len == 1 && m.has_zero) {
		mem.free_noscan(m.slots)
		m.slots = unsafe { nil }
		m.mask = 0
		m.grow = 0
		return
	}
	cur_cap := int(m.mask) + 1
	if cur_cap <= min_cap {
		return
	}
	active_non_zero := int(m.len) - if m.has_zero { 1 } else { 0 }
	mut new_cap := cur_cap
	for new_cap > min_cap {
		half := new_cap >> 1
		if active_non_zero * 16 <= half * 11 {
			new_cap = half
		} else {
			break
		}
	}
	if new_cap < cur_cap {
		m.rehash(new_cap)
	}
}

@[inline]
pub fn (mut m UnmanagedMapU32) free() {
	if !isnil(m.slots) {
		mem.free_noscan(m.slots)
		m.slots = unsafe { nil }
	}
	m.mask = 0
	m.len = 0
	m.grow = 0
	m.has_zero = false
	m.zero_val = 0
}
