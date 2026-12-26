module mem

import sync.stdatomic

// Dense 32-bit handle types (0 = nil).
// Spec §7.2: NodeListId(1) = empty list; AtomId(0) = "".
pub type NodeId = u32
pub type NodeListId = u32
pub type SymbolId = u32
pub type TypeId = u32
pub type SignatureId = u32
pub type FlowId = u32
pub type AtomId = u32
pub type FileId = u32

pub const nil_id = u32(0)
pub const nil_node_id = NodeId(0)
pub const nil_node_list_id = NodeListId(0)
pub const empty_node_list_id = NodeListId(1)
pub const nil_symbol_id = SymbolId(0)
pub const nil_type_id = TypeId(0)
pub const nil_signature_id = SignatureId(0)
pub const nil_flow_id = FlowId(0)
pub const empty_atom_id = AtomId(0)
pub const nil_file_id = FileId(0)

// is_nil_node returns true if id is the nil node handle.
@[inline; noalloc]
pub fn is_nil_node(id NodeId) bool {
	return id == nil_node_id
}

// is_empty_node_list returns true if id represents the empty or nil node list.
@[inline; noalloc]
pub fn is_empty_node_list(id NodeListId) bool {
	return id <= empty_node_list_id
}

// is_empty_atom returns true if id is the empty string atom.
@[inline; noalloc]
pub fn is_empty_atom(id AtomId) bool {
	return id == empty_atom_id
}

// IdAllocator issues sequential 32-bit IDs starting from 1 (0 reserved for nil).
pub struct IdAllocator {
pub mut:
	next u32 = 1
}

// new_id_allocator initializes an IdAllocator starting at `start` (minimum 1).
pub fn new_id_allocator(start u32) IdAllocator {
	return IdAllocator{
		next: if start == 0 { u32(1) } else { start }
	}
}

// alloc returns the next unique 32-bit ID.
@[inline; noalloc]
pub fn (mut a IdAllocator) alloc() u32 {
	id := a.next
	a.next++
	return id
}

// count returns the number of allocated IDs.
@[inline; noalloc]
pub fn (a &IdAllocator) count() u32 {
	return a.next - 1
}

// reset resets the allocator counter back to 1.
@[inline; noalloc]
pub fn (mut a IdAllocator) reset() {
	a.next = 1
}

// AtomicIdAllocator issues unique 32-bit IDs across worker threads via stdatomic.
pub struct AtomicIdAllocator {
pub mut:
	next u64 = 1
}

// new_atomic_id_allocator allocates a thread-safe AtomicIdAllocator starting at `start`.
pub fn new_atomic_id_allocator(start u32) &AtomicIdAllocator {
	return &AtomicIdAllocator{
		next: if start == 0 { u64(1) } else { u64(start) }
	}
}

// alloc atomically reserves and returns the next unique 32-bit ID.
@[inline]
pub fn (mut a AtomicIdAllocator) alloc() u32 {
	return u32(stdatomic.add_u64(&a.next, 1) - 1)
}

// count returns the total number of allocated IDs.
@[inline; noalloc]
pub fn (a &AtomicIdAllocator) count() u32 {
	cur := stdatomic.load_u64(&a.next)
	return if cur > 0 { u32(cur - 1) } else { u32(0) }
}
