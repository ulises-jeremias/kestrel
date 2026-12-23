module checker

import ast
import mem

pub const max_structural_depth = 50
pub const max_relation_depth = 100

pub struct RelationCache {
pub:
	shared bool
pub mut:
	local_map   mem.FlatMapU64[u8]
	shared_map  &mem.SharedPairMap = unsafe { nil }
	entry_count u64
}

pub fn new_relation_cache(shared bool) RelationCache {
	return RelationCache{
		shared: shared
		shared_map: if shared { mem.new_shared_pair_map(256) } else { unsafe { nil } }
	}
}

@[inline]
fn rel_key(source mem.TypeId, target mem.TypeId) u64 {
	return (u64(source) << 32) | u64(target)
}

@[inline]
pub fn (rc &RelationCache) get(source mem.TypeId, target mem.TypeId) Ternary {
	k := rel_key(source, target)
	if rc.shared {
		if v := rc.shared_map.get(k) {
			return unsafe { Ternary(u8(v)) }
		}
		return .unknown
	}
	if v := rc.local_map.get(k) {
		return unsafe { Ternary(v) }
	}
	return .unknown
}

@[inline]
pub fn (mut rc RelationCache) set(source mem.TypeId, target mem.TypeId, res Ternary) {
	if res == .unknown {
		return
	}
	k := rel_key(source, target)
	if rc.shared {
		rc.shared_map.insert_or_get(k, u32(res))
		return
	}
	if !rc.local_map.contains(k) {
		rc.entry_count++
	}
	rc.local_map.set(k, u8(res))
}

@[inline]
pub fn (rc &RelationCache) count() u64 {
	if rc.shared {
		return u64(rc.shared_map.count())
	}
	return rc.entry_count
}

pub fn (mut rc RelationCache) free() {
	if rc.shared && !isnil(rc.shared_map) {
		unsafe {
			rc.shared_map.free()
			free(rc.shared_map)
		}
		rc.shared_map = unsafe { nil }
	} else {
		rc.local_map.free()
	}
}

const ef_none = u8(0)
const ef_source = u8(1)
const ef_target = u8(2)
const ef_both = u8(3)
const default_relation_budget = 25000
const max_relation_cache_entries = u64(250000)
const tf_cacheable_rel = tf_structured_type | tf_conditional | tf_indexed_access

struct RelationState {
mut:
	kind                 RelationKind
	source_stack         []mem.TypeId
	target_stack         []mem.TypeId
	maybe_keys           []u64
	maybe_set            mem.FlatMapU64[u8]
	depth                int
	expand_depth         int
	expanding_flags      u8
	relation_count       int = default_relation_budget
	hit_limit            bool
	error_reason         string
	error_code           u32
	error_args           []string
	error_node           mem.NodeId
	error_node_override  mem.NodeId
	in_signature         bool
	skip_weak_and_excess bool
}

@[inline]
fn (s &RelationState) has_maybe_key(k u64) bool {
	if s.maybe_set.count() > 0 {
		return s.maybe_set.contains(k)
	}
	for mk in s.maybe_keys {
		if mk == k {
			return true
		}
	}
	return false
}

@[inline]
fn (mut s RelationState) push_maybe_key(k u64) {
	s.maybe_keys << k
	if s.maybe_set.count() > 0 {
		s.maybe_set.set(k, 1)
	} else if s.maybe_keys.len > 24 {
		for mk in s.maybe_keys {
			s.maybe_set.set(mk, 1)
		}
	}
}

fn (mut s RelationState) reset_for_call(kind RelationKind, error_node mem.NodeId) {
	s.kind = kind
	s.source_stack.clear()
	s.target_stack.clear()
	s.maybe_keys.clear()
	s.maybe_set.clear()
	s.depth = 0
	s.expand_depth = 0
	s.expanding_flags = ef_none
	s.relation_count = default_relation_budget
	s.hit_limit = false
	s.error_reason = ''
	s.error_code = 0
	s.error_args.clear()
	s.error_node = error_node
	s.error_node_override = mem.nil_node_id
	s.in_signature = false
	s.skip_weak_and_excess = false
}

fn (mut s RelationState) reset_maybe_stack(maybe_start int, mark_succeeded bool, mut c Checker, cache_idx int) {
	can_cache := mark_succeeded && !s.hit_limit && s.depth <= 12
		&& c.rel_write_count < max_relation_cache_entries
	for i := maybe_start; i < s.maybe_keys.len; i++ {
		mk := s.maybe_keys[i]
		if s.maybe_set.count() > 0 {
			s.maybe_set.delete(mk)
		}
		if can_cache && c.rel_write_count < max_relation_cache_entries {
			ms := mem.TypeId(u32(mk >> 32))
			mt := mem.TypeId(u32(mk))
			if (c.store.flags(ms) & tf_cacheable_rel) != 0
				&& (c.store.flags(mt) & tf_cacheable_rel) != 0 {
				c.relations[cache_idx].set(ms, mt, .true_)
				c.rel_write_count++
				s.relation_count--
			}
		}
	}
	s.maybe_keys.trim(maybe_start)
}

fn (c &Checker) recursion_identity_target(ty mem.TypeId) mem.TypeId {
	mut cur := ty
	for _ in 0 .. 8 {
		if cur == mem.nil_type_id {
			break
		}
		d := c.store.get(cur)
		if (d.flags & tf_indexed_access) != 0 && d.type0 != mem.nil_type_id {
			cur = d.type0
			continue
		}
		if (d.object_flags & (of_instantiated | of_mapped)) == (of_instantiated | of_mapped)
			&& d.type2 != mem.nil_type_id {
			td := c.store.get(d.type2)
			if td.symbol != nil_global_symbol_id || (td.flags & tf_intersection) != 0 {
				cur = d.type2
				continue
			}
		}
		break
	}
	return cur
}

fn (c &Checker) recursion_identity_from_target(t mem.TypeId) u64 {
	if t == mem.nil_type_id {
		return 0
	}
	d := c.store.get(t)
	if (d.flags & tf_object) != 0 && (d.object_flags & (of_object_literal | of_array_literal)) == 0 {
		if d.symbol != nil_global_symbol_id && (d.object_flags & of_anonymous) == 0 {
			return (u64(1) << 56) | u64(d.symbol)
		}
		if (d.object_flags & (of_tuple | of_reference)) != 0 && d.type0 != mem.nil_type_id {
			return (u64(2) << 56) | u64(u32(d.type0))
		}
	}
	if (d.flags & tf_type_parameter) != 0 && d.symbol != nil_global_symbol_id {
		return (u64(1) << 56) | u64(d.symbol)
	}
	if (d.flags & tf_conditional) != 0 && d.scalar0 != 0 {
		return (u64(3) << 56) | u64(d.scalar0)
	}
	return 0
}

fn (c &Checker) has_matching_recursion_identity(ty mem.TypeId, identity u64) bool {
	if identity == 0 {
		return false
	}
	target := c.recursion_identity_target(ty)
	if target == mem.nil_type_id {
		return false
	}
	d := c.store.get(target)
	if (d.flags & tf_intersection) != 0 {
		for i in 0 .. d.scalar1 {
			if c.has_matching_recursion_identity(c.store.type_list_at(d.scalar0 + i), identity) {
				return true
			}
		}
		return false
	}
	return c.recursion_identity_from_target(target) == identity
}

fn (c &Checker) is_deeply_nested_type(ty mem.TypeId, stack []mem.TypeId, max_depth int) bool {
	if stack.len < max_depth || ty == mem.nil_type_id {
		return false
	}
	target := c.recursion_identity_target(ty)
	if target == mem.nil_type_id {
		return false
	}
	d := c.store.get(target)
	if (d.flags & tf_intersection) != 0 {
		for i in 0 .. d.scalar1 {
			if c.is_deeply_nested_type(c.store.type_list_at(d.scalar0 + i), stack, max_depth) {
				return true
			}
		}
		return false
	}
	identity := c.recursion_identity_from_target(target)
	if identity == 0 {
		return false
	}
	mut count := 0
	mut last_id := u32(0)
	for st_ty in stack {
		if c.has_matching_recursion_identity(st_ty, identity) {
			if u32(st_ty) >= last_id {
				count++
				if count >= max_depth {
					return true
				}
			}
			last_id = u32(st_ty)
		}
	}
	return false
}

// ============================================================================
// Public Relation Entrypoints on Checker
// ============================================================================

pub fn (mut c Checker) is_type_identical_to(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .identical, mem.nil_node_id, false)
}

pub fn (mut c Checker) is_type_subtype_of(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .subtype, mem.nil_node_id, false)
}

pub fn (mut c Checker) is_type_strict_subtype_of(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .strict_subtype, mem.nil_node_id, false)
}

pub fn (mut c Checker) is_type_assignable_to(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .assignable, mem.nil_node_id, false)
}

pub fn (mut c Checker) is_type_comparable_to(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .comparable, mem.nil_node_id, false)
}

pub fn (mut c Checker) check_type_assignable_to(source mem.TypeId, target mem.TypeId, error_node mem.NodeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .assignable, error_node, error_node != mem.nil_node_id)
}

pub fn (mut c Checker) check_type_assignable_to_with_code(source mem.TypeId, target mem.TypeId, error_node mem.NodeId, code u32) bool {
	if source == target {
		return true
	}
	mut fast_res := Ternary.false_
	mut fast_hit_limit := false
	if c.rel_scratch_used < c.rel_scratch_pool.len {
		sidx := c.rel_scratch_used
		c.rel_scratch_used++
		c.rel_scratch_pool[sidx].reset_for_call(.assignable, mem.nil_node_id)
		fast_res = c.relate_types(source, target, mut c.rel_scratch_pool[sidx])
		fast_hit_limit = c.rel_scratch_pool[sidx].hit_limit
		c.rel_scratch_used--
	} else {
		mut fast_state := RelationState{
			kind: .assignable
			error_node: mem.nil_node_id
			relation_count: default_relation_budget
		}
		fast_res = c.relate_types(source, target, mut fast_state)
		fast_hit_limit = fast_state.hit_limit
		fast_state.maybe_set.free()
	}
	if fast_hit_limit {
		c.rules.note_limit()
		if error_node != mem.nil_node_id {
			c.error_at_node(error_node, 2589)
		}
		return false
	}
	if fast_res != .false_ {
		return true
	}
	if error_node == mem.nil_node_id {
		return false
	}
	sd_u := c.store.get(source)
	td_u := c.store.get(target)
	if ((sd_u.flags & tf_union) != 0 && sd_u.scalar1 > 4)
		|| ((td_u.flags & tf_union) != 0 && td_u.scalar1 > 4) {
		src_err := c.get_widened_type_for_error_reporting(source, target)
		src_str := c.type_to_string(src_err)
		tgt_str := c.type_to_string(target)
		c.error_at_node(error_node, code, src_str, tgt_str)
		return false
	}
	mut res := Ternary.false_
	mut state_hit_limit := false
	mut err_code := u32(0)
	mut err_override := mem.nil_node_id
	mut err_args := []string{}
	if c.rel_scratch_used < c.rel_scratch_pool.len {
		sidx := c.rel_scratch_used
		c.rel_scratch_used++
		c.rel_scratch_pool[sidx].reset_for_call(.assignable, error_node)
		res = c.relate_types(source, target, mut c.rel_scratch_pool[sidx])
		state_hit_limit = c.rel_scratch_pool[sidx].hit_limit
		err_code = c.rel_scratch_pool[sidx].error_code
		err_override = c.rel_scratch_pool[sidx].error_node_override
		if res == .false_ && c.rel_scratch_pool[sidx].error_args.len > 0 {
			err_args = c.rel_scratch_pool[sidx].error_args.clone()
		}
		c.rel_scratch_used--
	} else {
		mut state := RelationState{
			kind: .assignable
			error_node: error_node
			relation_count: default_relation_budget
		}
		res = c.relate_types(source, target, mut state)
		state_hit_limit = state.hit_limit
		err_code = state.error_code
		err_override = state.error_node_override
		err_args = state.error_args
		state.maybe_set.free()
	}
	if state_hit_limit {
		c.rules.note_limit()
		c.error_at_node(error_node, 2589)
		return false
	}
	if res == .false_ {
		if err_code != 0 && (code == 2322 || err_code == 2353) {
			en := if err_override != mem.nil_node_id {
				err_override
			} else {
				error_node
			}
			c.error_at_node(en, err_code, ...err_args)
		} else {
			src_err := c.get_widened_type_for_error_reporting(source, target)
			src_str := c.type_to_string(src_err)
			tgt_str := c.type_to_string(target)
			c.error_at_node(error_node, code, src_str, tgt_str)
		}
	}
	return res != .false_
}

fn (mut c Checker) get_widened_type_for_error_reporting(source mem.TypeId, target mem.TypeId) mem.TypeId {
	if source == mem.nil_type_id || target == mem.nil_type_id {
		return source
	}
	sd := c.store.get(source)
	if sd.kind == .literal && (sd.object_flags & of_fresh_literal) != 0
		&& !c.type_contains_literal_like(target) {
		return c.store.get_widened_literal_type(source)
	}
	if sd.kind == .union && !c.type_contains_literal_like(target) {
		members := c.store.type_list_slice(sd.scalar0, sd.scalar1)
		mut widened := []mem.TypeId{cap: members.len}
		mut changed := false
		for m in members {
			wm := c.get_widened_type_for_error_reporting(m, target)
			if wm != m {
				changed = true
			}
			widened << wm
		}
		if changed {
			return c.get_union_type(widened)
		}
	}
	return source
}

fn (c &Checker) type_contains_literal_like(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_literal | tf_enum_literal | tf_unique_es_symbol | tf_type_parameter)) != 0 {
		return true
	}
	d := c.store.get(ty)
	if d.kind == .template_literal || d.kind == .string_mapping {
		return true
	}
	if (f & (tf_union | tf_intersection)) != 0 {
		for m in c.store.type_list_slice(d.scalar0, d.scalar1) {
			if c.type_contains_literal_like(m) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) check_type_related_to(source mem.TypeId, target mem.TypeId, kind RelationKind, error_node mem.NodeId, report_errors bool) bool {
	if source == mem.nil_type_id || target == mem.nil_type_id {
		return true
	}
	if source == target {
		return true
	}
	mut fast_res := Ternary.false_
	mut fast_hit_limit := false
	if c.rel_scratch_used < c.rel_scratch_pool.len {
		sidx := c.rel_scratch_used
		c.rel_scratch_used++
		c.rel_scratch_pool[sidx].reset_for_call(kind, mem.nil_node_id)
		fast_res = c.relate_types(source, target, mut c.rel_scratch_pool[sidx])
		fast_hit_limit = c.rel_scratch_pool[sidx].hit_limit
		c.rel_scratch_used--
	} else {
		mut fast_state := RelationState{
			kind: kind
			error_node: mem.nil_node_id
			relation_count: default_relation_budget
		}
		fast_res = c.relate_types(source, target, mut fast_state)
		fast_hit_limit = fast_state.hit_limit
		fast_state.maybe_set.free()
	}
	if fast_hit_limit {
		c.rules.note_limit()
		if report_errors && error_node != mem.nil_node_id {
			c.error_at_node(error_node, 2589)
		}
		return false
	}
	if fast_res != .false_ {
		return true
	}
	if !report_errors || error_node == mem.nil_node_id {
		return false
	}
	sd_u := c.store.get(source)
	td_u := c.store.get(target)
	if ((sd_u.flags & tf_union) != 0 && sd_u.scalar1 > 4)
		|| ((td_u.flags & tf_union) != 0 && td_u.scalar1 > 4) {
		src_err := c.get_widened_type_for_error_reporting(source, target)
		src_str := c.type_to_string(src_err)
		tgt_str := c.type_to_string(target)
		c.error_at_node(error_node, 2322, src_str, tgt_str)
		return false
	}
	mut res := Ternary.false_
	mut state_hit_limit := false
	mut err_code := u32(0)
	mut err_override := mem.nil_node_id
	mut err_args := []string{}
	if c.rel_scratch_used < c.rel_scratch_pool.len {
		sidx := c.rel_scratch_used
		c.rel_scratch_used++
		c.rel_scratch_pool[sidx].reset_for_call(kind, error_node)
		res = c.relate_types(source, target, mut c.rel_scratch_pool[sidx])
		state_hit_limit = c.rel_scratch_pool[sidx].hit_limit
		err_code = c.rel_scratch_pool[sidx].error_code
		err_override = c.rel_scratch_pool[sidx].error_node_override
		if res == .false_ && c.rel_scratch_pool[sidx].error_args.len > 0 {
			err_args = c.rel_scratch_pool[sidx].error_args.clone()
		}
		c.rel_scratch_used--
	} else {
		mut state := RelationState{
			kind: kind
			error_node: error_node
			relation_count: default_relation_budget
		}
		res = c.relate_types(source, target, mut state)
		state_hit_limit = state.hit_limit
		err_code = state.error_code
		err_override = state.error_node_override
		err_args = state.error_args
		state.maybe_set.free()
	}
	if state_hit_limit {
		c.rules.note_limit()
		c.error_at_node(error_node, 2589)
		return false
	}
	if res == .false_ {
		if err_code != 0 {
			en := if err_override != mem.nil_node_id {
				err_override
			} else {
				error_node
			}
			c.error_at_node(en, err_code, ...err_args)
		} else {
			src_err := c.get_widened_type_for_error_reporting(source, target)
			src_str := c.type_to_string(src_err)
			tgt_str := c.type_to_string(target)
			c.error_at_node(error_node, 2322, src_str, tgt_str)
		}
	}
	return res != .false_
}

fn (mut c Checker) relate_types(source_in mem.TypeId, target_in mem.TypeId, mut state RelationState) Ternary {
	if source_in == mem.nil_type_id || target_in == mem.nil_type_id {
		return .true_
	}
	// Resolve fresh literals to regular when checking non-identical or comparing
	source := if state.kind != .identical {
		source_in
	} else {
		source_in
	}
	target := target_in

	if source == target {
		return .true_
	}
	if source == c.store.error_type || target == c.store.error_type
		|| source == c.store.wildcard_type || target == c.store.wildcard_type {
		return .true_
	}

	sd := c.store.get(source)
	td := c.store.get(target)
	// Unwrap transparent NoInfer<T> wrapper during type relations
	if sd.kind == .type_reference && sd.scalar1 >= 1 && sd.type0 != mem.nil_type_id
		&& c.store.get(sd.type0).symbol != nil_global_symbol_id
		&& c.env.get_symbol(c.store.get(sd.type0).symbol).name == 'NoInfer' {
		return c.relate_types(c.store.type_list_at(sd.scalar0), target, mut state)
	}
	if td.kind == .type_reference && td.scalar1 >= 1 && td.type0 != mem.nil_type_id
		&& c.store.get(td.type0).symbol != nil_global_symbol_id
		&& c.env.get_symbol(c.store.get(td.type0).symbol).name == 'NoInfer' {
		return c.relate_types(source, c.store.type_list_at(td.scalar0), mut state)
	}
	sf := sd.flags
	tf := td.flags

	// Fast identical check
	if state.kind == .identical {
		return c.relate_identical(source, target, sd, td, mut state)
	}

	// Fast primitive/intrinsic relations (before cache lookup)
	if (tf & tf_any) != 0 {
		// never is assignable to any, anything else is assignable to any
		return .true_
	}
	if (sf & tf_any) != 0 {
		if (tf & tf_never) != 0 {
			return .false_
		}
		if state.kind == .strict_subtype {
			return .false_
		}
		return .true_
	}
	if (sf & tf_never) != 0 {
		return .true_
	}
	if (tf & tf_never) != 0 {
		if state.kind == .comparable {
			return .true_
		}
		return .false_
	}
	if (tf & tf_unknown) != 0 {
		return .true_
	}
	if (sf & tf_unknown) != 0 {
		if state.kind == .comparable || (tf & tf_any_or_unknown) != 0 {
			return .true_
		}
		return .false_
	}

	strict_null := c.strict_null_checks()
	if !strict_null {
		if (sf & tf_nullable) != 0 {
			return .true_
		}
	} else {
		if (sf & tf_undefined) != 0 {
			if (tf & (tf_undefined | tf_void | tf_any_or_unknown)) != 0 {
				return .true_
			}
		}
		if (sf & tf_null) != 0 {
			if (tf & (tf_null | tf_any_or_unknown)) != 0 {
				return .true_
			}
		}
	}

	if state.kind == .comparable {
		// In comparable relation, check both directions if simple
		if (sf & tf_void) != 0 && (tf & tf_undefined) != 0 {
			return .true_
		}
	}

	// Non-structured primitives/literals/enums cannot cycle or recurse deeply: skip cache & stack overhead
	if (sd.flags & tf_structured_or_instantiable) == 0
		&& (td.flags & tf_structured_or_instantiable) == 0 {
		return c.relate_types_worker(source, target, sd, td, mut state)
	}

	// Check cache: positive (.true_) hits skip checking even when error_node != nil;
	// negative (.false_) hits skip re-checking whenever error details aren't needed.
	cache_idx := int(state.kind)
	cached := c.relations[cache_idx].get(source, target)
	if cached == .true_ || (cached == .false_ && state.error_node == mem.nil_node_id) {
		return cached
	}

	if state.relation_count <= 0 {
		state.hit_limit = true
		return .false_
	}
	state.relation_count--

	// Cycle & depth guards (TS7 maybeKeys + isDeeplyNestedType + expandingFlags)
	pair_k := (u64(u32(source)) << 32) | u64(u32(target))
	if state.has_maybe_key(pair_k) {
		c.rules.note_cycle()
		return .maybe
	}
	if state.depth >= max_relation_depth {
		return .maybe
	}

	maybe_start := state.maybe_keys.len
	state.push_maybe_key(pair_k)
	saved_expanding := state.expanding_flags
	state.depth++
	state.source_stack << source
	state.target_stack << target
	if (state.expanding_flags & ef_source) == 0
		&& c.is_deeply_nested_type(source, state.source_stack, 3) {
		state.expanding_flags |= ef_source
	}
	if (state.expanding_flags & ef_target) == 0
		&& c.is_deeply_nested_type(target, state.target_stack, 3) {
		state.expanding_flags |= ef_target
	}

	res := if state.expanding_flags == ef_both {
		Ternary.maybe
	} else {
		c.relate_types_worker(source, target, sd, td, mut state)
	}
	state.source_stack.pop()
	state.target_stack.pop()
	state.depth--
	state.expanding_flags = saved_expanding

	if res != .false_ {
		if res == .true_ || state.depth == 0 {
			state.reset_maybe_stack(maybe_start, true, mut c, cache_idx)
		}
	} else {
		if !state.hit_limit && state.depth <= 12 && (sd.flags & tf_cacheable_rel) != 0
			&& (td.flags & tf_cacheable_rel) != 0
			&& c.rel_write_count < max_relation_cache_entries {
			c.relations[cache_idx].set(source, target, .false_)
			c.rel_write_count++
		}
		state.relation_count--
		state.reset_maybe_stack(maybe_start, false, mut c, cache_idx)
	}
	return res
}

fn (mut c Checker) relate_identical(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	if source == target {
		return .true_
	}
	// Fresh vs regular literal with same value are identical
	if sd.kind == .literal && td.kind == .literal && sd.literal_kind == td.literal_kind {
		return match sd.literal_kind {
			.string { if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ } }
			.number { if sd.num_val == td.num_val { Ternary.true_ } else { Ternary.false_ } }
			.boolean { if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ } }
			.big_int { if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ } }
			.enum_literal { if sd.symbol == td.symbol && sd.type1 == td.type1 { Ternary.true_ } else { Ternary.false_ } }
			else { Ternary.false_ }
		}
	}
	if sd.flags != td.flags {
		return .false_
	}
	if sd.kind == .union && td.kind == .union {
		if sd.scalar1 != td.scalar1 {
			return .false_
		}
		for si in 0 .. sd.scalar1 {
			s_elem := c.store.type_list_at(sd.scalar0 + si)
			mut found := false
			for ti in 0 .. td.scalar1 {
				t_elem := c.store.type_list_at(td.scalar0 + ti)
				if c.relate_types(s_elem, t_elem, mut state) != .false_ {
					found = true
					break
				}
			}
			if !found {
				return .false_
			}
		}
		return .true_
	}
	if sd.kind == .intersection && td.kind == .intersection {
		if sd.scalar1 != td.scalar1 {
			return .false_
		}
		for si in 0 .. sd.scalar1 {
			s_elem := c.store.type_list_at(sd.scalar0 + si)
			mut found := false
			for ti in 0 .. td.scalar1 {
				t_elem := c.store.type_list_at(td.scalar0 + ti)
				if c.relate_types(s_elem, t_elem, mut state) != .false_ {
					found = true
					break
				}
			}
			if !found {
				return .false_
			}
		}
		return .true_
	}
	if (sd.flags & tf_object) != 0 && (td.flags & tf_object) != 0 {
		// Mutual assignability + exact member counts
		prev_kind := state.kind
		state.kind = .assignable
		ab := c.relate_types(source, target, mut state)
		ba := c.relate_types(target, source, mut state)
		state.kind = prev_kind
		if ab != .false_ && ba != .false_ {
			return .true_
		}
		return .false_
	}
	return .false_
}

fn (mut c Checker) relate_types_worker(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	sf := sd.flags
	tf := td.flags

	// 1. Resolve simplifiable types (indexed access, conditional) if concrete
	if sd.kind == .indexed_access {
		resolved := c.get_simplified_type(source, false)
		if resolved != source && resolved != mem.nil_type_id {
			return c.relate_types(resolved, target, mut state)
		}
	}
	if td.kind == .indexed_access {
		resolved := c.get_simplified_type(target, false)
		if resolved != target && resolved != mem.nil_type_id {
			return c.relate_types(source, resolved, mut state)
		}
	}
	if sd.kind == .conditional {
		resolved := c.get_simplified_conditional_type(source)
		if resolved != source && resolved != mem.nil_type_id {
			return c.relate_types(resolved, target, mut state)
		}
	}
	if td.kind == .conditional {
		resolved := c.get_simplified_conditional_type(target)
		if resolved != target && resolved != mem.nil_type_id {
			return c.relate_types(source, resolved, mut state)
		}
	}
	if sd.kind == .type_reference && (c.store.get(sd.type0).object_flags & of_alias_target) != 0
		&& !(td.kind == .type_reference && sd.type0 == td.type0) {
		exp := c.expand_deferred_alias_type_ref(source)
		if exp != source && exp != mem.nil_type_id {
			return c.relate_types(exp, target, mut state)
		}
	}
	if td.kind == .type_reference && (c.store.get(td.type0).object_flags & of_alias_target) != 0
		&& !(sd.kind == .type_reference && sd.type0 == td.type0) {
		exp := c.expand_deferred_alias_type_ref(target)
		if exp != target && exp != mem.nil_type_id {
			return c.relate_types(source, exp, mut state)
		}
	}

	// 2. Union source: every member of source must be related to target
	if (sf & tf_union) != 0 {
		mut all_ok := Ternary.true_
		for i in 0 .. sd.scalar1 {
			m := c.store.type_list_at(sd.scalar0 + i)
			r := c.relate_types(m, target, mut state)
			if r == .false_ {
				return .false_
			}
			if r == .maybe {
				all_ok = .maybe
			}
		}
		return all_ok
	}

	// 3. Union target: source must be related to at least one member of target
	if (tf & tf_union) != 0 {
		// Save error state so failed union branch probes don't clobber unless all fail
		saved_code := state.error_code
		saved_args := if state.error_args.len > 0 { state.error_args.clone() } else { []string{} }
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			state.error_code = 0
			if state.error_args.len > 0 {
				state.error_args = []string{}
			}
			r := c.relate_types(source, m, mut state)
			if r != .false_ {
				state.error_code = saved_code
				state.error_args = saved_args
				return r
			}
		}
		state.error_code = saved_code
		state.error_args = saved_args
		return .false_
	}

	// 4. Intersection target: source must be related to EVERY member of target
	if (tf & tf_intersection) != 0 {
		mut has_complex_member := false
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			if (c.store.flags(m) & (tf_union | tf_type_parameter | tf_conditional | tf_indexed_access | tf_any | tf_unknown)) != 0 {
				has_complex_member = true
				break
			}
		}
		if !state.skip_weak_and_excess && (sf & tf_object) != 0 && !has_complex_member {
			sm := c.resolve_structured_type_members(source)
			tm := c.resolve_structured_type_members(target)
			if !c.check_weak_and_excess_properties(source, target, sd, sm, tm, mut state) {
				return .false_
			}
		}
		saved_skip := state.skip_weak_and_excess
		mut all_ok := Ternary.true_
		for i in 0 .. td.scalar1 {
			state.skip_weak_and_excess = true
			m := c.store.type_list_at(td.scalar0 + i)
			r := c.relate_types(source, m, mut state)
			if r == .false_ {
				state.skip_weak_and_excess = saved_skip
				return .false_
			}
			if r == .maybe {
				all_ok = .maybe
			}
		}
		state.skip_weak_and_excess = saved_skip
		return all_ok
	}

	// 5. Intersection source: at least one member OR combined structured object relates to target
	if (sf & tf_intersection) != 0 {
		for i in 0 .. sd.scalar1 {
			m := c.store.type_list_at(sd.scalar0 + i)
			r := c.relate_types(m, target, mut state)
			if r != .false_ {
				return r
			}
		}
		if (tf & tf_object) != 0 {
			return c.relate_structured_types(source, target, mut state)
		}
		return .false_
	}

	// 6. Simple primitive / literal / enum / symbol / non-primitive checks
	if (sf & tf_string_literal) != 0 {
		if (tf & tf_string) != 0 {
			return .true_
		}
		if (tf & tf_string_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
		if td.kind == .template_literal {
			s_txt := c.atom_text(mem.AtomId(sd.scalar0))
			return if c.string_matches_template_literal(s_txt, target) {
				Ternary.true_
			} else {
				Ternary.false_
			}
		}
		if td.kind == .string_mapping {
			ev := c.evaluate_string_mapping(target)
			if ev != target {
				return c.relate_types(source, ev, mut state)
			}
		}
	}

	if (sf & tf_number_literal) != 0 {
		if (tf & tf_number) != 0 {
			return .true_
		}
		if (tf & tf_number_literal) != 0 {
			return if sd.num_val == td.num_val { Ternary.true_ } else { Ternary.false_ }
		}
		if (tf & tf_enum) != 0 && (tf & tf_enum_literal) == 0 {
			// In TS, numeric literals are assignable to numeric enums (unless enum has only string members)
			if !c.is_string_only_enum(target) {
				return .true_
			}
		}
	}

	if (sf & tf_boolean_literal) != 0 {
		if (tf & tf_boolean) != 0 {
			return .true_
		}
		if (tf & tf_boolean_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
	}

	if (sf & tf_big_int_literal) != 0 {
		if (tf & tf_big_int) != 0 {
			return .true_
		}
		if (tf & tf_big_int_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
	}

	if (sf & tf_enum_literal) != 0 {
		if (tf & tf_enum_literal) != 0 && sd.symbol == td.symbol {
			return .true_
		}
		if (tf & tf_enum) != 0 {
			if sd.type1 == target {
				return .true_
			}
			if sd.symbol != nil_global_symbol_id && td.symbol != nil_global_symbol_id
				&& c.env.get_symbol(sd.symbol).parent == td.symbol {
				return .true_
			}
		}
		if sd.type0 != mem.nil_type_id {
			return c.relate_types(sd.type0, target, mut state)
		}
	}

	if (sf & tf_enum) != 0 {
		if (tf & tf_enum) != 0 && sd.symbol == td.symbol {
			return .true_
		}
		if (tf & tf_number) != 0 && !c.is_string_only_enum(source) {
			return .true_
		}
	}

	if (sf & tf_unique_es_symbol) != 0 {
		if (tf & tf_unique_es_symbol) != 0 {
			return if sd.symbol == td.symbol { Ternary.true_ } else { Ternary.false_ }
		}
		if (tf & tf_es_symbol) != 0 {
			return .true_
		}
	}

	if sd.kind == .template_literal {
		if (tf & tf_string) != 0 {
			return .true_
		}
		if td.kind == .template_literal {
			return c.relate_template_literals(source, target, mut state)
		}
	}

	if sd.kind == .string_mapping {
		ev := c.evaluate_string_mapping(source)
		if ev != source {
			return c.relate_types(ev, target, mut state)
		}
		if td.kind == .string_mapping && sd.scalar0 == td.scalar0 {
			return c.relate_types(sd.type0, td.type0, mut state)
		}
		if (tf & tf_string) != 0 {
			return .true_
		}
	}
	if td.kind == .string_mapping {
		ev_t := c.evaluate_string_mapping(target)
		if ev_t != target {
			return c.relate_types(source, ev_t, mut state)
		}
	}

	// Non-primitive `object` target
	if (tf & tf_non_primitive) != 0 {
		if (sf & (tf_object | tf_non_primitive)) != 0 {
			return .true_
		}
		if sd.kind == .type_parameter {
			bc := c.get_base_constraint_of_type(source)
			if bc != mem.nil_type_id && bc != source {
				return c.relate_types(bc, target, mut state)
			}
		}
		return .false_
	}

	// `Object` / `{}` target accepts non-nullable primitives and objects
	if (tf & tf_object) != 0 && c.is_empty_object_type(target) {
		if (sf & (tf_nullable | tf_void)) == 0 {
			return .true_
		}
	}

	// Boxed primitive interfaces (String, Number, Boolean, Symbol, BigInt)
	if (sf & tf_primitive) != 0 && (tf & tf_object) != 0 {
		boxed := c.get_apparent_type(source)
		if boxed != source && boxed != mem.nil_type_id {
			saved_code := state.error_code
			saved_args := state.error_args.clone()
			r := c.relate_types(boxed, target, mut state)
			if r == .false_ {
				state.error_code = saved_code
				state.error_args = saved_args
			}
			return r
		}
	}

	// Type parameter / Substitution / Index (`keyof`) relations
	if sd.kind == .substitution {
		r1 := c.relate_types(sd.type0, target, mut state)
		if r1 != .false_ {
			return r1
		}
		if sd.type1 != mem.nil_type_id {
			return c.relate_types(sd.type1, target, mut state)
		}
	}
	if td.kind == .substitution {
		return c.relate_types(source, td.type0, mut state)
	}

	if sd.kind == .type_parameter {
		if td.kind == .type_parameter && (sd.symbol == td.symbol || ((sd.extra_u8 & 4) != 0 && (td.extra_u8 & 4) != 0)) {
			if sd.symbol == td.symbol && sd.type0 == td.type0 {
				return .true_
			}
			if (sd.extra_u8 & 4) != 0 && (td.extra_u8 & 4) != 0 {
				s_con := c.get_constraint_of_type_parameter(source)
				t_con := c.get_constraint_of_type_parameter(target)
				if s_con != mem.nil_type_id && t_con != mem.nil_type_id {
					return c.relate_types(s_con, t_con, mut state)
				}
			}
			return .true_
		}
		constraint := c.get_constraint_of_type_parameter(source)
		if constraint != mem.nil_type_id && constraint != source {
			return c.relate_types(constraint, target, mut state)
		}
		if (tf & tf_object) != 0 && c.is_empty_object_type(target) && !c.strict_null_checks() {
			return .true_
		}
		if state.kind == .comparable {
			return .true_
		}
		return .false_
	}

	if td.kind == .type_parameter {
		if state.kind == .comparable {
			constraint := c.get_constraint_of_type_parameter(target)
			if constraint == mem.nil_type_id {
				return .true_
			}
			return c.relate_types(source, constraint, mut state)
		}
		return .false_
	}

	if sd.kind == .index || td.kind == .index {
		s_eval := if sd.kind == .index { c.get_index_type_or_resolved(source) } else { source }
		t_eval := if td.kind == .index { c.get_index_type_or_resolved(target) } else { target }
		if s_eval != source || t_eval != target {
			return c.relate_types(s_eval, t_eval, mut state)
		}
		if sd.kind == .index && td.kind == .index {
			// keyof A assignable to keyof B if B assignable to A (contravariant)
			return c.relate_types(td.type0, sd.type0, mut state)
		}
		if sd.kind == .index {
			if (tf & (tf_string | tf_number | tf_es_symbol)) != 0 {
				return if (tf & tf_string) != 0 && (tf & tf_number) != 0 && (tf & tf_es_symbol) != 0 {
					Ternary.true_
				} else {
					Ternary.false_
				}
			}
		}
	}

	if sd.kind == .mapped {
		ev := c.evaluate_mapped_type(source)
		if ev != source && ev != mem.nil_type_id {
			return c.relate_types(ev, target, mut state)
		}
		bc := c.get_base_constraint_of_type(source)
		if bc != mem.nil_type_id && bc != source {
			return c.relate_types(bc, target, mut state)
		}
	}

	// Structured object / interface / class / tuple / array / function types
	if (sf & tf_object) != 0 && (tf & tf_object) != 0 {
		// Same generic TypeReference fast path (with variance check)
		if sd.kind == .type_reference && td.kind == .type_reference && sd.type0 == td.type0
			&& sd.scalar1 == td.scalar1 {
			vr := c.relate_same_target_type_args(sd.type0, sd.scalar0, td.scalar0, sd.scalar1,
				mut state)
			if vr == .true_ {
				return .true_
			}
			if vr == .false_ && state.kind != .comparable {
				return .false_
			}
		}

		// Tuple-to-tuple relation
		if sd.kind == .tuple && td.kind == .tuple {
			return c.relate_tuple_types(source, target, sd, td, mut state)
		}

		// Tuple-to-Array / ReadonlyArray relation
		if sd.kind == .tuple && c.is_array_type(target) {
			if (sd.object_flags & of_is_readonly) != 0 && !c.is_readonly_array_type(target) {
				if state.kind != .comparable {
					return .false_
				}
			} else {
				t_elem := c.get_element_type_of_array_type(target)
				mut tup_ok := true
				for i in 0 .. sd.scalar1 {
					se := c.store.tuple_elem_at(sd.scalar4 + i)
					if c.relate_types(se.element_type, t_elem, mut state) == .false_ {
						tup_ok = false
						break
					}
				}
				if tup_ok {
					return .true_
				}
				if state.kind != .comparable {
					return .false_
				}
			}
		}

		// Array-to-Array / Array-to-ReadonlyArray covariance
		if sd.kind == .type_reference && td.kind == .type_reference
			&& c.is_array_type(source) && c.is_array_type(target) {
			if c.is_readonly_array_type(source) && !c.is_readonly_array_type(target) {
				if state.kind != .comparable {
					return .false_
				}
			} else {
				s_elem := c.get_element_type_of_array_type(source)
				t_elem := c.get_element_type_of_array_type(target)
				r := c.relate_types(s_elem, t_elem, mut state)
				if r != .false_ || state.kind != .comparable {
					return r
				}
			}
		}

		r := c.relate_structured_types(source, target, mut state)
		if r != .false_ || state.kind != .comparable {
			return r
		}
	}

	if state.kind == .comparable {
		// Try reverse relation for comparable check
		mut rev := RelationState{
			kind: .assignable
			depth: state.depth
		}
		if c.relate_types(target, source, mut rev) != .false_ {
			return .true_
		}
	}

	return .false_
}

fn (mut c Checker) relate_same_target_type_args(target_type mem.TypeId, s_start u32, t_start u32, arg_len u32, mut state RelationState) Ternary {
	td := c.store.get(target_type)
	// Check explicit variance annotations on class/interface/type_alias type parameters
	sym := c.env.get_symbol(td.symbol)
	if sym.declarations.len > 0 {
		d0 := sym.declarations[0]
		sf := c.env.source_file(d0.file_id)
		if !isnil(sf) {
			tp_list := sf.tree.type_parameters_of(d0.node)
			if sf.tree.list_len(tp_list) == int(arg_len) {
				tp_nodes := sf.tree.list_slice(tp_list)
				mut all_ok := true
				for i, tp_node in tp_nodes {
					sa := c.store.type_list_at(s_start + u32(i))
					ta := c.store.type_list_at(t_start + u32(i))
					mods := sf.tree.modifier_flags_of(tp_node)
					has_in := (mods & ast.mf_in) != 0
					has_out := (mods & ast.mf_out) != 0
					if has_in && !has_out {
						if c.relate_types(ta, sa, mut state) == .false_ {
							return .false_
						}
					} else if has_out && !has_in {
						if c.relate_types(sa, ta, mut state) == .false_ {
							return .false_
						}
					} else if has_in && has_out {
						if c.relate_types(sa, ta, mut state) == .false_
							|| c.relate_types(ta, sa, mut state) == .false_ {
							return .false_
						}
					} else {
						all_ok = false
					}
				}
				if all_ok {
					return .true_
				}
			}
		}
	}
	return .unknown
}

fn (mut c Checker) relate_tuple_types(_source mem.TypeId, _target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	// Readonly tuple cannot be assigned to mutable tuple
	if (sd.object_flags & of_is_readonly) != 0 && (td.object_flags & of_is_readonly) == 0 {
		return .false_
	}
	s_len := int(sd.scalar1)
	t_len := int(td.scalar1)
	if s_len == 0 && t_len == 0 {
		return .true_
	}
	// Check fixed / min length compatibility
	s_min := int(sd.scalar2)
	t_min := int(td.scalar2)
	if s_min < t_min {
		return .false_
	}
	mut has_t_rest := false
	for i in 0 .. t_len {
		if c.store.tuple_elem_at(td.scalar4 + u32(i)).is_rest {
			has_t_rest = true
			break
		}
	}
	mut has_s_rest := false
	for i in 0 .. s_len {
		if c.store.tuple_elem_at(sd.scalar4 + u32(i)).is_rest {
			has_s_rest = true
			break
		}
	}
	if !has_t_rest && (has_s_rest || s_len > t_len) {
		// Source has more elements than non-rest target
		return .false_
	}
	// Element-by-element assignability
	for i in 0 .. t_len {
		te := c.store.tuple_elem_at(td.scalar4 + u32(i))
		if te.is_rest {
			for j in i .. s_len {
				se := c.store.tuple_elem_at(sd.scalar4 + u32(j))
				if c.relate_types(se.element_type, te.element_type, mut state) == .false_ {
					return .false_
				}
			}
			break
		}
		if i < s_len {
			se := c.store.tuple_elem_at(sd.scalar4 + u32(i))
			if se.is_optional && !te.is_optional {
				return .false_
			}
			if c.relate_types(se.element_type, te.element_type, mut state) == .false_ {
				return .false_
			}
		} else if !te.is_optional {
			return .false_
		}
	}
	return .true_
}

fn (mut c Checker) check_weak_and_excess_properties(source mem.TypeId, target mem.TypeId, sd &TypeData, sm &ResolvedMembers, tm &ResolvedMembers, mut state RelationState) bool {
	// 1. Weak type detection (TS2559): target has properties, all optional, no signatures/indices,
	//    and source has properties with ZERO overlap.
	if tm.props_len > 0 && tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0 && tm.indices_len == 0 {
		mut all_opt := true
		for ti in 0 .. tm.props_len {
			if !c.store.prop_at(tm.props_start + ti).is_optional {
				all_opt = false
				break
			}
		}
		if all_opt && sm.props_len > 0 {
			mut has_common := false
			for si in 0 .. sm.props_len {
				sp := c.store.prop_at(sm.props_start + si)
				if c.store.find_property(tm.props_start, tm.props_len, sp.name_atom) != none {
					has_common = true
					break
				}
			}
			if !has_common {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2559
					state.error_args = [c.type_to_string(source), c.type_to_string(target)]
				}
				return false
			}
		}
	}

	// 2. Excess property check for fresh object literal
	if (sd.object_flags & of_fresh_literal) != 0 && tm.indices_len == 0 && !c.is_empty_object_type(target) {
		for si in 0 .. sm.props_len {
			sp := c.store.prop_at(sm.props_start + si)
			if c.store.find_property(tm.props_start, tm.props_len, sp.name_atom) == none {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2353
					state.error_args = [c.atom_text(sp.name_atom), c.type_to_string(target)]
					if sp.decl_file == c.sf.file_id && sp.decl_node != mem.nil_node_id {
						state.error_node_override = sp.decl_node
					}
				}
				return false
			}
		}
	}
	return true
}

fn (mut c Checker) relate_structured_types(source mem.TypeId, target mem.TypeId, mut state RelationState) Ternary {
	if c.is_global_this_type(source) {
		tm_gt := c.resolve_structured_type_members(target)
		for i in 0 .. tm_gt.props_len {
			tp := c.store.prop_at(tm_gt.props_start + i)
			if sp := c.get_property_of_type(source, tp.name_atom) {
				r := c.relate_types(sp.prop_type, tp.prop_type, mut state)
				if r == .false_ {
					return .false_
				}
			} else if !tp.is_optional {
				return .false_
			}
		}
		if tm_gt.call_sigs_len > 0 || tm_gt.ctor_sigs_len > 0 {
			return .false_
		}
		return .true_
	}
	sm := c.resolve_structured_type_members(source)
	tm := c.resolve_structured_type_members(target)

	// 1. Weak type detection (TS2559): target has properties, all optional, no signatures/indices,
	//    and source has properties with ZERO overlap.
	sd := c.store.get(source)
	td := c.store.get(target)
	// Unwrap transparent NoInfer<T> wrapper during type relations
	if sd.kind == .type_reference && sd.scalar1 >= 1 && sd.type0 != mem.nil_type_id
		&& c.store.get(sd.type0).symbol != nil_global_symbol_id
		&& c.env.get_symbol(c.store.get(sd.type0).symbol).name == 'NoInfer' {
		return c.relate_types(c.store.type_list_at(sd.scalar0), target, mut state)
	}
	if td.kind == .type_reference && td.scalar1 >= 1 && td.type0 != mem.nil_type_id
		&& c.store.get(td.type0).symbol != nil_global_symbol_id
		&& c.env.get_symbol(c.store.get(td.type0).symbol).name == 'NoInfer' {
		return c.relate_types(source, c.store.type_list_at(td.scalar0), mut state)
	}
	if !state.skip_weak_and_excess {
		if !c.check_weak_and_excess_properties(source, target, sd, sm, tm, mut state) {
			return .false_
		}
	}
	// Reset skip_weak_and_excess for nested property relations
	state.skip_weak_and_excess = false

	// Any callable or constructable object (including class constructors) is assignable to `Function`
	if td.symbol != nil_global_symbol_id && (sm.call_sigs_len > 0 || sm.ctor_sigs_len > 0) {
		fn_gid := c.env.lookup_global('Function')
		if fn_gid != nil_global_symbol_id && td.symbol == fn_gid {
			return .true_
		}
	}

	// 3. Properties relation
	exact_opt := c.exact_optional_property_types()
	strict_null := c.strict_null_checks()
	for ti in 0 .. tm.props_len {
		tp := c.store.prop_at(tm.props_start + ti)
		if sp := c.store.find_property(sm.props_start, sm.props_len, tp.name_atom) {
			// Private/protected nominal check
			if (tp.is_private || tp.is_protected || sp.is_private || sp.is_protected)
				&& !c.check_private_protected_property_compatible(sd, td, sp, tp) {
				return .false_
			}
			if sp.is_optional && !tp.is_optional {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2322
					state.error_args = [c.type_to_string(source), c.type_to_string(target)]
				}
				return .false_
			}
			// Check read type
			mut s_prop_ty := sp.prop_type
			mut t_prop_ty := tp.prop_type
			if sp.is_optional && strict_null {
				s_prop_ty = c.get_optional_type(s_prop_ty, true)
			}
			if tp.is_optional && strict_null && !exact_opt {
				t_prop_ty = c.get_optional_type(t_prop_ty, true)
			}
			if c.relate_types(s_prop_ty, t_prop_ty, mut state) == .false_ {
				if state.error_node != mem.nil_node_id && state.error_code == 0
					&& (sd.object_flags & of_object_literal) != 0
					&& sp.decl_file == c.sf.file_id && sp.decl_node != mem.nil_node_id {
					s_err := c.get_widened_type_for_error_reporting(s_prop_ty, t_prop_ty)
					state.error_code = 2322
					state.error_args = [c.type_to_string(s_err), c.type_to_string(t_prop_ty)]
					state.error_node_override = sp.decl_node
				}
				return .false_
			}
			if exact_opt && tp.is_optional && !sp.is_optional {
				// With exactOptionalPropertyTypes, explicit `undefined` cannot be assigned to `{ p?: T }`
				if (c.store.flags(sp.prop_type) & tf_undefined) != 0
					&& (c.store.flags(tp.prop_type) & tf_undefined) == 0 {
					return .false_
				}
			}
		} else if !tp.is_optional {
			// Check if source has string index signature
			if sm.has_string_index {
				if c.relate_types(sm.string_index_ty, tp.prop_type, mut state) == .false_ {
					return .false_
				}
				continue
			}
			is_s_arr_or_tup := c.is_array_type(source) || sd.kind == .tuple
			is_t_arr_or_tup := c.is_array_type(target) || td.kind == .tuple
			is_fn_to_non_fn := sm.call_sigs_len > 0 && tm.call_sigs_len == 0
			if state.error_node != mem.nil_node_id && state.error_code == 0
				&& !state.in_signature && !is_fn_to_non_fn && is_s_arr_or_tup == is_t_arr_or_tup {
				state.error_code = 2741
				state.error_args = [
					c.atom_text(tp.name_atom),
					c.type_to_string(source),
					c.type_to_string(target),
				]
			}
			return .false_
		}
	}

	// 4. Index signatures relation
	for ti in 0 .. tm.indices_len {
		t_ix := c.store.index_at(tm.indices_start + ti)
		t_kt := c.store.get(t_ix.key_type)
		mut matched := false
		for si in 0 .. sm.indices_len {
			s_ix := c.store.index_at(sm.indices_start + si)
			s_kt := c.store.get(s_ix.key_type)
			if s_kt.flags == t_kt.flags || ((s_kt.flags & tf_string) != 0 && (t_kt.flags & tf_number) != 0) {
				matched = true
				if c.relate_types(s_ix.value_type, t_ix.value_type, mut state) == .false_ {
					return .false_
				}
			}
		}
		if !matched {
			// Fresh object literal / interface without explicit index signature:
			// in TS, anonymous object types satisfy index signature if all their properties do;
			// interfaces without index signature fail `TS2322` ("Index signature for type '...' is missing in type '...'").
			if (sd.object_flags & of_interface) != 0 && (sd.object_flags & of_class) == 0 {
				return .false_
			}
			for si in 0 .. sm.props_len {
				sp := c.store.prop_at(sm.props_start + si)
				if c.relate_types(sp.prop_type, t_ix.value_type, mut state) == .false_ {
					return .false_
				}
			}
		}
	}

	// 5. Call signatures relation
	if tm.call_sigs_len > 0 {
		if sm.call_sigs_len == 0 {
			return .false_
		}
		for ti in 0 .. tm.call_sigs_len {
			tsig_id := c.store.sig_list_at(tm.call_sigs_start + ti)
			mut sig_ok := false
			for si in 0 .. sm.call_sigs_len {
				ssig_id := c.store.sig_list_at(sm.call_sigs_start + si)
				if c.relate_signatures(ssig_id, tsig_id, mut state) != .false_ {
					sig_ok = true
					break
				}
			}
			if !sig_ok {
				return .false_
			}
		}
	}

	// 6. Construct signatures relation
	if tm.ctor_sigs_len > 0 {
		if sm.ctor_sigs_len == 0 {
			return .false_
		}
		for ti in 0 .. tm.ctor_sigs_len {
			tsig_id := c.store.sig_list_at(tm.ctor_sigs_start + ti)
			mut sig_ok := false
			for si in 0 .. sm.ctor_sigs_len {
				ssig_id := c.store.sig_list_at(sm.ctor_sigs_start + si)
				if c.relate_signatures(ssig_id, tsig_id, mut state) != .false_ {
					sig_ok = true
					break
				}
			}
			if !sig_ok {
				return .false_
			}
		}
	}

	return .true_
}

fn (c &Checker) has_property_named(props []PropertyInfo, name mem.AtomId) bool {
	for p in props {
		if p.name_atom == name {
			return true
		}
	}
	return false
}

fn (c &Checker) check_private_protected_property_compatible(sd &TypeData, td &TypeData, sp PropertyInfo, tp PropertyInfo) bool {
	if sp.is_private != tp.is_private || sp.is_protected != tp.is_protected {
		return false
	}
	// Must share the declaring class symbol
	if sp.decl_file == tp.decl_file && sp.decl_node == tp.decl_node {
		return true
	}
	if tp.is_protected && sd.symbol != nil_global_symbol_id && td.symbol != nil_global_symbol_id {
		return c.is_derived_from_symbol(sd.symbol, td.symbol)
			|| c.is_derived_from_symbol(td.symbol, sd.symbol)
	}
	return false
}

fn (mut c Checker) relate_signatures(source_id mem.SignatureId, target_id mem.SignatureId, mut state RelationState) Ternary {
	if source_id == target_id {
		return .true_
	}
	ssig := c.store.get_sig(source_id)
	tsig := c.store.get_sig(target_id)
	// Abstract construct signature cannot satisfy concrete construct signature
	if (ssig.flags & sig_abstract) != 0 && (tsig.flags & sig_abstract) == 0 {
		return .false_
	}

	mut eff_ssig := *ssig

	// Instantiate generic source signature with target's type params or inferred from target signature
	if ssig.type_params_len > 0 {
		s_tp := c.store.type_list_slice(ssig.type_params_start, ssig.type_params_len)
		if tsig.type_params_len == ssig.type_params_len {
			t_tp := c.store.type_list_slice(tsig.type_params_start, tsig.type_params_len)
			mapper := c.store.create_type_mapper(s_tp, t_tp)
			inst := c.instantiate_signature(source_id, mapper)
			eff_ssig = *c.store.get_sig(inst)
		} else if tsig.type_params_len == 0 {
			mut s_ctx := c.create_inference_context(s_tp)
			np := if ssig.params_len < tsig.params_len {
				ssig.params_len
			} else {
				tsig.params_len
			}
			for i in 0 .. np {
				sp0 := c.store.sig_param_at(ssig.params_start + i)
				tp0 := c.store.sig_param_at(tsig.params_start + i)
				c.infer_types(mut s_ctx, tp0.param_type, sp0.param_type,
					false, 0)
			}
			if ssig.resolved_ret_type != mem.nil_type_id && tsig.resolved_ret_type != mem.nil_type_id {
				mut has_missing := false
				for info in s_ctx.inferences {
					if info.candidates.len == 0 && info.contra_candidates.len == 0 {
						has_missing = true
						break
					}
				}
				if has_missing {
					c.infer_types(mut s_ctx, tsig.resolved_ret_type, ssig.resolved_ret_type, false,
						0)
				}
			}
			inferred := c.get_inferred_types(mut s_ctx)
			mapper := c.store.create_type_mapper(s_tp, inferred)
			inst := c.instantiate_signature(source_id, mapper)
			eff_ssig = *c.store.get_sig(inst)
		} else {
			return .false_
		}
	}

	was_in_sig := state.in_signature
	state.in_signature = true

	// Source cannot require more parameters than target provides (unless target has rest)
	t_has_rest := tsig.params_len > 0 && c.store.sig_param_at(tsig.params_start + tsig.params_len - 1).is_rest
	if eff_ssig.min_arg_count > tsig.params_len && !t_has_rest {
		state.in_signature = was_in_sig
		return .false_
	}

	strict_fn := c.strict_function_types() && (eff_ssig.flags & sig_is_method) == 0
		&& (tsig.flags & sig_is_method) == 0
	s_has_rest := eff_ssig.params_len > 0 && c.store.sig_param_at(eff_ssig.params_start + eff_ssig.params_len - 1).is_rest

	// Parameter-by-parameter check
	max_p := if eff_ssig.params_len > tsig.params_len { eff_ssig.params_len } else { tsig.params_len }
	for i in 0 .. max_p {
		s_ty := c.get_param_type_at_span(eff_ssig.params_start, eff_ssig.params_len, i, s_has_rest)
		t_ty := c.get_param_type_at_span(tsig.params_start, tsig.params_len, i, t_has_rest)
		if s_ty == mem.nil_type_id || t_ty == mem.nil_type_id {
			break
		}
		if strict_fn {
			// Contravariant: target param assignable to source param
			if c.relate_types(t_ty, s_ty, mut state) == .false_ {
				state.in_signature = was_in_sig
				return .false_
			}
		} else {
			// Bivariant
			if c.relate_types(t_ty, s_ty, mut state) == .false_
				&& c.relate_types(s_ty, t_ty, mut state) == .false_ {
				state.in_signature = was_in_sig
				return .false_
			}
		}
	}

	// Return type check: any return type is assignable to `void`
	t_ret := tsig.resolved_ret_type
	s_ret := eff_ssig.resolved_ret_type
	if t_ret != mem.nil_type_id && s_ret != mem.nil_type_id {
		if (c.store.flags(t_ret) & tf_void) != 0 {
			state.in_signature = was_in_sig
			return .true_
		}
		if c.relate_types(s_ret, t_ret, mut state) == .false_ {
			state.in_signature = was_in_sig
			return .false_
		}
	}
	state.in_signature = was_in_sig
	return .true_
}

fn (c &Checker) get_param_type_at_span(start u32, len u32, idx u32, has_rest bool) mem.TypeId {
	if idx < len {
		p := c.store.sig_param_at(start + idx)
		if p.is_rest {
			return c.get_element_type_of_array_type(p.param_type)
		}
		return p.param_type
	}
	if has_rest && len > 0 {
		last := c.store.sig_param_at(start + len - 1)
		return c.get_element_type_of_array_type(last.param_type)
	}
	return mem.nil_type_id
}

fn (c &Checker) get_param_type_at(params []SignatureParam, idx int, has_rest bool) mem.TypeId {
	if idx < params.len {
		p := params[idx]
		if p.is_rest {
			return c.get_element_type_of_array_type(p.param_type)
		}
		return p.param_type
	}
	if has_rest && params.len > 0 {
		last := params[params.len - 1]
		return c.get_element_type_of_array_type(last.param_type)
	}
	return mem.nil_type_id
}
