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
pub const bf_lazy_sentinel = u16(1) << 15

// BoundFile stores all per-file binding state without mutating the frozen ast.SourceFileData.
pub struct BoundFile {
pub:
	sf &ast.SourceFileData = unsafe { nil }
pub mut:
	atoms                      &mem.AtomTable = unsafe { nil }
	symbols                    SymbolSlab
	symbol_tables              SymbolTablePool
	node_to_symbol             mem.FlatMapU32 // NodeId -> SymbolId
	node_to_local_symbol       mem.FlatMapU32 // NodeId -> SymbolId (for exported decls with local + export symbol)
	node_to_locals             mem.FlatMapU32 // NodeId -> SymbolTableId
	node_to_next_container     mem.FlatMapU32 // NodeId -> NodeId (container chain)
	node_to_flow               mem.FlatMapU32 // NodeId -> FlowId
	node_to_end_flow           mem.FlatMapU32 // NodeId -> FlowId (end of function body)
	node_to_return_flow        mem.FlatMapU32 // NodeId -> FlowId (constructor / static block return flow)
	node_to_fallthrough_flow   mem.FlatMapU32 // NodeId -> FlowId (switch case fallthrough)
	added_node_flags           mem.FlatMapU32 // NodeId -> ast.NodeFlags added by binder
	cleared_node_flags         mem.FlatMapU32 // NodeId -> ast.NodeFlags cleared by binder
	flows                      FlowPool
	bind_diagnostics           []diag.Diagnostic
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
	assignments                []AssignmentInfo
	private_name_classes       []mem.NodeId
	decl_arena                 []mem.NodeId
	lazy_init_mask             u16
	symbol_count               u32
	flow_count                 u32
	unreachable_flow           mem.FlowId
}

@[inline]
fn (mut b BoundFile) ensure_local_symbol() {
	if (b.lazy_init_mask & bf_map_local_symbol) == 0 {
		b.node_to_local_symbol = mem.new_flat_map_u32(4)
		b.lazy_init_mask |= bf_map_local_symbol
	}
}

@[inline]
fn (mut b BoundFile) ensure_next_container() {
	if (b.lazy_init_mask & bf_map_next_container) == 0 {
		b.node_to_next_container = mem.new_flat_map_u32(4)
		b.lazy_init_mask |= bf_map_next_container
	}
}

@[inline]
fn (mut b BoundFile) ensure_end_flow() {
	if (b.lazy_init_mask & bf_map_end_flow) == 0 {
		b.node_to_end_flow = mem.new_flat_map_u32(4)
		b.lazy_init_mask |= bf_map_end_flow
	}
}

@[inline]
fn (mut b BoundFile) ensure_return_flow() {
	if (b.lazy_init_mask & bf_map_return_flow) == 0 {
		b.node_to_return_flow = mem.new_flat_map_u32(0)
		b.lazy_init_mask |= bf_map_return_flow
	}
}

@[inline]
fn (mut b BoundFile) ensure_fallthrough_flow() {
	if (b.lazy_init_mask & bf_map_fallthrough_flow) == 0 {
		b.node_to_fallthrough_flow = mem.new_flat_map_u32(0)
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
	b.added_node_flags = mem.new_flat_map_u32(4)
	b.lazy_init_mask |= bf_map_added_flags
}

@[inline]
fn (mut b BoundFile) ensure_cleared_flags() {
	if (b.lazy_init_mask & bf_map_cleared_flags) == 0 {
		b.cleared_node_flags = mem.new_flat_map_u32(0)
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

@[inline]
pub fn (b &BoundFile) symbol_of(node mem.NodeId) mem.SymbolId {
	if node == mem.nil_node_id {
		return mem.nil_symbol_id
	}
	if v := b.node_to_symbol.get(u32(node)) {
		return mem.SymbolId(v)
	}
	return mem.nil_symbol_id
}

@[inline]
pub fn (b &BoundFile) local_symbol_of(node mem.NodeId) mem.SymbolId {
	if node == mem.nil_node_id {
		return mem.nil_symbol_id
	}
	if v := b.node_to_local_symbol.get(u32(node)) {
		return mem.SymbolId(v)
	}
	return mem.nil_symbol_id
}

@[inline]
pub fn (b &BoundFile) locals_of(node mem.NodeId) SymbolTableId {
	if node == mem.nil_node_id {
		return nil_symbol_table_id
	}
	if v := b.node_to_locals.get(u32(node)) {
		return SymbolTableId(v)
	}
	return nil_symbol_table_id
}

@[inline]
pub fn (b &BoundFile) next_container_of(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return mem.nil_node_id
	}
	if v := b.node_to_next_container.get(u32(node)) {
		return mem.NodeId(v)
	}
	return mem.nil_node_id
}

@[inline]
pub fn (b &BoundFile) flow_of(node mem.NodeId) mem.FlowId {
	if node == mem.nil_node_id {
		return mem.nil_flow_id
	}
	if v := b.node_to_flow.get(u32(node)) {
		return mem.FlowId(v)
	}
	return mem.nil_flow_id
}

@[inline]
pub fn (b &BoundFile) flow_container_of(flow mem.FlowId) mem.NodeId {
	if flow == mem.nil_flow_id {
		return mem.nil_node_id
	}
	return b.flows.get(flow).flow_container
}

@[inline]
pub fn (b &BoundFile) end_flow_of(node mem.NodeId) mem.FlowId {
	if node == mem.nil_node_id {
		return mem.nil_flow_id
	}
	if v := b.node_to_end_flow.get(u32(node)) {
		return mem.FlowId(v)
	}
	return mem.nil_flow_id
}

@[inline]
pub fn (b &BoundFile) return_flow_of(node mem.NodeId) mem.FlowId {
	if node == mem.nil_node_id {
		return mem.nil_flow_id
	}
	if v := b.node_to_return_flow.get(u32(node)) {
		return mem.FlowId(v)
	}
	return mem.nil_flow_id
}

@[inline]
pub fn (b &BoundFile) fallthrough_flow_of(node mem.NodeId) mem.FlowId {
	if node == mem.nil_node_id {
		return mem.nil_flow_id
	}
	if v := b.node_to_fallthrough_flow.get(u32(node)) {
		return mem.FlowId(v)
	}
	return mem.nil_flow_id
}

@[inline]
pub fn (b &BoundFile) node_flags_of(node mem.NodeId) ast.NodeFlags {
	if node == mem.nil_node_id || isnil(b.sf) {
		return ast.nf_none
	}
	mut flags := b.sf.tree.flags(node)
	if clr := b.cleared_node_flags.get(u32(node)) {
		flags &= ~clr
	}
	if add := b.added_node_flags.get(u32(node)) {
		flags |= add
	}
	return flags
}

@[inline]
pub fn (b &BoundFile) get_symbol(id mem.SymbolId) &SymbolData {
	return b.symbols.get(id)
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
	return a.text(sym.name_atom)
}

pub fn (b &BoundFile) symbol_display_name(id mem.SymbolId) string {
	sym := b.symbols.get(id)
	if sym.value_declaration != mem.nil_node_id && !isnil(b.sf)
		&& is_private_identifier_class_element_declaration(b.sf, sym.value_declaration) {
		name_node := fast_name_of(b.sf, sym.value_declaration)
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

pub fn (b &BoundFile) lookup_symbol(table SymbolTableId, name string) mem.SymbolId {
	if table == nil_symbol_table_id || name.len == 0 || isnil(b.atoms) {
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

@[inline]
pub fn (b &BoundFile) is_external_module() bool {
	return b.external_module_indicator != mem.nil_node_id
}

@[inline]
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

pub fn (mut b BoundFile) free() {
	arena_start := u64(b.decl_arena.data)
	arena_end := unsafe { arena_start + u64(b.decl_arena.cap) * u64(sizeof(mem.NodeId)) }
	b.symbols.free_with_arena(arena_start, arena_end)
	b.symbol_tables.free()
	b.node_to_symbol.free()
	b.node_to_locals.free()
	b.node_to_flow.free()
	b.flows.free()
	is_lazy := (b.lazy_init_mask & bf_lazy_sentinel) != 0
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
	unsafe {
		b.decl_arena.free()
		b.bind_diagnostics.free()
		b.ambient_modules.free()
		b.pattern_ambient_modules.free()
		b.module_augmentations.free()
		b.module_export_symbols.free()
		b.js_doc_throws.free()
		b.assignments.free()
		b.private_name_classes.free()
	}
}
