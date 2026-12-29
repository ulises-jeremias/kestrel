module binder

import ast
import diag
import mem
import module as mod

// ============================================================================
// ContainerFlags (matching TS7 internal/binder/binder.go)
// ============================================================================

pub type ContainerFlags = u32

pub const container_none = ContainerFlags(0)
pub const container_is_container = ContainerFlags(1) << 0
pub const container_is_block_scoped_container = ContainerFlags(1) << 1
pub const container_is_control_flow_container = ContainerFlags(1) << 2
pub const container_is_function_like = ContainerFlags(1) << 3
pub const container_is_function_expression = ContainerFlags(1) << 4
pub const container_has_locals = ContainerFlags(1) << 5
pub const container_is_interface = ContainerFlags(1) << 6
pub const container_is_object_literal_or_class_expr_method_or_accessor = ContainerFlags(1) << 7
pub const container_is_this_container = ContainerFlags(1) << 8
pub const container_propagates_this_keyword = ContainerFlags(1) << 9

// ============================================================================
// BoundFile Metadata Structs
// ============================================================================

pub struct PatternAmbientModule {
pub:
	pattern mod.Pattern
	symbol  mem.SymbolId
}

pub struct AmbientModuleInfo {
pub:
	name   string
	node   mem.NodeId
	symbol mem.SymbolId
}

pub struct JSDocThrowsInfo {
pub:
	host_node mem.NodeId
	tag_node  mem.NodeId
	type_node mem.NodeId
}

pub struct AssignmentInfo {
pub:
	pos  i32
	node mem.NodeId
}

pub const empty_ro_flat_map = mem.new_flat_map_u32(0)

pub const bf_map_local_symbol = u16(1) << 0
pub const bf_map_next_container = u16(1) << 1
pub const bf_map_end_flow = u16(1) << 2
pub const bf_map_return_flow = u16(1) << 3
pub const bf_map_fallthrough_flow = u16(1) << 4
pub const bf_map_added_flags = u16(1) << 5
pub const bf_map_cleared_flags = u16(1) << 6
pub const bf_map_jsdoc_throws = u16(1) << 7
pub const bf_map_symbol = u16(1) << 8
pub const bf_map_locals = u16(1) << 9
pub const bf_map_flow = u16(1) << 10
pub const bf_has_default_export = u16(1) << 13
pub const bf_atoms_cached = u16(1) << 14
pub const bf_lazy_sentinel = u16(1) << 15

// BoundFile stores all per-file binding state without mutating the frozen ast.SourceFileData.
pub struct BoundFile {
pub:
	sf &ast.SourceFileData = unsafe { nil }
pub mut:
	atoms                    &mem.AtomTable = unsafe { nil }
	symbols                  SymbolSlab
	symbol_tables            SymbolTablePool
	node_to_symbol           mem.FlatMapU32 // NodeId -> SymbolId
	node_to_local_symbol     mem.FlatMapU32 // NodeId -> SymbolId (for exported decls with local + export symbol)
	node_to_locals           mem.FlatMapU32 // NodeId -> SymbolTableId
	node_to_next_container   mem.FlatMapU32 // NodeId -> NodeId (container chain)
	node_to_flow             mem.FlatMapU32 // NodeId -> FlowId
	node_to_end_flow         mem.FlatMapU32 // NodeId -> FlowId (end of function body)
	node_to_return_flow      mem.FlatMapU32 // NodeId -> FlowId (constructor / static block return flow)
	node_to_fallthrough_flow mem.FlatMapU32 // NodeId -> FlowId (switch case fallthrough)
	added_node_flags         mem.FlatMapU32 // NodeId -> ast.NodeFlags added by binder
	cleared_node_flags       mem.FlatMapU32 // NodeId -> ast.NodeFlags cleared by binder
	flows                    FlowPool
	bind_diagnostics         []diag.Diagnostic
	// Module / global / augmentation / JSDoc metadata
	symbol                     mem.SymbolId  // External/CJS/JSON module symbol for sf.root
	locals                     SymbolTableId // Top-level locals table (same as node_to_locals[sf.root])
	global_exports             SymbolTableId // `export as namespace Foo` table
	ambient_modules            []AmbientModuleInfo
	pattern_ambient_modules    []PatternAmbientModule
	module_augmentations       []mem.NodeId
	module_export_symbols      []mem.SymbolId
	js_doc_throws              []JSDocThrowsInfo
	node_to_jsdoc_throws       mem.FlatMapU32 // host NodeId -> 1-based index into js_doc_throws (first tag)
	external_module_indicator  mem.NodeId
	common_js_module_indicator mem.NodeId
	has_expando_assignments    bool
	has_global_aug             bool
	assignments                []AssignmentInfo
	private_name_classes       []mem.NodeId
	decl_arena                 []mem.NodeId
	unmanaged_decl_arena       bool
	use_unmanaged_maps         bool
	lazy_init_mask             u16
	symbol_count               u32
	flow_count                 u32
	unreachable_flow           mem.FlowId
	cached_default_atom        mem.AtomId
	cached_global_atom         mem.AtomId
	cached_const_atom          mem.AtomId
	flow_alias_bloom           [4]u64
	has_flow_alias_bloom       bool
	atom_bloom_ptr             &u64 = unsafe { nil }
	atom_bloom_mask            u32
	u_sym                      UnmanagedMapU32
	u_local_sym                UnmanagedMapU32
	u_locals                   UnmanagedMapU32
	u_next_cont                UnmanagedMapU32
	u_flow                     UnmanagedMapU32
	u_end_flow                 UnmanagedMapU32
	u_ret_flow                 UnmanagedMapU32
	u_fall_flow                UnmanagedMapU32
	u_add_flags                UnmanagedMapU32
	u_clr_flags                UnmanagedMapU32
}

@[inline]
fn (mut b BoundFile) ensure_local_symbol() {
	if (b.lazy_init_mask & bf_map_local_symbol) == 0 {
		if b.use_unmanaged_maps {
			mut hint := if !isnil(b.sf) { b.sf.node_count / 96 } else { 4 }
			if hint < 4 {
				hint = 4
			} else if hint > 256 {
				hint = 256
			}
			b.u_local_sym = new_unmanaged_map_u32(hint)
		} else {
			b.node_to_local_symbol = mem.new_flat_map_u32(4)
		}
		b.lazy_init_mask |= bf_map_local_symbol
	}
}

@[inline]
fn (mut b BoundFile) ensure_locals() {
	if (b.lazy_init_mask & bf_map_locals) == 0 {
		if b.use_unmanaged_maps {
			mut hint := if !isnil(b.sf) { b.sf.node_count / 24 } else { 4 }
			if hint < 4 {
				hint = 4
			} else if hint > 512 {
				hint = 512
			}
			b.u_locals = new_unmanaged_map_u32(hint)
		} else {
			b.node_to_locals = mem.new_flat_map_u32(4)
		}
		b.lazy_init_mask |= bf_map_locals
	}
}

@[inline]
fn (mut b BoundFile) ensure_next_container() {
	if (b.lazy_init_mask & bf_map_next_container) == 0 {
		if b.use_unmanaged_maps {
			mut hint := if !isnil(b.sf) { b.sf.node_count / 96 } else { 4 }
			if hint < 4 {
				hint = 4
			} else if hint > 128 {
				hint = 128
			}
			b.u_next_cont = new_unmanaged_map_u32(hint)
		} else {
			b.node_to_next_container = mem.new_flat_map_u32(4)
		}
		b.lazy_init_mask |= bf_map_next_container
	}
}

@[inline]
fn (mut b BoundFile) ensure_end_flow() {
	if (b.lazy_init_mask & bf_map_end_flow) == 0 {
		if b.use_unmanaged_maps {
			mut hint := if !isnil(b.sf) { b.sf.node_count / 32 } else { 4 }
			if hint < 4 {
				hint = 4
			} else if hint > 256 {
				hint = 256
			}
			b.u_end_flow = new_unmanaged_map_u32(hint)
		} else {
			b.node_to_end_flow = mem.new_flat_map_u32(4)
		}
		b.lazy_init_mask |= bf_map_end_flow
	}
}

@[inline]
fn (mut b BoundFile) ensure_return_flow() {
	if (b.lazy_init_mask & bf_map_return_flow) == 0 {
		if b.use_unmanaged_maps {
			b.u_ret_flow = new_unmanaged_map_u32(4)
		} else {
			b.node_to_return_flow = mem.new_flat_map_u32(0)
		}
		b.lazy_init_mask |= bf_map_return_flow
	}
}

@[inline]
fn (mut b BoundFile) ensure_fallthrough_flow() {
	if (b.lazy_init_mask & bf_map_fallthrough_flow) == 0 {
		if b.use_unmanaged_maps {
			b.u_fall_flow = new_unmanaged_map_u32(4)
		} else {
			b.node_to_fallthrough_flow = mem.new_flat_map_u32(0)
		}
		b.lazy_init_mask |= bf_map_fallthrough_flow
	}
}

@[inline]
fn (mut b BoundFile) ensure_added_flags() {
	if (b.lazy_init_mask & bf_map_added_flags) == 0 {
		b.node_to_added_flags_init()
	}
}

fn (mut b BoundFile) node_to_added_flags_init() {
	if b.use_unmanaged_maps {
		mut hint := if !isnil(b.sf) { b.sf.node_count / 32 } else { 4 }
		if hint < 4 {
			hint = 4
		} else if hint > 256 {
			hint = 256
		}
		b.u_add_flags = new_unmanaged_map_u32(hint)
	} else {
		b.added_node_flags = mem.new_flat_map_u32(4)
	}
	b.lazy_init_mask |= bf_map_added_flags
}

@[inline]
fn (mut b BoundFile) ensure_cleared_flags() {
	if (b.lazy_init_mask & bf_map_cleared_flags) == 0 {
		if b.use_unmanaged_maps {
			b.u_clr_flags = new_unmanaged_map_u32(4)
		} else {
			b.cleared_node_flags = mem.new_flat_map_u32(0)
		}
		b.lazy_init_mask |= bf_map_cleared_flags
	}
}

@[inline]
fn (mut b BoundFile) ensure_jsdoc_throws() {
	if (b.lazy_init_mask & bf_map_jsdoc_throws) == 0 {
		b.node_to_jsdoc_throws = mem.new_flat_map_u32(0)
		b.lazy_init_mask |= bf_map_jsdoc_throws
	}
}

@[noinline]
fn (mut b BoundFile) set_symbol_managed(node mem.NodeId, sym mem.SymbolId) {
	b.node_to_symbol.set(u32(node), u32(sym))
}

@[noinline]
fn (mut b BoundFile) set_flow_managed(node mem.NodeId, flow mem.FlowId) {
	if (b.lazy_init_mask & bf_map_flow) == 0 {
		b.node_to_flow = mem.new_flat_map_u32(8)
		b.lazy_init_mask |= bf_map_flow
	}
	b.node_to_flow.set(u32(node), u32(flow))
}

@[inline]
pub fn (mut b BoundFile) set_symbol(node mem.NodeId, sym mem.SymbolId) {
	if _likely_(b.use_unmanaged_maps) {
		b.u_sym.set(u32(node), u32(sym))
		return
	}
	b.set_symbol_managed(node, sym)
}

@[inline]
pub fn (mut b BoundFile) set_symbol_nonzero(node mem.NodeId, sym mem.SymbolId) {
	if _likely_(b.use_unmanaged_maps) {
		b.u_sym.set_nonzero(u32(node), u32(sym))
		return
	}
	b.set_symbol_managed(node, sym)
}

@[inline]
pub fn (mut b BoundFile) set_local_symbol(node mem.NodeId, sym mem.SymbolId) {
	b.ensure_local_symbol()
	if _likely_(b.use_unmanaged_maps) {
		b.u_local_sym.set(u32(node), u32(sym))
	} else {
		b.node_to_local_symbol.set(u32(node), u32(sym))
	}
}

@[inline]
pub fn (mut b BoundFile) set_locals(node mem.NodeId, table SymbolTableId) {
	if _likely_(b.use_unmanaged_maps) {
		b.ensure_locals()
		b.u_locals.set(u32(node), u32(table))
	} else {
		b.node_to_locals.set(u32(node), u32(table))
	}
}

@[inline]
pub fn (mut b BoundFile) set_next_container(node mem.NodeId, next mem.NodeId) {
	b.ensure_next_container()
	if _likely_(b.use_unmanaged_maps) {
		b.u_next_cont.set(u32(node), u32(next))
	} else {
		b.node_to_next_container.set(u32(node), u32(next))
	}
}

@[inline]
pub fn (mut b BoundFile) set_flow(node mem.NodeId, flow mem.FlowId) {
	if _likely_(b.use_unmanaged_maps) {
		if !isnil(b.flows.dense_ptr) {
			if !isnil(b.sf) && !b.sf.tree_freed && int(node) + 5 < b.sf.tree.pool.words.len {
				uid := b.sf.tree.node_uid(node)
				if int(uid) < b.flows.dense_cap {
					unsafe {
						b.flows.dense_ptr[uid] = flow
					}
				}
			}
			return
		}
		b.u_flow.set(u32(node), u32(flow))
		return
	}
	b.set_flow_managed(node, flow)
}

@[inline]
pub fn (mut b BoundFile) set_flow_nonzero(node mem.NodeId, flow mem.FlowId) {
	if _likely_(b.use_unmanaged_maps) {
		if !isnil(b.flows.dense_ptr) {
			if !isnil(b.sf) && !b.sf.tree_freed && int(node) + 5 < b.sf.tree.pool.words.len {
				uid := b.sf.tree.node_uid(node)
				if int(uid) < b.flows.dense_cap {
					unsafe {
						b.flows.dense_ptr[uid] = flow
					}
				}
			}
			return
		}
		b.u_flow.set_nonzero(u32(node), u32(flow))
		return
	}
	b.set_flow_managed(node, flow)
}

@[inline]
pub fn (mut b BoundFile) delete_flow(node mem.NodeId) {
	if b.use_unmanaged_maps {
		if !isnil(b.flows.dense_ptr) {
			if !isnil(b.sf) && !b.sf.tree_freed && int(node) + 5 < b.sf.tree.pool.words.len {
				uid := b.sf.tree.node_uid(node)
				if int(uid) < b.flows.dense_cap {
					unsafe {
						b.flows.dense_ptr[uid] = mem.nil_flow_id
					}
				}
			}
			return
		}
		b.u_flow.clear_val(u32(node))
	} else {
		b.node_to_flow.delete(u32(node))
	}
}

@[inline]
pub fn (mut b BoundFile) set_end_flow(node mem.NodeId, flow mem.FlowId) {
	b.ensure_end_flow()
	if b.use_unmanaged_maps {
		b.u_end_flow.set(u32(node), u32(flow))
	} else {
		b.node_to_end_flow.set(u32(node), u32(flow))
	}
}

@[inline]
pub fn (mut b BoundFile) set_return_flow(node mem.NodeId, flow mem.FlowId) {
	b.ensure_return_flow()
	if b.use_unmanaged_maps {
		b.u_ret_flow.set(u32(node), u32(flow))
	} else {
		b.node_to_return_flow.set(u32(node), u32(flow))
	}
}

@[inline]
pub fn (mut b BoundFile) set_fallthrough_flow(node mem.NodeId, flow mem.FlowId) {
	b.ensure_fallthrough_flow()
	if b.use_unmanaged_maps {
		b.u_fall_flow.set(u32(node), u32(flow))
	} else {
		b.node_to_fallthrough_flow.set(u32(node), u32(flow))
	}
}

@[inline]
pub fn (mut b BoundFile) add_flags(node mem.NodeId, flags ast.NodeFlags) {
	b.ensure_added_flags()
	if b.use_unmanaged_maps {
		cur_add := b.u_add_flags.get_or_zero(u32(node))
		b.u_add_flags.set(u32(node), cur_add | flags)
		if (b.lazy_init_mask & bf_map_cleared_flags) != 0 {
			cur_clr := b.u_clr_flags.get_or_zero(u32(node))
			if cur_clr != 0 {
				b.u_clr_flags.set(u32(node), cur_clr & ~flags)
			}
		}
	} else {
		cur_add := b.added_node_flags.get(u32(node)) or { u32(0) }
		b.added_node_flags.set(u32(node), cur_add | flags)
		if (b.lazy_init_mask & bf_map_cleared_flags) != 0 {
			if cur_clr := b.cleared_node_flags.get(u32(node)) {
				b.cleared_node_flags.set(u32(node), cur_clr & ~flags)
			}
		}
	}
}

@[inline]
pub fn (mut b BoundFile) clear_flags(node mem.NodeId, flags ast.NodeFlags) {
	if (b.lazy_init_mask & bf_map_added_flags) != 0 {
		if b.use_unmanaged_maps {
			cur_add := b.u_add_flags.get_or_zero(u32(node))
			if cur_add != 0 {
				b.u_add_flags.set(u32(node), cur_add & ~flags)
			}
		} else {
			if cur_add := b.added_node_flags.get(u32(node)) {
				b.added_node_flags.set(u32(node), cur_add & ~flags)
			}
		}
	}
	if !isnil(b.sf) && (b.sf.tree.flags(node) & flags) == 0 {
		return
	}
	b.ensure_cleared_flags()
	if b.use_unmanaged_maps {
		cur_clr := b.u_clr_flags.get_or_zero(u32(node))
		b.u_clr_flags.set(u32(node), cur_clr | flags)
	} else {
		cur_clr := b.cleared_node_flags.get(u32(node)) or { u32(0) }
		b.cleared_node_flags.set(u32(node), cur_clr | flags)
	}
}

@[noinline]
fn (b &BoundFile) symbol_of_managed(node mem.NodeId) mem.SymbolId {
	if v := b.node_to_symbol.get(u32(node)) {
		return mem.SymbolId(v)
	}
	return mem.nil_symbol_id
}

@[noinline]
fn (b &BoundFile) local_symbol_of_managed(node mem.NodeId) mem.SymbolId {
	if v := b.node_to_local_symbol.get(u32(node)) {
		return mem.SymbolId(v)
	}
	return mem.nil_symbol_id
}

@[noinline]
fn (b &BoundFile) locals_of_managed(node mem.NodeId) SymbolTableId {
	if v := b.node_to_locals.get(u32(node)) {
		return SymbolTableId(v)
	}
	return nil_symbol_table_id
}

@[noinline]
fn (b &BoundFile) next_container_of_managed(node mem.NodeId) mem.NodeId {
	if v := b.node_to_next_container.get(u32(node)) {
		return mem.NodeId(v)
	}
	return mem.nil_node_id
}

@[noinline]
fn (b &BoundFile) flow_of_managed(node mem.NodeId) mem.FlowId {
	if v := b.node_to_flow.get(u32(node)) {
		return mem.FlowId(v)
	}
	return mem.nil_flow_id
}

@[noinline]
fn (b &BoundFile) end_flow_of_managed(node mem.NodeId) mem.FlowId {
	if v := b.node_to_end_flow.get(u32(node)) {
		return mem.FlowId(v)
	}
	return mem.nil_flow_id
}

@[noinline]
fn (b &BoundFile) return_flow_of_managed(node mem.NodeId) mem.FlowId {
	if v := b.node_to_return_flow.get(u32(node)) {
		return mem.FlowId(v)
	}
	return mem.nil_flow_id
}

@[noinline]
fn (b &BoundFile) fallthrough_flow_of_managed(node mem.NodeId) mem.FlowId {
	if v := b.node_to_fallthrough_flow.get(u32(node)) {
		return mem.FlowId(v)
	}
	return mem.nil_flow_id
}

@[inline]
pub fn (b &BoundFile) symbol_of(node mem.NodeId) mem.SymbolId {
	if _unlikely_(node == mem.nil_node_id) {
		return mem.nil_symbol_id
	}
	if _likely_(b.use_unmanaged_maps) {
		return mem.SymbolId(b.u_sym.get_or_zero(u32(node)))
	}
	return b.symbol_of_managed(node)
}

@[inline]
pub fn (b &BoundFile) local_symbol_of(node mem.NodeId) mem.SymbolId {
	if _unlikely_(node == mem.nil_node_id) {
		return mem.nil_symbol_id
	}
	if _likely_(b.use_unmanaged_maps) {
		return mem.SymbolId(b.u_local_sym.get_or_zero(u32(node)))
	}
	return b.local_symbol_of_managed(node)
}

@[inline]
pub fn (b &BoundFile) locals_of(node mem.NodeId) SymbolTableId {
	if _unlikely_(node == mem.nil_node_id) {
		return nil_symbol_table_id
	}
	if _likely_(b.use_unmanaged_maps) {
		return SymbolTableId(b.u_locals.get_or_zero(u32(node)))
	}
	return b.locals_of_managed(node)
}

@[inline]
pub fn (b &BoundFile) next_container_of(node mem.NodeId) mem.NodeId {
	if _unlikely_(node == mem.nil_node_id) {
		return mem.nil_node_id
	}
	if _likely_(b.use_unmanaged_maps) {
		return mem.NodeId(b.u_next_cont.get_or_zero(u32(node)))
	}
	return b.next_container_of_managed(node)
}

@[inline]
pub fn (b &BoundFile) flow_of(node mem.NodeId) mem.FlowId {
	if _unlikely_(node == mem.nil_node_id) {
		return mem.nil_flow_id
	}
	if _likely_(b.use_unmanaged_maps) {
		if !isnil(b.flows.dense_ptr) {
			if !isnil(b.sf) && !b.sf.tree_freed && int(node) + 5 < b.sf.tree.pool.words.len {
				uid := b.sf.tree.node_uid(node)
				if int(uid) < b.flows.dense_cap {
					return unsafe { b.flows.dense_ptr[uid] }
				}
			}
			return mem.nil_flow_id
		}
		return mem.FlowId(b.u_flow.get_or_zero(u32(node)))
	}
	return b.flow_of_managed(node)
}

@[inline]
pub fn (b &BoundFile) flow_container_of(flow mem.FlowId) mem.NodeId {
	if _unlikely_(flow == mem.nil_flow_id) {
		return mem.nil_node_id
	}
	return b.flows.get(flow).flow_container
}

@[inline]
pub fn (b &BoundFile) end_flow_of(node mem.NodeId) mem.FlowId {
	if _unlikely_(node == mem.nil_node_id) {
		return mem.nil_flow_id
	}
	if _likely_(b.use_unmanaged_maps) {
		return mem.FlowId(b.u_end_flow.get_or_zero(u32(node)))
	}
	return b.end_flow_of_managed(node)
}

@[inline]
pub fn (b &BoundFile) return_flow_of(node mem.NodeId) mem.FlowId {
	if _unlikely_(node == mem.nil_node_id) {
		return mem.nil_flow_id
	}
	if _likely_(b.use_unmanaged_maps) {
		return mem.FlowId(b.u_ret_flow.get_or_zero(u32(node)))
	}
	return b.return_flow_of_managed(node)
}

@[inline]
pub fn (b &BoundFile) fallthrough_flow_of(node mem.NodeId) mem.FlowId {
	if _unlikely_(node == mem.nil_node_id) {
		return mem.nil_flow_id
	}
	if _likely_(b.use_unmanaged_maps) {
		return mem.FlowId(b.u_fall_flow.get_or_zero(u32(node)))
	}
	return b.fallthrough_flow_of_managed(node)
}

@[inline]
pub fn (b &BoundFile) may_contain_atom(atom mem.AtomId) bool {
	if isnil(b.atom_bloom_ptr) {
		return true
	}
	mask := b.atom_bloom_mask
	h := u64(u32(atom)) * u64(0x9e37_79b9_7f4a_7c15)
	b1 := u32(h >> 51) & mask
	b2 := u32(h >> 38) & mask
	unsafe {
		p := b.atom_bloom_ptr
		return ((p[b1 >> 6] >> (b1 & 63)) & 1) != 0 && ((p[b2 >> 6] >> (b2 & 63)) & 1) != 0
	}
}

@[direct_array_access; noinline]
pub fn (mut b BoundFile) build_atom_bloom() {
	n := b.symbols.items.len
	if b.has_expando_assignments || n < 24 || n > 8192 {
		if !isnil(b.atom_bloom_ptr) {
			unsafe {
				mem.free_noscan(b.atom_bloom_ptr)
			}
			b.atom_bloom_ptr = unsafe { nil }
			b.atom_bloom_mask = 0
		}
		return
	}
	// 256B (2048 bits) <=512 symbols, 512B (4096 bits) <=4096, 1024B (8192 bits) <=8192.
	n_words := if n <= 512 {
		32
	} else if n <= 4096 {
		64
	} else {
		128
	}
	n_bytes := n_words * 8
	mask := u32((n_words << 6) - 1)
	mut ptr := b.atom_bloom_ptr
	if !isnil(ptr) && b.atom_bloom_mask != mask {
		unsafe {
			mem.free_noscan(ptr)
		}
		ptr = unsafe { nil }
	}
	if isnil(ptr) {
		ptr = unsafe { &u64(mem.alloc_noscan_raw(uint(n_bytes))) }
		if isnil(ptr) {
			b.atom_bloom_ptr = unsafe { nil }
			b.atom_bloom_mask = 0
			return
		}
	}
	unsafe {
		C.memset(ptr, 0, uint(n_bytes))
	}
	for si in 1 .. n {
		a := b.symbols.items[si].name_atom
		if a == mem.empty_atom_id {
			continue
		}
		h := u64(u32(a)) * u64(0x9e37_79b9_7f4a_7c15)
		b1 := u32(h >> 51) & mask
		b2 := u32(h >> 38) & mask
		unsafe {
			ptr[b1 >> 6] |= u64(1) << (b1 & 63)
			ptr[b2 >> 6] |= u64(1) << (b2 & 63)
		}
	}
	b.atom_bloom_ptr = ptr
	b.atom_bloom_mask = mask
}

@[inline]
pub fn (b &BoundFile) node_flags_of(node mem.NodeId) ast.NodeFlags {
	if _unlikely_(node == mem.nil_node_id || isnil(b.sf)) {
		return ast.nf_none
	}
	mut flags := b.sf.tree.flags(node)
	if _likely_(b.use_unmanaged_maps) {
		clr := b.u_clr_flags.get_or_zero(u32(node))
		add := b.u_add_flags.get_or_zero(u32(node))
		flags = (flags & ~clr) | add
		return flags
	}
	if clr := b.cleared_node_flags.get(u32(node)) {
		flags &= ~clr
	}
	if add := b.added_node_flags.get(u32(node)) {
		flags |= add
	}
	return flags
}

@[inline; noalloc]
pub fn (b &BoundFile) get_symbol(id mem.SymbolId) &SymbolData {
	return b.symbols.get(id)
}

@[direct_array_access; inline; noalloc]
pub fn (b &BoundFile) decl_count(id mem.SymbolId) int {
	return int(b.symbols.get(id).decl_len)
}

@[direct_array_access; inline; noalloc]
pub fn (b &BoundFile) first_decl(id mem.SymbolId) mem.NodeId {
	sym := b.symbols.get(id)
	if sym.decl_len == 0 {
		return mem.nil_node_id
	}
	if sym.decl_len == 1 {
		return mem.NodeId(sym.decl_start)
	}
	return b.decl_arena[sym.decl_start]
}

@[direct_array_access; inline; noalloc]
pub fn (b &BoundFile) decl_at(id mem.SymbolId, idx int) mem.NodeId {
	sym := b.symbols.get(id)
	if idx < 0 || u32(idx) >= sym.decl_len {
		return mem.nil_node_id
	}
	if sym.decl_len == 1 {
		return mem.NodeId(sym.decl_start)
	}
	return b.decl_arena[int(sym.decl_start) + idx]
}

@[direct_array_access; inline]
pub fn (b &BoundFile) symbol_decls(id mem.SymbolId) []mem.NodeId {
	sym := b.symbols.get(id)
	if sym.decl_len == 0 {
		return unsafe { empty_node_ids }
	}
	if sym.decl_len == 1 {
		arr := unsafe {
			array{
				data:         &sym.decl_start
				len:          1
				cap:          1
				element_size: int(sizeof(mem.NodeId))
				flags:        .is_slice | .noscan_data
			}
		}
		return *unsafe { &[]mem.NodeId(&arr) }
	}
	start := int(sym.decl_start)
	return unsafe { b.decl_arena[start..start + int(sym.decl_len)] }
}

@[direct_array_access]
fn (mut b BoundFile) alloc_decl_arena_span(cap_slots int) u32 {
	if b.decl_arena.data == unsafe { nil } || b.decl_arena.cap == 0 {
		c := if cap_slots < 16 { 16 } else { cap_slots }
		b.decl_arena = make_unmanaged_array_raw[mem.NodeId](c, 0)
		b.unmanaged_decl_arena = true
	}
	start := u32(b.decl_arena.len)
	need := int(start) + cap_slots
	if b.unmanaged_decl_arena {
		if need > b.decl_arena.cap {
			grow_unmanaged_array_raw(mut b.decl_arena, need)
		}
	} else {
		for b.decl_arena.len < need {
			b.decl_arena << mem.nil_node_id
		}
	}
	unsafe {
		b.decl_arena.len = need
	}
	return start
}

@[direct_array_access; inline]
pub fn (mut b BoundFile) add_symbol_decl(sym_id mem.SymbolId, node mem.NodeId) {
	mut sym := b.symbols.get_mut(sym_id)
	dlen := sym.decl_len
	if dlen == 0 {
		sym.decl_start = u32(node)
		sym.decl_len = 1
		return
	}
	if dlen == 1 {
		first := mem.NodeId(sym.decl_start)
		if first == node {
			return
		}
		start := b.alloc_decl_arena_span(4)
		unsafe {
			mut p := &mem.NodeId(b.decl_arena.data) + start
			p[0] = first
			p[1] = node
		}
		sym.decl_start = start
		sym.decl_len = 2
		return
	}
	start := int(sym.decl_start)
	mut da := unsafe { &mem.NodeId(b.decl_arena.data) + start }
	for i := 0; i < int(dlen); i++ {
		if unsafe { da[i] } == node {
			return
		}
	}
	if dlen >= 4 && (dlen & (dlen - 1)) == 0 {
		new_cap := int(dlen) * 2
		new_start := b.alloc_decl_arena_span(new_cap)
		unsafe {
			src := &mem.NodeId(b.decl_arena.data) + start
			mut dst := &mem.NodeId(b.decl_arena.data) + new_start
			C.memcpy(dst, src, uint(dlen) * uint(sizeof(mem.NodeId)))
			dst[dlen] = node
		}
		sym.decl_start = new_start
		sym.decl_len = dlen + 1
		return
	}
	unsafe {
		da[dlen] = node
	}
	sym.decl_len = dlen + 1
}

@[inline]
pub fn (b &BoundFile) get_flow(id mem.FlowId) &FlowNode {
	return b.flows.get(id)
}

pub fn (b &BoundFile) symbol_name(id mem.SymbolId) string {
	sym := b.symbols.get(id)
	if sym.name_atom == mem.empty_atom_id || isnil(b.atoms) {
		return ''
	}
	mut a := unsafe { b.atoms }
	return a.text_view(sym.name_atom)
}

pub fn (b &BoundFile) symbol_display_name(id mem.SymbolId) string {
	sym := b.symbols.get(id)
	if sym.value_decl != mem.nil_node_id && !isnil(b.sf)
		&& is_private_identifier_class_element_declaration(b.sf, sym.value_decl) {
		name_node := fast_name_of(b.sf, sym.value_decl)
		if name_node != mem.nil_node_id {
			return b.sf.tree.text_of(name_node)
		}
	}
	return b.symbol_name(id)
}

@[inline]
pub fn (b &BoundFile) lookup_symbol_atom(table SymbolTableId, atom mem.AtomId) mem.SymbolId {
	return b.symbol_tables.get(table, atom)
}

@[inline]
pub fn (b &BoundFile) lookup_symbol_by_atom(table SymbolTableId, atom mem.AtomId) mem.SymbolId {
	return b.symbol_tables.get(table, atom)
}

pub fn (b &BoundFile) lookup_symbol(table SymbolTableId, name string) mem.SymbolId {
	if table == nil_symbol_table_id || name == '' || isnil(b.atoms) {
		return mem.nil_symbol_id
	}
	mut a := unsafe { b.atoms }
	if atom := a.get(name) {
		return b.symbol_tables.get(table, atom)
	}
	return mem.nil_symbol_id
}

pub fn (b &BoundFile) lookup_local(node mem.NodeId, name string) mem.SymbolId {
	return b.lookup_symbol(b.locals_of(node), name)
}

pub fn (b &BoundFile) lookup_export(sym_id mem.SymbolId, name string) mem.SymbolId {
	sym := b.symbols.get(sym_id)
	return b.lookup_symbol(sym.exports, name)
}

pub fn (b &BoundFile) lookup_member(sym_id mem.SymbolId, name string) mem.SymbolId {
	sym := b.symbols.get(sym_id)
	return b.lookup_symbol(sym.members, name)
}

@[inline; noalloc]
pub fn (b &BoundFile) is_external_module() bool {
	return b.external_module_indicator != mem.nil_node_id
}

@[inline; noalloc]
pub fn (b &BoundFile) is_external_or_commonjs_module() bool {
	return b.external_module_indicator != mem.nil_node_id
		|| b.common_js_module_indicator != mem.nil_node_id
}

@[inline]
pub fn (b &BoundFile) is_effective_external_module(opts &mod.CompilerOptions) bool {
	if b.is_external_module() {
		return true
	}
	m := opts.get_emit_module_kind()
	is_cjs := m == .commonjs || (int(m) >= int(mod.ModuleKind.node16)
		&& int(m) <= int(mod.ModuleKind.nodenext))
	return is_cjs && b.common_js_module_indicator != mem.nil_node_id
}

@[inline]
pub fn (b &BoundFile) combined_local_and_export_flags(id mem.SymbolId) SymbolFlags {
	sym := b.symbols.get(id)
	if sym.export_symbol != mem.nil_symbol_id {
		return sym.flags | b.symbols.get(sym.export_symbol).flags
	}
	return sym.flags
}

@[inline]
pub fn (b &BoundFile) is_external_module_symbol(id mem.SymbolId) bool {
	sym := b.symbols.get(id)
	if (sym.flags & sym_module) == 0 {
		return false
	}
	name := b.symbol_name(id)
	return name.len > 0 && name[0] == `"`
}

// freeze shrinks unmanaged FlowPool, SymbolSlab, and SymbolTablePool slabs to fit
// post-bind sizes when slack exceeds threshold. Safe on both unmanaged and snapshot BoundFiles.
@[noinline]
pub fn (mut b BoundFile) freeze() {
	b.flows.freeze()
	b.symbols.freeze()
	b.symbol_tables.freeze()
	if b.unmanaged_decl_arena {
		shrink_unmanaged_array_slack(mut b.decl_arena, 64)
	}
	if b.use_unmanaged_maps {
		b.u_sym.shrink_to_fit_readonly_floor(16)
		b.u_flow.shrink_to_fit_readonly_floor(16)
		if (b.lazy_init_mask & bf_map_locals) != 0 {
			b.u_locals.shrink_to_fit_readonly_floor(8)
		}
		if (b.lazy_init_mask & bf_map_local_symbol) != 0 {
			b.u_local_sym.shrink_to_fit_readonly_floor(8)
		}
		if (b.lazy_init_mask & bf_map_next_container) != 0 {
			b.u_next_cont.shrink_to_fit_readonly_floor(16)
		}
		if (b.lazy_init_mask & bf_map_end_flow) != 0 {
			b.u_end_flow.shrink_to_fit_readonly_floor(8)
		}
		if (b.lazy_init_mask & bf_map_return_flow) != 0 {
			b.u_ret_flow.shrink_to_fit_readonly_floor(8)
		}
		if (b.lazy_init_mask & bf_map_fallthrough_flow) != 0 {
			b.u_fall_flow.shrink_to_fit_readonly_floor(8)
		}
		if (b.lazy_init_mask & bf_map_added_flags) != 0 {
			b.u_add_flags.shrink_to_fit_readonly_floor(8)
		}
		if (b.lazy_init_mask & bf_map_cleared_flags) != 0 {
			b.u_clr_flags.shrink_to_fit_readonly_floor(8)
		}
	}
}

// free_post_merge_tables releases next_container map and module_export_symbols
// after ProgramEnv has merged all files (--noEmit path); keeps symbol_tables/u_locals/u_local_sym/decl_arena for NameResolver.
pub fn (mut b BoundFile) free_post_merge_tables() {
	is_lazy := (b.lazy_init_mask & bf_lazy_sentinel) != 0
	if b.use_unmanaged_maps {
		b.u_next_cont.free()
	} else {
		if !is_lazy || (b.lazy_init_mask & bf_map_next_container) != 0 {
			b.node_to_next_container.free()
		}
	}
	if is_lazy {
		b.lazy_init_mask &= ~bf_map_next_container
	}
	unsafe {
		if b.module_export_symbols.cap > 0 {
			b.module_export_symbols.free()
			b.module_export_symbols = []mem.SymbolId{}
		}
	}
}

// free_flows releases flow-graph slabs and node->flow maps (e.g. for .d.ts cleanup
// after ProgramEnv merge) while preserving symbols and symbol tables. Safe to call multiple times.
pub fn (mut b BoundFile) free_flows() {
	b.flows.free()
	is_lazy := (b.lazy_init_mask & bf_lazy_sentinel) != 0
	if b.use_unmanaged_maps {
		b.u_flow.free()
		b.u_end_flow.free()
		b.u_ret_flow.free()
		b.u_fall_flow.free()
		if is_lazy {
			b.lazy_init_mask &= ~(bf_map_flow | bf_map_end_flow | bf_map_return_flow | bf_map_fallthrough_flow)
		}
	} else {
		if !is_lazy || (b.lazy_init_mask & bf_map_flow) != 0 {
			b.node_to_flow.free()
			b.lazy_init_mask &= ~bf_map_flow
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_end_flow) != 0 {
			b.node_to_end_flow.free()
			b.lazy_init_mask &= ~bf_map_end_flow
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_return_flow) != 0 {
			b.node_to_return_flow.free()
			b.lazy_init_mask &= ~bf_map_return_flow
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_fallthrough_flow) != 0 {
			b.node_to_fallthrough_flow.free()
			b.lazy_init_mask &= ~bf_map_fallthrough_flow
		}
	}
	b.flow_count = 0
	b.unreachable_flow = mem.nil_flow_id
}

// free_flows_after_check releases all per-file control-flow and binder-flag maps/slabs
// once type checking of this file has completed, while keeping symbols and symbol tables intact.
// Safe to call multiple times or prior to free().
pub fn (mut b BoundFile) free_flows_after_check() {
	b.free_flows()
	is_lazy := (b.lazy_init_mask & bf_lazy_sentinel) != 0
	if b.use_unmanaged_maps {
		b.u_add_flags.free()
		b.u_clr_flags.free()
		if !is_lazy || (b.lazy_init_mask & bf_map_jsdoc_throws) != 0 {
			b.node_to_jsdoc_throws.free()
		}
	} else {
		if !is_lazy || (b.lazy_init_mask & bf_map_added_flags) != 0 {
			b.added_node_flags.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_cleared_flags) != 0 {
			b.cleared_node_flags.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_jsdoc_throws) != 0 {
			b.node_to_jsdoc_throws.free()
		}
	}
	if is_lazy {
		b.lazy_init_mask &= ~(bf_map_added_flags | bf_map_cleared_flags | bf_map_jsdoc_throws)
	}
	unsafe {
		if b.js_doc_throws.cap > 0 {
			b.js_doc_throws.free()
			b.js_doc_throws = []JSDocThrowsInfo{}
		}
		if b.assignments.cap > 0 {
			b.assignments.free()
			b.assignments = []AssignmentInfo{}
		}
		if b.private_name_classes.cap > 0 {
			b.private_name_classes.free()
			b.private_name_classes = []mem.NodeId{}
		}
	}
}

// free_unmanaged releases 100% of C-heap unmanaged slabs and UnmanagedMapU32 tables
// allocated for this BoundFile. Safe to call multiple times or prior to free().
pub fn (mut b BoundFile) free_unmanaged() {
	if !isnil(b.atom_bloom_ptr) {
		unsafe {
			mem.free_noscan(b.atom_bloom_ptr)
		}
		b.atom_bloom_ptr = unsafe { nil }
		b.atom_bloom_mask = 0
	}
	arena_start := if b.unmanaged_decl_arena { u64(b.decl_arena.data) } else { u64(0) }
	arena_end := if b.unmanaged_decl_arena {
		unsafe { arena_start + u64(b.decl_arena.cap) * u64(sizeof(mem.NodeId)) }
	} else {
		u64(0)
	}
	b.symbols.free_unmanaged_with_arena(arena_start, arena_end)
	b.symbol_tables.free_unmanaged()
	b.flows.free_unmanaged()
	if b.use_unmanaged_maps {
		b.u_sym.free()
		b.u_local_sym.free()
		b.u_locals.free()
		b.u_next_cont.free()
		b.u_flow.free()
		b.u_end_flow.free()
		b.u_ret_flow.free()
		b.u_fall_flow.free()
		b.u_add_flags.free()
		b.u_clr_flags.free()
	}
	if b.unmanaged_decl_arena && b.decl_arena.data != unsafe { nil } {
		mem.free_noscan(b.decl_arena.data)
		unsafe {
			b.decl_arena = empty_node_ids
		}
		b.unmanaged_decl_arena = false
	}
}

pub fn (mut b BoundFile) free() {
	if !isnil(b.atom_bloom_ptr) {
		unsafe {
			mem.free_noscan(b.atom_bloom_ptr)
		}
		b.atom_bloom_ptr = unsafe { nil }
		b.atom_bloom_mask = 0
	}
	arena_start := u64(b.decl_arena.data)
	arena_end := unsafe { arena_start + u64(b.decl_arena.cap) * u64(sizeof(mem.NodeId)) }
	b.symbols.free_with_arena(arena_start, arena_end)
	b.symbol_tables.free()
	b.flows.free()
	is_lazy := (b.lazy_init_mask & bf_lazy_sentinel) != 0
	if b.use_unmanaged_maps {
		b.u_sym.free()
		b.u_local_sym.free()
		b.u_locals.free()
		b.u_next_cont.free()
		b.u_flow.free()
		b.u_end_flow.free()
		b.u_ret_flow.free()
		b.u_fall_flow.free()
		b.u_add_flags.free()
		b.u_clr_flags.free()
		if !is_lazy || (b.lazy_init_mask & bf_map_jsdoc_throws) != 0 {
			b.node_to_jsdoc_throws.free()
		}
	} else {
		if !is_lazy || (b.lazy_init_mask & bf_map_symbol) != 0 {
			b.node_to_symbol.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_locals) != 0 {
			b.node_to_locals.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_flow) != 0 {
			b.node_to_flow.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_local_symbol) != 0 {
			b.node_to_local_symbol.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_next_container) != 0 {
			b.node_to_next_container.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_end_flow) != 0 {
			b.node_to_end_flow.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_return_flow) != 0 {
			b.node_to_return_flow.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_fallthrough_flow) != 0 {
			b.node_to_fallthrough_flow.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_added_flags) != 0 {
			b.added_node_flags.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_cleared_flags) != 0 {
			b.cleared_node_flags.free()
		}
		if !is_lazy || (b.lazy_init_mask & bf_map_jsdoc_throws) != 0 {
			b.node_to_jsdoc_throws.free()
		}
	}
	if b.unmanaged_decl_arena && b.decl_arena.data != unsafe { nil } {
		mem.free_noscan(b.decl_arena.data)
		unsafe {
			b.decl_arena = empty_node_ids
		}
		b.unmanaged_decl_arena = false
	} else if b.decl_arena.cap > 0 {
		unsafe {
			b.decl_arena.free()
			b.decl_arena = empty_node_ids
		}
	}
	unsafe {
		if b.bind_diagnostics.cap > 0 {
			b.bind_diagnostics.free()
			b.bind_diagnostics = []diag.Diagnostic{}
		}
		if b.ambient_modules.cap > 0 {
			b.ambient_modules.free()
			b.ambient_modules = []AmbientModuleInfo{}
		}
		if b.pattern_ambient_modules.cap > 0 {
			b.pattern_ambient_modules.free()
			b.pattern_ambient_modules = []PatternAmbientModule{}
		}
		if b.module_augmentations.cap > 0 {
			b.module_augmentations.free()
			b.module_augmentations = []mem.NodeId{}
		}
		if b.module_export_symbols.cap > 0 {
			b.module_export_symbols.free()
			b.module_export_symbols = []mem.SymbolId{}
		}
		if b.js_doc_throws.cap > 0 {
			b.js_doc_throws.free()
			b.js_doc_throws = []JSDocThrowsInfo{}
		}
		if b.assignments.cap > 0 {
			b.assignments.free()
			b.assignments = []AssignmentInfo{}
		}
		if b.private_name_classes.cap > 0 {
			b.private_name_classes.free()
			b.private_name_classes = []mem.NodeId{}
		}
	}
}
