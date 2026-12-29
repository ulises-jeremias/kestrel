module emit

import ast
import diag
import mem
import module as tsmod

pub struct TransformOptions {
pub mut:
	compiler_options tsmod.CompilerOptions
	target           tsmod.ScriptTarget = .esnext
	module_kind      tsmod.ModuleKind   = .esnext
	jsx              tsmod.JsxEmit      = .none_
	source_file_path string
	is_declaration   bool
	diagnostics      []diag.Diagnostic
}

// new_transform_options implements the emit new transform options operation.
pub fn new_transform_options(opts &tsmod.CompilerOptions, file_path string) TransformOptions {
	return TransformOptions{
		compiler_options: opts.clone()
		target:           opts.get_emit_script_target()
		module_kind:      opts.get_emit_module_kind()
		jsx:              opts.jsx
		source_file_path: file_path
	}
}

pub type NodeVisitorFn = fn (mem.NodeId) mem.NodeId

pub type NodeVisitorCtxFn = fn (voidptr, mem.NodeId) mem.NodeId

// visit_node_list visits every element in a NodeListId using `visit_fn`.
// If no elements change, returns the original `list_id` (zero allocation).
@[direct_array_access]
pub fn visit_node_list(mut ctx EmitContext, list_id mem.NodeListId, visit_fn NodeVisitorFn) mem.NodeListId {
	if list_id <= mem.empty_node_list_id {
		return list_id
	}
	n := ctx.list_len(list_id)
	if n == 0 {
		return list_id
	}
	mut changed := false
	mut out := []mem.NodeId{}
	for i in 0 .. n {
		item := ctx.list_at(list_id, i)
		next := visit_fn(item)
		if !changed {
			if next != item {
				changed = true
				out = []mem.NodeId{cap: n}
				for j in 0 .. i {
					out << ctx.list_at(list_id, j)
				}
				if next != mem.nil_node_id {
					out << next
				}
			}
		} else if next != mem.nil_node_id {
			out << next
		}
	}
	if !changed {
		return list_id
	}
	mflags := ctx.list_modifier_flags(list_id)
	if mflags != ast.mf_none {
		mut new_mflags := ast.mf_none
		for nid in out {
			new_mflags |= ast.modifier_to_flag(ctx.kind(nid))
		}
		return tag_list(ctx.emit_tree.alloc_list(out, -1, -1, new_mflags))
	}
	return tag_list(ctx.emit_tree.alloc_list(out, -1, -1, ast.mf_none))
}

// visit_node_list_ctx visits every element in a NodeListId using `visit_fn(state, item)`
// without closure trampoline allocations and without allocating an output slice when unchanged.
@[direct_array_access]
pub fn visit_node_list_ctx(mut ctx EmitContext, list_id mem.NodeListId, state voidptr, visit_fn NodeVisitorCtxFn) mem.NodeListId {
	if list_id <= mem.empty_node_list_id {
		return list_id
	}
	n := ctx.list_len(list_id)
	if n == 0 {
		return list_id
	}
	mut changed := false
	mut out := []mem.NodeId{}
	for i in 0 .. n {
		item := ctx.list_at(list_id, i)
		next := visit_fn(state, item)
		if !changed {
			if next != item {
				changed = true
				out = []mem.NodeId{cap: n}
				for j in 0 .. i {
					out << ctx.list_at(list_id, j)
				}
				if next != mem.nil_node_id {
					out << next
				}
			}
		} else if next != mem.nil_node_id {
			out << next
		}
	}
	if !changed {
		return list_id
	}
	mflags := ctx.list_modifier_flags(list_id)
	if mflags != ast.mf_none {
		mut new_mflags := ast.mf_none
		for nid in out {
			new_mflags |= ast.modifier_to_flag(ctx.kind(nid))
		}
		return tag_list(ctx.emit_tree.alloc_list(out, -1, -1, new_mflags))
	}
	return tag_list(ctx.emit_tree.alloc_list(out, -1, -1, ast.mf_none))
}

// visit_each_child visits all child slots of `node` using `ast.class_walk`.
// If no children change, returns `node` unchanged (zero allocation).
// Otherwise allocates a fresh node in `ctx.emit_tree` without touching `ctx.source_tree`.
@[direct_array_access]
pub fn visit_each_child(mut ctx EmitContext, node mem.NodeId, visit_fn NodeVisitorFn) mem.NodeId {
	if node == mem.nil_node_id {
		return mem.nil_node_id
	}
	tree := ctx.tree_for_node(node) or { return node }
	raw := raw_node_id(node)
	cls := tree.class(raw)
	mut walk := ast.class_walk[cls]
	if walk == 0 {
		return node
	}
	scount := int(ast.class_slots[cls])
	mut stack_slots := [16]u32{}
	mut heap_slots := if scount > 16 { []u32{len: scount} } else { []u32{} }
	mut changed := false
	for slot_idx := 0; slot_idx < scount; slot_idx++ {
		val := tree.slot(raw, slot_idx)
		code := u8(walk & 0xf)
		mut next_val := val
		if code == ast.walk_stop || val == 0 {
			next_val = val
		} else if code == ast.walk_node_list || code == ast.walk_modifier_list
			|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
			old_list := mem.NodeListId(val)
			new_list := visit_node_list(mut ctx, old_list, visit_fn)
			if new_list != old_list {
				changed = true
			}
			next_val = u32(new_list)
		} else {
			old_child := mem.NodeId(val)
			new_child := visit_fn(old_child)
			if new_child != old_child {
				changed = true
			}
			next_val = u32(new_child)
		}
		if scount <= 16 {
			stack_slots[slot_idx] = next_val
		} else {
			heap_slots[slot_idx] = next_val
		}
		walk >>= 4
	}
	if !changed {
		return node
	}
	kind := tree.kind(raw)
	bits := tree.bits(raw)
	flags := tree.flags(raw) | ast.nf_synthesized
	new_raw := ctx.emit_tree.alloc_node_with_class(kind, cls, bits, flags, -1, -1)
	if scount <= 16 {
		for slot_idx in 0 .. scount {
			ctx.emit_tree.set_slot(new_raw, slot_idx, stack_slots[slot_idx])
		}
	} else {
		for slot_idx in 0 .. scount {
			ctx.emit_tree.set_slot(new_raw, slot_idx, heap_slots[slot_idx])
		}
	}
	new_id := tag_node(new_raw)
	ctx.set_original(new_id, node)
	return new_id
}

// visit_each_child_ctx visits all child slots of `node` using `visit_fn(state, child)`
// without closure trampoline allocations or heap slot scratch arrays.
@[direct_array_access]
pub fn visit_each_child_ctx(mut ctx EmitContext, node mem.NodeId, state voidptr, visit_fn NodeVisitorCtxFn) mem.NodeId {
	if node == mem.nil_node_id {
		return mem.nil_node_id
	}
	tree := ctx.tree_for_node(node) or { return node }
	raw := raw_node_id(node)
	cls := tree.class(raw)
	mut walk := ast.class_walk[cls]
	if walk == 0 {
		return node
	}
	scount := int(ast.class_slots[cls])
	mut stack_slots := [16]u32{}
	mut heap_slots := if scount > 16 { []u32{len: scount} } else { []u32{} }
	mut changed := false
	for slot_idx := 0; slot_idx < scount; slot_idx++ {
		val := tree.slot(raw, slot_idx)
		code := u8(walk & 0xf)
		mut next_val := val
		if code == ast.walk_stop || val == 0 {
			next_val = val
		} else if code == ast.walk_node_list || code == ast.walk_modifier_list
			|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
			old_list := mem.NodeListId(val)
			new_list := visit_node_list_ctx(mut ctx, old_list, state, visit_fn)
			if new_list != old_list {
				changed = true
			}
			next_val = u32(new_list)
		} else {
			old_child := mem.NodeId(val)
			new_child := visit_fn(state, old_child)
			if new_child != old_child {
				changed = true
			}
			next_val = u32(new_child)
		}
		if scount <= 16 {
			stack_slots[slot_idx] = next_val
		} else {
			heap_slots[slot_idx] = next_val
		}
		walk >>= 4
	}
	if !changed {
		return node
	}
	kind := tree.kind(raw)
	bits := tree.bits(raw)
	flags := tree.flags(raw) | ast.nf_synthesized
	new_raw := ctx.emit_tree.alloc_node_with_class(kind, cls, bits, flags, -1, -1)
	if scount <= 16 {
		for slot_idx in 0 .. scount {
			ctx.emit_tree.set_slot(new_raw, slot_idx, stack_slots[slot_idx])
		}
	} else {
		for slot_idx in 0 .. scount {
			ctx.emit_tree.set_slot(new_raw, slot_idx, heap_slots[slot_idx])
		}
	}
	new_id := tag_node(new_raw)
	ctx.set_original(new_id, node)
	return new_id
}

// ── Shared Transformer Helpers ────────────────────────────────────────────────

// strip_modifiers removes all modifiers matching `remove_mask` from `mods`.
pub fn strip_modifiers(mut ctx EmitContext, mods mem.NodeListId, remove_mask ast.ModifierFlags) mem.NodeListId {
	if mods <= mem.empty_node_list_id {
		return mods
	}
	if (ctx.list_modifier_flags(mods) & remove_mask) == 0 {
		return mods
	}
	items := ctx.list_slice(mods)
	mut kept := []mem.NodeId{cap: items.len}
	mut new_mflags := ast.mf_none
	for m in items {
		k := ctx.kind(m)
		mf := ast.modifier_to_flag(k)
		if (mf & remove_mask) == 0 {
			kept << m
			new_mflags |= mf
		}
	}
	if kept.len == 0 {
		return mem.empty_node_list_id
	}
	return tag_list(ctx.emit_tree.alloc_list(kept, -1, -1, new_mflags))
}

// filter_decorators implements the emit filter decorators operation.
pub fn filter_decorators(mut ctx EmitContext, mods mem.NodeListId) ([]mem.NodeId, mem.NodeListId) {
	if mods <= mem.empty_node_list_id {
		return []mem.NodeId{}, mods
	}
	items := ctx.list_slice(mods)
	mut decs := []mem.NodeId{}
	mut rest := []mem.NodeId{cap: items.len}
	mut rest_flags := ast.mf_none
	for m in items {
		if ctx.kind(m) == .decorator {
			decs << m
		} else {
			rest << m
			rest_flags |= ast.modifier_to_flag(ctx.kind(m))
		}
	}
	if decs.len == 0 {
		return decs, mods
	}
	new_mods := if rest.len == 0 {
		mem.empty_node_list_id
	} else {
		tag_list(ctx.emit_tree.alloc_list(rest, -1, -1, rest_flags))
	}
	return decs, new_mods
}

// make_modifiers_from_flags implements the emit make modifiers from flags operation.
pub fn make_modifiers_from_flags(mut f EmitNodeFactory, flags ast.ModifierFlags) mem.NodeListId {
	mut nodes := []mem.NodeId{}
	if (flags & ast.mf_export) != 0 {
		nodes << f.new_token(.export_keyword)
	}
	if (flags & ast.mf_default) != 0 {
		nodes << f.new_token(.default_keyword)
	}
	if (flags & ast.mf_ambient) != 0 {
		nodes << f.new_token(.declare_keyword)
	}
	if (flags & ast.mf_abstract) != 0 {
		nodes << f.new_token(.abstract_keyword)
	}
	if (flags & ast.mf_public) != 0 {
		nodes << f.new_token(.public_keyword)
	}
	if (flags & ast.mf_protected) != 0 {
		nodes << f.new_token(.protected_keyword)
	}
	if (flags & ast.mf_private) != 0 {
		nodes << f.new_token(.private_keyword)
	}
	if (flags & ast.mf_static) != 0 {
		nodes << f.new_token(.static_keyword)
	}
	if (flags & ast.mf_readonly) != 0 {
		nodes << f.new_token(.readonly_keyword)
	}
	if (flags & ast.mf_accessor) != 0 {
		nodes << f.new_token(.accessor_keyword)
	}
	if (flags & ast.mf_async) != 0 {
		nodes << f.new_token(.async_keyword)
	}
	return f.new_modifier_list(nodes)
}

// clone_node_with_new_modifiers implements the emit clone node with new modifiers operation.
pub fn clone_node_with_new_modifiers(mut ctx EmitContext, node mem.NodeId, new_mods mem.NodeListId) mem.NodeId {
	tree := ctx.tree_for_node(node) or { return node }
	raw := raw_node_id(node)
	cls := tree.class(raw)
	mod_slot := int(ast.slot_modifiers[cls])
	if mod_slot < 0 {
		return node
	}
	scount := int(ast.class_slots[cls])
	kind := tree.kind(raw)
	bits := tree.bits(raw)
	flags := tree.flags(raw) | ast.nf_synthesized
	new_raw := ctx.emit_tree.alloc_node_with_class(kind, cls, bits, flags, -1, -1)
	for i in 0 .. scount {
		val := if i == mod_slot { u32(new_mods) } else { tree.slot(raw, i) }
		ctx.emit_tree.set_slot(new_raw, i, val)
	}
	new_id := tag_node(new_raw)
	ctx.set_original(new_id, node)
	return new_id
}

// clone_node_setting_slot implements the emit clone node setting slot operation.
pub fn clone_node_setting_slot(mut ctx EmitContext, node mem.NodeId, slot_row []i8, new_val u32) mem.NodeId {
	tree := ctx.tree_for_node(node) or { return node }
	raw := raw_node_id(node)
	cls := tree.class(raw)
	target_slot := int(slot_row[cls])
	if target_slot < 0 {
		return node
	}
	scount := int(ast.class_slots[cls])
	kind := tree.kind(raw)
	bits := tree.bits(raw)
	flags := tree.flags(raw) | ast.nf_synthesized
	new_raw := ctx.emit_tree.alloc_node_with_class(kind, cls, bits, flags, -1, -1)
	for i in 0 .. scount {
		val := if i == target_slot { new_val } else { tree.slot(raw, i) }
		ctx.emit_tree.set_slot(new_raw, i, val)
	}
	new_id := tag_node(new_raw)
	ctx.set_original(new_id, node)
	return new_id
}

// clone_node_setting_slot_row implements the emit clone node setting slot row operation.
pub fn clone_node_setting_slot_row(mut ctx EmitContext, node mem.NodeId, slot_row &[113]i8, new_val u32) mem.NodeId {
	tree := ctx.tree_for_node(node) or { return node }
	raw := raw_node_id(node)
	cls := tree.class(raw)
	target_slot := int(unsafe { slot_row[cls] })
	if target_slot < 0 {
		return node
	}
	scount := int(ast.class_slots[cls])
	kind := tree.kind(raw)
	bits := tree.bits(raw)
	flags := tree.flags(raw) | ast.nf_synthesized
	new_raw := ctx.emit_tree.alloc_node_with_class(kind, cls, bits, flags, -1, -1)
	for i in 0 .. scount {
		val := if i == target_slot { new_val } else { tree.slot(raw, i) }
		ctx.emit_tree.set_slot(new_raw, i, val)
	}
	new_id := tag_node(new_raw)
	ctx.set_original(new_id, node)
	return new_id
}

// ── Top-level Transformer Pipelines ───────────────────────────────────────────

// run_script_transformers runs the JS/JSX/ES/module transformer pipeline on `root`.
pub fn run_script_transformers(mut ctx EmitContext, root mem.NodeId, resolver EmitResolver, mut opts TransformOptions) mem.NodeId {
	if root == mem.nil_node_id {
		return root
	}
	mut cur := root
	// 1. TypeScript erasure + enum + namespace + parameter properties + import/export type elision
	cur = transform_typescript(mut ctx, cur, resolver, opts)
	// 2. JSX transformation (react, react-jsx, react-jsxdev, preserve, react-native)
	if opts.jsx != .none_ {
		cur = transform_jsx(mut ctx, cur, resolver, opts)
	}
	// 3. ES target downleveling (using, decorators, static blocks, class fields, optional chaining, nullish coalescing, async/await, etc.)
	cur = transform_es(mut ctx, cur, resolver, opts)
	// 4. Module transformation (CommonJS, ESM, Node16/NodeNext, rewriteRelativeImportExtensions)
	cur = transform_module(mut ctx, cur, resolver, opts)
	return cur
}

// run_declaration_transformers implements the emit run declaration transformers operation.
pub fn run_declaration_transformers(mut ctx EmitContext, root mem.NodeId, resolver EmitResolver, mut opts TransformOptions) mem.NodeId {
	if root == mem.nil_node_id {
		return root
	}
	return transform_declarations(mut ctx, root, resolver, mut opts)
}
