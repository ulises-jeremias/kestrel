module checker

import ast
import binder
import mem

struct JsxCtxPropSlot {
mut:
	props_ty u32
	atom     u32
	ctx_ty   u32
	hit      u32
}

struct JsxAttrPassSlot {
mut:
	target_props u32
	atom         u32
	s_ty         u32
	ok           u32
}

struct JsxAttrAcceptSlot {
mut:
	target_props u32
	atom         u32
	prop_type    u32
	bits         u32
}

const jsx_attr_acc_exists = u8(1)
const jsx_attr_acc_opt = u8(2)
const jsx_attr_acc_str = u8(4)
const jsx_attr_acc_num = u8(8)
const jsx_attr_acc_bool = u8(16)
const jsx_attr_acc_any = u8(32)

const jsx_tpl_valid = u16(1)
const jsx_tpl_has_tp = u16(2)
const jsx_tpl_is_ctor = u16(4)
const jsx_tpl_multi_overloads = u16(8)
const jsx_tpl_direct_attrs_ok = u16(16)
const jsx_tpl_has_req_prop = u16(32)
const jsx_tpl_empty_props_ok = u16(64)
const jsx_tpl_has_children_prop = u16(128)

// Disjoint high-byte prefixes inside SharedSymbolCache.builtin_tp_shards
// (existing symbol keys have top 32 bits == 0).
const jsx_l2_tag_comp_props = u64(0x10) << 56
const jsx_l2_tag_intrinsic = u64(0x11) << 56
const jsx_l2_tag_managed = u64(0x12) << 56
const jsx_l2_tag_ctx_prop = u64(0x13) << 56
const jsx_l2_tag_merged = u64(0x14) << 56
const jsx_l2_tag_lma = u64(0x15) << 56
const jsx_l2_id_limit = u32(1) << 28
const jsx_l2_lma_is_js = u64(1) << 54
const jsx_l2_lma_id_limit = u32(1) << 27

const jsx_lma_memo_is_js = u32(1)
const jsx_lma_memo_seen = u32(2)
const jsx_lma_memo_repeats = u32(4)
const jsx_lma_memo_std_skip = u32(8)

const jsx_plan_valid = u16(1)
const jsx_plan_usable = u16(2)
const jsx_plan_is_union = u16(4)
const jsx_plan_has_zero = u16(8)
const jsx_plan_has_unit_props = u16(16)
const jsx_plan_direct_ok = u16(32)
const jsx_plan_all_atoms = u16(64)

struct JsxPlanPropEntry {
mut:
	atom    u32
	prop_ty u32
}

struct JsxInferPlanSlot {
mut:
	raw_props_type  u32
	sfc_sig_id      u32
	jsx_opts_bits   u32
	flags           u16
	tp_len          u8
	tp_atoms_start  u16
	tp_atoms_len    u16
	direct_start    u16
	direct_len      u16
	tp_atoms_bloom  u64
	zero_props_type u32
	zero_mapper     u32
	zero_inferred   [8]u32
}

struct JsxInferMemoSlot {
mut:
	key_hash        u64
	uninferred_mask u64
	raw_props_type  u32
	sfc_sig_id      u32
	obj_flags       u32
	jsx_opts_bits   u32
	opt_mask        u32
	props_type      u32
	mapper          u32
	inferred        [8]u32
	props_start     u16
	props_len       u8
	tp_len          u8
	valid           u8
	is_projected    u8
}

struct JsxLmaMemoSlot {
mut:
	ns_sym     u32
	tag_ty     u32
	raw_props  u32
	result_ty  u32
	inst_delta u32
	rel_delta  u32
	meta       u32
}

@[inline]
fn (c &Checker) can_read_jsx_l2() bool {
	return c.store.shared && !isnil(c.shared_sym_types)
		&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
		&& c.resolving_type_nodes.count() == 0 && c.instantiation_depth == 0
		&& c.infer_depth == 0
}

@[inline]
fn (c &Checker) jsx_l2_get(key u64) ?u64 {
	sh := int((key ^ (key >> 17) ^ (key >> 33)) & 15)
	mut shard := unsafe { &c.shared_sym_types.builtin_tp_shards[sh] }
	shard.mu.rlock()
	val := shard.m.get(key)
	shard.mu.runlock()
	return val
}

@[inline]
fn (mut c Checker) jsx_l2_put(key u64, val u64) {
	sh := int((key ^ (key >> 17) ^ (key >> 33)) & 15)
	mut shard := unsafe { &c.shared_sym_types.builtin_tp_shards[sh] }
	shard.mu.@lock()
	shard.m.set(key, val)
	shard.mu.unlock()
}

struct JsxCompTemplateSlot {
mut:
	targs_hash         u64
	tag_ty             u32
	targ0              u32
	targ1              u32
	targ2              u32
	targ3              u32
	jsx_ns_sym         u32
	jsx_opts_bits      u32
	raw_props_type     u32
	managed_props_type u32
	managed_tm_id      u32
	sfc_sig_id         u32
	children_prop_atom u32
	result_type        u32
	flags              u16
	ta_len             u8
}

struct JsxIntrinsicTemplateSlot {
mut:
	intrinsic_elems    u32
	tag_atom           u32
	jsx_ns_sym         u32
	jsx_opts_bits      u32
	raw_props_type     u32
	managed_props_type u32
	managed_tm_id      u32
	children_prop_atom u32
	result_type        u32
	flags              u16
}

pub struct JsxGenericInferMemo {
mut:
	infer_plans           [64]JsxInferPlanSlot
	plan_atoms            [2048]u32
	plan_direct_props     [512]JsxPlanPropEntry
	infer_memo            [128]JsxInferMemoSlot
	infer_memo_props      [1024]u64
	plan_atoms_used       u32
	plan_direct_used      u32
	infer_memo_props_used u32
	plan_gen              u32
}

pub struct JsxManagedMemo {
mut:
	ctx_props           [2048]JsxCtxPropSlot
	attr_pass           [1024]JsxAttrPassSlot
	attr_accept         [1024]JsxAttrAcceptSlot
	comp_templates      [4096]JsxCompTemplateSlot
	intrinsic_templates [512]JsxIntrinsicTemplateSlot
	lma_memo            [2048]JsxLmaMemoSlot
	tag_managed_memo    [1024]u64
	generic_infer       &JsxGenericInferMemo = unsafe { nil }
}

@[inline]
fn (c &Checker) jsx_is_js_file() bool {
	return !isnil(c.sf) && c.sf.is_js()
}

@[inline]
fn (c &Checker) can_memo_jsx_lma() bool {
	return c.instantiation_depth == 0 && c.infer_depth == 0
		&& c.alias_expand_depth == 0 && c.sig_rel_depth == 0
		&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
		&& c.resolving_type_nodes.count() == 0 && c.active_alias_frames.len == 0
		&& !c.suppress_errors && !c.is_part_worker
}

@[inline]
fn (c &Checker) can_read_jsx_infer_memo() bool {
	return c.instantiation_depth == 0 && c.infer_depth == 0
		&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
		&& c.resolving_type_nodes.count() == 0 && !c.suppress_errors
}

@[inline]
fn jsx_lma_memo_hash(ns_sym u32, tag_ty u32, raw_props u32, is_js_bit u32) u64 {
	return (u64(ns_sym) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(tag_ty) * u64(0xbf58_476d_1ce4_e5b9)) ^ (u64(raw_props) * u64(0x94d0_49bb_1331_11eb)) ^ (u64(is_js_bit) * u64(0x517c_c1b7_2722_0a95))
}

@[inline]
fn (mut jm JsxManagedMemo) lma_memo_store(h u64, match_idx int, ns_sym u32, tag_ty u32, raw_props u32, result_ty u32, inst_delta u32, rel_delta u32, meta u32) {
	mut dst_idx := match_idx
	if dst_idx < 0 {
		set_base := int((h >> 54) & 1023) * 2
		s0 := jm.lma_memo[set_base]
		s1 := jm.lma_memo[set_base + 1]
		if (s0.meta & jsx_lma_memo_seen) == 0 {
			dst_idx = set_base
		} else if (s1.meta & jsx_lma_memo_seen) == 0 {
			dst_idx = set_base + 1
		} else if (s0.meta & jsx_lma_memo_repeats) == 0 {
			dst_idx = set_base
		} else if (s1.meta & jsx_lma_memo_repeats) == 0 {
			dst_idx = set_base + 1
		} else {
			dst_idx = set_base + int((h >> 53) & 1)
		}
	}
	jm.lma_memo[dst_idx] = JsxLmaMemoSlot{
		ns_sym:     ns_sym
		tag_ty:     tag_ty
		raw_props:  raw_props
		result_ty:  result_ty
		inst_delta: inst_delta
		rel_delta:  rel_delta
		meta:       meta
	}
}

@[inline]
fn (mut c Checker) ensure_jsx_managed_memo() &JsxManagedMemo {
	if isnil(c.jsx_managed_memo) {
		c.jsx_managed_memo = mem.alloc_noscan_array[JsxManagedMemo](1)
	}
	return c.jsx_managed_memo
}

@[inline]
fn (mut jm JsxManagedMemo) ensure_generic_infer() &JsxGenericInferMemo {
	if isnil(jm.generic_infer) {
		jm.generic_infer = mem.alloc_noscan_array[JsxGenericInferMemo](1)
	}
	return jm.generic_infer
}

pub fn (jm &JsxManagedMemo) has_generic_infer() bool {
	return !isnil(jm) && !isnil(jm.generic_infer)
}

pub fn free_jsx_managed_memo(m &JsxManagedMemo) {
	if isnil(m) {
		return
	}
	mut mm := unsafe { m }
	if !isnil(mm.generic_infer) {
		mem.free_noscan(mm.generic_infer)
		mm.generic_infer = unsafe { nil }
	}
	mem.free_noscan(m)
}

@[inline]
fn (c &Checker) can_defer_jsx_subtree(node mem.NodeId) bool {
	return c.deferred_check_active && !c.is_part_worker && c.flow_depth == 0
		&& !c.suppress_errors && c.file_idx == c.checking_file_idx
		&& c.active_collect_fn == mem.nil_node_id
		&& node != c.active_deferred_node
		&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
		&& c.resolving_type_nodes.count() == 0 && c.in_progress_props.len == 0
		&& (c.sf.end(node) - c.sf.pos(node)) >= 256
}

pub fn (mut c Checker) check_jsx_element(node mem.NodeId) mem.TypeId {
	if c.is_part_worker
		|| (c.file_idx != c.checking_file_idx && c.resolving_type_nodes.count() == 0) {
		jsx_elem := c.get_jsx_element_type()
		if jsx_elem != mem.nil_type_id && jsx_elem != c.store.any_type {
			return jsx_elem
		}
	}
	if c.can_defer_jsx_subtree(node) {
		jsx_elem := c.get_jsx_element_type()
		if jsx_elem != mem.nil_type_id {
			c.deferred_check_items << DeferredCheckItem{
				node: node
				kind: 1
			}
			return jsx_elem
		}
	}
	opening := c.sf.tree.get_node_field_row(node, &ast.slot_opening_element)
	closing := c.sf.tree.get_node_field_row(node, &ast.slot_closing_element)
	children_list := c.sf.tree.get_list_field_row(node, &ast.slot_children)
	return c.check_jsx_opening_like_element(opening, closing, children_list)
}

pub fn (mut c Checker) check_jsx_self_closing_element(node mem.NodeId) mem.TypeId {
	if c.is_part_worker
		|| (c.file_idx != c.checking_file_idx && c.resolving_type_nodes.count() == 0) {
		jsx_elem := c.get_jsx_element_type()
		if jsx_elem != mem.nil_type_id && jsx_elem != c.store.any_type {
			return jsx_elem
		}
	}
	if c.can_defer_jsx_subtree(node) {
		jsx_elem := c.get_jsx_element_type()
		if jsx_elem != mem.nil_type_id {
			c.deferred_check_items << DeferredCheckItem{
				node: node
				kind: 1
			}
			return jsx_elem
		}
	}
	return c.check_jsx_opening_like_element(node, mem.nil_node_id, mem.nil_node_list_id)
}

pub fn (mut c Checker) check_jsx_fragment(node mem.NodeId) mem.TypeId {
	if c.is_part_worker
		|| (c.file_idx != c.checking_file_idx && c.resolving_type_nodes.count() == 0) {
		jsx_elem := c.get_jsx_element_type()
		if jsx_elem != mem.nil_type_id && jsx_elem != c.store.any_type {
			return jsx_elem
		}
	}
	children_list := c.sf.tree.get_list_field_row(node, &ast.slot_children)
	c.check_jsx_children(children_list, mem.nil_type_id, false)
	jsx_elem := c.get_jsx_element_type()
	if jsx_elem != mem.nil_type_id {
		return jsx_elem
	}
	return c.store.any_type
}

fn (mut c Checker) get_jsx_runtime_module_specifier() string {
	imp_src := if c.env.options.jsx_import_source != '' {
		c.env.options.jsx_import_source
	} else {
		'react'
	}
	if c.env.options.jsx == .react_jsxdev {
		return '${imp_src}/jsx-dev-runtime'
	}
	return '${imp_src}/jsx-runtime'
}

fn (mut c Checker) check_jsx_runtime_module_precondition(opening mem.NodeId) {
	if c.env.options.jsx !in [.react_jsx, .react_jsxdev] || isnil(c.sf) {
		return
	}
	key := (u64(1) << 32) | u64(u32(c.sf.file_id))
	if c.jsx_ns_cache.contains(key) {
		return
	}
	rt_mod := c.get_jsx_runtime_module_specifier()
	mut found := c.env.lookup_ambient_module(rt_mod) != nil_global_symbol_id
	if !found {
		found = c.env.resolve_import_node(c.sf.file_id, mem.nil_node_id, rt_mod) != mem.nil_file_id
	}
	c.jsx_ns_cache.set(key, if found { u32(1) } else { u32(2) })
	if !found && c.get_jsx_namespace_symbol() == nil_global_symbol_id && c.can_emit_diag() {
		c.error_at_node(opening, 2875, rt_mod)
	}
}

fn (c &Checker) jsx_factory_root_name() string {
	if c.env.options.jsx_factory != '' {
		dot := c.env.options.jsx_factory.index('.') or { return c.env.options.jsx_factory }
		return c.env.options.jsx_factory[..dot]
	}
	if c.env.options.react_namespace != '' {
		return c.env.options.react_namespace
	}
	return 'React'
}

fn (mut c Checker) check_jsx_factory_in_scope(tag_name mem.NodeId) {
	if c.env.options.jsx != .react || !c.can_emit_diag() {
		return
	}
	root := c.jsx_factory_root_name()
	if root == '' {
		return
	}
	if c.env.lookup_global(root) == nil_global_symbol_id
		&& c.resolve_name(tag_name, root, binder.sym_value | binder.sym_alias | binder.sym_namespace) == nil_global_symbol_id {
		if c.env.options.jsx_factory != '' {
			c.error_at_node(tag_name, 2304, root)
		} else {
			c.error_at_node(tag_name, 2874, root)
		}
	}
}

fn (mut c Checker) get_jsx_intrinsic_index_type(intrinsic_elems mem.TypeId, atom mem.AtomId) ?mem.TypeId {
	if idx_ty := c.get_index_type_of_type_by_kind(intrinsic_elems, .string) {
		return idx_ty
	}
	rm := c.resolve_structured_type_members(intrinsic_elems)
	if rm.indices_len == 0 {
		return none
	}
	tag_lit := c.store.get_string_literal_type_atom(atom, false)
	mut matched := []mem.TypeId{cap: 2}
	defer {
		unsafe {
			matched.free()
		}
	}
	for i in 0 .. rm.indices_len {
		ix := c.store.index_at(rm.indices_start + i)
		if ix.key_type == mem.nil_type_id {
			continue
		}
		kf := c.store.flags(ix.key_type)
		if (kf & (tf_number | tf_es_symbol | tf_unique_es_symbol)) != 0 {
			continue
		}
		if c.is_type_assignable_to(tag_lit, ix.key_type) && ix.value_type != mem.nil_type_id {
			matched << ix.value_type
		}
	}
	if matched.len == 0 {
		return none
	}
	if matched.len == 1 {
		return matched[0]
	}
	return c.get_intersection_type(matched)
}

fn (mut c Checker) count_semantic_jsx_children(children_list mem.NodeListId) int {
	if children_list == mem.nil_node_list_id {
		return 0
	}
	clen := c.sf.tree.list_len(children_list)
	mut count := 0
	for ci in 0 .. clen {
		ch := c.sf.tree.list_at(children_list, ci)
		if c.sf.kind(ch) != .jsx_text_all_white_spaces {
			count++
		}
	}
	return count
}

@[noinline]
fn (mut c Checker) get_jsx_children_prop_name() (string, bool) {
	if c.env.options.jsx in [.react_jsx, .react_jsxdev] {
		return 'children', true
	}
	jsx_sym := c.get_jsx_namespace_symbol()
	if jsx_sym == nil_global_symbol_id {
		return '', false
	}
	res_key := u64(0x1_0000_0000) | u64(u32(jsx_sym))
	if cached := c.jsx_attr_prop_cache.get(res_key) {
		if cached == 0xffff_fffe {
			return '', false
		}
		if cached == 0xffff_ffff {
			return 'children', true
		}
		return c.atom_text(mem.AtomId(cached)), true
	}
	eca_key := u64(0xffff_ffff_0000_0003)
	elem_children_atom := if cached := c.jsx_attr_prop_cache.get(eca_key) {
		mem.AtomId(cached)
	} else {
		a := c.intern_atom('ElementChildrenAttribute')
		c.jsx_attr_prop_cache.set(eca_key, u32(a))
		a
	}
	if cid := c.env.get_export(jsx_sym, elem_children_atom) {
		cty := c.get_declared_type_of_symbol(cid)
		if cty != mem.nil_type_id {
			rm := c.resolve_structured_type_members(cty)
			if rm.props_len == 0 {
				c.jsx_attr_prop_cache.set(res_key, 0xffff_fffe)
				return '', false
			}
			if rm.props_len == 1 {
				p := c.store.prop_at(rm.props_start)
				c.jsx_attr_prop_cache.set(res_key, u32(p.name_atom))
				return c.atom_text(p.name_atom), true
			}
		}
	}
	c.jsx_attr_prop_cache.set(res_key, 0xffff_ffff)
	return 'children', true
}

@[noinline]
fn (mut c Checker) is_jsx_children_array_like(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & tf_string_like) != 0 {
		return false
	}
	if d.kind == .tuple || c.is_array_type(ty) {
		return true
	}
	if c.get_index_type_of_type_by_kind(ty, .number) != none {
		return true
	}
	iter_key := u64(0xffff_ffff_0000_0002)
	sym_iter := if cached := c.jsx_attr_prop_cache.get(iter_key) {
		mem.AtomId(cached)
	} else {
		a := c.intern_atom('[Symbol.iterator]')
		c.jsx_attr_prop_cache.set(iter_key, u32(a))
		a
	}
	return c.get_property_of_type(ty, sym_iter) != none
}

fn (mut c Checker) get_jsx_children_atom(children_prop_name string) mem.AtomId {
	cname := if children_prop_name != '' { children_prop_name } else { 'children' }
	if cname == 'children' {
		ckey := u64(0xffff_ffff_0000_0001)
		if cached := c.jsx_attr_prop_cache.get(ckey) {
			return cached
		}
		a := c.intern_atom('children')
		c.jsx_attr_prop_cache.set(ckey, a)
		return a
	}
	return c.intern_atom(cname)
}

fn (mut c Checker) check_jsx_children_arity_mismatch(target_props mem.TypeId, tm_in &ResolvedMembers, children_prop_name string, children_len int, provided_children_ty mem.TypeId, has_children_in_provided bool, tag_name mem.NodeId) bool {
	if children_len == 0 || target_props == mem.nil_type_id {
		return false
	}
	cname := if children_prop_name != '' { children_prop_name } else { 'children' }
	catom := c.get_jsx_children_atom(children_prop_name)
	prop := if !isnil(tm_in) {
		c.store.find_property_in_members(tm_in, catom) or { return false }
	} else {
		c.get_property_of_type(target_props, catom) or { return false }
	}
	children_target_ty := prop.prop_type
	if children_target_ty == mem.nil_type_id || (c.store.flags(children_target_ty) & tf_any) != 0 {
		return false
	}
	mut has_array_part := false
	mut has_non_array_part := false
	arity_key := u64(0x2_0000_0000) | u64(u32(children_target_ty))
	if cached_mask := c.jsx_attr_prop_cache.get(arity_key) {
		m_u32 := u32(cached_mask)
		if (m_u32 & 3) == 3 {
			return false
		}
		has_non_array_part = (m_u32 & 1) != 0
		has_array_part = (m_u32 & 2) != 0
	} else {
		if (c.store.flags(children_target_ty) & tf_union) != 0 {
			members := c.get_union_members(children_target_ty)
			for m in members {
				if c.is_jsx_children_array_like(m) {
					has_array_part = true
				} else {
					has_non_array_part = true
				}
			}
		} else {
			if c.is_jsx_children_array_like(children_target_ty) {
				has_array_part = true
			} else {
				has_non_array_part = true
			}
		}
		mut mask := u32(0)
		if has_non_array_part {
			mask |= 1
		}
		if has_array_part {
			mask |= 2
		}
		if mask != 0 {
			c.jsx_attr_prop_cache.set(arity_key, mem.AtomId(mask))
		}
	}
	src_children_ty := if has_children_in_provided && provided_children_ty != mem.nil_type_id {
		provided_children_ty
	} else {
		c.store.undefined_type
	}
	if children_len > 1 && !has_array_part {
		if !has_children_in_provided || !c.is_type_assignable_to(src_children_ty, children_target_ty) {
			if c.can_emit_diag() {
				c.error_at_node(tag_name, 2746, cname, c.type_to_string(children_target_ty))
			}
			return true
		}
	} else if children_len == 1 && !has_non_array_part {
		if !has_children_in_provided || !c.is_type_assignable_to(src_children_ty, children_target_ty) {
			if c.can_emit_diag() {
				c.error_at_node(tag_name, 2745, cname, c.type_to_string(children_target_ty))
			}
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) resolve_jsx_union_tag_props(tag_ty mem.TypeId, eff_tag_ty mem.TypeId, explicit_targs_len int) (bool, mem.TypeId) {
	raw_members := c.get_union_members(eff_tag_ty)
	mut members := []mem.TypeId{cap: raw_members.len}
	for rm_m in raw_members {
		if (c.store.flags(rm_m) & tf_type_parameter) != 0 {
			mcon := c.get_base_constraint_of_type(rm_m)
			if mcon != mem.nil_type_id && mcon != rm_m {
				if (c.store.flags(mcon) & tf_union) != 0 {
					for sm in c.get_union_members(mcon) {
						members << sm
					}
				} else {
					members << mcon
				}
				continue
			}
		}
		members << rm_m
	}
	intrinsic_elems := c.get_jsx_intrinsic_elements_type()
	mut all_valid := members.len > 0
	mut collected_props := []mem.TypeId{cap: members.len}
	mut str_count := 0
	for m in members {
		mf := c.store.flags(m)
		if (mf & tf_string_literal) != 0 {
			str_count++
			if intrinsic_elems != mem.nil_type_id && str_count <= 16 {
				atom := mem.AtomId(c.store.get(m).scalar0)
				if prop := c.get_property_of_type(intrinsic_elems, atom) {
					collected_props << prop.prop_type
				}
			}
		} else if (mf & tf_any) != 0 {
			collected_props << c.store.any_type
		} else {
			mc := c.get_call_signatures_of_type(m)
			mk := c.get_construct_signatures_of_type(m)
			if mc.len > 0 {
				ms := c.store.get_sig(mc[0])
				if ms.params_len > 0 {
					collected_props << c.get_sig_param_type_raw(mc[0], 0)
				}
			} else if mk.len > 0 {
				ms := c.store.get_sig(mk[0])
				if ms.params_len > 0 {
					collected_props << c.get_sig_param_type_raw(mk[0], 0)
				}
			} else if (mf & tf_string) == 0 {
				all_valid = false
				break
			}
		}
	}
	mut out_props := mem.nil_type_id
	mut ok := false
	if all_valid && (str_count > 0 || collected_props.len > 0) {
		ok = true
		if str_count > 16 || collected_props.len == 0 {
			out_props = c.store.any_type
		} else if collected_props.len == 1 {
			out_props = collected_props[0]
		} else {
			out_props = c.get_intersection_type(collected_props)
		}
		if explicit_targs_len == 0 && out_props != mem.nil_type_id {
			c.jsx_comp_props_cache.set(u64(tag_ty), out_props)
		}
	}
	unsafe {
		members.free()
		collected_props.free()
	}
	return ok, out_props
}

@[inline]
fn (mut c Checker) jsx_maybe_release_visited_bufs(mut ctx InferenceContext) {
	if _unlikely_(ctx.visited_pos_buf_idx >= 0 || ctx.visited_neg_buf_idx >= 0) {
		c.release_visited_bufs_slow(mut ctx)
	}
}

@[inline]
fn jsx_plan_still_valid(gm &JsxGenericInferMemo, pidx int, plan_gen u32, rp_u32 u32, sig_u32 u32, jsx_opts u32) bool {
	if isnil(gm) || pidx < 0 || gm.plan_gen != plan_gen {
		return false
	}
	slot := unsafe { &gm.infer_plans[pidx] }
	return (slot.flags & jsx_plan_usable) != 0 && slot.raw_props_type == rp_u32
		&& slot.sfc_sig_id == sig_u32 && slot.jsx_opts_bits == jsx_opts
}

@[inline]
fn jsx_atom_in_plan(gm &JsxGenericInferMemo, plan &JsxInferPlanSlot, atom u32) bool {
	if plan.tp_atoms_len == 0 {
		return false
	}
	if (plan.tp_atoms_bloom & (u64(1) << (atom & 63))) == 0 {
		return false
	}
	start := int(plan.tp_atoms_start)
	n := int(plan.tp_atoms_len)
	if n <= 8 {
		for i in 0 .. n {
			if unsafe { gm.plan_atoms[start + i] } == atom {
				return true
			}
		}
		return false
	}
	mut lo := 0
	mut hi := n - 1
	for lo <= hi {
		mid := (lo + hi) >> 1
		v := unsafe { gm.plan_atoms[start + mid] }
		if v == atom {
			return true
		}
		if v < atom {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return false
}

fn jsx_sort_u32(mut arr []u32) {
	if arr.len <= 1 {
		return
	}
	for i in 1 .. arr.len {
		key := arr[i]
		mut j := i - 1
		for j >= 0 && arr[j] > key {
			arr[j + 1] = arr[j]
			j--
		}
		arr[j + 1] = key
	}
}

@[inline]
fn (mut c Checker) jsx_plan_collect_branch(ty mem.TypeId, tp_bloom u64, mut inf_ctx InferenceContext, mut visited []mem.TypeId, mut atoms []u32, mut bloom &u64, mut direct []JsxPlanPropEntry, mut is_union &bool, mut has_unit &bool, mut direct_ok &bool, mut leaf_count &int, depth int) bool {
	if ty == mem.nil_type_id || depth > 6 || *leaf_count >= 16 {
		return false
	}
	for v in visited {
		if v == ty {
			return true
		}
	}
	d := c.store.get(ty)
	f := d.flags
	if (f & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	if d.kind in [.mapped, .conditional, .indexed_access, .type_parameter, .substitution,
		.reverse_mapped, .template_literal, .string_mapping] {
		return false
	}
	if (f & tf_union) != 0 {
		unsafe {
			*is_union = true
			*direct_ok = false
		}
		visited << ty
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if !c.jsx_plan_collect_branch(m, tp_bloom, mut inf_ctx, mut visited,
				mut atoms, mut bloom, mut direct, mut is_union, mut has_unit,
				mut direct_ok, mut leaf_count, depth + 1) {
				visited.pop()
				return false
			}
		}
		visited.pop()
		return true
	}
	if (f & tf_intersection) != 0 {
		visited << ty
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if !c.jsx_plan_collect_branch(m, tp_bloom, mut inf_ctx, mut visited,
				mut atoms, mut bloom, mut direct, mut is_union, mut has_unit,
				mut direct_ok, mut leaf_count, depth + 1) {
				visited.pop()
				return false
			}
		}
		visited.pop()
		return true
	}
	if d.kind == .type_reference && d.type0 != mem.nil_type_id
		&& (c.store.get(d.type0).object_flags & of_alias_target) != 0 {
		mut exp := c.expand_deferred_alias_type_ref(ty)
		if exp == mem.nil_type_id || exp == ty {
			exp = c.expand_mapped_alias_type_ref(ty)
		}
		if exp != mem.nil_type_id && exp != ty {
			visited << ty
			ok := c.jsx_plan_collect_branch(exp, tp_bloom, mut inf_ctx, mut visited,
				mut atoms, mut bloom, mut direct, mut is_union, mut has_unit,
				mut direct_ok, mut leaf_count, depth + 1)
			visited.pop()
			return ok
		}
		unsafe {
			*direct_ok = false
		}
	}
	if (f & tf_object) != 0 && (d.object_flags & of_single_signature_type) != 0 {
		return true
	}
	if (f & tf_object) == 0 && d.kind !in [.type_reference, .interface] {
		return false
	}
	unsafe {
		*leaf_count += 1
	}
	if (c.store.get_tp_var_bits(ty) & 3) == 1 {
		return true
	}
	tpm := c.store.get_tp_mask_shared(ty)
	if tpm != 0 && (tpm & tp_bloom) == 0 {
		return true
	}
	tm := c.resolve_structured_type_members(ty)
	if c.resolving_members.count() > 0 {
		return false
	}
	for i in 0 .. tm.indices_len {
		ix := c.store.index_at(tm.indices_start + i)
		if ix.value_type != mem.nil_type_id
			&& c.ctx_has_type_param(mut inf_ctx, ix.value_type) {
			return false
		}
	}
	tm_ptr := if tm.props_len > 0 {
		c.store.props.view_ptr(tm.props_start, tm.props_len)
	} else {
		unsafe { &PropertyInfo(nil) }
	}
	for i in 0 .. tm.props_len {
		p := if !isnil(tm_ptr) {
			unsafe { tm_ptr[i] }
		} else {
			c.store.prop_at(tm.props_start + i)
		}
		if p.prop_type == mem.nil_type_id {
			continue
		}
		pd := c.store.get(p.prop_type)
		if (pd.flags & tf_unit) != 0 {
			unsafe {
				*has_unit = true
			}
		}
		if (pd.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
			continue
		}
		if (c.store.get_tp_var_bits(p.prop_type) & 3) == 1 {
			continue
		}
		pm := c.store.get_tp_mask_shared(p.prop_type)
		if pm != 0 && (pm & tp_bloom) == 0 {
			continue
		}
		if !c.ctx_has_type_param(mut inf_ctx, p.prop_type) {
			continue
		}
		a := u32(p.name_atom)
		bit := u64(1) << (a & 63)
		mut found := false
		if (*bloom & bit) != 0 {
			for ea in atoms {
				if ea == a {
					found = true
					break
				}
			}
		}
		if !found {
			if atoms.len >= 256 {
				return false
			}
			atoms << a
			unsafe {
				*bloom |= bit
			}
		}
		if !(*is_union) && *direct_ok {
			if direct.len >= 128 {
				unsafe {
					*direct_ok = false
				}
			} else {
				direct << JsxPlanPropEntry{
					atom:    a
					prop_ty: u32(p.prop_type)
				}
			}
		}
	}
	return true
}

@[inline]
fn (mut c Checker) get_or_build_jsx_infer_plan(mut gm JsxGenericInferMemo, raw_props_type mem.TypeId, sfc_sig_id mem.SignatureId, tp_list []mem.TypeId, tp_bloom u64, jsx_opts u32) int {
	if tp_list.len == 0 || tp_list.len > 64 || raw_props_type == mem.nil_type_id
		|| !c.can_read_jsx_infer_memo() {
		return -1
	}
	rp_u32 := u32(raw_props_type)
	sig_u32 := u32(sfc_sig_id)
	h := (u64(rp_u32) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(sig_u32) * u64(0xbf58_476d_1ce4_e5b9)) ^ (u64(jsx_opts) * u64(0x94d0_49bb_1331_11eb))
	pidx := int((h >> 58) & 63)
	mut slot := unsafe { &gm.infer_plans[pidx] }
	if (slot.flags & jsx_plan_valid) != 0 && slot.raw_props_type == rp_u32
		&& slot.sfc_sig_id == sig_u32 && slot.jsx_opts_bits == jsx_opts {
		return pidx
	}
	if !c.can_memo_jsx_lma() {
		return -1
	}
	dseq0 := c.def_cycle_seq
	cseq0 := c.rules.cycle_seq
	lseq0 := c.rules.limit_seq
	sup0 := c.suppressed_diag_hit
	diag0 := c.file_diagnostics.len
	mut inf_ctx, inf_pooled := c.acquire_inference_context_ptr(tp_list)
	mut visited := []mem.TypeId{cap: 8}
	mut atoms := []u32{cap: 16}
	mut direct := []JsxPlanPropEntry{cap: 16}
	mut bloom := u64(0)
	mut is_union := false
	mut has_unit := false
	mut direct_ok := true
	mut leaf_count := 0
	usable := c.jsx_plan_collect_branch(raw_props_type, tp_bloom, mut inf_ctx, mut visited,
		mut atoms, mut &bloom, mut direct, mut &is_union, mut &has_unit, mut &direct_ok,
		mut &leaf_count, 0)
	c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
	unsafe {
		visited.free()
	}
	is_clean := !c.suppress_errors && c.suppressed_diag_hit == sup0
		&& c.def_cycle_seq == dseq0 && c.rules.cycle_seq == cseq0
		&& c.rules.limit_seq == lseq0 && c.file_diagnostics.len == diag0
		&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
		&& c.resolving_type_nodes.count() == 0
	if !is_clean {
		unsafe {
			atoms.free()
			direct.free()
		}
		return -1
	}
	mut flags := jsx_plan_valid
	mut atoms_start := u16(0)
	mut atoms_len := u16(0)
	mut direct_start := u16(0)
	mut direct_len := u16(0)
	if usable {
		if int(gm.plan_atoms_used) + atoms.len > gm.plan_atoms.len
			|| (direct_ok && !is_union && !has_unit
				&& int(gm.plan_direct_used) + direct.len > gm.plan_direct_props.len) {
			unsafe {
				vmemset(&gm.infer_plans[0], 0, gm.infer_plans.len * int(sizeof(JsxInferPlanSlot)))
			}
			gm.plan_atoms_used = 0
			gm.plan_direct_used = 0
			gm.plan_gen++
			slot = unsafe { &gm.infer_plans[pidx] }
		}
		jsx_sort_u32(mut atoms)
		atoms_start = u16(gm.plan_atoms_used)
		atoms_len = u16(atoms.len)
		for i, a in atoms {
			gm.plan_atoms[int(atoms_start) + i] = a
		}
		gm.plan_atoms_used += u32(atoms.len)
		flags |= jsx_plan_usable | jsx_plan_all_atoms
		if is_union {
			flags |= jsx_plan_is_union
		}
		if has_unit {
			flags |= jsx_plan_has_unit_props
		}
		if direct_ok && !is_union && !has_unit && direct.len > 0 {
			direct_start = u16(gm.plan_direct_used)
			direct_len = u16(direct.len)
			for i, dp in direct {
				gm.plan_direct_props[int(direct_start) + i] = dp
			}
			gm.plan_direct_used += u32(direct.len)
			flags |= jsx_plan_direct_ok
		}
	}
	unsafe {
		atoms.free()
		direct.free()
	}
	slot.raw_props_type = rp_u32
	slot.sfc_sig_id = sig_u32
	slot.jsx_opts_bits = jsx_opts
	slot.flags = flags
	slot.tp_len = u8(tp_list.len)
	slot.tp_atoms_start = atoms_start
	slot.tp_atoms_len = atoms_len
	slot.direct_start = direct_start
	slot.direct_len = direct_len
	slot.tp_atoms_bloom = bloom
	slot.zero_props_type = 0
	slot.zero_mapper = 0
	return pidx
}

fn (mut c Checker) jsx_ensure_plan_zero_cand(mut slot JsxInferPlanSlot, raw_props_type mem.TypeId, raw_props_has_tp bool, tp_list []mem.TypeId) bool {
	if (slot.flags & jsx_plan_has_zero) != 0 {
		return true
	}
	if !c.can_memo_jsx_lma() || tp_list.len == 0 || tp_list.len > 8 {
		return false
	}
	dseq0 := c.def_cycle_seq
	cseq0 := c.rules.cycle_seq
	lseq0 := c.rules.limit_seq
	sup0 := c.suppressed_diag_hit
	diag0 := c.file_diagnostics.len
	mut inf_ctx, inf_pooled := c.acquire_inference_context_ptr(tp_list)
	mut zbuf := [8]mem.TypeId{}
	mut zview := ptr_view(unsafe { &zbuf[0] }, tp_list.len)
	c.fill_inferred_types_into(mut inf_ctx, mut zview)
	c.jsx_maybe_release_visited_bufs(mut inf_ctx)
	zmapper := inf_ctx.mapper
	c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
	zprops := if raw_props_has_tp {
		c.instantiate_type(raw_props_type, zmapper)
	} else {
		raw_props_type
	}
	if c.suppress_errors || c.suppressed_diag_hit != sup0 || c.def_cycle_seq != dseq0
		|| c.rules.cycle_seq != cseq0 || c.rules.limit_seq != lseq0
		|| c.file_diagnostics.len != diag0 {
		return false
	}
	for i in 0 .. tp_list.len {
		slot.zero_inferred[i] = u32(zview[i])
	}
	slot.zero_mapper = u32(zmapper)
	slot.zero_props_type = u32(zprops)
	slot.flags |= jsx_plan_has_zero
	return true
}

@[inline]
fn jsx_infer_memo_hash(rp u32, sig u32, obj_flags u32, opts u32, is_proj u8, opt_mask u32, pairs []u64) u64 {
	mut h := (u64(rp) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(sig) * u64(0xbf58_476d_1ce4_e5b9)) ^ (u64(obj_flags) * u64(0x94d0_49bb_1331_11eb)) ^ (u64(opts) * u64(0x517c_c1b7_2722_0a95)) ^ (u64(is_proj) << 40) ^ (u64(opt_mask) << 8) ^ u64(pairs.len)
	for pk in pairs {
		h ^= pk
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= h >> 27
	}
	return h
}

@[inline]
fn (gm &JsxGenericInferMemo) jsx_infer_memo_lookup(h u64, rp u32, sig u32, obj_flags u32, opts u32, is_proj u8, opt_mask u32, pairs []u64) int {
	idx := int((h >> 57) & 127)
	slot := unsafe { &gm.infer_memo[idx] }
	if slot.valid == 1 && slot.key_hash == h && slot.raw_props_type == rp
		&& slot.sfc_sig_id == sig && slot.obj_flags == obj_flags
		&& slot.jsx_opts_bits == opts && slot.is_projected == is_proj
		&& slot.opt_mask == opt_mask && int(slot.props_len) == pairs.len {
		base := int(slot.props_start)
		for i, pk in pairs {
			if unsafe { gm.infer_memo_props[base + i] } != pk {
				return -1
			}
		}
		return idx
	}
	return -1
}

@[inline]
fn (mut gm JsxGenericInferMemo) jsx_infer_memo_store(h u64, rp u32, sig u32, obj_flags u32, opts u32, is_proj u8, opt_mask u32, pairs []u64, props_type mem.TypeId, mapper MapperId, uninferred_mask u64, cur_inferred []mem.TypeId) {
	if pairs.len > 32 || cur_inferred.len == 0 || cur_inferred.len > 8 {
		return
	}
	if int(gm.infer_memo_props_used) + pairs.len > gm.infer_memo_props.len {
		unsafe {
			vmemset(&gm.infer_memo[0], 0, gm.infer_memo.len * int(sizeof(JsxInferMemoSlot)))
		}
		gm.infer_memo_props_used = 0
	}
	idx := int((h >> 57) & 127)
	pstart := u16(gm.infer_memo_props_used)
	for i, pk in pairs {
		gm.infer_memo_props[int(pstart) + i] = pk
	}
	gm.infer_memo_props_used += u32(pairs.len)
	mut slot := unsafe { &gm.infer_memo[idx] }
	slot.raw_props_type = rp
	slot.sfc_sig_id = sig
	slot.obj_flags = obj_flags
	slot.jsx_opts_bits = opts
	slot.key_hash = h
	slot.props_start = pstart
	slot.props_len = u8(pairs.len)
	slot.tp_len = u8(cur_inferred.len)
	slot.is_projected = is_proj
	slot.opt_mask = opt_mask
	slot.props_type = u32(props_type)
	slot.mapper = u32(mapper)
	slot.uninferred_mask = uninferred_mask
	for i in 0 .. cur_inferred.len {
		slot.inferred[i] = u32(cur_inferred[i])
	}
	slot.valid = 1
}

@[inline]
fn jsx_find_first_prop(props []PropertyInfo, atom mem.AtomId) int {
	for i in 0 .. props.len {
		if props[i].name_atom == atom {
			return i
		}
	}
	return -1
}

@[inline]
fn (mut c Checker) jsx_infer_direct_props(mut inf_ctx InferenceContext, props []PropertyInfo, gm &JsxGenericInferMemo, plan &JsxInferPlanSlot) {
	dstart := int(plan.direct_start)
	dn := int(plan.direct_len)
	for di in 0 .. dn {
		dp := unsafe { gm.plan_direct_props[dstart + di] }
		si := jsx_find_first_prop(props, mem.AtomId(dp.atom))
		if si >= 0 {
			sp := props[si]
			if sp.prop_type != mem.nil_type_id {
				c.infer_types(mut inf_ctx, sp.prop_type, mem.TypeId(dp.prop_ty), false, 1)
			}
		}
	}
}

@[inline]
fn (mut c Checker) jsx_build_memo_key_props(props []PropertyInfo, gm &JsxGenericInferMemo, plan &JsxInferPlanSlot, is_proj bool, mut pairs_buf &u64, max_n int) (int, u32) {
	mut n := 0
	mut opt_mask := u32(0)
	if is_proj {
		dstart := int(plan.direct_start)
		dn := int(plan.direct_len)
		for di in 0 .. dn {
			dp := unsafe { gm.plan_direct_props[dstart + di] }
			mut dup := false
			for pj in 0 .. di {
				if unsafe { gm.plan_direct_props[dstart + pj].atom } == dp.atom {
					dup = true
					break
				}
			}
			if dup {
				continue
			}
			si := jsx_find_first_prop(props, mem.AtomId(dp.atom))
			if si < 0 {
				continue
			}
			if n >= max_n {
				return -1, 0
			}
			sp := props[si]
			unsafe {
				pairs_buf[n] = (u64(u32(sp.name_atom)) << 32) | u64(u32(sp.prop_type))
			}
			if sp.is_optional() {
				opt_mask |= u32(1) << u32(n)
			}
			n++
		}
		return n, opt_mask
	}
	if props.len > max_n {
		return -1, 0
	}
	for i in 0 .. props.len {
		sp := props[i]
		unsafe {
			pairs_buf[i] = (u64(u32(sp.name_atom)) << 32) | u64(u32(sp.prop_type))
		}
		if sp.is_optional() {
			opt_mask |= u32(1) << u32(i)
		}
	}
	return props.len, opt_mask
}

@[noinline]
fn (mut c Checker) infer_generic_jsx_component(attrs_node mem.NodeId, sfc_sig_id mem.SignatureId, need_inst_sig bool, raw_props_type mem.TypeId, obj_flags ObjectFlags, children_atom mem.AtomId, deferred_child_expr mem.NodeId, mut attr_res JsxAttrCheckResult, mut provided_obj_out &mem.TypeId) (mem.TypeId, mem.SignatureId) {
	mut prof_t0 := u64(0)
	$if kestrel_prof ? {
		prof_t0 = prof_now_ns()
		if mut pw := prof_worker(c.worker_id) {
			pw.jsx_infer_calls++
		}
	}
	mut provided_obj := unsafe { *provided_obj_out }
	sig := c.store.get_sig(sfc_sig_id)
	tp_list := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
	raw_props_has_tp := (c.store.get_tp_var_bits(raw_props_type) & 3) != 1
	has_deferred_work := attr_res.skipped_attrs.len > 0 || deferred_child_expr != mem.nil_node_id
	mut tp_bloom := u64(0)
	if has_deferred_work || (tp_list.len > 0 && tp_list.len <= 64) {
		for tp in tp_list {
			tp_bloom |= u64(1) << (u32(tp) & 63)
		}
	}
	can_read_memo := c.can_read_jsx_infer_memo() && tp_list.len > 0 && tp_list.len <= 64
	can_write_memo := c.can_memo_jsx_lma() && tp_list.len > 0 && tp_list.len <= 8
	jsx_opts := c.jsx_options_bits()
	mut gm := unsafe { &JsxGenericInferMemo(nil) }
	mut plan := unsafe { &JsxInferPlanSlot(nil) }
	mut plan_idx := -1
	mut plan_gen := u32(0)
	mut plan_usable := false
	mut plan_direct := false
	rp_u32 := u32(raw_props_type)
	sig_u32 := u32(sfc_sig_id)
	if can_read_memo {
		gm = c.ensure_jsx_managed_memo().ensure_generic_infer()
		plan_gen = gm.plan_gen
		pidx := c.get_or_build_jsx_infer_plan(mut gm, raw_props_type, sfc_sig_id, tp_list,
			tp_bloom, jsx_opts)
		if pidx >= 0 {
			plan_idx = pidx
			plan_gen = gm.plan_gen
			plan = unsafe { &gm.infer_plans[pidx] }
			if (plan.flags & jsx_plan_usable) != 0 {
				plan_usable = true
				plan_direct = (plan.flags & jsx_plan_direct_ok) != 0 && !attr_res.has_spread
			}
		}
	}
	mut inf_ctx := unsafe { &InferenceContext(nil) }
	mut inf_pooled := false
	mut have_inf_ctx := false
	mut inf1_buf := [8]mem.TypeId{}
	mut cur_inferred := if tp_list.len <= 8 {
		ptr_view(unsafe { &inf1_buf[0] }, tp_list.len)
	} else {
		[]mem.TypeId{len: tp_list.len}
	}
	mut uninferred_mask := u64(0)
	mut mapper := nil_mapper_id
	mut props_type := raw_props_type
	mut props_type_instantiated := false
	mut pass1_done := false
	// Fast path 1: Zero-candidate theorem — holds for objects, intersections, and unions.
	if plan_usable && tp_list.len <= 8 && (plan.flags & jsx_plan_all_atoms) != 0 {
		mut any_tp_prop := false
		for sp in attr_res.props {
			if jsx_atom_in_plan(gm, plan, u32(sp.name_atom)) {
				any_tp_prop = true
				break
			}
		}
		if !any_tp_prop {
			if c.jsx_ensure_plan_zero_cand(mut plan, raw_props_type, raw_props_has_tp,
				tp_list) {
				for ti in 0 .. tp_list.len {
					cur_inferred[ti] = mem.TypeId(plan.zero_inferred[ti])
				}
				mapper = MapperId(plan.zero_mapper)
				props_type = mem.TypeId(plan.zero_props_type)
				props_type_instantiated = true
				if attr_res.skipped_attrs.len > 0 {
					uninferred_mask = (u64(1) << u32(tp_list.len)) - 1
				}
				pass1_done = true
			}
		}
	}
	// Fast path 2: L1 inference memo keyed on (raw_props, sig, obj_flags, opts, decl-stripped attrs).
	mut memo_is_proj := false
	mut memo_key_buf := [16]u64{}
	mut memo_key_len := -1
	mut memo_opt_mask := u32(0)
	mut memo_hash := u64(0)
	mut memo_dseq0 := u32(0)
	mut memo_cseq0 := u32(0)
	mut memo_lseq0 := u32(0)
	mut memo_sup0 := false
	mut memo_diag0 := 0
	if !pass1_done && can_read_memo && tp_list.len <= 8 && !attr_res.has_spread {
		memo_is_proj = plan_direct
		memo_key_len, memo_opt_mask = c.jsx_build_memo_key_props(attr_res.props, gm, plan,
			memo_is_proj, mut unsafe { &memo_key_buf[0] }, 16)
		if memo_key_len >= 0 {
			pairs := ptr_view(unsafe { &memo_key_buf[0] }, memo_key_len)
			is_proj_u8 := if memo_is_proj { u8(1) } else { u8(0) }
			memo_hash = jsx_infer_memo_hash(u32(raw_props_type), u32(sfc_sig_id),
				u32(obj_flags), jsx_opts, is_proj_u8, memo_opt_mask, pairs)
			midx := gm.jsx_infer_memo_lookup(memo_hash, u32(raw_props_type), u32(sfc_sig_id),
				u32(obj_flags), jsx_opts, is_proj_u8, memo_opt_mask, pairs)
			if midx >= 0 {
				mhit := unsafe { &gm.infer_memo[midx] }
				if int(mhit.tp_len) == tp_list.len {
					for ti in 0 .. tp_list.len {
						cur_inferred[ti] = mem.TypeId(mhit.inferred[ti])
					}
					mapper = MapperId(mhit.mapper)
					props_type = mem.TypeId(mhit.props_type)
					uninferred_mask = mhit.uninferred_mask
					props_type_instantiated = true
					pass1_done = true
				}
			}
			if !pass1_done && can_write_memo {
				memo_dseq0 = c.def_cycle_seq
				memo_cseq0 = c.rules.cycle_seq
				memo_lseq0 = c.rules.limit_seq
				memo_sup0 = c.suppressed_diag_hit
				memo_diag0 = c.file_diagnostics.len
			}
		}
	}
	if !pass1_done {
		inf_ctx, inf_pooled = c.acquire_inference_context_ptr(tp_list)
		have_inf_ctx = true
		if plan_direct && jsx_plan_still_valid(gm, plan_idx, plan_gen, rp_u32, sig_u32,
			jsx_opts) && (unsafe { &gm.infer_plans[plan_idx] }.flags & jsx_plan_direct_ok) != 0 {
			c.jsx_infer_direct_props(mut inf_ctx, attr_res.props, gm,
				unsafe { &gm.infer_plans[plan_idx] })
		} else {
			if provided_obj == mem.nil_type_id {
				provided_obj = c.create_anonymous_object_type(attr_res.props,
					empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
					empty_view[IndexInfo](), obj_flags)
			}
			c.infer_types(mut inf_ctx, provided_obj, raw_props_type, false, 0)
		}
		c.fill_inferred_types_into(mut inf_ctx, mut cur_inferred)
		c.jsx_maybe_release_visited_bufs(mut inf_ctx)
		if tp_list.len > 0 && tp_list.len <= 64
			&& (attr_res.skipped_attrs.len > 0 || (can_write_memo && memo_key_len >= 0)) {
			for ti in 0 .. tp_list.len {
				inf_e := inf_ctx.inferences[ti]
				if inf_e.candidates.len == 0 && inf_e.contra_candidates.len == 0
					&& inf_e.fallback_candidates.len == 0 {
					uninferred_mask |= u64(1) << ti
				}
			}
		}
		if raw_props_has_tp {
			mapper = if inf_ctx.mapper != nil_mapper_id {
				inf_ctx.mapper
			} else {
				c.store.create_type_mapper(tp_list, cur_inferred)
			}
			props_type = c.instantiate_type(raw_props_type, mapper)
		}
		props_type_instantiated = true
		if can_write_memo && memo_key_len >= 0 && !c.suppress_errors
			&& c.suppressed_diag_hit == memo_sup0
			&& c.def_cycle_seq == memo_dseq0 && c.rules.cycle_seq == memo_cseq0
			&& c.rules.limit_seq == memo_lseq0 && c.file_diagnostics.len == memo_diag0
			&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
			&& c.resolving_type_nodes.count() == 0 {
			pairs := ptr_view(unsafe { &memo_key_buf[0] }, memo_key_len)
			is_proj_u8 := if memo_is_proj { u8(1) } else { u8(0) }
			gm.jsx_infer_memo_store(memo_hash, u32(raw_props_type), u32(sfc_sig_id),
				u32(obj_flags), jsx_opts, is_proj_u8, memo_opt_mask, pairs, props_type,
				mapper, uninferred_mask, cur_inferred)
		}
	}
	if !has_deferred_work {
		if have_inf_ctx {
			c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
		}
		mut inst_sig := mem.nil_signature_id
		if need_inst_sig {
			final_mapper := if mapper != nil_mapper_id {
				mapper
			} else {
				c.store.create_type_mapper(tp_list, cur_inferred)
			}
			inst_sig = c.instantiate_signature(sfc_sig_id, final_mapper)
		}
		if tp_list.len > 8 {
			unsafe {
				cur_inferred.free()
			}
		}
		unsafe {
			*provided_obj_out = provided_obj
		}
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.jsx_infer_ns += prof_now_ns() - prof_t0
			}
		}
		_ = prof_t0
		return props_type, inst_sig
	}
	mut spec_props_type := raw_props_type
	mut has_uninferred := false
	mut has_prod_uninferred := false
	mut has_non_prod_uninferred := false
	mut sk := JsxSkippedClass{}
	if attr_res.skipped_attrs.len > 0 && uninferred_mask != 0 {
		sk = c.jsx_classify_skipped_attrs(attrs_node, attr_res.skipped_attrs, raw_props_type,
			tp_list, tp_bloom, uninferred_mask)
		has_prod_uninferred = sk.zero_param_mask != 0 || sk.zero_param_extra.len > 0
		if sk.in_non_param_mask != 0 || sk.prod_ret_mask != 0 {
			mut spec_buf := [8]mem.TypeId{}
			mut spec_vals := if tp_list.len <= 8 {
				ptr_view(unsafe { &spec_buf[0] }, tp_list.len)
			} else {
				[]mem.TypeId{len: tp_list.len}
			}
			for ti in 0 .. tp_list.len {
				bit := u64(1) << ti
				is_uninf_non_param := (uninferred_mask & bit) != 0
					&& (sk.in_param_mask & bit) == 0 && (sk.in_non_param_mask & bit) != 0
				is_uninf_prod := (uninferred_mask & bit) != 0 && (sk.prod_ret_mask & bit) != 0
				if is_uninf_non_param || is_uninf_prod {
					spec_vals[ti] = tp_list[ti]
					has_uninferred = true
					if is_uninf_non_param && !is_uninf_prod {
						has_non_prod_uninferred = true
					}
				} else {
					spec_vals[ti] = cur_inferred[ti]
				}
			}
			if has_uninferred && raw_props_has_tp {
				spec_mapper := c.store.create_type_mapper(tp_list, spec_vals)
				spec_props_type = c.instantiate_type(raw_props_type, spec_mapper)
			}
			if tp_list.len > 8 {
				unsafe {
					spec_vals.free()
				}
			}
		}
	}
	mut skipped_mentions_tp := attr_res.has_spread || tp_list.len > 64
	if !skipped_mentions_tp && attr_res.skipped_attrs.len > 0 {
		if (sk.in_param_mask | sk.in_non_param_mask | sk.prod_ret_mask) != 0 {
			skipped_mentions_tp = true
		} else if attrs_node != mem.nil_node_id && raw_props_type != mem.nil_type_id
			&& raw_props_has_tp {
			props_list_id := c.sf.tree.properties_of(attrs_node)
			for pi in attr_res.skipped_attrs {
				attr := c.sf.tree.list_at(props_list_id, pi)
				name_node := c.sf.tree.name_of(attr)
				atom := if c.sf.kind(name_node) == .identifier {
					na := c.sf.tree.identifier_atom(name_node)
					if na != mem.empty_atom_id {
						na
					} else {
						c.intern_atom(c.get_jsx_tag_name_text(name_node))
					}
				} else {
					c.intern_atom(c.get_jsx_tag_name_text(name_node))
				}
				if plan_usable && (plan.flags & jsx_plan_all_atoms) != 0 {
					if !jsx_plan_still_valid(gm, plan_idx, plan_gen, rp_u32, sig_u32,
						jsx_opts) {
						skipped_mentions_tp = true
						break
					}
					if jsx_atom_in_plan(gm, plan, u32(atom)) {
						skipped_mentions_tp = true
						break
					}
					continue
				}
				ctx_ty := c.get_jsx_attr_ctx_type(raw_props_type, atom)
				if ctx_ty == mem.nil_type_id {
					skipped_mentions_tp = true
					break
				}
				if (c.store.get_tp_var_bits(ctx_ty) & 3) == 1 {
					continue
				}
				pm := c.store.get_tp_mask_shared(ctx_ty)
				if pm != 0 && (pm & tp_bloom) == 0 {
					continue
				}
				if !have_inf_ctx {
					inf_ctx, inf_pooled = c.acquire_inference_context_ptr(tp_list)
					have_inf_ctx = true
				}
				if c.ctx_has_type_param(mut inf_ctx, ctx_ty) {
					skipped_mentions_tp = true
					break
				}
			}
		} else if attrs_node == mem.nil_node_id || raw_props_type == mem.nil_type_id {
			skipped_mentions_tp = true
		}
	}
	mut ch_mentions_tp := false
	if deferred_child_expr != mem.nil_node_id {
		if children_atom == mem.empty_atom_id {
			ch_mentions_tp = true
		} else if plan_usable && jsx_plan_still_valid(gm, plan_idx, plan_gen, rp_u32, sig_u32,
			jsx_opts) && (plan.flags & jsx_plan_all_atoms) != 0 {
			ch_mentions_tp = jsx_atom_in_plan(gm, plan, u32(children_atom))
		} else if raw_props_has_tp {
			raw_ch_ty := c.get_jsx_attr_ctx_type(raw_props_type, children_atom)
			if raw_ch_ty == mem.nil_type_id {
				ch_mentions_tp = true
			} else if (c.store.get_tp_var_bits(raw_ch_ty) & 3) != 1 {
				pm := c.store.get_tp_mask_shared(raw_ch_ty)
				if pm == 0 || (pm & tp_bloom) != 0 {
					if !have_inf_ctx {
						inf_ctx, inf_pooled = c.acquire_inference_context_ptr(tp_list)
						have_inf_ctx = true
					}
					ch_mentions_tp = c.ctx_has_type_param(mut inf_ctx, raw_ch_ty)
				}
			}
		}
	}
	mut did_recheck_skipped := false
	mut mid_ran := false
	mut provided_obj_dirty := false
	can_skip_pass2_infer := !has_uninferred && !skipped_mentions_tp && !ch_mentions_tp
		&& (c.store.flags(raw_props_type) & (tf_object | tf_intersection)) != 0
		&& c.store.kind(raw_props_type) !in [.mapped, .conditional, .indexed_access]
	if attr_res.skipped_attrs.len > 0 {
		mut prod_sup_hit := false
		prod_only_phase := has_uninferred && has_prod_uninferred && !has_non_prod_uninferred
		if has_uninferred {
			prev_sup := c.suppress_errors
			prev_hit := c.suppressed_diag_hit
			c.suppress_errors = true
			c.suppressed_diag_hit = false
			if prod_only_phase {
				c.check_jsx_skipped_attributes_filtered(attrs_node, spec_props_type,
					mut attr_res, sk, 1)
			} else {
				c.check_jsx_skipped_attributes(attrs_node, spec_props_type, mut attr_res)
			}
			prod_sup_hit = c.suppressed_diag_hit
			c.suppress_errors = prev_sup
			c.suppressed_diag_hit = prev_hit || prod_sup_hit
		} else {
			c.check_jsx_skipped_attributes(attrs_node, props_type, mut attr_res)
		}
		provided_obj_dirty = true
		if has_uninferred || (deferred_child_expr != mem.nil_node_id && skipped_mentions_tp) {
			mid_ran = true
			if !have_inf_ctx {
				inf_ctx, inf_pooled = c.acquire_inference_context_ptr(tp_list)
				have_inf_ctx = true
			} else {
				c.init_pooled_inference_context(mut inf_ctx, tp_list, true)
			}
			if plan_direct && jsx_plan_still_valid(gm, plan_idx, plan_gen, rp_u32, sig_u32,
				jsx_opts) && (unsafe { &gm.infer_plans[plan_idx] }.flags & jsx_plan_direct_ok) != 0 {
				c.jsx_infer_direct_props(mut inf_ctx, attr_res.props, gm,
					unsafe { &gm.infer_plans[plan_idx] })
			} else {
				provided_obj = c.create_anonymous_object_type(attr_res.props,
					empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
					empty_view[IndexInfo](), obj_flags)
				provided_obj_dirty = false
				c.infer_types(mut inf_ctx, provided_obj, raw_props_type, false, 0)
			}
			mut mid_buf := [8]mem.TypeId{}
			mut inferred_mid := if tp_list.len <= 8 {
				ptr_view(unsafe { &mid_buf[0] }, tp_list.len)
			} else {
				[]mem.TypeId{len: tp_list.len}
			}
			c.fill_inferred_types_into(mut inf_ctx, mut inferred_mid)
			c.jsx_maybe_release_visited_bufs(mut inf_ctx)
			mut mid_changed := inferred_mid.len != cur_inferred.len
			if !mid_changed {
				for ii in 0 .. inferred_mid.len {
					if inferred_mid[ii] != cur_inferred[ii] {
						mid_changed = true
						break
					}
				}
			}
			if mid_changed || !props_type_instantiated {
				for ii in 0 .. inferred_mid.len {
					cur_inferred[ii] = inferred_mid[ii]
				}
				if raw_props_has_tp {
					mapper = if inf_ctx.mapper != nil_mapper_id {
						inf_ctx.mapper
					} else {
						c.store.create_type_mapper(tp_list, cur_inferred)
					}
					props_type = c.instantiate_type(raw_props_type, mapper)
				} else {
					mapper = nil_mapper_id
				}
				props_type_instantiated = true
			}
			if tp_list.len > 8 {
				unsafe {
					inferred_mid.free()
				}
			}
			if has_uninferred {
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.jsx_infer_recheck_skipped++
					}
				}
				if prod_only_phase {
					// Check param-consuming / non-producer attrs against newly inferred props_type;
					// re-check producer attrs only if an error was suppressed during the producer pass.
					mode := if prod_sup_hit { 0 } else { 2 }
					c.check_jsx_skipped_attributes_filtered(attrs_node, props_type,
						mut attr_res, sk, mode)
				} else {
					c.check_jsx_skipped_attributes(attrs_node, props_type, mut attr_res)
				}
				provided_obj_dirty = true
				did_recheck_skipped = true
			}
		}
	}
	if deferred_child_expr != mem.nil_node_id {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.jsx_infer_deferred_child++
			}
		}
		ch_ctx := if props_type != mem.nil_type_id
			&& (c.store.flags(props_type) & tf_any) == 0 {
			c.get_jsx_attr_ctx_type(props_type, children_atom)
		} else {
			mem.nil_type_id
		}
		ch_ty := if ch_ctx != mem.nil_type_id {
			c.check_expression_with_contextual_type(deferred_child_expr, ch_ctx)
		} else {
			c.check_expression(deferred_child_expr)
		}
		c.upsert_jsx_attr_prop(mut attr_res, new_property_info(children_atom, ch_ty))
		provided_obj_dirty = true
	}
	need_pass2_infer := (!did_recheck_skipped || deferred_child_expr != mem.nil_node_id)
		&& !can_skip_pass2_infer
		&& if mid_ran { ch_mentions_tp } else { skipped_mentions_tp || ch_mentions_tp }
	if need_pass2_infer {
		if !have_inf_ctx {
			inf_ctx, inf_pooled = c.acquire_inference_context_ptr(tp_list)
			have_inf_ctx = true
		} else {
			c.init_pooled_inference_context(mut inf_ctx, tp_list, true)
		}
		if plan_direct && jsx_plan_still_valid(gm, plan_idx, plan_gen, rp_u32, sig_u32,
			jsx_opts) && (unsafe { &gm.infer_plans[plan_idx] }.flags & jsx_plan_direct_ok) != 0 {
			c.jsx_infer_direct_props(mut inf_ctx, attr_res.props, gm,
				unsafe { &gm.infer_plans[plan_idx] })
		} else {
			if provided_obj_dirty || provided_obj == mem.nil_type_id {
				provided_obj = c.create_anonymous_object_type(attr_res.props,
					empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
					empty_view[IndexInfo](), obj_flags)
				provided_obj_dirty = false
			}
			c.infer_types(mut inf_ctx, provided_obj, raw_props_type, false, 0)
		}
		mut inf2_buf := [8]mem.TypeId{}
		mut inferred2 := if tp_list.len <= 8 {
			ptr_view(unsafe { &inf2_buf[0] }, tp_list.len)
		} else {
			[]mem.TypeId{len: tp_list.len}
		}
		c.fill_inferred_types_into(mut inf_ctx, mut inferred2)
		c.jsx_maybe_release_visited_bufs(mut inf_ctx)
		mut changed := inferred2.len != cur_inferred.len
		if !changed {
			for ii in 0 .. inferred2.len {
				if inferred2[ii] != cur_inferred[ii] {
					changed = true
					break
				}
			}
		}
		if changed {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.jsx_infer_second_pass_changed++
				}
			}
			for ii in 0 .. inferred2.len {
				cur_inferred[ii] = inferred2[ii]
			}
			if raw_props_has_tp {
				mapper = if inf_ctx.mapper != nil_mapper_id {
					inf_ctx.mapper
				} else {
					c.store.create_type_mapper(tp_list, cur_inferred)
				}
				props_type = c.instantiate_type(raw_props_type, mapper)
			} else {
				mapper = nil_mapper_id
			}
		}
		if tp_list.len > 8 {
			unsafe {
				inferred2.free()
			}
		}
	}
	if provided_obj_dirty {
		// Leave provided_obj invalidated so caller creates it lazily only if needed.
		provided_obj = mem.nil_type_id
	}
	if have_inf_ctx {
		c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
	}
	mut inst_sig := mem.nil_signature_id
	if need_inst_sig {
		final_mapper := if mapper != nil_mapper_id {
			mapper
		} else {
			c.store.create_type_mapper(tp_list, cur_inferred)
		}
		inst_sig = c.instantiate_signature(sfc_sig_id, final_mapper)
	}
	if sk.zero_param_extra.len > 0 {
		unsafe {
			sk.zero_param_extra.free()
		}
	}
	if tp_list.len > 8 {
		unsafe {
			cur_inferred.free()
		}
	}
	unsafe {
		*provided_obj_out = provided_obj
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.jsx_infer_ns += prof_now_ns() - prof_t0
		}
	}
	_ = prof_t0
	return props_type, inst_sig
}

@[inline]
fn free_jsx_attr_res(mut attr_res JsxAttrCheckResult) {
	unsafe {
		if !attr_res.props_on_stack {
			attr_res.props.free()
		}
		attr_res.skipped_attrs.free()
	}
}

@[inline]
fn (c &Checker) jsx_options_bits() u32 {
	mut b := u32(c.env.options.jsx) & 0x0f
	if c.env.options.jsx_factory != '' {
		b |= 1 << 4
	}
	if c.env.options.jsx_import_source != '' {
		b |= 1 << 5
	}
	if c.env.options.react_namespace != '' {
		b |= 1 << 6
	}
	if c.jsx_is_js_file() {
		b |= 1 << 7
	}
	return b
}

@[inline]
fn jsx_targs_hash(targs []mem.TypeId) u64 {
	mut h := u64(targs.len) * u64(0x9e37_79b9_7f4a_7c15)
	for ta in targs {
		h = (h ^ u64(u32(ta))) * u64(0xbf58_476d_1ce4_e5b9)
		h ^= h >> 27
	}
	return h
}

@[noinline]
fn (mut c Checker) resolve_jsx_intrinsic_props_slow(opening mem.NodeId, closing mem.NodeId, tag_name mem.NodeId) (mem.TypeId, bool) {
	if c.env.options.jsx == .react && c.env.options.jsx_factory != '' {
		c.check_jsx_factory_in_scope(tag_name)
	}
	intrinsic_elems := c.get_jsx_intrinsic_elements_type()
	if intrinsic_elems != mem.nil_type_id {
		atom := if c.sf.kind(tag_name) == .identifier {
			ta := c.sf.tree.identifier_atom(tag_name)
			if ta != mem.empty_atom_id {
				ta
			} else {
				c.intern_atom(c.get_jsx_tag_name_text(tag_name))
			}
		} else {
			c.intern_atom(c.get_jsx_tag_name_text(tag_name))
		}
		ikey := (u64(u32(intrinsic_elems)) << 32) | u64(u32(atom))
		if cached := c.jsx_intrinsic_cache.get(ikey) {
			return cached, true
		}
		l2_ok := c.can_read_jsx_l2() && u32(intrinsic_elems) < jsx_l2_id_limit
			&& u32(atom) < jsx_l2_id_limit
		l2_key := if l2_ok {
			jsx_l2_tag_intrinsic | (u64(u32(intrinsic_elems)) << 28) | u64(u32(atom))
		} else {
			u64(0)
		}
		if l2_ok {
			if cached_l2 := c.jsx_l2_get(l2_key) {
				res_l2 := mem.TypeId(u32(cached_l2))
				c.jsx_intrinsic_cache.set(ikey, res_l2)
				return res_l2, true
			}
		}
		dseq0 := c.def_cycle_seq
		cseq0 := c.rules.cycle_seq
		lseq0 := c.rules.limit_seq
		if prop := c.get_property_of_type(intrinsic_elems, atom) {
			c.jsx_intrinsic_cache.set(ikey, prop.prop_type)
			if l2_ok && !c.suppress_errors && c.def_cycle_seq == dseq0
				&& c.rules.cycle_seq == cseq0 && c.rules.limit_seq == lseq0 {
				c.jsx_l2_put(l2_key, u64(u32(prop.prop_type)))
			}
			return prop.prop_type, true
		}
		if idx_ty := c.get_jsx_intrinsic_index_type(intrinsic_elems, atom) {
			c.jsx_intrinsic_cache.set(ikey, idx_ty)
			if l2_ok && !c.suppress_errors && c.def_cycle_seq == dseq0
				&& c.rules.cycle_seq == cseq0 && c.rules.limit_seq == lseq0 {
				c.jsx_l2_put(l2_key, u64(u32(idx_ty)))
			}
			return idx_ty, true
		}
		if c.can_emit_diag() {
			c.error_at_node(tag_name, 2339, c.get_jsx_tag_name_text(tag_name), 'JSX.IntrinsicElements')
		}
		return c.store.any_type, false
	}
	if c.env.options.jsx == .none_ {
		c.error_at_node(opening, 17004)
		return c.store.any_type, false
	}
	if c.no_implicit_any() && c.can_emit_diag() {
		c.error_at_node(opening, 7026, 'IntrinsicElements')
		if closing != mem.nil_node_id {
			c.error_at_node(closing, 7026, 'IntrinsicElements')
		}
	}
	c.check_jsx_factory_in_scope(tag_name)
	return c.store.any_type, false
}

@[noinline]
fn (mut c Checker) resolve_jsx_component_props_slow(tag_name mem.NodeId, tag_ty mem.TypeId, explicit_targs []mem.TypeId) (mem.TypeId, mem.SignatureId, bool, bool, bool, bool) {
	$if kestrel_prof ? {
		t0 := prof_now_ns()
		p_ty, s_id, has_tp, is_ctor, multi_ov, ok_cache := c.resolve_jsx_component_props_slow_body(tag_name,
			tag_ty, explicit_targs)
		if mut pw := prof_worker(c.worker_id) {
			pw.jsx_comp_props_slow_calls++
			pw.jsx_comp_props_slow_ns += prof_now_ns() - t0
		}
		return p_ty, s_id, has_tp, is_ctor, multi_ov, ok_cache
	}
	return c.resolve_jsx_component_props_slow_body(tag_name, tag_ty, explicit_targs)
}

@[inline]
fn (mut c Checker) resolve_jsx_component_props_slow_body(tag_name mem.NodeId, tag_ty mem.TypeId, explicit_targs []mem.TypeId) (mem.TypeId, mem.SignatureId, bool, bool, bool, bool) {
	tag_f := c.store.flags(tag_ty)
	if (tag_f & tf_string_literal) != 0 {
		mut props_type := mem.nil_type_id
		intrinsic_elems := c.get_jsx_intrinsic_elements_type()
		if intrinsic_elems != mem.nil_type_id {
			atom := mem.AtomId(c.store.get(tag_ty).scalar0)
			if prop := c.get_property_of_type(intrinsic_elems, atom) {
				props_type = prop.prop_type
			} else if idx_ty := c.get_jsx_intrinsic_index_type(intrinsic_elems, atom) {
				props_type = idx_ty
			}
		}
		if props_type == mem.nil_type_id {
			props_type = c.store.any_type
		}
		return props_type, mem.nil_signature_id, false, false, false, true
	}
	mut eff_tag_ty := tag_ty
	mut eff_tag_f := tag_f
	if (tag_f & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(tag_ty)
		if con != mem.nil_type_id && con != tag_ty {
			eff_tag_ty = con
			eff_tag_f = c.store.flags(con)
		}
	}
	if (eff_tag_f & tf_union) != 0 {
		ok_u, u_props := c.resolve_jsx_union_tag_props(tag_ty, eff_tag_ty, explicit_targs.len)
		if ok_u {
			return u_props, mem.nil_signature_id, false, false, false, true
		}
	}
	mut sfc_sig_id := mem.nil_signature_id
	mut sfc_has_tp := false
	mut sfc_is_ctor := false
	mut props_type := mem.nil_type_id
	call_sigs := c.get_call_signatures_of_type(tag_ty)
	ctor_sigs := c.get_construct_signatures_of_type(tag_ty)
	multi_ov := call_sigs.len > 1 || ctor_sigs.len > 1
	if call_sigs.len > 0 {
		dseq0 := c.def_cycle_seq
		cseq0 := c.rules.cycle_seq
		lseq0 := c.rules.limit_seq
		mut eff_sig_id := call_sigs[0]
		sig := c.store.get_sig(call_sigs[0])
		mut eff_sig := *sig
		if sig.type_params_len > 0 && explicit_targs.len > 0 {
			tp_list := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
			mapper := c.store.create_type_mapper(tp_list, explicit_targs)
			eff_sig_id = c.instantiate_signature(call_sigs[0], mapper)
			eff_sig = *c.store.get_sig(eff_sig_id)
		} else if sig.type_params_len > 0 {
			sfc_sig_id = call_sigs[0]
			sfc_has_tp = true
		}
		if eff_sig.params_len > 0 {
			props_type = c.get_sig_param_type_raw(eff_sig_id, 0)
		} else {
			props_type = c.create_empty_object_type()
		}
		if !sfc_has_tp && explicit_targs.len == 0 && props_type != mem.nil_type_id {
			c.jsx_comp_props_cache.set(u64(tag_ty), props_type)
			if c.can_read_jsx_l2() && !c.suppress_errors && c.def_cycle_seq == dseq0
				&& c.rules.cycle_seq == cseq0 && c.rules.limit_seq == lseq0 {
				mv_bit := if multi_ov { u64(1) << 32 } else { u64(0) }
				c.jsx_l2_put(jsx_l2_tag_comp_props | u64(u32(tag_ty)),
					mv_bit | u64(u32(props_type)))
			}
		}
		return props_type, sfc_sig_id, sfc_has_tp, false, multi_ov, props_type != mem.nil_type_id
	}
	if ctor_sigs.len > 0 {
		mut eff_sig_id := ctor_sigs[0]
		sig := c.store.get_sig(ctor_sigs[0])
		if sig.type_params_len > 0 && explicit_targs.len > 0 {
			tp_list := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
			mapper := c.store.create_type_mapper(tp_list, explicit_targs)
			eff_sig_id = c.instantiate_signature(ctor_sigs[0], mapper)
		} else if sig.type_params_len > 0 {
			sfc_sig_id = ctor_sigs[0]
			sfc_has_tp = true
			sfc_is_ctor = true
		}
		instance_ty := c.get_sig_ret_type(eff_sig_id)
		attr_prop_atom := c.get_jsx_element_attributes_property_atom()
		if attr_prop_atom != mem.empty_atom_id && instance_ty != mem.nil_type_id {
			if prop := c.get_property_of_type(instance_ty, attr_prop_atom) {
				props_type = prop.prop_type
			}
		}
		if props_type == mem.nil_type_id {
			esig := c.store.get_sig(eff_sig_id)
			if esig.params_len > 0 {
				props_type = c.get_sig_param_type_raw(eff_sig_id, 0)
			} else {
				props_type = c.create_empty_object_type()
			}
		}
		if !sfc_has_tp && explicit_targs.len == 0 && props_type != mem.nil_type_id {
			c.jsx_comp_props_cache.set(u64(tag_ty), props_type)
		}
		return props_type, sfc_sig_id, sfc_has_tp, sfc_is_ctor, multi_ov, props_type != mem.nil_type_id
	}
	if c.can_emit_diag() {
		c.error_at_node(tag_name, 2604, c.type_to_string(tag_ty))
	}
	return c.store.any_type, mem.nil_signature_id, false, false, false, false
}

// Evaluates JSX.LibraryManagedAttributes<tag_ty, raw_props_type> with a
// worker-local two-evaluation-stabilized ManagedMemo (keyed by
// (ns, tag, attrs, is_js), mirroring ts-rattle's managed_memo.rs without
// altering diagnostic/work counters) backed by the collision-free L2 0x15 cache.
@[inline]
fn (mut c Checker) apply_jsx_library_managed_attributes(jsx_ns_sym GlobalSymbolId, tag_ty mem.TypeId, raw_props_type mem.TypeId) mem.TypeId {
	if jsx_ns_sym == nil_global_symbol_id || tag_ty == mem.nil_type_id
		|| raw_props_type == mem.nil_type_id
		|| (c.store.flags(raw_props_type) & tf_any) != 0
		|| (c.store.flags(tag_ty) & tf_any) != 0 {
		return raw_props_type
	}
	is_js := c.jsx_is_js_file()
	is_js_bit := if is_js { jsx_lma_memo_is_js } else { u32(0) }
	can_memo := c.can_memo_jsx_lma()
	ns_u32 := u32(jsx_ns_sym)
	tag_u32 := u32(tag_ty)
	raw_u32 := u32(raw_props_type)
	mut mh := u64(0)
	mut match_idx := -1
	mut prev_result := u32(0)
	mut prev_inst_delta := u32(0)
	mut prev_rel_delta := u32(0)
	mut jm := unsafe { &JsxManagedMemo(nil) }
	if can_memo {
		jm = c.ensure_jsx_managed_memo()
		mh = jsx_lma_memo_hash(ns_u32, tag_u32, raw_u32, is_js_bit)
		set_base := int((mh >> 54) & 1023) * 2
		for wi in 0 .. 2 {
			idx := set_base + wi
			slot := unsafe { &jm.lma_memo[idx] }
			if (slot.meta & jsx_lma_memo_seen) != 0 && slot.ns_sym == ns_u32
				&& slot.tag_ty == tag_u32 && slot.raw_props == raw_u32
				&& (slot.meta & jsx_lma_memo_is_js) == is_js_bit {
				if (slot.meta & jsx_lma_memo_repeats) != 0 {
					return mem.TypeId(slot.result_ty)
				}
				match_idx = idx
				prev_result = slot.result_ty
				prev_inst_delta = slot.inst_delta
				prev_rel_delta = slot.rel_delta
				break
			}
		}
	}
	if c.get_jsx_namespace_member_type_idx(4) == mem.nil_type_id {
		return raw_props_type
	}
	l2_ok := can_memo && c.can_read_jsx_l2() && tag_u32 < jsx_l2_lma_id_limit
		&& raw_u32 < jsx_l2_lma_id_limit
	l2_key := if l2_ok {
		jsx_l2_tag_lma | (if is_js { jsx_l2_lma_is_js } else { u64(0) }) | (u64(tag_u32) << 27) | u64(raw_u32)
	} else {
		u64(0)
	}
	if l2_ok {
		if cached_l2 := c.jsx_l2_get(l2_key) {
			if u32(cached_l2 >> 32) == ns_u32 {
				res_l2 := mem.TypeId(u32(cached_l2))
				jm.lma_memo_store(mh, match_idx, ns_u32, tag_u32, raw_u32, u32(res_l2),
					0, 0, is_js_bit | jsx_lma_memo_seen | jsx_lma_memo_repeats)
				return res_l2
			}
		}
	}
	sym_key := u64(0x4_0000_0000) | u64(ns_u32)
	mut lma_sym := nil_global_symbol_id
	if cached_sym := c.jsx_attr_prop_cache.get(sym_key) {
		lma_sym = GlobalSymbolId(u32(cached_sym) - 1)
	} else {
		if mid := c.env.get_export(jsx_ns_sym, c.jsx_member_atom(4)) {
			lma_sym = c.resolve_alias(mid)
		}
		c.jsx_attr_prop_cache.set(sym_key, mem.AtomId(u32(lma_sym) + 1))
	}
	if lma_sym == nil_global_symbol_id
		|| (c.env.symbol_flags(lma_sym) & binder.sym_type_alias) == 0 {
		return raw_props_type
	}
	if c.jsx_lma_is_standard_react(jsx_ns_sym, lma_sym)
		&& !c.jsx_tag_has_managed_props_member(tag_ty) {
		if can_memo {
			jm.lma_memo_store(mh, match_idx, ns_u32, tag_u32, raw_u32, raw_u32, 0, 0,
				is_js_bit | jsx_lma_memo_seen | jsx_lma_memo_repeats | jsx_lma_memo_std_skip)
		}
		return raw_props_type
	}
	dseq0 := c.def_cycle_seq
	cseq0 := c.rules.cycle_seq
	lseq0 := c.rules.limit_seq
	inst0 := c.local_inst_count
	rel0 := c.rel_write_count
	sup0 := c.suppressed_diag_hit
	diag0 := c.file_diagnostics.len
	mut args_buf := [tag_ty, raw_props_type]!
	lma_res := c.instantiate_generic_type_alias(lma_sym, ptr_view(unsafe { &args_buf[0] }, 2))
	if lma_res == mem.nil_type_id || lma_res == c.store.error_type
		|| lma_res == c.store.resolving_type {
		return raw_props_type
	}
	ld := c.store.get(lma_res)
	if ld.kind == .conditional {
		return raw_props_type
	}
	if ld.kind == .type_reference && ld.type0 != mem.nil_type_id {
		td0 := c.store.get(ld.type0)
		if (td0.object_flags & of_alias_target) != 0 && td0.symbol == lma_sym {
			return raw_props_type
		}
	}
	is_final := can_memo && !c.suppress_errors && c.suppressed_diag_hit == sup0
		&& c.def_cycle_seq == dseq0 && c.rules.cycle_seq == cseq0
		&& c.rules.limit_seq == lseq0 && c.file_diagnostics.len == diag0
	if is_final {
		inst_diff := c.local_inst_count - inst0
		rel_diff := c.rel_write_count - rel0
		if inst_diff <= u64(0xffff_ffff) && rel_diff <= u64(0xffff_ffff) {
			inst_delta := u32(inst_diff)
			rel_delta := u32(rel_diff)
			res_u32 := u32(lma_res)
			is_settled := (inst_delta == 0 && rel_delta == 0)
				|| (match_idx >= 0 && prev_result == res_u32 && prev_inst_delta == inst_delta
				&& prev_rel_delta == rel_delta)
			meta := is_js_bit | jsx_lma_memo_seen | (if is_settled {
				jsx_lma_memo_repeats
			} else {
				u32(0)
			})
			jm.lma_memo_store(mh, match_idx, ns_u32, tag_u32, raw_u32, res_u32,
				inst_delta, rel_delta, meta)
			if is_settled && l2_ok {
				c.jsx_l2_put(l2_key, (u64(ns_u32) << 32) | u64(res_u32))
			}
		}
	}
	return lma_res
}

@[inline]
fn (mut c Checker) jsx_managed_member_atoms() (mem.AtomId, mem.AtomId, mem.AtomId) {
	dp_atom := if cached := c.jsx_attr_prop_cache.get(u64(0xffff_ffff_0000_0004)) {
		cached
	} else {
		a := c.intern_atom('defaultProps')
		c.jsx_attr_prop_cache.set(u64(0xffff_ffff_0000_0004), a)
		a
	}
	pt_atom := if cached := c.jsx_attr_prop_cache.get(u64(0xffff_ffff_0000_0005)) {
		cached
	} else {
		a := c.intern_atom('propTypes')
		c.jsx_attr_prop_cache.set(u64(0xffff_ffff_0000_0005), a)
		a
	}
	tt_atom := if cached := c.jsx_attr_prop_cache.get(u64(0xffff_ffff_0000_0006)) {
		cached
	} else {
		a := c.intern_atom('$$typeof')
		c.jsx_attr_prop_cache.set(u64(0xffff_ffff_0000_0006), a)
		a
	}
	return dp_atom, pt_atom, tt_atom
}

fn (mut c Checker) jsx_type_checks_only_managed_members(ty mem.TypeId, dp_atom mem.AtomId, pt_atom mem.AtomId, tt_atom mem.AtomId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & tf_union) != 0 && d.scalar1 > 0 {
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if !c.jsx_type_checks_only_managed_members(m, dp_atom, pt_atom, tt_atom) {
				return false
			}
		}
		return true
	}
	if (d.flags & (tf_object | tf_intersection)) == 0 {
		return false
	}
	tm := c.resolve_structured_type_members(ty)
	if p := c.store.find_property_in_members(tm, dp_atom) {
		if !p.is_optional() {
			return true
		}
	}
	if p := c.store.find_property_in_members(tm, pt_atom) {
		if !p.is_optional() {
			return true
		}
	}
	if p := c.store.find_property_in_members(tm, tt_atom) {
		if !p.is_optional() {
			return true
		}
	}
	return false
}

pub fn (mut c Checker) jsx_lma_false_branch_is_identity(ty mem.TypeId, c_tp mem.TypeId, p_tp mem.TypeId, dp_atom mem.AtomId, pt_atom mem.AtomId, tt_atom mem.AtomId, depth int) bool {
	if ty == mem.nil_type_id || depth > 2 {
		return false
	}
	if ty == p_tp {
		return true
	}
	d := c.store.get(ty)
	if d.kind == .conditional {
		if d.type0 != c_tp
			|| !c.jsx_type_checks_only_managed_members(d.type1, dp_atom, pt_atom, tt_atom) {
			return false
		}
		false_t := c.cond_false_type(ty)
		return c.jsx_lma_false_branch_is_identity(false_t, c_tp, p_tp, dp_atom, pt_atom,
			tt_atom, depth + 1)
	}
	if d.kind == .type_reference && d.type0 != mem.nil_type_id && d.scalar1 == 2 {
		a0 := c.store.type_list_at(d.scalar0)
		a1 := c.store.type_list_at(d.scalar0 + 1)
		if a0 != c_tp || a1 != p_tp {
			return false
		}
		td0 := c.store.get(d.type0)
		if td0.symbol == nil_global_symbol_id {
			return false
		}
		asym := c.resolve_alias(td0.symbol)
		ad0 := c.env.symbol_decl_first(asym) or { return false }
		atps := c.get_type_parameters_of_declaration_in_file(ad0.file_id, ad0.node)
		if atps.len != 2 {
			return false
		}
		abody := c.get_declared_type_of_symbol(asym)
		return c.jsx_lma_false_branch_is_identity(abody, atps[0], atps[1], dp_atom, pt_atom,
			tt_atom, depth + 1)
	}
	return false
}

pub fn (mut c Checker) jsx_lma_is_standard_react_sym(lma_sym GlobalSymbolId, depth int) bool {
	if depth > 2 {
		return false
	}
	d0 := c.env.symbol_decl_first(lma_sym) or { return false }
	tp_list := c.get_type_parameters_of_declaration_in_file(d0.file_id, d0.node)
	if tp_list.len != 2 {
		return false
	}
	body := c.get_declared_type_of_symbol(lma_sym)
	d := c.store.get(body)
	if d.kind == .conditional && d.type0 == tp_list[0] {
		dp_atom, pt_atom, tt_atom := c.jsx_managed_member_atoms()
		if !c.jsx_type_checks_only_managed_members(d.type1, dp_atom, pt_atom, tt_atom) {
			return false
		}
		false_t := c.cond_false_type(body)
		return c.jsx_lma_false_branch_is_identity(false_t, tp_list[0], tp_list[1],
			dp_atom, pt_atom, tt_atom, 0)
	}
	if d.kind == .type_reference && d.type0 != mem.nil_type_id && d.scalar1 == 2 {
		a0 := c.store.type_list_at(d.scalar0)
		a1 := c.store.type_list_at(d.scalar0 + 1)
		if a0 != tp_list[0] || a1 != tp_list[1] {
			return false
		}
		td0 := c.store.get(d.type0)
		if td0.symbol == nil_global_symbol_id {
			return false
		}
		return c.jsx_lma_is_standard_react_sym(c.resolve_alias(td0.symbol), depth + 1)
	}
	return false
}

fn (mut c Checker) jsx_lma_is_standard_react(jsx_ns_sym GlobalSymbolId, lma_sym GlobalSymbolId) bool {
	ckey := u64(0x5_0000_0000) | u64(u32(jsx_ns_sym))
	if cached := c.jsx_attr_prop_cache.get(ckey) {
		return u32(cached) == 1
	}
	is_std := c.jsx_lma_is_standard_react_sym(lma_sym, 0)
	c.jsx_attr_prop_cache.set(ckey, mem.AtomId(if is_std { 1 } else { 2 }))
	return is_std
}

fn (mut c Checker) jsx_tag_has_managed_props_member(tag_ty mem.TypeId) bool {
	if tag_ty == mem.nil_type_id {
		return false
	}
	tf := c.store.flags(tag_ty)
	if (tf & (tf_union | tf_type_parameter | tf_any | tf_unknown)) != 0 {
		return true
	}
	if (tf & (tf_object | tf_intersection)) == 0 {
		return false
	}
	tag_u32 := u32(tag_ty)
	can_memo := c.can_memo_jsx_lma() && tag_u32 < (u32(1) << 30)
	mut t_idx := 0
	mut jm := unsafe { &JsxManagedMemo(nil) }
	if can_memo {
		jm = c.ensure_jsx_managed_memo()
		t_idx = int(((u64(tag_u32) * u64(0x9e37_79b9_7f4a_7c15)) >> 54) & 1023)
		entry := jm.tag_managed_memo[t_idx]
		if entry != 0 && u32(entry >> 2) == tag_u32 {
			return (entry & 2) != 0
		}
	}
	dseq0 := c.def_cycle_seq
	cseq0 := c.rules.cycle_seq
	lseq0 := c.rules.limit_seq
	tm := c.resolve_structured_type_members(tag_ty)
	mut has_m := false
	if tm.props_len > 0 {
		dp_atom, pt_atom, tt_atom := c.jsx_managed_member_atoms()
		has_m = c.store.find_property_in_members(tm, dp_atom) != none
			|| c.store.find_property_in_members(tm, pt_atom) != none
			|| c.store.find_property_in_members(tm, tt_atom) != none
	}
	if can_memo && !c.suppress_errors && c.def_cycle_seq == dseq0
		&& c.rules.cycle_seq == cseq0 && c.rules.limit_seq == lseq0 {
		jm.tag_managed_memo[t_idx] = (u64(tag_u32) << 2) | (if has_m { u64(2) } else { u64(1) })
	}
	return has_m
}

@[inline]
fn (mut c Checker) populate_jsx_managed_template_meta(jsx_ns_sym GlobalSymbolId, tag_ty mem.TypeId, raw_props_type mem.TypeId, sfc_has_tp bool, mut managed_props_type &mem.TypeId, mut managed_tm_id &u32, mut children_atom_out &mem.AtomId, mut has_children_out &bool, mut result_type_out &mem.TypeId) u16 {
	mut tflags := jsx_tpl_valid
	ch_name, has_ch := c.get_jsx_children_prop_name()
	ch_atom := if has_ch { c.get_jsx_children_atom(ch_name) } else { mem.empty_atom_id }
	mut res_ty := c.get_jsx_element_type()
	if res_ty == mem.nil_type_id {
		res_ty = c.store.any_type
	}
	unsafe {
		*children_atom_out = ch_atom
		*has_children_out = has_ch
		*result_type_out = res_ty
	}
	if has_ch {
		tflags |= jsx_tpl_has_children_prop
	}
	if !sfc_has_tp && raw_props_type != mem.nil_type_id
		&& (c.store.flags(raw_props_type) & tf_any) == 0 {
		eff_props_type := if tag_ty != mem.nil_type_id {
			c.apply_jsx_library_managed_attributes(jsx_ns_sym, tag_ty, raw_props_type)
		} else {
			raw_props_type
		}
		ia_ty := c.get_jsx_namespace_member_type_idx(3)
		l2_ok := c.can_read_jsx_l2() && u32(ia_ty) < jsx_l2_id_limit
			&& u32(eff_props_type) < jsx_l2_id_limit
		l2_key := if l2_ok {
			jsx_l2_tag_managed | (u64(u32(ia_ty)) << 28) | u64(u32(eff_props_type))
		} else {
			u64(0)
		}
		if l2_ok {
			if cached_l2 := c.jsx_l2_get(l2_key) {
				target_props := mem.TypeId(u32(cached_l2))
				saved_flags := u16(cached_l2 >> 32)
				tm_id := if (saved_flags & jsx_tpl_direct_attrs_ok) != 0 {
					c.store.get_members_id(target_props)
				} else {
					u32(0)
				}
				if (saved_flags & jsx_tpl_direct_attrs_ok) == 0 || tm_id != 0 {
					unsafe {
						*managed_props_type = target_props
						*managed_tm_id = tm_id
					}
					if ia_ty != mem.nil_type_id {
						c.jsx_merged_props.set((u64(u32(ia_ty)) << 32) | u64(u32(eff_props_type)),
							target_props)
					}
					return tflags | saved_flags
				}
			}
		}
		dseq0 := c.def_cycle_seq
		cseq0 := c.rules.cycle_seq
		lseq0 := c.rules.limit_seq
		target_props := c.merge_jsx_intrinsic_attributes_inner(eff_props_type, false)
		unsafe {
			*managed_props_type = target_props
		}
		mut meta_flags := u16(0)
		tpf := c.store.flags(target_props)
		if (tpf & (tf_object | tf_intersection)) != 0 {
			tm := c.resolve_structured_type_members(target_props)
			tm_id := c.store.get_members_id(target_props)
			if tm_id != 0 && tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0
				&& tm.indices_len == 0 && tm.props_len > 0 {
				unsafe {
					*managed_tm_id = tm_id
				}
				meta_flags |= jsx_tpl_direct_attrs_ok
				if tm.has_required_prop {
					meta_flags |= jsx_tpl_has_req_prop
				} else {
					meta_flags |= jsx_tpl_empty_props_ok
				}
			}
		}
		tflags |= meta_flags
		if l2_ok && !c.suppress_errors && c.def_cycle_seq == dseq0
			&& c.rules.cycle_seq == cseq0 && c.rules.limit_seq == lseq0 {
			c.jsx_l2_put(l2_key, (u64(meta_flags) << 32) | u64(u32(target_props)))
		}
	}
	return tflags
}

fn (mut c Checker) check_jsx_opening_like_element(opening mem.NodeId, closing mem.NodeId, children_list mem.NodeListId) mem.TypeId {
	if opening == mem.nil_node_id {
		return c.store.any_type
	}
	c.check_jsx_runtime_module_precondition(opening)
	tag_name := c.sf.tree.get_node_field_row(opening, &ast.slot_tag_name)
	attrs_node := c.sf.tree.get_node_field_row(opening, &ast.slot_attributes)
	type_args_list := c.sf.tree.type_arguments_of(opening)
	ta_len := if type_args_list != mem.nil_node_list_id {
		c.sf.tree.list_len(type_args_list)
	} else {
		0
	}

	is_intrinsic := c.is_intrinsic_jsx_name(tag_name)
	mut comp_tag_ty := mem.nil_type_id
	mut props_type := mem.nil_type_id
	mut managed_props_type := mem.nil_type_id
	mut managed_tm_id := u32(0)
	mut tpl_flags := u16(0)
	mut sfc_sig_id := mem.nil_signature_id
	mut sfc_has_tp := false
	mut sfc_is_ctor := false
	mut has_tpl_hit := false
	mut result_type := mem.nil_type_id
	mut children_atom := mem.empty_atom_id
	mut has_children_prop_name := false
	jsx_ns_sym := c.get_jsx_namespace_symbol()
	jsx_opts := c.jsx_options_bits()

	if ta_len > 0 {
		mut explicit_targs_buf := [4]mem.TypeId{}
		mut explicit_targs := if ta_len <= 4 {
			ptr_view(unsafe { &explicit_targs_buf[0] }, ta_len)
		} else {
			[]mem.TypeId{len: ta_len}
		}
		for tai in 0 .. ta_len {
			explicit_targs[tai] = c.get_type_from_type_node(c.sf.tree.list_at(type_args_list,
				tai))
		}
		if is_intrinsic {
			props_type, _ = c.resolve_jsx_intrinsic_props_slow(opening, closing, tag_name)
		} else {
			if c.env.options.jsx == .react {
				res0 := c.get_jsx_element_type()
				if c.env.options.jsx_factory != '' {
					c.check_jsx_factory_in_scope(tag_name)
				} else if c.get_jsx_intrinsic_elements_type() == mem.nil_type_id
					&& (res0 == mem.nil_type_id || res0 == c.store.any_type) {
					c.check_jsx_factory_in_scope(tag_name)
				}
			}
			tag_ty := c.check_expression(tag_name)
			comp_tag_ty = tag_ty
			if (c.store.flags(tag_ty) & tf_any) != 0 {
				props_type = c.store.any_type
			} else if ta_len <= 4 {
				th := jsx_targs_hash(explicit_targs)
				mut jm := c.ensure_jsx_managed_memo()
				tidx := (((u64(u32(tag_ty)) * u64(0x9e37_79b9_7f4a_7c15)) ^ th ^ u64(u32(jsx_ns_sym))) >> 52) & 4095
				mut cs := unsafe { &jm.comp_templates[tidx] }
				if (cs.flags & jsx_tpl_valid) != 0 && cs.tag_ty == u32(tag_ty)
					&& cs.ta_len == u8(ta_len) && cs.targs_hash == th
					&& cs.jsx_ns_sym == u32(jsx_ns_sym) && cs.jsx_opts_bits == jsx_opts {
					mut eq_ta := true
					if ta_len >= 1 && cs.targ0 != u32(explicit_targs[0]) {
						eq_ta = false
					}
					if eq_ta && ta_len >= 2 && cs.targ1 != u32(explicit_targs[1]) {
						eq_ta = false
					}
					if eq_ta && ta_len >= 3 && cs.targ2 != u32(explicit_targs[2]) {
						eq_ta = false
					}
					if eq_ta && ta_len >= 4 && cs.targ3 != u32(explicit_targs[3]) {
						eq_ta = false
					}
					if eq_ta {
						$if kestrel_prof ? {
							if mut pw := prof_worker(c.worker_id) {
								pw.jsx_comp_props_cache_hits++
							}
						}
						props_type = mem.TypeId(cs.raw_props_type)
						managed_props_type = mem.TypeId(cs.managed_props_type)
						managed_tm_id = cs.managed_tm_id
						tpl_flags = cs.flags
						sfc_sig_id = mem.SignatureId(cs.sfc_sig_id)
						sfc_has_tp = (cs.flags & jsx_tpl_has_tp) != 0
						sfc_is_ctor = (cs.flags & jsx_tpl_is_ctor) != 0
						children_atom = mem.AtomId(cs.children_prop_atom)
						has_children_prop_name = (cs.flags & jsx_tpl_has_children_prop) != 0
						result_type = mem.TypeId(cs.result_type)
						has_tpl_hit = true
					}
				}
				if !has_tpl_hit {
					mut multi_ov := false
					mut ok_cache := false
					props_type, sfc_sig_id, sfc_has_tp, sfc_is_ctor, multi_ov, ok_cache = c.resolve_jsx_component_props_slow(tag_name,
						tag_ty, explicit_targs)
					if ok_cache && c.resolving_members.count() == 0 {
						tflags := c.populate_jsx_managed_template_meta(jsx_ns_sym, tag_ty,
							props_type, sfc_has_tp, mut &managed_props_type, mut &managed_tm_id,
							mut &children_atom, mut &has_children_prop_name, mut &result_type)
						tpl_flags = tflags | (if sfc_has_tp {
							jsx_tpl_has_tp
						} else {
							u16(0)
						}) | (if sfc_is_ctor { jsx_tpl_is_ctor } else { u16(0) }) | (if multi_ov {
							jsx_tpl_multi_overloads
						} else {
							u16(0)
						})
						cs.tag_ty = u32(tag_ty)
						cs.ta_len = u8(ta_len)
						cs.targs_hash = th
						cs.targ0 = if ta_len >= 1 { u32(explicit_targs[0]) } else { 0 }
						cs.targ1 = if ta_len >= 2 { u32(explicit_targs[1]) } else { 0 }
						cs.targ2 = if ta_len >= 3 { u32(explicit_targs[2]) } else { 0 }
						cs.targ3 = if ta_len >= 4 { u32(explicit_targs[3]) } else { 0 }
						cs.jsx_ns_sym = u32(jsx_ns_sym)
						cs.jsx_opts_bits = jsx_opts
						cs.raw_props_type = u32(props_type)
						cs.managed_props_type = u32(managed_props_type)
						cs.managed_tm_id = managed_tm_id
						cs.sfc_sig_id = u32(sfc_sig_id)
						cs.children_prop_atom = u32(children_atom)
						cs.result_type = u32(result_type)
						cs.flags = tpl_flags
						has_tpl_hit = true
					}
				}
			} else {
				props_type, sfc_sig_id, sfc_has_tp, sfc_is_ctor, _, _ = c.resolve_jsx_component_props_slow(tag_name,
					tag_ty, explicit_targs)
			}
		}
		if ta_len > 4 {
			unsafe {
				explicit_targs.free()
			}
		}
	} else if is_intrinsic {
		if c.env.options.jsx == .react && c.env.options.jsx_factory != '' {
			c.check_jsx_factory_in_scope(tag_name)
		}
		intrinsic_elems := c.get_jsx_intrinsic_elements_type()
		if intrinsic_elems != mem.nil_type_id && c.sf.kind(tag_name) == .identifier {
			ta := c.sf.tree.identifier_atom(tag_name)
			if ta != mem.empty_atom_id {
				mut jm := c.ensure_jsx_managed_memo()
				iidx := (((u64(u32(intrinsic_elems)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(ta)) * u64(0xbf58_476d_1ce4_e5b9)) ^ u64(u32(jsx_ns_sym))) >> 55) & 511
				mut islot := unsafe { &jm.intrinsic_templates[iidx] }
				if (islot.flags & jsx_tpl_valid) != 0
					&& islot.intrinsic_elems == u32(intrinsic_elems)
					&& islot.tag_atom == u32(ta) && islot.jsx_ns_sym == u32(jsx_ns_sym)
					&& islot.jsx_opts_bits == jsx_opts {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.jsx_comp_props_cache_hits++
						}
					}
					props_type = mem.TypeId(islot.raw_props_type)
					managed_props_type = mem.TypeId(islot.managed_props_type)
					managed_tm_id = islot.managed_tm_id
					tpl_flags = islot.flags
					children_atom = mem.AtomId(islot.children_prop_atom)
					has_children_prop_name = (islot.flags & jsx_tpl_has_children_prop) != 0
					result_type = mem.TypeId(islot.result_type)
					has_tpl_hit = true
				} else {
					mut ok_i := false
					props_type, ok_i = c.resolve_jsx_intrinsic_props_slow(opening, closing,
						tag_name)
					if ok_i && c.resolving_members.count() == 0 {
						tflags := c.populate_jsx_managed_template_meta(nil_global_symbol_id,
							mem.nil_type_id, props_type, false, mut &managed_props_type,
							mut &managed_tm_id, mut &children_atom, mut &has_children_prop_name,
							mut &result_type)
						tpl_flags = tflags
						islot.intrinsic_elems = u32(intrinsic_elems)
						islot.tag_atom = u32(ta)
						islot.jsx_ns_sym = u32(jsx_ns_sym)
						islot.jsx_opts_bits = jsx_opts
						islot.raw_props_type = u32(props_type)
						islot.managed_props_type = u32(managed_props_type)
						islot.managed_tm_id = managed_tm_id
						islot.children_prop_atom = u32(children_atom)
						islot.result_type = u32(result_type)
						islot.flags = tflags
						has_tpl_hit = true
					}
				}
			} else {
				props_type, _ = c.resolve_jsx_intrinsic_props_slow(opening, closing, tag_name)
			}
		} else {
			props_type, _ = c.resolve_jsx_intrinsic_props_slow(opening, closing, tag_name)
		}
	} else {
		// Component (Function or Class)
		if c.env.options.jsx == .react {
			res0 := c.get_jsx_element_type()
			if c.env.options.jsx_factory != '' {
				c.check_jsx_factory_in_scope(tag_name)
			} else if c.get_jsx_intrinsic_elements_type() == mem.nil_type_id
				&& (res0 == mem.nil_type_id || res0 == c.store.any_type) {
				c.check_jsx_factory_in_scope(tag_name)
			}
		}
		tag_ty := c.check_expression(tag_name)
		comp_tag_ty = tag_ty
		if (c.store.flags(tag_ty) & tf_any) != 0 {
			props_type = c.store.any_type
		} else {
			mut jm := c.ensure_jsx_managed_memo()
			tidx := (((u64(u32(tag_ty)) * u64(0x9e37_79b9_7f4a_7c15)) ^ u64(u32(jsx_ns_sym))) >> 52) & 4095
			mut cs := unsafe { &jm.comp_templates[tidx] }
			if (cs.flags & jsx_tpl_valid) != 0 && cs.tag_ty == u32(tag_ty)
				&& cs.ta_len == 0 && cs.jsx_ns_sym == u32(jsx_ns_sym)
				&& cs.jsx_opts_bits == jsx_opts {
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.jsx_comp_props_cache_hits++
					}
				}
				props_type = mem.TypeId(cs.raw_props_type)
				managed_props_type = mem.TypeId(cs.managed_props_type)
				managed_tm_id = cs.managed_tm_id
				tpl_flags = cs.flags
				sfc_sig_id = mem.SignatureId(cs.sfc_sig_id)
				sfc_has_tp = (cs.flags & jsx_tpl_has_tp) != 0
				sfc_is_ctor = (cs.flags & jsx_tpl_is_ctor) != 0
				children_atom = mem.AtomId(cs.children_prop_atom)
				has_children_prop_name = (cs.flags & jsx_tpl_has_children_prop) != 0
				result_type = mem.TypeId(cs.result_type)
				has_tpl_hit = true
			} else {
				mut multi_ov := false
				mut ok_cache := false
				if cached_p := c.jsx_comp_props_cache.get(u64(tag_ty)) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.jsx_comp_props_cache_hits++
						}
					}
					props_type = cached_p
					ok_cache = true
				} else if c.can_read_jsx_l2() {
					if cached_l2 := c.jsx_l2_get(jsx_l2_tag_comp_props | u64(u32(tag_ty))) {
						$if kestrel_prof ? {
							if mut pw := prof_worker(c.worker_id) {
								pw.jsx_comp_props_cache_hits++
							}
						}
						props_type = mem.TypeId(u32(cached_l2))
						multi_ov = (cached_l2 >> 32) != 0
						c.jsx_comp_props_cache.set(u64(tag_ty), props_type)
						ok_cache = true
					} else {
						props_type, sfc_sig_id, sfc_has_tp, sfc_is_ctor, multi_ov, ok_cache = c.resolve_jsx_component_props_slow(tag_name,
							tag_ty, empty_view[mem.TypeId]())
					}
				} else {
					props_type, sfc_sig_id, sfc_has_tp, sfc_is_ctor, multi_ov, ok_cache = c.resolve_jsx_component_props_slow(tag_name,
						tag_ty, empty_view[mem.TypeId]())
				}
				if ok_cache && c.resolving_members.count() == 0 {
					tflags := c.populate_jsx_managed_template_meta(jsx_ns_sym, tag_ty,
						props_type, sfc_has_tp, mut &managed_props_type, mut &managed_tm_id,
						mut &children_atom, mut &has_children_prop_name, mut &result_type)
					tpl_flags = tflags | (if sfc_has_tp {
						jsx_tpl_has_tp
					} else {
						u16(0)
					}) | (if sfc_is_ctor { jsx_tpl_is_ctor } else { u16(0) }) | (if multi_ov {
						jsx_tpl_multi_overloads
					} else {
						u16(0)
					})
					cs.tag_ty = u32(tag_ty)
					cs.ta_len = 0
					cs.targs_hash = 0
					cs.jsx_ns_sym = u32(jsx_ns_sym)
					cs.jsx_opts_bits = jsx_opts
					cs.raw_props_type = u32(props_type)
					cs.managed_props_type = u32(managed_props_type)
					cs.managed_tm_id = managed_tm_id
					cs.sfc_sig_id = u32(sfc_sig_id)
					cs.children_prop_atom = u32(children_atom)
					cs.result_type = u32(result_type)
					cs.flags = tpl_flags
					has_tpl_hit = true
				}
			}
		}
	}

	if !has_tpl_hit {
		result_type = c.get_jsx_element_type()
		if result_type == mem.nil_type_id {
			result_type = c.store.any_type
		}
	}

	// Build attribute object type and check against props_type (two-pass when generic tag needs inference)
	defer_ctx_sensitive := sfc_has_tp && sfc_sig_id != mem.nil_signature_id
	mut attr_props_buf := [8]PropertyInfo{}
	mut attr_res := c.check_jsx_attributes_into(attrs_node, props_type, defer_ctx_sensitive,
		unsafe { &attr_props_buf[0] }, 8)
	children_len := c.count_semantic_jsx_children(children_list)
	mut children_prop_name := ''
	if has_tpl_hit {
		if has_children_prop_name && children_len > 0 {
			children_prop_name = c.atom_text(children_atom)
		}
	} else {
		children_prop_name, has_children_prop_name = c.get_jsx_children_prop_name()
		children_atom = if has_children_prop_name {
			c.get_jsx_children_atom(children_prop_name)
		} else {
			mem.empty_atom_id
		}
	}
	ctx_children := if has_children_prop_name && !defer_ctx_sensitive
		&& props_type != mem.nil_type_id && (c.store.flags(props_type) & tf_any) == 0 {
		c.get_jsx_attr_ctx_type(props_type, children_atom)
	} else {
		mem.nil_type_id
	}
	children_ty, deferred_child_expr := c.check_jsx_children(children_list, ctx_children,
		defer_ctx_sensitive)
	mut has_children_in_provided := false
	if has_children_prop_name && children_len > 0 && children_ty != mem.nil_type_id {
		if !attr_res.props.any(it.name_atom == children_atom) {
			append_jsx_prop(mut attr_res, new_property_info(children_atom, children_ty))
		}
		has_children_in_provided = true
	} else if children_atom != mem.empty_atom_id {
		has_children_in_provided = attr_res.props.any(it.name_atom == children_atom)
	}
	if props_type != mem.nil_type_id && (c.store.flags(props_type) & tf_any) == 0
		&& !attr_res.has_any_spread {
		has_lma := !is_intrinsic && comp_tag_ty != mem.nil_type_id
			&& c.get_jsx_namespace_member_type_idx(4) != mem.nil_type_id
		if !sfc_has_tp {
			if attr_res.props.len == 0 && children_len == 0 {
				if has_tpl_hit && (tpl_flags & jsx_tpl_empty_props_ok) != 0 {
					free_jsx_attr_res(mut attr_res)
					return result_type
				}
				if !has_lma {
					m_key := u64(0x3_0000_0000) | u64(u32(props_type))
					if cached_m := c.jsx_attr_prop_cache.get(m_key) {
						if u32(cached_m) == 1 {
							free_jsx_attr_res(mut attr_res)
							return result_type
						}
					}
				}
			}
			mut target_props := mem.nil_type_id
			mut direct_ok := false
			mut has_req_prop := false
			mut tm := unsafe { &ResolvedMembers(nil) }
			if has_tpl_hit && (tpl_flags & jsx_tpl_direct_attrs_ok) != 0
				&& managed_tm_id != 0 {
				target_props = managed_props_type
				tm = c.store.members.get_unchecked(managed_tm_id)
				direct_ok = true
				has_req_prop = (tpl_flags & jsx_tpl_has_req_prop) != 0
			} else if !has_tpl_hit || managed_props_type == mem.nil_type_id {
				eff_pt := if has_lma {
					c.apply_jsx_library_managed_attributes(jsx_ns_sym, comp_tag_ty, props_type)
				} else {
					props_type
				}
				target_props = c.merge_jsx_intrinsic_attributes(eff_pt)
				tpf := c.store.flags(target_props)
				if (tpf & (tf_object | tf_intersection)) != 0 {
					tm = c.resolve_structured_type_members(target_props)
					if tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0 && tm.indices_len == 0
						&& tm.props_len > 0 {
						direct_ok = true
						has_req_prop = tm.has_required_prop
						if !tm.has_required_prop && !has_lma {
							c.jsx_attr_prop_cache.set(u64(0x3_0000_0000) | u64(u32(props_type)),
								mem.AtomId(1))
						}
					}
				}
			} else {
				target_props = managed_props_type
			}
			if direct_ok {
				mut all_req_present := !has_req_prop
				if has_req_prop && !attr_res.has_spread && attr_res.props.len > 0 {
					all_req_present = true
					for tpi in 0 .. tm.props_len {
						tp := c.store.prop_at(tm.props_start + tpi)
						if !tp.is_optional() {
							mut found_req := false
							for sp in attr_res.props {
								if sp.name_atom == tp.name_atom {
									found_req = true
									break
								}
							}
							if !found_req {
								all_req_present = false
								break
							}
						}
					}
				}
				if all_req_present {
					if !c.check_jsx_children_arity_mismatch(target_props, tm, children_prop_name,
						children_len, children_ty, has_children_in_provided, tag_name) {
						c.check_jsx_attrs_direct(attr_res.props, attr_res.has_spread,
							target_props, tm, tag_name)
					}
					free_jsx_attr_res(mut attr_res)
					return result_type
				}
			}
		}
		obj_flags := if attr_res.has_spread {
			of_object_literal | of_jsx_attributes
		} else {
			of_object_literal | of_fresh_literal | of_jsx_attributes
		}
		mut provided_obj := mem.nil_type_id
		if !sfc_has_tp {
			provided_obj = c.create_anonymous_object_type(attr_res.props,
				empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
				empty_view[IndexInfo](), obj_flags)
		} else if sfc_sig_id != mem.nil_signature_id {
			need_inst_sig := !sfc_is_ctor && result_type == c.store.any_type
			new_pt, inst_sig := c.infer_generic_jsx_component(attrs_node, sfc_sig_id,
				need_inst_sig, props_type, obj_flags, children_atom, deferred_child_expr,
				mut attr_res, mut &provided_obj)
			props_type = new_pt
			if need_inst_sig && inst_sig != mem.nil_signature_id {
				isig_ret := c.get_sig_ret_type(inst_sig)
				if isig_ret != mem.nil_type_id {
					result_type = isig_ret
				}
			}
		}
		// Merge JSX.IntrinsicAttributes (e.g. `key`) into expected props if available
		target_props := if !sfc_has_tp && managed_props_type != mem.nil_type_id {
			managed_props_type
		} else {
			eff_pt := if has_lma {
				c.apply_jsx_library_managed_attributes(jsx_ns_sym, comp_tag_ty, props_type)
			} else {
				props_type
			}
			c.merge_jsx_intrinsic_attributes(eff_pt)
		}
		if provided_obj == mem.nil_type_id {
			provided_obj = c.create_anonymous_object_type(attr_res.props,
				empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
				empty_view[IndexInfo](), obj_flags)
		}
		if !c.check_jsx_children_arity_mismatch(target_props, unsafe { nil },
			children_prop_name, children_len, children_ty, has_children_in_provided, tag_name) {
			c.check_type_assignable_to(provided_obj, target_props, tag_name)
		}
	} else if deferred_child_expr != mem.nil_node_id {
		c.check_expression(deferred_child_expr)
	}
	free_jsx_attr_res(mut attr_res)
	return result_type
}

fn (c &Checker) jsx_type_accepts_primitive_bits(ty mem.TypeId) u8 {
	if ty == mem.nil_type_id {
		return 0
	}
	d := c.store.get(ty)
	f := d.flags
	if (f & (tf_any | tf_unknown)) != 0 {
		return jsx_attr_acc_any | jsx_attr_acc_str | jsx_attr_acc_num | jsx_attr_acc_bool
	}
	mut bits := u8(0)
	if (f & tf_string) != 0 {
		bits |= jsx_attr_acc_str
	}
	if (f & tf_number) != 0 {
		bits |= jsx_attr_acc_num
	}
	if (f & tf_boolean) != 0 {
		bits |= jsx_attr_acc_bool
	}
	if (f & tf_union) != 0 {
		mut has_t := false
		mut has_f := false
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			mf := c.store.flags(m)
			if (mf & (tf_any | tf_unknown)) != 0 {
				return jsx_attr_acc_any | jsx_attr_acc_str | jsx_attr_acc_num | jsx_attr_acc_bool
			}
			if (mf & tf_string) != 0 {
				bits |= jsx_attr_acc_str
			}
			if (mf & tf_number) != 0 {
				bits |= jsx_attr_acc_num
			}
			if (mf & tf_boolean) != 0 {
				bits |= jsx_attr_acc_bool
			} else if (mf & tf_boolean_literal) != 0 {
				if c.store.get(m).scalar0 != 0 {
					has_t = true
				} else {
					has_f = true
				}
			}
		}
		if has_t && has_f {
			bits |= jsx_attr_acc_bool
		}
	}
	return bits
}

@[inline]
fn (c &Checker) jsx_attr_fast_accepts(s_prop_ty mem.TypeId, bits u8) bool {
	if (bits & jsx_attr_acc_any) != 0 {
		return true
	}
	if (bits & (jsx_attr_acc_str | jsx_attr_acc_num | jsx_attr_acc_bool)) == 0 {
		return false
	}
	sf := c.store.flags(s_prop_ty)
	if (sf & (tf_enum_literal | tf_enum)) != 0 {
		return false
	}
	if (bits & jsx_attr_acc_str) != 0 && (sf & tf_string_or_literal) != 0 {
		return true
	}
	if (bits & jsx_attr_acc_num) != 0 && (sf & tf_number_or_literal) != 0 {
		return true
	}
	if (bits & jsx_attr_acc_bool) != 0 && (sf & (tf_boolean | tf_boolean_literal)) != 0 {
		return true
	}
	return false
}

fn (mut c Checker) check_jsx_attrs_direct(props []PropertyInfo, has_spread bool, target_props mem.TypeId, tm &ResolvedMembers, tag_name mem.NodeId) bool {
	if props.len == 0 {
		return true
	}
	strict_null := c.strict_null_checks()
	exact_opt := c.exact_optional_property_types()
	is_fresh := !has_spread
	check_excess := is_fresh && !c.is_empty_object_type(target_props)
	can_memo_attr := c.resolving_members.count() == 0 && !c.suppress_errors
	mut jm := if can_memo_attr {
		c.ensure_jsx_managed_memo()
	} else {
		unsafe { &JsxManagedMemo(nil) }
	}
	mut has_common := false
	for sp in props {
		mut pass_idx := u64(0)
		mut acc_idx := u64(0)
		mut tp_found := false
		mut tp_opt := false
		mut tp_prop_ty := mem.nil_type_id
		memo_this := can_memo_attr && !sp.is_optional() && sp.name_atom != mem.empty_atom_id
		if memo_this {
			ah := ((u64(u32(target_props)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(sp.name_atom)) * u64(0xbf58_476d_1ce4_e5b9)) ^ (u64(u32(sp.prop_type)) * u64(0x94d0_49bb_1331_11eb)))
			pass_idx = (ah >> 54) & 1023
			mslot := unsafe { &jm.attr_pass[pass_idx] }
			if mslot.ok == 1 && mslot.target_props == u32(target_props)
				&& mslot.atom == u32(sp.name_atom) && mslot.s_ty == u32(sp.prop_type) {
				has_common = true
				continue
			}
			kh := ((u64(u32(target_props)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(sp.name_atom)) * u64(0xbf58_476d_1ce4_e5b9)))
			acc_idx = (kh >> 54) & 1023
			aslot := unsafe { &jm.attr_accept[acc_idx] }
			if (aslot.bits & u32(jsx_attr_acc_exists)) != 0
				&& aslot.target_props == u32(target_props)
				&& aslot.atom == u32(sp.name_atom) {
				abits := u8(aslot.bits)
				if c.jsx_attr_fast_accepts(sp.prop_type, abits) {
					has_common = true
					continue
				}
				tp_found = true
				tp_opt = (abits & jsx_attr_acc_opt) != 0
				tp_prop_ty = mem.TypeId(aslot.prop_type)
			}
		}
		if !tp_found {
			if tp := c.store.find_property_in_members(tm, sp.name_atom) {
				tp_found = true
				tp_opt = tp.is_optional()
				tp_prop_ty = tp.prop_type
				if memo_this {
					mut abits := jsx_attr_acc_exists | c.jsx_type_accepts_primitive_bits(tp_prop_ty)
					if tp_opt {
						abits |= jsx_attr_acc_opt
					}
					mut aslot := unsafe { &jm.attr_accept[acc_idx] }
					aslot.target_props = u32(target_props)
					aslot.atom = u32(sp.name_atom)
					aslot.prop_type = u32(tp_prop_ty)
					aslot.bits = u32(abits)
					if c.jsx_attr_fast_accepts(sp.prop_type, abits) {
						has_common = true
						continue
					}
				}
			}
		}
		if tp_found {
			has_common = true
			if sp.is_optional() && !tp_opt {
				if c.can_emit_diag() {
					obj_flags := if has_spread {
						of_object_literal | of_jsx_attributes
					} else {
						of_object_literal | of_fresh_literal | of_jsx_attributes
					}
					provided_obj := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](),
						empty_view[mem.SignatureId](), empty_view[IndexInfo](), obj_flags)
					c.error_at_node(tag_name, 2322, c.type_to_string(provided_obj),
						c.type_to_string(target_props))
				}
				return false
			}
			s_prop_ty := sp.prop_type
			mut t_prop_ty := tp_prop_ty
			if tp_opt && strict_null && !exact_opt
				&& (sp.is_optional() || (c.store.flags(s_prop_ty) & (tf_undefined | tf_any | tf_unknown | tf_void | tf_type_variable | tf_union)) != 0 || c.store.kind(s_prop_ty) in [
					.conditional,
					.indexed_access,
				]) {
				t_prop_ty = c.get_optional_type(t_prop_ty, true)
			}
			if !c.is_type_assignable_to(s_prop_ty, t_prop_ty) {
				sp_node := c.store.prop_decl_node(sp)
				err_node := if sp.decl_file() == c.sf.file_id && sp_node != mem.nil_node_id {
					sp_node
				} else {
					tag_name
				}
				c.check_type_assignable_to(s_prop_ty, t_prop_ty, err_node)
				return false
			}
			if memo_this {
				mut mslot := unsafe { &jm.attr_pass[pass_idx] }
				mslot.target_props = u32(target_props)
				mslot.atom = u32(sp.name_atom)
				mslot.s_ty = u32(s_prop_ty)
				mslot.ok = 1
			}
		} else if check_excess && !c.atom_text(sp.name_atom).contains('-') {
			if c.can_emit_diag() {
				sp_node := c.store.prop_decl_node(sp)
				err_node := if sp.decl_file() == c.sf.file_id && sp_node != mem.nil_node_id {
					sp_node
				} else {
					tag_name
				}
				c.error_at_node(err_node, 2353, c.atom_text(sp.name_atom),
					c.type_to_string(target_props))
			}
			return false
		}
	}
	if !has_common {
		if c.can_emit_diag() {
			obj_flags := if has_spread {
				of_object_literal | of_jsx_attributes
			} else {
				of_object_literal | of_fresh_literal | of_jsx_attributes
			}
			provided_obj := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](),
				empty_view[mem.SignatureId](), empty_view[IndexInfo](), obj_flags)
			c.error_at_node(tag_name, 2559, c.type_to_string(provided_obj),
				c.type_to_string(target_props))
		}
		return false
	}
	return true
}

fn (c &Checker) is_intrinsic_jsx_name(tag_name mem.NodeId) bool {
	k := c.sf.kind(tag_name)
	if k == .jsx_namespaced_name {
		return true
	}
	if k == .identifier {
		txt := c.sf.tree.identifier_text(tag_name)
		if txt.len > 0 {
			ch := txt[0]
			return (ch >= `a` && ch <= `z`) || ch == `_`
		}
	}
	return false
}

fn (c &Checker) get_jsx_tag_name_text(tag_name mem.NodeId) string {
	k := c.sf.kind(tag_name)
	if k == .identifier {
		return c.sf.tree.identifier_text(tag_name)
	}
	if k == .jsx_namespaced_name {
		ns := c.sf.tree.text_of(c.sf.tree.get_node_field_row(tag_name, &ast.slot_namespace))
		nm := c.sf.tree.text_of(c.sf.tree.name_of(tag_name))
		return '${ns}:${nm}'
	}
	return c.sf.tree.text_of(tag_name)
}

struct JsxAttrCheckResult {
mut:
	props          []PropertyInfo
	props_on_stack bool
	has_spread     bool
	has_any_spread bool
	skipped_attrs  []int
}

@[noinline]
fn spill_jsx_props_to_heap(mut attr_res JsxAttrCheckResult, p PropertyInfo) {
	new_cap := if attr_res.props.len < 8 { 16 } else { attr_res.props.len * 2 }
	mut heap_props := []PropertyInfo{cap: new_cap}
	for ep in attr_res.props {
		heap_props << ep
	}
	heap_props << p
	attr_res.props = heap_props
	attr_res.props_on_stack = false
}

@[inline]
fn append_jsx_prop(mut attr_res JsxAttrCheckResult, p PropertyInfo) {
	if attr_res.props_on_stack {
		if attr_res.props.len < attr_res.props.cap {
			n := attr_res.props.len
			unsafe {
				(&PropertyInfo(attr_res.props.data))[n] = p
				attr_res.props.len = n + 1
			}
			return
		}
		spill_jsx_props_to_heap(mut attr_res, p)
		return
	}
	attr_res.props << p
}

fn (mut c Checker) upsert_jsx_attr_prop(mut attr_res JsxAttrCheckResult, p PropertyInfo) {
	if p.name_atom != mem.empty_atom_id {
		for i in 0 .. attr_res.props.len {
			if attr_res.props[i].name_atom == p.name_atom {
				attr_res.props[i] = p
				return
			}
		}
	}
	append_jsx_prop(mut attr_res, p)
}

@[inline]
fn (mut c Checker) get_jsx_attr_ctx_type(expected_props mem.TypeId, atom mem.AtomId) mem.TypeId {
	if expected_props == mem.nil_type_id || (c.store.flags(expected_props) & tf_any) != 0 {
		return mem.nil_type_id
	}
	if c.resolving_members.count() == 0 && atom != mem.empty_atom_id {
		mut jm := c.ensure_jsx_managed_memo()
		ch := ((u64(u32(expected_props)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(atom)) * u64(0xbf58_476d_1ce4_e5b9)))
		cidx := (ch >> 53) & 2047
		mut cslot := unsafe { &jm.ctx_props[cidx] }
		if cslot.hit == 1 && cslot.props_ty == u32(expected_props) && cslot.atom == u32(atom) {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.jsx_attr_ctx_hits++
				}
			}
			return mem.TypeId(cslot.ctx_ty)
		}
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.jsx_attr_ctx_misses++
			}
		}
		l2_ok := c.can_read_jsx_l2() && u32(expected_props) < jsx_l2_id_limit
			&& u32(atom) < jsx_l2_id_limit
		l2_key := if l2_ok {
			jsx_l2_tag_ctx_prop | (u64(u32(expected_props)) << 28) | u64(u32(atom))
		} else {
			u64(0)
		}
		if l2_ok {
			if cached_l2 := c.jsx_l2_get(l2_key) {
				ctx_l2 := mem.TypeId(u32(cached_l2))
				cslot.props_ty = u32(expected_props)
				cslot.atom = u32(atom)
				cslot.ctx_ty = u32(ctx_l2)
				cslot.hit = 1
				return ctx_l2
			}
		}
		dseq0 := c.def_cycle_seq
		cseq0 := c.rules.cycle_seq
		lseq0 := c.rules.limit_seq
		ctx_ty := c.get_type_of_property_of_contextual_type_atom(expected_props, atom)
		cslot.props_ty = u32(expected_props)
		cslot.atom = u32(atom)
		cslot.ctx_ty = u32(ctx_ty)
		cslot.hit = 1
		if l2_ok && !c.suppress_errors && c.def_cycle_seq == dseq0
			&& c.rules.cycle_seq == cseq0 && c.rules.limit_seq == lseq0 {
			c.jsx_l2_put(l2_key, (u64(1) << 32) | u64(u32(ctx_ty)))
		}
		return ctx_ty
	}
	return c.get_type_of_property_of_contextual_type_atom(expected_props, atom)
}

fn (mut c Checker) check_jsx_attributes_into(attrs_node mem.NodeId, expected_props mem.TypeId, defer_ctx_sensitive bool, stack_buf &PropertyInfo, stack_cap int) JsxAttrCheckResult {
	if attrs_node == mem.nil_node_id {
		return JsxAttrCheckResult{}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.jsx_attr_calls++
		}
	}
	props_list_id := c.sf.tree.properties_of(attrs_node)
	props_len := if props_list_id != mem.nil_node_list_id {
		c.sf.tree.list_len(props_list_id)
	} else {
		0
	}
	mut res := JsxAttrCheckResult{}
	if props_len + 1 <= stack_cap && !isnil(stack_buf) {
		res.props = unsafe {
			array{
				data:         voidptr(stack_buf)
				len:          0
				cap:          stack_cap
				element_size: int(sizeof(PropertyInfo))
				flags:        .noscan_data | .is_slice
			}
		}
		res.props_on_stack = true
	} else if props_len > 0 {
		res.props = []PropertyInfo{cap: props_len}
	}
	for pi in 0 .. props_len {
		attr := c.sf.tree.list_at(props_list_id, pi)
		ak := c.sf.kind(attr)
		if ak == .jsx_attribute {
			name_node := c.sf.tree.name_of(attr)
			init := c.sf.tree.initializer_of(attr)
			if defer_ctx_sensitive && init != mem.nil_node_id
				&& c.sf.kind(init) == .jsx_expression {
				expr := c.sf.tree.expression_of(init)
				if expr != mem.nil_node_id && c.is_context_sensitive_expr(expr) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.jsx_attr_skipped_queued++
						}
					}
					res.skipped_attrs << pi
					continue
				}
			}
			atom := if c.sf.kind(name_node) == .identifier {
				na := c.sf.tree.identifier_atom(name_node)
				if na != mem.empty_atom_id {
					na
				} else {
					c.intern_atom(c.get_jsx_tag_name_text(name_node))
				}
			} else {
				c.intern_atom(c.get_jsx_tag_name_text(name_node))
			}
			mut val_ty := c.store.true_type
			if init != mem.nil_node_id {
				if c.sf.kind(init) == .jsx_expression {
					expr := c.sf.tree.expression_of(init)
					if expr != mem.nil_node_id {
						ctx_ty := c.get_jsx_attr_ctx_type(expected_props, atom)
						val_ty = if ctx_ty != mem.nil_type_id {
							c.check_expression_with_contextual_type(expr, ctx_ty)
						} else {
							c.check_expression(expr)
						}
					}
				} else {
					val_ty = c.check_expression(init)
				}
			}
			append_jsx_prop(mut res, make_simple_prop(atom, nil_global_symbol_id, val_ty,
				0, c.sf.file_id, attr))
		} else if ak == .jsx_spread_attribute {
			res.has_spread = true
			expr := c.sf.tree.expression_of(attr)
			sp_ty := c.check_expression(expr)
			spf := c.store.flags(sp_ty)
			if !c.is_valid_jsx_spread_type(sp_ty, 0) {
				if c.can_emit_diag() && expr != mem.nil_node_id {
					c.error_at_node(expr, 2698)
				}
				res.has_any_spread = true
			} else if (spf & tf_any) != 0 {
				res.has_any_spread = true
			} else if (spf & (tf_object | tf_intersection)) != 0 {
				rm := c.resolve_structured_type_members(sp_ty)
				for spi in 0 .. rm.props_len {
					append_jsx_prop(mut res, *c.store.props.get(rm.props_start + spi))
				}
			} else if (spf & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
				res.has_any_spread = true
			}
		}
	}
	return res
}

fn (c &Checker) is_definitely_falsy_jsx_spread_type(t mem.TypeId) bool {
	if t == mem.nil_type_id {
		return false
	}
	d := c.store.get(t)
	if (d.flags & (tf_undefined | tf_null | tf_void | tf_never)) != 0 {
		return true
	}
	if (d.flags & tf_boolean_literal) != 0 {
		return d.scalar0 == 0
	}
	if (d.flags & tf_string_literal) != 0 {
		return c.atom_text(mem.AtomId(d.scalar0)).len == 0
	}
	if (d.flags & tf_number_literal) != 0 {
		return d.scalar0 == 0 && d.scalar1 == 0
	}
	if (d.flags & tf_big_int_literal) != 0 {
		return c.atom_text(mem.AtomId(d.scalar0)) == '0'
	}
	return false
}

fn (mut c Checker) is_valid_jsx_spread_type(t mem.TypeId, depth int) bool {
	if t == mem.nil_type_id || t == c.store.error_type || t == c.store.wildcard_type || depth > 8 {
		return true
	}
	d := c.store.get(t)
	f := d.flags
	if (f & (tf_any | tf_non_primitive | tf_object)) != 0 {
		return true
	}
	if (f & tf_type_parameter) != 0 {
		con := d.type0
		if con == mem.nil_type_id || con == c.store.error_type || con == c.store.wildcard_type {
			return true
		}
		if (c.store.flags(con) & tf_any) != 0 {
			// Match TS getConstraintFromTypeParameter: explicit non-error `extends any`
			// resolves to `unknown` as its base constraint, which cannot be spread.
			return false
		}
		return c.is_valid_jsx_spread_type(con, depth + 1)
	}
	if (f & tf_instantiable_non_primitive) != 0 {
		con := c.get_base_constraint_of_type(t)
		if con == mem.nil_type_id || con == t || con == c.store.error_type {
			return true
		}
		return c.is_valid_jsx_spread_type(con, depth + 1)
	}
	if (f & tf_union) != 0 {
		mut any_non_falsy := false
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if c.is_definitely_falsy_jsx_spread_type(m) {
				continue
			}
			any_non_falsy = true
			if !c.is_valid_jsx_spread_type(m, depth + 1) {
				return false
			}
		}
		return any_non_falsy
	}
	if (f & tf_intersection) != 0 {
		if d.scalar1 == 0 {
			return false
		}
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if !c.is_valid_jsx_spread_type(m, depth + 1) {
				return false
			}
		}
		return true
	}
	return false
}

struct JsxSkippedClass {
mut:
	in_param_mask     u64
	in_non_param_mask u64
	prod_ret_mask     u64
	zero_param_mask   u64
	zero_param_extra  []int
}

@[inline]
fn (sk &JsxSkippedClass) is_zero_param(si int) bool {
	if si < 64 {
		return (sk.zero_param_mask & (u64(1) << si)) != 0
	}
	return si in sk.zero_param_extra
}

@[inline]
fn (c &Checker) jsx_is_zero_param_fn_expr(node mem.NodeId) bool {
	mut cur := node
	for cur != mem.nil_node_id && c.sf.kind(cur) == .parenthesized_expression {
		cur = c.sf.tree.expression_of(cur)
	}
	if cur == mem.nil_node_id {
		return false
	}
	k := c.sf.kind(cur)
	if k != .arrow_function && k != .function_expression {
		return false
	}
	return c.sf.tree.list_len(c.sf.tree.parameters_of(cur)) == 0
		&& c.sf.tree.type_of(cur) == mem.nil_node_id
}

fn (mut c Checker) jsx_cond_branch_mentions_param(d &TypeData, is_true bool, tp mem.TypeId, depth int, check_obj_props bool) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return true
	}
	if c.jsx_type_mentions_param(tmpl, tp, depth, check_obj_props) {
		return true
	}
	if tm == nil_mapper_id {
		return false
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		if c.jsx_type_mentions_param(tbuf[i], tp, depth, check_obj_props) {
			return true
		}
	}
	return false
}

pub fn (mut c Checker) jsx_type_mentions_param(t mem.TypeId, tp mem.TypeId, depth int, check_obj_props bool) bool {
	if t == mem.nil_type_id || depth > 8 {
		return false
	}
	if t == tp {
		return true
	}
	d := c.store.get(t)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(t) }
	if (tv & 3) == 1 {
		return false
	}
	pm := c.store.get_tp_mask_shared(t)
	if pm != 0 && (pm & (u64(1) << (u32(tp) & 63))) == 0 {
		return false
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference
		|| d.kind == .template_literal {
		for i in 0 .. d.scalar1 {
			if c.jsx_type_mentions_param(c.store.type_list_at(d.scalar0 + i), tp, depth + 1,
				check_obj_props) {
				return true
			}
		}
		return false
	}
	if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if c.jsx_type_mentions_param(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				tp, depth + 1, check_obj_props) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_object) != 0 {
		if (d.object_flags & of_single_signature_type) != 0 {
			sid := mem.SignatureId(d.scalar0)
			if sid != mem.nil_signature_id {
				s := c.store.get_sig(sid)
				for si in 0 .. s.params_len {
					pty := c.get_sig_param_type_raw(sid, si)
					if pty != mem.nil_type_id
						&& c.jsx_type_mentions_param(pty, tp, depth + 1, false) {
						return true
					}
				}
				rty := c.get_sig_ret_type(sid)
				if rty != mem.nil_type_id
					&& c.jsx_type_mentions_param(rty, tp, depth + 1, check_obj_props) {
					return true
				}
			}
			return false
		}
		mid := c.store.get_members_id(t)
		if mid != 0 {
			tm := c.store.members.get_unchecked(mid)
			for ci in 0 .. tm.call_sigs_len {
				sid := c.store.sig_list_at(tm.call_sigs_start + ci)
				s := c.store.get_sig(sid)
				for si in 0 .. s.params_len {
					pty := c.get_sig_param_type_raw(sid, si)
					if pty != mem.nil_type_id
						&& c.jsx_type_mentions_param(pty, tp, depth + 1, false) {
						return true
					}
				}
				rty := c.get_sig_ret_type(sid)
				if rty != mem.nil_type_id
					&& c.jsx_type_mentions_param(rty, tp, depth + 1, check_obj_props) {
					return true
				}
			}
			if check_obj_props && tm.props_len <= 16 {
				for pi in 0 .. tm.props_len {
					pty := c.store.prop_at(tm.props_start + pi).prop_type
					if pty != mem.nil_type_id
						&& c.jsx_type_mentions_param(pty, tp, depth + 1, true) {
						return true
					}
				}
			}
		}
	}
	if d.type0 != mem.nil_type_id
		&& c.jsx_type_mentions_param(d.type0, tp, depth + 1, check_obj_props) {
		return true
	}
	if d.type1 != mem.nil_type_id
		&& c.jsx_type_mentions_param(d.type1, tp, depth + 1, check_obj_props) {
		return true
	}
	if d.kind == .conditional {
		if c.jsx_cond_branch_mentions_param(d, true, tp, depth + 1, check_obj_props) {
			return true
		}
		d_after := c.store.get(t)
		if c.jsx_cond_branch_mentions_param(d_after, false, tp, depth + 1, check_obj_props) {
			return true
		}
	} else if d.kind == .mapped {
		ex := c.store.type_extra_of(d)
		if ex.type2 != mem.nil_type_id
			&& c.jsx_type_mentions_param(ex.type2, tp, depth + 1, check_obj_props) {
			return true
		}
		if ex.type3 != mem.nil_type_id
			&& c.jsx_type_mentions_param(ex.type3, tp, depth + 1, check_obj_props) {
			return true
		}
	}
	return false
}

fn (mut c Checker) jsx_type_tp_mask(t mem.TypeId, tp_list []mem.TypeId, tp_bloom u64, check_obj_props bool) u64 {
	if t == mem.nil_type_id {
		return 0
	}
	d := c.store.get(t)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return 0
	}
	if d.kind == .type_parameter {
		for ti, tp in tp_list {
			if t == tp {
				return u64(1) << ti
			}
		}
		return 0
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(t) }
	if (tv & 3) == 1 {
		return 0
	}
	pm := c.store.get_tp_mask_shared(t)
	if pm != 0 && (pm & tp_bloom) == 0 {
		return 0
	}
	mut mask := u64(0)
	for ti, tp in tp_list {
		if pm != 0 && (pm & (u64(1) << (u32(tp) & 63))) == 0 {
			continue
		}
		if c.jsx_type_mentions_param(t, tp, 0, check_obj_props) {
			mask |= u64(1) << ti
		}
	}
	return mask
}

fn (mut c Checker) jsx_classify_skipped_attrs(attrs_node mem.NodeId, skipped_attrs []int, raw_props_type mem.TypeId, tp_list []mem.TypeId, tp_bloom u64, uninferred_mask u64) JsxSkippedClass {
	if attrs_node == mem.nil_node_id || raw_props_type == mem.nil_type_id || tp_list.len == 0 {
		return JsxSkippedClass{}
	}
	mut sk := JsxSkippedClass{}
	props_list_id := c.sf.tree.properties_of(attrs_node)
	for si, pi in skipped_attrs {
		attr := c.sf.tree.list_at(props_list_id, pi)
		name_node := c.sf.tree.name_of(attr)
		init := c.sf.tree.initializer_of(attr)
		expr := if init != mem.nil_node_id && c.sf.kind(init) == .jsx_expression {
			c.sf.tree.expression_of(init)
		} else {
			mem.nil_node_id
		}
		is_zero_param := c.jsx_is_zero_param_fn_expr(expr)
		atom := if c.sf.kind(name_node) == .identifier {
			na := c.sf.tree.identifier_atom(name_node)
			if na != mem.empty_atom_id {
				na
			} else {
				c.intern_atom(c.get_jsx_tag_name_text(name_node))
			}
		} else {
			c.intern_atom(c.get_jsx_tag_name_text(name_node))
		}
		ctx_ty := c.get_jsx_attr_ctx_type(raw_props_type, atom)
		if ctx_ty == mem.nil_type_id {
			continue
		}
		cd := c.store.get(ctx_ty)
		if (cd.flags & tf_object) != 0 && (cd.object_flags & of_single_signature_type) != 0 {
			sid := mem.SignatureId(cd.scalar0)
			if sid != mem.nil_signature_id {
				s := c.store.get_sig(sid)
				for p_idx in 0 .. s.params_len {
					pty := c.get_sig_param_type_raw(sid, p_idx)
					if pty != mem.nil_type_id {
						sk.in_param_mask |= c.jsx_type_tp_mask(pty, tp_list, tp_bloom, false)
					}
				}
				rty := c.get_sig_ret_type(sid)
				if rty != mem.nil_type_id {
					rmask := c.jsx_type_tp_mask(rty, tp_list, tp_bloom, is_zero_param)
					sk.in_non_param_mask |= rmask
					if is_zero_param && (rmask & uninferred_mask) != 0 {
						sk.prod_ret_mask |= rmask
						if si < 64 {
							sk.zero_param_mask |= u64(1) << si
						} else {
							sk.zero_param_extra << si
						}
					}
				}
			}
			continue
		}
		sigs := c.get_call_signatures_of_type(ctx_ty)
		if sigs.len > 0 {
			mut mark_zero_prod := false
			for sid in sigs {
				s := c.store.get_sig(sid)
				for p_idx in 0 .. s.params_len {
					pty := c.get_sig_param_type_raw(sid, p_idx)
					if pty != mem.nil_type_id {
						sk.in_param_mask |= c.jsx_type_tp_mask(pty, tp_list, tp_bloom, false)
					}
				}
				rty := c.get_sig_ret_type(sid)
				if rty != mem.nil_type_id {
					rmask := c.jsx_type_tp_mask(rty, tp_list, tp_bloom, is_zero_param)
					sk.in_non_param_mask |= rmask
					if is_zero_param && (rmask & uninferred_mask) != 0 {
						sk.prod_ret_mask |= rmask
						mark_zero_prod = true
					}
				}
			}
			if mark_zero_prod {
				if si < 64 {
					sk.zero_param_mask |= u64(1) << si
				} else {
					sk.zero_param_extra << si
				}
			}
		} else {
			sk.in_non_param_mask |= c.jsx_type_tp_mask(ctx_ty, tp_list, tp_bloom, false)
		}
	}
	return sk
}

// mode: 0 = all skipped attrs, 1 = only zero-param producer attrs, 2 = only non-producer attrs
fn (mut c Checker) check_jsx_skipped_attributes_filtered(attrs_node mem.NodeId, expected_props mem.TypeId, mut res JsxAttrCheckResult, sk JsxSkippedClass, mode int) {
	if attrs_node == mem.nil_node_id || res.skipped_attrs.len == 0 {
		return
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.jsx_skipped_attr_calls++
			pw.jsx_skipped_attr_items += u64(res.skipped_attrs.len)
		}
	}
	props_list_id := c.sf.tree.properties_of(attrs_node)
	for si, pi in res.skipped_attrs {
		if mode != 0 {
			is_zp := sk.is_zero_param(si)
			if (mode == 1 && !is_zp) || (mode == 2 && is_zp) {
				continue
			}
		}
		attr := c.sf.tree.list_at(props_list_id, pi)
		name_node := c.sf.tree.name_of(attr)
		init := c.sf.tree.initializer_of(attr)
		atom := if c.sf.kind(name_node) == .identifier {
			na := c.sf.tree.identifier_atom(name_node)
			if na != mem.empty_atom_id {
				na
			} else {
				c.intern_atom(c.get_jsx_tag_name_text(name_node))
			}
		} else {
			c.intern_atom(c.get_jsx_tag_name_text(name_node))
		}
		mut val_ty := c.store.true_type
		if init != mem.nil_node_id && c.sf.kind(init) == .jsx_expression {
			expr := c.sf.tree.expression_of(init)
			if expr != mem.nil_node_id {
				ctx_ty := c.get_jsx_attr_ctx_type(expected_props, atom)
				val_ty = if ctx_ty != mem.nil_type_id {
					c.check_expression_with_contextual_type(expr, ctx_ty)
				} else {
					c.check_expression(expr)
				}
			}
		}
		c.upsert_jsx_attr_prop(mut res, make_simple_prop(atom, nil_global_symbol_id, val_ty,
			0, c.sf.file_id, attr))
	}
}

fn (mut c Checker) check_jsx_skipped_attributes(attrs_node mem.NodeId, expected_props mem.TypeId, mut res JsxAttrCheckResult) {
	c.check_jsx_skipped_attributes_filtered(attrs_node, expected_props, mut res,
		JsxSkippedClass{}, 0)
}

fn (mut c Checker) check_jsx_children(children_list mem.NodeListId, ctx_children mem.TypeId, defer_ctx_expr bool) (mem.TypeId, mem.NodeId) {
	clen := if children_list != mem.nil_node_list_id {
		c.sf.tree.list_len(children_list)
	} else {
		0
	}
	if clen == 0 {
		return mem.nil_type_id, mem.nil_node_id
	}
	mut sig_count := 0
	mut single_expr_node := mem.nil_node_id
	for ci in 0 .. clen {
		ch := c.sf.tree.list_at(children_list, ci)
		ck := c.sf.kind(ch)
		if ck == .jsx_text_all_white_spaces {
			continue
		}
		sig_count++
		if sig_count == 1 && ck == .jsx_expression {
			single_expr_node = c.sf.tree.expression_of(ch)
		} else {
			single_expr_node = mem.nil_node_id
		}
	}
	if sig_count == 1 && single_expr_node != mem.nil_node_id {
		if defer_ctx_expr && c.is_context_sensitive_expr(single_expr_node) {
			return mem.nil_type_id, single_expr_node
		}
		ty := if ctx_children != mem.nil_type_id {
			c.check_expression_with_contextual_type(single_expr_node, ctx_children)
		} else {
			c.check_expression(single_expr_node)
		}
		return ty, mem.nil_node_id
	}
	mut s_ch := [8]mem.TypeId{}
	mut s_n := 0
	mut h_ch := if clen > 8 { []mem.TypeId{cap: clen} } else { []mem.TypeId{} }
	can_defer_jsx := clen >= 6 && c.deferred_check_active && !c.is_part_worker
		&& c.flow_depth == 0 && !c.suppress_errors && c.file_idx == c.checking_file_idx
		&& c.active_collect_fn == mem.nil_node_id
		&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
		&& c.resolving_type_nodes.count() == 0 && c.in_progress_props.len == 0
	defer_jsx_elem := if can_defer_jsx { c.get_jsx_element_type() } else { mem.nil_type_id }
	for ci in 0 .. clen {
		ch := c.sf.tree.list_at(children_list, ci)
		ck := c.sf.kind(ch)
		mut cty := mem.nil_type_id
		match ck {
			.jsx_text {
				cty = c.store.string_type
			}
			.jsx_text_all_white_spaces {}
			.jsx_expression {
				expr := c.sf.tree.expression_of(ch)
				if expr != mem.nil_node_id {
					cty = c.check_expression(expr)
				}
			}
			.jsx_element, .jsx_self_closing_element, .jsx_fragment {
				if defer_jsx_elem != mem.nil_type_id
					&& (c.sf.end(ch) - c.sf.pos(ch)) >= 512 {
					is_intrinsic_or_frag := if ck == .jsx_fragment {
						true
					} else if ck == .jsx_self_closing_element {
						c.is_intrinsic_jsx_name(c.sf.tree.get_node_field_row(ch, &ast.slot_tag_name))
					} else {
						op := c.sf.tree.get_node_field_row(ch, &ast.slot_opening_element)
						op != mem.nil_node_id
							&& c.is_intrinsic_jsx_name(c.sf.tree.get_node_field_row(op,
								&ast.slot_tag_name))
					}
					if is_intrinsic_or_frag {
						c.deferred_check_items << DeferredCheckItem{
							node: ch
							kind: 1
						}
						cty = defer_jsx_elem
					} else {
						cty = c.check_expression(ch)
					}
				} else {
					cty = c.check_expression(ch)
				}
			}
			else {}
		}
		if cty != mem.nil_type_id {
			if clen <= 8 {
				s_ch[s_n] = cty
				s_n++
			} else {
				h_ch << cty
			}
		}
	}
	if clen <= 8 {
		if s_n == 0 {
			return mem.nil_type_id, mem.nil_node_id
		}
		if s_n == 1 {
			return s_ch[0], mem.nil_node_id
		}
		return c.create_array_type(c.get_union_type(ptr_view(unsafe { &s_ch[0] }, s_n)),
			false), mem.nil_node_id
	}
	if h_ch.len == 0 {
		unsafe {
			h_ch.free()
		}
		return mem.nil_type_id, mem.nil_node_id
	}
	if h_ch.len == 1 {
		c0 := h_ch[0]
		unsafe {
			h_ch.free()
		}
		return c0, mem.nil_node_id
	}
	u_ch := c.get_union_type(h_ch)
	unsafe {
		h_ch.free()
	}
	return c.create_array_type(u_ch, false), mem.nil_node_id
}

fn (mut c Checker) get_jsx_namespace_symbol() GlobalSymbolId {
	if !isnil(c.sf) {
		if cached := c.jsx_ns_cache.get(u64(c.sf.file_id)) {
			return GlobalSymbolId(cached - 1)
		}
	}
	res := c.compute_jsx_namespace_symbol()
	if !isnil(c.sf) {
		c.jsx_ns_cache.set(u64(c.sf.file_id), u32(res) + 1)
	}
	return res
}

fn (mut c Checker) compute_jsx_namespace_symbol() GlobalSymbolId {
	jsx_atom := c.jsx_atom
	if c.env.options.jsx_factory != '' && !isnil(c.sf) {
		stmts := c.sf.statement_nodes()
		if stmts.len > 0 {
			parts := c.env.options.jsx_factory.split('.')
			defer {
				unsafe {
					parts.free()
				}
			}
			mut cur_sym := c.resolve_name(stmts[0], parts[0], binder.sym_namespace | binder.sym_value | binder.sym_alias)
			if cur_sym != nil_global_symbol_id {
				cur_sym = c.resolve_alias(cur_sym)
				if parts.len > 1 {
					for pi in 1 .. parts.len - 1 {
						part_atom := c.intern_atom(parts[pi])
						if nxt := c.env.get_export(cur_sym, part_atom) {
							cur_sym = c.resolve_alias(nxt)
						} else {
							cur_sym = nil_global_symbol_id
							break
						}
					}
				}
				if cur_sym != nil_global_symbol_id {
					if jid := c.env.get_export(cur_sym, jsx_atom) {
						return c.resolve_alias(jid)
					}
					if eq := c.env.get_export(cur_sym, c.export_eq_atom) {
						req := c.resolve_alias(eq)
						if jid := c.env.get_export(req, jsx_atom) {
							return c.resolve_alias(jid)
						}
					}
				}
			}
		}
	}
	if !isnil(c.sf) {
		stmts := c.sf.statement_nodes()
		if stmts.len > 0 {
			local_jsx := c.resolve_name(stmts[0], 'JSX', binder.sym_namespace | binder.sym_alias)
			if local_jsx != nil_global_symbol_id {
				return c.resolve_alias(local_jsx)
			}
		}
	}
	jsx_sym := c.env.lookup_global('JSX')
	if jsx_sym != nil_global_symbol_id {
		return c.resolve_alias(jsx_sym)
	}
	mut cand_buf := [2]string{}
	mut cand_n := 0
	if c.env.options.react_namespace != '' && c.env.options.react_namespace != 'React' {
		cand_buf[cand_n] = c.env.options.react_namespace
		cand_n++
	}
	cand_buf[cand_n] = 'React'
	cand_n++
	for ci in 0 .. cand_n {
		cname := cand_buf[ci]
		if !isnil(c.sf) {
			stmts := c.sf.statement_nodes()
			if stmts.len > 0 {
				lsym := c.resolve_name(stmts[0], cname, binder.sym_namespace | binder.sym_value | binder.sym_alias)
				if lsym != nil_global_symbol_id {
					resolved_r := c.resolve_alias(lsym)
					if jid := c.env.get_export(resolved_r, jsx_atom) {
						return c.resolve_alias(jid)
					}
					if eq := c.env.get_export(resolved_r, c.export_eq_atom) {
						req := c.resolve_alias(eq)
						if jid := c.env.get_export(req, jsx_atom) {
							return c.resolve_alias(jid)
						}
					}
				}
			}
		}
		if rsym := c.env.globals[c.intern_atom(cname)] {
			resolved_r := c.resolve_alias(rsym)
			if jid := c.env.get_export(resolved_r, jsx_atom) {
				return c.resolve_alias(jid)
			}
			if eq := c.env.get_export(resolved_r, c.export_eq_atom) {
				req := c.resolve_alias(eq)
				if jid := c.env.get_export(req, jsx_atom) {
					return c.resolve_alias(jid)
				}
			}
		}
	}
	// Check `jsxImportSource` runtime, `react/jsx-runtime`, `react/jsx-dev-runtime`, or `react` module exports for `JSX`
	mut mod_buf := [6]string{}
	mut mod_n := 0
	if c.env.options.jsx_import_source != '' {
		mod_buf[mod_n] = '${c.env.options.jsx_import_source}/jsx-runtime'
		mod_n++
		mod_buf[mod_n] = '${c.env.options.jsx_import_source}/jsx-dev-runtime'
		mod_n++
		mod_buf[mod_n] = c.env.options.jsx_import_source
		mod_n++
	}
	mod_buf[mod_n] = 'react/jsx-runtime'
	mod_n++
	mod_buf[mod_n] = 'react/jsx-dev-runtime'
	mod_n++
	mod_buf[mod_n] = 'react'
	mod_n++
	for mi in 0 .. mod_n {
		mod_name := mod_buf[mi]
		amb := c.env.lookup_ambient_module(mod_name)
		if amb != nil_global_symbol_id {
			if jid := c.env.get_export(amb, jsx_atom) {
				return c.resolve_alias(jid)
			}
			if eq := c.env.get_export(amb, c.export_eq_atom) {
				req := c.resolve_alias(eq)
				if jid := c.env.get_export(req, jsx_atom) {
					return c.resolve_alias(jid)
				}
			}
		}
		if !isnil(c.sf) {
			target_fid := c.env.resolve_import_node(c.sf.file_id, mem.nil_node_id, mod_name)
			if target_fid != mem.nil_file_id {
				t_idx := c.env.file_index(target_fid)
				if t_idx >= 0 && c.env.module_symbols[t_idx] != nil_global_symbol_id {
					msym := c.env.module_symbols[t_idx]
					if jid := c.env.get_export(msym, jsx_atom) {
						return c.resolve_alias(jid)
					}
					if eq := c.env.get_export(msym, c.export_eq_atom) {
						req := c.resolve_alias(eq)
						if jid := c.env.get_export(req, jsx_atom) {
							return c.resolve_alias(jid)
						}
					}
				}
			}
		}
	}
	return nil_global_symbol_id
}

fn (mut c Checker) jsx_member_atom(idx int) mem.AtomId {
	if !c.jsx_atoms_init {
		c.jsx_atoms_init = true
		c.jsx_member_atoms = [
			c.intern_atom('Element'),
			c.intern_atom('IntrinsicElements'),
			c.intern_atom('ElementAttributesProperty'),
			c.intern_atom('IntrinsicAttributes'),
			c.intern_atom('LibraryManagedAttributes'),
		]!
	}
	return c.jsx_member_atoms[idx]
}

fn (mut c Checker) get_jsx_namespace_member_type_idx(idx int) mem.TypeId {
	jsx_sym := c.get_jsx_namespace_symbol()
	if jsx_sym == nil_global_symbol_id {
		return mem.nil_type_id
	}
	atom := c.jsx_member_atom(idx)
	key := (u64(jsx_sym) << 32) | u64(atom)
	if cached := c.jsx_member_types.get(key) {
		return cached
	}
	mut res := mem.nil_type_id
	if mid := c.env.get_export(jsx_sym, atom) {
		res = c.get_declared_type_of_symbol(mid)
	}
	c.jsx_member_types.set(key, res)
	return res
}

fn (mut c Checker) get_jsx_namespace_member_type(member_name string) mem.TypeId {
	match member_name {
		'Element' { return c.get_jsx_namespace_member_type_idx(0) }
		'IntrinsicElements' { return c.get_jsx_namespace_member_type_idx(1) }
		'ElementAttributesProperty' { return c.get_jsx_namespace_member_type_idx(2) }
		'IntrinsicAttributes' { return c.get_jsx_namespace_member_type_idx(3) }
		'LibraryManagedAttributes' { return c.get_jsx_namespace_member_type_idx(4) }
		else {}
	}
	jsx_sym := c.get_jsx_namespace_symbol()
	if jsx_sym == nil_global_symbol_id {
		return mem.nil_type_id
	}
	atom := c.intern_atom(member_name)
	key := (u64(jsx_sym) << 32) | u64(atom)
	if cached := c.jsx_member_types.get(key) {
		return cached
	}
	mut res := mem.nil_type_id
	if mid := c.env.get_export(jsx_sym, atom) {
		res = c.get_declared_type_of_symbol(mid)
	}
	c.jsx_member_types.set(key, res)
	return res
}

fn (mut c Checker) get_jsx_element_type() mem.TypeId {
	return c.get_jsx_namespace_member_type_idx(0)
}

fn (mut c Checker) get_jsx_intrinsic_elements_type() mem.TypeId {
	return c.get_jsx_namespace_member_type_idx(1)
}

fn (mut c Checker) get_jsx_element_attributes_property_atom() mem.AtomId {
	ty := c.get_jsx_namespace_member_type_idx(2)
	if ty == mem.nil_type_id {
		return mem.empty_atom_id
	}
	if cached := c.jsx_attr_prop_cache.get(u64(ty)) {
		return cached
	}
	rm := c.resolve_structured_type_members(ty)
	res := if rm.props_len > 0 {
		c.store.props.get(rm.props_start).name_atom
	} else {
		mem.empty_atom_id
	}
	c.jsx_attr_prop_cache.set(u64(ty), res)
	return res
}

fn (mut c Checker) get_jsx_element_attributes_property_name() string {
	atom := c.get_jsx_element_attributes_property_atom()
	return if atom != mem.empty_atom_id { c.atom_text(atom) } else { '' }
}

fn (mut c Checker) merge_jsx_intrinsic_attributes_inner(props_ty mem.TypeId, check_managed_l2 bool) mem.TypeId {
	ia := c.get_jsx_namespace_member_type_idx(3)
	if ia != mem.nil_type_id {
		mkey := (u64(u32(ia)) << 32) | u64(u32(props_ty))
		if cached := c.jsx_merged_props.get(mkey) {
			return cached
		}
		l2_ok := c.can_read_jsx_l2() && u32(ia) < jsx_l2_id_limit
			&& u32(props_ty) < jsx_l2_id_limit
		l2_merged_key := if l2_ok {
			jsx_l2_tag_merged | (u64(u32(ia)) << 28) | u64(u32(props_ty))
		} else {
			u64(0)
		}
		if l2_ok {
			if check_managed_l2 {
				l2_managed_key := jsx_l2_tag_managed | (u64(u32(ia)) << 28) | u64(u32(props_ty))
				if cached_l2 := c.jsx_l2_get(l2_managed_key) {
					merged_l2 := mem.TypeId(u32(cached_l2))
					c.jsx_merged_props.set(mkey, merged_l2)
					return merged_l2
				}
			}
			if cached_l2 := c.jsx_l2_get(l2_merged_key) {
				merged_l2 := mem.TypeId(u32(cached_l2))
				c.jsx_merged_props.set(mkey, merged_l2)
				return merged_l2
			}
		}
		dseq0 := c.def_cycle_seq
		cseq0 := c.rules.cycle_seq
		lseq0 := c.rules.limit_seq
		mut pbuf := [props_ty, ia]!
		merged := c.get_intersection_type(ptr_view(unsafe { &pbuf[0] }, 2))
		c.jsx_merged_props.set(mkey, merged)
		if l2_ok && !c.suppress_errors && c.def_cycle_seq == dseq0
			&& c.rules.cycle_seq == cseq0 && c.rules.limit_seq == lseq0
			&& merged != mem.nil_type_id {
			c.jsx_l2_put(l2_merged_key, u64(u32(merged)))
		}
		return merged
	}
	return props_ty
}

fn (mut c Checker) merge_jsx_intrinsic_attributes(props_ty mem.TypeId) mem.TypeId {
	return c.merge_jsx_intrinsic_attributes_inner(props_ty, true)
}
