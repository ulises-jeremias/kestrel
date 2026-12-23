module mem

// ============================================================================
// Unmanaged C-Heap Noscan Allocators (zero Boehm GC scanning & zero lock)
// ============================================================================

// alloc_noscan_zero allocates `bytes` zero-initialized bytes via C.calloc.
// Memory is outside Boehm GC tracing and must be released with free_noscan.
@[inline]
pub fn alloc_noscan_zero(bytes uint) voidptr {
	sz := if bytes == 0 { uint(1) } else { bytes }
	ptr := unsafe { C.calloc(1, sz) }
	if ptr == unsafe { nil } {
		panic('alloc_noscan_zero: out of memory')
	}
	return ptr
}

// free_noscan releases memory allocated by alloc_noscan_zero / alloc_noscan_*.
@[inline]
pub fn free_noscan(ptr voidptr) {
	if ptr != unsafe { nil } {
		unsafe {
			C.free(ptr)
		}
	}
}

// alloc_noscan_item allocates a zeroed struct T on the unmanaged C heap
// without generating a stack literal initializer in C.
@[inline]
pub fn alloc_noscan_item[T]() &T {
	return unsafe { &T(alloc_noscan_zero(uint(sizeof(T)))) }
}

// alloc_noscan_array allocates `count` zeroed T elements on the unmanaged C heap.
@[inline]
pub fn alloc_noscan_array[T](count int) &T {
	n := if count <= 0 { 1 } else { count }
	ptr := unsafe { C.calloc(uint(n), uint(sizeof(T))) }
	if ptr == unsafe { nil } {
		panic('alloc_noscan_array: out of memory')
	}
	return unsafe { &T(ptr) }
}

// NoscanSlab[T] stores flat unmanaged records on C heap indexed by 32-bit handles.
// Index 0 is reserved as the zeroed nil sentinel. Zero Boehm GC overhead.
pub struct NoscanSlab[T] {
pub mut:
	data &T = unsafe { nil }
	len  int
	cap  int
}

pub fn new_noscan_slab[T](initial_cap int) NoscanSlab[T] {
	cap := if initial_cap < 16 { 16 } else { initial_cap }
	return NoscanSlab[T]{
		data: alloc_noscan_array[T](cap)
		len: 1 // index 0 reserved as nil
		cap: cap
	}
}

@[inline]
fn (mut s NoscanSlab[T]) ensure_cap(min_cap int) {
	if s.data == unsafe { nil } {
		cap := if min_cap < 16 { 16 } else { min_cap }
		s.data = alloc_noscan_array[T](cap)
		s.len = 1
		s.cap = cap
		return
	}
	if min_cap <= s.cap {
		return
	}
	mut new_cap := s.cap * 2
	for new_cap < min_cap {
		new_cap *= 2
	}
	next := alloc_noscan_array[T](new_cap)
	unsafe {
		C.memcpy(next, s.data, uint(s.len) * uint(sizeof(T)))
		C.free(s.data)
	}
	s.data = next
	s.cap = new_cap
}

@[inline]
pub fn (mut s NoscanSlab[T]) push(item T) u32 {
	s.ensure_cap(s.len + 1)
	idx := u32(s.len)
	unsafe {
		s.data[s.len] = item
	}
	s.len++
	return idx
}

@[inline]
pub fn (mut s NoscanSlab[T]) alloc_zero() u32 {
	s.ensure_cap(s.len + 1)
	idx := u32(s.len)
	unsafe {
		C.memset(&s.data[s.len], 0, uint(sizeof(T)))
	}
	s.len++
	return idx
}

@[inline]
pub fn (s &NoscanSlab[T]) get(id u32) T {
	return unsafe { s.data[id] }
}

@[inline]
pub fn (s &NoscanSlab[T]) get_ptr(id u32) &T {
	return unsafe { &s.data[id] }
}

@[inline]
pub fn (mut s NoscanSlab[T]) set(id u32, item T) {
	unsafe {
		s.data[id] = item
	}
}

@[inline]
pub fn (s &NoscanSlab[T]) active_count() int {
	return if s.len > 0 { s.len - 1 } else { 0 }
}

@[inline]
pub fn (mut s NoscanSlab[T]) reset() {
	if s.data != unsafe { nil } {
		s.len = 1
		unsafe {
			C.memset(s.data, 0, uint(sizeof(T)))
		}
	} else {
		s.len = 0
	}
}

pub fn (mut s NoscanSlab[T]) free() {
	free_noscan(s.data)
	s.data = unsafe { nil }
	s.len = 0
	s.cap = 0
}

// BumpArena is a flat contiguous byte arena with 32-bit offset addressing
// and zero V-managed pointers inside stored records.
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
	eff_align := if align == 0 { u64(1) } else { align }
	mask := eff_align - 1
	aligned := (a.used + mask) & ~mask
	end := aligned + n
	if end > u64(a.data.len) {
		mut new_cap := u64(a.data.len) * 2
		if new_cap < end {
			new_cap = end + (end >> 1)
		}
		mut new_data := []u8{len: int(new_cap), cap: int(new_cap)}
		if a.used > 0 {
			unsafe {
				C.memcpy(new_data.data, a.data.data, int(a.used))
			}
		}
		unsafe {
			a.data.free()
		}
		a.data = new_data
	}
	a.used = end
	return u32(aligned)
}

@[direct_array_access; inline]
pub fn (mut a BumpArena) alloc_zeroed(n u64, align u64) u32 {
	off := a.alloc_bytes(n, align)
	if n > 0 {
		unsafe {
			C.memset(&a.data[off], 0, int(n))
		}
	}
	return off
}

@[inline]
pub fn (mut a BumpArena) alloc_u32_slice(count int) u32 {
	return a.alloc_bytes(u64(count) * 4, 4) >> 2
}

@[direct_array_access]
pub fn (mut a BumpArena) push_bytes(src []u8) u32 {
	if src.len == 0 {
		return u32(a.used)
	}
	off := a.alloc_bytes(u64(src.len), 1)
	unsafe {
		C.memcpy(&a.data[off], src.data, src.len)
	}
	return off
}

@[direct_array_access]
pub fn (mut a BumpArena) push_string(s string) (u32, u32) {
	if s.len == 0 {
		return 0, 0
	}
	off := a.alloc_bytes(u64(s.len), 1)
	unsafe {
		C.memcpy(&a.data[off], s.str, s.len)
	}
	return off, u32(s.len)
}

@[direct_array_access; inline]
pub fn (a &BumpArena) ptr_at(offset u32) &u8 {
	return unsafe { &a.data[offset] }
}

@[direct_array_access]
pub fn (a &BumpArena) copy_bytes(offset u32, len u32) []u8 {
	if len == 0 {
		return []u8{}
	}
	mut out := []u8{len: int(len)}
	unsafe {
		C.memcpy(out.data, &a.data[offset], int(len))
	}
	return out
}

@[direct_array_access; inline]
pub fn (a &BumpArena) slice(offset u32, len u32) []u8 {
	return a.copy_bytes(offset, len)
}

@[direct_array_access; inline]
pub fn (a &BumpArena) get_u32(word_idx u32) u32 {
	byte_off := int(word_idx << 2)
	mut v := u32(0)
	unsafe {
		C.memcpy(&v, &a.data[byte_off], 4)
	}
	return v
}

@[direct_array_access; inline]
pub fn (mut a BumpArena) set_u32(word_idx u32, val u32) {
	byte_off := int(word_idx << 2)
	unsafe {
		C.memcpy(&a.data[byte_off], &val, 4)
	}
}

@[inline]
pub fn (a &BumpArena) used_bytes() u64 {
	return a.used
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

// SlabPool[T] stores flat value records indexed by 32-bit handles.
// Index 0 is reserved as the zeroed nil sentinel.
pub struct SlabPool[T] {
pub mut:
	items []T
}

pub fn new_slab_pool[T](initial_cap int) SlabPool[T] {
	cap := if initial_cap < 16 { 16 } else { initial_cap }
	mut items := []T{cap: cap}
	items << T{}
	return SlabPool[T]{
		items: items
	}
}

@[inline]
fn (mut p SlabPool[T]) ensure_one() {
	if p.items.len >= p.items.cap {
		new_cap := if p.items.cap < 16 { 16 } else { p.items.cap * 2 }
		mut next := []T{len: p.items.len, cap: new_cap}
		if p.items.len > 0 {
			unsafe {
				C.memcpy(next.data, p.items.data, p.items.len * int(sizeof(T)))
			}
		}
		unsafe {
			p.items.free()
		}
		p.items = next
	}
}

@[inline]
pub fn (mut p SlabPool[T]) push(item T) u32 {
	p.ensure_one()
	idx := u32(p.items.len)
	p.items << item
	return idx
}

@[inline]
pub fn (mut p SlabPool[T]) alloc_zero() u32 {
	p.ensure_one()
	idx := u32(p.items.len)
	p.items << T{}
	return idx
}

@[direct_array_access; inline]
pub fn (p &SlabPool[T]) get(id u32) T {
	return p.items[id]
}

@[direct_array_access; inline]
pub fn (p &SlabPool[T]) get_ptr(id u32) &T {
	return &p.items[id]
}

@[direct_array_access; inline]
pub fn (mut p SlabPool[T]) set(id u32, item T) {
	p.items[id] = item
}

@[inline]
pub fn (p &SlabPool[T]) len() int {
	return p.items.len
}

@[inline]
pub fn (p &SlabPool[T]) active_count() int {
	return if p.items.len > 0 { p.items.len - 1 } else { 0 }
}

pub fn (mut p SlabPool[T]) reset() {
	if p.items.len > 1 {
		p.items.trim(1)
	} else if p.items.len == 0 {
		p.items << T{}
	}
	p.items[0] = T{}
}

pub fn (mut p SlabPool[T]) free() {
	unsafe {
		p.items.free()
	}
}

// NodeHeader is the 24-byte (6 x u32) header for flat AST nodes (Spec §7.2).
pub struct NodeHeader {
pub mut:
	kind   u16
	class  u8
	bits   u8
	flags  u32
	parent NodeId
	pos    i32
	end    i32
	id     u32
}

pub const node_header_words = 6

// NodeSlabPool stores flat AST node headers + variable u32 slots in a single []u32 slab.
// Word offsets [0..6) are the zeroed NIL node so NodeId(0) always reads zeros safely.
pub struct NodeSlabPool {
pub mut:
	words []u32
	count u32
}

pub fn new_node_slab_pool(initial_words int) NodeSlabPool {
	cap := if initial_words < 256 { 256 } else { initial_words }
	mut words := []u32{len: node_header_words, cap: cap}
	return NodeSlabPool{
		words: words
		count: 0
	}
}

@[direct_array_access]
pub fn (mut p NodeSlabPool) alloc_node(h NodeHeader, slot_count int) NodeId {
	id := NodeId(p.words.len)
	total := node_header_words + slot_count
	old_len := p.words.len
	need := old_len + total
	if need > p.words.cap {
		mut new_cap := if p.words.cap < 256 { 256 } else { p.words.cap * 2 }
		if new_cap < need {
			new_cap = need + (need >> 1)
		}
		mut next := []u32{len: old_len, cap: new_cap}
		if old_len > 0 {
			unsafe {
				C.memcpy(next.data, p.words.data, old_len * 4)
			}
		}
		unsafe {
			p.words.free()
		}
		p.words = next
	}
	unsafe {
		p.words.grow_len(total)
	}
	w0 := u32(h.kind) | (u32(h.class) << 16) | (u32(h.bits) << 24)
	p.words[old_len] = w0
	p.words[old_len + 1] = h.flags
	p.words[old_len + 2] = u32(h.parent)
	p.words[old_len + 3] = u32(h.pos)
	p.words[old_len + 4] = u32(h.end)
	p.words[old_len + 5] = h.id
	p.count++
	return id
}

@[direct_array_access; inline]
pub fn (p &NodeSlabPool) get_header(id NodeId) NodeHeader {
	w0 := p.words[id]
	return NodeHeader{
		kind: u16(w0 & 0xffff)
		class: u8((w0 >> 16) & 0xff)
		bits: u8((w0 >> 24) & 0xff)
		flags: p.words[id + 1]
		parent: NodeId(p.words[id + 2])
		pos: i32(p.words[id + 3])
		end: i32(p.words[id + 4])
		id: p.words[id + 5]
	}
}

@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) set_header(id NodeId, h NodeHeader) {
	p.words[id] = u32(h.kind) | (u32(h.class) << 16) | (u32(h.bits) << 24)
	p.words[id + 1] = h.flags
	p.words[id + 2] = u32(h.parent)
	p.words[id + 3] = u32(h.pos)
	p.words[id + 4] = u32(h.end)
	p.words[id + 5] = h.id
}

@[direct_array_access; inline]
pub fn (p &NodeSlabPool) get_slot(id NodeId, slot_idx int) u32 {
	return p.words[int(id) + node_header_words + slot_idx]
}

@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) set_slot(id NodeId, slot_idx int, val u32) {
	p.words[int(id) + node_header_words + slot_idx] = val
}

@[direct_array_access; inline]
pub fn (p &NodeSlabPool) kind(id NodeId) u16 {
	return u16(p.words[id] & 0xffff)
}

@[direct_array_access; inline]
pub fn (p &NodeSlabPool) flags(id NodeId) u32 {
	return p.words[id + 1]
}

@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) set_flags(id NodeId, flags u32) {
	p.words[id + 1] = flags
}

@[direct_array_access; inline]
pub fn (p &NodeSlabPool) parent(id NodeId) NodeId {
	return NodeId(p.words[id + 2])
}

@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) set_parent(id NodeId, parent NodeId) {
	p.words[id + 2] = u32(parent)
}

pub fn (mut p NodeSlabPool) reset() {
	if p.words.len > node_header_words {
		p.words.trim(node_header_words)
	}
	for i in 0 .. node_header_words {
		p.words[i] = 0
	}
	p.count = 0
}

pub fn (mut p NodeSlabPool) free() {
	unsafe {
		p.words.free()
	}
	p.count = 0
}
