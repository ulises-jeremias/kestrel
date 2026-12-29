module mem

pub const thp_page_bytes = u64(2 * 1024 * 1024)
pub const madv_populate_write = 23
pub const populate_write_min_bytes = u64(256 * 1024)

$if (linux || macos) && !freestanding && !syscalls {
	#include <sys/mman.h>

	fn C.mmap(addr voidptr, len uint, prot int, flags int, fd int, offset i64) voidptr
	fn C.munmap(addr voidptr, len uint) int
	fn C.madvise(addr voidptr, len uint, advice int) int
}

// ============================================================================
// Unmanaged C-Heap Noscan Allocators (zero Boehm GC scanning & zero lock)
// ============================================================================

// alloc_noscan_zero allocates `bytes` zero-initialized bytes via C.calloc.
// Memory is outside Boehm GC tracing and must be released with free_noscan.
@[inline; must_use; returns_owned: 'free_noscan']
pub fn alloc_noscan_zero(bytes uint) voidptr {
	sz := if bytes == 0 { uint(1) } else { bytes }
	ptr := unsafe { C.calloc(1, sz) }
	if _unlikely_(ptr == unsafe { nil }) {
		panic('alloc_noscan_zero: out of memory')
	}
	return ptr
}

// alloc_noscan_raw allocates `bytes` uninitialized bytes via C.malloc.
// Memory is outside Boehm GC tracing and must be released with free_noscan.
@[inline; must_use; returns_owned: 'free_noscan']
pub fn alloc_noscan_raw(bytes uint) voidptr {
	sz := if bytes == 0 { uint(1) } else { bytes }
	ptr := unsafe { C.malloc(sz) }
	if _unlikely_(ptr == unsafe { nil }) {
		panic('alloc_noscan_raw: out of memory')
	}
	return ptr
}

// realloc_noscan_zero resizes an unmanaged C-heap buffer from old_bytes to new_bytes,
// zero-initializing any newly extended bytes [old_bytes .. new_bytes).
@[inline; must_use; returns_owned: 'free_noscan']
pub fn realloc_noscan_zero(ptr voidptr, old_bytes uint, new_bytes uint) voidptr {
	sz := if new_bytes == 0 { uint(1) } else { new_bytes }
	if ptr == unsafe { nil } {
		return alloc_noscan_zero(sz)
	}
	next := unsafe { C.realloc(ptr, sz) }
	if _unlikely_(next == unsafe { nil }) {
		panic('realloc_noscan_zero: out of memory')
	}
	if sz > old_bytes {
		unsafe {
			C.memset(&u8(next) + old_bytes, 0, sz - old_bytes)
		}
	}
	return next
}

// free_noscan releases memory allocated by alloc_noscan_zero / alloc_noscan_*.
@[inline; noalloc; noescape: 'ptr']
pub fn free_noscan(ptr voidptr) {
	if ptr != unsafe { nil } {
		unsafe {
			C.free(ptr)
		}
	}
}

// alloc_noscan_item allocates a zeroed struct T on the unmanaged C heap
// without generating a stack literal initializer in C.
@[inline; must_use; returns_owned: 'free_noscan']
pub fn alloc_noscan_item[T]() &T {
	return unsafe { &T(alloc_noscan_zero(uint(sizeof(T)))) }
}

// alloc_noscan_array allocates `count` zeroed T elements on the unmanaged C heap.
@[inline; must_use; returns_owned: 'free_noscan']
pub fn alloc_noscan_array[T](count int) &T {
	n := if count <= 0 { 1 } else { count }
	ptr := unsafe { C.calloc(uint(n), uint(sizeof(T))) }
	if _unlikely_(ptr == unsafe { nil }) {
		panic('alloc_noscan_array: out of memory')
	}
	return unsafe { &T(ptr) }
}

// ============================================================================
// Shared Unmanaged Dynamic Array Helpers (zero Boehm GC, zero slice copies)
// ============================================================================

// make_unmanaged_array_raw allocates an uninitialized V []T slice header backed by C.malloc.
// Caller must write elements before reading and release via free_unmanaged_array.
@[inline; must_use]
pub fn make_unmanaged_array_raw[T](cap int, init_len int) []T {
	c := if cap < 16 {
		16
	} else if cap < init_len {
		init_len
	} else {
		cap
	}
	ptr := alloc_noscan_raw(uint(c) * uint(sizeof(T)))
	return unsafe {
		array{
			data:         ptr
			len:          init_len
			cap:          c
			element_size: int(sizeof(T))
			flags:        .noscan_data
		}
	}
}

// grow_unmanaged_array_raw resizes an unmanaged []T backing buffer via C.realloc
// without zero-initializing newly added capacity [old_cap .. new_cap).
pub fn grow_unmanaged_array_raw[T](mut arr []T, min_cap int) {
	if arr.data == unsafe { nil } || arr.cap == 0 {
		new_cap := if min_cap < 16 { 16 } else { min_cap }
		arr = make_unmanaged_array_raw[T](new_cap, arr.len)
		return
	}
	mut new_cap := arr.cap * 2
	if new_cap < min_cap {
		new_cap = min_cap
	}
	elem_sz := uint(sizeof(T))
	next := unsafe { C.realloc(arr.data, uint(new_cap) * elem_sz) }
	if _unlikely_(next == unsafe { nil }) {
		panic('grow_unmanaged_array_raw: out of memory')
	}
	unsafe {
		arr = array{
			data:         next
			len:          arr.len
			cap:          new_cap
			element_size: int(elem_sz)
			flags:        .noscan_data
		}
	}
}

// make_unmanaged_array allocates a V []T slice header backed by C.calloc.
// Must be released via free_unmanaged_array (or free_noscan(arr.data)).
@[inline; must_use]
pub fn make_unmanaged_array[T](cap int, init_len int) []T {
	c := if cap < 16 {
		16
	} else if cap < init_len {
		init_len
	} else {
		cap
	}
	ptr := alloc_noscan_array[T](c)
	return unsafe {
		array{
			data:         ptr
			len:          init_len
			cap:          c
			element_size: int(sizeof(T))
			flags:        .noscan_data
		}
	}
}

// grow_unmanaged_array resizes an unmanaged []T backing buffer via C.realloc,
// zero-initializing newly added capacity [old_cap .. new_cap).
pub fn grow_unmanaged_array[T](mut arr []T, min_cap int) {
	if arr.data == unsafe { nil } || arr.cap == 0 {
		new_cap := if min_cap < 16 { 16 } else { min_cap }
		arr = make_unmanaged_array[T](new_cap, arr.len)
		return
	}
	mut new_cap := arr.cap * 2
	if new_cap < min_cap {
		new_cap = min_cap
	}
	elem_sz := uint(sizeof(T))
	old_bytes := uint(arr.cap) * elem_sz
	new_bytes := uint(new_cap) * elem_sz
	next := realloc_noscan_zero(arr.data, old_bytes, new_bytes)
	unsafe {
		arr = array{
			data:         next
			len:          arr.len
			cap:          new_cap
			element_size: int(elem_sz)
			flags:        .noscan_data
		}
	}
}

// free_unmanaged_array frees the C-heap backing buffer of an unmanaged []T.
@[inline]
pub fn free_unmanaged_array[T](mut arr []T) {
	if arr.data != unsafe { nil } {
		free_noscan(arr.data)
	}
	unsafe {
		arr = array{
			data:         nil
			len:          0
			cap:          0
			element_size: int(sizeof(T))
			flags:        .noscan_data
		}
	}
}

// shrink_unmanaged_array trims unused tail capacity of an unmanaged []T via C.realloc.
pub fn shrink_unmanaged_array[T](mut arr []T) {
	if arr.data == unsafe { nil } || arr.cap <= 16 {
		return
	}
	keep := if arr.len < 16 { 16 } else { arr.len }
	if arr.cap <= keep {
		return
	}
	slack := arr.cap - keep
	if slack <= 16 && slack * 4 <= arr.cap {
		return
	}
	next := unsafe { C.realloc(arr.data, uint(keep) * uint(sizeof(T))) }
	if next != unsafe { nil } {
		unsafe {
			arr.data = next
			arr.cap = keep
		}
	}
}

// UnmanagedBuf[T] is a zero-GC flat dynamic buffer backed by C.calloc/C.realloc/C.free.
@[nocopy]
pub struct UnmanagedBuf[T] {
pub mut:
	data &T = unsafe { nil }
	len  int
	cap  int
}

// new_unmanaged_buf allocates an UnmanagedBuf with `initial_cap` elements.
@[must_use]
pub fn new_unmanaged_buf[T](initial_cap int) UnmanagedBuf[T] {
	if initial_cap <= 0 {
		return UnmanagedBuf[T]{}
	}
	c := if initial_cap < 16 { 16 } else { initial_cap }
	return UnmanagedBuf[T]{
		data: unsafe { &T(alloc_noscan_raw(uint(c) * uint(sizeof(T)))) }
		len:  0
		cap:  c
	}
}

// ensure_cap ensures capacity for at least `min_cap` elements, growing via C.realloc.
@[inline]
pub fn (mut b UnmanagedBuf[T]) ensure_cap(min_cap int) {
	if _likely_(min_cap <= b.cap && b.data != unsafe { nil }) {
		return
	}
	if b.data == unsafe { nil } {
		c := if min_cap < 16 { 16 } else { min_cap }
		b.data = unsafe { &T(alloc_noscan_raw(uint(c) * uint(sizeof(T)))) }
		b.cap = c
		return
	}
	mut new_cap := b.cap * 2
	if new_cap < min_cap {
		new_cap = min_cap
	}
	next := unsafe { C.realloc(b.data, uint(new_cap) * uint(sizeof(T))) }
	if _unlikely_(next == unsafe { nil }) {
		panic('UnmanagedBuf: out of memory')
	}
	b.data = unsafe { &T(next) }
	b.cap = new_cap
}

// push appends `item` to the end of the buffer.
@[inline]
pub fn (mut b UnmanagedBuf[T]) push(item T) {
	b.ensure_cap(b.len + 1)
	unsafe {
		b.data[b.len] = item
	}
	b.len++
}

// get returns the element at `idx`.
@[inline]
pub fn (b &UnmanagedBuf[T]) get(idx int) T {
	return unsafe { b.data[idx] }
}

// get_ptr returns a pointer to the element at `idx`.
@[inline]
pub fn (b &UnmanagedBuf[T]) get_ptr(idx int) &T {
	return unsafe { &b.data[idx] }
}

// set updates the element at `idx`.
@[inline]
pub fn (mut b UnmanagedBuf[T]) set(idx int, item T) {
	unsafe {
		b.data[idx] = item
	}
}

// clear resets length to 0 while keeping allocated capacity.
@[inline; noalloc]
pub fn (mut b UnmanagedBuf[T]) clear() {
	b.len = 0
}

// as_slice returns a zero-copy slice view backed by the unmanaged buffer.
@[inline]
pub fn (b &UnmanagedBuf[T]) as_slice() []T {
	if b.len == 0 || b.data == unsafe { nil } {
		return []T{}
	}
	return unsafe {
		array{
			data:         b.data
			len:          b.len
			cap:          b.cap
			element_size: int(sizeof(T))
			flags:        .is_slice | .noscan_data
		}
	}
}

// shrink_to_fit releases unused tail capacity from the C-heap buffer.
pub fn (mut b UnmanagedBuf[T]) shrink_to_fit() {
	if b.data == unsafe { nil } || b.cap <= 16 {
		return
	}
	keep := if b.len < 16 { 16 } else { b.len }
	if b.cap <= keep {
		return
	}
	next := unsafe { C.realloc(b.data, uint(keep) * uint(sizeof(T))) }
	if next != unsafe { nil } {
		b.data = unsafe { &T(next) }
		b.cap = keep
	}
}

// free releases the underlying C-heap allocation.
pub fn (mut b UnmanagedBuf[T]) free() {
	free_noscan(b.data)
	b.data = unsafe { nil }
	b.len = 0
	b.cap = 0
}

// ============================================================================
// NoscanSlab[T]: Unmanaged C-heap 32-bit handle slab (index 0 = nil)
// ============================================================================

@[nocopy]
pub struct NoscanSlab[T] {
pub mut:
	data &T = unsafe { nil }
	len  int
	cap  int
}

// new_noscan_slab allocates a NoscanSlab with index 0 reserved as nil.
@[must_use]
pub fn new_noscan_slab[T](initial_cap int) NoscanSlab[T] {
	cap := if initial_cap < 16 { 16 } else { initial_cap }
	ptr := unsafe { &T(alloc_noscan_raw(uint(cap) * uint(sizeof(T)))) }
	unsafe {
		C.memset(ptr, 0, uint(sizeof(T)))
	}
	return NoscanSlab[T]{
		data: ptr
		len:  1 // index 0 reserved as nil
		cap:  cap
	}
}

@[inline]
fn (mut s NoscanSlab[T]) ensure_cap(min_cap int) {
	if s.data == unsafe { nil } {
		cap := if min_cap < 16 { 16 } else { min_cap }
		ptr := unsafe { &T(alloc_noscan_raw(uint(cap) * uint(sizeof(T)))) }
		unsafe {
			C.memset(ptr, 0, uint(sizeof(T)))
		}
		s.data = ptr
		s.len = 1
		s.cap = cap
		return
	}
	if _likely_(min_cap <= s.cap) {
		return
	}
	mut new_cap := s.cap * 2
	for new_cap < min_cap {
		new_cap *= 2
	}
	next := unsafe { C.realloc(s.data, uint(new_cap) * uint(sizeof(T))) }
	if _unlikely_(next == unsafe { nil }) {
		panic('NoscanSlab: out of memory')
	}
	s.data = unsafe { &T(next) }
	s.cap = new_cap
}

// push appends `item` and returns its 1-based slab handle.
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

// alloc_zero reserves a zeroed slot and returns its 1-based slab handle.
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

// get returns a copy of the item at `id`.
@[inline]
pub fn (s &NoscanSlab[T]) get(id u32) T {
	return unsafe { s.data[id] }
}

// get_ptr returns a pointer to the item at `id`.
@[inline]
pub fn (s &NoscanSlab[T]) get_ptr(id u32) &T {
	return unsafe { &s.data[id] }
}

// set overwrites the item at `id`.
@[inline]
pub fn (mut s NoscanSlab[T]) set(id u32, item T) {
	unsafe {
		s.data[id] = item
	}
}

// active_count returns the number of allocated items excluding slot 0.
@[inline; noalloc]
pub fn (s &NoscanSlab[T]) active_count() int {
	return if s.len > 0 { s.len - 1 } else { 0 }
}

// reset clears all items while preserving the backing allocation.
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

// shrink_to_fit releases unused tail capacity from the C-heap slab.
pub fn (mut s NoscanSlab[T]) shrink_to_fit() {
	if s.data == unsafe { nil } || s.cap <= 16 {
		return
	}
	keep := if s.len < 16 { 16 } else { s.len }
	if s.cap <= keep {
		return
	}
	next := unsafe { C.realloc(s.data, uint(keep) * uint(sizeof(T))) }
	if next != unsafe { nil } {
		s.data = unsafe { &T(next) }
		s.cap = keep
	}
}

// free releases the underlying C-heap slab memory.
pub fn (mut s NoscanSlab[T]) free() {
	free_noscan(s.data)
	s.data = unsafe { nil }
	s.len = 0
	s.cap = 0
}

// ============================================================================
// BumpArena: Flat contiguous unmanaged C-heap byte arena
// ============================================================================

@[nocopy]
pub struct BumpArena {
pub mut:
	data      []u8
	used      u64
	unmanaged bool = true
}

// new_bump_arena allocates a contiguous C-heap BumpArena.
@[must_use]
pub fn new_bump_arena(initial_cap u64) BumpArena {
	cap := if initial_cap < 4096 { u64(4096) } else { initial_cap }
	return BumpArena{
		data:      make_unmanaged_array_raw[u8](int(cap), int(cap))
		used:      0
		unmanaged: true
	}
}

@[noinline]
fn (mut a BumpArena) grow_bytes_cold(end u64) {
	mut new_cap := if a.data.len == 0 { u64(4096) } else { u64(a.data.len) * 2 }
	if new_cap < end {
		new_cap = end + (end >> 1)
	}
	if a.unmanaged {
		grow_unmanaged_array_raw(mut a.data, int(new_cap))
		unsafe {
			a.data.len = a.data.cap
		}
	} else {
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
}

// alloc_bytes reserves `n` bytes aligned to `align` and returns the byte offset.
@[inline]
pub fn (mut a BumpArena) alloc_bytes(n u64, align u64) u32 {
	eff_align := if align == 0 { u64(1) } else { align }
	mask := eff_align - 1
	aligned := (a.used + mask) & ~mask
	end := aligned + n
	if _unlikely_(end > u64(a.data.len)) {
		a.grow_bytes_cold(end)
	}
	a.used = end
	return u32(aligned)
}

// alloc_zeroed reserves `n` zero-initialized bytes aligned to `align`.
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

// alloc_u32_slice allocates `count` 4-byte-aligned u32 words and returns word index.
@[inline]
pub fn (mut a BumpArena) alloc_u32_slice(count int) u32 {
	return a.alloc_bytes(u64(count) * 4, 4) >> 2
}

// push_bytes copies `src` into the arena and returns its byte offset.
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

// push_string copies `s` into the arena and returns `(offset, len)`.
@[direct_array_access]
pub fn (mut a BumpArena) push_string(s string) (u32, u32) {
	if s == '' {
		return 0, 0
	}
	off := a.alloc_bytes(u64(s.len), 1)
	unsafe {
		C.memcpy(&a.data[off], s.str, s.len)
	}
	return off, u32(s.len)
}

// ptr_at returns a raw byte pointer at `offset`.
@[direct_array_access; inline; noalloc]
pub fn (a &BumpArena) ptr_at(offset u32) &u8 {
	return unsafe { &u8(a.data.data) + offset }
}

// copy_bytes copies `len` bytes starting at `offset` into a newly allocated slice.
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

// slice returns a copy of `len` bytes starting at `offset`.
@[direct_array_access; inline]
pub fn (a &BumpArena) slice(offset u32, len u32) []u8 {
	return a.copy_bytes(offset, len)
}

// get_u32 reads a u32 word at `word_idx`.
@[direct_array_access; inline]
pub fn (a &BumpArena) get_u32(word_idx u32) u32 {
	byte_off := int(word_idx << 2)
	mut v := u32(0)
	unsafe {
		C.memcpy(&v, &a.data[byte_off], 4)
	}
	return v
}

// set_u32 writes `val` at `word_idx`.
@[direct_array_access; inline]
pub fn (mut a BumpArena) set_u32(word_idx u32, val u32) {
	byte_off := int(word_idx << 2)
	unsafe {
		C.memcpy(&a.data[byte_off], &val, 4)
	}
}

// used_bytes returns total bytes currently allocated from the arena.
@[inline; noalloc]
pub fn (a &BumpArena) used_bytes() u64 {
	return a.used
}

// reset rewinds the arena cursor without freeing the backing allocation.
@[inline; noalloc]
pub fn (mut a BumpArena) reset() {
	a.used = 0
}

// shrink_to_fit trims unused tail capacity of the BumpArena when unmanaged.
pub fn (mut a BumpArena) shrink_to_fit() {
	if !a.unmanaged || a.data.data == unsafe { nil } {
		return
	}
	keep := if a.used < 4096 { 4096 } else { int(a.used) }
	if a.data.cap <= keep {
		return
	}
	next := unsafe { C.realloc(a.data.data, uint(keep)) }
	if next != unsafe { nil } {
		unsafe {
			a.data.data = next
			a.data.cap = keep
			a.data.len = keep
		}
	}
}

// free releases the arena's backing buffer.
pub fn (mut a BumpArena) free() {
	if a.unmanaged {
		free_unmanaged_array(mut a.data)
	} else {
		unsafe {
			a.data.free()
		}
	}
	a.used = 0
}

// ============================================================================
// SlabPool[T]: Flat value slab indexed by 32-bit handles (index 0 = nil)
// ============================================================================

pub struct SlabPool[T] {
pub mut:
	items []T
}

// new_slab_pool initializes a SlabPool with index 0 reserved as nil.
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

// push appends `item` and returns its 1-based handle.
@[inline]
pub fn (mut p SlabPool[T]) push(item T) u32 {
	p.ensure_one()
	idx := u32(p.items.len)
	p.items << item
	return idx
}

// alloc_zero reserves a zeroed slot and returns its 1-based handle.
@[inline]
pub fn (mut p SlabPool[T]) alloc_zero() u32 {
	p.ensure_one()
	idx := u32(p.items.len)
	p.items << T{}
	return idx
}

// get returns the item at `id`.
@[direct_array_access; inline]
pub fn (p &SlabPool[T]) get(id u32) T {
	return p.items[id]
}

// get_ptr returns a pointer to the item at `id`.
@[direct_array_access; inline]
pub fn (p &SlabPool[T]) get_ptr(id u32) &T {
	return &p.items[id]
}

// set overwrites the item at `id`.
@[direct_array_access; inline]
pub fn (mut p SlabPool[T]) set(id u32, item T) {
	p.items[id] = item
}

// len returns the total slab length including index 0.
@[inline; noalloc]
pub fn (p &SlabPool[T]) len() int {
	return p.items.len
}

// active_count returns the number of active items excluding index 0.
@[inline; noalloc]
pub fn (p &SlabPool[T]) active_count() int {
	return if p.items.len > 0 { p.items.len - 1 } else { 0 }
}

// reset clears active items while keeping capacity and slot 0.
pub fn (mut p SlabPool[T]) reset() {
	if p.items.len > 1 {
		p.items.trim(1)
	} else if p.items.len == 0 {
		p.items << T{}
	}
	p.items[0] = T{}
}

// free releases the slab slice.
pub fn (mut p SlabPool[T]) free() {
	unsafe {
		p.items.free()
	}
}

// ============================================================================
// NodeSlabPool: Unmanaged C-heap flat AST node header + u32 slot arena
// Word offsets [0..6) are the zeroed NIL node so NodeId(0) reads zeros safely.
// ============================================================================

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

pub struct NodeSlabPool {
pub mut:
	words     []u32
	count     u32
	unmanaged bool
}

@[inline]
fn make_raw_node_words(cap int) []u32 {
	c := if cap < 64 { 64 } else { cap }
	ptr := unsafe { &u32(alloc_noscan_raw(uint(c + 8) * 4)) }
	unsafe {
		ptr[0] = 0
		ptr[1] = 0
		ptr[2] = 0
		ptr[3] = 0
		ptr[4] = 0
		ptr[5] = 0
	}
	return unsafe {
		array{
			data:         ptr
			len:          node_header_words
			cap:          c
			element_size: 4
			flags:        .noscan_data
		}
	}
}

@[noinline]
fn zero_node_slots_cold(wp &u32, slot_count int) {
	if slot_count > 0 {
		unsafe {
			C.memset(&wp[6], 0, uint(slot_count) * 4)
		}
	}
}

@[inline]
fn zero_node_slots_inline(wp &u32, slot_count int) {
	unsafe {
		if slot_count <= 0 {
			return
		}
		if _likely_(slot_count <= 4) {
			wp[6] = 0
			if slot_count >= 2 {
				wp[7] = 0
			}
			if slot_count >= 3 {
				wp[8] = 0
			}
			if slot_count == 4 {
				wp[9] = 0
			}
			return
		}
		if slot_count <= 8 {
			wp[6] = 0
			wp[7] = 0
			wp[8] = 0
			wp[9] = 0
			wp[10] = 0
			if slot_count >= 6 {
				wp[11] = 0
			}
			if slot_count >= 7 {
				wp[12] = 0
			}
			if slot_count == 8 {
				wp[13] = 0
			}
			return
		}
		zero_node_slots_cold(wp, slot_count)
	}
}

// new_node_slab_pool allocates an unmanaged C-heap NodeSlabPool.
@[must_use]
pub fn new_node_slab_pool(initial_words int) NodeSlabPool {
	cap := if initial_words < 64 { 64 } else { initial_words }
	words := make_raw_node_words(cap)
	return NodeSlabPool{
		words:     words
		count:     0
		unmanaged: true
	}
}

// init_node_slab_pool_into initializes an unmanaged C-heap NodeSlabPool directly into `p`.
@[inline]
pub fn init_node_slab_pool_into(mut p NodeSlabPool, initial_words int) {
	cap := if initial_words < 64 { 64 } else { initial_words }
	alloc_bytes := uint(cap + 8) * 4
	ptr := unsafe { &u32(alloc_noscan_raw(alloc_bytes)) }
	if _unlikely_(u64(alloc_bytes) >= populate_write_min_bytes) {
		madvise_populate_write(voidptr(ptr), u64(alloc_bytes))
	}
	unsafe {
		q := &u64(ptr)
		q[0] = 0
		q[1] = 0
		q[2] = 0
		mut a := &array(&p.words)
		a.data = ptr
		a.offset = 0
		a.len = node_header_words
		a.cap = cap
		a.element_size = 4
		a.flags = .noscan_data
	}
	p.count = 0
	p.unmanaged = true
}

@[direct_array_access; noinline]
fn (mut p NodeSlabPool) alloc_node_slow(kind u16, class u8, bits u8, flags u32, parent NodeId, pos i32, end i32, node_id u32, slot_count int) NodeId {
	total := node_header_words + slot_count
	if p.words.data == unsafe { nil } {
		p.words = make_raw_node_words(if total + node_header_words > 256 {
			total + node_header_words
		} else {
			256
		})
		p.unmanaged = true
	}
	old_len := p.words.len
	need := old_len + total
	if p.unmanaged {
		if need > p.words.cap {
			mut new_cap := if p.words.cap < 128 { 256 } else { p.words.cap * 2 }
			min_need := if p.words.cap >= 256 { need + 256 } else { need + 128 }
			if new_cap < min_need {
				new_cap = min_need
			}
			next := unsafe { C.realloc(p.words.data, uint(new_cap + 8) * 4) }
			if _unlikely_(next == unsafe { nil }) {
				panic('NodeSlabPool: out of memory')
			}
			unsafe {
				p.words.data = next
				p.words.cap = new_cap
			}
		}
		unsafe {
			p.words.len = need
		}
	} else {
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
	}
	wp := unsafe { &u32(p.words.data) + old_len }
	w0 := u32(kind) | (u32(class) << 16) | (u32(bits) << 24)
	unsafe {
		wp[0] = w0
		wp[1] = flags
		wp[2] = u32(parent)
		wp[3] = u32(pos)
		wp[4] = u32(end)
		wp[5] = node_id
	}
	zero_node_slots_inline(wp, slot_count)
	p.count++
	return NodeId(old_len)
}

// alloc_node_fields reserves a header and zeroed `slot_count` words without copying a NodeHeader struct.
@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) alloc_node_fields(kind u16, class u8, bits u8, flags u32, parent NodeId, pos i32, end i32, node_id u32, slot_count int) NodeId {
	old_len := p.words.len
	total := node_header_words + slot_count
	need := old_len + total
	if _unlikely_(!p.unmanaged || p.words.data == unsafe { nil } || need > p.words.cap) {
		return p.alloc_node_slow(kind, class, bits, flags, parent, pos, end, node_id, slot_count)
	}
	unsafe {
		p.words.len = need
	}
	wp := unsafe { &u32(p.words.data) + old_len }
	w0 := u32(kind) | (u32(class) << 16) | (u32(bits) << 24)
	unsafe {
		wp[0] = w0
		wp[1] = flags
		wp[2] = u32(parent)
		wp[3] = u32(pos)
		wp[4] = u32(end)
		wp[5] = node_id
	}
	zero_node_slots_inline(wp, slot_count)
	p.count++
	return NodeId(old_len)
}

// alloc_node_packed reserves a header (parent = 0, pre-packed w0 and pos|end) and zeroed `slot_count` words
// using 6 register arguments (zero stack spills).
@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) alloc_node_packed(w0 u32, flags u32, pos_end u64, node_id u32, slot_count int) NodeId {
	old_len := p.words.len
	total := node_header_words + slot_count
	need := old_len + total
	if _unlikely_(!p.unmanaged || p.words.data == unsafe { nil } || need > p.words.cap) {
		return p.alloc_node_slow(u16(w0 & 0xffff), u8((w0 >> 16) & 0xff), u8((w0 >> 24) & 0xff),
			flags, nil_node_id, i32(u32(pos_end)), i32(u32(pos_end >> 32)), node_id,
			slot_count)
	}
	unsafe {
		p.words.len = need
	}
	wp := unsafe { &u32(p.words.data) + old_len }
	unsafe {
		wp[0] = w0
		wp[1] = flags
		wp[2] = 0
		wp[3] = u32(pos_end)
		wp[4] = u32(pos_end >> 32)
		wp[5] = node_id
	}
	zero_node_slots_inline(wp, slot_count)
	p.count++
	return NodeId(old_len)
}

// alloc_node_1slot reserves a 6-word header + 1 slot initialized directly to `slot0`.
@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) alloc_node_1slot(kind u16, class u8, bits u8, flags u32, parent NodeId, pos i32, end i32, node_id u32, slot0 u32) NodeId {
	old_len := p.words.len
	need := old_len + node_header_words + 1
	if _unlikely_(!p.unmanaged || p.words.data == unsafe { nil } || need > p.words.cap) {
		nid := p.alloc_node_slow(kind, class, bits, flags, parent, pos, end, node_id, 1)
		p.set_slot(nid, 0, slot0)
		return nid
	}
	unsafe {
		p.words.len = need
	}
	wp := unsafe { &u32(p.words.data) + old_len }
	w0 := u32(kind) | (u32(class) << 16) | (u32(bits) << 24)
	unsafe {
		wp[0] = w0
		wp[1] = flags
		wp[2] = u32(parent)
		wp[3] = u32(pos)
		wp[4] = u32(end)
		wp[5] = node_id
		wp[6] = slot0
	}
	p.count++
	return NodeId(old_len)
}

// alloc_node reserves a header and zeroed `slot_count` words and returns its NodeId.
@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) alloc_node(h NodeHeader, slot_count int) NodeId {
	return p.alloc_node_fields(h.kind, h.class, h.bits, h.flags, h.parent, h.pos, h.end, h.id,
		slot_count)
}

// get_header reads the NodeHeader stored at `id`.
@[direct_array_access; inline]
pub fn (p &NodeSlabPool) get_header(id NodeId) NodeHeader {
	w0 := p.words[id]
	return NodeHeader{
		kind:   u16(w0 & 0xffff)
		class:  u8((w0 >> 16) & 0xff)
		bits:   u8((w0 >> 24) & 0xff)
		flags:  p.words[id + 1]
		parent: NodeId(p.words[id + 2])
		pos:    i32(p.words[id + 3])
		end:    i32(p.words[id + 4])
		id:     p.words[id + 5]
	}
}

// set_header writes `h` into the NodeHeader words at `id`.
@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) set_header(id NodeId, h NodeHeader) {
	p.words[id] = u32(h.kind) | (u32(h.class) << 16) | (u32(h.bits) << 24)
	p.words[id + 1] = h.flags
	p.words[id + 2] = u32(h.parent)
	p.words[id + 3] = u32(h.pos)
	p.words[id + 4] = u32(h.end)
	p.words[id + 5] = h.id
}

// get_slot reads u32 slot `slot_idx` of node `id`.
@[direct_array_access; inline]
pub fn (p &NodeSlabPool) get_slot(id NodeId, slot_idx int) u32 {
	return p.words[int(id) + node_header_words + slot_idx]
}

// set_slot writes `val` to u32 slot `slot_idx` of node `id`.
@[direct_array_access; inline]
pub fn (mut p NodeSlabPool) set_slot(id NodeId, slot_idx int, val u32) {
	p.words[int(id) + node_header_words + slot_idx] = val
}

// kind returns the SyntaxKind u16 of node `id`.
@[direct_array_access; inline; noalloc]
pub fn (p &NodeSlabPool) kind(id NodeId) u16 {
	return u16(p.words[id] & 0xffff)
}

// flags returns the NodeFlags word of node `id`.
@[direct_array_access; inline; noalloc]
pub fn (p &NodeSlabPool) flags(id NodeId) u32 {
	return p.words[id + 1]
}

// set_flags updates the NodeFlags word of node `id`.
@[direct_array_access; inline; noalloc]
pub fn (mut p NodeSlabPool) set_flags(id NodeId, flags u32) {
	p.words[id + 1] = flags
}

// parent returns the parent NodeId of node `id`.
@[direct_array_access; inline; noalloc]
pub fn (p &NodeSlabPool) parent(id NodeId) NodeId {
	return NodeId(p.words[id + 2])
}

// set_parent sets the parent NodeId of node `id`.
@[direct_array_access; inline; noalloc]
pub fn (mut p NodeSlabPool) set_parent(id NodeId, parent NodeId) {
	p.words[id + 2] = u32(parent)
}

// reset clears all nodes except the nil header while preserving capacity.
@[noalloc]
pub fn (mut p NodeSlabPool) reset() {
	if p.words.data != unsafe { nil } && p.words.cap >= node_header_words {
		unsafe {
			p.words.len = node_header_words
		}
		for i in 0 .. node_header_words {
			unsafe {
				p.words[i] = 0
			}
		}
	}
	p.count = 0
}

// shrink_to_fit releases unused tail words from an unmanaged NodeSlabPool.
pub fn (mut p NodeSlabPool) shrink_to_fit() {
	if !p.unmanaged || p.words.data == unsafe { nil } {
		return
	}
	keep := if p.words.len < 256 { 256 } else { p.words.len }
	if p.words.cap <= keep {
		return
	}
	next := unsafe { C.realloc(p.words.data, uint(keep + 8) * 4) }
	if next != unsafe { nil } {
		unsafe {
			p.words.data = next
			p.words.cap = keep
		}
	}
}

// free releases the node pool backing buffer.
pub fn (mut p NodeSlabPool) free() {
	if p.unmanaged {
		free_unmanaged_array(mut p.words)
		p.unmanaged = false
	} else {
		unsafe {
			p.words.free()
		}
	}
	p.count = 0
}

// ============================================================================
// 2 MiB-Aligned Virtual Reservations & THP Helpers
// ============================================================================

// mmap_reserve_aligned2m reserves `reserve_bytes` (rounded up to 2 MiB) of
// PROT_NONE virtual address space guaranteed to start on a 2 MiB boundary,
// trimming any unaligned head/tail guard pages immediately.
pub fn mmap_reserve_aligned2m(reserve_bytes_in u64) (voidptr, u64) {
	if reserve_bytes_in == 0 {
		return unsafe { nil }, u64(0)
	}
	reserve_bytes := ((reserve_bytes_in + thp_page_bytes - 1) / thp_page_bytes) * thp_page_bytes
	$if (linux || macos) && !freestanding && !syscalls {
		mmap_flags := $if linux {
			C.MAP_PRIVATE | C.MAP_ANONYMOUS | C.MAP_NORESERVE
		} $else {
			C.MAP_PRIVATE | C.MAP_ANONYMOUS
		}
		raw_len := reserve_bytes + thp_page_bytes
		raw := unsafe { C.mmap(nil, uint(raw_len), C.PROT_NONE, mmap_flags, -1, 0) }
		if isnil(raw) || raw == voidptr(C.MAP_FAILED) {
			return unsafe { nil }, u64(0)
		}
		raw_addr := u64(raw)
		aligned_addr := (raw_addr + thp_page_bytes - 1) & ~(thp_page_bytes - 1)
		prefix := aligned_addr - raw_addr
		suffix := thp_page_bytes - prefix
		if prefix > 0 {
			unsafe {
				_ = C.munmap(raw, uint(prefix))
			}
		}
		if suffix > 0 {
			unsafe {
				_ = C.munmap(voidptr(aligned_addr + reserve_bytes), uint(suffix))
			}
		}
		return voidptr(aligned_addr), reserve_bytes
	} $else {
		return unsafe { nil }, u64(0)
	}
}

// madvise_hugepage_aligned2m issues MADV_HUGEPAGE strictly on the largest
// 2 MiB-aligned subrange inside `[addr, addr + len)` when at least 2 MiB wide.
// Sub-2 MiB ranges are ignored so small commits never trigger kernel compaction stalls.
pub fn madvise_hugepage_aligned2m(addr voidptr, len u64) bool {
	if isnil(addr) || len < thp_page_bytes {
		return false
	}
	$if linux && !freestanding && !syscalls {
		a := u64(addr)
		start := (a + thp_page_bytes - 1) & ~(thp_page_bytes - 1)
		end := (a + len) & ~(thp_page_bytes - 1)
		if end <= start || (end - start) < thp_page_bytes {
			return false
		}
		return unsafe { C.madvise(voidptr(start), uint(end - start), C.MADV_HUGEPAGE) == 0 }
	} $else {
		return false
	}
}

// madvise_populate_write prefaults writable pages strictly inside `[addr, addr + len)`
// via Linux MADV_POPULATE_WRITE (23) when `len >= 256 KiB` to batch page-table walks.
@[inline]
pub fn madvise_populate_write(addr voidptr, len u64) bool {
	if isnil(addr) || len < populate_write_min_bytes {
		return false
	}
	$if linux && !freestanding && !syscalls {
		a := u64(addr)
		start := (a + u64(4095)) & ~u64(4095)
		end := (a + len) & ~u64(4095)
		if end <= start {
			return false
		}
		return unsafe { C.madvise(voidptr(start), uint(end - start), madv_populate_write) == 0 }
	} $else {
		return false
	}
}

// ============================================================================
// ScratchArena: Fast Non-GC Linked-Chunk Bump Arena With O(chunks) Reset
// ============================================================================

struct ScratchChunk {
mut:
	next &ScratchChunk = unsafe { nil }
	cap  u64
	used u64
}

const scratch_chunk_hdr_bytes = u64((sizeof(ScratchChunk) + 15) & ~u64(15))

pub struct ScratchMark {
	chunk      &ScratchChunk = unsafe { nil }
	chunk_used u64
	total_used u64
}

@[inline; noalloc]
pub fn (m ScratchMark) used_bytes() u64 {
	return m.total_used
}

pub struct ScratchArena {
mut:
	head        &ScratchChunk = unsafe { nil }
	cur         &ScratchChunk = unsafe { nil }
	chunk_bytes u64
	total_used  u64
}

pub fn new_scratch_arena(initial_bytes u64) ScratchArena {
	chunk_bytes := if initial_bytes < 4096 { u64(4096) } else { initial_bytes }
	mut a := ScratchArena{
		chunk_bytes: chunk_bytes
	}
	if initial_bytes > 0 {
		ch := alloc_scratch_chunk(chunk_bytes)
		a.head = ch
		a.cur = ch
	}
	return a
}

fn alloc_scratch_chunk(payload_cap u64) &ScratchChunk {
	eff_cap := if payload_cap < 4096 { u64(4096) } else { payload_cap }
	total := scratch_chunk_hdr_bytes + eff_cap
	raw := alloc_noscan_raw(uint(total))
	mut ch := unsafe { &ScratchChunk(raw) }
	ch.next = unsafe { nil }
	ch.cap = eff_cap
	ch.used = 0
	return ch
}

@[inline]
fn scratch_chunk_data(ch &ScratchChunk) &u8 {
	return unsafe { &u8(ch) + int(scratch_chunk_hdr_bytes) }
}

@[noinline]
fn (mut a ScratchArena) alloc_raw_slow(bytes u64, eff_align u64) voidptr {
	mask := eff_align - 1
	// Advance across pre-retained chunks after reset() before allocating a new chunk.
	mut ch := a.cur
	for !isnil(ch) && !isnil(ch.next) {
		ch = ch.next
		aligned := (ch.used + mask) & ~mask
		if aligned + bytes <= ch.cap {
			a.cur = ch
			ch.used = aligned + bytes
			a.total_used += bytes
			return unsafe { voidptr(scratch_chunk_data(ch) + int(aligned)) }
		}
	}
	mut next_cap := if a.chunk_bytes > 0 { a.chunk_bytes } else { u64(4096) }
	if !isnil(a.cur) && a.cur.cap * 2 > next_cap {
		next_cap = a.cur.cap * 2
		if next_cap > u64(4 * 1024 * 1024) {
			next_cap = u64(4 * 1024 * 1024)
		}
	}
	need := bytes + eff_align
	if need > next_cap {
		next_cap = need
	}
	mut new_ch := alloc_scratch_chunk(next_cap)
	if isnil(a.head) {
		a.head = new_ch
		a.cur = new_ch
	} else {
		mut tail := if !isnil(ch) { ch } else { a.cur }
		for !isnil(tail.next) {
			tail = tail.next
		}
		tail.next = new_ch
		a.cur = new_ch
	}
	new_ch.used = bytes
	a.total_used += bytes
	return voidptr(scratch_chunk_data(new_ch))
}

@[inline]
pub fn (mut a ScratchArena) alloc_raw(bytes u64, align u64) voidptr {
	eff_bytes := if bytes == 0 { u64(1) } else { bytes }
	mut eff_align := if align == 0 { u64(8) } else { align }
	if (eff_align & (eff_align - 1)) != 0 {
		eff_align = 8
	}
	if eff_align > 16 {
		eff_align = 16
	}
	mut ch := a.cur
	if _likely_(!isnil(ch)) {
		mask := eff_align - 1
		aligned := (ch.used + mask) & ~mask
		if _likely_(aligned + eff_bytes <= ch.cap) {
			ch.used = aligned + eff_bytes
			a.total_used += eff_bytes
			return unsafe { voidptr(scratch_chunk_data(ch) + int(aligned)) }
		}
	}
	return a.alloc_raw_slow(eff_bytes, eff_align)
}

@[inline]
pub fn (mut a ScratchArena) alloc_zeroed(bytes u64, align u64) voidptr {
	ptr := a.alloc_raw(bytes, align)
	if bytes > 0 {
		unsafe {
			C.memset(ptr, 0, uint(bytes))
		}
	}
	return ptr
}

@[inline; noalloc]
pub fn (a &ScratchArena) mark() ScratchMark {
	if isnil(a.cur) {
		return ScratchMark{
			total_used: a.total_used
		}
	}
	return ScratchMark{
		chunk:      a.cur
		chunk_used: a.cur.used
		total_used: a.total_used
	}
}

@[inline]
pub fn (mut a ScratchArena) rewind(m ScratchMark) {
	if _unlikely_(isnil(a.head)) {
		return
	}
	if _likely_(!isnil(m.chunk) && m.chunk == a.cur) {
		if _likely_(m.total_used <= a.total_used && m.chunk_used <= m.chunk.cap) {
			unsafe {
				mut mc := &ScratchChunk(m.chunk)
				mc.used = m.chunk_used
			}
			a.total_used = m.total_used
		}
		return
	}
	if isnil(m.chunk) {
		if m.total_used == 0 {
			a.reset()
		}
		return
	}
	if m.total_used > a.total_used || m.chunk_used > m.chunk.cap {
		return
	}
	mut ch := m.chunk.next
	for !isnil(ch) {
		ch.used = 0
		ch = ch.next
	}
	unsafe {
		mut mc := &ScratchChunk(m.chunk)
		mc.used = m.chunk_used
		a.cur = mc
	}
	a.total_used = m.total_used
}

pub fn (mut a ScratchArena) reset() {
	mut ch := a.head
	for !isnil(ch) {
		ch.used = 0
		ch = ch.next
	}
	a.cur = a.head
	a.total_used = 0
}

@[noalloc]
pub fn (a &ScratchArena) used_bytes() u64 {
	return a.total_used
}

@[noalloc]
pub fn (a &ScratchArena) capacity_bytes() u64 {
	mut total := u64(0)
	mut ch := a.head
	for !isnil(ch) {
		total += ch.cap
		ch = ch.next
	}
	return total
}

pub fn (mut a ScratchArena) free() {
	mut ch := a.head
	for !isnil(ch) {
		nxt := ch.next
		free_noscan(voidptr(ch))
		ch = nxt
	}
	a.head = unsafe { nil }
	a.cur = unsafe { nil }
	a.total_used = 0
}
