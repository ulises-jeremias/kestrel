module checker

import ast
import binder
import mem

pub const keep_flow_arena_warm = true

pub struct FlowCacheKey {
	flow_id mem.FlowId
	sym_id  GlobalSymbolId
}

const this_flow_atom = mem.AtomId(0xffff_fffe)
const flow_no_is_start = u8(0x10)
const flow_no_fast_ant = u8(0x20)
const flow_no_is_assign = u8(0x40)
const flow_no_is_call = u8(0x80)

struct FlowAnalysisState {
mut:
	visited_idx       int
	depth             int
	target            mem.NodeId
	target_file       mem.FileId
	target_sym        GlobalSymbolId
	decl_container    mem.NodeId
	entry_flow        mem.FlowId
	initial_type      mem.TypeId
	declared_type     mem.TypeId
	is_prop_chain     bool
	is_destructured   bool
	narrowed_to_never bool
	can_node_bloom    bool
	can_bloom_skip    bool
	can_memo          bool
	short_decl_state  u8
	active_labels     int
	in_loop_labels    int
	dag_cycle_hits    u32
	shared_bloom      u64
	bloom_bit         u64
	prop_len          int
	prop_atoms        [8]mem.AtomId
	extra_atoms       []mem.AtomId
	flow_arena        mem.ScratchArena
	dag_gen           u32
	dag_count         u16
	dag_overflowed    bool
	dag_keys          [64]u64
	dag_vals          [64]mem.TypeId
}

@[inline]
fn (mut s FlowAnalysisState) arena_alloc_types(cap int) &mem.TypeId {
	n := if cap <= 0 { 1 } else { cap }
	return unsafe { &mem.TypeId(s.flow_arena.alloc_raw(u64(n) * u64(sizeof(mem.TypeId)), 4)) }
}

pub fn (mut s FlowAnalysisState) free() {
	unsafe {
		s.extra_atoms.free()
	}
	s.flow_arena.free()
}

@[direct_array_access; inline]
fn (s &FlowAnalysisState) dag_get(flow_id mem.FlowId) ?mem.TypeId {
	tag_key := (u64(s.dag_gen) << 32) | u64(u32(flow_id))
	mut idx := (u32(flow_id) * u32(2654435761)) & 63
	for _ in 0 .. 8 {
		k := s.dag_keys[idx]
		if k == tag_key {
			return s.dag_vals[idx]
		}
		if (k >> 32) != u64(s.dag_gen) {
			return none
		}
		idx = (idx + 1) & 63
	}
	return none
}

@[direct_array_access; inline]
fn (mut s FlowAnalysisState) dag_set(flow_id mem.FlowId, val mem.TypeId) bool {
	tag_key := (u64(s.dag_gen) << 32) | u64(u32(flow_id))
	mut idx := (u32(flow_id) * u32(2654435761)) & 63
	for _ in 0 .. 8 {
		k := s.dag_keys[idx]
		if k == tag_key {
			s.dag_vals[idx] = val
			return true
		}
		if (k >> 32) != u64(s.dag_gen) {
			if s.dag_count >= 48 {
				s.dag_overflowed = true
				return false
			}
			s.dag_keys[idx] = tag_key
			s.dag_vals[idx] = val
			s.dag_count++
			return true
		}
		idx = (idx + 1) & 63
	}
	s.dag_overflowed = true
	return false
}

@[inline]
fn flow_state_hash(file_idx int, flow_id mem.FlowId, target_sym GlobalSymbolId, declared_type mem.TypeId, initial_type mem.TypeId, prop_len int, a0 mem.AtomId, a1 mem.AtomId) u64 {
	mut h := u64(14695981039346656037)
	h = (h ^ u64(u32(file_idx))) * 1099511628211
	h = (h ^ u64(u32(flow_id))) * 1099511628211
	h = (h ^ u64(u32(target_sym))) * 1099511628211
	h = (h ^ u64(u32(declared_type))) * 1099511628211
	h = (h ^ u64(u32(initial_type))) * 1099511628211
	h = (h ^ u64(u32(prop_len))) * 1099511628211
	h = (h ^ u64(u32(a0))) * 1099511628211
	h = (h ^ u64(u32(a1))) * 1099511628211
	return h
}

@[direct_array_access; inline]
fn flow_skip_parens(sf &ast.SourceFileData, node mem.NodeId) mem.NodeId {
	mut cur := node
	for cur != mem.nil_node_id && sf.kind(cur) == .parenthesized_expression {
		cur = sf.tree.expression_of(cur)
	}
	return cur
}

@[direct_array_access; inline]
fn flow_reference_candidate(sf &ast.SourceFileData, node mem.NodeId) mem.NodeId {
	mut cur := node
	for cur != mem.nil_node_id {
		k := sf.kind(cur)
		if k == .parenthesized_expression {
			cur = sf.tree.expression_of(cur)
			continue
		}
		if k == .binary_expression {
			op := sf.kind(sf.tree.get_node_field_row(cur, &ast.slot_operator_token))
			if op == .equals_token || op == .bar_bar_equals_token
				|| op == .ampersand_ampersand_equals_token
				|| op == .question_question_equals_token {
				cur = sf.tree.get_node_field_row(cur, &ast.slot_left)
				continue
			}
			if op == .comma_token {
				cur = sf.tree.get_node_field_row(cur, &ast.slot_right)
				continue
			}
		}
		break
	}
	return cur
}

@[direct_array_access; inline]
fn flow_skip_outer_expr(sf &ast.SourceFileData, node mem.NodeId) mem.NodeId {
	mut cur := node
	for cur != mem.nil_node_id {
		k := sf.kind(cur)
		if k == .parenthesized_expression || k == .non_null_expression
			|| k == .as_expression || k == .satisfies_expression || k == .type_assertion_expression {
			cur = sf.tree.expression_of(cur)
			continue
		}
		break
	}
	return cur
}

@[inline]
fn (s &FlowAnalysisState) prop_at(i int) mem.AtomId {
	if s.extra_atoms.len > 0 {
		return s.extra_atoms[i]
	}
	return s.prop_atoms[i]
}

@[noinline]
fn (mut c Checker) cache_flow_ref(rkey u64, declared_type mem.TypeId, result_type mem.TypeId) {
	if !c.flow_ref_init {
		c.flow_ref_init = true
		c.flow_ref_cache = mem.new_flat_map_u64[FlowRefCacheEntry](256)
	}
	c.flow_ref_cache.set(rkey, FlowRefCacheEntry{
		declared_type: declared_type
		result_type:   result_type
	})
}

@[noinline]
fn (mut c Checker) intern_ident_fallback(node mem.NodeId) mem.AtomId {
	return c.intern_atom(c.sf.tree.identifier_text(node))
}

const flow_memo_slots = 2048
const flow_memo_tags_bytes = 2048
const flow_memo_set_mask = u64(1023)
const flow_memo_file_mask = u32(0x000f_ffff)
const flow_memo_file_limit = u32(0x0010_0000)
const flow_memo_prop2_bit = u32(0x0010_0000)
const flow_memo_key_meta_mask = u32(0x001f_ffff)
const flow_memo_never_bit = u32(0x0020_0000)

// Packed 32-byte cross-walk flow memo slot (2 slots fit in one 64B cache line).
// Stored after the 2048-byte L1D tag array inside c.flow_state_entries
// (2048 * 36B = 73,728B >= 2048B + 2048 * 32B = 67,584B) so checker.v stays untouched.
struct FlowMemoSlot {
mut:
	flow_id       u32
	target_sym    u32
	declared_type u32
	initial_type  u32
	atom0         u32
	atom1         u32
	result_type   u32
	// bits 0..19: file_idx, bit 20: prop_len == 2, bit 21: narrowed_to_never
	meta u32
}

@[inline]
fn flow_memo_tag(mh u64) u8 {
	t := u8(mh >> 56)
	return if t == 0 { u8(1) } else { t }
}

@[inline]
fn flow_memo_mix(hash u64) u64 {
	return hash * u64(0x9e3779b97f4a7c15)
}

pub fn flow_memo_layout_ok_for_test() bool {
	return sizeof(FlowMemoSlot) == 32 && sizeof(FlowStateCacheEntry) >= 36
		&& flow_memo_tags_bytes + flow_memo_slots * int(sizeof(FlowMemoSlot)) <= flow_memo_slots * int(sizeof(FlowStateCacheEntry))
}

@[direct_array_access; noinline]
fn (c &Checker) lookup_flow_state_memo(hash u64, flow_id mem.FlowId, target_sym GlobalSymbolId, declared_type mem.TypeId, initial_type mem.TypeId, prop_len int, a0 mem.AtomId, a1 mem.AtomId) mem.TypeId {
	ty, _ := c.lookup_flow_state_memo_ex(hash, flow_id, target_sym, declared_type, initial_type,
		prop_len, a0, a1)
	return ty
}

@[direct_array_access; noinline]
fn (c &Checker) lookup_flow_state_memo_ex(hash u64, flow_id mem.FlowId, target_sym GlobalSymbolId, declared_type mem.TypeId, initial_type mem.TypeId, prop_len int, a0 mem.AtomId, a1 mem.AtomId) (mem.TypeId, bool) {
	if c.flow_state_entries.len != flow_memo_slots || u32(c.file_idx) >= flow_memo_file_limit {
		return mem.nil_type_id, false
	}
	mh := flow_memo_mix(hash)
	base := int((mh >> 32) & flow_memo_set_mask) << 1
	qtag := flow_memo_tag(mh)
	tags := unsafe { &u8(c.flow_state_entries.data) }
	// Check both 1-byte L1D tags before loading the 64B cache-line-aligned slot pair.
	t0 := unsafe { tags[base] }
	t1 := unsafe { tags[base + 1] }
	if t0 != qtag && t1 != qtag {
		return mem.nil_type_id, false
	}
	slots := unsafe { &FlowMemoSlot(voidptr(&tags[flow_memo_tags_bytes])) }
	mut want_meta := u32(c.file_idx)
	if prop_len == 2 {
		want_meta |= flow_memo_prop2_bit
	}
	if t0 == qtag {
		ent := unsafe { &slots[base] }
		if ent.flow_id == u32(flow_id) && ent.target_sym == u32(target_sym)
			&& ent.declared_type == u32(declared_type) && ent.initial_type == u32(initial_type)
			&& ent.atom0 == u32(a0) && ent.atom1 == u32(a1)
			&& (ent.meta & flow_memo_key_meta_mask) == want_meta {
			return mem.TypeId(ent.result_type), (ent.meta & flow_memo_never_bit) != 0
		}
	}
	if t1 == qtag {
		ent := unsafe { &slots[base + 1] }
		if ent.flow_id == u32(flow_id) && ent.target_sym == u32(target_sym)
			&& ent.declared_type == u32(declared_type) && ent.initial_type == u32(initial_type)
			&& ent.atom0 == u32(a0) && ent.atom1 == u32(a1)
			&& (ent.meta & flow_memo_key_meta_mask) == want_meta {
			return mem.TypeId(ent.result_type), (ent.meta & flow_memo_never_bit) != 0
		}
	}
	return mem.nil_type_id, false
}

@[direct_array_access; noinline]
fn (mut c Checker) store_flow_state_entry(flow_id mem.FlowId, hash u64, target_sym GlobalSymbolId, declared_type mem.TypeId, initial_type mem.TypeId, prop_len int, a0 mem.AtomId, a1 mem.AtomId, result_type mem.TypeId) {
	c.store_flow_state_entry_ex(flow_id, hash, target_sym, declared_type, initial_type,
		prop_len, a0, a1, result_type, false)
}

@[direct_array_access; noinline]
fn (mut c Checker) store_flow_state_entry_ex(flow_id mem.FlowId, hash u64, target_sym GlobalSymbolId, declared_type mem.TypeId, initial_type mem.TypeId, prop_len int, a0 mem.AtomId, a1 mem.AtomId, result_type mem.TypeId, narrowed_never bool) {
	if u32(c.file_idx) >= flow_memo_file_limit {
		return
	}
	if c.flow_state_entries.len != flow_memo_slots {
		if c.flow_state_entries.cap < flow_memo_slots {
			c.flow_state_entries = []FlowStateCacheEntry{len: flow_memo_slots, cap: flow_memo_slots}
		} else {
			unsafe {
				c.flow_state_entries.len = flow_memo_slots
			}
		}
		unsafe {
			vmemset(c.flow_state_entries.data, 0, flow_memo_tags_bytes)
		}
	}
	mh := flow_memo_mix(hash)
	base := int((mh >> 32) & flow_memo_set_mask) << 1
	qtag := flow_memo_tag(mh)
	tags := unsafe { &u8(c.flow_state_entries.data) }
	slots := unsafe { &FlowMemoSlot(voidptr(&tags[flow_memo_tags_bytes])) }
	mut want_meta := u32(c.file_idx)
	if prop_len == 2 {
		want_meta |= flow_memo_prop2_bit
	}
	mut full_meta := want_meta
	if narrowed_never {
		full_meta |= flow_memo_never_bit
	}
	slot := FlowMemoSlot{
		flow_id:       u32(flow_id)
		target_sym:    u32(target_sym)
		declared_type: u32(declared_type)
		initial_type:  u32(initial_type)
		atom0:         u32(a0)
		atom1:         u32(a1)
		result_type:   u32(result_type)
		meta:          full_meta
	}
	unsafe {
		t0 := tags[base]
		if t0 == 0 {
			slots[base] = slot
			tags[base] = qtag
			return
		}
		if t0 == qtag && slots[base].flow_id == slot.flow_id
			&& slots[base].target_sym == slot.target_sym
			&& slots[base].declared_type == slot.declared_type
			&& slots[base].initial_type == slot.initial_type && slots[base].atom0 == slot.atom0
			&& slots[base].atom1 == slot.atom1
			&& (slots[base].meta & flow_memo_key_meta_mask) == want_meta {
			slots[base] = slot
			return
		}
		t1 := tags[base + 1]
		if t1 == 0 {
			slots[base + 1] = slot
			tags[base + 1] = qtag
			return
		}
		if t1 == qtag && slots[base + 1].flow_id == slot.flow_id
			&& slots[base + 1].target_sym == slot.target_sym
			&& slots[base + 1].declared_type == slot.declared_type
			&& slots[base + 1].initial_type == slot.initial_type
			&& slots[base + 1].atom0 == slot.atom0 && slots[base + 1].atom1 == slot.atom1
			&& (slots[base + 1].meta & flow_memo_key_meta_mask) == want_meta {
			slots[base + 1] = slot
			return
		}
		if (slots[base].meta & flow_memo_file_mask) != u32(c.file_idx) {
			slots[base] = slot
			tags[base] = qtag
		} else if (slots[base + 1].meta & flow_memo_file_mask) != u32(c.file_idx) {
			slots[base + 1] = slot
			tags[base + 1] = qtag
		} else {
			slots[base + 1] = slots[base]
			tags[base + 1] = t0
			slots[base] = slot
			tags[base] = qtag
		}
	}
}

@[noinline]
fn (mut c Checker) resolve_outer_closure_eff_flow(eff_flow_in mem.FlowId, reference mem.NodeId, flow_container mem.NodeId, target_sym GlobalSymbolId, decl_fn mem.NodeId, bloom_bit u64, is_prop_chain bool) (mem.FlowId, bool, bool) {
	mut eff_flow := eff_flow_in
	mut cur_fn := mem.nil_node_id
	mut is_outer_captured := false
	if !is_prop_chain && target_sym != nil_global_symbol_id {
		cur_fn = if flow_container != mem.nil_node_id {
			flow_container
		} else {
			c.get_containing_function(reference)
		}
		is_outer_captured = cur_fn != mem.nil_node_id && decl_fn != cur_fn
	}
	for hop := 0; is_outer_captured && hop < 4 && int(eff_flow) < c.flow_skip.len; hop++ {
		eff_skip := unsafe { &(&FlowSkipEntry(c.flow_skip.data))[eff_flow] }
		if eff_skip.reach_opaque != 0 || (eff_skip.reach_bloom & bloom_bit) != 0 {
			break
		}
		eff_fn_d := unsafe { &c.bf.flows.nodes[eff_flow] }
		if (eff_fn_d.flags & binder.flow_unreachable) != 0 || eff_fn_d.flow_container != cur_fn {
			break
		}
		cfk := c.sf.kind(cur_fn)
		is_clos := cfk == .arrow_function || cfk == .function_expression
			|| ((cfk == .method_declaration || cfk == .get_accessor || cfk == .set_accessor)
				&& c.sf.kind(c.sf.tree.parent(cur_fn)) == .object_literal_expression)
		if !is_clos {
			break
		}
		if c.is_symbol_reassigned_for_closure(target_sym, cur_fn) {
			return eff_flow, false, true
		}
		outer_f := c.bf.flow_of(cur_fn)
		if outer_f == mem.nil_flow_id || outer_f == eff_flow {
			break
		}
		eff_flow = outer_f
		cur_fn = c.get_containing_function(cur_fn)
		is_outer_captured = cur_fn != mem.nil_node_id && decl_fn != cur_fn
	}
	return eff_flow, !is_outer_captured, false
}

@[noinline]
fn (mut c Checker) check_tdz_usage_before_decl(sym_id GlobalSymbolId, reference mem.NodeId) {
	if sym_id == nil_global_symbol_id || reference == mem.nil_node_id || c.flow_depth > 0
		|| c.suppress_errors || c.sf.is_declaration_file || c.sf.kind(reference) != .identifier {
		return
	}
	sym := c.env.get_symbol_compact(sym_id)
	is_var_tdz := (sym.flags & binder.sym_block_scoped_variable) != 0
	is_cls_tdz := !is_var_tdz && (sym.flags & binder.sym_class) != 0
	if (!is_var_tdz && !is_cls_tdz) || sym.value_file != c.sf.file_id
		|| sym.value_decl == mem.nil_node_id {
		return
	}
	decl := sym.value_decl
	dk0 := c.sf.kind(decl)
	if (is_var_tdz && dk0 != .variable_declaration)
		|| (is_cls_tdz && dk0 != .class_declaration) {
		return
	}
	if (binder.get_combined_modifier_flags(c.sf, decl) & ast.mf_ambient) != 0 {
		return
	}
	// Exclude binding-pattern parameters / exports / type positions
	ref_p := c.sf.tree.parent(reference)
	if ref_p != mem.nil_node_id && c.sf.kind(ref_p) in [.export_specifier, .export_assignment,
		.type_query, .type_reference] {
		return
	}
	// Check if usage is syntactically before declaration (or inside variable's own initializer)
	ref_pos := c.sf.pos(reference)
	decl_pos := c.sf.pos(decl)
	decl_end := c.sf.end(decl)
	if is_cls_tdz {
		if ref_pos >= decl_pos {
			return
		}
	} else {
		if ref_pos >= decl_end {
			return
		}
		if ref_pos >= decl_pos {
			// Inside `decl` itself: only flag if inside `decl`'s initializer (not the name itself!)
			init_n := c.sf.tree.initializer_of(decl)
			if init_n == mem.nil_node_id || ref_pos < c.sf.pos(init_n) || ref_pos >= c.sf.end(init_n) {
				return
			}
		}
	}
	// Find enclosing block-scope container of `decl`
	mut decl_container := mem.nil_node_id
	mut dc := c.sf.tree.parent(decl)
	for dc != mem.nil_node_id {
		dk := c.sf.kind(dc)
		if dk == .block || dk == .module_block || dk == .source_file || dk == .case_block
			|| dk == .for_statement || dk == .for_in_statement || dk == .for_of_statement
			|| ast.is_function_like_kind(dk) {
			decl_container = dc
			break
		}
		dc = c.sf.tree.parent(dc)
	}
	if decl_container == mem.nil_node_id {
		return
	}
	// Walk up from `reference` to `decl_container`; stop if deferred (function, non-static property, type node)
	mut cur := ref_p
	mut reached := false
	for cur != mem.nil_node_id {
		if cur == decl_container {
			reached = true
			break
		}
		ck := c.sf.kind(cur)
		if ast.is_function_like_kind(ck) || ck == .type_query || ck == .type_reference
			|| ck == .interface_declaration || ck == .type_alias_declaration {
			return
		}
		if ck == .property_declaration && !binder.is_static(c.sf, cur) {
			return
		}
		cur = c.sf.tree.parent(cur)
	}
	if !reached {
		return
	}
	vname := c.sf.tree.text_of(reference)
	if is_cls_tdz {
		c.error_at_node(reference, 2449, vname)
		return
	}
	c.error_at_node(reference, 2448, vname)
	if c.strict_null_checks() {
		decl_parent := c.sf.tree.parent(decl)
		if decl_parent != mem.nil_node_id && (c.sf.tree.flags(decl_parent) & ast.nf_let) != 0 {
			c.error_at_node(reference, 2454, vname)
		}
	}
}

@[noinline]
fn (mut c Checker) check_ts2454_at_flow_start(flow mem.FlowId, reference mem.NodeId, declared_type mem.TypeId) {
	if c.sf.kind(reference) != .identifier {
		return
	}
	tsym := c.get_resolved_symbol(reference)
	if tsym != nil_global_symbol_id
		&& (c.env.get_symbol_compact(tsym).flags & binder.sym_needs_def_assign) != 0 {
		c.check_ts2454_at_flow(flow, tsym, reference, declared_type)
	}
}

@[inline]
fn (mut c Checker) get_flow_target_symbol(reference mem.NodeId, ref_k ast.SyntaxKind) GlobalSymbolId {
	if ref_k == .identifier && u32(c.sf.file_id) > 0 && u32(c.sf.file_id) < 65536
		&& u32(reference) > 0 && u32(reference) < 0x1000_0000 {
		rkey0 := (u64(u32(c.sf.file_id)) << 32) | (u64(u32(reference)) << 4)
		if cached := c.res_sym_l1_get(rkey0) {
			if cached > 1 {
				return GlobalSymbolId(cached - 1)
			}
		} else if c.store.shared {
			if cached2 := c.res_sym_l2_get(rkey0) {
				if cached2 > 1 {
					c.res_sym_l1_put(rkey0, cached2)
					return GlobalSymbolId(cached2 - 1)
				}
			}
		} else if cached := c.store.resolved_sym_cache.get(rkey0) {
			if cached > 1 {
				c.res_sym_l1_put(rkey0, cached)
				return GlobalSymbolId(cached - 1)
			}
		}
	}
	return c.get_resolved_symbol(reference)
}

pub fn (mut c Checker) get_flow_type_of_reference(reference mem.NodeId, declared_type mem.TypeId, initial_type mem.TypeId, flow_container mem.NodeId) mem.TypeId {
	if reference == mem.nil_node_id || isnil(c.bf) || c.flow_depth >= 8
		|| c.bf.flows.nodes.len <= 1 {
		return declared_type
	}
	if c.flow_depth > 0 {
		cur_fid := c.sf.file_id
		for di in 0 .. c.flow_depth {
			prev := unsafe { &c.flow_state_pool[di] }
			if prev.target == reference && prev.target_file == cur_fid {
				return declared_type
			}
		}
	}
	can_ref_cache := flow_container == mem.nil_node_id
		&& (initial_type == mem.nil_type_id || initial_type == declared_type)
	rkey := node_key(c.sf.file_id, reference)
	if can_ref_cache && c.flow_ref_cache.count() > 0 {
		if cached := c.flow_ref_cache.get(rkey) {
			if cached.declared_type == declared_type {
				return cached.result_type
			}
		}
	}
	flow := c.bf.flow_of(reference)
	if flow == mem.nil_flow_id || int(flow) >= c.bf.flows.nodes.len {
		return declared_type
	}
	top_flow := unsafe { &c.bf.flows.nodes[flow] }
	if (top_flow.flags & binder.flow_start) != 0
		&& (initial_type == mem.nil_type_id || initial_type == declared_type) {
		top_flow_k := if top_flow.node != mem.nil_node_id {
			c.sf.kind(top_flow.node)
		} else {
			ast.SyntaxKind.unknown
		}
		is_closure_start := top_flow_k == .arrow_function || top_flow_k == .function_expression
			|| ((top_flow_k == .method_declaration || top_flow_k == .get_accessor
				|| top_flow_k == .set_accessor)
				&& c.sf.kind(c.sf.tree.parent(top_flow.node)) == .object_literal_expression)
		if !is_closure_start {
			if _unlikely_(c.flow_depth == 0 && !c.suppress_errors && c.strict_null_checks()
				&& !c.sf.is_declaration_file) {
				c.check_ts2454_at_flow_start(flow, reference, declared_type)
			}
			if _unlikely_(c.flow_depth == 0 && !c.suppress_errors && c.no_implicit_any()
				&& declared_type == c.store.any_type && !c.sf.is_declaration_file) {
				c.maybe_report_evolving_implicit_any(c.get_resolved_symbol(reference), reference,
					declared_type)
			}
			return declared_type
		}
	}
	if c.flow_depth > 0 {
		// Guard already checked before flow_ref_cache lookup above.
	}
	mut state := unsafe { &c.flow_state_pool[c.flow_depth] }
	state.visited_idx = c.flow_depth
	state.depth = 0
	state.target = reference
	state.target_file = c.sf.file_id
	state.target_sym = nil_global_symbol_id
	state.decl_container = mem.nil_node_id
	state.entry_flow = flow
	state.initial_type = if initial_type != mem.nil_type_id { initial_type } else { declared_type }
	state.declared_type = declared_type
	state.is_prop_chain = false
	state.narrowed_to_never = false
	state.can_node_bloom = false
	state.can_bloom_skip = false
	state.can_memo = false
	state.short_decl_state = 0
	state.active_labels = 0
	state.in_loop_labels = 0
	state.dag_cycle_hits = 0
	state.shared_bloom = 0
	state.bloom_bit = 0
	state.dag_count = 0
	state.dag_overflowed = false
	state.dag_gen++
	if _unlikely_(state.dag_gen == 0) {
		state.dag_gen = 1
		for di in 0 .. 64 {
			state.dag_keys[di] = 0
		}
	}
	if state.extra_atoms.len > 0 {
		state.extra_atoms.clear()
	}
	ref_k := c.sf.kind(reference)
	if ref_k == .identifier {
		a := c.sf.tree.identifier_atom(reference)
		eff_a := if a != mem.empty_atom_id { a } else { c.intern_ident_fallback(reference) }
		state.prop_len = 1
		state.prop_atoms[0] = eff_a
	} else {
		state.prop_len = 0
		if !c.fill_reference_chain(reference, mut state) {
			return declared_type
		}
	}
	target_sym := c.get_flow_target_symbol(reference, ref_k)
	state.target_sym = target_sym
	state.is_prop_chain = state.prop_len > 1
	can_state_cache := state.prop_len > 0 && state.prop_len <= 2
		&& (target_sym != nil_global_symbol_id || state.prop_atoms[0] == this_flow_atom)
	a1_k := if state.prop_len == 2 { state.prop_atoms[1] } else { mem.empty_atom_id }
	can_memo_base := can_state_cache && c.flow_depth == 0 && !c.suppress_errors
		&& c.infer_depth == 0 && c.instantiation_depth == 0
		&& c.resolving_members.count() == 0 && c.active_flow_assigns.count() == 0
		&& c.active_flow_calls.count() == 0
	mut raw_hash := u64(0)
	if can_state_cache && c.active_flow_assigns.count() == 0 && c.active_flow_calls.count() == 0
		&& flow_container == mem.nil_node_id && c.flow_state_entries.len == flow_memo_slots {
		raw_hash = flow_state_hash(c.file_idx, flow, target_sym, declared_type, state.initial_type,
			state.prop_len, state.prop_atoms[0], a1_k)
		hit := c.lookup_flow_state_memo(raw_hash, flow, target_sym, declared_type,
			state.initial_type, state.prop_len, state.prop_atoms[0], a1_k)
		if hit != mem.nil_type_id {
			if can_ref_cache && !c.suppress_errors {
				c.cache_flow_ref(rkey, declared_type, hit)
			}
			c.maybe_check_ts2454(true, flow, target_sym, reference, declared_type)
			return hit
		}
	}
	root_atom := state.prop_at(0)
	state.bloom_bit = u64(1) << (u32(root_atom) & 63)
	sym_meta := c.get_sym_flow_meta(target_sym)
	is_destr := sym_meta.is_destructured
	maybe_def_assign := sym_meta.maybe_def_assign
	state.decl_container = sym_meta.container
	state.is_destructured = is_destr
	mut eff_flow := flow
	if !is_destr {
		if c.flow_skip_steps_file != c.file_idx {
			c.flow_skip_steps_file = c.file_idx
			c.flow_skip_steps = 0
			c.flow_alias_bloom[0] = c.bf.flow_alias_bloom[0]
			c.flow_alias_bloom[1] = c.bf.flow_alias_bloom[1]
			c.flow_alias_bloom[2] = c.bf.flow_alias_bloom[2]
			c.flow_alias_bloom[3] = c.bf.flow_alias_bloom[3]
			c.has_flow_alias_bl = c.bf.has_flow_alias_bloom
		}
		fn_count := c.bf.flows.nodes.len
		if fn_count >= 32 {
			if c.flow_skip_file != c.file_idx {
				mut need_skip_steps := fn_count / 4
				if need_skip_steps < 20 {
					need_skip_steps = 20
				} else if need_skip_steps > 80 {
					need_skip_steps = 80
				}
				if c.flow_skip_steps >= need_skip_steps {
					c.ensure_flow_skip_index()
				}
			}
		}
		if c.flow_skip_file == c.file_idx && int(eff_flow) < c.flow_skip.len {
			state.can_node_bloom = true
			new_eff, can_bskip, reassigned_stop := c.resolve_outer_closure_eff_flow(eff_flow,
				reference, flow_container, target_sym, sym_meta.container, state.bloom_bit,
				state.is_prop_chain)
			if reassigned_stop {
				if can_ref_cache && !c.suppress_errors {
					c.cache_flow_ref(rkey, declared_type, state.initial_type)
				}
				if _unlikely_(c.flow_depth == 0 && !c.suppress_errors && c.no_implicit_any()
					&& state.initial_type == c.store.any_type && !c.sf.is_declaration_file) {
					c.maybe_report_evolving_implicit_any(target_sym, reference, state.initial_type)
				}
				return state.initial_type
			}
			eff_flow = new_eff
			state.can_bloom_skip = can_bskip
			if state.can_bloom_skip && state.initial_type == declared_type
				&& int(eff_flow) < c.flow_skip.len {
				eff_skip := unsafe { &(&FlowSkipEntry(c.flow_skip.data))[eff_flow] }
				if eff_skip.reach_opaque == 0 && (eff_skip.reach_bloom & state.bloom_bit) == 0 {
					if can_ref_cache && (!c.suppress_errors || !maybe_def_assign) {
						c.cache_flow_ref(rkey, declared_type, declared_type)
					}
					c.maybe_check_ts2454(maybe_def_assign, flow, target_sym, reference,
						declared_type)
					return declared_type
				}
			}
		}
	}
	mut fs_hash := u64(0)
	if can_memo_base && eff_flow != flow {
		fs_hash = flow_state_hash(c.file_idx, eff_flow, target_sym, declared_type, state.initial_type,
			state.prop_len, state.prop_atoms[0], a1_k)
		if c.flow_state_entries.len == flow_memo_slots {
			hit := c.lookup_flow_state_memo(fs_hash, eff_flow, target_sym, declared_type,
				state.initial_type, state.prop_len, state.prop_atoms[0], a1_k)
			if hit != mem.nil_type_id {
				if can_ref_cache && (!c.suppress_errors || !maybe_def_assign) {
					c.cache_flow_ref(rkey, declared_type, hit)
				}
				c.maybe_check_ts2454(maybe_def_assign, flow, target_sym, reference, declared_type)
				return hit
			}
		}
	} else if can_memo_base {
		fs_hash = if raw_hash != 0 {
			raw_hash
		} else {
			flow_state_hash(c.file_idx, eff_flow, target_sym, declared_type, state.initial_type,
				state.prop_len, state.prop_atoms[0], a1_k)
		}
	}
	dseq0 := c.def_cycle_seq
	rseq0 := c.rules.cycle_seq
	lseq0 := c.rules.limit_seq
	state.entry_flow = eff_flow
	state.short_decl_state = if state.initial_type == declared_type { u8(0) } else { u8(1) }
	state.can_memo = can_memo_base
	if c.flow_visited_pool[state.visited_idx].count() > 0 {
		c.flow_visited_pool[state.visited_idx].clear()
	}
	c.flow_depth++
	res := c.get_type_at_flow_node(eff_flow, mut state)
	c.flow_depth--
	if _unlikely_(state.flow_arena.used_bytes() > 0) {
		if keep_flow_arena_warm {
			state.flow_arena.reset()
		} else {
			state.flow_arena.free()
		}
	}
	mut eff_res := if res == mem.nil_type_id { declared_type } else { res }
	if (c.store.flags(eff_res) & tf_never) != 0 && !state.narrowed_to_never {
		eff_res = declared_type
	}
	if can_memo_base && c.def_cycle_seq == dseq0 && c.rules.cycle_seq == rseq0
		&& c.rules.limit_seq == lseq0 {
		c.store_flow_state_entry(eff_flow, fs_hash, target_sym, declared_type, state.initial_type,
			state.prop_len, state.prop_atoms[0], a1_k, eff_res)
		if flow_container == mem.nil_node_id && eff_flow != flow {
			if raw_hash == 0 {
				raw_hash = flow_state_hash(c.file_idx, flow, target_sym, declared_type,
					state.initial_type, state.prop_len, state.prop_atoms[0], a1_k)
			}
			c.store_flow_state_entry(flow, raw_hash, target_sym, declared_type, state.initial_type,
				state.prop_len, state.prop_atoms[0], a1_k, eff_res)
		}
	}
	if can_ref_cache && (!c.suppress_errors || !maybe_def_assign)
		&& c.def_cycle_seq == dseq0 && c.rules.cycle_seq == rseq0
		&& c.rules.limit_seq == lseq0 {
		c.cache_flow_ref(rkey, declared_type, eff_res)
	}
	// Check definite assignment (TS2454) for uninitialized non-optional variables
	c.maybe_check_ts2454(maybe_def_assign, flow, target_sym, reference, declared_type)
	if _unlikely_(c.flow_depth == 0 && !c.suppress_errors && c.no_implicit_any()
		&& eff_res == c.store.any_type && !c.sf.is_declaration_file) {
		c.maybe_report_evolving_implicit_any(target_sym, reference, eff_res)
	}
	return eff_res
}

@[inline]
fn (mut c Checker) maybe_check_ts2454(maybe_def_assign bool, flow mem.FlowId, sym_id GlobalSymbolId, reference mem.NodeId, declared_type mem.TypeId) {
	if _unlikely_(maybe_def_assign && c.flow_depth == 0 && !c.suppress_errors
		&& c.strict_null_checks()
		&& (c.env.get_symbol_compact(sym_id).flags & binder.sym_needs_def_assign) != 0) {
		c.check_ts2454_at_flow(flow, sym_id, reference, declared_type)
	}
}

@[noinline]
fn (mut c Checker) check_ts2454_at_flow(flow mem.FlowId, sym_id GlobalSymbolId, reference mem.NodeId, declared_type mem.TypeId) {
	if c.is_variable_requiring_definite_assignment(sym_id, reference) {
		if c.flow_seen_scratch.count() > 0 {
			c.flow_seen_scratch.clear()
		}
		if !c.is_definitely_assigned_at_flow(flow, sym_id, 0) {
			if !c.type_includes_undefined_or_void(declared_type) {
				c.error_at_node(reference, 2454, c.sf.tree.text_of(reference))
			}
		}
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) fill_reference_chain(node_in mem.NodeId, mut state FlowAnalysisState) bool {
	mut rev := [8]mem.AtomId{}
	mut count := 0
	mut cur := flow_skip_parens(c.sf, node_in)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		mut part := mem.empty_atom_id
		if k == .identifier {
			a := c.sf.tree.identifier_atom(cur)
			part = if a != mem.empty_atom_id {
				a
			} else {
				c.intern_atom(c.sf.tree.identifier_text(cur))
			}
			if count == 0 {
				state.prop_atoms[0] = part
				state.prop_len = 1
				return true
			}
			if count < 8 && state.extra_atoms.len == 0 {
				rev[count] = part
				count++
			} else {
				if state.extra_atoms.len == 0 {
					for i in 0 .. count {
						state.extra_atoms << rev[i]
					}
				}
				state.extra_atoms << part
				count++
			}
			break
		} else if k == .this_keyword {
			part = this_flow_atom
			if count == 0 {
				state.prop_atoms[0] = part
				state.prop_len = 1
				return true
			}
			if count < 8 && state.extra_atoms.len == 0 {
				rev[count] = part
				count++
			} else {
				if state.extra_atoms.len == 0 {
					for i in 0 .. count {
						state.extra_atoms << rev[i]
					}
				}
				state.extra_atoms << part
				count++
			}
			break
		} else if k == .property_access_expression {
			nn := c.sf.tree.name_of(cur)
			nk := c.sf.kind(nn)
			a := if nk == .identifier || nk == .private_identifier {
				c.sf.tree.identifier_atom(nn)
			} else {
				mem.empty_atom_id
			}
			part = if a != mem.empty_atom_id { a } else { c.intern_atom(c.sf.tree.text_of(nn)) }
			cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
		} else if k == .element_access_expression {
			arg := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(cur, &ast.slot_argument_expression))
			if binder.is_string_or_numeric_literal_like(c.sf, arg) {
				part = c.intern_atom(c.sf.tree.literal_text(arg))
				cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
			} else {
				ua := c.find_unique_symbol_flow_atom(arg)
				if ua != mem.empty_atom_id {
					part = ua
					cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
				} else {
					return false
				}
			}
		} else {
			return false
		}
		if count < 8 && state.extra_atoms.len == 0 {
			rev[count] = part
			count++
		} else {
			if state.extra_atoms.len == 0 {
				for i in 0 .. count {
					state.extra_atoms << rev[i]
				}
			}
			state.extra_atoms << part
			count++
		}
	}
	if count == 0 {
		return false
	}
	state.prop_len = count
	if state.extra_atoms.len == 0 {
		for i in 0 .. count {
			state.prop_atoms[i] = rev[count - 1 - i]
		}
	} else {
		state.extra_atoms.reverse_in_place()
	}
	return true
}

@[direct_array_access; inline]
fn (c &Checker) is_matching_reference(expr mem.NodeId, state &FlowAnalysisState) bool {
	if expr == mem.nil_node_id || state.prop_len == 0 {
		return false
	}
	k0 := c.sf.kind(expr)
	if state.prop_len == 1 {
		if k0 == .identifier {
			a := c.sf.tree.identifier_atom(expr)
			if a != mem.empty_atom_id {
				return a == state.prop_atoms[0]
			}
			return c.sf.tree.identifier_text(expr) == c.atom_text(state.prop_atoms[0])
		}
		if k0 == .this_keyword {
			return state.prop_atoms[0] == this_flow_atom
		}
		if k0 != .parenthesized_expression {
			return false
		}
	} else {
		if k0 == .identifier || k0 == .this_keyword {
			return false
		}
		if state.prop_len == 2 && k0 == .property_access_expression {
			nn := c.sf.tree.name_of(expr)
			nk := c.sf.kind(nn)
			if nk == .identifier || nk == .private_identifier {
				na := c.sf.tree.identifier_atom(nn)
				if na != mem.empty_atom_id {
					if na != state.prop_atoms[1] {
						return false
					}
					recv := c.sf.tree.expression_of(expr)
					rk := c.sf.kind(recv)
					if rk == .identifier {
						ra := c.sf.tree.identifier_atom(recv)
						if ra != mem.empty_atom_id {
							return ra == state.prop_atoms[0]
						}
					} else if rk == .this_keyword {
						return state.prop_atoms[0] == this_flow_atom
					}
				}
			}
		}
	}
	return c.is_matching_reference_slow(expr, state)
}

@[direct_array_access; noinline]
fn (c &Checker) is_matching_reference_slow(expr mem.NodeId, state &FlowAnalysisState) bool {
	mut idx := state.prop_len - 1
	mut cur := flow_skip_parens(c.sf, expr)
	for cur != mem.nil_node_id && idx >= 0 {
		k := c.sf.kind(cur)
		if k == .identifier {
			if idx != 0 {
				return false
			}
			a := c.sf.tree.identifier_atom(cur)
			if a != mem.empty_atom_id {
				return a == state.prop_at(0)
			}
			return c.sf.tree.identifier_text(cur) == c.atom_text(state.prop_at(0))
		} else if k == .this_keyword {
			return idx == 0 && state.prop_at(0) == this_flow_atom
		} else if k == .property_access_expression {
			nn := c.sf.tree.name_of(cur)
			nk := c.sf.kind(nn)
			a := if nk == .identifier || nk == .private_identifier {
				c.sf.tree.identifier_atom(nn)
			} else {
				mem.empty_atom_id
			}
			if a != mem.empty_atom_id {
				if a != state.prop_at(idx) {
					return false
				}
			} else if c.sf.tree.text_of(nn) != c.atom_text(state.prop_at(idx)) {
				return false
			}
			idx--
			cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
		} else if k == .element_access_expression {
			arg := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(cur, &ast.slot_argument_expression))
			if binder.is_string_or_numeric_literal_like(c.sf, arg) {
				if c.sf.tree.literal_text(arg) != c.atom_text(state.prop_at(idx)) {
					return false
				}
				idx--
				cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
			} else if c.match_unique_symbol_flow_atom(arg, state.prop_at(idx)) {
				idx--
				cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
			} else {
				return false
			}
		} else {
			return false
		}
	}
	return false
}

fn (c &Checker) is_destructured_binding_symbol(sym_id GlobalSymbolId) bool {
	if sym_id == nil_global_symbol_id || isnil(c.sf) {
		return false
	}
	cs := c.env.get_symbol_compact(sym_id)
	if (cs.flags & binder.sym_variable) == 0 || cs.decl_len != 1 {
		return false
	}
	if cs.value_file == c.sf.file_id && cs.value_decl != mem.nil_node_id {
		return c.sf.kind(cs.value_decl) == .binding_element
	}
	if c.env.symbol_decl_count(sym_id) != 1 {
		return false
	}
	d0 := c.env.symbol_decl_first(sym_id) or { return false }
	if d0.file_id != c.sf.file_id {
		return false
	}
	return c.sf.kind(d0.node) == .binding_element
}

@[noinline]
fn (c &Checker) find_unique_symbol_flow_id(arg mem.NodeId) GlobalSymbolId {
	if arg == mem.nil_node_id || c.sf.kind(arg) != .identifier || isnil(c.bf) {
		return nil_global_symbol_id
	}
	mut sym_id := nil_global_symbol_id
	lsym := c.bf.symbol_of(arg)
	if lsym != mem.nil_symbol_id {
		sym_id = c.current_global_id(lsym)
	} else if u32(c.sf.file_id) < 65536 && u32(arg) < 0x1000_0000 {
		base_key := (u64(u32(c.sf.file_id)) << 32) | (u64(u32(arg)) << 4)
		for tag in [u64(3), u64(1)] {
			rkey := base_key | tag
			if c.store.shared {
				if cached := c.res_sym_l1_get(rkey) {
					sym_id = GlobalSymbolId(cached - 1)
				} else if !isnil(c.store.shared_resolved_sym_cache) {
					if sc := c.store.shared_resolved_sym_cache.get(rkey) {
						sym_id = GlobalSymbolId(sc - 1)
					}
				}
			} else if cached := c.store.resolved_sym_cache.get(rkey) {
				sym_id = GlobalSymbolId(cached - 1)
			}
			if sym_id != nil_global_symbol_id {
				break
			}
		}
		if sym_id == nil_global_symbol_id {
			atom := c.sf.tree.identifier_atom(arg)
			if atom != mem.empty_atom_id {
				if voidptr(c.cur_nr.bound) == voidptr(c.bf) {
					local_sym := c.cur_nr.resolve_atom(arg, atom,
						binder.sym_value | binder.sym_alias)
					if local_sym != mem.nil_symbol_id {
						sym_id = c.current_global_id(local_sym)
					}
				}
				if sym_id == nil_global_symbol_id {
					ggid := c.env.lookup_global_atom(atom)
					if ggid != nil_global_symbol_id
						&& (c.env.symbol_flags(ggid) & (binder.sym_value | binder.sym_alias)) != 0 {
						sym_id = ggid
					}
				}
			}
		}
	}
	if sym_id == nil_global_symbol_id {
		return nil_global_symbol_id
	}
	mut sym_ty := mem.nil_type_id
	if links := c.symbol_links.get(u64(sym_id)) {
		sym_ty = links.resolved_type
	}
	if sym_ty == mem.nil_type_id && !isnil(c.shared_sym_types) {
		sym_ty = mem.TypeId(c.shared_sym_types.load_slot(c.shared_sym_types.resolved_types,
			sym_id))
	}
	if sym_ty == mem.nil_type_id || (c.store.flags(sym_ty) & tf_unique_es_symbol) == 0 {
		return nil_global_symbol_id
	}
	return c.store.get(sym_ty).symbol
}

@[inline]
fn (mut c Checker) find_unique_symbol_flow_atom(arg mem.NodeId) mem.AtomId {
	usym := c.find_unique_symbol_flow_id(arg)
	if usym == nil_global_symbol_id {
		return mem.empty_atom_id
	}
	return c.find_atom('__usym_${usym}')
}

@[inline]
fn (c &Checker) match_unique_symbol_flow_atom(arg mem.NodeId, target_atom mem.AtomId) bool {
	usym := c.find_unique_symbol_flow_id(arg)
	if usym == nil_global_symbol_id {
		return false
	}
	return c.atom_text(target_atom) == '__usym_${usym}'
}

@[direct_array_access]
fn (mut c Checker) extract_root_atom_for_flow(expr_in mem.NodeId) (mem.AtomId, bool) {
	mut cur := flow_skip_parens(c.sf, expr_in)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .identifier {
			a := c.sf.tree.identifier_atom(cur)
			return if a != mem.empty_atom_id {
				a
			} else {
				c.intern_atom(c.sf.tree.identifier_text(cur))
			}, false
		}
		if k == .this_keyword {
			return this_flow_atom, false
		}
		if k == .property_access_expression {
			cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
			continue
		}
		if k == .element_access_expression {
			arg := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(cur, &ast.slot_argument_expression))
			if !binder.is_string_or_numeric_literal_like(c.sf, arg)
				&& c.find_unique_symbol_flow_id(arg) == nil_global_symbol_id {
				return mem.empty_atom_id, true
			}
			cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
			continue
		}
		return mem.empty_atom_id, true
	}
	return mem.empty_atom_id, false
}

@[inline; noalloc]
fn is_narrowable_alias_bin_op(op ast.SyntaxKind) bool {
	return op == .equals_equals_equals_token || op == .exclamation_equals_equals_token
		|| op == .equals_equals_token || op == .exclamation_equals_token
		|| op == .ampersand_ampersand_token || op == .bar_bar_token
		|| op == .instance_of_keyword || op == .in_keyword
		|| op == .equals_token || op == .bar_bar_equals_token
		|| op == .ampersand_ampersand_equals_token || op == .question_question_equals_token
		|| op == .comma_token
}

@[direct_array_access; inline]
fn is_narrowable_alias_init(sf &ast.SourceFileData, init_e mem.NodeId) bool {
	ik := sf.kind(init_e)
	if ik == .call_expression {
		return true
	}
	if ik == .prefix_unary_expression {
		op := unsafe { ast.SyntaxKind(u16(sf.tree.get_field_row(init_e, &ast.slot_operator))) }
		return op == .exclamation_token
	}
	if ik == .binary_expression {
		op_tok := sf.tree.get_node_field_row(init_e, &ast.slot_operator_token)
		if op_tok == mem.nil_node_id {
			return false
		}
		return is_narrowable_alias_bin_op(sf.kind(op_tok))
	}
	return false
}

@[direct_array_access; inline]
fn (mut c Checker) collect_simple_bloom_root(node_in mem.NodeId) (u64, bool) {
	mut cur := flow_skip_parens(c.sf, node_in)
	mut steps := 0
	for cur != mem.nil_node_id && steps < 8 {
		steps++
		k := c.sf.kind(cur)
		if k == .identifier {
			a := c.sf.tree.identifier_atom(cur)
			eff_a := if a != mem.empty_atom_id {
				a
			} else {
				c.intern_atom(c.sf.tree.identifier_text(cur))
			}
			if c.has_flow_alias_bl
				&& (c.flow_alias_bloom[(u32(eff_a) >> 6) & 3] & (u64(1) << (u32(eff_a) & 63))) != 0 {
				return 0, false
			}
			return u64(1) << (u32(eff_a) & 63), true
		}
		if k == .this_keyword {
			return u64(1) << (u32(this_flow_atom) & 63), true
		}
		if k == .property_access_expression || k == .non_null_expression
			|| k == .as_expression || k == .type_assertion_expression
			|| k == .satisfies_expression || k == .type_of_expression
			|| k == .void_expression {
			cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
			continue
		}
		if k == .element_access_expression {
			arg := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(cur,
				&ast.slot_argument_expression))
			if arg == mem.nil_node_id
				|| (!binder.is_string_or_numeric_literal_like(c.sf, arg)
					&& c.find_unique_symbol_flow_id(arg) == nil_global_symbol_id) {
				return 0, false
			}
			cur = flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
			continue
		}
		if k == .true_keyword || k == .false_keyword || k == .null_keyword
			|| k == .numeric_literal || k == .string_literal
			|| k == .no_substitution_template_literal || k == .big_int_literal {
			return 0, true
		}
		return 0, false
	}
	return 0, false
}

@[inline; noalloc]
fn is_simple_bloom_root_kind(k ast.SyntaxKind) bool {
	return k == .identifier || k == .property_access_expression || k == .this_keyword
		|| k == .non_null_expression || k == .as_expression || k == .type_assertion_expression
		|| k == .satisfies_expression || k == .type_of_expression || k == .void_expression
		|| k == .element_access_expression || k == .true_keyword || k == .false_keyword
		|| k == .null_keyword || k == .numeric_literal || k == .string_literal
		|| k == .no_substitution_template_literal || k == .big_int_literal
}

@[inline; noalloc]
fn is_simple_bloom_bin_op(op ast.SyntaxKind) bool {
	return op == .equals_equals_token || op == .equals_equals_equals_token
		|| op == .exclamation_equals_token || op == .exclamation_equals_equals_token
		|| op == .less_than_token || op == .less_than_equals_token
		|| op == .greater_than_token || op == .greater_than_equals_token
		|| op == .instance_of_keyword || op == .in_keyword
}

@[direct_array_access]
fn (mut c Checker) collect_simple_cond_mask(node_in mem.NodeId) (u64, bool) {
	mut cur := flow_skip_parens(c.sf, node_in)
	if cur == mem.nil_node_id {
		return 0, true
	}
	mut k := c.sf.kind(cur)
	for k == .prefix_unary_expression {
		cur = flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(cur, &ast.slot_operand))
		if cur == mem.nil_node_id {
			return 0, true
		}
		k = c.sf.kind(cur)
	}
	if is_simple_bloom_root_kind(k) {
		return c.collect_simple_bloom_root(cur)
	}
	if k == .call_expression {
		callee_bm, callee_ok := c.collect_simple_bloom_root(c.sf.tree.expression_of(cur))
		if !callee_ok {
			return 0, false
		}
		args_list := c.sf.tree.list_slice(c.sf.tree.arguments_of(cur))
		if args_list.len > 4 {
			return 0, false
		}
		mut bm := callee_bm
		for a_node in args_list {
			abm, aok := c.collect_simple_bloom_root(a_node)
			if !aok {
				return 0, false
			}
			bm |= abm
		}
		return bm, true
	}
	if k == .binary_expression {
		op_tok := c.sf.tree.get_node_field_row(cur, &ast.slot_operator_token)
		op := if op_tok != mem.nil_node_id { c.sf.kind(op_tok) } else { ast.SyntaxKind.unknown }
		if is_simple_bloom_bin_op(op) {
			l_bm, l_ok := c.collect_simple_bloom_root(c.sf.tree.get_node_field_row(cur, &ast.slot_left))
			if !l_ok {
				return 0, false
			}
			r_bm, r_ok := c.collect_simple_bloom_root(c.sf.tree.get_node_field_row(cur, &ast.slot_right))
			if !r_ok {
				return 0, false
			}
			return l_bm | r_bm, true
		}
	}
	return 0, false
}

@[inline; noalloc]
fn is_split_bloom_bin_op(op ast.SyntaxKind) bool {
	return op == .ampersand_ampersand_token || op == .bar_bar_token
		|| op == .question_question_token || op == .ampersand_token || op == .bar_token
		|| op == .caret_token || op == .plus_token || op == .minus_token
		|| op == .equals_token || op == .bar_bar_equals_token
		|| op == .ampersand_ampersand_equals_token || op == .question_question_equals_token
		|| op == .comma_token || is_simple_bloom_bin_op(op)
}

@[inline; noalloc]
fn is_non_narrowable_bloom_leaf(k ast.SyntaxKind) bool {
	return k == .arrow_function || k == .function_expression
		|| k == .object_literal_expression || k == .array_literal_expression
		|| k == .template_expression || k == .new_expression || k == .class_expression
		|| k == .jsx_element || k == .jsx_self_closing_element || k == .jsx_fragment
		|| k == .tagged_template_expression
}

@[direct_array_access]
fn (mut c Checker) collect_condition_bloom(cond_node mem.NodeId) (u64, bool) {
	mut cur := flow_skip_parens(c.sf, cond_node)
	if cur == mem.nil_node_id {
		return 0, false
	}
	bm, ok := c.collect_simple_cond_mask(cur)
	if ok {
		return bm, false
	}
	for c.sf.kind(cur) == .prefix_unary_expression {
		cur = flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(cur, &ast.slot_operand))
		if cur == mem.nil_node_id {
			return 0, false
		}
	}
	cur_k := c.sf.kind(cur)
	if is_non_narrowable_bloom_leaf(cur_k) {
		return 0, false
	}
	mut parts := [8]mem.NodeId{}
	mut sp := 0
	if cur_k == .binary_expression {
		op_tok := c.sf.tree.get_node_field_row(cur, &ast.slot_operator_token)
		op := if op_tok != mem.nil_node_id { c.sf.kind(op_tok) } else { ast.SyntaxKind.unknown }
		if is_split_bloom_bin_op(op) {
			parts[0] = c.sf.tree.get_node_field_row(cur, &ast.slot_left)
			parts[1] = c.sf.tree.get_node_field_row(cur, &ast.slot_right)
			sp = 2
		}
	} else if cur_k == .call_expression {
		args_top := c.sf.tree.list_slice(c.sf.tree.arguments_of(cur))
		if args_top.len <= 6 {
			parts[0] = c.sf.tree.expression_of(cur)
			sp = 1
			for an in args_top {
				an_s := flow_skip_parens(c.sf, an)
				if an_s != mem.nil_node_id && !is_non_narrowable_bloom_leaf(c.sf.kind(an_s)) {
					if sp >= 8 {
						sp = 0
						break
					}
					parts[sp] = an_s
					sp++
				}
			}
		}
	}
	if sp > 0 {
		// Handle shallow binary / call chains (up to 8 parts) without cold stack setup
		mut comb := u64(0)
		mut handled := true
		for sp > 0 {
			sp--
			mut p := flow_skip_parens(c.sf, parts[sp])
			if p == mem.nil_node_id {
				continue
			}
			p_bm, p_ok := c.collect_simple_cond_mask(p)
			if p_ok {
				comb |= p_bm
				continue
			}
			for c.sf.kind(p) == .prefix_unary_expression {
				p = flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(p, &ast.slot_operand))
				if p == mem.nil_node_id {
					break
				}
			}
			if p == mem.nil_node_id {
				continue
			}
			p_kind := c.sf.kind(p)
			if is_non_narrowable_bloom_leaf(p_kind) {
				continue
			}
			if p_kind == .binary_expression && sp + 2 <= 8 {
				pt := c.sf.tree.get_node_field_row(p, &ast.slot_operator_token)
				pop := if pt != mem.nil_node_id {
					c.sf.kind(pt)
				} else {
					ast.SyntaxKind.unknown
				}
				if is_split_bloom_bin_op(pop) {
					parts[sp] = c.sf.tree.get_node_field_row(p, &ast.slot_left)
					parts[sp + 1] = c.sf.tree.get_node_field_row(p, &ast.slot_right)
					sp += 2
					continue
				}
			} else if p_kind == .call_expression {
				args_l := c.sf.tree.list_slice(c.sf.tree.arguments_of(p))
				if args_l.len <= 6 && sp + 1 < 8 {
					old_sp := sp
					parts[sp] = c.sf.tree.expression_of(p)
					sp++
					mut fit := true
					for an in args_l {
						an_s := flow_skip_parens(c.sf, an)
						if an_s != mem.nil_node_id && !is_non_narrowable_bloom_leaf(c.sf.kind(an_s)) {
							if sp >= 8 {
								fit = false
								break
							}
							parts[sp] = an_s
							sp++
						}
					}
					if fit {
						continue
					}
					sp = old_sp
				}
			}
			handled = false
			break
		}
		if handled {
			return comb, false
		}
	}
	return c.collect_condition_bloom_complex(cur)
}

@[noinline]
fn (mut c Checker) store_const_alias_cache(expr mem.NodeId, init_node mem.NodeId, sym GlobalSymbolId) {
	if isnil(c.const_alias_cache) {
		c.const_alias_cache = mem.alloc_noscan_array[ConstAliasCacheEntry](256)
		for ci in 0 .. 256 {
			unsafe {
				c.const_alias_cache[ci].file_idx = -1
			}
		}
	}
	cslot := (u32(expr) * u32(2654435761)) & 255
	unsafe {
		c.const_alias_cache[cslot] = ConstAliasCacheEntry{
			file_idx:  c.file_idx
			expr:      u32(expr)
			init_node: u32(init_node)
			sym:       u32(sym)
		}
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) collect_condition_bloom_complex(cond_node mem.NodeId) (u64, bool) {
	if cond_node == mem.nil_node_id {
		return 0, false
	}
	has_alias := c.has_flow_alias_bl
	mut mask := u64(0)
	mut stack := [48]mem.NodeId{}
	mut alias_depth := [48]u8{}
	mut sp := 1
	stack[0] = cond_node
	alias_depth[0] = 0
	mut steps := 0
	for sp > 0 {
		sp--
		cur := flow_skip_parens(c.sf, stack[sp])
		ad := alias_depth[sp]
		if cur == mem.nil_node_id {
			continue
		}
		steps++
		if steps > 48 {
			return mask, true
		}
		k := c.sf.kind(cur)
		match k {
			.identifier {
				a := c.sf.tree.identifier_atom(cur)
				eff_a := if a != mem.empty_atom_id {
					a
				} else {
					c.intern_atom(c.sf.tree.identifier_text(cur))
				}
				mask |= u64(1) << (u32(eff_a) & 63)
				if ad < 3 && has_alias
					&& (c.flow_alias_bloom[(u32(eff_a) >> 6) & 3] & (u64(1) << (u32(eff_a) & 63))) != 0 {
					mut cached_alias_handled := false
					if !isnil(c.const_alias_cache) {
						cslot := (u32(cur) * u32(2654435761)) & 255
						ent := unsafe { &c.const_alias_cache[cslot] }
						if ent.file_idx == c.file_idx && ent.expr == u32(cur) {
							cached_alias_handled = true
							if ent.init_node != 0 {
								if sp >= 48 {
									return mask, true
								}
								stack[sp] = mem.NodeId(ent.init_node)
								alias_depth[sp] = ad + 1
								sp++
							}
						}
					}
					if !cached_alias_handled {
						mut init_found := mem.nil_node_id
						sym := c.get_flow_target_symbol(cur, .identifier)
						if sym != nil_global_symbol_id {
							cs := c.env.get_symbol_compact(sym)
							if (cs.flags & binder.sym_variable) != 0 && cs.decl_len == 1 {
								mut dn := mem.nil_node_id
								if cs.value_file == c.sf.file_id && cs.value_decl != mem.nil_node_id {
									dn = cs.value_decl
								} else if cs.value_file == mem.nil_file_id {
									if d0 := c.env.symbol_decl_first(sym) {
										if d0.file_id == c.sf.file_id {
											dn = d0.node
										}
									}
								}
								if dn != mem.nil_node_id {
									dk := c.sf.kind(dn)
									if dk == .variable_declaration
										&& (binder.get_combined_node_flags(c.sf, dn) & ast.nf_const) != 0 {
										vd := c.sf.tree.as_variable_decl(dn)
										if vd.type_node == mem.nil_node_id
											&& vd.initializer != mem.nil_node_id {
											init_e := flow_skip_parens(c.sf, vd.initializer)
											if is_narrowable_alias_init(c.sf, init_e) {
												init_found = init_e
											}
										}
									}
								}
							}
						}
						c.store_const_alias_cache(cur, init_found, sym)
						if init_found != mem.nil_node_id {
							if sp >= 48 {
								return mask, true
							}
							stack[sp] = init_found
							alias_depth[sp] = ad + 1
							sp++
						}
					}
				}
			}
			.this_keyword {
				mask |= u64(1) << (u32(this_flow_atom) & 63)
			}
			.property_access_expression, .non_null_expression, .as_expression,
			.type_assertion_expression, .satisfies_expression, .await_expression,
			.postfix_unary_expression, .spread_element {
				if sp >= 48 {
					return mask, true
				}
				stack[sp] = if k == .postfix_unary_expression {
					c.sf.tree.get_node_field_row(cur, &ast.slot_operand)
				} else {
					c.sf.tree.expression_of(cur)
				}
				alias_depth[sp] = ad
				sp++
			}
			.element_access_expression {
				arg := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(cur,
					&ast.slot_argument_expression))
				if sp + 2 > 48 {
					return mask, true
				}
				stack[sp] = c.sf.tree.expression_of(cur)
				alias_depth[sp] = ad
				sp++
				if arg != mem.nil_node_id && !binder.is_string_or_numeric_literal_like(c.sf, arg) {
					stack[sp] = arg
					alias_depth[sp] = ad
					sp++
				}
			}
			.prefix_unary_expression {
				if sp >= 48 {
					return mask, true
				}
				stack[sp] = c.sf.tree.get_node_field_row(cur, &ast.slot_operand)
				alias_depth[sp] = ad
				sp++
			}
			.type_of_expression {
				if sp >= 48 {
					return mask, true
				}
				stack[sp] = c.sf.tree.get_node_field_row(cur, &ast.slot_expression)
				alias_depth[sp] = ad
				sp++
			}
			.binary_expression {
				if sp + 2 > 48 {
					return mask, true
				}
				stack[sp] = c.sf.tree.get_node_field_row(cur, &ast.slot_left)
				alias_depth[sp] = ad
				sp++
				stack[sp] = c.sf.tree.get_node_field_row(cur, &ast.slot_right)
				alias_depth[sp] = ad
				sp++
			}
			.conditional_expression {
				if sp + 3 > 48 {
					return mask, true
				}
				stack[sp] = c.sf.tree.get_node_field_row(cur, &ast.slot_condition)
				alias_depth[sp] = ad
				sp++
				stack[sp] = c.sf.tree.get_node_field_row(cur, &ast.slot_when_true)
				alias_depth[sp] = ad
				sp++
				stack[sp] = c.sf.tree.get_node_field_row(cur, &ast.slot_when_false)
				alias_depth[sp] = ad
				sp++
			}
			.call_expression {
				callee := c.sf.tree.expression_of(cur)
				args_list := c.sf.tree.list_slice(c.sf.tree.arguments_of(cur))
				if sp + 1 + args_list.len > 48 {
					return mask, true
				}
				stack[sp] = callee
				alias_depth[sp] = ad
				sp++
				for a_node in args_list {
					stack[sp] = a_node
					alias_depth[sp] = ad
					sp++
				}
			}
			.true_keyword, .false_keyword, .null_keyword, .numeric_literal, .string_literal,
			.no_substitution_template_literal, .big_int_literal, .arrow_function,
			.function_expression, .object_literal_expression, .array_literal_expression,
			.template_expression, .new_expression, .class_expression, .jsx_element,
			.jsx_self_closing_element, .jsx_fragment, .tagged_template_expression {
				// literals & non-narrowable expressions cannot narrow outer references
			}
			else {
				return mask, true
			}
		}
	}
	return mask, false
}

@[direct_array_access; noinline]
fn (mut c Checker) build_tight_cond_alias_bloom() {
	c.flow_alias_bloom = [4]u64{}
	c.has_flow_alias_bl = false
	if !c.bf.has_flow_alias_bloom || c.sf.is_declaration_file {
		return
	}
	n_syms := c.bf.symbols.items.len
	if n_syms > 4096 {
		c.flow_alias_bloom[0] = c.bf.flow_alias_bloom[0]
		c.flow_alias_bloom[1] = c.bf.flow_alias_bloom[1]
		c.flow_alias_bloom[2] = c.bf.flow_alias_bloom[2]
		c.flow_alias_bloom[3] = c.bf.flow_alias_bloom[3]
		c.has_flow_alias_bl = c.bf.has_flow_alias_bloom
		return
	}
	mut has_any := false
	for si in 1 .. n_syms {
		s := unsafe { &c.bf.symbols.items[si] }
		if (s.flags & binder.sym_block_scoped_variable) == 0 || s.decl_len != 1 {
			continue
		}
		dn := if s.value_decl != mem.nil_node_id { s.value_decl } else { mem.NodeId(s.decl_start) }
		if dn == mem.nil_node_id || c.sf.kind(dn) != .variable_declaration {
			continue
		}
		if (binder.get_combined_node_flags(c.sf, dn) & ast.nf_const) == 0 {
			continue
		}
		vd := c.sf.tree.as_variable_decl(dn)
		if vd.type_node != mem.nil_node_id || vd.initializer == mem.nil_node_id {
			continue
		}
		init_e := flow_skip_parens(c.sf, vd.initializer)
		if !is_narrowable_alias_init(c.sf, init_e) {
			continue
		}
		mut eff_a := s.name_atom
		if eff_a == mem.empty_atom_id {
			name_n := c.sf.tree.name_of(dn)
			if name_n == mem.nil_node_id || c.sf.kind(name_n) != .identifier {
				continue
			}
			a := c.sf.tree.identifier_atom(name_n)
			eff_a = if a != mem.empty_atom_id {
				a
			} else {
				c.intern_atom(c.sf.tree.identifier_text(name_n))
			}
		}
		if eff_a != mem.empty_atom_id {
			c.flow_alias_bloom[(u32(eff_a) >> 6) & 3] |= u64(1) << (u32(eff_a) & 63)
			has_any = true
		}
	}
	c.has_flow_alias_bl = has_any
}

@[direct_array_access; noinline]
fn (mut c Checker) ensure_flow_skip_index() {
	if c.flow_skip_file == c.file_idx {
		return
	}
	if isnil(c.bf) || isnil(c.sf) || c.bf.flows.nodes.len < 32 {
		return
	}
	n := c.bf.flows.nodes.len
	c.flow_skip_file = c.file_idx
	if c.flow_skip.cap < n {
		c.flow_skip.ensure_cap(n)
	}
	if c.flow_skip.len < n {
		unsafe {
			c.flow_skip.len = n
		}
	}
	skip_ptr := unsafe { &FlowSkipEntry(c.flow_skip.data) }
	unsafe {
		skip_ptr[0] = FlowSkipEntry{}
	}
	c.build_tight_cond_alias_bloom()
	flow_nodes := unsafe { &binder.FlowNode(c.bf.flows.nodes.data) }
	list_buf := unsafe { &mem.FlowId(c.bf.flows.list_buf.data) }
	list_buf_len := c.bf.flows.list_buf.len
	mut back_dsts_buf := [64]int{}
	mut back_dsts_len := 0
	mut back_dsts_heap := empty_view[int]()
	mut max_back_ant := 0
	mut cond_cache_node := [64]mem.NodeId{}
	mut cond_cache_mask := [64]u64{}
	mut cond_cache_op := [64]u8{}
	mut last_sw_stmt := mem.nil_node_id
	mut last_sw_mask := u64(0)
	mut last_sw_op := u8(0)
	for i in 1 .. n {
		fn_data := unsafe { &flow_nodes[i] }
		fl := fn_data.flags
		mut m := u64(0)
		mut op := u8(0)
		if (fl & binder.flow_unreachable) != 0 {
			op = 1
		} else if (fl & binder.flow_start) != 0 {
			// Closure outer-capture reachability is gated per reference via state.can_bloom_skip.
		} else if (fl & binder.flow_call) != 0 {
			op = 1 | flow_no_is_call
			if fn_data.node != mem.nil_node_id && c.resolved_call_sigs.count() > 0
				&& c.sf.kind(fn_data.node) == .call_expression {
				ck0 := node_key(c.sf.file_id, fn_data.node)
				if rsig := c.resolved_call_sigs.get(ck0) {
					rs := c.store.get_sig(rsig)
					if !rs.has_type_predicate()
						&& (c.store.flags(c.get_sig_ret_type(rsig)) & tf_never) == 0 {
						op = 2 | flow_no_is_call
					}
				}
			}
		} else if (fl & binder.flow_assignment) != 0 {
			op = flow_no_is_assign
			if fn_data.node != mem.nil_node_id {
				fk := c.sf.kind(fn_data.node)
				mut target_n := mem.nil_node_id
				if fk == .binary_expression {
					target_n = c.sf.tree.get_node_field_row(fn_data.node, &ast.slot_left)
				} else if fk == .variable_declaration || fk == .binding_element {
					target_n = c.sf.tree.name_of(fn_data.node)
				} else if fk == .prefix_unary_expression || fk == .postfix_unary_expression {
					target_n = c.sf.tree.get_node_field_row(fn_data.node, &ast.slot_operand)
				} else if fk == .identifier || fk == .property_access_expression
					|| fk == .element_access_expression {
					target_n = fn_data.node
				}
				if target_n != mem.nil_node_id {
					tk := c.sf.kind(target_n)
					if tk == .object_binding_pattern || tk == .array_binding_pattern {
						elems := c.sf.tree.list_slice(c.sf.tree.elements_of(target_n))
						if elems.len > 16 {
							op |= 1
						} else {
							for el in elems {
								if c.sf.kind(el) != .binding_element {
									op |= 1
									break
								}
								en := c.sf.tree.name_of(el)
								if en == mem.nil_node_id || c.sf.kind(en) != .identifier {
									op |= 1
									break
								}
								ea := c.sf.tree.identifier_atom(en)
								eff_ea := if ea != mem.empty_atom_id {
									ea
								} else {
									c.intern_atom(c.sf.tree.identifier_text(en))
								}
								m |= u64(1) << (u32(eff_ea) & 63)
							}
						}
					} else {
						if tk == .identifier {
							ea := c.sf.tree.identifier_atom(target_n)
							eff_ea := if ea != mem.empty_atom_id {
								ea
							} else {
								c.intern_atom(c.sf.tree.identifier_text(target_n))
							}
							m = u64(1) << (u32(eff_ea) & 63)
						} else {
							ra, is_op := c.extract_root_atom_for_flow(target_n)
							if is_op {
								op |= 1
							} else if ra != mem.empty_atom_id {
								m = u64(1) << (u32(ra) & 63)
							} else {
								op |= 1
							}
						}
					}
				} else {
					op |= 1
				}
			} else {
				op |= 1
			}
		} else if (fl & binder.flow_condition) != 0 {
			cn := fn_data.node
			cslot := u32(cn) & 63
			if cn != mem.nil_node_id && cond_cache_node[cslot] == cn {
				m = cond_cache_mask[cslot]
				op = cond_cache_op[cslot]
			} else {
				cm, cop := c.collect_condition_bloom(cn)
				m = cm
				if cop {
					op = 1
				}
				if cn != mem.nil_node_id {
					cond_cache_node[cslot] = cn
					cond_cache_mask[cslot] = m
					cond_cache_op[cslot] = op
				}
			}
		} else if (fl & binder.flow_switch_clause) != 0 {
			sw_stmt := fn_data.switch_statement
			if sw_stmt != mem.nil_node_id {
				if sw_stmt == last_sw_stmt {
					m = last_sw_mask
					op = last_sw_op
				} else {
					sw_e := flow_skip_parens(c.sf, c.sf.tree.expression_of(sw_stmt))
					sk := c.sf.kind(sw_e)
					if sk == .true_keyword || sk == .false_keyword {
						op = 1
					} else {
						ra, is_op := c.extract_root_atom_for_flow(sw_e)
						if is_op {
							op = 1
						} else if ra != mem.empty_atom_id {
							m = u64(1) << (u32(ra) & 63)
						}
					}
					last_sw_stmt = sw_stmt
					last_sw_mask = m
					last_sw_op = op
				}
			}
		}
		mut rb := m
		mut ro := op & 1
		mut sj := u32(0)
		if (fl & binder.flow_unreachable) != 0 {
			ro = 2
		} else if (fl & binder.flow_start) != 0 {
			sj = u32(i)
		} else {
			mut has_back := false
			if (fl & (binder.flow_reduce_label | binder.flow_label | binder.flow_loop_label)) != 0 {
				ls := int(fn_data.list_start)
				al := int(fn_data.list_len)
				if al == 0 || ls + al > list_buf_len {
					ro = 1
				} else {
					mut any_live := false
					mut live_first := true
					for ai in 0 .. al {
						ant := int(unsafe { list_buf[ls + ai] })
						if ant > 0 && ant < i {
							ant_e := unsafe { &skip_ptr[ant] }
							ant_ro := ant_e.reach_opaque
							if ant_ro == 2 {
								continue
							}
							any_live = true
							ro |= ant_ro & 1
							if (ro & 1) == 0 {
								rb |= ant_e.reach_bloom
							}
							ant_sj := ant_e.start_jump
							if live_first {
								sj = ant_sj
								live_first = false
							} else if sj != ant_sj {
								sj = 0
							}
						} else if ant >= i && ant < n {
							has_back = true
							any_live = true
							if ant > max_back_ant {
								max_back_ant = ant
							}
							if live_first {
								sj = 0
								live_first = false
							}
						} else {
							any_live = true
							ro = 1
							sj = 0
						}
					}
					if !any_live {
						ro = 2
					}
				}
			} else {
				ant := int(fn_data.antecedent)
				if ant > 0 && ant < i {
					ant_e := unsafe { &skip_ptr[ant] }
					ant_ro := ant_e.reach_opaque
					if (op & 1) != 0 {
						ro = 1
					} else if ant_ro == 2 {
						ro = 2
					} else {
						ro |= ant_ro & 1
						if (ro & 1) == 0 {
							rb |= ant_e.reach_bloom
						}
						sj = ant_e.start_jump
					}
				} else if ant >= i && ant < n {
					has_back = true
					if ant > max_back_ant {
						max_back_ant = ant
					}
				} else {
					ro = 1
				}
			}
			if has_back {
				if back_dsts_heap.len == 0 && back_dsts_len < 64 {
					back_dsts_buf[back_dsts_len] = i
					back_dsts_len++
				} else {
					if back_dsts_heap.len == 0 {
						back_dsts_heap = []int{cap: 128}
						for bi in 0 .. back_dsts_len {
							back_dsts_heap << back_dsts_buf[bi]
						}
					}
					back_dsts_heap << i
				}
			}
		}
		unsafe {
			skip_ptr[i] = FlowSkipEntry{
				reach_bloom:  rb
				node_bloom:   m
				start_jump:   sj
				reach_opaque: ro
				node_opaque:  op
			}
		}
	}
	back_cnt := if back_dsts_heap.len > 0 { back_dsts_heap.len } else { back_dsts_len }
	if back_cnt > 0 {
		back_dsts := if back_dsts_heap.len > 0 {
			back_dsts_heap
		} else {
			ptr_view(unsafe { &back_dsts_buf[0] }, back_dsts_len)
		}
		propagate_flow_skip_back_edges(n, max_back_ant, back_dsts, flow_nodes, list_buf,
			list_buf_len, skip_ptr)
		if back_dsts_heap.len > 0 {
			unsafe {
				back_dsts_heap.free()
			}
		}
	}
	// Repurpose unused start_jump slots on reach_opaque == 1 nodes to cache
	// their direct antecedent (and transitively path-compress pure unconditional skips),
	// avoiding 40-byte FlowNode loads in get_type_at_flow_node / skip_flow_antecedent.
	for i in 1 .. n {
		mut e := unsafe { &skip_ptr[i] }
		if e.reach_opaque != 1 {
			continue
		}
		fn_d := unsafe { &flow_nodes[i] }
		fl := fn_d.flags
		if (fl & binder.flow_start) != 0 {
			e.node_opaque |= flow_no_is_start
			continue
		}
		if (fl & (binder.flow_unreachable | binder.flow_reduce_label | binder.flow_loop_label)) != 0 {
			continue
		}
		mut ant := u32(0)
		if (fl & binder.flow_label) != 0 {
			if fn_d.list_len == 1 && int(fn_d.list_start) < list_buf_len {
				ant = u32(unsafe { list_buf[fn_d.list_start] })
				if ant > 0 && int(ant) < n {
					e.node_bloom = 0
					e.node_opaque = flow_no_fast_ant
				} else {
					ant = 0
				}
			}
		} else {
			ant = u32(fn_d.antecedent)
			if ant > 0 && int(ant) < n {
				e.node_opaque |= flow_no_fast_ant
			} else {
				ant = 0
			}
		}
		if ant > 0 {
			if int(ant) < i {
				ant_e := unsafe { &skip_ptr[ant] }
				if ant_e.reach_opaque == 1 && (ant_e.node_opaque & flow_no_fast_ant) != 0
					&& (ant_e.node_opaque & 5) == 0 && ant_e.node_bloom == 0 {
					next_ant := ant_e.start_jump
					if next_ant > 0 && int(next_ant) < n {
						ant = next_ant
					}
				}
			}
			e.start_jump = ant
		}
	}
}

@[direct_array_access; noinline]
fn propagate_flow_skip_back_edges(n int, max_back_ant int, back_dsts []int, flow_nodes &binder.FlowNode, list_buf &mem.FlowId, list_buf_len int, skip_ptr &FlowSkipEntry) {
	mut min_dirty := n
	mut any_loop_pass := false
	mut any_changed := false
	for bi in back_dsts {
		fn_data := unsafe { &flow_nodes[bi] }
		fl := fn_data.flags
		mut e_bi := unsafe { &skip_ptr[bi] }
		mut ro_i := e_bi.reach_opaque
		if (ro_i & 1) != 0 {
			continue
		}
		mut rb_i := e_bi.reach_bloom
		mut need := false
		if (fl & (binder.flow_reduce_label | binder.flow_label | binder.flow_loop_label)) != 0 {
			ls := int(fn_data.list_start)
			al := int(fn_data.list_len)
			if ls + al <= list_buf_len {
				for ai in 0 .. al {
					ant := int(unsafe { list_buf[ls + ai] })
					if ant >= bi && ant < n {
						ant_e := unsafe { &skip_ptr[ant] }
						ant_ro := ant_e.reach_opaque
						if ant_ro == 2 {
							continue
						}
						if (ant_ro & 1) != 0 || ro_i == 2 {
							ro_i = if (ant_ro & 1) != 0 { u8(1) } else { u8(0) }
							need = true
							if ro_i == 1 {
								break
							}
						}
						ant_rb := ant_e.reach_bloom
						if (ant_rb & ~rb_i) != 0 {
							rb_i |= ant_rb
							need = true
						}
					}
				}
			}
		} else {
			ant := int(fn_data.antecedent)
			if ant >= bi && ant < n {
				ant_e := unsafe { &skip_ptr[ant] }
				ant_ro := ant_e.reach_opaque
				if ant_ro != 2 {
					if (ant_ro & 1) != 0 || ro_i == 2 {
						ro_i = if (ant_ro & 1) != 0 { u8(1) } else { u8(0) }
						need = true
					}
					if (ro_i & 1) == 0 {
						ant_rb := ant_e.reach_bloom
						if (ant_rb & ~rb_i) != 0 {
							rb_i |= ant_rb
							need = true
						}
					}
				}
			}
		}
		if need {
			e_bi.reach_opaque = ro_i
			if (ro_i & 1) == 0 {
				e_bi.reach_bloom = rb_i
			}
			any_changed = true
			any_loop_pass = true
			if bi < min_dirty {
				min_dirty = bi
			}
		}
	}
	loop_limit := if max_back_ant + 1 < n { max_back_ant + 1 } else { n }
	mut pass := 1
	for pass < 4 && min_dirty < n {
		start_i := if pass == 1 && min_dirty + 1 < loop_limit {
			min_dirty + 1
		} else {
			min_dirty
		}
		pass++
		any_loop_pass = true
		mut pass_changed := false
		for i in start_i .. loop_limit {
			fn_data := unsafe { &flow_nodes[i] }
			fl := fn_data.flags
			if (fl & (binder.flow_unreachable | binder.flow_start)) != 0 {
				continue
			}
			mut e_i := unsafe { &skip_ptr[i] }
			mut ro := e_i.reach_opaque
			if (ro & 1) != 0 {
				continue
			}
			mut rb := e_i.reach_bloom
			if (fl & (binder.flow_reduce_label | binder.flow_label | binder.flow_loop_label)) != 0 {
				ls := int(fn_data.list_start)
				al := int(fn_data.list_len)
				if ls + al <= list_buf_len {
					mut any_live := false
					for ai in 0 .. al {
						ant := int(unsafe { list_buf[ls + ai] })
						if ant > 0 && ant < n {
							ant_e := unsafe { &skip_ptr[ant] }
							ant_ro := ant_e.reach_opaque
							if ant_ro == 2 {
								continue
							}
							any_live = true
							if (ant_ro & 1) != 0 {
								ro = 1
								break
							}
							rb |= ant_e.reach_bloom
						}
					}
					if any_live && (ro & 1) == 0 {
						ro = 0
					}
				}
			} else {
				ant := int(fn_data.antecedent)
				if ant > 0 && ant < n {
					ant_e := unsafe { &skip_ptr[ant] }
					ant_ro := ant_e.reach_opaque
					if ant_ro != 2 {
						ro = ant_ro & 1
						if ro == 0 {
							rb |= ant_e.reach_bloom
						}
					}
				}
			}
			if ro != e_i.reach_opaque {
				e_i.reach_opaque = ro
				if (ro & 1) == 0 {
					e_i.reach_bloom = rb
				}
				pass_changed = true
				any_changed = true
			} else if (ro & 1) == 0 && rb != e_i.reach_bloom {
				e_i.reach_bloom = rb
				pass_changed = true
				any_changed = true
			}
		}
		if !pass_changed {
			min_dirty = n
			break
		}
		min_dirty = n
		for bi in back_dsts {
			fn_data := unsafe { &flow_nodes[bi] }
			fl := fn_data.flags
			mut e_bi := unsafe { &skip_ptr[bi] }
			mut ro_i := e_bi.reach_opaque
			mut rb_i := e_bi.reach_bloom
			if (ro_i & 1) != 0 {
				continue
			}
			mut need := false
			if (fl & (binder.flow_reduce_label | binder.flow_label | binder.flow_loop_label)) != 0 {
				ls := int(fn_data.list_start)
				al := int(fn_data.list_len)
				if ls + al <= list_buf_len {
					for ai in 0 .. al {
						ant := int(unsafe { list_buf[ls + ai] })
						if ant >= bi && ant < n {
							ant_e := unsafe { &skip_ptr[ant] }
							ant_ro := ant_e.reach_opaque
							if ant_ro == 2 {
								continue
							}
							if (ant_ro & 1) != 0 || ro_i == 2 {
								ro_i = if (ant_ro & 1) != 0 { u8(1) } else { u8(0) }
								need = true
								if ro_i == 1 {
									break
								}
							}
							ant_rb := ant_e.reach_bloom
							if (ant_rb & ~rb_i) != 0 {
								rb_i |= ant_rb
								need = true
							}
						}
					}
				}
			} else {
				ant := int(fn_data.antecedent)
				if ant >= bi && ant < n {
					ant_e := unsafe { &skip_ptr[ant] }
					ant_ro := ant_e.reach_opaque
					if ant_ro != 2 {
						if (ant_ro & 1) != 0 || ro_i == 2 {
							ro_i = if (ant_ro & 1) != 0 { u8(1) } else { u8(0) }
							need = true
						}
						if (ro_i & 1) == 0 {
							ant_rb := ant_e.reach_bloom
							if (ant_rb & ~rb_i) != 0 {
								rb_i |= ant_rb
								need = true
							}
						}
					}
				}
			}
			if need {
				e_bi.reach_opaque = ro_i
				if (ro_i & 1) == 0 {
					e_bi.reach_bloom = rb_i
				}
				if bi < min_dirty {
					min_dirty = bi
				}
			}
		}
	}
	if min_dirty < n {
		for i in min_dirty .. n {
			unsafe {
				skip_ptr[i].reach_opaque = 1
			}
		}
	} else if any_loop_pass && any_changed && loop_limit < n {
		for i in loop_limit .. n {
			fn_data := unsafe { &flow_nodes[i] }
			fl := fn_data.flags
			if (fl & (binder.flow_unreachable | binder.flow_start)) != 0 {
				continue
			}
			mut e_i := unsafe { &skip_ptr[i] }
			mut ro := e_i.reach_opaque
			if (ro & 1) != 0 {
				continue
			}
			mut rb := e_i.reach_bloom
			if (fl & (binder.flow_reduce_label | binder.flow_label | binder.flow_loop_label)) != 0 {
				ls := int(fn_data.list_start)
				al := int(fn_data.list_len)
				if ls + al <= list_buf_len {
					mut any_live := false
					for ai in 0 .. al {
						ant := int(unsafe { list_buf[ls + ai] })
						if ant > 0 && ant < n {
							ant_e := unsafe { &skip_ptr[ant] }
							ant_ro := ant_e.reach_opaque
							if ant_ro == 2 {
								continue
							}
							any_live = true
							if (ant_ro & 1) != 0 {
								ro = 1
								break
							}
							rb |= ant_e.reach_bloom
						}
					}
					if any_live && (ro & 1) == 0 {
						ro = 0
					}
				}
			} else {
				ant := int(fn_data.antecedent)
				if ant > 0 && ant < n {
					ant_e := unsafe { &skip_ptr[ant] }
					ant_ro := ant_e.reach_opaque
					if ant_ro != 2 {
						ro = ant_ro & 1
						if ro == 0 {
							rb |= ant_e.reach_bloom
						}
					}
				}
			}
			if ro != e_i.reach_opaque {
				e_i.reach_opaque = ro
				if (ro & 1) == 0 {
					e_i.reach_bloom = rb
				}
			} else if (ro & 1) == 0 && rb != e_i.reach_bloom {
				e_i.reach_bloom = rb
			}
		}
	}
}

@[noinline]
fn (c &Checker) dag_overflow_get(visited_idx int, flow_id mem.FlowId) ?mem.TypeId {
	fvp := unsafe { &c.flow_visited_pool[visited_idx] }
	return fvp.get(u64(flow_id))
}

@[noinline]
fn (mut c Checker) dag_overflow_set(visited_idx int, flow_id mem.FlowId, val mem.TypeId) {
	mut fvp := unsafe { &c.flow_visited_pool[visited_idx] }
	fvp.set(u64(flow_id), val)
}

@[noinline]
fn (mut c Checker) narrow_type_by_non_nullish(ant_ty mem.TypeId, raw_node mem.NodeId, mut state FlowAnalysisState) mem.TypeId {
	node := flow_skip_outer_expr(c.sf, raw_node)
	nn := c.narrow_type_by_optionality_at_node(ant_ty, node, true, state)
	return c.narrow_type_by_truthiness_at_node(nn, node, false, mut state)
}

@[direct_array_access; noinline]
fn (mut c Checker) get_type_at_flow_node(flow_id_in mem.FlowId, mut state FlowAnalysisState) mem.TypeId {
	if flow_id_in == mem.nil_flow_id || int(flow_id_in) >= c.bf.flows.nodes.len {
		return state.declared_type
	}
	if state.depth > 128 {
		state.dag_cycle_hits++
		return state.declared_type
	}
	if state.can_node_bloom && int(flow_id_in) < c.flow_skip.len {
		e0 := unsafe { &c.flow_skip[flow_id_in] }
		ro0 := e0.reach_opaque
		if ro0 == 2 {
			return c.store.never_type
		}
		if ro0 == 0 && state.can_bloom_skip && (e0.reach_bloom & state.bloom_bit) == 0 {
			return state.initial_type
		}
	}
	return c.get_type_at_flow_node_walk(flow_id_in, mut state)
}

@[direct_array_access; noinline]
fn (mut c Checker) get_type_at_flow_node_walk_nobloom(flow_id_in mem.FlowId, flow_len int, bbit u64, flow_nodes &binder.FlowNode, list_buf &mem.FlowId, list_buf_len int, mut state FlowAnalysisState) (mem.FlowId, int, bool) {
	mut flow_id := flow_id_in
	mut hops := 0
	for flow_id != mem.nil_flow_id && int(flow_id) < flow_len && hops < 256 {
		hops++
		fn_d := unsafe { &flow_nodes[flow_id] }
		fl := fn_d.flags
		if (fl & binder.flow_unreachable) != 0 {
			return flow_id, hops, true
		}
		if (fl & binder.flow_array_mutation) != 0 && fn_d.antecedent != mem.nil_flow_id {
			flow_id = fn_d.antecedent
			continue
		}
		if (fl & (binder.flow_label | binder.flow_reduce_label | binder.flow_loop_label)) != 0 {
			if (fl & binder.flow_start) == 0
				&& (fl & (binder.flow_reduce_label | binder.flow_loop_label)) == 0
				&& fn_d.list_len == 1 && int(fn_d.list_start) < list_buf_len {
				flow_id = unsafe { list_buf[fn_d.list_start] }
				continue
			}
			break
		}
		if (fl & binder.flow_condition) != 0 && !state.is_destructured
			&& fn_d.antecedent != mem.nil_flow_id && fn_d.node != mem.nil_node_id {
			if c.flow_cond_matches_skip(fn_d.node, state.prop_atoms[0], bbit) {
				flow_id = fn_d.antecedent
				continue
			}
		} else if (fl & binder.flow_assignment) != 0 && !state.is_destructured
			&& fn_d.antecedent != mem.nil_flow_id && fn_d.node != mem.nil_node_id {
			if c.flow_assign_matches_skip(fn_d.node, state.prop_atoms[0], state.is_prop_chain) {
				flow_id = fn_d.antecedent
				continue
			}
		} else if (fl & binder.flow_switch_clause) != 0 && !state.is_destructured
			&& fn_d.antecedent != mem.nil_flow_id && fn_d.switch_statement != mem.nil_node_id {
			if c.flow_switch_matches_skip(fn_d.switch_statement, bbit) {
				flow_id = fn_d.antecedent
				continue
			}
		}
		if (fl & binder.flow_call) != 0 && fn_d.antecedent != mem.nil_flow_id
			&& fn_d.node != mem.nil_node_id && c.resolved_call_sigs.count() > 0 {
			if c.should_skip_resolved_flow_call(flow_id, fn_d.node, false) {
				flow_id = fn_d.antecedent
				continue
			}
		}
		break
	}
	if hops >= 6 {
		c.flow_skip_steps += hops + 1
	}
	return flow_id, hops, false
}

@[direct_array_access; noinline]
fn (mut c Checker) get_type_at_flow_node_walk(flow_id_in mem.FlowId, mut state FlowAnalysisState) mem.TypeId {
	mut flow_id := flow_id_in
	flow_len := c.bf.flows.nodes.len
	can_bloom_skip := state.can_bloom_skip
	bbit := state.bloom_bit
	mut hops := 0
	flow_nodes := unsafe { &binder.FlowNode(c.bf.flows.nodes.data) }
	list_buf := unsafe { &mem.FlowId(c.bf.flows.list_buf.data) }
	list_buf_len := c.bf.flows.list_buf.len
	use_bloom := state.can_node_bloom && c.flow_skip.len >= flow_len
	if _unlikely_(!use_bloom) {
		nb_fid, nb_hops, nb_unreach := c.get_type_at_flow_node_walk_nobloom(flow_id, flow_len,
			bbit, flow_nodes, list_buf, list_buf_len, mut state)
		if nb_unreach {
			return c.store.never_type
		}
		flow_id = nb_fid
		hops = nb_hops
	} else {
		skip_ptr := unsafe { &FlowSkipEntry(c.flow_skip.data) }
		mut resolved_calls_state := i8(-1)
		for flow_id != mem.nil_flow_id && int(flow_id) < flow_len && hops < 256 {
			hops++
			e := unsafe { &skip_ptr[flow_id] }
			ro_v := e.reach_opaque
			if ro_v == 0 {
				if (e.reach_bloom & bbit) == 0 {
					if can_bloom_skip {
						return state.initial_type
					}
					sj := e.start_jump
					if sj != 0 {
						if sj != u32(flow_id) {
							flow_id = mem.FlowId(sj)
						}
						break
					}
					fn_d := unsafe { &flow_nodes[flow_id] }
					fl := fn_d.flags
					if (fl & (binder.flow_label | binder.flow_reduce_label | binder.flow_loop_label)) != 0 {
						if fn_d.list_len > 0 && int(fn_d.list_start) < list_buf_len {
							if (fl & (binder.flow_reduce_label | binder.flow_loop_label)) == 0
								&& fn_d.list_len == 1 {
								flow_id = unsafe { list_buf[fn_d.list_start] }
								continue
							}
							ant0 := unsafe { list_buf[fn_d.list_start] }
							if ant0 != mem.nil_flow_id && int(ant0) < int(flow_id)
								&& unsafe { skip_ptr[ant0].reach_opaque } == 0 {
								flow_id = ant0
								continue
							}
						}
						break
					}
					if fn_d.antecedent != mem.nil_flow_id {
						flow_id = fn_d.antecedent
						continue
					}
					break
				}
				if (e.node_bloom & bbit) != 0 {
					break
				}
				fn_d := unsafe { &flow_nodes[flow_id] }
				fl := fn_d.flags
				if (fl & (binder.flow_label | binder.flow_reduce_label | binder.flow_loop_label)) != 0 {
					if (fl & (binder.flow_reduce_label | binder.flow_loop_label)) == 0
						&& fn_d.list_len == 1 && int(fn_d.list_start) < list_buf_len {
						flow_id = unsafe { list_buf[fn_d.list_start] }
						continue
					}
					break
				}
				if fn_d.antecedent != mem.nil_flow_id {
					flow_id = fn_d.antecedent
					continue
				}
				break
			}
			if ro_v == 1 {
				nop := e.node_opaque
				if (nop & flow_no_fast_ant) != 0 {
					if (nop & 4) != 0 {
						return c.store.never_type
					}
					if (nop & 1) == 0 {
						if (e.node_bloom & bbit) == 0 {
							flow_id = mem.FlowId(e.start_jump)
							continue
						}
						break
					}
					try_assign := (nop & flow_no_is_assign) != 0 && !state.is_destructured
					mut try_call := false
					if (nop & flow_no_is_call) != 0 && (nop & 2) == 0 {
						if resolved_calls_state < 0 {
							resolved_calls_state = if c.resolved_call_sigs.count() > 0 {
								i8(1)
							} else {
								i8(0)
							}
						}
						try_call = resolved_calls_state == 1
					}
					if !try_assign && !try_call {
						break
					}
					fn_d := unsafe { &flow_nodes[flow_id] }
					if try_assign && fn_d.node != mem.nil_node_id {
						if c.flow_assign_matches_skip(fn_d.node, state.prop_atoms[0],
							state.is_prop_chain) {
							flow_id = mem.FlowId(e.start_jump)
							continue
						}
					}
					if try_call && fn_d.node != mem.nil_node_id {
						if c.should_skip_resolved_flow_call(flow_id, fn_d.node, true) {
							flow_id = mem.FlowId(e.start_jump)
							continue
						}
					}
				}
				break
			}
			return c.store.never_type
		}
	}
	if flow_id == mem.nil_flow_id || int(flow_id) >= flow_len {
		return state.declared_type
	}
	fn_data := unsafe { &flow_nodes[flow_id] }
	fn_flags := fn_data.flags
	if (fn_flags & binder.flow_unreachable) != 0 {
		return c.store.never_type
	}
	if (fn_flags & binder.flow_start) != 0 {
		if fn_data.node == mem.nil_node_id || state.is_prop_chain
			|| state.target_sym == nil_global_symbol_id {
			return state.initial_type
		}
		fn_k := c.sf.kind(fn_data.node)
		if fn_k != .arrow_function && fn_k != .function_expression
			&& fn_k != .method_declaration && fn_k != .get_accessor
			&& fn_k != .set_accessor {
			return state.initial_type
		}
		return c.resolve_flow_start_closure(flow_id, fn_data.node, mut state)
	}
	if (fn_flags & (binder.flow_label | binder.flow_reduce_label | binder.flow_shared)) == 0 {
		fn_ant := fn_data.antecedent
		fn_node := fn_data.node
		if (fn_flags & binder.flow_assignment) != 0 {
			can_asg_memo := state.can_memo && c.flow_depth == 1 && flow_id != state.entry_flow
				&& state.in_loop_labels == 0 && !state.is_destructured
				&& c.active_flow_assigns.count() == 0 && c.active_flow_calls.count() == 0
			mut asg_hash := u64(0)
			if can_asg_memo && c.flow_state_entries.len == flow_memo_slots {
				a1_a := if state.prop_len == 2 { state.prop_atoms[1] } else { mem.empty_atom_id }
				asg_hash = flow_state_hash(c.file_idx, flow_id, state.target_sym,
					state.declared_type, state.initial_type, state.prop_len, state.prop_atoms[0],
					a1_a)
				hit, hit_nev := c.lookup_flow_state_memo_ex(asg_hash, flow_id, state.target_sym,
					state.declared_type, state.initial_type, state.prop_len, state.prop_atoms[0],
					a1_a)
				if hit != mem.nil_type_id {
					if hit_nev {
						state.narrowed_to_never = true
					}
					return hit
				}
			}
			asg_dseq0 := c.def_cycle_seq
			asg_cseq0 := c.rules.cycle_seq
			asg_lim0 := c.rules.limit_seq
			asg_cyc0 := state.dag_cycle_hits
			asg_nev0 := state.narrowed_to_never
			state.depth++
			res_asg := c.narrow_type_by_assignment(fn_ant, fn_node, mut state)
			state.depth--
			if can_asg_memo && state.dag_cycle_hits == asg_cyc0 && c.def_cycle_seq == asg_dseq0
				&& c.rules.cycle_seq == asg_cseq0 && c.rules.limit_seq == asg_lim0
				&& (!asg_nev0 || (c.store.flags(res_asg) & tf_never) == 0) {
				c.save_flow_state_memo_ex(flow_id, asg_hash, &state, res_asg,
					!asg_nev0 && state.narrowed_to_never)
			}
			return res_asg
		}
		if (fn_flags & binder.flow_call) != 0 {
			can_call_memo := state.can_memo && c.flow_depth == 1 && flow_id != state.entry_flow
				&& state.in_loop_labels == 0 && !state.is_destructured
				&& c.active_flow_assigns.count() == 0 && c.active_flow_calls.count() == 0
				&& c.active_call_exprs.count() == 0
			mut call_hash := u64(0)
			if can_call_memo && c.flow_state_entries.len == flow_memo_slots {
				a1_c := if state.prop_len == 2 { state.prop_atoms[1] } else { mem.empty_atom_id }
				call_hash = flow_state_hash(c.file_idx, flow_id, state.target_sym,
					state.declared_type, state.initial_type, state.prop_len, state.prop_atoms[0],
					a1_c)
				hit, hit_nev := c.lookup_flow_state_memo_ex(call_hash, flow_id, state.target_sym,
					state.declared_type, state.initial_type, state.prop_len, state.prop_atoms[0],
					a1_c)
				if hit != mem.nil_type_id {
					if hit_nev {
						state.narrowed_to_never = true
					}
					return hit
				}
			}
			call_dseq0 := c.def_cycle_seq
			call_cseq0 := c.rules.cycle_seq
			call_lim0 := c.rules.limit_seq
			call_cyc0 := state.dag_cycle_hits
			call_nev0 := state.narrowed_to_never
			state.depth++
			ant_ty := c.get_type_at_flow_node(fn_ant, mut state)
			res_call := if (c.store.flags(ant_ty) & tf_never) != 0 {
				c.store.never_type
			} else {
				c.narrow_type_by_call_at_flow(ant_ty, flow_id, fn_node, mut state)
			}
			state.depth--
			if can_call_memo && state.dag_cycle_hits == call_cyc0 && c.def_cycle_seq == call_dseq0
				&& c.rules.cycle_seq == call_cseq0 && c.rules.limit_seq == call_lim0
				&& c.active_call_exprs.count() == 0
				&& (!call_nev0 || (c.store.flags(res_call) & tf_never) == 0) {
				c.save_flow_state_memo_ex(flow_id, call_hash, &state, res_call,
					!call_nev0 && state.narrowed_to_never)
			}
			return res_call
		}
		if (fn_flags & (binder.flow_condition | binder.flow_switch_clause)) != 0 {
			state.depth++
			mut res_lin := mem.nil_type_id
			if (fn_flags & binder.flow_condition) != 0 {
				ant_ty := c.get_type_at_flow_node(fn_ant, mut state)
				if (c.store.flags(ant_ty) & tf_never) != 0 {
					res_lin = c.store.never_type
				} else {
					res_lin = if (fn_flags & binder.flow_non_nullish) != 0 {
						c.narrow_type_by_non_nullish(ant_ty, fn_node, mut state)
					} else {
						c.narrow_type_by_condition(ant_ty, fn_node,
							(fn_flags & binder.flow_true_condition) != 0, mut state)
					}
					if (c.store.flags(res_lin) & tf_never) != 0 {
						state.narrowed_to_never = true
					}
				}
			} else {
				fn_sw := fn_data.switch_statement
				fn_cs := int(fn_data.clause_start)
				fn_ce := int(fn_data.clause_end)
				ant_ty := c.get_type_at_flow_node(fn_ant, mut state)
				res_lin = c.narrow_type_by_switch_clause(ant_ty, fn_sw, fn_cs, fn_ce, mut state)
				if (c.store.flags(res_lin) & tf_never) != 0 {
					state.narrowed_to_never = true
				}
			}
			state.depth--
			return res_lin
		}
		if fn_ant == mem.nil_flow_id {
			return state.declared_type
		}
		state.depth++
		res_ant := c.get_type_at_flow_node(fn_ant, mut state)
		state.depth--
		return res_ant
	}
	fn_list_len := int(fn_data.list_len)
	if (fn_flags & binder.flow_label) != 0
		&& (fn_flags & (binder.flow_reduce_label | binder.flow_loop_label | binder.flow_shared)) == 0
		&& fn_list_len == 0 {
		return state.declared_type
	}
	can_lbl_memo := state.can_memo && c.flow_depth == 1 && flow_id != state.entry_flow
		&& state.in_loop_labels == 0 && (fn_flags & binder.flow_loop_label) == 0
		&& c.active_flow_assigns.count() == 0 && c.active_flow_calls.count() == 0
	sbit := u64(1) << (u32(flow_id) & 63)
	if (state.shared_bloom & sbit) != 0 {
		if cached := state.dag_get(flow_id) {
			if state.in_loop_labels > 0 || (c.store.flags(cached) & tf_never) != 0 {
				state.dag_cycle_hits++
			}
			return cached
		}
		if _unlikely_(state.dag_overflowed) {
			if cached := c.dag_overflow_get(state.visited_idx, flow_id) {
				if state.in_loop_labels > 0 || (c.store.flags(cached) & tf_never) != 0 {
					state.dag_cycle_hits++
				}
				return cached
			}
		}
	}
	if (fn_flags & binder.flow_loop_label) != 0
		&& (fn_flags & binder.flow_reduce_label) == 0 && fn_list_len > 0 {
		return c.resolve_flow_loop_label(flow_id_in, flow_id, hops, fn_list_len, mut state)
	}
	mut lbl_hash := u64(0)
	if can_lbl_memo && c.flow_state_entries.len == flow_memo_slots {
		a1_l := if state.prop_len == 2 { state.prop_atoms[1] } else { mem.empty_atom_id }
		lbl_hash = flow_state_hash(c.file_idx, flow_id, state.target_sym, state.declared_type,
			state.initial_type, state.prop_len, state.prop_atoms[0], a1_l)
		hit := c.lookup_flow_state_memo(lbl_hash, flow_id, state.target_sym,
			state.declared_type, state.initial_type, state.prop_len, state.prop_atoms[0],
			a1_l)
		if hit != mem.nil_type_id {
			if (c.store.flags(hit) & tf_never) != 0 {
				state.narrowed_to_never = true
			}
			state.shared_bloom |= sbit
			if !state.dag_set(flow_id, hit) {
				c.dag_overflow_set(state.visited_idx, flow_id, hit)
			}
			return hit
		}
	}
	// Break cycles at labels with never_type (lattice bottom) so back-edges do not widen
	// narrowed references back to declared_type.
	state.shared_bloom |= sbit
	if !state.dag_set(flow_id, c.store.never_type) {
		c.dag_overflow_set(state.visited_idx, flow_id, c.store.never_type)
	}
	lbl_dseq0 := c.def_cycle_seq
	lbl_cseq0 := c.rules.cycle_seq
	lbl_lim0 := c.rules.limit_seq
	lbl_cyc0 := state.dag_cycle_hits
	state.active_labels++
	state.depth++
	res := c.get_type_at_flow_node_worker(flow_id, fn_flags, mut state)
	state.depth--
	state.active_labels--
	if !state.dag_set(flow_id, res) {
		c.dag_overflow_set(state.visited_idx, flow_id, res)
	}
	if can_lbl_memo && state.dag_cycle_hits == lbl_cyc0 && c.def_cycle_seq == lbl_dseq0
		&& c.rules.cycle_seq == lbl_cseq0 && c.rules.limit_seq == lbl_lim0 {
		c.save_flow_state_memo(flow_id, lbl_hash, &state, res)
	}
	if hops >= 2 && flow_id_in != flow_id
		&& (unsafe { flow_nodes[flow_id_in].flags } & (binder.flow_label | binder.flow_reduce_label | binder.flow_shared)) != 0 {
		sbit_in := u64(1) << (u32(flow_id_in) & 63)
		state.shared_bloom |= sbit_in
		if !state.dag_set(flow_id_in, res) {
			c.dag_overflow_set(state.visited_idx, flow_id_in, res)
		}
	}
	return res
}

@[noinline]
fn (mut c Checker) flow_switch_matches_skip(sw_stmt mem.NodeId, bbit u64) bool {
	sw_e := flow_skip_parens(c.sf, c.sf.tree.expression_of(sw_stmt))
	if sw_e == mem.nil_node_id {
		return true
	}
	sk := c.sf.kind(sw_e)
	if sk == .true_keyword || sk == .false_keyword {
		return false
	}
	ra, is_op := c.extract_root_atom_for_flow(sw_e)
	if is_op || ra == mem.empty_atom_id {
		return false
	}
	return ((u64(1) << (u32(ra) & 63)) & bbit) == 0
}

@[noinline]
fn (mut c Checker) flow_cond_matches_skip(node mem.NodeId, target_atom mem.AtomId, bbit u64) bool {
	if c.sf.kind(node) == .identifier {
		ca := c.sf.tree.identifier_atom(node)
		return ca != mem.empty_atom_id && ca != target_atom
			&& (!c.has_flow_alias_bl
				|| (c.flow_alias_bloom[(u32(ca) >> 6) & 3] & (u64(1) << (u32(ca) & 63))) == 0)
	}
	cm, c_ok := c.collect_simple_cond_mask(node)
	return c_ok && (cm & bbit) == 0
}

@[noinline]
fn (c &Checker) flow_assign_matches_skip(node mem.NodeId, target_atom mem.AtomId, is_prop_chain bool) bool {
	fk := c.sf.kind(node)
	lhs := if fk == .binary_expression {
		c.sf.tree.get_node_field_row(node, &ast.slot_left)
	} else if fk == .variable_declaration || fk == .binding_element {
		c.sf.tree.name_of(node)
	} else if fk == .identifier || fk == .property_access_expression
		|| fk == .element_access_expression {
		node
	} else {
		mem.nil_node_id
	}
	if lhs != mem.nil_node_id {
		lk := c.sf.kind(lhs)
		if lk == .identifier {
			la := c.sf.tree.identifier_atom(lhs)
			return la != mem.empty_atom_id && la != target_atom
		}
		if !is_prop_chain && (lk == .property_access_expression || lk == .element_access_expression) {
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) should_skip_resolved_flow_call(flow_id mem.FlowId, node mem.NodeId, has_bloom_slot bool) bool {
	if c.sf.kind(node) != .call_expression {
		return false
	}
	ck0 := node_key(c.sf.file_id, node)
	if rsig := c.resolved_call_sigs.get(ck0) {
		rs := c.store.get_sig(rsig)
		if !rs.has_type_predicate() && (c.store.flags(c.get_sig_ret_type(rsig)) & tf_never) == 0 {
			if has_bloom_slot {
				unsafe {
					mut e := &c.flow_skip[flow_id]
					e.node_bloom = 0
					e.node_opaque = (e.node_opaque & 0xf8) | 2
				}
			}
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) save_flow_state_memo(flow_id mem.FlowId, h_in u64, state &FlowAnalysisState, res mem.TypeId) {
	c.save_flow_state_memo_ex(flow_id, h_in, state, res, false)
}

@[noinline]
fn (mut c Checker) save_flow_state_memo_ex(flow_id mem.FlowId, h_in u64, state &FlowAnalysisState, res mem.TypeId, narrowed_never bool) {
	if c.flow_depth == 1 && state.in_loop_labels == 0 && c.active_flow_assigns.count() == 0
		&& c.active_flow_calls.count() == 0 {
		a1 := if state.prop_len == 2 { state.prop_atoms[1] } else { mem.empty_atom_id }
		h := if h_in != 0 {
			h_in
		} else {
			flow_state_hash(c.file_idx, flow_id, state.target_sym, state.declared_type,
				state.initial_type, state.prop_len, state.prop_atoms[0], a1)
		}
		c.store_flow_state_entry_ex(flow_id, h, state.target_sym, state.declared_type,
			state.initial_type, state.prop_len, state.prop_atoms[0], a1, res, narrowed_never)
	}
}

@[noinline]
fn (mut c Checker) resolve_flow_start_closure(flow_id mem.FlowId, start_node mem.NodeId, mut state FlowAnalysisState) mem.TypeId {
	if start_node == mem.nil_node_id || state.is_prop_chain
		|| state.target_sym == nil_global_symbol_id {
		return state.initial_type
	}
	fn_k := c.sf.kind(start_node)
	if fn_k != .arrow_function && fn_k != .function_expression
		&& !((fn_k == .method_declaration || fn_k == .get_accessor || fn_k == .set_accessor)
			&& c.sf.kind(c.sf.tree.parent(start_node)) == .object_literal_expression) {
		return state.initial_type
	}
	decl_c := if state.decl_container != mem.nil_node_id {
		state.decl_container
	} else {
		c.symbol_decl_container(state.target_sym)
	}
	if decl_c != start_node
		&& !c.is_symbol_reassigned_for_closure(state.target_sym, start_node) {
		mut outer_flow := c.bf.flow_of(start_node)
		if outer_flow == mem.nil_flow_id || outer_flow == flow_id {
			outer_flow = c.find_outer_flow_for_closure(start_node, flow_id)
		}
		if outer_flow != mem.nil_flow_id && outer_flow != flow_id {
			state.depth++
			res_cl := c.get_type_at_flow_node(outer_flow, mut state)
			state.depth--
			return res_cl
		}
	}
	return state.initial_type
}

@[noinline]
fn (mut c Checker) resolve_flow_loop_label(flow_id_in mem.FlowId, flow_id mem.FlowId, hops int, ant_len int, mut state FlowAnalysisState) mem.TypeId {
	// Evaluate pre-loop antecedent first so narrowed variables do not widen back to declared_type
	// when never reassigned inside the loop body.
	state.shared_bloom |= u64(1) << (u32(flow_id) & 63)
	if !state.dag_set(flow_id, c.store.never_type) {
		c.dag_overflow_set(state.visited_idx, flow_id, c.store.never_type)
	}
	state.active_labels++
	state.in_loop_labels++
	state.dag_cycle_hits++
	state.depth++
	entry_ty := c.get_type_at_flow_node(c.bf.flows.antecedent_at(flow_id, 0), mut state)
	if !state.dag_set(flow_id, entry_ty) {
		c.dag_overflow_set(state.visited_idx, flow_id, entry_ty)
	}
	mut s_parts := [8]mem.TypeId{}
	mut s_n := 0
	loop_mark := if ant_len > 8 {
		state.flow_arena.mark()
	} else {
		mem.ScratchMark{}
	}
	h_ptr := if ant_len > 8 {
		state.arena_alloc_types(ant_len)
	} else {
		unsafe { &mem.TypeId(nil) }
	}
	mut all_same := true
	mut first_ty := mem.nil_type_id
	if (c.store.flags(entry_ty) & tf_never) == 0 {
		first_ty = entry_ty
		if ant_len <= 8 {
			s_parts[0] = entry_ty
		} else {
			unsafe {
				h_ptr[0] = entry_ty
			}
		}
		s_n = 1
	}
	for i := 1; i < ant_len; i++ {
		t := c.get_type_at_flow_node(c.bf.flows.antecedent_at(flow_id, i), mut state)
		if (c.store.flags(t) & tf_never) == 0 {
			if first_ty == mem.nil_type_id {
				first_ty = t
			} else if t != first_ty {
				all_same = false
			}
			if ant_len <= 8 {
				s_parts[s_n] = t
			} else {
				unsafe {
					h_ptr[s_n] = t
				}
			}
			s_n++
		}
	}
	state.depth--
	state.in_loop_labels--
	state.active_labels--
	res := if first_ty == mem.nil_type_id {
		c.store.never_type
	} else if all_same {
		first_ty
	} else if ant_len <= 8 {
		c.get_union_type(ptr_view(unsafe { &s_parts[0] }, s_n))
	} else {
		c.get_union_type(ptr_view(h_ptr, s_n))
	}
	if _unlikely_(ant_len > 8 && state.flow_arena.used_bytes() > loop_mark.used_bytes()) {
		state.flow_arena.rewind(loop_mark)
	}
	if !state.dag_set(flow_id, res) {
		c.dag_overflow_set(state.visited_idx, flow_id, res)
	}
	if hops > 2 && flow_id_in != flow_id
		&& (c.bf.flows.nodes[flow_id_in].flags & (binder.flow_label | binder.flow_reduce_label | binder.flow_shared)) != 0 {
		state.shared_bloom |= u64(1) << (u32(flow_id_in) & 63)
		if !state.dag_set(flow_id_in, res) {
			c.dag_overflow_set(state.visited_idx, flow_id_in, res)
		}
	}
	return res
}

@[inline]
fn (mut c Checker) is_short_flow_decl(mut state FlowAnalysisState) bool {
	s := state.short_decl_state
	if _likely_(s != 0) {
		return s == 2
	}
	ok := c.can_short_flow_declared(state)
	state.short_decl_state = if ok { u8(2) } else { u8(1) }
	return ok
}

@[inline]
fn (mut c Checker) can_short_flow_declared(state &FlowAnalysisState) bool {
	df := c.store.flags(state.declared_type)
	if (df & (tf_any | tf_null | tf_undefined)) == 0
		&& c.store.kind(state.declared_type) != .evolving_array {
		return true
	}
	return state.is_prop_chain || !c.is_evolving_variable_ident(state.target)
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_flow_reduce_label_many(flow_id mem.FlowId, red_len int, mut state FlowAnalysisState) mem.TypeId {
	fn_d := unsafe { &c.bf.flows.nodes[flow_id] }
	list_start := int(fn_d.list_start)
	list_ptr := unsafe { &mem.FlowId(c.bf.flows.list_buf.data) }
	if red_len <= 0 {
		return c.store.never_type
	}
	if red_len == 1 {
		return c.get_type_at_flow_node(unsafe { list_ptr[list_start] }, mut state)
	}
	mut s_parts := [64]mem.TypeId{}
	mut s_n := 0
	red_mark := state.flow_arena.mark()
	h_ptr := if red_len > 64 {
		state.arena_alloc_types(red_len)
	} else {
		unsafe { &mem.TypeId(nil) }
	}
	mut all_same := true
	mut first_ty := mem.nil_type_id
	for i := 0; i < red_len; i++ {
		ant := unsafe { list_ptr[list_start + i] }
		t := c.get_type_at_flow_node(ant, mut state)
		if t == state.declared_type && c.is_short_flow_decl(mut state) {
			if _unlikely_(state.flow_arena.used_bytes() > red_mark.used_bytes()) {
				state.flow_arena.rewind(red_mark)
			}
			return t
		}
		if (c.store.flags(t) & tf_never) == 0 {
			if first_ty == mem.nil_type_id {
				first_ty = t
			} else if t != first_ty {
				all_same = false
			}
			if red_len <= 64 {
				s_parts[s_n] = t
			} else {
				unsafe {
					h_ptr[s_n] = t
				}
			}
			s_n++
		}
	}
	res := if first_ty == mem.nil_type_id {
		c.store.never_type
	} else if all_same {
		first_ty
	} else if red_len <= 64 {
		c.get_union_type(ptr_view(unsafe { &s_parts[0] }, s_n))
	} else {
		c.get_union_type(ptr_view(h_ptr, s_n))
	}
	if _unlikely_(state.flow_arena.used_bytes() > red_mark.used_bytes()) {
		state.flow_arena.rewind(red_mark)
	}
	return res
}

@[direct_array_access; inline]
fn (mut c Checker) skip_flow_antecedent(ant_in mem.FlowId, can_node_bloom bool, can_bloom_skip bool, bbit u64, skip_ptr &FlowSkipEntry, skip_len int, flow_nodes &binder.FlowNode, flow_len int, mut state FlowAnalysisState) (mem.FlowId, mem.TypeId) {
	mut ant := ant_in
	list_buf := unsafe { &mem.FlowId(c.bf.flows.list_buf.data) }
	list_buf_len := c.bf.flows.list_buf.len
	for _ in 0 .. 64 {
		if ant == mem.nil_flow_id || int(ant) >= flow_len {
			break
		}
		mut ro_a := u8(0)
		mut rb_hit := true
		if can_node_bloom && int(ant) < skip_len {
			e := unsafe { &skip_ptr[ant] }
			ro_a = e.reach_opaque
			if ro_a == 2 {
				return ant, c.store.never_type
			}
			if ro_a == 0 {
				rb_hit = (e.reach_bloom & bbit) != 0
				if !rb_hit {
					if can_bloom_skip {
						return ant, state.initial_type
					}
					sj := e.start_jump
					if sj != 0 && sj != u32(ant) {
						ant = mem.FlowId(sj)
						continue
					}
				} else if (e.node_bloom & bbit) != 0 {
					break
				}
			} else {
				nop := e.node_opaque
				if (nop & flow_no_fast_ant) != 0 {
					if (nop & 4) != 0 {
						state.narrowed_to_never = true
						return ant, c.store.never_type
					}
					if (nop & 1) == 0 {
						if (e.node_bloom & bbit) == 0 {
							ant = mem.FlowId(e.start_jump)
							continue
						}
						break
					}
					if (nop & flow_no_is_assign) == 0 || state.is_destructured {
						break
					}
					ad := unsafe { &flow_nodes[ant] }
					if ad.node != mem.nil_node_id
						&& c.flow_assign_matches_skip(ad.node, state.prop_atoms[0],
							state.is_prop_chain) {
						ant = mem.FlowId(e.start_jump)
						continue
					}
					break
				}
				if (nop & flow_no_is_start) == 0 {
					ad := unsafe { &flow_nodes[ant] }
					if (ad.flags & (binder.flow_label | binder.flow_reduce_label | binder.flow_shared)) == 0 {
						break
					}
				}
			}
		}
		ad := unsafe { &flow_nodes[ant] }
		afl := ad.flags
		if (afl & binder.flow_unreachable) != 0 {
			return ant, c.store.never_type
		}
		if (afl & (binder.flow_label | binder.flow_reduce_label | binder.flow_shared)) != 0 {
			if (state.shared_bloom & (u64(1) << (u32(ant) & 63))) != 0 {
				if cached := state.dag_get(ant) {
					if state.in_loop_labels > 0 || (c.store.flags(cached) & tf_never) != 0 {
						state.dag_cycle_hits++
					}
					return ant, cached
				}
				if _unlikely_(state.dag_overflowed) {
					if cached := c.dag_overflow_get(state.visited_idx, ant) {
						if state.in_loop_labels > 0 || (c.store.flags(cached) & tf_never) != 0 {
							state.dag_cycle_hits++
						}
						return ant, cached
					}
				}
			}
			if can_node_bloom && (afl & binder.flow_start) == 0
				&& (afl & (binder.flow_reduce_label | binder.flow_loop_label)) == 0
				&& ad.list_len > 0 && int(ad.list_start) < list_buf_len {
				if ad.list_len == 1 {
					ant = unsafe { list_buf[ad.list_start] }
					continue
				}
				if ro_a == 0 && !rb_hit {
					ant0 := unsafe { list_buf[ad.list_start] }
					if ant0 != mem.nil_flow_id && int(ant0) < int(ant)
						&& unsafe { skip_ptr[ant0].reach_opaque } == 0 {
						ant = ant0
						continue
					}
				}
			}
			break
		}
		if (afl & binder.flow_start) != 0 {
			if ad.node == mem.nil_node_id || state.is_prop_chain
				|| state.target_sym == nil_global_symbol_id {
				return ant, state.initial_type
			}
			break
		}
		if ad.antecedent != mem.nil_flow_id
			&& ((afl & binder.flow_array_mutation) != 0
				|| (can_node_bloom && int(ant) < skip_len && ro_a == 0)) {
			ant = ad.antecedent
			continue
		}
		break
	}
	return ant, mem.nil_type_id
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_flow_label_huge(list_ptr &mem.FlowId, list_start int, ant_len int, mut state FlowAnalysisState) mem.TypeId {
	can_node_bloom := state.can_node_bloom
	can_bloom_skip := state.can_bloom_skip
	skip_len := c.flow_skip.len
	bbit := state.bloom_bit
	skip_ptr := unsafe { &FlowSkipEntry(c.flow_skip.data) }
	flow_nodes := unsafe { &binder.FlowNode(c.bf.flows.nodes.data) }
	flow_len := c.bf.flows.nodes.len
	huge_mark := state.flow_arena.mark()
	h_ptr := state.arena_alloc_types(ant_len)
	mut h_n := 0
	mut all_same := true
	mut first_ty := mem.nil_type_id
	mut prev_ant := mem.nil_flow_id
	mut prev_ty := mem.nil_type_id
	for i := 0; i < ant_len; i++ {
		mut ant := unsafe { list_ptr[list_start + i] }
		mut t := mem.nil_type_id
		if can_node_bloom {
			ant, t = c.skip_flow_antecedent(ant, true, can_bloom_skip, bbit, skip_ptr, skip_len,
				flow_nodes, flow_len, mut state)
		} else if ant != mem.nil_flow_id && int(ant) < flow_len {
			ad := unsafe { &flow_nodes[ant] }
			if (ad.flags & binder.flow_start) != 0
				&& (ad.node == mem.nil_node_id || state.is_prop_chain
					|| state.target_sym == nil_global_symbol_id) {
				t = state.initial_type
			}
		}
		if t == mem.nil_type_id {
			if ant != mem.nil_flow_id && ant == prev_ant {
				t = prev_ty
			} else {
				t = c.get_type_at_flow_node(ant, mut state)
				prev_ant = ant
				prev_ty = t
			}
		}
		if t == state.declared_type && c.is_short_flow_decl(mut state) {
			state.flow_arena.rewind(huge_mark)
			return t
		}
		if (c.store.flags(t) & tf_never) == 0 {
			if first_ty == mem.nil_type_id {
				first_ty = t
			} else if t != first_ty {
				all_same = false
			} else if all_same {
				continue
			}
			if !all_same && h_n > 0 && t == unsafe { h_ptr[h_n - 1] } {
				continue
			}
			unsafe {
				h_ptr[h_n] = t
			}
			h_n++
		}
	}
	res := if first_ty == mem.nil_type_id {
		c.store.never_type
	} else if all_same {
		first_ty
	} else {
		c.get_union_type(ptr_view(h_ptr, h_n))
	}
	state.flow_arena.rewind(huge_mark)
	return res
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_flow_label_mid(list_ptr &mem.FlowId, list_start int, ant_len int, mut state FlowAnalysisState) mem.TypeId {
	can_node_bloom := state.can_node_bloom
	can_bloom_skip := state.can_bloom_skip
	skip_len := c.flow_skip.len
	bbit := state.bloom_bit
	skip_ptr := unsafe { &FlowSkipEntry(c.flow_skip.data) }
	flow_nodes := unsafe { &binder.FlowNode(c.bf.flows.nodes.data) }
	flow_len := c.bf.flows.nodes.len
	mut s_parts := [64]mem.TypeId{}
	mut s_n := 0
	mut all_same := true
	mut first_ty := mem.nil_type_id
	mut prev_ant := mem.nil_flow_id
	mut prev_ty := mem.nil_type_id
	for i := 0; i < ant_len; i++ {
		mut ant := unsafe { list_ptr[list_start + i] }
		mut t := mem.nil_type_id
		if can_node_bloom {
			ant, t = c.skip_flow_antecedent(ant, true, can_bloom_skip, bbit, skip_ptr, skip_len,
				flow_nodes, flow_len, mut state)
		} else if ant != mem.nil_flow_id && int(ant) < flow_len {
			ad := unsafe { &flow_nodes[ant] }
			if (ad.flags & binder.flow_start) != 0
				&& (ad.node == mem.nil_node_id || state.is_prop_chain
					|| state.target_sym == nil_global_symbol_id) {
				t = state.initial_type
			}
		}
		if t == mem.nil_type_id {
			if ant != mem.nil_flow_id && ant == prev_ant {
				t = prev_ty
			} else {
				t = c.get_type_at_flow_node(ant, mut state)
				prev_ant = ant
				prev_ty = t
			}
		}
		if t == state.declared_type && c.is_short_flow_decl(mut state) {
			return t
		}
		if (c.store.flags(t) & tf_never) == 0 {
			if first_ty == mem.nil_type_id {
				first_ty = t
			} else if t != first_ty {
				all_same = false
			} else if all_same {
				continue
			}
			if !all_same && s_n > 0 && t == s_parts[s_n - 1] {
				continue
			}
			s_parts[s_n] = t
			s_n++
		}
	}
	return if first_ty == mem.nil_type_id {
		c.store.never_type
	} else if all_same {
		first_ty
	} else {
		c.get_union_type(ptr_view(unsafe { &s_parts[0] }, s_n))
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_flow_label_many(flow_id mem.FlowId, ant_len int, mut state FlowAnalysisState) mem.TypeId {
	fn_d := unsafe { &c.bf.flows.nodes[flow_id] }
	list_start := int(fn_d.list_start)
	list_ptr := unsafe { &mem.FlowId(c.bf.flows.list_buf.data) }
	if ant_len <= 0 {
		return state.declared_type
	}
	if ant_len == 1 {
		return c.get_type_at_flow_node(unsafe { list_ptr[list_start] }, mut state)
	}
	if !state.can_node_bloom && ant_len >= 4 {
		c.flow_skip_steps += ant_len
	}
	if ant_len > 64 {
		return c.resolve_flow_label_huge(list_ptr, list_start, ant_len, mut state)
	}
	if ant_len > 8 {
		return c.resolve_flow_label_mid(list_ptr, list_start, ant_len, mut state)
	}
	mut start_i := 0
	mut t0_saved := mem.nil_type_id
	if c.is_short_flow_decl(mut state) {
		ant0 := unsafe { list_ptr[list_start] }
		if state.can_node_bloom && state.can_bloom_skip && int(ant0) < c.flow_skip.len {
			e0 := unsafe { &c.flow_skip[ant0] }
			if e0.reach_opaque == 0 && (e0.reach_bloom & state.bloom_bit) == 0 {
				return state.declared_type
			}
		}
		t0 := c.get_type_at_flow_node(ant0, mut state)
		if t0 == state.declared_type {
			return t0
		}
		t0_saved = t0
		start_i = 1
	}
	return c.resolve_flow_label_small_tail(list_ptr, list_start, ant_len, start_i, t0_saved,
		mut state)
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_flow_label_small_tail(list_ptr &mem.FlowId, list_start int, ant_len int, start_i int, t0_saved mem.TypeId, mut state FlowAnalysisState) mem.TypeId {
	can_node_bloom := state.can_node_bloom
	can_bloom_skip := state.can_bloom_skip
	skip_len := c.flow_skip.len
	bbit := state.bloom_bit
	skip_ptr := unsafe { &FlowSkipEntry(c.flow_skip.data) }
	flow_nodes := unsafe { &binder.FlowNode(c.bf.flows.nodes.data) }
	flow_len := c.bf.flows.nodes.len
	mut s_parts := [8]mem.TypeId{}
	mut s_n := 0
	mut all_same := true
	mut first_ty := mem.nil_type_id
	if start_i > 0 && (c.store.flags(t0_saved) & tf_never) == 0 {
		first_ty = t0_saved
		s_parts[0] = t0_saved
		s_n = 1
	}
	mut prev_ant := mem.nil_flow_id
	mut prev_ty := mem.nil_type_id
	for i := start_i; i < ant_len; i++ {
		mut ant := unsafe { list_ptr[list_start + i] }
		mut t := mem.nil_type_id
		if can_node_bloom {
			ant, t = c.skip_flow_antecedent(ant, true, can_bloom_skip, bbit, skip_ptr, skip_len,
				flow_nodes, flow_len, mut state)
		} else if ant != mem.nil_flow_id && int(ant) < flow_len {
			ad := unsafe { &flow_nodes[ant] }
			if (ad.flags & binder.flow_start) != 0
				&& (ad.node == mem.nil_node_id || state.is_prop_chain
					|| state.target_sym == nil_global_symbol_id) {
				t = state.initial_type
			}
		}
		if t == mem.nil_type_id {
			if ant != mem.nil_flow_id && ant == prev_ant {
				t = prev_ty
			} else {
				t = c.get_type_at_flow_node(ant, mut state)
				prev_ant = ant
				prev_ty = t
			}
		}
		if t == state.declared_type && c.is_short_flow_decl(mut state) {
			return t
		}
		if (c.store.flags(t) & tf_never) == 0 {
			if first_ty == mem.nil_type_id {
				first_ty = t
			} else if t != first_ty {
				all_same = false
			} else if all_same {
				continue
			}
			if !all_same && s_n > 0 && t == s_parts[s_n - 1] {
				continue
			}
			s_parts[s_n] = t
			s_n++
		}
	}
	return if first_ty == mem.nil_type_id {
		c.store.never_type
	} else if all_same {
		first_ty
	} else {
		c.get_union_type(ptr_view(unsafe { &s_parts[0] }, s_n))
	}
}

@[noinline]
fn (mut c Checker) flow_join_pair(t0 mem.TypeId, t1 mem.TypeId) mem.TypeId {
	n0 := (c.store.flags(t0) & tf_never) != 0
	n1 := (c.store.flags(t1) & tf_never) != 0
	if n0 && n1 {
		return c.store.never_type
	}
	if n0 {
		return t1
	}
	if n1 || t0 == t1 {
		return t0
	}
	pair := [t0, t1]!
	return c.get_union_type(ptr_view(unsafe { &pair[0] }, 2))
}

@[direct_array_access; noinline]
fn (mut c Checker) get_type_at_flow_node_worker(flow_id mem.FlowId, flags binder.FlowFlags, mut state FlowAnalysisState) mem.TypeId {
	fn_data := unsafe { &c.bf.flows.nodes[flow_id] }
	if (flags & binder.flow_assignment) != 0 {
		return c.narrow_type_by_assignment(fn_data.antecedent, fn_data.node, mut state)
	}
	if (flags & binder.flow_call) != 0 {
		ant_ty := c.get_type_at_flow_node(fn_data.antecedent, mut state)
		if (c.store.flags(ant_ty) & tf_never) != 0 {
			return c.store.never_type
		}
		return c.narrow_type_by_call_at_flow(ant_ty, flow_id, fn_data.node, mut state)
	}
	if (flags & binder.flow_condition) != 0 {
		ant_ty := c.get_type_at_flow_node(fn_data.antecedent, mut state)
		if (c.store.flags(ant_ty) & tf_never) != 0 {
			return c.store.never_type
		}
		nt := if (flags & binder.flow_non_nullish) != 0 {
			c.narrow_type_by_non_nullish(ant_ty, fn_data.node, mut state)
		} else {
			c.narrow_type_by_condition(ant_ty, fn_data.node,
				(flags & binder.flow_true_condition) != 0, mut state)
		}
		if (c.store.flags(nt) & tf_never) != 0 {
			state.narrowed_to_never = true
		}
		return nt
	}
	if (flags & binder.flow_switch_clause) != 0 {
		ant_ty := c.get_type_at_flow_node(fn_data.antecedent, mut state)
		nt := c.narrow_type_by_switch_clause(ant_ty, fn_data.switch_statement,
			int(fn_data.clause_start), int(fn_data.clause_end), mut state)
		if (c.store.flags(nt) & tf_never) != 0 {
			state.narrowed_to_never = true
		}
		return nt
	}
	if (flags & binder.flow_array_mutation) != 0 {
		return c.get_type_at_flow_node(fn_data.antecedent, mut state)
	}
	if (flags & binder.flow_reduce_label) != 0 {
		red_len := int(fn_data.list_len)
		if red_len == 0 {
			return c.store.never_type
		}
		ls := int(fn_data.list_start)
		lp := unsafe { &mem.FlowId(c.bf.flows.list_buf.data) }
		if red_len == 1 {
			return c.get_type_at_flow_node(unsafe { lp[ls] }, mut state)
		}
		if red_len == 2 {
			t0 := c.get_type_at_flow_node(unsafe { lp[ls] }, mut state)
			if t0 == state.declared_type && c.is_short_flow_decl(mut state) {
				return t0
			}
			t1 := c.get_type_at_flow_node(unsafe { lp[ls + 1] }, mut state)
			return c.flow_join_pair(t0, t1)
		}
		return c.resolve_flow_reduce_label_many(flow_id, red_len, mut state)
	}
	if (flags & binder.flow_label) != 0 {
		ant_len := int(fn_data.list_len)
		if ant_len == 0 {
			return state.declared_type
		}
		ls := int(fn_data.list_start)
		lp := unsafe { &mem.FlowId(c.bf.flows.list_buf.data) }
		if ant_len == 1 {
			return c.get_type_at_flow_node(unsafe { lp[ls] }, mut state)
		}
		if ant_len == 2 {
			ant0 := unsafe { lp[ls] }
			if state.can_node_bloom && state.can_bloom_skip && int(ant0) < c.flow_skip.len {
				e0 := unsafe { &c.flow_skip[ant0] }
				if e0.reach_opaque == 0 && (e0.reach_bloom & state.bloom_bit) == 0
					&& c.is_short_flow_decl(mut state) {
					return state.declared_type
				}
			}
			t0 := c.get_type_at_flow_node(ant0, mut state)
			if t0 == state.declared_type && c.is_short_flow_decl(mut state) {
				return t0
			}
			t1 := c.get_type_at_flow_node(unsafe { lp[ls + 1] }, mut state)
			return c.flow_join_pair(t0, t1)
		}
		return c.resolve_flow_label_many(flow_id, ant_len, mut state)
	}
	return c.get_type_at_flow_node(fn_data.antecedent, mut state)
}

@[direct_array_access; noinline]
fn (mut c Checker) narrow_type_by_assignment(antecedent mem.FlowId, node mem.NodeId, mut state FlowAnalysisState) mem.TypeId {
	if node == mem.nil_node_id {
		return c.get_type_at_flow_node(antecedent, mut state)
	}
	k := c.sf.kind(node)
	if k == .binary_expression {
		left := c.sf.tree.get_node_field_row(node, &ast.slot_left)
		if !c.is_matching_reference(left, state) {
			return c.get_type_at_flow_node(antecedent, mut state)
		}
		akey := node_key(c.sf.file_id, node)
		if c.active_flow_assigns.contains(akey) {
			return c.get_type_at_flow_node(antecedent, mut state)
		}
		c.active_flow_assigns.set(akey, 1)
		mut out := mem.nil_type_id
		right := c.sf.tree.get_node_field_row(node, &ast.slot_right)
		op := c.sf.kind(c.sf.tree.get_node_field_row(node, &ast.slot_operator_token))
		if op == .equals_token {
			if !state.is_prop_chain && c.is_evolving_variable_ident(left) {
				if c.file_idx == c.checking_file_idx {
					fck := (u64(node) << 32) | u64(state.declared_type)
					if cached := c.flow_assign_cache.get(fck) {
						out = cached
					} else {
						rt := c.check_expression(right)
						out = rt
						c.flow_assign_cache.set(fck, out)
					}
				} else {
					out = c.check_expression(right)
				}
			} else if (c.store.flags(state.declared_type) & tf_union) == 0 {
				out = state.declared_type
			} else if c.file_idx == c.checking_file_idx {
				fck := (u64(node) << 32) | u64(state.declared_type)
				if cached := c.flow_assign_cache.get(fck) {
					out = cached
				} else {
					rt := c.check_expression_with_contextual_type(right, state.declared_type)
					out = c.get_narrowed_assignment_type(state.declared_type, rt)
					c.flow_assign_cache.set(fck, out)
				}
			} else {
				rhs_ty := c.check_expression_with_contextual_type(right, state.declared_type)
				out = c.get_narrowed_assignment_type(state.declared_type, rhs_ty)
			}
		} else if op == .question_question_equals_token || op == .bar_bar_equals_token {
			ant_ty := c.get_type_at_flow_node(antecedent, mut state)
			rhs_ty := c.check_expression(right)
			non_null := if op == .question_question_equals_token {
				c.get_non_nullable_type(ant_ty)
			} else {
				c.remove_falsy_types(ant_ty)
			}
			mut narrowed_rhs := rhs_ty
			if !state.is_prop_chain && (c.store.flags(state.declared_type) & (tf_any | tf_unknown)) == 0
				&& !c.is_evolving_variable_ident(state.target) {
				narrowed_rhs = if (c.store.flags(state.declared_type) & tf_union) != 0 {
					c.get_narrowed_assignment_type(state.declared_type, rhs_ty)
				} else {
					state.declared_type
				}
			}
			out = c.flow_union_pair(non_null, narrowed_rhs)
		}
		c.active_flow_assigns.delete(akey)
		if out != mem.nil_type_id {
			return out
		}
		return c.get_type_at_flow_node(antecedent, mut state)
	}
	if k == .identifier || k == .property_access_expression || k == .element_access_expression {
		if !c.is_matching_reference(node, state) {
			return c.get_type_at_flow_node(antecedent, mut state)
		}
		akey := node_key(c.sf.file_id, node)
		if c.active_flow_assigns.contains(akey) {
			return c.get_type_at_flow_node(antecedent, mut state)
		}
		c.active_flow_assigns.set(akey, 1)
		mut out := mem.nil_type_id
		parent := binder.walk_up_parenthesized_expressions(c.sf, c.sf.tree.parent(node))
		if parent != mem.nil_node_id && c.sf.kind(parent) == .variable_declaration {
			if c.sf.tree.name_of(parent) == node {
				init := c.sf.tree.initializer_of(parent)
				if init != mem.nil_node_id {
					if (c.store.flags(state.declared_type) & tf_union) == 0 {
						out = state.declared_type
					} else if c.file_idx == c.checking_file_idx {
						fck := (u64(parent) << 32) | u64(state.declared_type)
						if cached := c.flow_assign_cache.get(fck) {
							out = cached
						} else {
							rt := c.check_expression_with_contextual_type(init, state.declared_type)
							out = c.get_narrowed_assignment_type(state.declared_type, rt)
							c.flow_assign_cache.set(fck, out)
						}
					} else {
						rhs_ty := c.check_expression_with_contextual_type(init, state.declared_type)
						out = c.get_narrowed_assignment_type(state.declared_type, rhs_ty)
					}
				}
			}
		} else if parent != mem.nil_node_id && c.sf.kind(parent) == .binary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(parent, &ast.slot_operator_token))
			right := c.sf.tree.get_node_field_row(parent, &ast.slot_right)
			if op == .equals_token {
				if !state.is_prop_chain && c.is_evolving_variable_ident(node) {
					if c.file_idx == c.checking_file_idx {
						fck := (u64(parent) << 32) | u64(state.declared_type)
						if cached := c.flow_assign_cache.get(fck) {
							out = cached
						} else {
							rt := c.check_expression(right)
							out = rt
							c.flow_assign_cache.set(fck, out)
						}
					} else {
						out = c.check_expression(right)
					}
				} else if (c.store.flags(state.declared_type) & tf_union) == 0 {
					out = state.declared_type
				} else if c.file_idx == c.checking_file_idx {
					fck := (u64(parent) << 32) | u64(state.declared_type)
					if cached := c.flow_assign_cache.get(fck) {
						out = cached
					} else {
						rt := c.check_expression_with_contextual_type(right, state.declared_type)
						out = c.get_narrowed_assignment_type(state.declared_type, rt)
						c.flow_assign_cache.set(fck, out)
					}
				} else {
					rhs_ty := c.check_expression_with_contextual_type(right, state.declared_type)
					out = c.get_narrowed_assignment_type(state.declared_type, rhs_ty)
				}
			} else if op == .question_question_equals_token || op == .bar_bar_equals_token {
				ant_ty := c.get_type_at_flow_node(antecedent, mut state)
				rhs_ty := c.check_expression(right)
				non_null := if op == .question_question_equals_token {
					c.get_non_nullable_type(ant_ty)
				} else {
					c.remove_falsy_types(ant_ty)
				}
				mut narrowed_rhs := rhs_ty
				if !state.is_prop_chain
					&& (c.store.flags(state.declared_type) & (tf_any | tf_unknown)) == 0
					&& !c.is_evolving_variable_ident(node) {
					narrowed_rhs = if (c.store.flags(state.declared_type) & tf_union) != 0 {
						c.get_narrowed_assignment_type(state.declared_type, rhs_ty)
					} else {
						state.declared_type
					}
				}
				out = c.flow_union_pair(non_null, narrowed_rhs)
			}
		}
		c.active_flow_assigns.delete(akey)
		if out != mem.nil_type_id {
			return out
		}
		return c.get_type_at_flow_node(antecedent, mut state)
	}
	if k == .variable_declaration {
		name := c.sf.tree.name_of(node)
		init := c.sf.tree.initializer_of(node)
		if init != mem.nil_node_id && c.is_matching_reference(name, state) {
			akey := node_key(c.sf.file_id, node)
			if c.active_flow_assigns.contains(akey) {
				return c.get_type_at_flow_node(antecedent, mut state)
			}
			c.active_flow_assigns.set(akey, 1)
			mut out := mem.nil_type_id
			if (c.store.flags(state.declared_type) & tf_union) == 0 {
				out = state.declared_type
			} else if c.file_idx == c.checking_file_idx {
				fck := (u64(node) << 32) | u64(state.declared_type)
				if cached := c.flow_assign_cache.get(fck) {
					out = cached
				} else {
					rt := c.check_expression_with_contextual_type(init, state.declared_type)
					out = c.get_narrowed_assignment_type(state.declared_type, rt)
					c.flow_assign_cache.set(fck, out)
				}
			} else {
				rhs_ty := c.check_expression_with_contextual_type(init, state.declared_type)
				out = c.get_narrowed_assignment_type(state.declared_type, rhs_ty)
			}
			c.active_flow_assigns.delete(akey)
			if out != mem.nil_type_id {
				return out
			}
		}
	}
	return c.get_type_at_flow_node(antecedent, mut state)
}

@[inline]
fn (c &Checker) types_definitely_disjoint_for_narrow(af TypeFlags, bf TypeFlags, a mem.TypeId, b mem.TypeId) bool {
	if (af & tf_unit) != 0 && (bf & tf_unit) != 0 && a != b {
		return true
	}
	if ((af & tf_intersection) != 0) || ((bf & tf_intersection) != 0)
		|| ((af & tf_type_parameter) != 0) || ((bf & tf_type_parameter) != 0) {
		return false
	}
	if (af & (tf_null | tf_undefined | tf_void)) != 0
		&& (bf & (tf_null | tf_undefined | tf_void | tf_any | tf_unknown)) == 0 {
		return true
	}
	if (bf & (tf_null | tf_undefined | tf_void)) != 0
		&& (af & (tf_null | tf_undefined | tf_void | tf_any | tf_unknown)) == 0 {
		return true
	}
	if (af & tf_string_like) != 0
		&& (bf & (tf_number_like | tf_boolean_like | tf_big_int_like | tf_es_symbol_like)) != 0 {
		return true
	}
	if (af & tf_number_like) != 0
		&& (bf & (tf_string_like | tf_boolean_like | tf_big_int_like | tf_es_symbol_like)) != 0 {
		return true
	}
	if (af & tf_boolean_like) != 0
		&& (bf & (tf_string_like | tf_number_like | tf_big_int_like | tf_es_symbol_like)) != 0 {
		return true
	}
	if (af & tf_big_int_like) != 0
		&& (bf & (tf_string_like | tf_number_like | tf_boolean_like | tf_es_symbol_like)) != 0 {
		return true
	}
	if (af & tf_es_symbol_like) != 0
		&& (bf & (tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like)) != 0 {
		return true
	}
	return false
}

@[inline]
fn (mut c Checker) flow_union_pair(a mem.TypeId, b mem.TypeId) mem.TypeId {
	mut pair := [2]mem.TypeId{}
	pair[0] = a
	pair[1] = b
	return c.get_union_type(ptr_view(unsafe { &pair[0] }, 2))
}

@[inline]
fn (mut c Checker) flow_inter_pair(a mem.TypeId, b mem.TypeId) mem.TypeId {
	mut pair := [2]mem.TypeId{}
	pair[0] = a
	pair[1] = b
	return c.get_intersection_type(ptr_view(unsafe { &pair[0] }, 2))
}

fn (mut c Checker) get_narrowed_assignment_type(declared_type mem.TypeId, assigned_type mem.TypeId) mem.TypeId {
	if declared_type == assigned_type {
		return declared_type
	}
	df := c.store.flags(declared_type)
	if (df & (tf_any | tf_unknown)) != 0 {
		return declared_type
	}
	af := c.store.flags(assigned_type)
	if (af & tf_any) != 0 {
		return declared_type
	}
	if (df & tf_union) != 0 {
		dt := c.store.get(declared_type)
		is_assigned_union := (af & tf_union) != 0
		ad := c.store.get(assigned_type)
		mut stack_buf := [16]mem.TypeId{}
		mut s_n := 0
		mut heap_buf := if dt.scalar1 > 16 {
			[]mem.TypeId{cap: int(dt.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. dt.scalar1 {
			m := c.store.type_list_at(dt.scalar0 + i)
			if !is_assigned_union && m == assigned_type {
				if dt.scalar1 <= 16 {
					stack_buf[s_n] = m
					s_n++
				} else {
					heap_buf << m
				}
				continue
			}
			mut matches := false
			if !is_assigned_union {
				if c.flow_types_definitely_disjoint(m, assigned_type) {
					continue
				}
				matches = c.is_type_assignable_to(assigned_type, m)
					|| c.is_type_assignable_to(m, assigned_type)
			} else {
				for ai in 0 .. ad.scalar1 {
					am := c.store.type_list_at(ad.scalar0 + ai)
					if am == m {
						matches = true
						break
					}
					if c.flow_types_definitely_disjoint(m, am) {
						continue
					}
					if c.is_type_assignable_to(am, m) || c.is_type_assignable_to(m, am) {
						matches = true
						break
					}
				}
			}
			if matches {
				if dt.scalar1 <= 16 {
					stack_buf[s_n] = m
					s_n++
				} else {
					heap_buf << m
				}
			}
		}
		if dt.scalar1 <= 16 {
			if s_n > 0 {
				return c.get_union_type(ptr_view(unsafe { &stack_buf[0] }, s_n))
			}
		} else {
			if heap_buf.len > 0 {
				res_na := c.get_union_type(heap_buf)
				unsafe {
					heap_buf.free()
				}
				return res_na
			}
			unsafe {
				heap_buf.free()
			}
		}
	}
	return declared_type
}

// classify_flow_call checks (is_never, has_asserts_predicate, was_resolved) in one signature pass.
fn (mut c Checker) classify_flow_call(call_node mem.NodeId) (bool, bool, bool) {
	if call_node == mem.nil_node_id || c.sf.kind(call_node) != .call_expression {
		return false, false, false
	}
	ckey := node_key(c.sf.file_id, call_node)
	if sig := c.resolved_call_sigs.get(ckey) {
		rs := c.store.get_sig(sig)
		is_nev := (c.store.flags(c.get_sig_ret_type(sig)) & tf_never) != 0
		has_pred := rs.has_type_predicate()
		return is_nev, has_pred, true
	}
	if c.active_flow_calls.contains(ckey) || c.active_call_exprs.contains(ckey) {
		return false, true, false
	}
	callee := c.sf.tree.expression_of(call_node)
	if callee == mem.nil_node_id {
		return false, false, false
	}
	ck := c.sf.kind(callee)
	if ck != .identifier && ck != .property_access_expression {
		return false, true, false
	}
	c.active_flow_calls.set(ckey, 1)
	mut is_never := false
	mut has_asserts := false
	callee_ty := c.check_expression(callee)
	sigs := c.get_call_signatures_of_type(callee_ty)
	mut resolved := false
	if sigs.len > 0 {
		args := c.sf.tree.list_slice(c.sf.tree.arguments_of(call_node))
		eff_cnt := c.count_expanded_args(args)
		mut all_never := true
		mut any_never := false
		mut any_compat := false
		for sid in sigs {
			sd := c.store.get_sig(sid)
			has_r := (sd.flags & sig_has_rest_parameter) != 0
			if eff_cnt >= int(c.get_sig_min_arg_count(sid))
				&& (has_r || eff_cnt <= int(sd.params_len)) {
				any_compat = true
				if (c.store.flags(c.get_sig_ret_type(sid)) & tf_never) != 0 {
					any_never = true
				} else {
					all_never = false
				}
				if sd.has_type_predicate() {
					sp := c.get_sig_predicate(sid)
					if sp.kind == .asserts_ident || sp.kind == .asserts_this {
						has_asserts = true
					}
				}
			}
		}
		if any_compat && all_never {
			is_never = true
			resolved = true
		} else if any_never {
			c.check_expression(call_node)
			if rsig := c.resolved_call_sigs.get(ckey) {
				is_never = (c.store.flags(c.get_sig_ret_type(rsig)) & tf_never) != 0
				has_asserts = c.store.get_sig(rsig).has_type_predicate()
				resolved = true
			}
		} else if any_compat {
			resolved = !has_asserts
		}
	}
	c.active_flow_calls.delete(ckey)
	return is_never, has_asserts, resolved
}

fn (mut c Checker) is_call_returning_never(call_node mem.NodeId) bool {
	is_nev, _, _ := c.classify_flow_call(call_node)
	return is_nev
}

fn (mut c Checker) narrow_type_by_call(ant_ty mem.TypeId, call_node mem.NodeId, mut state FlowAnalysisState) mem.TypeId {
	return c.narrow_type_by_call_at_flow(ant_ty, mem.nil_flow_id, call_node, mut state)
}

@[direct_array_access]
fn (mut c Checker) collect_call_bloom(callee mem.NodeId, args []mem.NodeId) (u64, bool) {
	mut bm := u64(0)
	if callee != mem.nil_node_id {
		ck := c.sf.kind(callee)
		if ck == .property_access_expression || ck == .element_access_expression {
			recv := c.sf.tree.expression_of(callee)
			if recv != mem.nil_node_id {
				rbm, rop := c.collect_condition_bloom(recv)
				if rop {
					return 0, true
				}
				bm |= rbm
			}
		}
	}
	for arg in args {
		a := flow_skip_parens(c.sf, arg)
		if a == mem.nil_node_id || is_non_narrowable_bloom_leaf(c.sf.kind(a)) {
			continue
		}
		abm, aop := c.collect_condition_bloom(a)
		if aop {
			return 0, true
		}
		bm |= abm
	}
	return bm, false
}

@[direct_array_access; noinline]
fn (mut c Checker) narrow_type_by_call_at_flow(ant_ty mem.TypeId, flow_id mem.FlowId, call_node mem.NodeId, mut state FlowAnalysisState) mem.TypeId {
	if call_node == mem.nil_node_id || c.sf.kind(call_node) != .call_expression {
		return ant_ty
	}
	has_skip := flow_id != mem.nil_flow_id && state.can_node_bloom
		&& c.flow_skip_file == c.file_idx && int(flow_id) < c.flow_skip.len
	cached_op := if has_skip { unsafe { c.flow_skip[flow_id].node_opaque } } else { u8(0) }
	if (cached_op & 4) != 0 {
		state.narrowed_to_never = true
		return c.store.never_type
	}
	callee := c.sf.tree.expression_of(call_node)
	args := c.sf.tree.list_slice(c.sf.tree.arguments_of(call_node))
	if (cached_op & 2) == 0 {
		is_nev, has_asserts, resolved := c.classify_flow_call(call_node)
		if is_nev {
			if has_skip {
				ck0 := node_key(c.sf.file_id, call_node)
				if !c.active_flow_calls.contains(ck0) && !c.active_call_exprs.contains(ck0) {
					mut e := unsafe { &c.flow_skip[flow_id] }
					e.node_opaque = (e.node_opaque & 0xf8) | 4
				}
			}
			state.narrowed_to_never = true
			return c.store.never_type
		}
		if resolved && !has_asserts {
			if has_skip {
				mut e := unsafe { &c.flow_skip[flow_id] }
				e.node_bloom = 0
				e.node_opaque = (e.node_opaque & 0xf8) | 2
			}
			return ant_ty
		}
		if has_skip {
			ck0 := node_key(c.sf.file_id, call_node)
			if !c.active_flow_calls.contains(ck0) && !c.active_call_exprs.contains(ck0) {
				cm, cop := c.collect_call_bloom(callee, args)
				mut e := unsafe { &c.flow_skip[flow_id] }
				if !cop {
					e.node_bloom = cm
					e.node_opaque = (e.node_opaque & 0xf8) | 2
				} else {
					e.node_opaque = (e.node_opaque & 0xf8) | 3
				}
			}
		}
	}
	mut candidate_match := false
	for arg in args {
		if c.is_condition_candidate_for_state(arg, state, 0) {
			candidate_match = true
			break
		}
	}
	if !candidate_match && (c.sf.kind(callee) == .property_access_expression
		|| c.sf.kind(callee) == .element_access_expression) {
		recv := c.sf.tree.expression_of(callee)
		if c.is_matching_reference(recv, state) {
			candidate_match = true
		}
	}
	if !candidate_match {
		return ant_ty
	}
	ckey := node_key(c.sf.file_id, call_node)
	if c.active_flow_calls.contains(ckey) {
		return ant_ty
	}
	c.active_flow_calls.set(ckey, 1)
	mut out := ant_ty
	mut call_sig := c.resolved_call_sigs.get_or_default(ckey, mem.nil_signature_id)
	if call_sig == mem.nil_signature_id || !c.store.get_sig(call_sig).has_type_predicate() {
		callee_ty := c.check_expression(callee)
		sigs := c.get_call_signatures_of_type(callee_ty)
		mut pred_sigs := 0
		mut first_pred_sig := mem.nil_signature_id
		for sid in sigs {
			s := c.store.get_sig(sid)
			has_rest_s := (s.flags & sig_has_rest_parameter) != 0
			if !has_rest_s && args.len > int(s.params_len) {
				continue
			}
			if s.has_type_predicate() {
				spred := c.get_sig_predicate(sid)
				if spred.kind == .asserts_ident || spred.kind == .asserts_this {
					pred_sigs++
					if first_pred_sig == mem.nil_signature_id {
						first_pred_sig = sid
					}
				}
			}
		}
		if pred_sigs == 0 && has_skip && !c.active_call_exprs.contains(ckey) {
			mut e := unsafe { &c.flow_skip[flow_id] }
			e.node_bloom = 0
			e.node_opaque = (e.node_opaque & 0xf8) | 2
		}
		if pred_sigs > 0 {
			if pred_sigs == 1 && first_pred_sig != mem.nil_signature_id {
				ps_pred := c.get_sig_predicate(first_pred_sig)
				if ps_pred.target_type == mem.nil_type_id
					|| !c.type_contains_type_parameter(ps_pred.target_type) {
					call_sig = first_pred_sig
				}
			}
			if (call_sig == mem.nil_signature_id
				|| !c.store.get_sig(call_sig).has_type_predicate())
				&& !c.active_call_exprs.contains(ckey) {
				c.check_expression(call_node)
				call_sig = c.resolved_call_sigs.get_or_default(ckey, mem.nil_signature_id)
			}
			if call_sig == mem.nil_signature_id || !c.store.get_sig(call_sig).has_type_predicate() {
				call_sig = first_pred_sig
			}
		}
	}
	if call_sig != mem.nil_signature_id {
		sig := c.store.get_sig(call_sig)
		if sig.has_type_predicate() {
			pred := c.get_sig_predicate(call_sig)
			if pred.kind == .asserts_ident && int(pred.param_index) >= 0
				&& int(pred.param_index) < args.len {
				arg_expr := args[pred.param_index]
				if c.is_matching_reference(arg_expr, state) {
					if pred.target_type != mem.nil_type_id {
						out = c.narrow_type_by_assignability(ant_ty, pred.target_type, true)
					} else {
						// `asserts x` without `is T` narrows to truthy
						out = c.remove_falsy_types(ant_ty)
					}
				} else if pred.target_type == mem.nil_type_id {
					out = c.narrow_type_by_condition(ant_ty, arg_expr, true, mut state)
				}
			} else if pred.kind == .asserts_this
				&& (c.sf.kind(callee) == .property_access_expression
					|| c.sf.kind(callee) == .element_access_expression) {
				recv := c.sf.tree.expression_of(callee)
				if c.is_matching_reference(recv, state) {
					if pred.target_type != mem.nil_type_id {
						out = c.narrow_type_by_assignability(ant_ty, pred.target_type, true)
					} else {
						out = c.remove_falsy_types(ant_ty)
					}
				}
			}
		}
	}
	c.active_flow_calls.delete(ckey)
	if out != ant_ty && (c.store.flags(out) & tf_never) != 0 {
		state.narrowed_to_never = true
	}
	return out
}

@[noinline]
fn (mut c Checker) narrow_type_by_instanceof_bin(ty mem.TypeId, expr mem.NodeId, assume_true bool, state &FlowAnalysisState) mem.TypeId {
	left := flow_reference_candidate(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_left))
	if c.is_matching_reference(left, state) {
		right := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_right))
		return c.narrow_type_by_instanceof(ty, right, assume_true)
	}
	if assume_true && c.optional_chain_base_matches(left, state) {
		return c.get_non_nullable_type(ty)
	}
	return ty
}

@[noinline]
fn (mut c Checker) narrow_type_by_in_bin(ty mem.TypeId, expr mem.NodeId, assume_true bool, state &FlowAnalysisState) mem.TypeId {
	right := flow_reference_candidate(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_right))
	if c.is_matching_reference(right, state) {
		left := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_left))
		return c.narrow_type_by_in_operator(ty, left, assume_true)
	}
	if assume_true && c.optional_chain_base_matches(right, state) {
		return c.get_non_nullable_type(ty)
	}
	return ty
}

@[noinline]
fn (mut c Checker) narrow_type_by_prop_truthiness(ty mem.TypeId, expr mem.NodeId, assume_true bool, state &FlowAnalysisState) mem.TypeId {
	recv := c.sf.tree.expression_of(expr)
	if c.is_matching_reference(recv, state) {
		prop_atom := c.node_prop_atom(c.sf.tree.name_of(expr))
		base_ty := if assume_true
			&& c.sf.tree.get_node_field_row(expr, &ast.slot_question_dot_token) != mem.nil_node_id {
			c.get_non_nullable_type(ty)
		} else {
			ty
		}
		return c.narrow_type_by_discriminant_truthiness_atom(base_ty, prop_atom, assume_true)
	}
	if assume_true && c.optional_chain_base_matches(expr, state) {
		return c.get_non_nullable_type(ty)
	}
	return ty
}

@[noinline]
fn (mut c Checker) narrow_to_nullish_types(ty mem.TypeId) mem.TypeId {
	if ty == mem.nil_type_id {
		return ty
	}
	f := c.store.flags(ty)
	if (f & tf_any) != 0 || (f & tf_never) != 0 || (f & (tf_null | tf_undefined)) != 0 {
		return ty
	}
	if (f & tf_unknown) != 0 {
		return c.get_union_type_2(c.store.null_type, c.store.undefined_type)
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if d.scalar1 > 16 {
			[]mem.TypeId{cap: int(d.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. d.scalar1 {
			m := c.narrow_to_nullish_types(c.store.type_list_at(d.scalar0 + i))
			if (c.store.flags(m) & tf_never) == 0 {
				if d.scalar1 <= 16 {
					s_kept[kn] = m
					kn++
				} else {
					h_kept << m
				}
			}
		}
		if d.scalar1 <= 16 {
			if kn == 0 {
				return c.store.never_type
			}
			return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
		}
		if h_kept.len == 0 {
			unsafe {
				h_kept.free()
			}
			return c.store.never_type
		}
		res := c.get_union_type(h_kept)
		unsafe {
			h_kept.free()
		}
		return res
	}
	if (f & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			return c.narrow_to_nullish_types(con)
		}
		return c.get_union_type_2(c.store.null_type, c.store.undefined_type)
	}
	return c.store.never_type
}

@[noinline]
fn (mut c Checker) narrow_type_by_discriminant_optionality_atom(ty_in mem.TypeId, atom mem.AtomId, assume_present bool) mem.TypeId {
	if (c.store.flags(ty_in) & tf_union) == 0 {
		if prop := c.get_property_of_type(ty_in, atom) {
			pt := if prop.is_optional() {
				c.get_optional_type(prop.prop_type, true)
			} else {
				prop.prop_type
			}
			np := if assume_present {
				c.get_non_nullable_type(pt)
			} else {
				c.narrow_to_nullish_types(pt)
			}
			if (c.store.flags(np) & tf_never) != 0 {
				return c.store.never_type
			}
		}
		return ty_in
	}
	d := c.store.get(ty_in)
	mut s_kept := [16]mem.TypeId{}
	mut kn := 0
	mut h_kept := if d.scalar1 > 16 {
		[]mem.TypeId{cap: int(d.scalar1)}
	} else {
		empty_view[mem.TypeId]()
	}
	for i in 0 .. d.scalar1 {
		m := c.store.type_list_at(d.scalar0 + i)
		mut keep := false
		if prop := c.get_property_of_type(m, atom) {
			pt := if prop.is_optional() {
				c.get_optional_type(prop.prop_type, true)
			} else {
				prop.prop_type
			}
			np := if assume_present {
				c.get_non_nullable_type(pt)
			} else {
				c.narrow_to_nullish_types(pt)
			}
			if (c.store.flags(np) & tf_never) == 0 {
				keep = true
			}
		} else if !assume_present {
			keep = true
		}
		if keep {
			if d.scalar1 <= 16 {
				s_kept[kn] = m
				kn++
			} else {
				h_kept << m
			}
		}
	}
	if d.scalar1 <= 16 {
		if kn == 0 {
			return c.store.never_type
		}
		return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
	}
	if h_kept.len == 0 {
		unsafe {
			h_kept.free()
		}
		return c.store.never_type
	}
	res := c.get_union_type(h_kept)
	unsafe {
		h_kept.free()
	}
	return res
}

@[noinline]
fn (mut c Checker) narrow_type_by_optionality_at_node(ty mem.TypeId, expr mem.NodeId, assume_present bool, state &FlowAnalysisState) mem.TypeId {
	if expr == mem.nil_node_id {
		return ty
	}
	if c.is_matching_reference(expr, state) {
		return if assume_present {
			c.get_non_nullable_type(ty)
		} else {
			c.narrow_to_nullish_types(ty)
		}
	}
	if c.sf.kind(expr) == .property_access_expression {
		recv := c.sf.tree.expression_of(expr)
		if c.is_matching_reference(recv, state) {
			prop_atom := c.node_prop_atom(c.sf.tree.name_of(expr))
			base_ty := if assume_present
				&& c.sf.tree.get_node_field_row(expr, &ast.slot_question_dot_token) != mem.nil_node_id {
				c.get_non_nullable_type(ty)
			} else {
				ty
			}
			return c.narrow_type_by_discriminant_optionality_atom(base_ty, prop_atom,
				assume_present)
		}
	}
	return ty
}

@[noinline]
fn (mut c Checker) narrow_type_by_truthiness_at_node(ty mem.TypeId, expr_in mem.NodeId, assume_true bool, mut state FlowAnalysisState) mem.TypeId {
	expr := flow_reference_candidate(c.sf, expr_in)
	if expr == mem.nil_node_id {
		return ty
	}
	if c.is_matching_reference(expr, state) {
		return if assume_true { c.remove_falsy_types(ty) } else { c.narrow_to_falsy_types(ty) }
	}
	k := c.sf.kind(expr)
	if k == .property_access_expression {
		return c.narrow_type_by_prop_truthiness(ty, expr, assume_true, state)
	}
	if k == .identifier && state.is_destructured {
		if sib_ty := c.narrow_destructured_sibling_by_truthiness(ty, expr, assume_true,
			state) {
			return sib_ty
		}
	}
	return ty
}

@[direct_array_access; noinline]
fn (mut c Checker) narrow_type_by_condition(ty mem.TypeId, expr_in mem.NodeId, assume_true bool, mut state FlowAnalysisState) mem.TypeId {
	expr := flow_skip_parens(c.sf, expr_in)
	if expr == mem.nil_node_id {
		return ty
	}
	parent_n := binder.walk_up_parenthesized_expressions(c.sf, c.sf.tree.parent(expr))
	if parent_n != mem.nil_node_id && c.sf.kind(parent_n) == .binary_expression {
		pop := c.sf.kind(c.sf.tree.get_node_field_row(parent_n, &ast.slot_operator_token))
		if (pop == .question_question_token || pop == .question_question_equals_token)
			&& flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(parent_n, &ast.slot_left)) == expr {
			return c.narrow_type_by_optionality_at_node(ty, expr, assume_true, state)
		}
	}
	k := c.sf.kind(expr)
	match k {
		.prefix_unary_expression {
			op := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(expr, &ast.slot_operator))) }
			if op == .exclamation_token {
				operand := c.sf.tree.get_node_field_row(expr, &ast.slot_operand)
				return c.narrow_type_by_condition(ty, operand, !assume_true, mut state)
			}
		}
		.binary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(expr, &ast.slot_operator_token))
			if op == .equals_token || op == .bar_bar_equals_token
				|| op == .ampersand_ampersand_equals_token
				|| op == .question_question_equals_token {
				left := c.sf.tree.get_node_field_row(expr, &ast.slot_left)
				right := c.sf.tree.get_node_field_row(expr, &ast.slot_right)
				t1 := c.narrow_type_by_condition(ty, right, assume_true, mut state)
				return c.narrow_type_by_truthiness_at_node(t1, left, assume_true, mut state)
			}
			if op == .comma_token {
				right := c.sf.tree.get_node_field_row(expr, &ast.slot_right)
				return c.narrow_type_by_condition(ty, right, assume_true, mut state)
			}
			if op == .ampersand_ampersand_token {
				if !assume_true {
					return ty
				}
				left := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_left))
				t1 := c.narrow_type_by_condition(ty, left, true, mut state)
				if (c.store.flags(t1) & tf_never) != 0 {
					return t1
				}
				right := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_right))
				return c.narrow_type_by_condition(t1, right, true, mut state)
			}
			if op == .bar_bar_token {
				if assume_true {
					return ty
				}
				left := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_left))
				t1 := c.narrow_type_by_condition(ty, left, false, mut state)
				if (c.store.flags(t1) & tf_never) != 0 {
					return t1
				}
				right := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_right))
				return c.narrow_type_by_condition(t1, right, false, mut state)
			}
			if op == .equals_equals_equals_token || op == .exclamation_equals_equals_token
				|| op == .equals_equals_token || op == .exclamation_equals_token {
				left := flow_reference_candidate(c.sf, c.sf.tree.get_node_field_row(expr,
					&ast.slot_left))
				right := flow_reference_candidate(c.sf, c.sf.tree.get_node_field_row(expr,
					&ast.slot_right))
				eq := (op == .equals_equals_equals_token || op == .equals_equals_token)
				eff_true := if eq { assume_true } else { !assume_true }
				strict_eq := (op == .equals_equals_equals_token
					|| op == .exclamation_equals_equals_token)
				res_eq := c.narrow_type_by_equality(ty, left, right, eff_true, strict_eq,
					state)
				if res_eq != ty {
					return res_eq
				}
				rk := c.sf.kind(right)
				if (rk == .true_keyword || rk == .false_keyword)
					&& !c.is_matching_reference(left, state)
					&& c.sf.kind(left) !in [.property_access_expression, .element_access_expression,
						.type_of_expression] {
					next_assume := if rk == .true_keyword { eff_true } else { !eff_true }
					return c.narrow_type_by_condition(ty, left, next_assume, mut state)
				}
				lk := c.sf.kind(left)
				if (lk == .true_keyword || lk == .false_keyword)
					&& !c.is_matching_reference(right, state)
					&& c.sf.kind(right) !in [.property_access_expression, .element_access_expression,
						.type_of_expression] {
					next_assume := if lk == .true_keyword { eff_true } else { !eff_true }
					return c.narrow_type_by_condition(ty, right, next_assume, mut state)
				}
				return ty
			}
			if op == .instance_of_keyword {
				return c.narrow_type_by_instanceof_bin(ty, expr, assume_true, state)
			}
			if op == .in_keyword {
				return c.narrow_type_by_in_bin(ty, expr, assume_true, state)
			}
			return ty
		}
		.call_expression {
			// Array.isArray(x) or user type predicate `isFoo(x)`
			n_res := c.narrow_type_by_type_guard_call(ty, expr, assume_true, state)
			if assume_true && n_res == ty && c.optional_chain_base_matches(expr, state) {
				return c.get_non_nullable_type(ty)
			}
			return n_res
		}
		else {}
	}

	// Truthiness narrowing if condition is the reference itself
	if c.is_matching_reference(expr, state) {
		return if assume_true { c.remove_falsy_types(ty) } else { c.narrow_to_falsy_types(ty) }
	}

	// Discriminant property truthiness narrowing (`if (obj.prop)` narrows `obj` if `prop` exists on only some members)
	if k == .property_access_expression {
		return c.narrow_type_by_prop_truthiness(ty, expr, assume_true, state)
	}
	if assume_true
		&& (k == .element_access_expression || k == .call_expression)
		&& c.optional_chain_base_matches(expr, state) {
		return c.get_non_nullable_type(ty)
	}
	if k == .identifier {
		if init_expr := c.get_const_alias_condition_init(expr, state.target_sym) {
			c.narrow_alias_depth++
			res := c.narrow_type_by_condition(ty, init_expr, assume_true, mut state)
			c.narrow_alias_depth--
			return res
		}
		if state.is_destructured {
			if sib_ty := c.narrow_destructured_sibling_by_truthiness(ty, expr, assume_true,
				state) {
				return sib_ty
			}
		}
	}

	return ty
}

@[direct_array_access; noinline]
fn (mut c Checker) get_const_alias_condition_init(expr mem.NodeId, target_sym GlobalSymbolId) ?mem.NodeId {
	if c.narrow_alias_depth >= 3 || expr == mem.nil_node_id || c.sf.kind(expr) != .identifier {
		return none
	}
	if target_sym == nil_global_symbol_id {
		return none
	}
	if c.flow_skip_file == c.file_idx {
		if !c.has_flow_alias_bl {
			return none
		}
		a := c.sf.tree.identifier_atom(expr)
		if a != mem.empty_atom_id
			&& (c.flow_alias_bloom[(u32(a) >> 6) & 3] & (u64(1) << (u32(a) & 63))) == 0 {
			return none
		}
	} else if !isnil(c.bf) {
		if !c.bf.has_flow_alias_bloom {
			return none
		}
		a := c.sf.tree.identifier_atom(expr)
		if a != mem.empty_atom_id
			&& (c.bf.flow_alias_bloom[(u32(a) >> 6) & 3] & (u64(1) << (u32(a) & 63))) == 0 {
			return none
		}
	}
	slot := (u32(expr) * u32(2654435761)) & 255
	if !isnil(c.const_alias_cache) {
		ent := unsafe { &c.const_alias_cache[slot] }
		if ent.file_idx == c.file_idx && ent.expr == u32(expr) {
			if ent.init_node == 0 || ent.sym == u32(target_sym) {
				return none
			}
			c.ensure_reassigned_flow_syms()
			if c.reassigned_flow_syms.contains(u64(target_sym)) {
				return none
			}
			return mem.NodeId(ent.init_node)
		}
	}
	mut resolved_init := mem.nil_node_id
	mut resolved_sym := nil_global_symbol_id
	sym := c.get_flow_target_symbol(expr, .identifier)
	if sym != nil_global_symbol_id && c.env.symbol_decl_count(sym) == 1 {
		resolved_sym = sym
		if d0 := c.env.symbol_decl_first(sym) {
			if d0.file_id == c.sf.file_id {
				decl := d0.node
				if c.sf.kind(decl) == .variable_declaration
					&& (binder.get_combined_node_flags(c.sf, decl) & ast.nf_const) != 0 {
					vd := c.sf.tree.as_variable_decl(decl)
					if vd.type_node == mem.nil_node_id && vd.initializer != mem.nil_node_id {
						init_expr := flow_skip_parens(c.sf, vd.initializer)
						if is_narrowable_alias_init(c.sf, init_expr) {
							resolved_init = init_expr
						}
					}
				}
			}
		}
	}
	if isnil(c.const_alias_cache) {
		c.const_alias_cache = mem.alloc_noscan_array[ConstAliasCacheEntry](256)
		for ci in 0 .. 256 {
			unsafe {
				c.const_alias_cache[ci].file_idx = -1
			}
		}
	}
	unsafe {
		c.const_alias_cache[slot] = ConstAliasCacheEntry{
			file_idx:  c.file_idx
			expr:      u32(expr)
			init_node: u32(resolved_init)
			sym:       u32(resolved_sym)
		}
	}
	if resolved_init == mem.nil_node_id || resolved_sym == target_sym {
		return none
	}
	c.ensure_reassigned_flow_syms()
	if c.reassigned_flow_syms.contains(u64(target_sym)) {
		return none
	}
	return resolved_init
}

fn (mut c Checker) is_condition_candidate_for_state(expr mem.NodeId, state &FlowAnalysisState, depth int) bool {
	if expr == mem.nil_node_id || depth > 8 {
		return false
	}
	node := flow_skip_parens(c.sf, expr)
	if c.is_matching_reference(node, state) || c.optional_chain_base_matches(node, state) {
		return true
	}
	k := c.sf.kind(node)
	if k == .identifier {
		if state.is_destructured && c.are_destructured_siblings(node, state.target_sym) {
			return true
		}
		if init_expr := c.get_const_alias_condition_init(node, state.target_sym) {
			c.narrow_alias_depth++
			ok := c.is_condition_candidate_for_state(init_expr, state, depth + 1)
			c.narrow_alias_depth--
			return ok
		}
	}
	if k == .property_access_expression || k == .element_access_expression {
		return c.is_condition_candidate_for_state(c.sf.tree.expression_of(node), state,
			depth + 1)
	}
	if k == .prefix_unary_expression {
		return c.is_condition_candidate_for_state(c.sf.tree.get_node_field_row(node, &ast.slot_operand),
			state, depth + 1)
	}
	if k == .binary_expression {
		return c.is_condition_candidate_for_state(c.sf.tree.get_node_field_row(node, &ast.slot_left),
			state, depth + 1)
			|| c.is_condition_candidate_for_state(c.sf.tree.get_node_field_row(node,
				&ast.slot_right), state, depth + 1)
	}
	if k == .call_expression {
		for a in c.sf.tree.list_slice(c.sf.tree.arguments_of(node)) {
			if c.is_condition_candidate_for_state(a, state, depth + 1) {
				return true
			}
		}
	}
	return false
}

fn (c &Checker) optional_chain_base_matches(expr_in mem.NodeId, state &FlowAnalysisState) bool {
	mut cur := flow_skip_parens(c.sf, expr_in)
	mut saw_qdot := false
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .property_access_expression || k == .element_access_expression || k == .call_expression {
			if c.sf.tree.get_node_field_row(cur, &ast.slot_question_dot_token) != mem.nil_node_id {
				saw_qdot = true
			}
			recv := flow_skip_parens(c.sf, c.sf.tree.expression_of(cur))
			if saw_qdot && c.is_matching_reference(recv, state) {
				return true
			}
			cur = recv
			continue
		}
		break
	}
	return false
}

@[direct_array_access; noinline]
fn (mut c Checker) narrow_type_by_equality(ty mem.TypeId, left mem.NodeId, right mem.NodeId, assume_eq bool, strict_eq bool, state &FlowAnalysisState) mem.TypeId {
	// typeof x === 'string' (including optional chains `typeof a?.b === 'string'`)
	if c.sf.kind(left) == .type_of_expression {
		operand := flow_reference_candidate(c.sf, c.sf.tree.get_node_field_row(left,
			&ast.slot_expression))
		if c.is_matching_reference(operand, state) {
			rhs_ty := c.check_expression(right)
			if (c.store.flags(rhs_ty) & tf_string_literal) != 0 {
				return c.narrow_type_by_typeof(ty, c.atom_text(mem.AtomId(c.store.get(rhs_ty).scalar0)),
					assume_eq)
			}
		} else if c.optional_chain_base_matches(operand, state) {
			rhs_ty := c.check_expression(right)
			if (c.store.flags(rhs_ty) & tf_string_literal) != 0 {
				tag := c.atom_text(mem.AtomId(c.store.get(rhs_ty).scalar0))
				if (assume_eq && tag != 'undefined') || (!assume_eq && tag == 'undefined') {
					return c.get_non_nullable_type(ty)
				}
			}
		}
	}
	if c.sf.kind(right) == .type_of_expression {
		operand := flow_reference_candidate(c.sf, c.sf.tree.get_node_field_row(right,
			&ast.slot_expression))
		if c.is_matching_reference(operand, state) {
			lhs_ty := c.check_expression(left)
			if (c.store.flags(lhs_ty) & tf_string_literal) != 0 {
				return c.narrow_type_by_typeof(ty, c.atom_text(mem.AtomId(c.store.get(lhs_ty).scalar0)),
					assume_eq)
			}
		} else if c.optional_chain_base_matches(operand, state) {
			lhs_ty := c.check_expression(left)
			if (c.store.flags(lhs_ty) & tf_string_literal) != 0 {
				tag := c.atom_text(mem.AtomId(c.store.get(lhs_ty).scalar0))
				if (assume_eq && tag != 'undefined') || (!assume_eq && tag == 'undefined') {
					return c.get_non_nullable_type(ty)
				}
			}
		}
	}

	// Direct reference equality: x === val or val === x
	if c.is_matching_reference(left, state) {
		val_ty := c.check_expression(right)
		return c.narrow_type_by_value_equality(ty, val_ty, assume_eq, strict_eq)
	}
	if c.is_matching_reference(right, state) {
		val_ty := c.check_expression(left)
		return c.narrow_type_by_value_equality(ty, val_ty, assume_eq, strict_eq)
	}
	if c.is_matching_constructor_ref(left, state) {
		if assume_eq {
			return c.narrow_type_by_constructor(ty, right)
		}
		return ty
	}
	if c.is_matching_constructor_ref(right, state) {
		if assume_eq {
			return c.narrow_type_by_constructor(ty, left)
		}
		return ty
	}

	// Discriminated union: x.kind === 'a' (and optional chain x?.prop !== undefined)
	if c.sf.kind(left) == .property_access_expression {
		recv := c.sf.tree.expression_of(left)
		if c.is_matching_reference(recv, state) {
			prop_atom := c.node_prop_atom(c.sf.tree.name_of(left))
			val_ty := c.check_expression(right)
			mut base_ty := ty
			if c.sf.tree.get_node_field_row(left, &ast.slot_question_dot_token) != mem.nil_node_id {
				vf := c.store.flags(val_ty)
				if (!assume_eq && (vf & (tf_undefined | tf_null)) != 0)
					|| (assume_eq && (vf & (tf_undefined | tf_null)) == 0) {
					base_ty = c.get_non_nullable_type(base_ty)
				}
			}
			return c.narrow_type_by_discriminant_property_atom(base_ty, prop_atom, val_ty,
				assume_eq, strict_eq)
		}
	}
	if c.sf.kind(right) == .property_access_expression {
		recv := c.sf.tree.expression_of(right)
		if c.is_matching_reference(recv, state) {
			prop_atom := c.node_prop_atom(c.sf.tree.name_of(right))
			val_ty := c.check_expression(left)
			mut base_ty := ty
			if c.sf.tree.get_node_field_row(right, &ast.slot_question_dot_token) != mem.nil_node_id {
				vf := c.store.flags(val_ty)
				if (!assume_eq && (vf & (tf_undefined | tf_null)) != 0)
					|| (assume_eq && (vf & (tf_undefined | tf_null)) == 0) {
					base_ty = c.get_non_nullable_type(base_ty)
				}
			}
			return c.narrow_type_by_discriminant_property_atom(base_ty, prop_atom, val_ty,
				assume_eq, strict_eq)
		}
	}
	if assume_eq {
		if c.optional_chain_base_matches(left, state) && c.sf.kind(left) != .type_of_expression {
			rhs_ty := c.check_expression(right)
			if (c.store.flags(rhs_ty) & (tf_undefined | tf_null | tf_any | tf_unknown)) == 0 {
				return c.get_non_nullable_type(ty)
			}
		} else if c.optional_chain_base_matches(right, state)
			&& c.sf.kind(right) != .type_of_expression {
			lhs_ty := c.check_expression(left)
			if (c.store.flags(lhs_ty) & (tf_undefined | tf_null | tf_any | tf_unknown)) == 0 {
				return c.get_non_nullable_type(ty)
			}
		}
	}
	if disc_prop := c.get_destructured_discriminant_prop(left, state) {
		val_ty := c.check_expression(right)
		return c.narrow_type_by_discriminant_property(ty, disc_prop, val_ty, assume_eq,
			strict_eq)
	}
	if disc_prop := c.get_destructured_discriminant_prop(right, state) {
		val_ty := c.check_expression(left)
		return c.narrow_type_by_discriminant_property(ty, disc_prop, val_ty, assume_eq,
			strict_eq)
	}
	if state.is_destructured {
		if sib_ty := c.narrow_destructured_sibling_by_equality(ty, left, right, assume_eq,
			strict_eq, state) {
			return sib_ty
		}
		if sib_ty := c.narrow_destructured_sibling_by_equality(ty, right, left, assume_eq,
			strict_eq, state) {
			return sib_ty
		}
	}
	return ty
}

fn (mut c Checker) get_destructured_binding_pair(disc_expr mem.NodeId, target_sym GlobalSymbolId) ?(mem.NodeId, bool, string, int, string, int) {
	dnode := flow_skip_parens(c.sf, disc_expr)
	if c.sf.kind(dnode) != .identifier {
		return none
	}
	dsym_id := c.get_resolved_symbol(dnode)
	if dsym_id == nil_global_symbol_id || target_sym == nil_global_symbol_id || target_sym == dsym_id {
		return none
	}
	if c.env.symbol_decl_count(dsym_id) != 1 || c.env.symbol_decl_count(target_sym) != 1 {
		return none
	}
	ddecl := c.env.symbol_decl_first(dsym_id) or { return none }
	tdecl := c.env.symbol_decl_first(target_sym) or { return none }
	if ddecl.file_id != c.sf.file_id || tdecl.file_id != c.sf.file_id
		|| c.sf.kind(ddecl.node) != .binding_element || c.sf.kind(tdecl.node) != .binding_element {
		return none
	}
	if c.sf.tree.initializer_of(ddecl.node) != mem.nil_node_id
		|| c.sf.tree.get_node_field_row(ddecl.node, &ast.slot_dot_dot_dot_token) != mem.nil_node_id
		|| c.sf.tree.initializer_of(tdecl.node) != mem.nil_node_id
		|| c.sf.tree.get_node_field_row(tdecl.node, &ast.slot_dot_dot_dot_token) != mem.nil_node_id {
		return none
	}
	pat := c.sf.tree.parent(ddecl.node)
	if pat == mem.nil_node_id || c.sf.tree.parent(tdecl.node) != pat {
		return none
	}
	pk := c.sf.kind(pat)
	if pk != .object_binding_pattern && pk != .array_binding_pattern {
		return none
	}
	vdecl := c.sf.tree.parent(pat)
	if vdecl == mem.nil_node_id {
		return none
	}
	vk := c.sf.kind(vdecl)
	mut src_node := mem.nil_node_id
	if vk == .variable_declaration {
		dlist := c.sf.tree.parent(vdecl)
		if dlist == mem.nil_node_id || (c.sf.tree.flags(dlist) & ast.nf_const) == 0 {
			return none
		}
		if c.sf.tree.type_of(vdecl) != mem.nil_node_id {
			src_node = vdecl
		} else {
			init := c.sf.tree.initializer_of(vdecl)
			if init == mem.nil_node_id {
				return none
			}
			src_node = init
		}
	} else if vk == .parameter {
		c.ensure_reassigned_flow_syms()
		if c.reassigned_flow_syms.contains(u64(dsym_id))
			|| c.reassigned_flow_syms.contains(u64(target_sym)) {
			return none
		}
		src_node = vdecl
	} else {
		return none
	}
	if pk == .object_binding_pattern {
		dp_node := c.sf.tree.get_node_field_row(ddecl.node, &ast.slot_property_name)
		disc_prop := if dp_node != mem.nil_node_id {
			c.get_property_name_text(dp_node)
		} else {
			c.sf.tree.text_of(c.sf.tree.name_of(ddecl.node))
		}
		tp_node := c.sf.tree.get_node_field_row(tdecl.node, &ast.slot_property_name)
		target_prop := if tp_node != mem.nil_node_id {
			c.get_property_name_text(tp_node)
		} else {
			c.sf.tree.text_of(c.sf.tree.name_of(tdecl.node))
		}
		if disc_prop == '' || target_prop == '' {
			return none
		}
		return src_node, false, disc_prop, -1, target_prop, -1
	}
	elems := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(pat, &ast.slot_elements))
	mut d_idx := -1
	mut t_idx := -1
	for idx, el in elems {
		if el == ddecl.node {
			d_idx = idx
		} else if el == tdecl.node {
			t_idx = idx
		}
	}
	if d_idx < 0 || t_idx < 0 {
		return none
	}
	return src_node, true, '', d_idx, '', t_idx
}

@[noinline]
fn (mut c Checker) get_destructured_source_type(src_node mem.NodeId) mem.TypeId {
	sk := c.sf.kind(src_node)
	if sk == .variable_declaration {
		t_node := c.sf.tree.type_of(src_node)
		if t_node != mem.nil_node_id {
			return c.get_type_from_type_node(t_node)
		}
		init := c.sf.tree.initializer_of(src_node)
		if init != mem.nil_node_id {
			return c.check_expression(init)
		}
		return c.store.any_type
	}
	if sk != .parameter {
		return c.check_expression(src_node)
	}
	t_node := c.sf.tree.type_of(src_node)
	if t_node != mem.nil_node_id {
		mut p_ty := c.get_type_from_type_node(t_node)
		if c.strict_null_checks()
			&& c.sf.tree.get_node_field_row(src_node, &ast.slot_question_token) != mem.nil_node_id {
			p_ty = c.get_optional_type(p_ty, true)
		}
		return p_ty
	}
	fn_node := c.sf.tree.parent(src_node)
	if fn_node != mem.nil_node_id {
		ctx_fn := c.get_contextual_type_for_node(fn_node)
		if ctx_fn != mem.nil_type_id {
			params := c.sf.tree.list_slice(c.sf.tree.parameters_of(fn_node))
			for pi, pn in params {
				if pn == src_node {
					csigs := c.get_call_signatures_of_type(ctx_fn)
					if csigs.len > 0 {
						pt := c.get_contextual_param_type_at_sig(csigs[0], pi)
						if pt != mem.nil_type_id {
							return pt
						}
					}
					break
				}
			}
		}
	}
	init := c.sf.tree.initializer_of(src_node)
	if init != mem.nil_node_id {
		return c.check_expression(init)
	}
	return c.store.any_type
}

fn (mut c Checker) are_destructured_siblings(disc_expr mem.NodeId, target_sym GlobalSymbolId) bool {
	_, _, _, _, _, _ := c.get_destructured_binding_pair(disc_expr, target_sym) or { return false }
	return true
}

fn (mut c Checker) project_destructured_member(narrowed_init mem.TypeId, is_array bool, target_prop string, target_idx int, orig_ty mem.TypeId) ?mem.TypeId {
	mut projected := mem.nil_type_id
	if !is_array {
		atom := c.intern_atom(target_prop)
		if (c.store.flags(narrowed_init) & tf_union) != 0 {
			nd := c.store.get(narrowed_init)
			mut s_parts := [16]mem.TypeId{}
			mut sn := 0
			mut h_parts := if nd.scalar1 > 16 {
				[]mem.TypeId{cap: int(nd.scalar1)}
			} else {
				empty_view[mem.TypeId]()
			}
			for i in 0 .. nd.scalar1 {
				m := c.store.type_list_at(nd.scalar0 + i)
				mut pt := mem.nil_type_id
				if prop := c.get_property_of_type(m, atom) {
					pt = if prop.is_optional() && c.strict_null_checks() {
						c.get_optional_type(prop.prop_type, true)
					} else {
						prop.prop_type
					}
				} else if c.strict_null_checks() {
					pt = c.store.undefined_type
				}
				if pt != mem.nil_type_id {
					if nd.scalar1 <= 16 {
						s_parts[sn] = pt
						sn++
					} else {
						h_parts << pt
					}
				}
			}
			cnt := if nd.scalar1 <= 16 { sn } else { h_parts.len }
			if cnt == 0 {
				if nd.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return none
			}
			projected = if nd.scalar1 <= 16 {
				c.get_union_type(ptr_view(unsafe { &s_parts[0] }, sn))
			} else {
				res_p := c.get_union_type(h_parts)
				unsafe {
					h_parts.free()
				}
				res_p
			}
		} else if prop := c.get_property_of_type(narrowed_init, atom) {
			projected = if prop.is_optional() && c.strict_null_checks() {
				c.get_optional_type(prop.prop_type, true)
			} else {
				prop.prop_type
			}
		} else {
			return if c.strict_null_checks() { c.store.undefined_type } else { none }
		}
	} else {
		if (c.store.flags(narrowed_init) & tf_union) != 0 {
			nd := c.store.get(narrowed_init)
			mut s_parts := [16]mem.TypeId{}
			mut sn := 0
			mut h_parts := if nd.scalar1 > 16 {
				[]mem.TypeId{cap: int(nd.scalar1)}
			} else {
				empty_view[mem.TypeId]()
			}
			for i in 0 .. nd.scalar1 {
				m := c.store.type_list_at(nd.scalar0 + i)
				mut et := mem.nil_type_id
				if elem := c.get_tuple_or_array_elem_at(m, target_idx) {
					et = elem
				} else if c.strict_null_checks() {
					et = c.store.undefined_type
				}
				if et != mem.nil_type_id {
					if nd.scalar1 <= 16 {
						s_parts[sn] = et
						sn++
					} else {
						h_parts << et
					}
				}
			}
			cnt := if nd.scalar1 <= 16 { sn } else { h_parts.len }
			if cnt == 0 {
				if nd.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return none
			}
			projected = if nd.scalar1 <= 16 {
				c.get_union_type(ptr_view(unsafe { &s_parts[0] }, sn))
			} else {
				res_p := c.get_union_type(h_parts)
				unsafe {
					h_parts.free()
				}
				res_p
			}
		} else if elem := c.get_tuple_or_array_elem_at(narrowed_init, target_idx) {
			projected = elem
		} else {
			return none
		}
	}
	if projected == mem.nil_type_id {
		return none
	}
	mut strip_flags := tf_none
	if c.strict_null_checks() && (c.store.flags(orig_ty) & tf_undefined) == 0 {
		strip_flags |= tf_undefined
	}
	if c.strict_null_checks() && (c.store.flags(orig_ty) & tf_null) == 0 {
		strip_flags |= tf_null
	}
	if strip_flags != tf_none {
		if (c.store.flags(projected) & tf_union) != 0 {
			pd := c.store.get(projected)
			mut s_kept := [16]mem.TypeId{}
			mut kn := 0
			mut h_kept := if pd.scalar1 > 16 {
				[]mem.TypeId{cap: int(pd.scalar1)}
			} else {
				empty_view[mem.TypeId]()
			}
			for i in 0 .. pd.scalar1 {
				m := c.store.type_list_at(pd.scalar0 + i)
				if (c.store.flags(m) & strip_flags) == 0 {
					if pd.scalar1 <= 16 {
						s_kept[kn] = m
						kn++
					} else {
						h_kept << m
					}
				}
			}
			cnt := if pd.scalar1 <= 16 { kn } else { h_kept.len }
			if cnt == 0 {
				if pd.scalar1 > 16 {
					unsafe {
						h_kept.free()
					}
				}
				projected = c.store.never_type
			} else if pd.scalar1 <= 16 {
				projected = c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
			} else {
				projected = c.get_union_type(h_kept)
				unsafe {
					h_kept.free()
				}
			}
		} else if (c.store.flags(projected) & strip_flags) != 0 {
			projected = c.store.never_type
		}
	}
	return projected
}

fn (c &Checker) get_tuple_or_array_elem_at(ty mem.TypeId, idx int) ?mem.TypeId {
	if idx < 0 || ty == mem.nil_type_id {
		return none
	}
	d := c.store.get(ty)
	if d.kind == .tuple {
		elems := c.store.tuple_elem_slice(d.scalar0, d.scalar1)
		if idx < elems.len {
			el := elems[idx]
			return if el.is_optional && c.strict_null_checks() {
				c.get_optional_type(el.element_type, true)
			} else {
				el.element_type
			}
		}
		if elems.len > 0 && (elems[elems.len - 1].is_rest || elems[elems.len - 1].flags == elem_variadic) {
			return c.get_element_type_of_array_type(elems[elems.len - 1].element_type)
		}
		return none
	}
	if c.is_array_type(ty) {
		return c.get_element_type_of_array_type(ty)
	}
	return none
}

@[noinline]
fn (mut c Checker) narrow_destructured_sibling_by_truthiness(ty mem.TypeId, disc_expr mem.NodeId, assume_true bool, state &FlowAnalysisState) ?mem.TypeId {
	tsym_id := if state.target_sym != nil_global_symbol_id {
		state.target_sym
	} else {
		c.get_resolved_symbol(state.target)
	}
	init, is_array, disc_prop, disc_idx, target_prop, target_idx := c.get_destructured_binding_pair(disc_expr,
		tsym_id) or { return none }
	ckey := node_key(c.sf.file_id, init) ^ (u64(0x9e3779b9) << 32)
	if c.active_flow_calls.contains(ckey) {
		return none
	}
	c.active_flow_calls.set(ckey, 1)
	init_ty := c.resolve_flow_expandable_union(c.get_destructured_source_type(init))
	mut narrowed_init := init_ty
	if !is_array {
		narrowed_init = c.narrow_type_by_discriminant_truthiness(init_ty, disc_prop, assume_true)
	} else if (c.store.flags(init_ty) & tf_union) != 0 {
		id := c.store.get(init_ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if id.scalar1 > 16 {
			[]mem.TypeId{cap: int(id.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. id.scalar1 {
			m := c.store.type_list_at(id.scalar0 + i)
			mut keep_m := false
			if elem := c.get_tuple_or_array_elem_at(m, disc_idx) {
				if assume_true {
					if (c.store.flags(c.remove_falsy_types(elem)) & tf_never) == 0 {
						keep_m = true
					}
				} else if c.can_be_falsy(elem) {
					keep_m = true
				}
			} else if !assume_true {
				keep_m = true
			}
			if keep_m {
				if id.scalar1 <= 16 {
					s_kept[kn] = m
					kn++
				} else {
					h_kept << m
				}
			}
		}
		cnt := if id.scalar1 <= 16 { kn } else { h_kept.len }
		if cnt == 0 {
			if id.scalar1 > 16 {
				unsafe {
					h_kept.free()
				}
			}
			narrowed_init = c.store.never_type
		} else if id.scalar1 <= 16 {
			narrowed_init = c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
		} else {
			narrowed_init = c.get_union_type(h_kept)
			unsafe {
				h_kept.free()
			}
		}
	}
	if narrowed_init == init_ty {
		c.active_flow_calls.delete(ckey)
		return none
	}
	if (c.store.flags(narrowed_init) & tf_never) != 0 {
		c.active_flow_calls.delete(ckey)
		return c.store.never_type
	}
	proj := c.project_destructured_member(narrowed_init, is_array, target_prop, target_idx, ty)
	c.active_flow_calls.delete(ckey)
	return proj
}

fn (c &Checker) can_be_falsy(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_any | tf_unknown | tf_undefined | tf_null | tf_void | tf_never | tf_type_parameter | tf_indexed_access | tf_conditional)) != 0 {
		return true
	}
	if (f & tf_boolean_literal) != 0 {
		return c.store.get(ty).scalar0 == 0
	}
	if (f & tf_boolean) != 0 {
		return true
	}
	if (f & tf_string_literal) != 0 {
		return c.atom_text(mem.AtomId(c.store.get(ty).scalar0)) == ''
	}
	if (f & tf_number_literal) != 0 {
		return c.store.get(ty).f64_val() == 0
	}
	if (f & (tf_string | tf_number | tf_big_int)) != 0 {
		return true
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if c.can_be_falsy(c.store.type_list_at(d.scalar0 + i)) {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) narrow_destructured_sibling_by_equality(ty mem.TypeId, disc_expr mem.NodeId, val_expr mem.NodeId, assume_eq bool, strict_eq bool, state &FlowAnalysisState) ?mem.TypeId {
	tsym_id := if state.target_sym != nil_global_symbol_id {
		state.target_sym
	} else {
		c.get_resolved_symbol(state.target)
	}
	init, is_array, disc_prop, disc_idx, target_prop, target_idx := c.get_destructured_binding_pair(disc_expr,
		tsym_id) or { return none }
	ckey := node_key(c.sf.file_id, init) ^ (u64(0x9e3779b9) << 32)
	if c.active_flow_calls.contains(ckey) {
		return none
	}
	c.active_flow_calls.set(ckey, 1)
	init_ty := c.resolve_flow_expandable_union(c.get_destructured_source_type(init))
	val_ty := c.check_expression(val_expr)
	mut narrowed_init := init_ty
	if !is_array {
		narrowed_init = c.narrow_type_by_discriminant_property(init_ty, disc_prop, val_ty,
			assume_eq, strict_eq)
	} else if (c.store.flags(init_ty) & tf_union) != 0 {
		id := c.store.get(init_ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if id.scalar1 > 16 {
			[]mem.TypeId{cap: int(id.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. id.scalar1 {
			m := c.store.type_list_at(id.scalar0 + i)
			if elem := c.get_tuple_or_array_elem_at(m, disc_idx) {
				nv := c.narrow_type_by_value_equality(elem, val_ty, assume_eq, strict_eq)
				if (c.store.flags(nv) & tf_never) == 0 {
					if id.scalar1 <= 16 {
						s_kept[kn] = m
						kn++
					} else {
						h_kept << m
					}
				}
			}
		}
		cnt := if id.scalar1 <= 16 { kn } else { h_kept.len }
		if cnt == 0 {
			if id.scalar1 > 16 {
				unsafe {
					h_kept.free()
				}
			}
			narrowed_init = c.store.never_type
		} else if id.scalar1 <= 16 {
			narrowed_init = c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
		} else {
			narrowed_init = c.get_union_type(h_kept)
			unsafe {
				h_kept.free()
			}
		}
	}
	if narrowed_init == init_ty {
		c.active_flow_calls.delete(ckey)
		return none
	}
	if (c.store.flags(narrowed_init) & tf_never) != 0 {
		c.active_flow_calls.delete(ckey)
		return c.store.never_type
	}
	proj := c.project_destructured_member(narrowed_init, is_array, target_prop, target_idx, ty)
	c.active_flow_calls.delete(ckey)
	return proj
}

@[noinline]
fn (mut c Checker) get_destructured_discriminant_prop(ident mem.NodeId, state &FlowAnalysisState) ?string {
	node := flow_skip_parens(c.sf, ident)
	if c.sf.kind(node) != .identifier {
		return none
	}
	sym_id := c.get_resolved_symbol(node)
	if sym_id == nil_global_symbol_id || c.env.symbol_decl_count(sym_id) != 1 {
		return none
	}
	decl := c.env.symbol_decl_first(sym_id) or { return none }
	if decl.file_id != c.sf.file_id || c.sf.kind(decl.node) != .binding_element {
		return none
	}
	if c.sf.tree.initializer_of(decl.node) != mem.nil_node_id
		|| c.sf.tree.get_node_field_row(decl.node, &ast.slot_dot_dot_dot_token) != mem.nil_node_id {
		return none
	}
	pat := c.sf.tree.parent(decl.node)
	if pat == mem.nil_node_id || c.sf.kind(pat) != .object_binding_pattern {
		return none
	}
	vdecl := c.sf.tree.parent(pat)
	if vdecl == mem.nil_node_id || c.sf.kind(vdecl) != .variable_declaration {
		return none
	}
	dlist := c.sf.tree.parent(vdecl)
	if dlist == mem.nil_node_id || (c.sf.tree.flags(dlist) & ast.nf_const) == 0 {
		return none
	}
	init := c.sf.tree.initializer_of(vdecl)
	if init == mem.nil_node_id || !c.is_matching_reference(init, state) {
		return none
	}
	pnode := c.sf.tree.get_node_field_row(decl.node, &ast.slot_property_name)
	prop_name := if pnode != mem.nil_node_id {
		c.get_property_name_text(pnode)
	} else {
		c.sf.tree.text_of(c.sf.tree.name_of(decl.node))
	}
	return if prop_name != '' { prop_name } else { none }
}

@[noinline]
fn (mut c Checker) narrow_type_by_typeof(ty mem.TypeId, typeof_str string, assume_true bool) mem.TypeId {
	target_flags := match typeof_str {
		'string' { tf_string_like }
		'number' { tf_number_like }
		'boolean' { tf_boolean_like }
		'bigint' { tf_big_int_like }
		'symbol' { tf_es_symbol_like }
		'undefined' { tf_undefined | tf_void }
		'object' { tf_object | tf_null | tf_non_primitive }
		'function' { tf_object }
		else { tf_none }
	}
	if target_flags == tf_none {
		return ty
	}
	if (c.store.flags(ty) & tf_union) != 0 {
		td := c.store.get(ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			matches := c.matches_typeof_tag(m, typeof_str, target_flags)
			if (assume_true && matches != .false_) || (!assume_true && matches != .true_) {
				if td.scalar1 <= 16 {
					s_kept[kn] = m
					kn++
				} else {
					h_kept << m
				}
			}
		}
		cnt := if td.scalar1 <= 16 { kn } else { h_kept.len }
		if cnt == 0 {
			if td.scalar1 > 16 {
				unsafe {
					h_kept.free()
				}
			}
			return c.store.never_type
		}
		if td.scalar1 <= 16 {
			return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
		}
		res_u := c.get_union_type(h_kept)
		unsafe {
			h_kept.free()
		}
		return res_u
	}
	if (c.store.flags(ty) & tf_intersection) != 0 {
		td := c.store.get(ty)
		mut s_parts := [16]mem.TypeId{}
		mut sn := 0
		mut h_parts := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		mut changed := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			nm := c.narrow_type_by_typeof(m, typeof_str, assume_true)
			if (c.store.flags(nm) & tf_never) != 0 {
				if td.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return c.store.never_type
			}
			if nm != m {
				changed = true
			}
			if td.scalar1 <= 16 {
				s_parts[sn] = nm
				sn++
			} else {
				h_parts << nm
			}
		}
		if !changed {
			if td.scalar1 > 16 {
				unsafe {
					h_parts.free()
				}
			}
			return ty
		}
		if td.scalar1 <= 16 {
			return c.get_intersection_type(ptr_view(unsafe { &s_parts[0] }, sn))
		}
		res_i := c.get_intersection_type(h_parts)
		unsafe {
			h_parts.free()
		}
		return res_i
	}
	if (c.store.flags(ty) & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		eff_con := if con != mem.nil_type_id && con != ty {
			con
		} else if assume_true {
			c.store.unknown_type
		} else {
			mem.nil_type_id
		}
		if eff_con != mem.nil_type_id {
			narrowed := c.narrow_type_by_typeof(eff_con, typeof_str, assume_true)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				return narrowed
			}
			if narrowed != eff_con {
				return c.flow_inter_pair(ty, narrowed)
			}
		}
		return ty
	}
	if ((c.store.flags(ty) & tf_unknown) != 0 || ty == c.store.empty_object_type)
		&& assume_true {
		is_empty_obj := ty == c.store.empty_object_type
		return match typeof_str {
			'string' { c.store.string_type }
			'number' { c.store.number_type }
			'boolean' { c.store.boolean_type }
			'bigint' { c.store.big_int_type }
			'symbol' { c.store.es_symbol_type }
			'undefined' {
				if is_empty_obj { c.store.never_type } else { c.store.undefined_type }
			}
			'object' {
				if is_empty_obj {
					c.store.non_primitive_type
				} else {
					c.flow_union_pair(c.store.non_primitive_type, c.store.null_type)
				}
			}
			else { ty }
		}
	}
	if assume_true {
		m := c.matches_typeof_tag(ty, typeof_str, target_flags)
		if m == .false_ {
			return c.store.never_type
		}
	} else {
		m := c.matches_typeof_tag(ty, typeof_str, target_flags)
		if m == .true_ {
			return c.store.never_type
		}
	}
	return ty
}

fn (mut c Checker) matches_typeof_tag(ty mem.TypeId, typeof_str string, target_flags TypeFlags) Ternary {
	f := c.store.flags(ty)
	if (f & (tf_any | tf_unknown | tf_type_parameter)) != 0 {
		return .maybe
	}
	if typeof_str == 'function' {
		if (f & tf_object) != 0 {
			if c.get_call_signatures_of_type(ty).len > 0 {
				return .true_
			}
			return .false_
		}
		return .false_
	}
	if typeof_str == 'object' {
		if (f & tf_null) != 0 || (f & tf_non_primitive) != 0 {
			return .true_
		}
		if (f & tf_object) != 0 {
			if c.get_call_signatures_of_type(ty).len > 0 {
				return .false_
			}
			return .true_
		}
		return .false_
	}
	if (f & target_flags) != 0 {
		return .true_
	}
	return .false_
}

@[noinline]
fn (mut c Checker) narrow_type_by_value_equality(ty mem.TypeId, val_ty mem.TypeId, assume_eq bool, strict_eq bool) mem.TypeId {
	if (c.store.flags(ty) & tf_intersection) != 0 {
		td := c.store.get(ty)
		mut s_parts := [16]mem.TypeId{}
		mut sn := 0
		mut h_parts := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		mut changed := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			nm := c.narrow_type_by_value_equality(m, val_ty, assume_eq, strict_eq)
			if (c.store.flags(nm) & tf_never) != 0 {
				if td.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return c.store.never_type
			}
			if nm != m {
				changed = true
			}
			if td.scalar1 <= 16 {
				s_parts[sn] = nm
				sn++
			} else {
				h_parts << nm
			}
		}
		if !changed {
			if td.scalar1 > 16 {
				unsafe {
					h_parts.free()
				}
			}
			return ty
		}
		if td.scalar1 <= 16 {
			return c.get_intersection_type(ptr_view(unsafe { &s_parts[0] }, sn))
		}
		res_i := c.get_intersection_type(h_parts)
		unsafe {
			h_parts.free()
		}
		return res_i
	}
	if (c.store.flags(ty) & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			narrowed := c.narrow_type_by_value_equality(con, val_ty, assume_eq, strict_eq)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				return narrowed
			}
			if narrowed != con {
				return c.flow_inter_pair(ty, narrowed)
			}
		}
		return ty
	}
	vf := c.store.flags(val_ty)
	if (c.store.flags(ty) & tf_unknown) != 0 && !assume_eq && (vf & tf_nullable) != 0 {
		if !strict_eq {
			return c.store.empty_object_type
		}
		if (vf & tf_null) != 0 && (vf & tf_undefined) == 0 {
			return c.flow_union_pair(c.store.empty_object_type, c.store.undefined_type)
		}
		if (vf & tf_undefined) != 0 && (vf & tf_null) == 0 {
			return c.flow_union_pair(c.store.empty_object_type, c.store.null_type)
		}
		return c.store.empty_object_type
	}
	// `x == null` / `x != null` matches both `null` and `undefined`
	mut match_flags := vf
	if !strict_eq && (vf & tf_nullable) != 0 {
		match_flags |= tf_nullable
	}
	if (c.store.flags(ty) & tf_union) != 0 {
		td := c.store.get(ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			mf := c.store.flags(m)
			mut add_m := mem.nil_type_id
			if (mf & (tf_intersection | tf_type_parameter | tf_union)) != 0 {
				nm := c.narrow_type_by_value_equality(m, val_ty, assume_eq, strict_eq)
				if (c.store.flags(nm) & tf_never) == 0 {
					add_m = nm
				}
			} else if !strict_eq && (vf & tf_nullable) != 0 {
				is_nullish := (mf & (tf_null | tf_undefined | tf_void)) != 0
				if (assume_eq && is_nullish) || (!assume_eq && !is_nullish) {
					add_m = m
				}
			} else if assume_eq {
				if c.is_type_comparable_to(m, val_ty) {
					if (mf & tf_unit) == 0 && (vf & tf_unit) != 0 {
						add_m = c.store.get_regular_type_of_literal_type(val_ty)
					} else {
						add_m = m
					}
				}
			} else {
				// Only eliminate unit types that are strictly equal
				if !((vf & tf_unit) != 0 && (mf & tf_unit) != 0 && c.is_type_identical_to(m, val_ty)) {
					add_m = m
				}
			}
			if add_m != mem.nil_type_id {
				if td.scalar1 <= 16 {
					s_kept[kn] = add_m
					kn++
				} else {
					h_kept << add_m
				}
			}
		}
		cnt := if td.scalar1 <= 16 { kn } else { h_kept.len }
		if cnt == 0 {
			if td.scalar1 > 16 {
				unsafe {
					h_kept.free()
				}
			}
			return c.store.never_type
		}
		if td.scalar1 <= 16 {
			return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
		}
		res_ve := c.get_union_type(h_kept)
		unsafe {
			h_kept.free()
		}
		return res_ve
	}
	if (vf & tf_unit) != 0 {
		tf := c.store.flags(ty)
		if (tf & tf_unit) != 0 {
			is_eq := c.is_type_identical_to(ty, val_ty)
			if assume_eq {
				return if is_eq { ty } else { c.store.never_type }
			}
			return if is_eq { c.store.never_type } else { ty }
		}
		if assume_eq {
			if c.is_type_assignable_to(val_ty, ty) {
				return c.store.get_regular_type_of_literal_type(val_ty)
			}
			if (tf & (tf_any | tf_unknown)) == 0 && !c.is_type_comparable_to(ty, val_ty) {
				return c.store.never_type
			}
		}
	}
	return ty
}

fn (c &Checker) cond_tmpl_is_self_or_tp(tmpl mem.TypeId, tm MapperId, check_ty mem.TypeId) bool {
	if tmpl == mem.nil_type_id {
		return false
	}
	if tm == nil_mapper_id {
		return tmpl == check_ty || c.store.kind(tmpl) == .type_parameter
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		mapped := c.store.map_type_param(tm, tmpl)
		return mapped == check_ty || c.store.kind(mapped) == .type_parameter
	}
	return false
}

fn (mut c Checker) resolve_flow_expandable_union(ty_in mem.TypeId) mem.TypeId {
	mut cur := ty_in
	for _ in 0 .. 4 {
		d := c.store.get(cur)
		if d.kind == .type_reference && d.type0 != mem.nil_type_id
			&& (c.store.get(d.type0).object_flags & of_alias_target) != 0 {
			next := c.expand_deferred_alias_type_ref(cur)
			if next != mem.nil_type_id && next != cur {
				cur = next
				continue
			}
		} else if d.kind == .conditional {
			if (c.store.flags(d.type0) & tf_union) != 0 {
				t_tmpl, t_tm := c.store.cond_branch_uninst_template(d, true)
				f_tmpl, f_tm := c.store.cond_branch_uninst_template(d, false)
				is_exclude := c.cond_tmpl_is_never(t_tmpl, t_tm)
					&& c.cond_tmpl_is_self_or_tp(f_tmpl, f_tm, d.type0)
				is_extract := c.cond_tmpl_is_never(f_tmpl, f_tm)
					&& c.cond_tmpl_is_self_or_tp(t_tmpl, t_tm, d.type0)
				if is_exclude || is_extract {
					ud := c.store.get(d.type0)
					mut s_parts := [16]mem.TypeId{}
					mut sn := 0
					mut h_parts := if ud.scalar1 > 16 {
						[]mem.TypeId{cap: int(ud.scalar1)}
					} else {
						empty_view[mem.TypeId]()
					}
					for ui in 0 .. ud.scalar1 {
						m := c.store.type_list_at(ud.scalar0 + ui)
						ass := c.is_type_assignable_to(m, d.type1)
						if (is_exclude && !ass) || (is_extract && ass) {
							if ud.scalar1 <= 16 {
								s_parts[sn] = m
								sn++
							} else {
								h_parts << m
							}
						}
					}
					cnt := if ud.scalar1 <= 16 { sn } else { h_parts.len }
					res := if cnt == 0 {
						if ud.scalar1 > 16 {
							unsafe {
								h_parts.free()
							}
						}
						c.store.never_type
					} else if ud.scalar1 <= 16 {
						c.get_union_type(ptr_view(unsafe { &s_parts[0] }, sn))
					} else {
						r := c.get_union_type(h_parts)
						unsafe {
							h_parts.free()
						}
						r
					}
					return res
				}
			}
			con := c.get_base_constraint_of_type(cur)
			if con != mem.nil_type_id && con != cur {
				cur = con
				continue
			}
		}
		break
	}
	return if cur != ty_in && (c.store.flags(cur) & (tf_union | tf_never)) != 0 {
		cur
	} else {
		ty_in
	}
}

@[inline]
fn (mut c Checker) node_prop_atom(name_node mem.NodeId) mem.AtomId {
	if name_node == mem.nil_node_id {
		return mem.empty_atom_id
	}
	nk := c.sf.kind(name_node)
	if nk == .identifier || nk == .private_identifier {
		a := c.sf.tree.identifier_atom(name_node)
		if a != mem.empty_atom_id {
			return a
		}
		return c.intern_atom(c.sf.tree.identifier_text(name_node))
	}
	return c.intern_atom(c.sf.tree.text_of(name_node))
}

@[noinline]
fn (mut c Checker) narrow_type_by_discriminant_property(ty_in mem.TypeId, prop_name string, val_ty mem.TypeId, assume_eq bool, strict_eq bool) mem.TypeId {
	return c.narrow_type_by_discriminant_property_atom(ty_in, c.intern_atom(prop_name),
		val_ty, assume_eq, strict_eq)
}

@[direct_array_access; noinline]
fn (mut c Checker) narrow_type_by_discriminant_property_atom(ty_in mem.TypeId, atom mem.AtomId, val_ty mem.TypeId, assume_eq bool, strict_eq bool) mem.TypeId {
	if atom == mem.empty_atom_id {
		return ty_in
	}
	mut ty := ty_in
	tk_d := c.store.kind(ty)
	if (c.store.flags(ty) & tf_union) == 0 && (tk_d == .type_reference || tk_d == .conditional) {
		exp := c.resolve_flow_expandable_union(ty)
		if exp != mem.nil_type_id && exp != ty && (c.store.flags(exp) & tf_union) != 0 {
			ty = exp
		}
	}
	if (c.store.flags(ty) & tf_intersection) != 0 {
		td := c.store.get(ty)
		mut s_parts := [16]mem.TypeId{}
		mut sn := 0
		mut h_parts := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		mut changed := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			nm := c.narrow_type_by_discriminant_property_atom(m, atom, val_ty, assume_eq,
				strict_eq)
			if (c.store.flags(nm) & tf_never) != 0 {
				if td.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return c.store.never_type
			}
			if nm != m {
				changed = true
			}
			if td.scalar1 <= 16 {
				s_parts[sn] = nm
				sn++
			} else {
				h_parts << nm
			}
		}
		if !changed {
			if td.scalar1 > 16 {
				unsafe {
					h_parts.free()
				}
			}
			return ty
		}
		if td.scalar1 <= 16 {
			return c.get_intersection_type(ptr_view(unsafe { &s_parts[0] }, sn))
		}
		res_di := c.get_intersection_type(h_parts)
		unsafe {
			h_parts.free()
		}
		return res_di
	}
	if (c.store.flags(ty) & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			narrowed := c.narrow_type_by_discriminant_property_atom(con, atom, val_ty,
				assume_eq, strict_eq)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				return narrowed
			}
			if narrowed != con {
				return c.flow_inter_pair(ty, narrowed)
			}
		}
		return ty
	}
	if (c.store.flags(ty) & tf_union) == 0 {
		return ty_in
	}
	td := c.store.get(ty)
	mut s_kept := [16]mem.TypeId{}
	mut kn := 0
	mut h_kept := if td.scalar1 > 16 {
		[]mem.TypeId{cap: int(td.scalar1)}
	} else {
		empty_view[mem.TypeId]()
	}
	for i in 0 .. td.scalar1 {
		m := c.store.type_list_at(td.scalar0 + i)
		mut keep_m := false
		if prop := c.get_property_of_type(m, atom) {
			narrowed_prop := c.narrow_type_by_value_equality(prop.prop_type, val_ty, assume_eq,
				strict_eq)
			if (c.store.flags(narrowed_prop) & tf_never) == 0 {
				keep_m = true
			}
		} else if !assume_eq {
			keep_m = true
		} else if (c.store.flags(val_ty) & tf_undefined) != 0 {
			keep_m = true
		}
		if keep_m {
			if td.scalar1 <= 16 {
				s_kept[kn] = m
				kn++
			} else {
				h_kept << m
			}
		}
	}
	cnt_d := if td.scalar1 <= 16 { kn } else { h_kept.len }
	if cnt_d == 0 {
		if td.scalar1 > 16 {
			unsafe {
				h_kept.free()
			}
		}
		return c.store.never_type
	}
	if cnt_d == int(td.scalar1) {
		if td.scalar1 > 16 {
			unsafe {
				h_kept.free()
			}
		}
		return ty_in
	}
	if td.scalar1 <= 16 {
		return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
	}
	res := c.get_union_type(h_kept)
	unsafe {
		h_kept.free()
	}
	return res
}

@[noinline]
fn (mut c Checker) narrow_type_by_discriminant_truthiness(ty mem.TypeId, prop_name string, assume_true bool) mem.TypeId {
	return c.narrow_type_by_discriminant_truthiness_atom(ty, c.intern_atom(prop_name),
		assume_true)
}

@[direct_array_access; noinline]
fn (mut c Checker) narrow_type_by_discriminant_truthiness_atom(ty mem.TypeId, atom mem.AtomId, assume_true bool) mem.TypeId {
	if atom == mem.empty_atom_id {
		return ty
	}
	if (c.store.flags(ty) & tf_intersection) != 0 {
		td := c.store.get(ty)
		mut s_parts := [16]mem.TypeId{}
		mut sn := 0
		mut h_parts := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		mut changed := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			nm := c.narrow_type_by_discriminant_truthiness_atom(m, atom, assume_true)
			if (c.store.flags(nm) & tf_never) != 0 {
				if td.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return c.store.never_type
			}
			if nm != m {
				changed = true
			}
			if td.scalar1 <= 16 {
				s_parts[sn] = nm
				sn++
			} else {
				h_parts << nm
			}
		}
		if !changed {
			if td.scalar1 > 16 {
				unsafe {
					h_parts.free()
				}
			}
			return ty
		}
		if td.scalar1 <= 16 {
			return c.get_intersection_type(ptr_view(unsafe { &s_parts[0] }, sn))
		}
		res_ti := c.get_intersection_type(h_parts)
		unsafe {
			h_parts.free()
		}
		return res_ti
	}
	if (c.store.flags(ty) & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			narrowed := c.narrow_type_by_discriminant_truthiness_atom(con, atom, assume_true)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				return narrowed
			}
			if narrowed != con {
				return c.flow_inter_pair(ty, narrowed)
			}
		}
		return ty
	}
	if (c.store.flags(ty) & tf_union) == 0 {
		return ty
	}
	td := c.store.get(ty)
	mut s_kept := [16]mem.TypeId{}
	mut kn := 0
	mut h_kept := if td.scalar1 > 16 {
		[]mem.TypeId{cap: int(td.scalar1)}
	} else {
		empty_view[mem.TypeId]()
	}
	falsy_mask := tf_undefined | tf_null | tf_void | tf_never | tf_boolean_literal | tf_string_literal | tf_number_literal | tf_boolean | tf_string | tf_number | tf_big_int | tf_any | tf_unknown
	for i in 0 .. td.scalar1 {
		m := c.store.type_list_at(td.scalar0 + i)
		mut keep_m := false
		if prop := c.get_property_of_type(m, atom) {
			if assume_true {
				pf := c.store.flags(prop.prop_type)
				if (pf & falsy_mask) == 0 || (c.store.flags(c.remove_falsy_types(prop.prop_type)) & tf_never) == 0 {
					keep_m = true
				}
			} else {
				if prop.is_optional() || (c.store.flags(c.narrow_to_falsy_types(prop.prop_type)) & tf_never) == 0 {
					keep_m = true
				}
			}
		} else if !assume_true {
			keep_m = true
		}
		if keep_m {
			if td.scalar1 <= 16 {
				s_kept[kn] = m
				kn++
			} else {
				h_kept << m
			}
		}
	}
	cnt_dt := if td.scalar1 <= 16 { kn } else { h_kept.len }
	if cnt_dt == 0 {
		if td.scalar1 > 16 {
			unsafe {
				h_kept.free()
			}
		}
		return c.store.never_type
	}
	if td.scalar1 <= 16 {
		return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, kn))
	}
	res_dt := c.get_union_type(h_kept)
	unsafe {
		h_kept.free()
	}
	return res_dt
}

@[noinline]
fn (mut c Checker) narrow_type_by_instanceof(ty mem.TypeId, ctor_expr mem.NodeId, assume_true bool) mem.TypeId {
	ctor_ty := c.check_expression(ctor_expr)
	ctors := c.get_construct_signatures_of_type(ctor_ty)
	if ctors.len == 0 {
		return ty
	}
	csig := c.store.get_sig(ctors[0])
	mut instance_ty := c.get_sig_ret_type(ctors[0])
	if instance_ty == mem.nil_type_id {
		return ty
	}
	if csig.type_params_len > 0 {
		tps := c.store.type_list_slice(csig.type_params_start, csig.type_params_len)
		mut s_any := [8]mem.TypeId{}
		mut h_any := if tps.len > 8 { []mem.TypeId{cap: tps.len} } else { empty_view[mem.TypeId]() }
		for ti in 0 .. tps.len {
			if tps.len <= 8 {
				s_any[ti] = c.store.any_type
			} else {
				h_any << c.store.any_type
			}
		}
		any_view := if tps.len <= 8 { ptr_view(unsafe { &s_any[0] }, tps.len) } else { h_any }
		m := c.store.create_type_mapper(tps, any_view)
		if tps.len > 8 {
			unsafe {
				h_any.free()
			}
		}
		instance_ty = c.instantiate_type(instance_ty, m)
	}
	return c.narrow_type_by_assignability(ty, instance_ty, assume_true)
}

@[inline]
fn (mut c Checker) finish_flow_union(s_ptr &mem.TypeId, sn int, mut h []mem.TypeId, use_heap bool) mem.TypeId {
	cnt := if use_heap { h.len } else { sn }
	if cnt == 0 {
		if use_heap {
			unsafe {
				h.free()
			}
		}
		return c.store.never_type
	}
	if !use_heap {
		return c.get_union_type(ptr_view(s_ptr, sn))
	}
	res := c.get_union_type(h)
	unsafe {
		h.free()
	}
	return res
}

@[inline]
fn (mut c Checker) finish_flow_inter(s_ptr &mem.TypeId, sn int, mut h []mem.TypeId, use_heap bool, fallback mem.TypeId, changed bool) mem.TypeId {
	if !changed {
		if use_heap {
			unsafe {
				h.free()
			}
		}
		return fallback
	}
	if !use_heap {
		return c.get_intersection_type(ptr_view(s_ptr, sn))
	}
	res := c.get_intersection_type(h)
	unsafe {
		h.free()
	}
	return res
}

fn (mut c Checker) create_in_narrow_prop_object(atom mem.AtomId) mem.TypeId {
	mut props := [1]PropertyInfo{}
	props[0] = new_property_info(atom, c.store.unknown_type)
	return c.create_anonymous_object_type(ptr_view(unsafe { &props[0] }, 1),
		empty_view[mem.SignatureId](), empty_view[mem.SignatureId](), empty_view[IndexInfo](),
		of_anonymous)
}

@[noinline]
fn (mut c Checker) narrow_type_by_in_operator(ty mem.TypeId, prop_expr mem.NodeId, assume_true bool) mem.TypeId {
	prop_ty := c.check_expression(prop_expr)
	if (c.store.flags(prop_ty) & tf_string_literal) == 0 {
		return ty
	}
	atom := mem.AtomId(c.store.get(prop_ty).scalar0)
	return c.narrow_type_by_in_operator_atom(ty, atom, assume_true)
}

fn (mut c Checker) narrow_type_by_in_operator_atom(ty mem.TypeId, atom mem.AtomId, assume_true bool) mem.TypeId {
	if (c.store.flags(ty) & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			narrowed := c.narrow_type_by_in_operator_atom(con, atom, assume_true)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				return narrowed
			}
			if narrowed != con {
				return c.flow_inter_pair(ty, narrowed)
			}
		}
		if assume_true {
			return c.flow_inter_pair(ty, c.create_in_narrow_prop_object(atom))
		}
		return ty
	}
	if (c.store.flags(ty) & tf_union) != 0 {
		td := c.store.get(ty)
		mut is_known_prop := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			if c.get_property_of_type(m, atom) != none || c.has_string_index_signature(m) {
				is_known_prop = true
				break
			}
		}
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			prop_opt := c.get_property_of_type(m, atom)
			has_prop := prop_opt != none
			has_idx := !has_prop && c.has_string_index_signature(m)
			mut add_m := mem.nil_type_id
			if assume_true {
				if has_prop || has_idx {
					add_m = m
				} else if !is_known_prop
					&& (c.store.flags(m) & (tf_non_primitive | tf_unknown | tf_type_parameter)) != 0 {
					add_m = c.flow_inter_pair(m, c.create_in_narrow_prop_object(atom))
				}
			} else {
				if !has_prop {
					add_m = m
				} else if prop := prop_opt {
					if prop.is_optional() {
						add_m = m
					}
				}
			}
			if add_m != mem.nil_type_id {
				if td.scalar1 <= 16 {
					s_kept[kn] = add_m
					kn++
				} else {
					h_kept << add_m
				}
			}
		}
		return c.finish_flow_union(unsafe { &s_kept[0] }, kn, mut h_kept, td.scalar1 > 16)
	}
	if assume_true && (c.store.flags(ty) & (tf_non_primitive | tf_unknown | tf_object)) != 0 {
		if c.get_property_of_type(ty, atom) == none && !c.has_string_index_signature(ty) {
			return c.flow_inter_pair(ty, c.create_in_narrow_prop_object(atom))
		}
	}
	return ty
}

@[noinline]
fn (mut c Checker) narrow_type_by_type_guard_call(ty mem.TypeId, call_node mem.NodeId, assume_true bool, state &FlowAnalysisState) mem.TypeId {
	callee := flow_skip_parens(c.sf, c.sf.tree.expression_of(call_node))
	args := c.sf.tree.list_slice(c.sf.tree.arguments_of(call_node))
	mut any_match := false
	for arg in args {
		if c.is_matching_reference(arg, state) {
			any_match = true
			break
		}
	}
	mut recv_expr := mem.nil_node_id
	if callee != mem.nil_node_id
		&& (c.sf.kind(callee) == .property_access_expression
			|| c.sf.kind(callee) == .element_access_expression) {
		recv_expr = c.sf.tree.expression_of(callee)
		if !any_match && recv_expr != mem.nil_node_id && c.is_matching_reference(recv_expr, state) {
			any_match = true
		}
	}
	if !any_match {
		return ty
	}
	// Built-in `Array.isArray(x)`
	if args.len > 0 && c.sf.kind(callee) == .property_access_expression {
		recv := c.sf.tree.expression_of(callee)
		prop := c.sf.tree.text_of(c.sf.tree.name_of(callee))
		if c.sf.kind(recv) == .identifier && c.sf.tree.identifier_text(recv) == 'Array'
			&& prop == 'isArray' && c.is_matching_reference(args[0], state) {
			arr_ty := c.create_array_type(c.store.any_type, false)
			return c.narrow_type_by_assignability(ty, arr_ty, assume_true)
		}
	}
	ckey := node_key(c.sf.file_id, call_node)
	if c.active_flow_calls.contains(ckey) {
		return ty
	}
	c.active_flow_calls.set(ckey, 1)
	mut out := ty
	mut call_sig := c.resolved_call_sigs.get_or_default(ckey, mem.nil_signature_id)
	if call_sig == mem.nil_signature_id {
		callee_ty := c.check_expression(callee)
		sigs := c.get_call_signatures_of_type(callee_ty)
		mut pred_sigs := 0
		mut first_pred_sig := mem.nil_signature_id
		for sid in sigs {
			s := c.store.get_sig(sid)
			if s.has_type_predicate() {
				pk := c.get_sig_predicate(sid).kind
				if pk == .identifier || pk == .this {
					pred_sigs++
					if first_pred_sig == mem.nil_signature_id {
						first_pred_sig = sid
					}
				}
			}
		}
		if pred_sigs > 0 {
			if pred_sigs == 1 && first_pred_sig != mem.nil_signature_id {
				ps_pred := c.get_sig_predicate(first_pred_sig)
				if ps_pred.target_type == mem.nil_type_id
					|| !c.type_contains_type_parameter(ps_pred.target_type) {
					call_sig = first_pred_sig
				}
			}
			if call_sig == mem.nil_signature_id && !c.active_call_exprs.contains(ckey) {
				c.check_expression(call_node)
				call_sig = c.resolved_call_sigs.get_or_default(ckey, mem.nil_signature_id)
			}
			if call_sig == mem.nil_signature_id {
				call_sig = first_pred_sig
			}
		}
	}
	if call_sig != mem.nil_signature_id {
		sig := c.store.get_sig(call_sig)
		if sig.has_type_predicate() {
			spred := c.get_sig_predicate(call_sig)
			if spred.kind == .identifier {
				pidx := int(spred.param_index)
				if pidx >= 0 && pidx < args.len && c.is_matching_reference(args[pidx], state) {
					if spred.target_type != mem.nil_type_id {
						out = c.narrow_type_by_assignability(ty, spred.target_type,
							assume_true)
					}
				}
			} else if spred.kind == .this && recv_expr != mem.nil_node_id
				&& c.is_matching_reference(recv_expr, state) {
				if spred.target_type != mem.nil_type_id {
					out = c.narrow_type_by_assignability(ty, spred.target_type, assume_true)
				}
			}
		}
	}
	c.active_flow_calls.delete(ckey)
	return out
}

@[direct_array_access; noinline]
fn (mut c Checker) narrow_type_by_switch_clause(ty mem.TypeId, switch_stmt mem.NodeId, clause_start int, clause_end int, mut state FlowAnalysisState) mem.TypeId {
	if switch_stmt == mem.nil_node_id || clause_start > clause_end {
		return ty
	}
	sw_expr := flow_reference_candidate(c.sf, c.sf.tree.expression_of(switch_stmt))
	case_block := c.sf.tree.get_node_field_row(switch_stmt, &ast.slot_case_block)
	if case_block == mem.nil_node_id {
		return ty
	}
	clauses := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(case_block, &ast.slot_clauses))

	// `switch (true)` / `switch (false)`: each case clause acts as a boolean condition
	sw_kind := c.sf.kind(sw_expr)
	if sw_kind == .true_keyword || sw_kind == .false_keyword {
		want_true := sw_kind == .true_keyword
		is_def_bool := clause_start == clause_end
			|| (clause_start >= 0 && clause_start < clauses.len && c.sf.kind(clauses[clause_start]) == .default_clause)
		if is_def_bool {
			mut cur := ty
			for i in 0 .. clauses.len {
				if c.sf.kind(clauses[i]) == .case_clause {
					c_expr := c.sf.tree.expression_of(clauses[i])
					if c_expr != mem.nil_node_id {
						cur = c.narrow_type_by_condition(cur, c_expr, !want_true, mut state)
					}
				}
			}
			return cur
		}
		mut base_ty := ty
		for i in 0 .. clause_start {
			if i >= 0 && i < clauses.len && c.sf.kind(clauses[i]) == .case_clause {
				c_expr := c.sf.tree.expression_of(clauses[i])
				if c_expr != mem.nil_node_id {
					base_ty = c.narrow_type_by_condition(base_ty, c_expr, !want_true, mut state)
				}
			}
		}
		mut s_mp := [16]mem.TypeId{}
		mut mpn := 0
		span_mp := clause_end - clause_start
		sw_mark := state.flow_arena.mark()
		h_mp := if span_mp > 16 {
			state.arena_alloc_types(span_mp)
		} else {
			unsafe { &mem.TypeId(nil) }
		}
		for i in clause_start .. clause_end {
			if i < 0 || i >= clauses.len {
				continue
			}
			if c.sf.kind(clauses[i]) == .case_clause {
				c_expr := c.sf.tree.expression_of(clauses[i])
				if c_expr != mem.nil_node_id {
					n := c.narrow_type_by_condition(base_ty, c_expr, want_true, mut state)
					if (c.store.flags(n) & tf_never) == 0 {
						if span_mp <= 16 {
							s_mp[mpn] = n
						} else {
							unsafe {
								h_mp[mpn] = n
							}
						}
						mpn++
					}
				}
			}
		}
		res_mp := if mpn == 0 {
			c.store.never_type
		} else {
			c.get_union_type(ptr_view(if span_mp <= 16 { unsafe { &s_mp[0] } } else { h_mp },
				mpn))
		}
		if _unlikely_(state.flow_arena.used_bytes() > sw_mark.used_bytes()) {
			state.flow_arena.rewind(sw_mark)
		}
		return res_mp
	}

	// `switch (typeof x)`: each case clause narrows by typeof tag
	if sw_kind == .type_of_expression {
		operand := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(sw_expr,
			&ast.slot_expression))
		if c.is_matching_reference(operand, state) {
			is_def_to := clause_start == clause_end
				|| (clause_start >= 0 && clause_start < clauses.len
					&& c.sf.kind(clauses[clause_start]) == .default_clause)
			mut base_ty := ty
			end_excl := if is_def_to { clauses.len } else { clause_start }
			for i in 0 .. end_excl {
				if i >= 0 && i < clauses.len && c.sf.kind(clauses[i]) == .case_clause {
					c_expr := c.sf.tree.expression_of(clauses[i])
					if c_expr != mem.nil_node_id {
						c_ty := c.check_expression(c_expr)
						if (c.store.flags(c_ty) & tf_string_literal) != 0 {
							tag := c.atom_text(mem.AtomId(c.store.get(c_ty).scalar0))
							base_ty = c.narrow_type_by_typeof(base_ty, tag, false)
						}
					}
				}
			}
			if is_def_to {
				return base_ty
			}
			mut s_m := [16]mem.TypeId{}
			mut mn := 0
			span_m := clause_end - clause_start
			sw_to_mark := state.flow_arena.mark()
			h_m := if span_m > 16 {
				state.arena_alloc_types(span_m)
			} else {
				unsafe { &mem.TypeId(nil) }
			}
			for i in clause_start .. clause_end {
				if i >= 0 && i < clauses.len && c.sf.kind(clauses[i]) == .case_clause {
					c_expr := c.sf.tree.expression_of(clauses[i])
					if c_expr != mem.nil_node_id {
						c_ty := c.check_expression(c_expr)
						if (c.store.flags(c_ty) & tf_string_literal) != 0 {
							tag := c.atom_text(mem.AtomId(c.store.get(c_ty).scalar0))
							nt := c.narrow_type_by_typeof(base_ty, tag, true)
							if (c.store.flags(nt) & tf_never) == 0 {
								if span_m <= 16 {
									s_m[mn] = nt
								} else {
									unsafe {
										h_m[mn] = nt
									}
								}
								mn++
							}
						}
					}
				}
			}
			res_to := if mn == 0 {
				c.store.never_type
			} else {
				c.get_union_type(ptr_view(if span_m <= 16 { unsafe { &s_m[0] } } else { h_m },
					mn))
			}
			if _unlikely_(state.flow_arena.used_bytes() > sw_to_mark.used_bytes()) {
				state.flow_arena.rewind(sw_to_mark)
			}
			return res_to
		}
	}

	// Determine whether sw_expr matches our reference or a discriminant property of our reference
	mut is_direct := c.is_matching_reference(sw_expr, state)
	mut disc_prop := ''
	if !is_direct && c.sf.kind(sw_expr) == .property_access_expression {
		recv := c.sf.tree.expression_of(sw_expr)
		if c.is_matching_reference(recv, state) {
			disc_prop = c.sf.tree.text_of(c.sf.tree.name_of(sw_expr))
		}
	}
	if !is_direct && disc_prop == '' {
		tsym_id := if state.target_sym != nil_global_symbol_id {
			state.target_sym
		} else {
			c.get_resolved_symbol(state.target)
		}
		if init, is_array, sib_disc_prop, disc_idx, target_prop, target_idx := c.get_destructured_binding_pair(sw_expr,
			tsym_id) {
			ckey := node_key(c.sf.file_id, init) ^ (u64(0x9e3779b9) << 32)
			if c.active_flow_calls.contains(ckey) {
				return ty
			}
			c.active_flow_calls.set(ckey, 1)
			init_ty := c.check_expression(init)
			mut eff_init := init_ty
			eff_init_k := c.store.kind(eff_init)
			if (c.store.flags(eff_init) & tf_union) == 0
				&& (eff_init_k == .type_reference || eff_init_k == .conditional) {
				exp_i := c.resolve_flow_expandable_union(eff_init)
				if exp_i != mem.nil_type_id && exp_i != eff_init {
					eff_init = exp_i
				}
			}
			is_def_sw := clause_start == clause_end
				|| (clause_start >= 0 && clause_start < clauses.len
					&& c.sf.kind(clauses[clause_start]) == .default_clause)
			mut narrowed_init := eff_init
			if is_def_sw {
				for ci in 0 .. clauses.len {
					if c.sf.kind(clauses[ci]) == .case_clause {
						ce := c.sf.tree.expression_of(clauses[ci])
						if ce != mem.nil_node_id {
							ct := c.check_expression(ce)
							if !is_array {
								narrowed_init = c.narrow_type_by_discriminant_property(narrowed_init,
									sib_disc_prop, ct, false, true)
							} else if (c.store.flags(narrowed_init) & tf_union) != 0 {
								ud := c.store.get(narrowed_init)
								mut s_kept := [16]mem.TypeId{}
								mut kn := 0
								mut h_kept := if ud.scalar1 > 16 {
									[]mem.TypeId{cap: int(ud.scalar1)}
								} else {
									empty_view[mem.TypeId]()
								}
								for mi in 0 .. ud.scalar1 {
									m := c.store.type_list_at(ud.scalar0 + mi)
									mut keep_m := false
									if elem := c.get_tuple_or_array_elem_at(m, disc_idx) {
										nv := c.narrow_type_by_value_equality(elem, ct,
											false, true)
										if (c.store.flags(nv) & tf_never) == 0 {
											keep_m = true
										}
									} else {
										keep_m = true
									}
									if keep_m {
										if ud.scalar1 <= 16 {
											s_kept[kn] = m
											kn++
										} else {
											h_kept << m
										}
									}
								}
								narrowed_init = c.finish_flow_union(unsafe { &s_kept[0] },
									kn, mut h_kept, ud.scalar1 > 16)
							}
						}
					}
				}
			} else if !is_array || (c.store.flags(eff_init) & tf_union) != 0 {
				span_sw := if clause_end > clause_start { clause_end - clause_start } else { 4 }
				max_sw := if is_array && (c.store.flags(eff_init) & tf_union) != 0 {
					span_sw * int(c.store.get(eff_init).scalar1)
				} else {
					span_sw
				}
				mut s_mat := [16]mem.TypeId{}
				mut mat_n := 0
				mat_mark := state.flow_arena.mark()
				h_mat := if max_sw > 16 {
					state.arena_alloc_types(max_sw)
				} else {
					unsafe { &mem.TypeId(nil) }
				}
				for ci in clause_start .. clause_end {
					if ci < 0 || ci >= clauses.len {
						continue
					}
					cl := clauses[ci]
					if c.sf.kind(cl) == .case_clause {
						ce := c.sf.tree.expression_of(cl)
						if ce != mem.nil_node_id {
							ct := c.check_expression(ce)
							if !is_array {
								n_part := c.narrow_type_by_discriminant_property(eff_init,
									sib_disc_prop, ct, true, true)
								if (c.store.flags(n_part) & tf_never) == 0 {
									if max_sw <= 16 {
										s_mat[mat_n] = n_part
									} else {
										unsafe {
											h_mat[mat_n] = n_part
										}
									}
									mat_n++
								}
							} else if (c.store.flags(eff_init) & tf_union) != 0 {
								ud := c.store.get(eff_init)
								for mi in 0 .. ud.scalar1 {
									m := c.store.type_list_at(ud.scalar0 + mi)
									if elem := c.get_tuple_or_array_elem_at(m, disc_idx) {
										nv := c.narrow_type_by_value_equality(elem, ct,
											true, true)
										if (c.store.flags(nv) & tf_never) == 0 {
											if max_sw <= 16 {
												s_mat[mat_n] = m
											} else {
												unsafe {
													h_mat[mat_n] = m
												}
											}
											mat_n++
										}
									}
								}
							}
						}
					}
				}
				narrowed_init = if mat_n == 0 {
					c.store.never_type
				} else {
					c.get_union_type(ptr_view(if max_sw <= 16 {
						unsafe { &s_mat[0] }
					} else {
						h_mat
					}, mat_n))
				}
				if _unlikely_(state.flow_arena.used_bytes() > mat_mark.used_bytes()) {
					state.flow_arena.rewind(mat_mark)
				}
			}
			c.active_flow_calls.delete(ckey)
			if narrowed_init != eff_init {
				if (c.store.flags(narrowed_init) & tf_never) != 0 {
					return c.store.never_type
				}
				if proj := c.project_destructured_member(narrowed_init, is_array, target_prop,
					target_idx, ty) {
					return proj
				}
			}
		}
		return ty
	}
	mut eff_ty := ty
	eff_ty_k := c.store.kind(eff_ty)
	if (c.store.flags(eff_ty) & tf_union) == 0
		&& (eff_ty_k == .type_reference || eff_ty_k == .conditional) {
		exp := c.resolve_flow_expandable_union(eff_ty)
		if exp != mem.nil_type_id && exp != eff_ty {
			eff_ty = exp
		}
	}

	// Default clause or implicit post-switch fallthrough (`clause_start == clause_end`) narrows out all explicit case clause types
	is_default := clause_start == clause_end
		|| (clause_start >= 0 && clause_start < clauses.len && c.sf.kind(clauses[clause_start]) == .default_clause)
	if is_default {
		mut s_ct := [16]mem.TypeId{}
		mut ctn := 0
		mut h_ct := if clauses.len > 16 {
			[]mem.TypeId{cap: clauses.len}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. clauses.len {
			if c.sf.kind(clauses[i]) == .case_clause {
				c_expr := c.sf.tree.expression_of(clauses[i])
				if c_expr != mem.nil_node_id {
					ct_v := c.check_expression(c_expr)
					if clauses.len <= 16 {
						s_ct[ctn] = ct_v
						ctn++
					} else {
						h_ct << ct_v
					}
				}
			}
		}
		c_tys := if clauses.len <= 16 { ptr_view(unsafe { &s_ct[0] }, ctn) } else { h_ct }
		if c_tys.len == 0 {
			if clauses.len > 16 {
				unsafe {
					h_ct.free()
				}
			}
			return ty
		}
		if !is_direct && (c.store.flags(eff_ty) & tf_union) != 0 {
			atom := c.intern_atom(disc_prop)
			td := c.store.get(eff_ty)
			mut s_kept := [16]mem.TypeId{}
			mut kn := 0
			mut h_kept := if td.scalar1 > 16 {
				[]mem.TypeId{cap: int(td.scalar1)}
			} else {
				empty_view[mem.TypeId]()
			}
			for mi in 0 .. td.scalar1 {
				m := c.store.type_list_at(td.scalar0 + mi)
				mut elim := false
				if prop := c.get_property_of_type(m, atom) {
					pvf := c.store.flags(prop.prop_type)
					if (pvf & tf_unit) != 0 {
						for ct in c_tys {
							if (c.store.flags(ct) & tf_unit) != 0
								&& c.is_type_identical_to(prop.prop_type, ct) {
								elim = true
								break
							}
						}
					}
				}
				if !elim {
					if td.scalar1 <= 16 {
						s_kept[kn] = m
						kn++
					} else {
						h_kept << m
					}
				}
			}
			if clauses.len > 16 {
				unsafe {
					h_ct.free()
				}
			}
			return c.finish_flow_union(unsafe { &s_kept[0] }, kn, mut h_kept, td.scalar1 > 16)
		}
		mut cur := eff_ty
		for ct in c_tys {
			if is_direct {
				cur = c.narrow_type_by_value_equality(cur, ct, false, true)
			} else {
				cur = c.narrow_type_by_discriminant_property(cur, disc_prop, ct, false, true)
			}
		}
		if clauses.len > 16 {
			unsafe {
				h_ct.free()
			}
		}
		return cur
	}

	if !is_direct && clause_end - clause_start > 1 && (c.store.flags(eff_ty) & tf_union) != 0 {
		span_c := clause_end - clause_start
		mut s_ct := [16]mem.TypeId{}
		mut ctn := 0
		mut h_ct := if span_c > 16 {
			[]mem.TypeId{cap: span_c}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in clause_start .. clause_end {
			if i < 0 || i >= clauses.len {
				continue
			}
			cl := clauses[i]
			if c.sf.kind(cl) == .case_clause {
				c_expr := c.sf.tree.expression_of(cl)
				if c_expr != mem.nil_node_id {
					ct_v := c.check_expression(c_expr)
					if span_c <= 16 {
						s_ct[ctn] = ct_v
						ctn++
					} else {
						h_ct << ct_v
					}
				}
			}
		}
		c_tys := if span_c <= 16 { ptr_view(unsafe { &s_ct[0] }, ctn) } else { h_ct }
		if c_tys.len == 0 {
			if span_c > 16 {
				unsafe {
					h_ct.free()
				}
			}
			return c.store.never_type
		}
		atom := c.intern_atom(disc_prop)
		td := c.store.get(eff_ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for mi in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + mi)
			mut keep_m := false
			if prop := c.get_property_of_type(m, atom) {
				for ct in c_tys {
					narrowed_prop := c.narrow_type_by_value_equality(prop.prop_type, ct, true,
						true)
					if (c.store.flags(narrowed_prop) & tf_never) == 0 {
						keep_m = true
						break
					}
				}
			} else {
				for ct in c_tys {
					if (c.store.flags(ct) & tf_undefined) != 0 {
						keep_m = true
						break
					}
				}
			}
			if keep_m {
				if td.scalar1 <= 16 {
					s_kept[kn] = m
					kn++
				} else {
					h_kept << m
				}
			}
		}
		if span_c > 16 {
			unsafe {
				h_ct.free()
			}
		}
		return c.finish_flow_union(unsafe { &s_kept[0] }, kn, mut h_kept, td.scalar1 > 16)
	}

	span_mp := clause_end - clause_start
	mut s_mp := [16]mem.TypeId{}
	mut mpn := 0
	mut h_mp := if span_mp > 16 {
		[]mem.TypeId{cap: span_mp}
	} else {
		empty_view[mem.TypeId]()
	}
	for i in clause_start .. clause_end {
		if i < 0 || i >= clauses.len {
			continue
		}
		cl := clauses[i]
		if c.sf.kind(cl) == .case_clause {
			c_expr := c.sf.tree.expression_of(cl)
			if c_expr != mem.nil_node_id {
				c_ty := c.check_expression(c_expr)
				narrowed := if is_direct {
					c.narrow_type_by_value_equality(eff_ty, c_ty, true, true)
				} else {
					c.narrow_type_by_discriminant_property(eff_ty, disc_prop, c_ty, true,
						true)
				}
				if (c.store.flags(narrowed) & tf_never) == 0 {
					if span_mp <= 16 {
						s_mp[mpn] = narrowed
						mpn++
					} else {
						h_mp << narrowed
					}
				}
			}
		}
	}
	return c.finish_flow_union(unsafe { &s_mp[0] }, mpn, mut h_mp, span_mp > 16)
}

fn (mut c Checker) flow_extract_discriminant_unit_prop(ty mem.TypeId, prop_atom mem.AtomId, depth int) mem.TypeId {
	if ty == mem.nil_type_id || depth > 3 {
		return mem.nil_type_id
	}
	f := c.store.flags(ty)
	if (f & (tf_any | tf_unknown | tf_never | tf_type_parameter | tf_union | tf_conditional | tf_indexed_access | tf_substitution)) != 0 {
		return mem.nil_type_id
	}
	if (f & tf_intersection) != 0 {
		td := c.store.get(ty)
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			pt := c.flow_extract_discriminant_unit_prop(m, prop_atom, depth + 1)
			if pt != mem.nil_type_id {
				return pt
			}
		}
		return mem.nil_type_id
	}
	if (f & tf_object) != 0 {
		if rm := c.store.get_members(ty) {
			if p := c.store.find_property_in_members(rm, prop_atom) {
				if !p.is_optional() && p.prop_type != mem.nil_type_id
					&& (c.store.flags(p.prop_type) & tf_unit) != 0 {
					return p.prop_type
				}
			}
		}
	}
	return mem.nil_type_id
}

@[inline]
fn (mut c Checker) flow_discriminant_atom(idx int) mem.AtomId {
	if !c.flow_disc_atoms_init {
		c.flow_disc_atoms[0] = c.intern_atom('type')
		c.flow_disc_atoms[1] = c.intern_atom('_tag')
		c.flow_disc_atoms[2] = c.intern_atom('kind')
		c.flow_disc_atoms[3] = c.intern_atom('tag')
		c.flow_disc_atoms[4] = c.intern_atom('status')
		c.flow_disc_atoms[5] = c.intern_atom('__typename')
		c.flow_disc_atoms_init = true
	}
	return c.flow_disc_atoms[idx]
}

@[direct_array_access]
fn (mut c Checker) flow_extract_all_discriminants_into(ty mem.TypeId, depth int, ua_ptr &mem.TypeId) bool {
	if ty == mem.nil_type_id || depth > 3 {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_any | tf_unknown | tf_never | tf_type_parameter | tf_union | tf_conditional | tf_indexed_access | tf_substitution)) != 0 {
		return false
	}
	if (f & tf_intersection) != 0 {
		td := c.store.get(ty)
		tl_ptr := c.store.type_lists.view_ptr(td.scalar0, td.scalar1)
		can_mem_cache := depth == 0 && c.resolving_declared_symbols.len == 0
			&& c.resolving_members.len == 0
		mut any_found := false
		for i in 0 .. td.scalar1 {
			m := if !isnil(tl_ptr) {
				mem.TypeId(unsafe { tl_ptr[i] })
			} else {
				c.store.type_list_at(td.scalar0 + i)
			}
			mf := c.store.flags(m)
			if can_mem_cache && (mf & (tf_object | tf_intersection)) != 0 && u32(m) < u32(0x7FFF_FFFF) {
				mut try_cache := (mf & tf_intersection) != 0
				if !try_cache {
					if mrm := c.store.get_members(m) {
						try_cache = mrm.props_len >= 8
					}
				}
				if try_cache {
					mut sub_ua := [6]mem.TypeId{}
					if c.flow_extract_discriminants_cached(m, true, unsafe { &sub_ua[0] }) {
						unsafe {
							mut dst := &mem.TypeId(ua_ptr)
							for di in 0 .. 6 {
								if sub_ua[di] != mem.nil_type_id && dst[di] == mem.nil_type_id {
									dst[di] = sub_ua[di]
									any_found = true
								}
							}
						}
					}
					continue
				}
			}
			if (mf & (tf_object | tf_intersection)) != 0
				&& c.flow_extract_all_discriminants_into(m, depth + 1, ua_ptr) {
				any_found = true
			}
		}
		return any_found
	}
	if (f & tf_object) != 0 {
		if rm := c.store.get_members(ty) {
			if rm.props_len == 0 {
				return false
			}
			d0 := c.flow_disc_atoms[0]
			d1 := c.flow_disc_atoms[1]
			d2 := c.flow_disc_atoms[2]
			d3 := c.flow_disc_atoms[3]
			d4 := c.flow_disc_atoms[4]
			d5 := c.flow_disc_atoms[5]
			if rm.props_len == 1 {
				p := c.store.props.get_unchecked(rm.props_start)
				pa := p.name_atom
				mut di := -1
				if pa == d0 {
					di = 0
				} else if pa == d1 {
					di = 1
				} else if pa == d2 {
					di = 2
				} else if pa == d3 {
					di = 3
				} else if pa == d4 {
					di = 4
				} else if pa == d5 {
					di = 5
				}
				if di >= 0 && unsafe { ua_ptr[di] } == mem.nil_type_id && !p.is_optional()
					&& p.prop_type != mem.nil_type_id
					&& (c.store.flags(p.prop_type) & tf_unit) != 0 {
					unsafe {
						(&mem.TypeId(ua_ptr))[di] = p.prop_type
					}
					return true
				}
				return false
			}
			d_mask := (u64(1) << (u32(d0) & 63)) | (u64(1) << (u32(d1) & 63)) | (u64(1) << (u32(d2) & 63)) | (u64(1) << (u32(d3) & 63)) | (u64(1) << (u32(d4) & 63)) | (u64(1) << (u32(d5) & 63))
			if rm.props_len <= 48 {
				p_view := c.store.props.view_ptr(rm.props_start, rm.props_len)
				mut any_found := false
				mut seen := u8(0)
				plen := int(rm.props_len)
				if !isnil(p_view) {
					for pi in 0 .. plen {
						p := unsafe { &p_view[pi] }
						pa := p.name_atom
						if ((d_mask >> (u32(pa) & 63)) & 1) == 0 {
							continue
						}
						mut di := -1
						if pa == d0 {
							di = 0
						} else if pa == d1 {
							di = 1
						} else if pa == d2 {
							di = 2
						} else if pa == d3 {
							di = 3
						} else if pa == d4 {
							di = 4
						} else if pa == d5 {
							di = 5
						} else {
							continue
						}
						bit := u8(1) << di
						if (seen & bit) != 0 {
							continue
						}
						seen |= bit
						if unsafe { ua_ptr[di] } == mem.nil_type_id && !p.is_optional()
							&& p.prop_type != mem.nil_type_id
							&& (c.store.flags(p.prop_type) & tf_unit) != 0 {
							unsafe {
								(&mem.TypeId(ua_ptr))[di] = p.prop_type
							}
							any_found = true
						}
						if seen == 0x3f {
							break
						}
					}
					return any_found
				}
				for pi in 0 .. plen {
					p := c.store.props.get_unchecked(rm.props_start + u32(pi))
					pa := p.name_atom
					if ((d_mask >> (u32(pa) & 63)) & 1) == 0 {
						continue
					}
					mut di := -1
					if pa == d0 {
						di = 0
					} else if pa == d1 {
						di = 1
					} else if pa == d2 {
						di = 2
					} else if pa == d3 {
						di = 3
					} else if pa == d4 {
						di = 4
					} else if pa == d5 {
						di = 5
					} else {
						continue
					}
					bit := u8(1) << di
					if (seen & bit) != 0 {
						continue
					}
					seen |= bit
					if unsafe { ua_ptr[di] } == mem.nil_type_id && !p.is_optional()
						&& p.prop_type != mem.nil_type_id
						&& (c.store.flags(p.prop_type) & tf_unit) != 0 {
						unsafe {
							(&mem.TypeId(ua_ptr))[di] = p.prop_type
						}
						any_found = true
					}
					if seen == 0x3f {
						break
					}
				}
				return any_found
			}
			mut any_found := false
			for di in 0 .. 6 {
				if unsafe { ua_ptr[di] } != mem.nil_type_id {
					continue
				}
				if p := c.store.find_property_in_members(rm, c.flow_disc_atoms[di]) {
					if !p.is_optional() && p.prop_type != mem.nil_type_id
						&& (c.store.flags(p.prop_type) & tf_unit) != 0 {
						unsafe {
							(&mem.TypeId(ua_ptr))[di] = p.prop_type
						}
						any_found = true
					}
				}
			}
			return any_found
		}
	}
	return false
}

@[inline]
fn (c &Checker) disjoint_l1_get(key u64) u8 {
	if isnil(c.disjoint_pair_cache) {
		return 0
	}
	slot := ((key ^ (key >> 17)) * u64(11400714819323198485)) >> 52
	ent := unsafe { &c.disjoint_pair_cache[slot] }
	return if ent.key == key { ent.val } else { u8(0) }
}

@[noinline]
fn (mut c Checker) disjoint_l1_put(key u64, disjoint bool) {
	if isnil(c.disjoint_pair_cache) {
		c.disjoint_pair_cache = mem.alloc_noscan_array[DisjointPairCacheEntry](4096)
	}
	slot := ((key ^ (key >> 17)) * u64(11400714819323198485)) >> 52
	unsafe {
		c.disjoint_pair_cache[slot] = DisjointPairCacheEntry{
			key: key
			val: if disjoint { u8(2) } else { u8(1) }
		}
	}
}

@[direct_array_access]
fn (mut c Checker) flow_objects_disjoint_by_discriminant(a mem.TypeId, b mem.TypeId) bool {
	if a == b {
		return false
	}
	af := c.store.flags(a)
	bf := c.store.flags(b)
	if (af & (tf_object | tf_intersection)) == 0 || (bf & (tf_object | tf_intersection)) == 0 {
		return false
	}
	can_cache := u32(a) < u32(0x7FFF_FFFF) && u32(b) < u32(0x7FFF_FFFF)
		&& c.resolving_declared_symbols.len == 0 && c.resolving_members.len == 0
	mut pkey := u64(0)
	if can_cache {
		lo := if u32(a) < u32(b) { u32(a) } else { u32(b) }
		hi := if u32(a) < u32(b) { u32(b) } else { u32(a) }
		pkey = (u64(lo) << 31) | u64(hi)
		cached := c.disjoint_l1_get(pkey)
		if cached != 0 {
			return cached == 2
		}
	}
	return c.flow_objects_disjoint_by_discriminant_slow(a, b, can_cache, pkey)
}

@[direct_array_access; noinline]
fn (mut c Checker) flow_extract_discriminants_cached(ty mem.TypeId, can_cache bool, ua_ptr &mem.TypeId) bool {
	slot := (u32(ty) * u32(2654435761)) & 4095
	if can_cache && !isnil(c.disc_type_cache) {
		ent := unsafe { &c.disc_type_cache[slot] }
		if ent.type_id == u32(ty) {
			if ent.any_a == 0 {
				return false
			}
			unsafe {
				mut dst := &mem.TypeId(ua_ptr)
				for di in 0 .. 6 {
					dst[di] = ent.ua[di]
				}
			}
			return true
		}
	}
	dseq0 := c.def_cycle_seq
	any_found := c.flow_extract_all_discriminants_into(ty, 0, ua_ptr)
	if can_cache && c.def_cycle_seq == dseq0 {
		if isnil(c.disc_type_cache) {
			c.disc_type_cache = mem.alloc_noscan_array[DiscTypeCacheEntry](4096)
		}
		unsafe {
			src := &mem.TypeId(ua_ptr)
			mut dst := &c.disc_type_cache[slot]
			dst.type_id = u32(ty)
			dst.any_a = if any_found { u8(1) } else { u8(0) }
			for di in 0 .. 6 {
				dst.ua[di] = src[di]
			}
		}
	}
	return any_found
}

@[direct_array_access; noinline]
fn (mut c Checker) flow_objects_disjoint_by_discriminant_slow(a mem.TypeId, b mem.TypeId, can_cache bool, pkey u64) bool {
	if !c.flow_disc_atoms_init {
		c.flow_discriminant_atom(0)
	}
	dseq0 := c.def_cycle_seq
	mut ua_arr := [6]mem.TypeId{}
	any_a := c.flow_extract_discriminants_cached(a, can_cache, unsafe { &ua_arr[0] })
	if !any_a {
		if can_cache && c.def_cycle_seq == dseq0 {
			c.disjoint_l1_put(pkey, false)
		}
		return false
	}
	mut ub_arr := [6]mem.TypeId{}
	any_b := c.flow_extract_discriminants_cached(b, can_cache, unsafe { &ub_arr[0] })
	mut disjoint := false
	if any_b {
		for di in 0 .. 6 {
			ua := ua_arr[di]
			ub := ub_arr[di]
			if ua == mem.nil_type_id || ub == mem.nil_type_id {
				continue
			}
			if ua != ub {
				uaf := c.store.flags(ua)
				ubf := c.store.flags(ub)
				if ((uaf | ubf) & (tf_enum_literal | tf_never | tf_any | tf_unknown)) == 0 {
					disjoint = true
					break
				}
			}
		}
	}
	if can_cache && c.def_cycle_seq == dseq0 {
		c.disjoint_l1_put(pkey, disjoint)
	}
	return disjoint
}

@[direct_array_access]
fn (mut c Checker) flow_types_definitely_disjoint_flat(a mem.TypeId, b mem.TypeId, depth int) bool {
	if a == mem.nil_type_id || b == mem.nil_type_id || a == b || depth > 2 {
		return false
	}
	af := c.store.flags(a)
	bf := c.store.flags(b)
	if c.types_definitely_disjoint_for_narrow(af, bf, a, b) {
		return true
	}
	if ((af | bf) & (tf_any | tf_unknown | tf_type_parameter | tf_union | tf_conditional | tf_indexed_access | tf_substitution)) != 0 {
		return false
	}
	has_inter := ((af | bf) & tf_intersection) != 0
	if !has_inter {
		if (af & tf_object) != 0 && (bf & tf_object) != 0 {
			return c.flow_objects_disjoint_by_discriminant(a, b)
		}
		return false
	}
	can_cache := depth <= 1 && has_inter && u32(a) < u32(0x7FFF_FFFF)
		&& u32(b) < u32(0x7FFF_FFFF) && c.resolving_declared_symbols.len == 0
		&& c.resolving_members.len == 0
	mut pkey := u64(0)
	if can_cache {
		lo := if u32(a) < u32(b) { u32(a) } else { u32(b) }
		hi := if u32(a) < u32(b) { u32(b) } else { u32(a) }
		pkey = (u64(lo) << 31) | u64(hi)
		cached := c.disjoint_l1_get(pkey)
		if cached != 0 {
			return cached == 2
		}
	}
	dseq0 := c.def_cycle_seq
	mut res := false
	if (af & tf_intersection) != 0 {
		td := c.store.get(a)
		tl_ptr := c.store.type_lists.view_ptr(td.scalar0, td.scalar1)
		for i in 0 .. td.scalar1 {
			m := if !isnil(tl_ptr) {
				mem.TypeId(unsafe { tl_ptr[i] })
			} else {
				c.store.type_list_at(td.scalar0 + i)
			}
			if c.flow_types_definitely_disjoint_flat(m, b, depth + 1) {
				res = true
				break
			}
		}
	}
	if !res && (bf & tf_intersection) != 0 {
		td := c.store.get(b)
		tl_ptr := c.store.type_lists.view_ptr(td.scalar0, td.scalar1)
		for i in 0 .. td.scalar1 {
			m := if !isnil(tl_ptr) {
				mem.TypeId(unsafe { tl_ptr[i] })
			} else {
				c.store.type_list_at(td.scalar0 + i)
			}
			if c.flow_types_definitely_disjoint_flat(a, m, depth + 1) {
				res = true
				break
			}
		}
	}
	if !res && (af & tf_object) != 0 && (bf & tf_object) != 0 {
		res = c.flow_objects_disjoint_by_discriminant(a, b)
	}
	if can_cache && c.def_cycle_seq == dseq0 {
		c.disjoint_l1_put(pkey, res)
	}
	return res
}

fn (mut c Checker) flow_types_definitely_disjoint(a mem.TypeId, b mem.TypeId) bool {
	if a == mem.nil_type_id || b == mem.nil_type_id || a == b {
		return false
	}
	af := c.store.flags(a)
	bf := c.store.flags(b)
	if (af & tf_union) == 0 && (bf & tf_union) != 0 {
		can_cache := u32(a) < u32(0x7FFF_FFFF) && u32(b) < u32(0x7FFF_FFFF)
			&& c.resolving_declared_symbols.len == 0 && c.resolving_members.len == 0
		mut pkey := u64(0)
		if can_cache {
			pkey = (u64(1) << 62) | (u64(u32(a)) << 31) | u64(u32(b))
			cached := c.disjoint_l1_get(pkey)
			if cached != 0 {
				return cached == 2
			}
		}
		dseq0 := c.def_cycle_seq
		bd := c.store.get(b)
		mut res := false
		if bd.scalar1 > 0 && bd.scalar1 <= 24 {
			res = true
			tl_ptr := c.store.type_lists.view_ptr(bd.scalar0, bd.scalar1)
			for i in 0 .. bd.scalar1 {
				bm := if !isnil(tl_ptr) {
					mem.TypeId(unsafe { tl_ptr[i] })
				} else {
					c.store.type_list_at(bd.scalar0 + i)
				}
				if !c.flow_types_definitely_disjoint_flat(a, bm, 0) {
					res = false
					break
				}
			}
		}
		if can_cache && c.def_cycle_seq == dseq0 {
			c.disjoint_l1_put(pkey, res)
		}
		return res
	}
	return c.flow_types_definitely_disjoint_flat(a, b, 0)
}

fn (mut c Checker) narrow_type_by_assignability(ty mem.TypeId, target mem.TypeId, assume_true bool) mem.TypeId {
	return c.narrow_type_by_assignability_depth(ty, target, assume_true, 0)
}

@[direct_array_access]
fn (mut c Checker) narrow_type_by_assignability_depth(ty mem.TypeId, target mem.TypeId, assume_true bool, depth int) mem.TypeId {
	if ty == mem.nil_type_id || target == mem.nil_type_id || depth > 8 {
		return ty
	}
	if ty == target {
		return if assume_true { ty } else { c.store.never_type }
	}
	tf0 := c.store.flags(ty)
	gf0 := c.store.flags(target)
	if (tf0 & tf_never) != 0 {
		return ty
	}
	if (gf0 & tf_never) != 0 {
		return if assume_true { c.store.never_type } else { ty }
	}
	if (tf0 & (tf_any | tf_unknown)) != 0 {
		return if assume_true { target } else { ty }
	}
	if (gf0 & tf_unknown) != 0 {
		return if assume_true { ty } else { c.store.never_type }
	}
	if c.store.kind(ty) == .type_reference {
		d_ref := c.store.get(ty)
		td_ref := c.store.get(d_ref.type0)
		if (td_ref.object_flags & of_alias_target) != 0 {
			exp := c.expand_deferred_alias_type_ref(ty)
			if exp != mem.nil_type_id && exp != ty {
				return c.narrow_type_by_assignability_depth(exp, target, assume_true,
					depth + 1)
			}
		}
	}
	can_cache := depth <= 2 && c.resolving_declared_symbols.len == 0
		&& c.resolving_members.len == 0 && u32(ty) < u32(0x3FFF_FFFF)
		&& u32(target) < u32(0x7FFF_FFFF)
	cache_key := if can_cache {
		(u64(1) << 63) | (if assume_true { u64(1) << 62 } else { u64(0) }) | (u64(u32(ty)) << 31) | u64(u32(target))
	} else {
		u64(0)
	}
	if can_cache {
		if cached := c.flow_assign_cache.get(cache_key) {
			return cached
		}
	}
	dseq0 := c.def_cycle_seq
	mut res := ty
	if (tf0 & tf_intersection) != 0 {
		td := c.store.get(ty)
		mut has_reducible := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			mf := c.store.flags(m)
			if (mf & (tf_union | tf_type_parameter | tf_any | tf_unknown)) != 0 {
				has_reducible = true
				break
			}
			if c.store.kind(m) == .type_reference {
				m_ref := c.store.get(m)
				m_td := c.store.get(m_ref.type0)
				if (m_td.object_flags & of_alias_target) != 0 {
					has_reducible = true
					break
				}
			}
		}
		if has_reducible {
			mut stack_p := [16]mem.TypeId{}
			mut sn := 0
			mut heap_p := if td.scalar1 > 16 {
				[]mem.TypeId{cap: int(td.scalar1)}
			} else {
				empty_view[mem.TypeId]()
			}
			mut changed := false
			mut got_never := false
			for i in 0 .. td.scalar1 {
				m := c.store.type_list_at(td.scalar0 + i)
				nm := c.narrow_type_by_assignability_depth(m, target, assume_true, depth + 1)
				if (c.store.flags(nm) & tf_never) != 0 {
					got_never = true
					break
				}
				if nm != m {
					changed = true
				}
				if td.scalar1 <= 16 {
					stack_p[sn] = nm
					sn++
				} else {
					heap_p << nm
				}
			}
			if got_never {
				if td.scalar1 > 16 {
					unsafe {
						heap_p.free()
					}
				}
				res = c.store.never_type
			} else {
				res = c.finish_flow_inter(unsafe { &stack_p[0] }, sn, mut heap_p,
					td.scalar1 > 16, ty, changed)
			}
		} else if assume_true {
			if c.flow_types_definitely_disjoint(ty, target) {
				res = c.store.never_type
			} else if c.is_type_assignable_to(ty, target) {
				res = ty
			} else if c.is_type_assignable_to(target, ty) {
				res = target
			} else if c.is_type_comparable_to(ty, target) {
				res = c.flow_inter_pair(ty, target)
			} else {
				res = c.store.never_type
			}
		} else {
			if c.is_type_assignable_to(ty, target) {
				res = c.store.never_type
			} else {
				res = ty
			}
		}
		if can_cache && c.def_cycle_seq == dseq0 {
			c.flow_assign_cache.set(cache_key, res)
		}
		return res
	}
	if (tf0 & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			narrowed := c.narrow_type_by_assignability_depth(con, target, assume_true,
				depth + 1)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				res = narrowed
			} else if narrowed != con {
				res = c.flow_inter_pair(ty, narrowed)
			} else {
				res = ty
			}
		} else {
			res = if assume_true { c.flow_inter_pair(ty, target) } else { ty }
		}
		if can_cache && c.def_cycle_seq == dseq0 {
			c.flow_assign_cache.set(cache_key, res)
		}
		return res
	}
	if (tf0 & tf_union) != 0 {
		td := c.store.get(ty)
		is_target_union := (gf0 & tf_union) != 0
		mut target_bloom := [4]u64{}
		mut target_slice := empty_view[mem.TypeId]()
		if is_target_union {
			gtd := c.store.get(target)
			target_slice = c.store.type_list_slice(gtd.scalar0, gtd.scalar1)
			for gm in target_slice {
				target_bloom[(u32(gm) >> 6) & 3] |= u64(1) << (u32(gm) & 63)
			}
		}
		mut stack_k := [16]mem.TypeId{}
		mut kn := 0
		mut heap_k := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		mut same_as_ty := true
		mut has_instantiable := false
		mut kept_target := false
		// Align union narrowing with typescript-go getNarrowedTypeWorker (flow.go:886-953):
		// match directly related constituents by strict-subtype/subtype first, return immediately
		// when non-never, and only intersect instantiable constituents as a fallback.
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			mf := c.store.flags(m)
			orig_m := m
			mut exp_m := m
			mut exp_mf := mf
			if c.store.kind(exp_m) == .type_reference {
				if (c.store.get(c.store.get(exp_m).type0).object_flags & of_alias_target) != 0 {
					expanded := c.expand_deferred_alias_type_ref(exp_m)
					if expanded != mem.nil_type_id && expanded != exp_m {
						exp_m = expanded
						exp_mf = c.store.flags(exp_m)
					}
				}
			}
			mut in_target_union := false
			if is_target_union
				&& (target_bloom[(u32(orig_m) >> 6) & 3] & (u64(1) << (u32(orig_m) & 63))) != 0 {
				for gm in target_slice {
					if gm == orig_m {
						in_target_union = true
						break
					}
				}
			}
			mut nm := mem.nil_type_id
			if (exp_mf & tf_union) != 0 {
				sub := c.narrow_type_by_assignability_depth(exp_m, target, assume_true,
					depth + 1)
				if (c.store.flags(sub) & tf_never) == 0 {
					nm = sub
				}
			} else if assume_true {
				if c.flow_maybe_instantiable(exp_m) {
					has_instantiable = true
				}
				if orig_m == target || exp_m == target || in_target_union {
					nm = orig_m
					if orig_m == target || exp_m == target {
						kept_target = true
					}
				} else if (exp_mf & (tf_any | tf_unknown)) != 0 {
					nm = target
					kept_target = true
				} else if !c.flow_types_definitely_disjoint(exp_m, target) {
					if c.is_flow_strict_or_subtype(exp_m, target) {
						nm = if (exp_mf & (tf_object | tf_intersection)) != 0 {
							c.refine_mutually_assignable_narrowing(orig_m, target)
						} else {
							orig_m
						}
					} else if c.is_flow_strict_or_subtype(target, exp_m) {
						nm = target
						kept_target = true
					}
				}
			} else {
				if orig_m == target || exp_m == target || in_target_union {
					// eliminated
				} else if c.flow_types_definitely_disjoint(exp_m, target)
					|| !c.is_type_assignable_to(exp_m, target) {
					nm = orig_m
				}
			}
			if nm == mem.nil_type_id {
				same_as_ty = false
				continue
			}
			if nm != orig_m {
				same_as_ty = false
			}
			if td.scalar1 <= 16 {
				stack_k[kn] = nm
				kn++
			} else {
				heap_k << nm
			}
		}
		mut total_k := if td.scalar1 <= 16 { kn } else { heap_k.len }
		if assume_true && kept_target && total_k > 1
			&& (c.store.flags(target) & (tf_any | tf_unknown)) == 0 {
			if td.scalar1 <= 16 {
				mut w := 0
				for ri in 0 .. kn {
					km := stack_k[ri]
					if km != target && !c.flow_maybe_instantiable(km)
						&& c.is_flow_strict_or_subtype(km, target) {
						same_as_ty = false
						continue
					}
					stack_k[w] = km
					w++
				}
				kn = w
				total_k = w
			} else {
				mut w := 0
				for ri in 0 .. heap_k.len {
					km := heap_k[ri]
					if km != target && !c.flow_maybe_instantiable(km)
						&& c.is_flow_strict_or_subtype(km, target) {
						same_as_ty = false
						continue
					}
					heap_k[w] = km
					w++
				}
				unsafe {
					heap_k.len = w
				}
				total_k = w
			}
		}
		if total_k == 0 && assume_true && has_instantiable {
			for i in 0 .. td.scalar1 {
				m := c.store.type_list_at(td.scalar0 + i)
				if c.flow_maybe_instantiable(m) {
					con := c.get_base_constraint_of_type(m)
					if con == mem.nil_type_id || con == m || c.is_type_subtype_of(target, con) {
						sub := c.flow_inter_pair(m, target)
						if (c.store.flags(sub) & tf_never) == 0 {
							if td.scalar1 <= 16 {
								stack_k[kn] = sub
								kn++
							} else {
								heap_k << sub
							}
						}
					}
				}
			}
			total_k = if td.scalar1 <= 16 { kn } else { heap_k.len }
		}
		if total_k == 0 {
			if td.scalar1 > 16 {
				unsafe {
					heap_k.free()
				}
			}
			if assume_true {
				if c.flow_types_definitely_disjoint(ty, target) {
					res = c.store.never_type
				} else if c.is_type_subtype_of(target, ty) {
					res = target
				} else if c.is_type_assignable_to(ty, target) {
					res = ty
				} else if c.is_type_assignable_to(target, ty) {
					res = target
				} else {
					res = c.flow_inter_pair(ty, target)
				}
			} else {
				res = c.store.never_type
			}
		} else if same_as_ty && total_k == int(td.scalar1) {
			if td.scalar1 > 16 {
				unsafe {
					heap_k.free()
				}
			}
			res = ty
		} else {
			res = c.finish_flow_union(unsafe { &stack_k[0] }, kn, mut heap_k,
				td.scalar1 > 16)
		}
		if can_cache && c.def_cycle_seq == dseq0 {
			c.flow_assign_cache.set(cache_key, res)
		}
		return res
	}
	if assume_true {
		if c.flow_types_definitely_disjoint(ty, target) {
			res = c.store.never_type
		} else if c.is_type_assignable_to(ty, target) {
			res = c.refine_mutually_assignable_narrowing(ty, target)
		} else if c.is_type_assignable_to(target, ty) {
			res = target
		} else {
			res = c.flow_inter_pair(ty, target)
		}
	} else {
		if c.flow_types_definitely_disjoint(ty, target) {
			res = ty
		} else if c.is_type_assignable_to(ty, target) {
			res = c.store.never_type
		} else {
			res = ty
		}
	}
	if can_cache && c.def_cycle_seq == dseq0 {
		c.flow_assign_cache.set(cache_key, res)
	}
	return res
}

fn (mut c Checker) is_flow_strict_or_subtype(source mem.TypeId, target mem.TypeId) bool {
	if c.is_type_strict_subtype_of(source, target) {
		return true
	}
	sf := c.store.flags(source)
	// relater.v treats `any` as `.subtype` of non-`any` (unlike typescript-go relater.go:260).
	// Do not let `any` or `any`-constrained instantiables (e.g. `TRoot["ctx"]`) short-circuit Pass 1.
	if (sf & tf_any) != 0 {
		return false
	}
	if (sf & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
		con := c.get_base_constraint_of_type(source)
		if con != mem.nil_type_id && (c.store.flags(con) & tf_any) != 0 {
			return false
		}
	}
	return c.is_type_subtype_of(source, target)
}

fn (c &Checker) flow_maybe_instantiable(ty mem.TypeId) bool {
	f := c.store.flags(ty)
	if (f & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
		return true
	}
	if (f & tf_intersection) != 0 {
		td := c.store.get(ty)
		for i in 0 .. td.scalar1 {
			mf := c.store.flags(c.store.type_list_at(td.scalar0 + i))
			if (mf & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) refine_mutually_assignable_narrowing(m mem.TypeId, target mem.TypeId) mem.TypeId {
	if m == target {
		return m
	}
	mf := c.store.flags(m)
	tf := c.store.flags(target)
	if (mf & (tf_object | tf_intersection)) == 0 || (tf & (tf_object | tf_intersection)) == 0 {
		return m
	}
	if !c.is_type_assignable_to(target, m) {
		return m
	}
	m_rm := c.resolve_structured_type_members(m)
	t_rm := c.resolve_structured_type_members(target)
	if t_rm.props_len > m_rm.props_len && m_rm.call_sigs_len == 0 && t_rm.call_sigs_len == 0
		&& m_rm.ctor_sigs_len == 0 && t_rm.ctor_sigs_len == 0 {
		for pi in 0 .. m_rm.props_len {
			mp := c.store.prop_at(m_rm.props_start + pi)
			if c.store.find_property_in_members(t_rm, mp.name_atom) == none {
				return m
			}
		}
		return target
	}
	return m
}

pub fn (mut c Checker) remove_falsy_types(ty mem.TypeId) mem.TypeId {
	f := c.store.flags(ty)
	if (f & tf_intersection) != 0 {
		td := c.store.get(ty)
		mut s_parts := [16]mem.TypeId{}
		mut sn := 0
		mut h_parts := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		mut changed := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			rm := c.remove_falsy_types(m)
			if (c.store.flags(rm) & tf_never) != 0 {
				if td.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return c.store.never_type
			}
			if rm != m {
				changed = true
			}
			if td.scalar1 <= 16 {
				s_parts[sn] = rm
				sn++
			} else {
				h_parts << rm
			}
		}
		return c.finish_flow_inter(unsafe { &s_parts[0] }, sn, mut h_parts, td.scalar1 > 16,
			ty, changed)
	}
	if (f & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			narrowed := c.remove_falsy_types(con)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				return narrowed
			}
			if narrowed != con {
				return c.flow_inter_pair(ty, narrowed)
			}
		}
		return ty
	}
	if (f & tf_union) != 0 {
		td := c.store.get(ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			rm := c.remove_falsy_types(m)
			if (c.store.flags(rm) & tf_never) == 0 {
				if td.scalar1 <= 16 {
					s_kept[kn] = rm
					kn++
				} else {
					h_kept << rm
				}
			}
		}
		return c.finish_flow_union(unsafe { &s_kept[0] }, kn, mut h_kept, td.scalar1 > 16)
	}
	if (f & tf_unknown) != 0 {
		return c.store.empty_object_type
	}
	if (f & (tf_undefined | tf_null | tf_void)) != 0 {
		return c.store.never_type
	}
	d := c.store.get(ty)
	if d.kind == .literal {
		is_falsy := match d.literal_kind {
			.string { c.atom_text(mem.AtomId(d.scalar0)) == '' }
			.number { d.f64_val() == 0.0 }
			.boolean { d.scalar0 == 0 }
			.big_int { c.atom_text(mem.AtomId(d.scalar0)) == '0' }
			else { false }
		}
		if is_falsy {
			return c.store.never_type
		}
	}
	return ty
}

pub fn (mut c Checker) narrow_to_falsy_types(ty mem.TypeId) mem.TypeId {
	f := c.store.flags(ty)
	if (f & tf_intersection) != 0 {
		td := c.store.get(ty)
		mut s_parts := [16]mem.TypeId{}
		mut sn := 0
		mut h_parts := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		mut changed := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			nm := c.narrow_to_falsy_types(m)
			if (c.store.flags(nm) & tf_never) != 0 {
				if td.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return c.store.never_type
			}
			if nm != m {
				changed = true
			}
			if td.scalar1 <= 16 {
				s_parts[sn] = nm
				sn++
			} else {
				h_parts << nm
			}
		}
		return c.finish_flow_inter(unsafe { &s_parts[0] }, sn, mut h_parts, td.scalar1 > 16,
			ty, changed)
	}
	if (f & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			narrowed := c.narrow_to_falsy_types(con)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				return narrowed
			}
			if narrowed != con {
				return c.flow_inter_pair(ty, narrowed)
			}
		}
		return ty
	}
	if (f & tf_union) != 0 {
		td := c.store.get(ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			nm := c.narrow_to_falsy_types(m)
			if (c.store.flags(nm) & tf_never) == 0 {
				if td.scalar1 <= 16 {
					s_kept[kn] = nm
					kn++
				} else {
					h_kept << nm
				}
			}
		}
		return c.finish_flow_union(unsafe { &s_kept[0] }, kn, mut h_kept, td.scalar1 > 16)
	}
	if (f & (tf_undefined | tf_null | tf_void)) != 0 {
		return ty
	}
	d := c.store.get(ty)
	if d.kind == .literal {
		is_falsy := match d.literal_kind {
			.string { c.atom_text(mem.AtomId(d.scalar0)) == '' }
			.number { d.f64_val() == 0.0 }
			.boolean { d.scalar0 == 0 }
			.big_int { c.atom_text(mem.AtomId(d.scalar0)) == '0' }
			else { false }
		}
		return if is_falsy { ty } else { c.store.never_type }
	}
	if (f & tf_string) != 0 {
		return c.store.get_string_literal_type('', false)
	}
	if (f & tf_number) != 0 {
		return c.store.get_number_literal_type(0.0, false)
	}
	if (f & tf_boolean) != 0 {
		return c.store.regular_false_type
	}
	return c.store.never_type
}

pub fn (mut c Checker) get_non_nullable_type(ty mem.TypeId) mem.TypeId {
	return c.get_non_nullable_type_depth(ty, 0)
}

fn (mut c Checker) get_non_nullable_type_depth(ty mem.TypeId, depth int) mem.TypeId {
	if depth > 16 || ty == mem.nil_type_id {
		return ty
	}
	f := c.store.flags(ty)
	if (f & tf_intersection) != 0 {
		td := c.store.get(ty)
		mut has_empty_obj := false
		for i in 0 .. td.scalar1 {
			if c.store.type_list_at(td.scalar0 + i) == c.store.empty_object_type {
				has_empty_obj = true
				break
			}
		}
		mut s_parts := [16]mem.TypeId{}
		mut sn := 0
		mut h_parts := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		mut changed := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			nm := if has_empty_obj && (c.store.flags(m) & tf_type_parameter) != 0 {
				m
			} else {
				c.get_non_nullable_type_depth(m, depth + 1)
			}
			if (c.store.flags(nm) & tf_never) != 0 {
				if td.scalar1 > 16 {
					unsafe {
						h_parts.free()
					}
				}
				return c.store.never_type
			}
			if nm != m {
				changed = true
			}
			if td.scalar1 <= 16 {
				s_parts[sn] = nm
				sn++
			} else {
				h_parts << nm
			}
		}
		return c.finish_flow_inter(unsafe { &s_parts[0] }, sn, mut h_parts, td.scalar1 > 16,
			ty, changed)
	}
	if (f & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			narrowed := c.get_non_nullable_type_depth(con, depth + 1)
			if (c.store.flags(narrowed) & tf_never) != 0 {
				return narrowed
			}
			if narrowed != con {
				rhs := if (c.store.flags(narrowed) & tf_union) != 0 {
					c.store.empty_object_type
				} else {
					narrowed
				}
				return c.flow_inter_pair(ty, rhs)
			}
		}
		return ty
	}
	if (f & tf_union) != 0 {
		td := c.store.get(ty)
		n := int(td.scalar1)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := empty_view[mem.TypeId]()
		mut dropped := false
		for i in 0 .. n {
			m := c.store.type_list_at(td.scalar0 + u32(i))
			if (c.store.flags(m) & (tf_undefined | tf_null | tf_void)) == 0 {
				if n <= 16 {
					s_kept[kn] = m
					kn++
				} else if dropped {
					h_kept << m
				}
			} else if !dropped {
				dropped = true
				if n > 16 {
					h_kept = []mem.TypeId{cap: n - 1}
					for j in 0 .. i {
						h_kept << c.store.type_list_at(td.scalar0 + u32(j))
					}
				}
			}
		}
		if !dropped {
			return ty
		}
		if n <= 16 {
			if kn == 0 {
				return c.store.never_type
			}
			if kn == 1 {
				return s_kept[0]
			}
			if kn == 2 {
				return c.store.get_union_type_pair(s_kept[0], s_kept[1])
			}
			return c.store.get_union_type_raw(ptr_view(unsafe { &s_kept[0] }, kn),
				mem.nil_type_id)
		}
		res := if h_kept.len == 0 {
			c.store.never_type
		} else if h_kept.len == 1 {
			h_kept[0]
		} else if h_kept.len == 2 {
			c.store.get_union_type_pair(h_kept[0], h_kept[1])
		} else {
			c.store.get_union_type_raw(h_kept, mem.nil_type_id)
		}
		unsafe {
			h_kept.free()
		}
		return res
	}
	if (f & (tf_undefined | tf_null)) != 0 {
		return c.store.never_type
	}
	return ty
}

fn (c &Checker) is_variable_requiring_definite_assignment(sym_id GlobalSymbolId, ref mem.NodeId) bool {
	if c.sf.is_declaration_file {
		return false
	}
	if ref != mem.nil_node_id && c.sf.kind(ref) != .identifier {
		return false
	}
	sym := c.env.get_symbol_compact(sym_id)
	if (sym.flags & binder.sym_variable) == 0 {
		return false
	}
	if sym.value_file != c.sf.file_id || sym.value_decl == mem.nil_node_id {
		return false
	}
	decl := sym.value_decl
	if c.sf.kind(decl) != .variable_declaration {
		return false
	}
	// Ambient declarations, `!` definite assignment assertions, and initialized variables don't need check
	if (binder.get_combined_modifier_flags(c.sf, decl) & ast.mf_ambient) != 0 {
		return false
	}
	if c.sf.tree.initializer_of(decl) != mem.nil_node_id {
		return false
	}
	if c.sf.tree.get_node_field_row(decl, &ast.slot_exclamation_token) != mem.nil_node_id {
		return false
	}
	if ref != mem.nil_node_id {
		mut cur_p := c.sf.tree.parent(ref)
		for cur_p != mem.nil_node_id && c.sf.kind(cur_p) == .parenthesized_expression {
			cur_p = c.sf.tree.parent(cur_p)
		}
		if cur_p != mem.nil_node_id && c.sf.kind(cur_p) == .non_null_expression {
			return false
		}
	}
	// Skip `for..of` / `for..in` loop variables and parameters
	parent := c.sf.tree.parent(decl)
	if parent != mem.nil_node_id {
		gp := c.sf.tree.parent(parent)
		if gp != mem.nil_node_id && (c.sf.kind(gp) == .for_in_statement || c.sf.kind(gp) == .for_of_statement) {
			return false
		}
	}
	// Only check inside the same function/module scope where declared and after declaration pos
	if c.sf.pos(ref) < c.sf.pos(decl) {
		return false
	}
	if c.get_var_assign_container(ref) != c.get_var_assign_container(decl) {
		return false
	}
	return true
}

fn (c &Checker) get_var_assign_container(node mem.NodeId) mem.NodeId {
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if ast.is_function_like_kind(k) || k == .class_static_block_declaration
			|| k == .module_block || k == .module_declaration
			|| k == .property_declaration || k == .source_file {
			return cur
		}
		cur = c.sf.tree.parent(cur)
	}
	return mem.nil_node_id
}

fn (mut c Checker) is_definitely_assigned_at_flow(flow_id mem.FlowId, sym_id GlobalSymbolId, depth int) bool {
	if flow_id == mem.nil_flow_id || depth > 128 {
		return true
	}
	if c.flow_seen_scratch.contains(u64(flow_id)) {
		return true
	}
	c.flow_seen_scratch.set(u64(flow_id), 1)
	f := c.bf.get_flow(flow_id)
	if (f.flags & binder.flow_unreachable) != 0 {
		return true
	}
	if (f.flags & binder.flow_start) != 0 {
		return false
	}
	if (f.flags & binder.flow_assignment) != 0 && f.node != mem.nil_node_id {
		fk := c.sf.kind(f.node)
		if fk == .binary_expression {
			left := c.sf.tree.get_node_field_row(f.node, &ast.slot_left)
			if c.get_resolved_symbol(left) == sym_id {
				return true
			}
		} else if fk == .variable_declaration || fk == .binding_element {
			if c.get_resolved_symbol(c.sf.tree.name_of(f.node)) == sym_id {
				return true
			}
		} else if fk == .identifier || fk == .property_access_expression
			|| fk == .element_access_expression {
			if c.get_resolved_symbol(f.node) == sym_id {
				return true
			}
		}
	}
	if (f.flags & binder.flow_reduce_label) != 0 {
		red_len := c.bf.flows.reduce_antecedent_len(flow_id)
		if red_len == 0 {
			return c.is_definitely_assigned_at_flow(f.antecedent, sym_id, depth + 1)
		}
		for i := 0; i < red_len; i++ {
			ant := c.bf.flows.reduce_antecedent_at(flow_id, i)
			if !c.is_definitely_assigned_at_flow(ant, sym_id, depth + 1) {
				return false
			}
		}
		return true
	}
	if (f.flags & binder.flow_label) != 0 {
		ant_len := c.bf.flows.antecedent_len(flow_id)
		if ant_len == 0 {
			return false
		}
		for i := 0; i < ant_len; i++ {
			ant := c.bf.flows.antecedent_at(flow_id, i)
			if !c.is_definitely_assigned_at_flow(ant, sym_id, depth + 1) {
				return false
			}
		}
		return true
	}
	if (f.flags & binder.flow_switch_clause) != 0 && f.clause_start == f.clause_end
		&& f.switch_statement != mem.nil_node_id {
		if c.is_definitely_assigned_at_flow(f.antecedent, sym_id, depth + 1) {
			return true
		}
		sw_expr := c.sf.tree.expression_of(f.switch_statement)
		case_block := c.sf.tree.get_node_field_row(f.switch_statement, &ast.slot_case_block)
		if sw_expr != mem.nil_node_id && case_block != mem.nil_node_id {
			sw_ty := c.check_expression(sw_expr)
			if (c.store.flags(sw_ty) & (tf_any | tf_unknown)) == 0 {
				clauses := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(case_block,
					&ast.slot_clauses))
				mut rem := sw_ty
				for cl in clauses {
					if c.sf.kind(cl) == .case_clause {
						c_expr := c.sf.tree.expression_of(cl)
						if c_expr != mem.nil_node_id {
							c_ty := c.check_expression(c_expr)
							rem = c.narrow_type_by_value_equality(rem, c_ty, false, true)
						}
					}
				}
				if (c.store.flags(rem) & tf_never) != 0 {
					return true
				}
			}
		}
		return false
	}
	return c.is_definitely_assigned_at_flow(f.antecedent, sym_id, depth + 1)
}

pub fn (mut c Checker) is_flow_reachable(flow_id mem.FlowId) bool {
	if flow_id == mem.nil_flow_id || isnil(c.bf) {
		return true
	}
	c.flow_seen_scratch.clear()
	return c.is_flow_reachable_worker(flow_id, 0)
}

fn (mut c Checker) is_flow_reachable_worker(flow_id mem.FlowId, depth int) bool {
	if flow_id == mem.nil_flow_id || depth > 128 {
		return true
	}
	if c.flow_seen_scratch.contains(u64(flow_id)) {
		return false
	}
	c.flow_seen_scratch.set(u64(flow_id), 1)
	f := c.bf.get_flow(flow_id)
	if (f.flags & binder.flow_unreachable) != 0 {
		return false
	}
	if (f.flags & binder.flow_start) != 0 {
		return true
	}
	if (f.flags & binder.flow_reduce_label) != 0 {
		red_len := c.bf.flows.reduce_antecedent_len(flow_id)
		if red_len == 0 {
			return c.is_flow_reachable_worker(f.antecedent, depth + 1)
		}
		for i := 0; i < red_len; i++ {
			ant := c.bf.flows.reduce_antecedent_at(flow_id, i)
			if c.is_flow_reachable_worker(ant, depth + 1) {
				return true
			}
		}
		return false
	}
	if (f.flags & binder.flow_label) != 0 {
		ant_len := c.bf.flows.antecedent_len(flow_id)
		if ant_len == 0 {
			return false
		}
		for i := 0; i < ant_len; i++ {
			ant := c.bf.flows.antecedent_at(flow_id, i)
			if c.is_flow_reachable_worker(ant, depth + 1) {
				return true
			}
		}
		return false
	}
	if (f.flags & binder.flow_switch_clause) != 0 && f.clause_start == f.clause_end
		&& f.switch_statement != mem.nil_node_id {
		if !c.is_flow_reachable_worker(f.antecedent, depth + 1) {
			return false
		}
		// Check whether implicit post-switch fallthrough is exhaustive (narrows switch expr to never)
		sw_expr := c.sf.tree.expression_of(f.switch_statement)
		case_block := c.sf.tree.get_node_field_row(f.switch_statement, &ast.slot_case_block)
		if sw_expr != mem.nil_node_id && case_block != mem.nil_node_id {
			sw_ty := c.check_expression(sw_expr)
			if (c.store.flags(sw_ty) & (tf_any | tf_unknown)) == 0 {
				clauses := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(case_block, &ast.slot_clauses))
				mut rem := sw_ty
				for cl in clauses {
					ck := c.sf.kind(cl)
					if ck == .default_clause {
						return false
					}
					if ck == .case_clause {
						c_expr := c.sf.tree.expression_of(cl)
						if c_expr != mem.nil_node_id {
							c_ty := c.check_expression(c_expr)
							rem = c.narrow_type_by_value_equality(rem, c_ty, false, true)
						}
					}
				}
				if (c.store.flags(rem) & tf_never) != 0 {
					return false
				}
			}
		}
		return true
	}
	if (f.flags & binder.flow_call) != 0 && f.node != mem.nil_node_id {
		call_sig := c.resolved_call_sigs.get_or_default(node_key(c.sf.file_id, f.node),
			mem.nil_signature_id)
		if call_sig != mem.nil_signature_id {
			ret_ty := c.get_sig_ret_type(call_sig)
			if ret_ty != mem.nil_type_id && (c.store.flags(ret_ty) & tf_never) != 0 {
				return false
			}
		}
	}
	return c.is_flow_reachable_worker(f.antecedent, depth + 1)
}

fn (c &Checker) classify_assignment_context(assign_node mem.NodeId, decl_container mem.NodeId) u64 {
	mut bits := u64(0)
	mut cur := c.sf.tree.parent(assign_node)
	for cur != mem.nil_node_id && cur != decl_container {
		k := c.sf.kind(cur)
		if k == .arrow_function || k == .function_expression || k == .function_declaration
			|| k == .method_declaration || k == .get_accessor || k == .set_accessor
			|| k == .constructor {
			bits |= u64(1) << 63
			break
		}
		if k == .while_statement || k == .do_statement || k == .for_statement
			|| k == .for_in_statement || k == .for_of_statement {
			bits |= u64(1) << 62
		}
		if k == .source_file {
			break
		}
		cur = c.sf.tree.parent(cur)
	}
	return bits
}

@[inline]
fn (mut c Checker) get_sym_flow_meta(sym_id GlobalSymbolId) DeclContCacheEntry {
	if sym_id == nil_global_symbol_id {
		return DeclContCacheEntry{}
	}
	cidx := ((u32(sym_id) * u32(0x9e37_79b1)) >> 24) & 255
	slot := unsafe { &c.decl_cont_cache[cidx] }
	if slot.sym == sym_id && slot.file_idx == c.file_idx && slot.meta_valid {
		return *slot
	}
	return c.get_sym_flow_meta_slow(sym_id, cidx)
}

@[direct_array_access; noinline]
fn (mut c Checker) get_sym_flow_meta_slow(sym_id GlobalSymbolId, cidx u32) DeclContCacheEntry {
	slot := unsafe { &c.decl_cont_cache[cidx] }
	mut res_container := mem.nil_node_id
	mut has_container := slot.sym == sym_id && slot.file_idx == c.file_idx
	if has_container {
		res_container = slot.container
	}
	cs := c.env.get_symbol_compact(sym_id)
	is_var := (cs.flags & binder.sym_variable) != 0
	maybe_def_assign := (cs.flags & binder.sym_needs_def_assign) != 0
	mut is_destr := false
	mut decl0_node := mem.nil_node_id
	mut decl0_in_file := false
	if cs.value_file == c.sf.file_id && cs.value_decl != mem.nil_node_id {
		if is_var && cs.decl_len == 1 && c.sf.kind(cs.value_decl) == .binding_element {
			is_destr = true
		}
		if cs.decl_len == 1 {
			decl0_node = cs.value_decl
			decl0_in_file = true
		}
	}
	if !has_container || (!decl0_in_file && is_var && cs.decl_len == 1
		&& cs.value_file == mem.nil_file_id) {
		mut has_d0 := false
		mut d0 := SymbolDecl{}
		if d_first := c.env.symbol_decl_first(sym_id) {
			has_d0 = true
			d0 = d_first
		}
		if cs.decl_len == 1 && has_d0 && d0.file_id == c.sf.file_id && is_var
			&& c.sf.kind(d0.node) == .binding_element {
			is_destr = true
		}
		if !has_container {
			dnode := if decl0_in_file {
				decl0_node
			} else if has_d0 && d0.file_id == c.sf.file_id {
				d0.node
			} else {
				mem.nil_node_id
			}
			if dnode != mem.nil_node_id {
				mut cur := c.sf.tree.parent(dnode)
				for cur != mem.nil_node_id {
					k := c.sf.kind(cur)
					if k == .arrow_function || k == .function_expression
						|| k == .function_declaration || k == .method_declaration
						|| k == .get_accessor || k == .set_accessor || k == .constructor
						|| k == .source_file {
						res_container = cur
						break
					}
					cur = c.sf.tree.parent(cur)
				}
			}
		}
	} else if !has_container && decl0_in_file {
		mut cur := c.sf.tree.parent(decl0_node)
		for cur != mem.nil_node_id {
			k := c.sf.kind(cur)
			if k == .arrow_function || k == .function_expression || k == .function_declaration
				|| k == .method_declaration || k == .get_accessor || k == .set_accessor
				|| k == .constructor || k == .source_file {
				res_container = cur
				break
			}
			cur = c.sf.tree.parent(cur)
		}
	}
	entry := DeclContCacheEntry{
		sym:              sym_id
		file_idx:         c.file_idx
		container:        res_container
		is_destructured:  is_destr
		maybe_def_assign: maybe_def_assign
		meta_valid:       true
	}
	unsafe {
		c.decl_cont_cache[cidx] = entry
	}
	return entry
}

fn (mut c Checker) symbol_decl_container(sym_id GlobalSymbolId) mem.NodeId {
	if sym_id == nil_global_symbol_id {
		return mem.nil_node_id
	}
	cidx := ((u32(sym_id) * u32(0x9e37_79b1)) >> 24) & 255
	slot := unsafe { &c.decl_cont_cache[cidx] }
	if slot.sym == sym_id && slot.file_idx == c.file_idx {
		return slot.container
	}
	mut res := mem.nil_node_id
	if d0 := c.env.symbol_decl_first(sym_id) {
		if d0.file_id == c.sf.file_id {
			mut cur := c.sf.tree.parent(d0.node)
			for cur != mem.nil_node_id {
				k := c.sf.kind(cur)
				if k == .arrow_function || k == .function_expression || k == .function_declaration
					|| k == .method_declaration || k == .get_accessor || k == .set_accessor
					|| k == .constructor || k == .source_file {
					res = cur
					break
				}
				cur = c.sf.tree.parent(cur)
			}
		}
	}
	unsafe {
		mut mslot := &c.decl_cont_cache[cidx]
		mslot.sym = sym_id
		mslot.file_idx = c.file_idx
		mslot.container = res
		mslot.meta_valid = false
	}
	return res
}

fn (c &Checker) is_node_inside_loop(node mem.NodeId) bool {
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .while_statement || k == .do_statement || k == .for_statement
			|| k == .for_in_statement || k == .for_of_statement {
			return true
		}
		if k == .source_file {
			break
		}
		cur = c.sf.tree.parent(cur)
	}
	return false
}

fn (mut c Checker) record_reassigned_sym(sym_id GlobalSymbolId, assign_node mem.NodeId) {
	if sym_id == nil_global_symbol_id || assign_node == mem.nil_node_id {
		return
	}
	decl_container := c.symbol_decl_container(sym_id)
	ctx_bits := c.classify_assignment_context(assign_node, decl_container)
	end_pos := u64(u32(c.sf.tree.end(assign_node)))
	if prev := c.reassigned_flow_syms.get(u64(sym_id)) {
		prev_pos := prev & u64(0xffff_ffff)
		max_pos := if end_pos > prev_pos { end_pos } else { prev_pos }
		c.reassigned_flow_syms.set(u64(sym_id), (prev & u64(0xffff_ffff_0000_0000)) | ctx_bits | max_pos)
	} else {
		c.reassigned_flow_syms.set(u64(sym_id), ctx_bits | end_pos)
	}
}

fn (mut c Checker) ensure_reassigned_flow_syms() {
	if c.reassigned_flow_file != c.file_idx {
		c.reassigned_flow_syms.clear()
		c.reassigned_flow_file = c.file_idx
		for i in 1 .. c.bf.flows.nodes.len {
			fn_data := &c.bf.flows.nodes[i]
			if (fn_data.flags & binder.flow_assignment) == 0 || fn_data.node == mem.nil_node_id {
				continue
			}
			fk := c.sf.kind(fn_data.node)
			if fk == .binary_expression {
				left := c.sf.tree.get_node_field_row(fn_data.node, &ast.slot_left)
				c.record_reassigned_sym(c.get_resolved_symbol(left), fn_data.node)
			} else if fk == .prefix_unary_expression || fk == .postfix_unary_expression {
				op := c.sf.tree.expression_of(fn_data.node)
				c.record_reassigned_sym(c.get_resolved_symbol(op), fn_data.node)
			} else if fk == .identifier {
				p := binder.walk_up_parenthesized_expressions(c.sf, c.sf.tree.parent(fn_data.node))
				pk := if p != mem.nil_node_id { c.sf.kind(p) } else { ast.SyntaxKind.unknown }
				if pk == .binary_expression || pk == .prefix_unary_expression
					|| pk == .postfix_unary_expression || pk == .for_in_statement
					|| pk == .for_of_statement {
					c.record_reassigned_sym(c.get_resolved_symbol(fn_data.node), p)
				}
			}
		}
	}
}

fn (mut c Checker) is_symbol_reassigned_for_closure(sym_id GlobalSymbolId, fn_node mem.NodeId) bool {
	if sym_id == nil_global_symbol_id || isnil(c.bf) || isnil(c.sf) {
		return true
	}
	c.ensure_reassigned_flow_syms()
	if entry := c.reassigned_flow_syms.get(u64(sym_id)) {
		if (entry & (u64(1) << 63)) != 0 {
			return true
		}
		if (entry & (u64(1) << 62)) != 0 && c.is_node_inside_loop(fn_node) {
			return true
		}
		max_end := u32(entry & u64(0xffff_ffff))
		fn_pos := u32(c.sf.tree.pos(fn_node))
		return max_end > fn_pos
	}
	return false
}

fn (c &Checker) find_outer_flow_for_closure(fn_node mem.NodeId, start_flow_id mem.FlowId) mem.FlowId {
	mut cur := fn_node
	for _ in 0 .. 6 {
		p := c.sf.tree.parent(cur)
		if p == mem.nil_node_id {
			break
		}
		pf := c.bf.flow_of(p)
		if pf != mem.nil_flow_id && pf != start_flow_id {
			return pf
		}
		pk := c.sf.kind(p)
		if pk == .call_expression || pk == .new_expression {
			mut callee := c.sf.tree.expression_of(p)
			for _ in 0 .. 6 {
				if callee == mem.nil_node_id {
					break
				}
				cf := c.bf.flow_of(callee)
				if cf != mem.nil_flow_id && cf != start_flow_id {
					return cf
				}
				ck := c.sf.kind(callee)
				if ck == .property_access_expression {
					pn := c.sf.tree.name_of(callee)
					if pn != mem.nil_node_id {
						pf2 := c.bf.flow_of(pn)
						if pf2 != mem.nil_flow_id && pf2 != start_flow_id {
							return pf2
						}
					}
					callee = c.sf.tree.expression_of(callee)
				} else if ck == .element_access_expression || ck == .call_expression {
					callee = c.sf.tree.expression_of(callee)
				} else {
					break
				}
			}
		} else if pk == .if_statement {
			cond_n := c.sf.tree.expression_of(p)
			then_n := c.sf.tree.get_node_field_row(p, &ast.slot_then_statement)
			else_n := c.sf.tree.get_node_field_row(p, &ast.slot_else_statement)
			if cond_n != mem.nil_node_id && (cur == then_n || cur == else_n) {
				want_true := cur == then_n
				for fi := int(start_flow_id) - 1; fi >= 1; fi-- {
					fn_i := c.bf.flows.nodes[fi]
					if (fn_i.flags & binder.flow_condition) != 0 && fn_i.node == cond_n
						&& ((fn_i.flags & binder.flow_true_condition) != 0) == want_true {
						return mem.FlowId(fi)
					}
				}
			}
		} else if pk == .function_declaration || pk == .function_expression
			|| pk == .arrow_function || pk == .method_declaration || pk == .source_file {
			break
		}
		cur = p
	}
	return mem.nil_flow_id
}

@[noinline]
fn (mut c Checker) maybe_report_evolving_implicit_any(sym_id GlobalSymbolId, reference mem.NodeId, eff_res mem.TypeId) {
	if sym_id == nil_global_symbol_id || eff_res != c.store.any_type || reference == mem.nil_node_id
		|| c.sf.kind(reference) != .identifier {
		return
	}
	sym := c.env.get_symbol_compact(sym_id)
	if (sym.flags & binder.sym_variable) == 0 || sym.value_file != c.sf.file_id
		|| sym.value_decl == mem.nil_node_id {
		return
	}
	decl := sym.value_decl
	if c.sf.kind(decl) != .variable_declaration {
		return
	}
	vd := c.sf.tree.as_variable_decl(decl)
	if vd.type_node != mem.nil_node_id || vd.initializer != mem.nil_node_id {
		return
	}
	if (binder.get_combined_modifier_flags(c.sf, decl) & (ast.mf_ambient | ast.mf_export)) != 0 {
		return
	}
	parent := c.sf.tree.parent(decl)
	if parent != mem.nil_node_id {
		gp := c.sf.tree.parent(parent)
		if gp != mem.nil_node_id && (c.sf.kind(gp) == .for_in_statement || c.sf.kind(gp) == .for_of_statement) {
			return
		}
	}
	decl_fn := c.symbol_decl_container(sym_id)
	ref_fn := c.get_containing_function(reference)
	if decl_fn == mem.nil_node_id || ref_fn == mem.nil_node_id || decl_fn == ref_fn {
		return
	}
	c.ensure_reassigned_flow_syms()
	if !c.reassigned_flow_syms.contains(u64(sym_id)) {
		return
	}
	name_node := if vd.name != mem.nil_node_id { vd.name } else { decl }
	name_pos := c.sf.pos(name_node)
	mut has_7034 := false
	for d in c.file_diagnostics {
		if d.code == 7034 && d.start == name_pos {
			has_7034 = true
			break
		}
	}
	sym_name := c.sf.tree.text_of(name_node)
	if !has_7034 {
		c.error_at_node(name_node, 7034, sym_name, 'any')
	}
	c.error_at_node(reference, 7005, sym_name, 'any')
}

fn (c &Checker) is_matching_constructor_ref(expr mem.NodeId, state &FlowAnalysisState) bool {
	if expr == mem.nil_node_id {
		return false
	}
	k := c.sf.kind(expr)
	if k == .property_access_expression {
		name_n := c.sf.tree.name_of(expr)
		if name_n != mem.nil_node_id && c.sf.tree.text_of(name_n) == 'constructor' {
			return c.is_matching_reference(c.sf.tree.expression_of(expr), state)
		}
		return false
	}
	if k == .element_access_expression {
		arg_n := flow_skip_parens(c.sf, c.sf.tree.get_node_field_row(expr, &ast.slot_argument_expression))
		if arg_n != mem.nil_node_id
			&& c.sf.kind(arg_n) in [.string_literal, .no_substitution_template_literal]
			&& c.get_property_name_text(arg_n) == 'constructor' {
			return c.is_matching_reference(c.sf.tree.expression_of(expr), state)
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) narrow_type_by_constructor(ty mem.TypeId, ctor_expr mem.NodeId) mem.TypeId {
	if ctor_expr == mem.nil_node_id {
		return ty
	}
	ctor_ty := c.check_expression(ctor_expr)
	csigs := c.get_construct_signatures_of_type(ctor_ty)
	fsigs := c.get_call_signatures_of_type(ctor_ty)
	if csigs.len == 0 && fsigs.len == 0 {
		return ty
	}
	proto_prop := c.get_property_of_type(ctor_ty, c.intern_atom('prototype')) or { return ty }
	proto_ty := proto_prop.prop_type
	if proto_ty == mem.nil_type_id || (c.store.flags(proto_ty) & tf_any) != 0 {
		return ty
	}
	if c.global_object_ty == mem.nil_type_id {
		_ = c.get_global_object_property(c.intern_atom('constructor'))
	}
	if c.global_function_ty == mem.nil_type_id {
		_ = c.get_global_function_property(mem.nil_type_id, c.intern_atom('bind'))
	}
	if proto_ty == c.global_object_ty || proto_ty == c.global_function_ty {
		return ty
	}
	if (c.store.flags(ty) & tf_any) != 0 {
		return proto_ty
	}
	proto_sym := c.store.get(proto_ty).symbol
	proto_is_class := (c.store.get(proto_ty).object_flags & of_class_or_interface) != 0
		&& proto_sym != nil_global_symbol_id
		&& (c.env.symbol_flags(proto_sym) & binder.sym_class) != 0
	if (c.store.flags(ty) & tf_union) != 0 {
		td := c.store.get(ty)
		mut s_kept := [16]mem.TypeId{}
		mut kn := 0
		mut h_kept := if td.scalar1 > 16 {
			[]mem.TypeId{cap: int(td.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			m_sym := c.store.get(m).symbol
			m_is_class := (c.store.get(m).object_flags & of_class_or_interface) != 0
				&& m_sym != nil_global_symbol_id
				&& (c.env.symbol_flags(m_sym) & binder.sym_class) != 0
			keep := if m_is_class || proto_is_class {
				m_sym == proto_sym && proto_sym != nil_global_symbol_id
			} else {
				c.is_type_subtype_of(m, proto_ty)
			}
			if keep {
				if td.scalar1 <= 16 {
					s_kept[kn] = m
					kn++
				} else {
					h_kept << m
				}
			}
		}
		return c.finish_flow_union(unsafe { &s_kept[0] }, kn, mut h_kept, td.scalar1 > 16)
	}
	ty_sym := c.store.get(ty).symbol
	ty_is_class := (c.store.get(ty).object_flags & of_class_or_interface) != 0
		&& ty_sym != nil_global_symbol_id
		&& (c.env.symbol_flags(ty_sym) & binder.sym_class) != 0
	keep := if ty_is_class || proto_is_class {
		ty_sym == proto_sym && proto_sym != nil_global_symbol_id
	} else {
		c.is_type_subtype_of(ty, proto_ty)
	}
	return if keep { ty } else { c.store.never_type }
}
