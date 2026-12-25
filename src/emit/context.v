module emit

import ast
import mem

pub const synthetic_node_bit = u32(0x8000_0000)
pub const synthetic_list_bit = u32(0x8000_0000)
pub const synthetic_mask = u32(0x7fff_ffff)

// is_synthetic_node_id implements the emit is synthetic node id operation.
@[inline]
pub fn is_synthetic_node_id(id mem.NodeId) bool {
	return (u32(id) & synthetic_node_bit) != 0
}

// is_synthetic_list_id implements the emit is synthetic list id operation.
@[inline]
pub fn is_synthetic_list_id(id mem.NodeListId) bool {
	return (u32(id) & synthetic_list_bit) != 0
}

// EmitContext isolates all AST transformations and emit-side metadata in a
// per-emit mutable AstTree, guaranteeing strict post-parse immutability of
// &ast.SourceFileData (source_tree is strictly read-only).
pub struct EmitContext {
pub mut:
	source_file         &ast.SourceFileData = unsafe { nil }
	source_tree         &ast.AstTree        = unsafe { nil }
	emit_tree           ast.AstTree
	atoms               &mem.AtomTable = unsafe { nil }
	owns_atoms          bool
	emit_meta           map[u32]EmitNodeMeta
	helpers             map[string]EmitHelper
	helper_order        []string
	auto_gen_counter    u32 = 1
	temp_var_scopes     [][]mem.NodeId
	hoisted_var_scopes  [][]mem.NodeId
	hoisted_func_scopes [][]mem.NodeId
	need_use_strict     bool
}

// new_emit_context implements the emit new emit context operation.
pub fn new_emit_context(sf &ast.SourceFileData) &EmitContext {
	mut src_tree := unsafe { &ast.AstTree(nil) }
	mut atoms := unsafe { &mem.AtomTable(nil) }
	mut owns := false
	if !isnil(sf) {
		src_tree = unsafe { &sf.tree }
		if !isnil(sf.tree.atoms) {
			atoms = unsafe { sf.tree.atoms }
		}
	}
	if isnil(atoms) {
		atoms = mem.new_atom_table()
		owns = true
	}
	return &EmitContext{
		source_file: unsafe { sf }
		source_tree: src_tree
		emit_tree:   ast.new_ast_tree(256, atoms)
		atoms:       atoms
		owns_atoms:  owns
		emit_meta:   map[u32]EmitNodeMeta{}
		helpers:     map[string]EmitHelper{}
	}
}

// free implements the emit free operation.
pub fn (mut ctx EmitContext) free() {
	ctx.emit_tree.free()
	if ctx.owns_atoms && !isnil(ctx.atoms) {
		mut a := unsafe { ctx.atoms }
		a.free()
		ctx.atoms = unsafe { nil }
	}
}

// raw_node_id strips the synthetic node bit from a NodeId.
@[inline]
pub fn raw_node_id(id mem.NodeId) mem.NodeId {
	return mem.NodeId(u32(id) & synthetic_mask)
}

// raw_list_id strips the synthetic list bit from a NodeListId.
@[inline]
pub fn raw_list_id(id mem.NodeListId) mem.NodeListId {
	return mem.NodeListId(u32(id) & synthetic_mask)
}

// tree_for_node implements the emit tree for node operation.
@[inline]
pub fn (ctx &EmitContext) tree_for_node(id mem.NodeId) ?&ast.AstTree {
	if id == mem.nil_node_id {
		return none
	}
	if (u32(id) & synthetic_node_bit) != 0 {
		return unsafe { &ctx.emit_tree }
	}
	if isnil(ctx.source_tree) {
		return none
	}
	return ctx.source_tree
}

// tree_for_list implements the emit tree for list operation.
@[inline]
pub fn (ctx &EmitContext) tree_for_list(id mem.NodeListId) ?&ast.AstTree {
	if id <= mem.empty_node_list_id {
		return none
	}
	if (u32(id) & synthetic_list_bit) != 0 {
		return unsafe { &ctx.emit_tree }
	}
	if isnil(ctx.source_tree) {
		return none
	}
	return ctx.source_tree
}

// ── Read-only AST Accessors across frozen source_tree + mutable emit_tree ───

// kind returns the SyntaxKind of `id` across source_tree and emit_tree.
@[inline]
pub fn (ctx &EmitContext) kind(id mem.NodeId) ast.SyntaxKind {
	tree := ctx.tree_for_node(id) or { return .unknown }
	return tree.kind(raw_node_id(id))
}

// class implements the emit class operation.
@[inline]
pub fn (ctx &EmitContext) class(id mem.NodeId) u8 {
	tree := ctx.tree_for_node(id) or { return 0 }
	return tree.class(raw_node_id(id))
}

// bits implements the emit bits operation.
@[inline]
pub fn (ctx &EmitContext) bits(id mem.NodeId) u8 {
	tree := ctx.tree_for_node(id) or { return 0 }
	return tree.bits(raw_node_id(id))
}

// has_bit implements the emit has bit operation.
@[inline]
pub fn (ctx &EmitContext) has_bit(id mem.NodeId, bit u8) bool {
	tree := ctx.tree_for_node(id) or { return false }
	return tree.has_bit(raw_node_id(id), bit)
}

// flags implements the emit flags operation.
@[inline]
pub fn (ctx &EmitContext) flags(id mem.NodeId) ast.NodeFlags {
	tree := ctx.tree_for_node(id) or { return ast.nf_none }
	return tree.flags(raw_node_id(id))
}

// pos implements the emit pos operation.
@[inline]
pub fn (ctx &EmitContext) pos(id mem.NodeId) i32 {
	tree := ctx.tree_for_node(id) or { return -1 }
	return tree.pos(raw_node_id(id))
}

// end implements the emit end operation.
@[inline]
pub fn (ctx &EmitContext) end(id mem.NodeId) i32 {
	tree := ctx.tree_for_node(id) or { return -1 }
	return tree.end(raw_node_id(id))
}

// node_is_missing implements the emit node is missing operation.
@[inline]
pub fn (ctx &EmitContext) node_is_missing(id mem.NodeId) bool {
	tree := ctx.tree_for_node(id) or { return false }
	return tree.node_is_missing(raw_node_id(id))
}

// get_field implements the emit get field operation.
@[inline]
pub fn (ctx &EmitContext) get_field(id mem.NodeId, row []i8) u32 {
	tree := ctx.tree_for_node(id) or { return 0 }
	return tree.get_field(raw_node_id(id), row)
}

// get_field_row implements the emit get field row operation.
@[inline]
pub fn (ctx &EmitContext) get_field_row(id mem.NodeId, row &[113]i8) u32 {
	tree := ctx.tree_for_node(id) or { return 0 }
	return tree.get_field_row(raw_node_id(id), row)
}

// get_node_field implements the emit get node field operation.
@[inline]
pub fn (ctx &EmitContext) get_node_field(id mem.NodeId, row []i8) mem.NodeId {
	return mem.NodeId(ctx.get_field(id, row))
}

// get_node_field_row implements the emit get node field row operation.
@[inline]
pub fn (ctx &EmitContext) get_node_field_row(id mem.NodeId, row &[113]i8) mem.NodeId {
	return mem.NodeId(ctx.get_field_row(id, row))
}

// get_list_field implements the emit get list field operation.
@[inline]
pub fn (ctx &EmitContext) get_list_field(id mem.NodeId, row []i8) mem.NodeListId {
	return mem.NodeListId(ctx.get_field(id, row))
}

// get_list_field_row implements the emit get list field row operation.
@[inline]
pub fn (ctx &EmitContext) get_list_field_row(id mem.NodeId, row &[113]i8) mem.NodeListId {
	return mem.NodeListId(ctx.get_field_row(id, row))
}

// list_meta implements the emit list meta operation.
@[inline]
pub fn (ctx &EmitContext) list_meta(list_id mem.NodeListId) ast.NodeListMeta {
	tree := ctx.tree_for_list(list_id) or {
		return ast.NodeListMeta{
			pos: -1
			end: -1
		}
	}
	return tree.list_meta(raw_list_id(list_id))
}

// list_len implements the emit list len operation.
@[inline]
pub fn (ctx &EmitContext) list_len(list_id mem.NodeListId) int {
	tree := ctx.tree_for_list(list_id) or { return 0 }
	return tree.list_len(raw_list_id(list_id))
}

// list_at implements the emit list at operation.
@[inline]
pub fn (ctx &EmitContext) list_at(list_id mem.NodeListId, index int) mem.NodeId {
	tree := ctx.tree_for_list(list_id) or { return mem.nil_node_id }
	return tree.list_at(raw_list_id(list_id), index)
}

// list_slice implements the emit list slice operation.
@[inline]
pub fn (ctx &EmitContext) list_slice(list_id mem.NodeListId) []mem.NodeId {
	tree := ctx.tree_for_list(list_id) or { return []mem.NodeId{} }
	raw := raw_list_id(list_id)
	// Frozen source_tree is immutable; mutable emit_tree.list_nodes can realloc during transform passes.
	if is_synthetic_list_id(list_id) {
		return tree.list_slice(raw).clone()
	}
	return tree.list_slice(raw)
}

// list_modifier_flags implements the emit list modifier flags operation.
@[inline]
pub fn (ctx &EmitContext) list_modifier_flags(list_id mem.NodeListId) ast.ModifierFlags {
	tree := ctx.tree_for_list(list_id) or { return ast.mf_none }
	return tree.list_modifier_flags(raw_list_id(list_id))
}

// modifier_flags_of implements the emit modifier flags of operation.
@[inline]
pub fn (ctx &EmitContext) modifier_flags_of(id mem.NodeId) ast.ModifierFlags {
	mods := ctx.modifiers_of(id)
	if mods <= mem.empty_node_list_id {
		return ast.mf_none
	}
	return ctx.list_modifier_flags(mods)
}

// has_modifier implements the emit has modifier operation.
@[inline]
pub fn (ctx &EmitContext) has_modifier(id mem.NodeId, flag ast.ModifierFlags) bool {
	return (ctx.modifier_flags_of(id) & flag) != 0
}

// identifier_atom implements the emit identifier atom operation.
@[inline]
pub fn (ctx &EmitContext) identifier_atom(id mem.NodeId) mem.AtomId {
	tree := ctx.tree_for_node(id) or { return mem.empty_atom_id }
	return tree.identifier_atom(raw_node_id(id))
}

// identifier_text implements the emit identifier text operation.
@[inline]
pub fn (ctx &EmitContext) identifier_text(id mem.NodeId) string {
	tree := ctx.tree_for_node(id) or { return '' }
	return tree.identifier_text(raw_node_id(id))
}

// literal_text implements the emit literal text operation.
@[inline]
pub fn (ctx &EmitContext) literal_text(id mem.NodeId) string {
	tree := ctx.tree_for_node(id) or { return '' }
	return tree.literal_text(raw_node_id(id))
}

// template_raw_text implements the emit template raw text operation.
@[inline]
pub fn (ctx &EmitContext) template_raw_text(id mem.NodeId) string {
	tree := ctx.tree_for_node(id) or { return '' }
	return tree.template_raw_text(raw_node_id(id))
}

// text_of implements the emit text of operation.
pub fn (ctx &EmitContext) text_of(id mem.NodeId) string {
	if id == mem.nil_node_id {
		return ''
	}
	if meta := ctx.emit_meta[u32(id)] {
		if meta.raw_verbatim_text.len > 0 {
			return meta.raw_verbatim_text
		}
		if meta.helper_name.len > 0 {
			return meta.helper_name
		}
	}
	tree := ctx.tree_for_node(id) or { return '' }
	return tree.text_of(raw_node_id(id))
}

// Common slot accessors
@[inline]
pub fn (ctx &EmitContext) name_of(id mem.NodeId) mem.NodeId {
	return ctx.get_node_field_row(id, &ast.slot_name)
}

// expression_of implements the emit expression of operation.
@[inline]
pub fn (ctx &EmitContext) expression_of(id mem.NodeId) mem.NodeId {
	return ctx.get_node_field_row(id, &ast.slot_expression)
}

// type_of implements the emit type of operation.
@[inline]
pub fn (ctx &EmitContext) type_of(id mem.NodeId) mem.NodeId {
	return ctx.get_node_field_row(id, &ast.slot_type)
}

// initializer_of implements the emit initializer of operation.
@[inline]
pub fn (ctx &EmitContext) initializer_of(id mem.NodeId) mem.NodeId {
	return ctx.get_node_field_row(id, &ast.slot_initializer)
}

// body_of implements the emit body of operation.
@[inline]
pub fn (ctx &EmitContext) body_of(id mem.NodeId) mem.NodeId {
	return ctx.get_node_field_row(id, &ast.slot_body)
}

// statements_of implements the emit statements of operation.
@[inline]
pub fn (ctx &EmitContext) statements_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_statements)
}

// modifiers_of implements the emit modifiers of operation.
@[inline]
pub fn (ctx &EmitContext) modifiers_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_modifiers)
}

// parameters_of implements the emit parameters of operation.
@[inline]
pub fn (ctx &EmitContext) parameters_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_parameters)
}

// type_parameters_of implements the emit type parameters of operation.
@[inline]
pub fn (ctx &EmitContext) type_parameters_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_type_parameters)
}

// type_arguments_of implements the emit type arguments of operation.
@[inline]
pub fn (ctx &EmitContext) type_arguments_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_type_arguments)
}

// arguments_of implements the emit arguments of operation.
@[inline]
pub fn (ctx &EmitContext) arguments_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_arguments)
}

// members_of implements the emit members of operation.
@[inline]
pub fn (ctx &EmitContext) members_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_members)
}

// elements_of implements the emit elements of operation.
@[inline]
pub fn (ctx &EmitContext) elements_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_elements)
}

// properties_of implements the emit properties of operation.
@[inline]
pub fn (ctx &EmitContext) properties_of(id mem.NodeId) mem.NodeListId {
	return ctx.get_list_field_row(id, &ast.slot_properties)
}

// token_flags_of implements the emit token flags of operation.
@[inline]
pub fn (ctx &EmitContext) token_flags_of(id mem.NodeId) ast.TokenFlags {
	return ctx.get_field_row(id, &ast.slot_token_flags)
}

// ── Emit Metadata Management (Comments, SourceMaps, Flags, Original Nodes) ────

fn (mut ctx EmitContext) ensure_meta(id mem.NodeId) &EmitNodeMeta {
	key := u32(id)
	if key !in ctx.emit_meta {
		ctx.emit_meta[key] = EmitNodeMeta{}
	}
	return unsafe { &ctx.emit_meta[key] }
}

// set_original implements the emit set original operation.
pub fn (mut ctx EmitContext) set_original(node mem.NodeId, original mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	orig := if original == mem.nil_node_id { mem.nil_node_id } else { ctx.original(original) }
	eff_orig := if orig != mem.nil_node_id { orig } else { original }
	mut m := ctx.ensure_meta(node)
	m.original = original
	m.most_original = eff_orig
}

// original implements the emit original operation.
pub fn (ctx &EmitContext) original(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return mem.nil_node_id
	}
	if m := ctx.emit_meta[u32(node)] {
		if m.original != mem.nil_node_id {
			return m.original
		}
	}
	return if is_synthetic_node_id(node) { mem.nil_node_id } else { node }
}

// most_original implements the emit most original operation.
pub fn (ctx &EmitContext) most_original(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return mem.nil_node_id
	}
	if m := ctx.emit_meta[u32(node)] {
		if m.most_original != mem.nil_node_id {
			return m.most_original
		}
		if m.original != mem.nil_node_id {
			return m.original
		}
	}
	return if is_synthetic_node_id(node) { mem.nil_node_id } else { node }
}

// set_emit_flags implements the emit set emit flags operation.
pub fn (mut ctx EmitContext) set_emit_flags(node mem.NodeId, flags EmitFlags) {
	if node == mem.nil_node_id {
		return
	}
	mut m := ctx.ensure_meta(node)
	m.emit_flags = flags
}

// add_emit_flags implements the emit add emit flags operation.
pub fn (mut ctx EmitContext) add_emit_flags(node mem.NodeId, flags EmitFlags) {
	if node == mem.nil_node_id {
		return
	}
	mut m := ctx.ensure_meta(node)
	m.emit_flags |= flags
}

// emit_flags implements the emit emit flags operation.
pub fn (ctx &EmitContext) emit_flags(node mem.NodeId) EmitFlags {
	if node == mem.nil_node_id {
		return ef_none
	}
	if m := ctx.emit_meta[u32(node)] {
		return m.emit_flags
	}
	return ef_none
}

// set_source_map_range implements the emit set source map range operation.
pub fn (mut ctx EmitContext) set_source_map_range(node mem.NodeId, range ast.TextRange) {
	if node == mem.nil_node_id {
		return
	}
	mut m := ctx.ensure_meta(node)
	m.source_map_range = range
	m.has_source_map_range = true
}

// source_map_range implements the emit source map range operation.
pub fn (ctx &EmitContext) source_map_range(node mem.NodeId) ast.TextRange {
	if node == mem.nil_node_id {
		return ast.TextRange{
			pos: -1
			end: -1
		}
	}
	if m := ctx.emit_meta[u32(node)] {
		if m.has_source_map_range {
			return m.source_map_range
		}
	}
	orig := ctx.most_original(node)
	if orig != mem.nil_node_id && !is_synthetic_node_id(orig) {
		return ast.TextRange{
			pos: ctx.pos(orig)
			end: ctx.end(orig)
		}
	}
	return ast.TextRange{
		pos: ctx.pos(node)
		end: ctx.end(node)
	}
}

// set_comment_range implements the emit set comment range operation.
pub fn (mut ctx EmitContext) set_comment_range(node mem.NodeId, range ast.TextRange) {
	if node == mem.nil_node_id {
		return
	}
	mut m := ctx.ensure_meta(node)
	m.comment_range = range
	m.has_comment_range = true
}

// comment_range implements the emit comment range operation.
pub fn (ctx &EmitContext) comment_range(node mem.NodeId) ast.TextRange {
	if node == mem.nil_node_id {
		return ast.TextRange{
			pos: -1
			end: -1
		}
	}
	if m := ctx.emit_meta[u32(node)] {
		if m.has_comment_range {
			return m.comment_range
		}
	}
	orig := ctx.most_original(node)
	if orig != mem.nil_node_id && !is_synthetic_node_id(orig) {
		return ast.TextRange{
			pos: ctx.pos(orig)
			end: ctx.end(orig)
		}
	}
	return ast.TextRange{
		pos: ctx.pos(node)
		end: ctx.end(node)
	}
}

// add_synthetic_leading_comment implements the emit add synthetic leading comment operation.
pub fn (mut ctx EmitContext) add_synthetic_leading_comment(node mem.NodeId, kind ast.SyntaxKind, text string, has_trailing_nl bool) {
	if node == mem.nil_node_id {
		return
	}
	mut m := ctx.ensure_meta(node)
	m.leading_comments << SynthesizedComment{
		kind:                  kind
		text:                  text
		has_trailing_new_line: has_trailing_nl
	}
}

// add_synthetic_trailing_comment implements the emit add synthetic trailing comment operation.
pub fn (mut ctx EmitContext) add_synthetic_trailing_comment(node mem.NodeId, kind ast.SyntaxKind, text string, has_trailing_nl bool) {
	if node == mem.nil_node_id {
		return
	}
	mut m := ctx.ensure_meta(node)
	m.trailing_comments << SynthesizedComment{
		kind:                  kind
		text:                  text
		has_trailing_new_line: has_trailing_nl
	}
}

// synthetic_leading_comments implements the emit synthetic leading comments operation.
pub fn (ctx &EmitContext) synthetic_leading_comments(node mem.NodeId) []SynthesizedComment {
	if m := ctx.emit_meta[u32(node)] {
		return m.leading_comments
	}
	return []SynthesizedComment{}
}

// synthetic_trailing_comments implements the emit synthetic trailing comments operation.
pub fn (ctx &EmitContext) synthetic_trailing_comments(node mem.NodeId) []SynthesizedComment {
	if m := ctx.emit_meta[u32(node)] {
		return m.trailing_comments
	}
	return []SynthesizedComment{}
}

// set_raw_verbatim_text implements the emit set raw verbatim text operation.
pub fn (mut ctx EmitContext) set_raw_verbatim_text(node mem.NodeId, text string) {
	if node == mem.nil_node_id {
		return
	}
	mut m := ctx.ensure_meta(node)
	m.raw_verbatim_text = text
}

// ── Emit Helpers & Temp Variable Environments ─────────────────────────────────

// request_emit_helper registers a runtime emit helper and its dependencies on the context.
pub fn (mut ctx EmitContext) request_emit_helper(name string) {
	if name in ctx.helpers {
		return
	}
	if helper := get_emit_helper(name) {
		for dep in helper.dependencies {
			ctx.request_emit_helper(dep)
		}
		ctx.helpers[name] = helper
		ctx.helper_order << name
	}
}

// read_emit_helpers implements the emit read emit helpers operation.
pub fn (ctx &EmitContext) read_emit_helpers() []EmitHelper {
	mut out := []EmitHelper{cap: ctx.helper_order.len}
	for name in ctx.helper_order {
		if h := ctx.helpers[name] {
			out << h
		}
	}
	out.sort(a.priority < b.priority)
	return out
}

// start_variable_environment implements the emit start variable environment operation.
pub fn (mut ctx EmitContext) start_variable_environment() {
	ctx.temp_var_scopes << []mem.NodeId{}
	ctx.hoisted_var_scopes << []mem.NodeId{}
	ctx.hoisted_func_scopes << []mem.NodeId{}
}

// add_variable_declaration implements the emit add variable declaration operation.
pub fn (mut ctx EmitContext) add_variable_declaration(name mem.NodeId) {
	if ctx.temp_var_scopes.len == 0 {
		ctx.start_variable_environment()
	}
	idx := ctx.temp_var_scopes.len - 1
	ctx.temp_var_scopes[idx] << name
}

// hoist_variable_declaration implements the emit hoist variable declaration operation.
pub fn (mut ctx EmitContext) hoist_variable_declaration(name mem.NodeId) {
	if ctx.hoisted_var_scopes.len == 0 {
		ctx.start_variable_environment()
	}
	idx := ctx.hoisted_var_scopes.len - 1
	ctx.hoisted_var_scopes[idx] << name
}

// hoist_function_declaration implements the emit hoist function declaration operation.
pub fn (mut ctx EmitContext) hoist_function_declaration(fn_decl mem.NodeId) {
	if ctx.hoisted_func_scopes.len == 0 {
		ctx.start_variable_environment()
	}
	idx := ctx.hoisted_func_scopes.len - 1
	ctx.hoisted_func_scopes[idx] << fn_decl
}

// end_variable_environment implements the emit end variable environment operation.
pub fn (mut ctx EmitContext) end_variable_environment() ([]mem.NodeId, []mem.NodeId, []mem.NodeId) {
	if ctx.temp_var_scopes.len == 0 {
		return []mem.NodeId{}, []mem.NodeId{}, []mem.NodeId{}
	}
	tv := ctx.temp_var_scopes.pop()
	hv := ctx.hoisted_var_scopes.pop()
	hf := ctx.hoisted_func_scopes.pop()
	return tv, hv, hf
}

// next_temp_name implements the emit next temp name operation.
pub fn (mut ctx EmitContext) next_temp_name(prefix string) string {
	id := ctx.auto_gen_counter
	ctx.auto_gen_counter++
	base := if prefix != '' { prefix } else { '_tmp' }
	return '${base}_${id}'
}

// ============================================================================
// EmitNodeFactory: constructs synthetic nodes inside EmitContext.emit_tree
// ============================================================================

pub struct EmitNodeFactory {
pub mut:
	ctx &EmitContext = unsafe { nil }
}

// new_emit_node_factory implements the emit new emit node factory operation.
pub fn new_emit_node_factory(ctx &EmitContext) EmitNodeFactory {
	return EmitNodeFactory{
		ctx: unsafe { ctx }
	}
}

@[inline]
fn tag_node(raw mem.NodeId) mem.NodeId {
	if raw == mem.nil_node_id {
		return mem.nil_node_id
	}
	return mem.NodeId(u32(raw) | synthetic_node_bit)
}

@[inline]
fn tag_list(raw mem.NodeListId) mem.NodeListId {
	if raw <= mem.empty_node_list_id {
		return raw
	}
	return mem.NodeListId(u32(raw) | synthetic_list_bit)
}

// alloc implements the emit alloc operation.
@[inline]
pub fn (mut f EmitNodeFactory) alloc(kind ast.SyntaxKind, bits u8, flags ast.NodeFlags) mem.NodeId {
	raw := f.ctx.emit_tree.alloc_node(kind, bits, flags | ast.nf_synthesized, -1, -1)
	return tag_node(raw)
}

// set_field implements the emit set field operation.
@[inline]
pub fn (mut f EmitNodeFactory) set_field(id mem.NodeId, row []i8, val u32) {
	if !is_synthetic_node_id(id) {
		panic('emit: refused to mutate non-synthetic AST node')
	}
	raw := mem.NodeId(u32(id) & synthetic_mask)
	f.ctx.emit_tree.set_field(raw, row, val)
}

// set_field_row implements the emit set field row operation.
@[inline]
pub fn (mut f EmitNodeFactory) set_field_row(id mem.NodeId, row &[113]i8, val u32) {
	if !is_synthetic_node_id(id) {
		panic('emit: refused to mutate non-synthetic AST node')
	}
	raw := mem.NodeId(u32(id) & synthetic_mask)
	f.ctx.emit_tree.set_field_row(raw, row, val)
}

// new_node_list implements the emit new node list operation.
pub fn (mut f EmitNodeFactory) new_node_list(nodes []mem.NodeId) mem.NodeListId {
	if nodes.len == 0 {
		return mem.empty_node_list_id
	}
	return tag_list(f.ctx.emit_tree.alloc_list(nodes, -1, -1, ast.mf_none))
}

// new_modifier_list implements the emit new modifier list operation.
pub fn (mut f EmitNodeFactory) new_modifier_list(nodes []mem.NodeId) mem.NodeListId {
	if nodes.len == 0 {
		return mem.empty_node_list_id
	}
	mut mflags := ast.mf_none
	for nid in nodes {
		mflags |= ast.modifier_to_flag(f.ctx.kind(nid))
	}
	return tag_list(f.ctx.emit_tree.alloc_list(nodes, -1, -1, mflags))
}

// new_token implements the emit new token operation.
pub fn (mut f EmitNodeFactory) new_token(kind ast.SyntaxKind) mem.NodeId {
	return f.alloc(kind, ast.nb_none, ast.nf_none)
}

// new_identifier implements the emit new identifier operation.
pub fn (mut f EmitNodeFactory) new_identifier(text string) mem.NodeId {
	atom := f.ctx.emit_tree.intern_atom(text)
	id := f.alloc(.identifier, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_text, u32(atom))
	return id
}

// new_helper_identifier implements the emit new helper identifier operation.
pub fn (mut f EmitNodeFactory) new_helper_identifier(name string) mem.NodeId {
	f.ctx.request_emit_helper(name)
	id := f.new_identifier(name)
	f.ctx.add_emit_flags(id, ef_helper_name)
	return id
}

// new_temp_variable implements the emit new temp variable operation.
pub fn (mut f EmitNodeFactory) new_temp_variable(prefix string) mem.NodeId {
	name := f.ctx.next_temp_name(prefix)
	id := f.new_identifier(name)
	f.ctx.add_variable_declaration(id)
	return id
}

// new_private_identifier implements the emit new private identifier operation.
pub fn (mut f EmitNodeFactory) new_private_identifier(text string) mem.NodeId {
	atom := f.ctx.emit_tree.intern_atom(text)
	id := f.alloc(.private_identifier, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_text, u32(atom))
	return id
}

// new_numeric_literal implements the emit new numeric literal operation.
pub fn (mut f EmitNodeFactory) new_numeric_literal(value string) mem.NodeId {
	id := f.alloc(.numeric_literal, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_text, f.ctx.emit_tree.add_text(value.clone()))
	return id
}

// new_string_literal implements the emit new string literal operation.
pub fn (mut f EmitNodeFactory) new_string_literal(value string, single_quote bool) mem.NodeId {
	id := f.alloc(.string_literal, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_text, f.ctx.emit_tree.add_text(value.clone()))
	if single_quote {
		f.set_field_row(id, &ast.slot_token_flags, ast.tok_single_quote)
	}
	return id
}

// new_no_substitution_template_literal implements the emit new no substitution template literal operation.
pub fn (mut f EmitNodeFactory) new_no_substitution_template_literal(text string, raw_text string) mem.NodeId {
	id := f.alloc(.no_substitution_template_literal, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_text, f.ctx.emit_tree.add_text(text.clone()))
	f.set_field_row(id, &ast.slot_raw_text, f.ctx.emit_tree.add_text(raw_text.clone()))
	return id
}

// new_source_file implements the emit new source file operation.
pub fn (mut f EmitNodeFactory) new_source_file(statements mem.NodeListId, eof_token mem.NodeId) mem.NodeId {
	id := f.alloc(.source_file, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_statements, u32(statements))
	f.set_field_row(id, &ast.slot_end_of_file_token, u32(eof_token))
	return id
}

// new_block implements the emit new block operation.
pub fn (mut f EmitNodeFactory) new_block(statements mem.NodeListId, multi_line bool) mem.NodeId {
	bits := if multi_line { ast.nb_multi_line } else { ast.nb_none }
	id := f.alloc(.block, bits, ast.nf_none)
	f.set_field_row(id, &ast.slot_statements, u32(statements))
	return id
}

// new_empty_statement implements the emit new empty statement operation.
pub fn (mut f EmitNodeFactory) new_empty_statement() mem.NodeId {
	return f.alloc(.empty_statement, ast.nb_none, ast.nf_none)
}

// new_not_emitted_statement implements the emit new not emitted statement operation.
pub fn (mut f EmitNodeFactory) new_not_emitted_statement(original mem.NodeId) mem.NodeId {
	id := f.alloc(.not_emitted_statement, ast.nb_none, ast.nf_none)
	if original != mem.nil_node_id {
		f.ctx.set_original(id, original)
	}
	return id
}

// new_expression_statement implements the emit new expression statement operation.
pub fn (mut f EmitNodeFactory) new_expression_statement(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.expression_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_parenthesized_expression implements the emit new parenthesized expression operation.
pub fn (mut f EmitNodeFactory) new_parenthesized_expression(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.parenthesized_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_variable_declaration implements the emit new variable declaration operation.
pub fn (mut f EmitNodeFactory) new_variable_declaration(name mem.NodeId, excl mem.NodeId, type_node mem.NodeId, initializer mem.NodeId) mem.NodeId {
	id := f.alloc(.variable_declaration, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_exclamation_token, u32(excl))
	f.set_field_row(id, &ast.slot_type, u32(type_node))
	f.set_field_row(id, &ast.slot_initializer, u32(initializer))
	return id
}

// new_variable_declaration_list implements the emit new variable declaration list operation.
pub fn (mut f EmitNodeFactory) new_variable_declaration_list(declarations mem.NodeListId, flags ast.NodeFlags) mem.NodeId {
	id := f.alloc(.variable_declaration_list, ast.nb_none, flags)
	f.set_field_row(id, &ast.slot_declarations, u32(declarations))
	return id
}

// new_variable_statement implements the emit new variable statement operation.
pub fn (mut f EmitNodeFactory) new_variable_statement(modifiers mem.NodeListId, decl_list mem.NodeId) mem.NodeId {
	id := f.alloc(.variable_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_declaration_list, u32(decl_list))
	return id
}

// new_parameter_declaration implements the emit new parameter declaration operation.
pub fn (mut f EmitNodeFactory) new_parameter_declaration(modifiers mem.NodeListId, dot_dot_dot mem.NodeId, name mem.NodeId, question mem.NodeId, type_node mem.NodeId, initializer mem.NodeId) mem.NodeId {
	id := f.alloc(.parameter, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_dot_dot_dot_token, u32(dot_dot_dot))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_question_token, u32(question))
	f.set_field_row(id, &ast.slot_type, u32(type_node))
	f.set_field_row(id, &ast.slot_initializer, u32(initializer))
	return id
}

// new_function_declaration implements the emit new function declaration operation.
pub fn (mut f EmitNodeFactory) new_function_declaration(modifiers mem.NodeListId, asterisk mem.NodeId, name mem.NodeId, type_params mem.NodeListId, params mem.NodeListId, ret_type mem.NodeId, body mem.NodeId) mem.NodeId {
	id := f.alloc(.function_declaration, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_asterisk_token, u32(asterisk))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_type_parameters, u32(type_params))
	f.set_field_row(id, &ast.slot_parameters, u32(params))
	f.set_field_row(id, &ast.slot_type, u32(ret_type))
	f.set_field_row(id, &ast.slot_body, u32(body))
	return id
}

// new_function_expression implements the emit new function expression operation.
pub fn (mut f EmitNodeFactory) new_function_expression(modifiers mem.NodeListId, asterisk mem.NodeId, name mem.NodeId, type_params mem.NodeListId, params mem.NodeListId, ret_type mem.NodeId, body mem.NodeId) mem.NodeId {
	id := f.alloc(.function_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_asterisk_token, u32(asterisk))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_type_parameters, u32(type_params))
	f.set_field_row(id, &ast.slot_parameters, u32(params))
	f.set_field_row(id, &ast.slot_type, u32(ret_type))
	f.set_field_row(id, &ast.slot_body, u32(body))
	return id
}

// new_arrow_function implements the emit new arrow function operation.
pub fn (mut f EmitNodeFactory) new_arrow_function(modifiers mem.NodeListId, type_params mem.NodeListId, params mem.NodeListId, ret_type mem.NodeId, arrow_tok mem.NodeId, body mem.NodeId) mem.NodeId {
	id := f.alloc(.arrow_function, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_type_parameters, u32(type_params))
	f.set_field_row(id, &ast.slot_parameters, u32(params))
	f.set_field_row(id, &ast.slot_type, u32(ret_type))
	f.set_field_row(id, &ast.slot_equals_greater_than_token, u32(arrow_tok))
	f.set_field_row(id, &ast.slot_body, u32(body))
	return id
}

// new_class_declaration implements the emit new class declaration operation.
pub fn (mut f EmitNodeFactory) new_class_declaration(modifiers mem.NodeListId, name mem.NodeId, type_params mem.NodeListId, heritage mem.NodeListId, members mem.NodeListId) mem.NodeId {
	id := f.alloc(.class_declaration, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_type_parameters, u32(type_params))
	f.set_field_row(id, &ast.slot_heritage_clauses, u32(heritage))
	f.set_field_row(id, &ast.slot_members, u32(members))
	return id
}

// new_class_expression implements the emit new class expression operation.
pub fn (mut f EmitNodeFactory) new_class_expression(modifiers mem.NodeListId, name mem.NodeId, type_params mem.NodeListId, heritage mem.NodeListId, members mem.NodeListId) mem.NodeId {
	id := f.alloc(.class_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_type_parameters, u32(type_params))
	f.set_field_row(id, &ast.slot_heritage_clauses, u32(heritage))
	f.set_field_row(id, &ast.slot_members, u32(members))
	return id
}

// new_constructor_declaration implements the emit new constructor declaration operation.
pub fn (mut f EmitNodeFactory) new_constructor_declaration(modifiers mem.NodeListId, params mem.NodeListId, body mem.NodeId) mem.NodeId {
	id := f.alloc(.constructor, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_parameters, u32(params))
	f.set_field_row(id, &ast.slot_body, u32(body))
	return id
}

// new_property_declaration implements the emit new property declaration operation.
pub fn (mut f EmitNodeFactory) new_property_declaration(modifiers mem.NodeListId, name mem.NodeId, postfix mem.NodeId, type_node mem.NodeId, initializer mem.NodeId) mem.NodeId {
	id := f.alloc(.property_declaration, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_postfix_token, u32(postfix))
	f.set_field_row(id, &ast.slot_type, u32(type_node))
	f.set_field_row(id, &ast.slot_initializer, u32(initializer))
	return id
}

// new_method_declaration implements the emit new method declaration operation.
pub fn (mut f EmitNodeFactory) new_method_declaration(modifiers mem.NodeListId, asterisk mem.NodeId, name mem.NodeId, qtok mem.NodeId, type_params mem.NodeListId, params mem.NodeListId, ret_type mem.NodeId, body mem.NodeId) mem.NodeId {
	id := f.alloc(.method_declaration, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_asterisk_token, u32(asterisk))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_question_token, u32(qtok))
	f.set_field_row(id, &ast.slot_type_parameters, u32(type_params))
	f.set_field_row(id, &ast.slot_parameters, u32(params))
	f.set_field_row(id, &ast.slot_type, u32(ret_type))
	f.set_field_row(id, &ast.slot_body, u32(body))
	return id
}

// new_accessor_declaration implements the emit new accessor declaration operation.
pub fn (mut f EmitNodeFactory) new_accessor_declaration(kind ast.SyntaxKind, modifiers mem.NodeListId, name mem.NodeId, type_params mem.NodeListId, params mem.NodeListId, ret_type mem.NodeId, body mem.NodeId) mem.NodeId {
	id := f.alloc(kind, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_type_parameters, u32(type_params))
	f.set_field_row(id, &ast.slot_parameters, u32(params))
	f.set_field_row(id, &ast.slot_type, u32(ret_type))
	f.set_field_row(id, &ast.slot_body, u32(body))
	return id
}

// new_heritage_clause implements the emit new heritage clause operation.
pub fn (mut f EmitNodeFactory) new_heritage_clause(token ast.SyntaxKind, types mem.NodeListId) mem.NodeId {
	id := f.alloc(.heritage_clause, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_token, u32(token))
	f.set_field_row(id, &ast.slot_types, u32(types))
	return id
}

// new_expression_with_type_arguments implements the emit new expression with type arguments operation.
pub fn (mut f EmitNodeFactory) new_expression_with_type_arguments(expr mem.NodeId, type_args mem.NodeListId) mem.NodeId {
	id := f.alloc(.expression_with_type_arguments, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	f.set_field_row(id, &ast.slot_type_arguments, u32(type_args))
	return id
}

// new_binary_expression implements the emit new binary expression operation.
pub fn (mut f EmitNodeFactory) new_binary_expression(left mem.NodeId, op_kind ast.SyntaxKind, right mem.NodeId) mem.NodeId {
	op_tok := f.new_token(op_kind)
	id := f.alloc(.binary_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_left, u32(left))
	f.set_field_row(id, &ast.slot_operator_token, u32(op_tok))
	f.set_field_row(id, &ast.slot_right, u32(right))
	return id
}

// new_assignment implements the emit new assignment operation.
pub fn (mut f EmitNodeFactory) new_assignment(left mem.NodeId, right mem.NodeId) mem.NodeId {
	return f.new_binary_expression(left, .equals_token, right)
}

// new_prefix_unary_expression implements the emit new prefix unary expression operation.
pub fn (mut f EmitNodeFactory) new_prefix_unary_expression(op ast.SyntaxKind, operand mem.NodeId) mem.NodeId {
	id := f.alloc(.prefix_unary_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_operator, u32(op))
	f.set_field_row(id, &ast.slot_operand, u32(operand))
	return id
}

// new_postfix_unary_expression implements the emit new postfix unary expression operation.
pub fn (mut f EmitNodeFactory) new_postfix_unary_expression(operand mem.NodeId, op ast.SyntaxKind) mem.NodeId {
	id := f.alloc(.postfix_unary_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_operand, u32(operand))
	f.set_field_row(id, &ast.slot_operator, u32(op))
	return id
}

// new_conditional_expression implements the emit new conditional expression operation.
pub fn (mut f EmitNodeFactory) new_conditional_expression(cond mem.NodeId, when_true mem.NodeId, when_false mem.NodeId) mem.NodeId {
	qtok := f.new_token(.question_token)
	ctok := f.new_token(.colon_token)
	id := f.alloc(.conditional_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_condition, u32(cond))
	f.set_field_row(id, &ast.slot_question_token, u32(qtok))
	f.set_field_row(id, &ast.slot_when_true, u32(when_true))
	f.set_field_row(id, &ast.slot_colon_token, u32(ctok))
	f.set_field_row(id, &ast.slot_when_false, u32(when_false))
	return id
}

// new_call_expression implements the emit new call expression operation.
pub fn (mut f EmitNodeFactory) new_call_expression(expr mem.NodeId, qdot mem.NodeId, type_args mem.NodeListId, args mem.NodeListId) mem.NodeId {
	id := f.alloc(.call_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	f.set_field_row(id, &ast.slot_question_dot_token, u32(qdot))
	f.set_field_row(id, &ast.slot_type_arguments, u32(type_args))
	f.set_field_row(id, &ast.slot_arguments, u32(args))
	return id
}

// new_new_expression implements the emit new new expression operation.
pub fn (mut f EmitNodeFactory) new_new_expression(expr mem.NodeId, type_args mem.NodeListId, args mem.NodeListId) mem.NodeId {
	id := f.alloc(.new_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	f.set_field_row(id, &ast.slot_type_arguments, u32(type_args))
	f.set_field_row(id, &ast.slot_arguments, u32(args))
	return id
}

// new_property_access_expression implements the emit new property access expression operation.
pub fn (mut f EmitNodeFactory) new_property_access_expression(expr mem.NodeId, name mem.NodeId) mem.NodeId {
	id := f.alloc(.property_access_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	f.set_field_row(id, &ast.slot_name, u32(name))
	return id
}

// new_property_access_str implements the emit new property access str operation.
pub fn (mut f EmitNodeFactory) new_property_access_str(expr mem.NodeId, prop string) mem.NodeId {
	return f.new_property_access_expression(expr, f.new_identifier(prop))
}

// new_element_access_expression implements the emit new element access expression operation.
pub fn (mut f EmitNodeFactory) new_element_access_expression(expr mem.NodeId, arg mem.NodeId) mem.NodeId {
	id := f.alloc(.element_access_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	f.set_field_row(id, &ast.slot_argument_expression, u32(arg))
	return id
}

// new_array_literal_expression implements the emit new array literal expression operation.
pub fn (mut f EmitNodeFactory) new_array_literal_expression(elements mem.NodeListId, multi_line bool) mem.NodeId {
	bits := if multi_line { ast.nb_multi_line } else { ast.nb_none }
	id := f.alloc(.array_literal_expression, bits, ast.nf_none)
	f.set_field_row(id, &ast.slot_elements, u32(elements))
	return id
}

// new_object_literal_expression implements the emit new object literal expression operation.
pub fn (mut f EmitNodeFactory) new_object_literal_expression(properties mem.NodeListId, multi_line bool) mem.NodeId {
	bits := if multi_line { ast.nb_multi_line } else { ast.nb_none }
	id := f.alloc(.object_literal_expression, bits, ast.nf_none)
	f.set_field_row(id, &ast.slot_properties, u32(properties))
	return id
}

// new_property_assignment implements the emit new property assignment operation.
pub fn (mut f EmitNodeFactory) new_property_assignment(name mem.NodeId, initializer mem.NodeId) mem.NodeId {
	id := f.alloc(.property_assignment, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_initializer, u32(initializer))
	return id
}

// new_shorthand_property_assignment implements the emit new shorthand property assignment operation.
pub fn (mut f EmitNodeFactory) new_shorthand_property_assignment(name mem.NodeId, obj_init mem.NodeId) mem.NodeId {
	id := f.alloc(.shorthand_property_assignment, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_object_assignment_initializer, u32(obj_init))
	return id
}

// new_spread_assignment implements the emit new spread assignment operation.
pub fn (mut f EmitNodeFactory) new_spread_assignment(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.spread_assignment, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_spread_element implements the emit new spread element operation.
pub fn (mut f EmitNodeFactory) new_spread_element(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.spread_element, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_computed_property_name implements the emit new computed property name operation.
pub fn (mut f EmitNodeFactory) new_computed_property_name(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.computed_property_name, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_qualified_name implements the emit new qualified name operation.
pub fn (mut f EmitNodeFactory) new_qualified_name(left mem.NodeId, right mem.NodeId) mem.NodeId {
	id := f.alloc(.qualified_name, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_left, u32(left))
	f.set_field_row(id, &ast.slot_right, u32(right))
	return id
}

// new_return_statement implements the emit new return statement operation.
pub fn (mut f EmitNodeFactory) new_return_statement(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.return_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_throw_statement implements the emit new throw statement operation.
pub fn (mut f EmitNodeFactory) new_throw_statement(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.throw_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_if_statement implements the emit new if statement operation.
pub fn (mut f EmitNodeFactory) new_if_statement(cond mem.NodeId, then_stmt mem.NodeId, else_stmt mem.NodeId) mem.NodeId {
	id := f.alloc(.if_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(cond))
	f.set_field_row(id, &ast.slot_then_statement, u32(then_stmt))
	f.set_field_row(id, &ast.slot_else_statement, u32(else_stmt))
	return id
}

// new_while_statement implements the emit new while statement operation.
pub fn (mut f EmitNodeFactory) new_while_statement(cond mem.NodeId, stmt mem.NodeId) mem.NodeId {
	id := f.alloc(.while_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(cond))
	f.set_field_row(id, &ast.slot_statement, u32(stmt))
	return id
}

// new_do_statement implements the emit new do statement operation.
pub fn (mut f EmitNodeFactory) new_do_statement(stmt mem.NodeId, cond mem.NodeId) mem.NodeId {
	id := f.alloc(.do_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_statement, u32(stmt))
	f.set_field_row(id, &ast.slot_expression, u32(cond))
	return id
}

// new_for_statement implements the emit new for statement operation.
pub fn (mut f EmitNodeFactory) new_for_statement(init mem.NodeId, cond mem.NodeId, incr mem.NodeId, stmt mem.NodeId) mem.NodeId {
	id := f.alloc(.for_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_initializer, u32(init))
	f.set_field_row(id, &ast.slot_condition, u32(cond))
	f.set_field_row(id, &ast.slot_incrementor, u32(incr))
	f.set_field_row(id, &ast.slot_statement, u32(stmt))
	return id
}

// new_for_in_statement implements the emit new for in statement operation.
pub fn (mut f EmitNodeFactory) new_for_in_statement(init mem.NodeId, expr mem.NodeId, stmt mem.NodeId) mem.NodeId {
	id := f.alloc(.for_in_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_initializer, u32(init))
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	f.set_field_row(id, &ast.slot_statement, u32(stmt))
	return id
}

// new_for_of_statement implements the emit new for of statement operation.
pub fn (mut f EmitNodeFactory) new_for_of_statement(await_mod mem.NodeId, init mem.NodeId, expr mem.NodeId, stmt mem.NodeId) mem.NodeId {
	id := f.alloc(.for_of_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_await_modifier, u32(await_mod))
	f.set_field_row(id, &ast.slot_initializer, u32(init))
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	f.set_field_row(id, &ast.slot_statement, u32(stmt))
	return id
}

// new_try_statement implements the emit new try statement operation.
pub fn (mut f EmitNodeFactory) new_try_statement(try_block mem.NodeId, catch_clause mem.NodeId, finally_block mem.NodeId) mem.NodeId {
	id := f.alloc(.try_statement, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_try_block, u32(try_block))
	f.set_field_row(id, &ast.slot_catch_clause, u32(catch_clause))
	f.set_field_row(id, &ast.slot_finally_block, u32(finally_block))
	return id
}

// new_catch_clause implements the emit new catch clause operation.
pub fn (mut f EmitNodeFactory) new_catch_clause(var_decl mem.NodeId, blk mem.NodeId) mem.NodeId {
	id := f.alloc(.catch_clause, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_variable_declaration, u32(var_decl))
	f.set_field_row(id, &ast.slot_block, u32(blk))
	return id
}

// new_void_zero_expression implements the emit new void zero expression operation.
pub fn (mut f EmitNodeFactory) new_void_zero_expression() mem.NodeId {
	id := f.alloc(.void_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(f.new_numeric_literal('0')))
	return id
}

// new_void_expression implements the emit new void expression operation.
pub fn (mut f EmitNodeFactory) new_void_expression(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.void_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_await_expression implements the emit new await expression operation.
pub fn (mut f EmitNodeFactory) new_await_expression(expr mem.NodeId) mem.NodeId {
	id := f.alloc(.await_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_yield_expression implements the emit new yield expression operation.
pub fn (mut f EmitNodeFactory) new_yield_expression(asterisk mem.NodeId, expr mem.NodeId) mem.NodeId {
	id := f.alloc(.yield_expression, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_asterisk_token, u32(asterisk))
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_import_declaration implements the emit new import declaration operation.
pub fn (mut f EmitNodeFactory) new_import_declaration(modifiers mem.NodeListId, import_clause mem.NodeId, module_specifier mem.NodeId, attrs mem.NodeId) mem.NodeId {
	id := f.alloc(.import_declaration, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_import_clause, u32(import_clause))
	f.set_field_row(id, &ast.slot_module_specifier, u32(module_specifier))
	f.set_field_row(id, &ast.slot_attributes, u32(attrs))
	return id
}

// new_import_clause implements the emit new import clause operation.
pub fn (mut f EmitNodeFactory) new_import_clause(phase_mod ast.SyntaxKind, name mem.NodeId, named_bindings mem.NodeId) mem.NodeId {
	id := f.alloc(.import_clause, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_phase_modifier, u32(phase_mod))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_named_bindings, u32(named_bindings))
	return id
}

// new_named_imports implements the emit new named imports operation.
pub fn (mut f EmitNodeFactory) new_named_imports(elements mem.NodeListId) mem.NodeId {
	id := f.alloc(.named_imports, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_elements, u32(elements))
	return id
}

// new_import_specifier implements the emit new import specifier operation.
pub fn (mut f EmitNodeFactory) new_import_specifier(is_type_only bool, prop_name mem.NodeId, name mem.NodeId) mem.NodeId {
	bits := if is_type_only { ast.nb_is_type_only } else { ast.nb_none }
	id := f.alloc(.import_specifier, bits, ast.nf_none)
	f.set_field_row(id, &ast.slot_property_name, u32(prop_name))
	f.set_field_row(id, &ast.slot_name, u32(name))
	return id
}

// new_export_declaration implements the emit new export declaration operation.
pub fn (mut f EmitNodeFactory) new_export_declaration(modifiers mem.NodeListId, is_type_only bool, export_clause mem.NodeId, module_specifier mem.NodeId, attrs mem.NodeId) mem.NodeId {
	bits := if is_type_only { ast.nb_is_type_only } else { ast.nb_none }
	id := f.alloc(.export_declaration, bits, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_export_clause, u32(export_clause))
	f.set_field_row(id, &ast.slot_module_specifier, u32(module_specifier))
	f.set_field_row(id, &ast.slot_attributes, u32(attrs))
	return id
}

// new_named_exports implements the emit new named exports operation.
pub fn (mut f EmitNodeFactory) new_named_exports(elements mem.NodeListId) mem.NodeId {
	id := f.alloc(.named_exports, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_elements, u32(elements))
	return id
}

// new_export_specifier implements the emit new export specifier operation.
pub fn (mut f EmitNodeFactory) new_export_specifier(is_type_only bool, prop_name mem.NodeId, name mem.NodeId) mem.NodeId {
	bits := if is_type_only { ast.nb_is_type_only } else { ast.nb_none }
	id := f.alloc(.export_specifier, bits, ast.nf_none)
	f.set_field_row(id, &ast.slot_property_name, u32(prop_name))
	f.set_field_row(id, &ast.slot_name, u32(name))
	return id
}

// new_export_assignment implements the emit new export assignment operation.
pub fn (mut f EmitNodeFactory) new_export_assignment(modifiers mem.NodeListId, is_export_equals bool, expr mem.NodeId) mem.NodeId {
	bits := if is_export_equals { ast.nb_is_export_equals } else { ast.nb_none }
	id := f.alloc(.export_assignment, bits, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_expression, u32(expr))
	return id
}

// new_require_call implements the emit new require call operation.
pub fn (mut f EmitNodeFactory) new_require_call(specifier string) mem.NodeId {
	req := f.new_identifier('require')
	arg := f.new_string_literal(specifier, false)
	return f.new_call_expression(req, mem.nil_node_id, mem.nil_node_list_id, f.new_node_list([
		arg,
	]))
}

// new_keyword_type_node creates a synthetic keyword type AST node for .d.ts / isolatedDeclarations emit.
pub fn (mut f EmitNodeFactory) new_keyword_type_node(kind ast.SyntaxKind) mem.NodeId {
	return f.new_token(kind)
}

// new_type_reference_node implements the emit new type reference node operation.
pub fn (mut f EmitNodeFactory) new_type_reference_node(type_name mem.NodeId, type_args mem.NodeListId) mem.NodeId {
	id := f.alloc(.type_reference, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_type_name, u32(type_name))
	f.set_field_row(id, &ast.slot_type_arguments, u32(type_args))
	return id
}

// new_import_type_node implements the emit new import type node operation.
pub fn (mut f EmitNodeFactory) new_import_type_node(is_type_of bool, arg mem.NodeId, attrs mem.NodeId, qual mem.NodeId, type_args mem.NodeListId) mem.NodeId {
	bits := if is_type_of { ast.nb_is_type_of } else { ast.nb_none }
	id := f.alloc(.import_type, bits, ast.nf_none)
	f.set_field_row(id, &ast.slot_argument, u32(arg))
	f.set_field_row(id, &ast.slot_attributes, u32(attrs))
	f.set_field_row(id, &ast.slot_qualifier, u32(qual))
	f.set_field_row(id, &ast.slot_type_arguments, u32(type_args))
	return id
}

// new_literal_type_node implements the emit new literal type node operation.
pub fn (mut f EmitNodeFactory) new_literal_type_node(lit mem.NodeId) mem.NodeId {
	id := f.alloc(.literal_type, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_literal, u32(lit))
	return id
}

// new_array_type_node implements the emit new array type node operation.
pub fn (mut f EmitNodeFactory) new_array_type_node(elem_type mem.NodeId) mem.NodeId {
	id := f.alloc(.array_type, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_element_type, u32(elem_type))
	return id
}

// new_tuple_type_node implements the emit new tuple type node operation.
pub fn (mut f EmitNodeFactory) new_tuple_type_node(elements mem.NodeListId) mem.NodeId {
	id := f.alloc(.tuple_type, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_elements, u32(elements))
	return id
}

// new_union_type_node implements the emit new union type node operation.
pub fn (mut f EmitNodeFactory) new_union_type_node(types mem.NodeListId) mem.NodeId {
	id := f.alloc(.union_type, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_types, u32(types))
	return id
}

// new_type_literal_node implements the emit new type literal node operation.
pub fn (mut f EmitNodeFactory) new_type_literal_node(members mem.NodeListId) mem.NodeId {
	id := f.alloc(.type_literal, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_members, u32(members))
	return id
}

// new_property_signature implements the emit new property signature operation.
pub fn (mut f EmitNodeFactory) new_property_signature(modifiers mem.NodeListId, name mem.NodeId, qtok mem.NodeId, type_node mem.NodeId) mem.NodeId {
	id := f.alloc(.property_signature, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_modifiers, u32(modifiers))
	f.set_field_row(id, &ast.slot_name, u32(name))
	f.set_field_row(id, &ast.slot_postfix_token, u32(qtok))
	f.set_field_row(id, &ast.slot_type, u32(type_node))
	return id
}

// new_function_type_node implements the emit new function type node operation.
pub fn (mut f EmitNodeFactory) new_function_type_node(type_params mem.NodeListId, params mem.NodeListId, ret_type mem.NodeId) mem.NodeId {
	id := f.alloc(.function_type, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_type_parameters, u32(type_params))
	f.set_field_row(id, &ast.slot_parameters, u32(params))
	f.set_field_row(id, &ast.slot_type, u32(ret_type))
	return id
}

// new_type_operator_node implements the emit new type operator node operation.
pub fn (mut f EmitNodeFactory) new_type_operator_node(op ast.SyntaxKind, type_node mem.NodeId) mem.NodeId {
	id := f.alloc(.type_operator, ast.nb_none, ast.nf_none)
	f.set_field_row(id, &ast.slot_operator, u32(op))
	f.set_field_row(id, &ast.slot_type, u32(type_node))
	return id
}

// new_verbatim_node implements the emit new verbatim node operation.
pub fn (mut f EmitNodeFactory) new_verbatim_node(text string) mem.NodeId {
	id := f.alloc(.synthetic_expression, ast.nb_none, ast.nf_none)
	f.ctx.set_raw_verbatim_text(id, text)
	return id
}
