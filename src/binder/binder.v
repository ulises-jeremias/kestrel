module binder

import ast
import diag
import fs
import mem
import module as mod
import sync

struct ActiveLabel {
mut:
	break_target    mem.FlowId
	continue_target mem.FlowId
	name            mem.AtomId
	referenced      bool
}

const empty_diagnostics = []diag.Diagnostic{}
const empty_symbol_ids = []mem.SymbolId{}

pub struct BinderAtoms {
pub mut:
	// Synthesized internal / common declaration atoms (valid non-empty when used)
	missing         mem.AtomId
	computed        mem.AtomId
	default_sym     mem.AtomId
	export_equals   mem.AtomId
	export_star     mem.AtomId
	global_sym      mem.AtomId
	fn_sym          mem.AtomId
	cls_sym         mem.AtomId
	type_sym        mem.AtomId
	object_sym      mem.AtomId
	ctor_sym        mem.AtomId
	call_sym        mem.AtomId
	new_sym         mem.AtomId
	index_sym       mem.AtomId
	jsx_attrs_sym   mem.AtomId
	assign_decl_sym mem.AtomId
	prototype       mem.AtomId
	module_kw       mem.AtomId
	exports_kw      mem.AtomId
	// Read-only identifier comparison atoms (empty_atom_id if absent in AtomTable)
	kw_implements    mem.AtomId
	kw_interface     mem.AtomId
	kw_let           mem.AtomId
	kw_package       mem.AtomId
	kw_private       mem.AtomId
	kw_protected     mem.AtomId
	kw_public        mem.AtomId
	kw_static        mem.AtomId
	kw_yield         mem.AtomId
	kw_await         mem.AtomId
	eval_kw          mem.AtomId
	arguments_kw     mem.AtomId
	push_kw          mem.AtomId
	unshift_kw       mem.AtomId
	require_kw       mem.AtomId
	object_kw        mem.AtomId
	define_prop_kw   mem.AtomId
	default_kw       mem.AtomId
	global_kw        mem.AtomId
	const_kw         mem.AtomId
	hash_constructor mem.AtomId
	max_kw_atom      u32
}

@[inline]
fn max_atom_id(a mem.AtomId, b mem.AtomId) u32 {
	return if u32(a) > u32(b) { u32(a) } else { u32(b) }
}

struct BinderAtomsCacheSlot {
mut:
	atoms_ptr   u64
	min_count   int
	has_missing bool
	val         BinderAtoms
}

struct BinderAtomsCache {
mut:
	mu    sync.Mutex
	slots [8]BinderAtomsCacheSlot
	next  int
}

const g_binder_atoms_cache = &BinderAtomsCache{}

@[inline]
fn binder_atoms_has_missing(b &BinderAtoms) bool {
	return b.kw_implements == mem.empty_atom_id || b.kw_interface == mem.empty_atom_id
		|| b.kw_let == mem.empty_atom_id || b.kw_package == mem.empty_atom_id
		|| b.kw_private == mem.empty_atom_id || b.kw_protected == mem.empty_atom_id
		|| b.kw_public == mem.empty_atom_id || b.kw_static == mem.empty_atom_id
		|| b.kw_yield == mem.empty_atom_id || b.kw_await == mem.empty_atom_id
		|| b.eval_kw == mem.empty_atom_id || b.arguments_kw == mem.empty_atom_id
		|| b.push_kw == mem.empty_atom_id || b.unshift_kw == mem.empty_atom_id
		|| b.require_kw == mem.empty_atom_id || b.object_kw == mem.empty_atom_id
		|| b.define_prop_kw == mem.empty_atom_id || b.default_kw == mem.empty_atom_id
		|| b.global_kw == mem.empty_atom_id || b.const_kw == mem.empty_atom_id
		|| b.module_kw == mem.empty_atom_id || b.exports_kw == mem.empty_atom_id
		|| b.hash_constructor == mem.empty_atom_id
}

@[noinline]
fn init_binder_atoms_slow(atoms_in &mem.AtomTable) BinderAtoms {
	mut a := unsafe { atoms_in }
	kw_implements := a.get('implements') or { mem.empty_atom_id }
	kw_interface := a.get('interface') or { mem.empty_atom_id }
	kw_let := a.get('let') or { mem.empty_atom_id }
	kw_package := a.get('package') or { mem.empty_atom_id }
	kw_private := a.get('private') or { mem.empty_atom_id }
	kw_protected := a.get('protected') or { mem.empty_atom_id }
	kw_public := a.get('public') or { mem.empty_atom_id }
	kw_static := a.get('static') or { mem.empty_atom_id }
	kw_yield := a.get('yield') or { mem.empty_atom_id }
	kw_await := a.get('await') or { mem.empty_atom_id }
	mut max_kw := max_atom_id(kw_implements, kw_interface)
	max_kw = if u32(kw_let) > max_kw { u32(kw_let) } else { max_kw }
	max_kw = if u32(kw_package) > max_kw { u32(kw_package) } else { max_kw }
	max_kw = if u32(kw_private) > max_kw { u32(kw_private) } else { max_kw }
	max_kw = if u32(kw_protected) > max_kw { u32(kw_protected) } else { max_kw }
	max_kw = if u32(kw_public) > max_kw { u32(kw_public) } else { max_kw }
	max_kw = if u32(kw_static) > max_kw { u32(kw_static) } else { max_kw }
	max_kw = if u32(kw_yield) > max_kw { u32(kw_yield) } else { max_kw }
	max_kw = if u32(kw_await) > max_kw { u32(kw_await) } else { max_kw }
	return BinderAtoms{
		missing:          a.intern(internal_symbol_name_missing)
		default_sym:      a.intern(internal_symbol_name_default)
		fn_sym:           a.intern(internal_symbol_name_function)
		cls_sym:          a.intern(internal_symbol_name_class)
		type_sym:         a.intern(internal_symbol_name_type)
		object_sym:       a.intern(internal_symbol_name_object)
		call_sym:         a.intern(internal_symbol_name_call)
		prototype:        a.intern('prototype')
		kw_implements:    kw_implements
		kw_interface:     kw_interface
		kw_let:           kw_let
		kw_package:       kw_package
		kw_private:       kw_private
		kw_protected:     kw_protected
		kw_public:        kw_public
		kw_static:        kw_static
		kw_yield:         kw_yield
		kw_await:         kw_await
		eval_kw:          a.get('eval') or { mem.empty_atom_id }
		arguments_kw:     a.get('arguments') or { mem.empty_atom_id }
		push_kw:          a.get('push') or { mem.empty_atom_id }
		unshift_kw:       a.get('unshift') or { mem.empty_atom_id }
		require_kw:       a.get('require') or { mem.empty_atom_id }
		object_kw:        a.get('Object') or { mem.empty_atom_id }
		define_prop_kw:   a.get('defineProperty') or { mem.empty_atom_id }
		default_kw:       a.get('default') or { mem.empty_atom_id }
		global_kw:        a.get('global') or { mem.empty_atom_id }
		const_kw:         a.get('const') or { mem.empty_atom_id }
		module_kw:        a.get('module') or { mem.empty_atom_id }
		exports_kw:       a.get('exports') or { mem.empty_atom_id }
		hash_constructor: a.get('#constructor') or { mem.empty_atom_id }
		max_kw_atom:      max_kw
	}
}

@[noinline]
fn refresh_binder_atoms_missing(atoms_in &mem.AtomTable, mut res BinderAtoms, aptr u64, cur_count int) BinderAtoms {
	mut a := unsafe { atoms_in }
	if res.kw_implements == mem.empty_atom_id {
		res.kw_implements = a.get('implements') or { mem.empty_atom_id }
		if u32(res.kw_implements) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_implements)
		}
	}
	if res.kw_interface == mem.empty_atom_id {
		res.kw_interface = a.get('interface') or { mem.empty_atom_id }
		if u32(res.kw_interface) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_interface)
		}
	}
	if res.kw_let == mem.empty_atom_id {
		res.kw_let = a.get('let') or { mem.empty_atom_id }
		if u32(res.kw_let) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_let)
		}
	}
	if res.kw_package == mem.empty_atom_id {
		res.kw_package = a.get('package') or { mem.empty_atom_id }
		if u32(res.kw_package) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_package)
		}
	}
	if res.kw_private == mem.empty_atom_id {
		res.kw_private = a.get('private') or { mem.empty_atom_id }
		if u32(res.kw_private) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_private)
		}
	}
	if res.kw_protected == mem.empty_atom_id {
		res.kw_protected = a.get('protected') or { mem.empty_atom_id }
		if u32(res.kw_protected) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_protected)
		}
	}
	if res.kw_public == mem.empty_atom_id {
		res.kw_public = a.get('public') or { mem.empty_atom_id }
		if u32(res.kw_public) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_public)
		}
	}
	if res.kw_static == mem.empty_atom_id {
		res.kw_static = a.get('static') or { mem.empty_atom_id }
		if u32(res.kw_static) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_static)
		}
	}
	if res.kw_yield == mem.empty_atom_id {
		res.kw_yield = a.get('yield') or { mem.empty_atom_id }
		if u32(res.kw_yield) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_yield)
		}
	}
	if res.kw_await == mem.empty_atom_id {
		res.kw_await = a.get('await') or { mem.empty_atom_id }
		if u32(res.kw_await) > res.max_kw_atom {
			res.max_kw_atom = u32(res.kw_await)
		}
	}
	if res.eval_kw == mem.empty_atom_id {
		res.eval_kw = a.get('eval') or { mem.empty_atom_id }
	}
	if res.arguments_kw == mem.empty_atom_id {
		res.arguments_kw = a.get('arguments') or { mem.empty_atom_id }
	}
	if res.push_kw == mem.empty_atom_id {
		res.push_kw = a.get('push') or { mem.empty_atom_id }
	}
	if res.unshift_kw == mem.empty_atom_id {
		res.unshift_kw = a.get('unshift') or { mem.empty_atom_id }
	}
	if res.require_kw == mem.empty_atom_id {
		res.require_kw = a.get('require') or { mem.empty_atom_id }
	}
	if res.object_kw == mem.empty_atom_id {
		res.object_kw = a.get('Object') or { mem.empty_atom_id }
	}
	if res.define_prop_kw == mem.empty_atom_id {
		res.define_prop_kw = a.get('defineProperty') or { mem.empty_atom_id }
	}
	if res.default_kw == mem.empty_atom_id {
		res.default_kw = a.get('default') or { mem.empty_atom_id }
	}
	if res.global_kw == mem.empty_atom_id {
		res.global_kw = a.get('global') or { mem.empty_atom_id }
	}
	if res.const_kw == mem.empty_atom_id {
		res.const_kw = a.get('const') or { mem.empty_atom_id }
	}
	if res.module_kw == mem.empty_atom_id {
		res.module_kw = a.get('module') or { mem.empty_atom_id }
	}
	if res.exports_kw == mem.empty_atom_id {
		res.exports_kw = a.get('exports') or { mem.empty_atom_id }
	}
	if res.hash_constructor == mem.empty_atom_id {
		res.hash_constructor = a.get('#constructor') or { mem.empty_atom_id }
	}
	still_missing := binder_atoms_has_missing(&res)
	mut cache := g_binder_atoms_cache
	cache.mu.@lock()
	for j in 0 .. 8 {
		mut s2 := &cache.slots[j]
		if s2.atoms_ptr == aptr {
			s2.val = res
			s2.min_count = cur_count
			s2.has_missing = still_missing
			break
		}
	}
	cache.mu.unlock()
	return res
}

@[noinline]
fn insert_binder_atoms_cache(atoms_in &mem.AtomTable, aptr u64) BinderAtoms {
	fresh := init_binder_atoms_slow(atoms_in)
	fresh_missing := binder_atoms_has_missing(&fresh)
	fresh_count := if fresh_missing { atoms_in.count() } else { 0 }
	mut cache := g_binder_atoms_cache
	cache.mu.@lock()
	mut target := -1
	for i in 0 .. 8 {
		if cache.slots[i].atoms_ptr == aptr || cache.slots[i].atoms_ptr == 0 {
			target = i
			break
		}
	}
	if target < 0 {
		target = cache.next
		cache.next = (cache.next + 1) & 7
	}
	cache.slots[target] = BinderAtomsCacheSlot{
		atoms_ptr:   aptr
		min_count:   fresh_count
		has_missing: fresh_missing
		val:         fresh
	}
	cache.mu.unlock()
	return fresh
}

pub fn init_binder_atoms(atoms_in &mem.AtomTable) BinderAtoms {
	if isnil(atoms_in) {
		return BinderAtoms{}
	}
	aptr := u64(voidptr(atoms_in))
	mut cache := g_binder_atoms_cache
	cache.mu.@lock()
	for i in 0 .. 8 {
		slot := &cache.slots[i]
		if slot.atoms_ptr == aptr
			&& atoms_in.equals_str(slot.val.default_sym, internal_symbol_name_default)
			&& atoms_in.equals_str(slot.val.prototype, 'prototype') {
			if !slot.has_missing {
				res := slot.val
				cache.mu.unlock()
				return res
			}
			cur_count := atoms_in.count()
			if cur_count == slot.min_count {
				res := slot.val
				cache.mu.unlock()
				return res
			}
			mut res := slot.val
			cache.mu.unlock()
			return refresh_binder_atoms_missing(atoms_in, mut res, aptr, cur_count)
		}
	}
	cache.mu.unlock()
	return insert_binder_atoms_cache(atoms_in, aptr)
}

struct ExpandoAssignmentInfo {
	node                  mem.NodeId
	container             mem.NodeId
	block_scope_container mem.NodeId
}

struct DeferredJSTypedefInfo {
	tag                   mem.NodeId
	host                  mem.NodeId
	container             mem.NodeId
	block_scope_container mem.NodeId
}

struct PosNodeEntry {
	key  i64
	node mem.NodeId
}

fn lookup_pos_node(entries []PosNodeEntry, key i64) ?mem.NodeId {
	for e in entries {
		if e.key == key {
			return e.node
		}
	}
	return none
}

@[nocopy]
pub struct Binder {
pub mut:
	sf                              &ast.SourceFileData = unsafe { nil }
	bound                           &BoundFile          = unsafe { nil }
	cached                          &BinderAtoms        = unsafe { nil }
	words                           &u32                = unsafe { nil }
	list_metas_ptr                  &ast.NodeListMeta   = unsafe { nil }
	list_nodes_ptr                  &mem.NodeId         = unsafe { nil }
	list_metas_len                  int
	max_kw_atom                     u32
	container                       mem.NodeId
	this_container                  mem.NodeId
	block_scope_container           mem.NodeId
	flow_container                  mem.NodeId
	last_container                  mem.NodeId
	current_flow                    mem.FlowId
	current_break_target            mem.FlowId
	current_continue_target         mem.FlowId
	current_return_target           mem.FlowId
	current_true_target             mem.FlowId
	current_false_target            mem.FlowId
	current_nullish_target          mem.FlowId
	current_falsy_target            mem.FlowId
	current_exception_target        mem.FlowId
	pre_switch_case_flow            mem.FlowId
	active_labels                   []ActiveLabel
	label_base                      int
	emit_flags                      ast.NodeFlags
	seen_this_keyword               bool
	has_explicit_return             bool
	has_flow_effects                bool
	in_assignment_pattern           bool
	seen_parse_error                bool
	has_parse_diags                 bool
	seen_common_js_module_indicator bool
	skip_cjs_indicator              bool
	has_module_cache                bool
	file_is_strict                  bool
	in_js_file                      bool
	skip_flow                       bool
	suppress_ident_flow             bool
	pass_mask                       u8
	not_const_enum_only_modules     []mem.SymbolId
	module_instance_cache           UnmanagedMapU32
	module_ancestors                []mem.NodeId
	free_labels                     []mem.FlowId
	expando_assignments             []ExpandoAssignmentInfo
	deferred_js_typedefs            []DeferredJSTypedefInfo
	js_reparsed_by_pos              []PosNodeEntry
	js_imports_by_pos               []PosNodeEntry
}

// ============================================================================
// Public Entrypoints (Thread-safe per-file binding)
// ============================================================================

// bind_source_file binds `sf` into a returned BoundFile.
pub fn bind_source_file(sf &ast.SourceFileData, opts mod.CompilerOptions) BoundFile {
	mut out := BoundFile{}
	bind_source_file_into(mut out, sf, opts)
	return out
}

// bind_source_file_into binds `sf` directly into caller-owned `out`.
pub fn bind_source_file_into(mut out BoundFile, sf &ast.SourceFileData, opts mod.CompilerOptions) {
	eff_atoms := if isnil(sf.tree.atoms) {
		mem.new_atom_table()
	} else {
		unsafe { sf.tree.atoms }
	}
	mut cached := init_binder_atoms(eff_atoms)
	unsafe {
		C.memset(voidptr(&out), 0, sizeof(BoundFile))
	}
	bind_source_file_with_atoms_ptr_into_zeroed_ref(mut out, sf, &opts, eff_atoms, mut
		cached)
}

// bind_source_file_with_atoms binds `sf` using pre-resolved atoms into a returned BoundFile.
pub fn bind_source_file_with_atoms(sf &ast.SourceFileData, opts mod.CompilerOptions, eff_atoms &mem.AtomTable, cached BinderAtoms) BoundFile {
	mut out := BoundFile{}
	bind_source_file_with_atoms_into(mut out, sf, opts, eff_atoms, cached)
	return out
}

// bind_source_file_with_atoms_into zeroes `out` and binds `sf` directly in place.
pub fn bind_source_file_with_atoms_into(mut out BoundFile, sf &ast.SourceFileData, opts mod.CompilerOptions, eff_atoms &mem.AtomTable, cached BinderAtoms) {
	unsafe {
		C.memset(voidptr(&out), 0, sizeof(BoundFile))
	}
	bind_source_file_with_atoms_into_zeroed(mut out, sf, opts, eff_atoms, cached)
}

// bind_source_file_into_zeroed binds `sf` directly into a caller-zeroed (e.g. calloc) `out`
// without clearing `out` a second time or copying BoundFile by value.
pub fn bind_source_file_into_zeroed(mut out BoundFile, sf &ast.SourceFileData, opts mod.CompilerOptions) {
	eff_atoms := if isnil(sf.tree.atoms) {
		mem.new_atom_table()
	} else {
		unsafe { sf.tree.atoms }
	}
	mut cached := init_binder_atoms(eff_atoms)
	bind_source_file_with_atoms_ptr_into_zeroed_ref(mut out, sf, &opts, eff_atoms, mut
		cached)
}

// bind_source_file_with_atoms_into_zeroed binds `sf` using pre-resolved atoms directly into zeroed `out`.
pub fn bind_source_file_with_atoms_into_zeroed(mut out BoundFile, sf &ast.SourceFileData, opts mod.CompilerOptions, eff_atoms &mem.AtomTable, cached BinderAtoms) {
	mut local_cached := cached
	bind_source_file_with_atoms_ptr_into_zeroed_ref(mut out, sf, &opts, eff_atoms, mut
		local_cached)
}

// bind_source_file_into_zeroed_ref binds `sf` using `&opts` directly into caller-zeroed `out`.
pub fn bind_source_file_into_zeroed_ref(mut out BoundFile, sf &ast.SourceFileData, opts &mod.CompilerOptions) {
	eff_atoms := if isnil(sf.tree.atoms) {
		mem.new_atom_table()
	} else {
		unsafe { sf.tree.atoms }
	}
	mut cached := init_binder_atoms(eff_atoms)
	bind_source_file_with_atoms_ptr_into_zeroed_ref(mut out, sf, opts, eff_atoms, mut
		cached)
}

// bind_source_file_into_uninit_ref binds `sf` using `&opts` directly into caller-allocated `out`
// without requiring `out` to be pre-zeroed by calloc (initializes all live fields in place).
pub fn bind_source_file_into_uninit_ref(mut out BoundFile, sf &ast.SourceFileData, opts &mod.CompilerOptions) {
	eff_atoms := if isnil(sf.tree.atoms) {
		mem.new_atom_table()
	} else {
		unsafe { sf.tree.atoms }
	}
	mut cached := init_binder_atoms(eff_atoms)
	out.symbol = mem.nil_symbol_id
	out.locals = nil_symbol_table_id
	out.global_exports = nil_symbol_table_id
	out.has_expando_assignments = false
	out.has_global_aug = false
	out.unmanaged_decl_arena = false
	out.symbol_count = 0
	out.flow_count = 0
	out.unreachable_flow = mem.nil_flow_id
	out.flow_alias_bloom = [4]u64{}
	out.has_flow_alias_bloom = false
	out.atom_bloom_ptr = unsafe { nil }
	out.atom_bloom_mask = 0
	out.u_local_sym = UnmanagedMapU32{}
	out.u_locals = UnmanagedMapU32{}
	out.u_next_cont = UnmanagedMapU32{}
	out.u_flow = UnmanagedMapU32{}
	out.u_end_flow = UnmanagedMapU32{}
	out.u_ret_flow = UnmanagedMapU32{}
	out.u_fall_flow = UnmanagedMapU32{}
	out.u_add_flags = UnmanagedMapU32{}
	out.u_clr_flags = UnmanagedMapU32{}
	out.node_to_jsdoc_throws = unsafe { empty_flat_map_u32 }
	bind_source_file_with_atoms_ptr_into_zeroed_ref(mut out, sf, opts, eff_atoms, mut
		cached)
}

// bind_source_file_with_atoms_into_zeroed_ref binds `sf` using pre-resolved atoms and `&opts` into `out`.
@[noinline]
pub fn bind_source_file_with_atoms_into_zeroed_ref(mut out BoundFile, sf &ast.SourceFileData, opts &mod.CompilerOptions, eff_atoms &mem.AtomTable, cached BinderAtoms) {
	mut local_cached := cached
	bind_source_file_with_atoms_ptr_into_zeroed_ref(mut out, sf, opts, eff_atoms, mut
		local_cached)
}

@[noinline]
fn populate_js_reparsed_maps(mut b Binder, sf &ast.SourceFileData) {
	for nid, _ in sf.jsdoc_cache {
		n := mem.NodeId(nid)
		k := sf.kind(n)
		key := (i64(sf.pos(n)) << 32) | i64(u32(sf.end(n)))
		if k == .js_type_alias_declaration {
			b.js_reparsed_by_pos << PosNodeEntry{
				key:  key
				node: n
			}
		} else if k == .js_import_declaration {
			b.js_imports_by_pos << PosNodeEntry{
				key:  key
				node: n
			}
		}
	}
}

@[noinline]
fn sort_bound_assignments(mut assignments []AssignmentInfo) {
	mut is_sorted := true
	for i := 1; i < assignments.len; i++ {
		if assignments[i].pos < assignments[i - 1].pos {
			is_sorted = false
			break
		}
	}
	if !is_sorted {
		assignments.sort(a.pos < b.pos)
	}
}

@[noinline]
fn bind_source_file_with_atoms_ptr_into_zeroed_ref(mut out BoundFile, sf &ast.SourceFileData, opts &mod.CompilerOptions, eff_atoms &mem.AtomTable, mut cached BinderAtoms) {
	file_strict := opts.always_strict != .ts_false
		|| sf.external_module_indicator != mem.nil_node_id
		|| find_use_strict_prologue(sf, fast_stmts_of(sf, sf.root))
	raw_nodes := if sf.node_count > 0 { sf.node_count } else { 0 }
	est_syms := if sf.is_declaration_file {
		c := (raw_nodes >> 3) + (raw_nodes >> 5) + 4
		if c > 8 { c } else { 8 }
	} else {
		c := (raw_nodes >> 3) + (raw_nodes >> 4) + 4
		if c > 8 { c } else { 8 }
	}
	est_flows := if sf.is_declaration_file {
		0
	} else if (raw_nodes >> 2) + 8 > 8 {
		(raw_nodes >> 2) + 8
	} else {
		8
	}
	est_flow_map := if sf.is_declaration_file {
		0
	} else {
		c := (int(sf.identifier_count) >> 1) + (int(sf.identifier_count) >> 2) +
			int((u64(raw_nodes) * 21846) >> 18)
		if c > 8 { c } else { 8 }
	}
	est_tables := if (est_syms >> 1) + 2 > 4 { (est_syms >> 1) + 2 } else { 4 }
	est_ak := if raw_nodes <= 12 {
		8
	} else {
		c := est_syms + (est_syms >> 2)
		if c > 16 { c } else { 16 }
	}
	use_small_tables := true
	skip_flow := sf.is_declaration_file

	unsafe {
		mut sf_slot := &&ast.SourceFileData(voidptr(&out.sf))
		*sf_slot = sf
	}
	out.atoms = unsafe { eff_atoms }
	init_symbol_slab_into(mut out.symbols, est_syms)
	init_symbol_table_pool_ex_into(mut out.symbol_tables, est_tables, est_ak, use_small_tables)
	out.use_unmanaged_maps = use_small_tables
	init_flow_pool_into(mut out.flows, est_flows)
	out.bind_diagnostics = unsafe { empty_diagnostics }
	out.ambient_modules = []AmbientModuleInfo{}
	out.pattern_ambient_modules = []PatternAmbientModule{}
	out.module_augmentations = unsafe { empty_node_ids }
	out.module_export_symbols = unsafe { empty_symbol_ids }
	out.js_doc_throws = []JSDocThrowsInfo{}
	out.external_module_indicator = sf.external_module_indicator
	out.common_js_module_indicator = sf.common_js_module_indicator
	out.assignments = []AssignmentInfo{}
	out.private_name_classes = unsafe { empty_node_ids }
	out.decl_arena = unsafe { empty_node_ids }
	out.lazy_init_mask = bf_lazy_sentinel | bf_atoms_cached | bf_map_symbol | (if est_flow_map > 0 {
		bf_map_flow
	} else {
		u16(0)
	})
	out.cached_default_atom = cached.default_sym
	out.cached_global_atom = cached.global_kw
	out.cached_const_atom = cached.const_kw
	out.flow_alias_bloom = [4]u64{}
	out.has_flow_alias_bloom = false
	out.atom_bloom_ptr = unsafe { nil }
	out.atom_bloom_mask = 0
	mem.pin_compact_arena()
	out.u_sym = new_unmanaged_map_u32(est_syms)
	if est_flow_map > 0 {
		max_uid := if !isnil(sf) && sf.tree.next_id > 1 {
			int(sf.tree.next_id - 1)
		} else {
			sf.node_count
		}
		if max_uid > 0 && est_flow_map * 3 >= max_uid {
			init_flow_dense_by_node(mut out.flows, max_uid)
		} else {
			out.u_flow = new_unmanaged_map_u32(est_flow_map)
		}
	}

	mut b := Binder{
		sf:                          unsafe { sf }
		bound:                       unsafe { &out }
		cached:                      unsafe { &cached }
		words:                       unsafe { &u32(sf.tree.pool.words.data) }
		list_metas_ptr:              unsafe { &ast.NodeListMeta(sf.tree.list_metas.data) }
		list_nodes_ptr:              unsafe { &mem.NodeId(sf.tree.list_nodes.data) }
		list_metas_len:              sf.tree.list_metas.len
		max_kw_atom:                 cached.max_kw_atom
		file_is_strict:              file_strict
		in_js_file:                  sf.is_js()
		skip_flow:                   skip_flow
		pass_mask:                   if skip_flow {
			bkf_passthrough_always | bkf_passthrough_skip_flow
		} else {
			bkf_passthrough_always
		}
		skip_cjs_indicator:          sf.external_module_indicator != mem.nil_node_id
			&& sf.external_module_indicator != sf.root
		has_parse_diags:             sf.parse_diagnostics.len != 0
		not_const_enum_only_modules: unsafe { empty_symbol_ids }
		module_instance_cache:       UnmanagedMapU32{}
		module_ancestors:            unsafe { empty_node_ids }
		free_labels:                 unsafe { empty_flow_ids }
	}

	if _unlikely_(sf.is_js() && sf.jsdoc_cache.len > 0) {
		populate_js_reparsed_maps(mut b, sf)
	}

	if !skip_flow {
		b.bound.unreachable_flow = b.new_flow_node(flow_unreachable)
	}
	b.bind(sf.root)
	if _unlikely_(b.expando_assignments.len > 0) {
		b.bind_deferred_expando_assignments()
	}

	b.bound.locals = b.bound.locals_of(sf.root)

	if _unlikely_(b.bound.assignments.len > 1) {
		sort_bound_assignments(mut b.bound.assignments)
	}
	b.bound.symbol_count = u32(b.bound.symbols.count())
	b.bound.flow_count = u32(b.bound.flows.count())
	if !opts.no_check.is_true() && !b.bound.has_expando_assignments
		&& b.bound.symbols.items.len >= 24 && b.bound.symbols.items.len <= 8192 {
		b.bound.build_atom_bloom()
	}
	b.bound.freeze()

	unsafe {
		if b.active_labels.cap > 0 {
			b.active_labels.free()
		}
		if b.free_labels.cap > 0 {
			b.free_labels.free()
		}
		if b.expando_assignments.cap > 0 {
			b.expando_assignments.free()
		}
		if b.deferred_js_typedefs.cap > 0 {
			b.deferred_js_typedefs.free()
		}
		if b.not_const_enum_only_modules.cap > 0 {
			b.not_const_enum_only_modules.free()
		}
		if b.has_module_cache {
			b.module_instance_cache.free()
		}
		if b.module_ancestors.cap > 0 {
			b.module_ancestors.free()
		}
		if b.js_reparsed_by_pos.cap > 0 {
			b.js_reparsed_by_pos.free()
		}
		if b.js_imports_by_pos.cap > 0 {
			b.js_imports_by_pos.free()
		}
	}
}

struct ParallelBindState {
mut:
	next_idx int
	mu       &sync.Mutex
	results  []BoundFile
}

// bind_source_files_parallel binds multiple frozen SourceFileData instances concurrently
// across worker threads, preserving deterministic ordering in the returned slice.
pub fn bind_source_files_parallel(files []&ast.SourceFileData, opts mod.CompilerOptions, worker_count int) []BoundFile {
	if files.len == 0 {
		return []BoundFile{}
	}
	first_atoms := if isnil(files[0].tree.atoms) {
		mem.new_atom_table()
	} else {
		unsafe { files[0].tree.atoms }
	}
	shared_cached := init_binder_atoms(first_atoms)

	mut results := []BoundFile{len: files.len}
	if worker_count <= 1 || files.len <= 1 {
		for i, f in files {
			if f.tree.atoms == first_atoms {
				results[i] = bind_source_file_with_atoms(f, opts, first_atoms, shared_cached)
			} else {
				results[i] = bind_source_file(f, opts)
			}
		}
		return results
	}
	n_workers := if worker_count < files.len { worker_count } else { files.len }
	mut order := []int{len: files.len, init: index}
	if files.len > n_workers {
		order.sort_with_compare(fn [files] (a &int, b &int) int {
			na := files[*a].node_count
			nb := files[*b].node_count
			if na > nb {
				return -1
			}
			if na < nb {
				return 1
			}
			return 0
		})
	}
	chunk_size := if files.len >= n_workers * 16 { 4 } else { 1 }
	mut state := &ParallelBindState{
		mu:      sync.new_mutex()
		results: results
	}
	mut threads := []thread{cap: n_workers}
	for _ in 0 .. n_workers {
		threads << spawn fn [files, order, opts, first_atoms, shared_cached, chunk_size, mut state] () {
			for {
				state.mu.lock()
				start := state.next_idx
				if start >= order.len {
					state.mu.unlock()
					break
				}
				mut end := start + chunk_size
				if end > order.len {
					end = order.len
				}
				state.next_idx = end
				state.mu.unlock()
				for k in start .. end {
					idx := order[k]
					f := files[idx]
					if f.tree.atoms == first_atoms {
						state.results[idx] = bind_source_file_with_atoms(f, opts, first_atoms,
							shared_cached)
					} else {
						state.results[idx] = bind_source_file(f, opts)
					}
				}
			}
		}()
	}
	for t in threads {
		t.wait()
	}
	return state.results
}

// ============================================================================
// Internals: Atoms, Symbols, Tables, Flags
// ============================================================================

@[inline]
fn (mut b Binder) intern(s string) mem.AtomId {
	if s == '' {
		return mem.empty_atom_id
	}
	mut a := unsafe { b.bound.atoms }
	return a.intern(s)
}

@[direct_array_access]
fn (mut b Binder) intern_quoted(s string) mem.AtomId {
	mut a := unsafe { b.bound.atoms }
	if s.len <= 254 {
		mut buf := [256]u8{}
		buf[0] = `"`
		if s != '' {
			unsafe {
				C.memcpy(&buf[1], s.str, uint(s.len))
			}
		}
		buf[s.len + 1] = `"`
		return a.intern_ptr(&buf[0], s.len + 2)
	}
	return a.intern('"${s}"')
}

@[inline]
fn (mut b Binder) atom_text(atom mem.AtomId) string {
	if atom == mem.empty_atom_id {
		return ''
	}
	mut a := unsafe { b.bound.atoms }
	return a.text_view(atom)
}

@[inline]
fn (mut b Binder) add_node_flags(node mem.NodeId, flags ast.NodeFlags) {
	if node == mem.nil_node_id || flags == 0 {
		return
	}
	b.bound.add_flags(node, flags)
}

@[inline]
fn (mut b Binder) clear_node_flags(node mem.NodeId, flags ast.NodeFlags) {
	if node == mem.nil_node_id || flags == 0 {
		return
	}
	b.bound.clear_flags(node, flags)
}

@[inline]
fn (b &Binder) node_flags(node mem.NodeId) ast.NodeFlags {
	return b.bound.node_flags_of(node)
}

fn (mut b Binder) new_symbol(flags SymbolFlags, name_atom mem.AtomId) mem.SymbolId {
	return b.bound.symbols.alloc(flags, name_atom)
}

@[noinline]
fn (mut b Binder) new_symbol_str(flags SymbolFlags, name string) mem.SymbolId {
	atom := b.intern(name)
	return b.bound.symbols.alloc(flags, atom)
}

fn (mut b Binder) get_locals(container mem.NodeId) SymbolTableId {
	mut locals := b.bound.locals_of(container)
	if locals == nil_symbol_table_id {
		count := statement_count(b.sf, container)
		locals = b.bound.symbol_tables.alloc(count)
		b.bound.set_locals(container, locals)
	}
	return locals
}

fn (mut b Binder) get_members(sym_id mem.SymbolId, cap_hint int) SymbolTableId {
	mut sym := b.bound.symbols.get_mut(sym_id)
	if sym.members == nil_symbol_table_id {
		sym.members = b.bound.symbol_tables.alloc(cap_hint)
	}
	return sym.members
}

fn (mut b Binder) get_exports(sym_id mem.SymbolId, cap_hint int) SymbolTableId {
	mut sym := b.bound.symbols.get_mut(sym_id)
	if sym.exports == nil_symbol_table_id {
		sym.exports = b.bound.symbol_tables.alloc(cap_hint)
	}
	return sym.exports
}

fn (mut b Binder) get_container_members(container mem.NodeId) SymbolTableId {
	sym_id := b.bound.symbol_of(container)
	k := b.sf.kind(container)
	hint := match k {
		.class_declaration, .class_expression, .interface_declaration, .type_literal {
			b.sf.tree.list_len(fast_members_of(b.sf, container))
		}
		.object_literal_expression, .jsx_attributes {
			b.sf.tree.list_len(fast_props_of(b.sf, container))
		}
		else {
			4
		}
	}
	return b.get_members(sym_id, hint)
}

fn (mut b Binder) get_container_exports(container mem.NodeId) SymbolTableId {
	sym_id := b.bound.symbol_of(container)
	hint := if b.sf.kind(container) == .enum_declaration {
		b.sf.tree.list_len(fast_members_of(b.sf, container))
	} else {
		statement_count(b.sf, container)
	}
	return b.get_exports(sym_id, hint)
}

fn statement_count(sf &ast.SourceFileData, container mem.NodeId) int {
	k := sf.kind(container)
	if k == .source_file {
		return sf.tree.list_len(fast_stmts_of(sf, container))
	}
	if k == .module_declaration {
		body := fast_body_of(sf, container)
		if body != mem.nil_node_id {
			return sf.tree.list_len(fast_stmts_of(sf, body))
		}
	}
	return 4
}

@[inline]
fn (b &Binder) is_external_or_common_js_module() bool {
	return b.sf.external_module_indicator != mem.nil_node_id || b.seen_common_js_module_indicator
}

// ============================================================================
// Symbol Declaration & Merging (declareSymbol / declareSymbolEx)
// ============================================================================

fn (mut b Binder) declare_symbol(table SymbolTableId, parent mem.SymbolId, node mem.NodeId, includes SymbolFlags, excludes SymbolFlags) mem.SymbolId {
	return b.declare_symbol_ex(table, parent, node, includes, excludes, false, false)
}

@[noinline]
fn (mut b Binder) ensure_computed_atom() mem.AtomId {
	if b.cached.computed == mem.empty_atom_id {
		b.cached.computed = b.intern(internal_symbol_name_computed)
	}
	return b.cached.computed
}

@[noinline]
fn (mut b Binder) declare_missing_symbol_ex(parent mem.SymbolId, node mem.NodeId, includes SymbolFlags, val_decl mem.NodeId) mem.SymbolId {
	symbol := b.bound.symbols.alloc_decl(includes, b.cached.missing, node, parent, val_decl)
	b.bound.set_symbol_nonzero(node, symbol)
	return symbol
}

@[noinline]
fn (mut b Binder) resolve_decl_name_atom_cold(parent mem.SymbolId, node mem.NodeId, k ast.SyntaxKind, is_computed_name bool) mem.AtomId {
	if is_computed_name {
		return b.ensure_computed_atom()
	}
	if parent != mem.nil_symbol_id
		&& (k == .function_declaration || k == .class_declaration
			|| k == .interface_declaration || k == .export_specifier)
		&& (((k == .function_declaration || k == .class_declaration || k == .interface_declaration)
			&& has_syntactic_modifier(b.sf, node, ast.mf_default))
			|| (k == .export_specifier
				&& module_export_name_is_default_atom(b.sf, fast_name_of(b.sf, node),
					b.cached.default_kw))) {
		b.bound.lazy_init_mask |= bf_has_default_export
		return b.cached.default_sym
	}
	return b.get_declaration_name_atom_slow(node)
}

@[direct_array_access; noinline]
fn (mut b Binder) declare_symbol_ex(table SymbolTableId, parent mem.SymbolId, node mem.NodeId, includes SymbolFlags, excludes SymbolFlags, is_replaceable_by_method bool, is_computed_name bool) mem.SymbolId {
	words := b.words
	w0 := unsafe { words[node] }
	k := unsafe { ast.SyntaxKind(u16(w0 & 0xffff)) }
	cls := u8((w0 >> 16) & 0xff)

	mut name_atom := mem.empty_atom_id
	name_off := int(ast.slot_name[cls])
	can_fast_ident := _likely_(!is_computed_name && name_off >= 0
		&& !(parent != mem.nil_symbol_id && (k == .function_declaration || k == .class_declaration
			|| k == .interface_declaration || k == .export_specifier))
		&& k != .module_declaration && k != .binary_expression && k != .call_expression
		&& k != .export_assignment)
	if can_fast_ident {
		name := unsafe { mem.NodeId(words[int(node) + mem.node_header_words + name_off]) }
		if _likely_(name != mem.nil_node_id
			&& unsafe { u16(words[name] & 0xffff) } == u16(ast.SyntaxKind.identifier)) {
			name_atom = unsafe { mem.AtomId(words[int(name) + mem.node_header_words]) }
		} else {
			name_atom = b.get_declaration_name_atom_slow(node)
		}
	} else {
		name_atom = b.resolve_decl_name_atom_cold(parent, node, k, is_computed_name)
	}

	val_decl := if (includes & sym_value) != 0 { node } else { mem.nil_node_id }
	if _unlikely_(name_atom == b.cached.missing || name_atom == mem.empty_atom_id) {
		return b.declare_missing_symbol_ex(parent, node, includes, val_decl)
	}

	init_flags := includes | (if is_replaceable_by_method {
		sym_replaceable_by_method
	} else {
		sym_none
	})
	symbol, is_new := b.bound.symbol_tables.get_or_insert_new_decl(table, name_atom, mut b.bound.symbols,
		init_flags, node, parent, val_decl)
	if _likely_(is_new) {
		if _likely_(b.bound.use_unmanaged_maps) {
			b.bound.u_sym.set_nonzero(u32(node), u32(symbol))
		} else {
			b.bound.set_symbol_nonzero(node, symbol)
		}
		return symbol
	}
	return b.declare_existing_symbol_ex(table, parent, node, k, name_atom, symbol, includes,
		excludes, is_replaceable_by_method)
}

@[noinline]
fn (mut b Binder) declare_existing_symbol_ex(table SymbolTableId, parent mem.SymbolId, node mem.NodeId, k ast.SyntaxKind, name_atom mem.AtomId, existing mem.SymbolId, includes SymbolFlags, excludes SymbolFlags, is_replaceable_by_method bool) mem.SymbolId {
	mut symbol := existing
	sym_flags := b.bound.symbols.get(symbol).flags
	if is_replaceable_by_method && (sym_flags & sym_replaceable_by_method) == 0 {
		return symbol
	}
	if _unlikely_((sym_flags & excludes) != 0) {
		if (sym_flags & sym_replaceable_by_method) != 0 {
			symbol = b.new_symbol(sym_none, name_atom)
			b.bound.symbol_tables.set(table, name_atom, symbol)
		} else if !(((includes & sym_variable) != 0 && (sym_flags & sym_assignment) != 0)
			|| ((includes & sym_assignment) != 0 && (sym_flags & sym_variable) != 0)) {
			is_default_export := has_syntactic_modifier(b.sf, node, ast.mf_default)
				|| (k == .export_specifier
					&& module_export_name_is_default_atom(b.sf, fast_name_of(b.sf, node), b.cached.default_kw))
			b.report_redeclaration_conflict(symbol, sym_flags, node, k, includes,
				is_default_export)
			symbol = b.new_symbol(sym_none, name_atom)
		}
	}
	b.add_declaration_to_symbol(symbol, node, includes)
	mut sym_mut := b.bound.symbols.get_mut(symbol)
	if sym_mut.parent == mem.nil_symbol_id {
		sym_mut.parent = parent
	}
	return symbol
}

@[noinline]
fn (mut b Binder) report_redeclaration_conflict(symbol mem.SymbolId, sym_flags SymbolFlags, node mem.NodeId, k ast.SyntaxKind, includes SymbolFlags, is_default_export bool) {
	mut msg_code := if (sym_flags & sym_block_scoped_variable) != 0 {
		u32(2451) // Cannot redeclare block-scoped variable '{0}'.
	} else {
		u32(2300) // Duplicate identifier '{0}'.
	}
	mut message_needs_name := true
	if (sym_flags & sym_enum) != 0 || (includes & sym_enum) != 0 {
		msg_code = 2567 // Enum declarations can only merge with namespace or other enum declarations.
		message_needs_name = false
	}

	n_decls := b.bound.decl_count(symbol)
	is_exp_assign_default := k == .export_assignment
		&& !b.sf.tree.has_bit(node, ast.nb_is_export_equals)
	multiple_default_exports := n_decls > 0 && (is_default_export || is_exp_assign_default)
	if multiple_default_exports {
		msg_code = 2528 // A module cannot have multiple default exports.
		message_needs_name = false
	}

	mut decl_name := get_name_of_declaration(b.sf, node)
	if decl_name == mem.nil_node_id {
		decl_name = node
	}
	mut d := if message_needs_name {
		b.create_diagnostic_for_node(decl_name, msg_code, b.get_display_name(node))
	} else {
		b.create_diagnostic_for_node(decl_name, msg_code)
	}

	if k == .type_alias_declaration && b.sf.tree.node_is_missing(fast_type_of(b.sf, node))
		&& has_syntactic_modifier(b.sf, node, ast.mf_export)
		&& (sym_flags & (sym_alias | sym_type | sym_namespace)) != 0 {
		tname := b.sf.tree.text_of(fast_name_of(b.sf, node))
		d.related << b.create_diagnostic_for_node(node, 1369, 'export type { ${tname} }')
	}

	for index := 0; index < n_decls; index++ {
		prev_decl := b.bound.decl_at(symbol, index)
		mut pdecl_node := get_name_of_declaration(b.sf, prev_decl)
		if pdecl_node == mem.nil_node_id {
			pdecl_node = prev_decl
		}
		mut prev_d := if message_needs_name {
			b.create_diagnostic_for_node(pdecl_node, msg_code, b.get_display_name(prev_decl))
		} else {
			b.create_diagnostic_for_node(pdecl_node, msg_code)
		}
		if multiple_default_exports {
			rel_code := if index == 0 { u32(2753) } else { u32(6204) }
			prev_d.related << b.create_diagnostic_for_node(decl_name, rel_code)
		}
		b.add_diagnostic(prev_d)
		if multiple_default_exports {
			d.related << b.create_diagnostic_for_node(pdecl_node, 2752)
		}
	}
	b.add_diagnostic(d)

	// When get/set accessor conflicts with non-accessor or different kind,
	// mark existing symbol as full accessor so subsequent ones also conflict.
	if (sym_flags & sym_accessor) != 0
		&& (sym_flags & sym_accessor) != (includes & sym_accessor) {
		b.bound.symbols.get_mut(symbol).flags |= sym_accessor
	}
}

@[inline]
fn (mut b Binder) get_declaration_name_atom(node mem.NodeId) mem.AtomId {
	return b.get_declaration_name_atom_k(node, b.sf.kind(node))
}

@[inline]
fn (mut b Binder) get_declaration_name_atom_k(node mem.NodeId, k ast.SyntaxKind) mem.AtomId {
	if _likely_(k != .module_declaration && k != .binary_expression && k != .call_expression
		&& k != .export_assignment) {
		name := fast_name_of(b.sf, node)
		if _likely_(name != mem.nil_node_id && b.sf.kind(name) == .identifier) {
			return fast_ident_atom(b.sf, name)
		}
	}
	return b.get_declaration_name_atom_slow(node)
}

@[noinline]
fn (mut b Binder) get_declaration_name_atom_slow(node mem.NodeId) mem.AtomId {
	k := b.sf.kind(node)
	if k == .export_assignment {
		if b.sf.tree.has_bit(node, ast.nb_is_export_equals) {
			if b.cached.export_equals == mem.empty_atom_id {
				b.cached.export_equals = b.intern(internal_symbol_name_export_equals)
			}
			return b.cached.export_equals
		}
		return b.cached.default_sym
	}
	name := get_name_of_declaration(b.sf, node)
	if name != mem.nil_node_id {
		if is_ambient_module_atom(b.sf, node, b.cached.global_kw) {
			if is_global_scope_augmentation_atom(b.sf, node, b.cached.global_kw) {
				if b.cached.global_sym == mem.empty_atom_id {
					b.cached.global_sym = b.intern(internal_symbol_name_global)
				}
				return b.cached.global_sym
			}
			mod_name := b.sf.tree.text_of(name)
			return b.intern_quoted(mod_name)
		}
		nk := b.sf.kind(name)
		if nk == .identifier {
			return fast_ident_atom(b.sf, name)
		}
		if nk == .private_identifier {
			containing_class := get_containing_class(b.sf, node)
			if containing_class == mem.nil_node_id {
				return b.cached.missing
			}
			return b.intern(b.get_private_name(containing_class, b.sf.tree.text_of(name)))
		}
		if is_property_name_literal(b.sf, name) || nk == .jsx_namespaced_name
			|| nk == .qualified_name {
			return b.intern(declaration_name_to_string(b.sf, name))
		}
		if nk == .computed_property_name {
			name_expr := fast_expr_of(b.sf, name)
			if is_string_or_numeric_literal_like(b.sf, name_expr) {
				return b.intern(b.sf.tree.text_of(name_expr))
			}
			if is_signed_numeric_literal(b.sf, name_expr) {
				op := fast_op_kind(b.sf, name_expr)
				operand := fast_operand_of(b.sf, name_expr)
				return b.intern(ast.token_to_string(op) + b.sf.tree.text_of(operand))
			}
			if b.cached.computed == mem.empty_atom_id {
				b.cached.computed = b.intern(internal_symbol_name_computed)
			}
			return b.cached.computed
		}
		return b.cached.missing
	}
	match k {
		.constructor {
			if b.cached.ctor_sym == mem.empty_atom_id {
				b.cached.ctor_sym = b.intern(internal_symbol_name_constructor)
			}
			return b.cached.ctor_sym
		}
		.function_type, .call_signature {
			return b.cached.call_sym
		}
		.constructor_type, .construct_signature {
			if b.cached.new_sym == mem.empty_atom_id {
				b.cached.new_sym = b.intern(internal_symbol_name_new)
			}
			return b.cached.new_sym
		}
		.index_signature {
			if b.cached.index_sym == mem.empty_atom_id {
				b.cached.index_sym = b.intern(internal_symbol_name_index)
			}
			return b.cached.index_sym
		}
		.export_declaration {
			if b.cached.export_star == mem.empty_atom_id {
				b.cached.export_star = b.intern(internal_symbol_name_export_star)
			}
			return b.cached.export_star
		}
		.source_file, .binary_expression {
			if b.cached.export_equals == mem.empty_atom_id {
				b.cached.export_equals = b.intern(internal_symbol_name_export_equals)
			}
			return b.cached.export_equals
		}
		else {
			return b.cached.missing
		}
	}
}

@[noinline]
fn (mut b Binder) get_declaration_name(node mem.NodeId) string {
	k := b.sf.kind(node)
	if k == .export_assignment {
		if b.sf.tree.has_bit(node, ast.nb_is_export_equals) {
			return internal_symbol_name_export_equals
		}
		return internal_symbol_name_default
	}
	name := get_name_of_declaration(b.sf, node)
	if name != mem.nil_node_id {
		if is_ambient_module(b.sf, node) {
			if is_global_scope_augmentation(b.sf, node) {
				return internal_symbol_name_global
			}
			mod_name := b.sf.tree.text_of(name)
			return '"${mod_name}"'
		}
		nk := b.sf.kind(name)
		if nk == .private_identifier {
			containing_class := get_containing_class(b.sf, node)
			if containing_class == mem.nil_node_id {
				return internal_symbol_name_missing
			}
			return b.get_private_name(containing_class, b.sf.tree.text_of(name))
		}
		if is_property_name_literal(b.sf, name) || nk == .jsx_namespaced_name {
			return declaration_name_to_string(b.sf, name)
		}
		if nk == .computed_property_name {
			name_expr := fast_expr_of(b.sf, name)
			if is_string_or_numeric_literal_like(b.sf, name_expr) {
				return b.sf.tree.text_of(name_expr)
			}
			if is_signed_numeric_literal(b.sf, name_expr) {
				op := fast_op_kind(b.sf, name_expr)
				operand := fast_operand_of(b.sf, name_expr)
				return ast.token_to_string(op) + b.sf.tree.text_of(operand)
			}
			return internal_symbol_name_computed
		}
		// Dotted JSDoc @typedef / @callback name (e.g. `Foo.Bar` -> uses right-most or full)
		if nk == .qualified_name {
			return declaration_name_to_string(b.sf, name)
		}
		return internal_symbol_name_missing
	}
	return match k {
		.constructor { internal_symbol_name_constructor }
		.function_type, .call_signature { internal_symbol_name_call }
		.constructor_type, .construct_signature { internal_symbol_name_new }
		.index_signature { internal_symbol_name_index }
		.export_declaration { internal_symbol_name_export_star }
		.source_file, .binary_expression { internal_symbol_name_export_equals }
		else { internal_symbol_name_missing }
	}
}

fn (mut b Binder) get_private_name(containing_class mem.NodeId, description string) string {
	mut idx := -1
	for i, c in b.bound.private_name_classes {
		if c == containing_class {
			idx = i
			break
		}
	}
	if idx < 0 {
		idx = b.bound.private_name_classes.len
		b.bound.private_name_classes << containing_class
	}
	class_sym := b.bound.symbol_of(containing_class)
	if class_sym != mem.nil_symbol_id {
		return get_symbol_name_for_private_identifier(class_sym, description)
	}
	return '${internal_symbol_name_prefix}#c${idx}@${description}'
}

fn (mut b Binder) get_display_name(node mem.NodeId) string {
	name_node := fast_name_of(b.sf, node)
	if name_node != mem.nil_node_id {
		return declaration_name_to_string(b.sf, name_node)
	}
	nm := b.get_declaration_name(node)
	if nm != internal_symbol_name_missing {
		return nm
	}
	return '(Missing)'
}

fn (mut b Binder) add_declaration_to_symbol(sym_id mem.SymbolId, node mem.NodeId, symbol_flags SymbolFlags) {
	mut sym := b.bound.symbols.get_mut(sym_id)
	sym.flags |= symbol_flags
	b.bound.set_symbol(node, sym_id)
	b.bound.add_symbol_decl(sym_id, node)
	sym = b.bound.symbols.get_mut(sym_id)
	if (sym.flags & sym_const_enum_only_module) != 0
		&& (sym.flags & (sym_function | sym_class | sym_regular_enum)) != 0 {
		sym.flags &= ~sym_const_enum_only_module
		if sym_id !in b.not_const_enum_only_modules {
			b.not_const_enum_only_modules << sym_id
		}
	}
	if (symbol_flags & sym_value) != 0 {
		b.set_value_declaration(sym_id, node)
	}
}

fn (mut b Binder) set_value_declaration(sym_id mem.SymbolId, node mem.NodeId) {
	mut sym := b.bound.symbols.get_mut(sym_id)
	vd := sym.value_decl
	if vd == mem.nil_node_id
		|| (b.is_assignment_declaration(vd) && !b.is_assignment_declaration(node))
		|| (b.sf.kind(vd) != b.sf.kind(node) && b.is_effective_module_declaration(vd)) {
		sym.value_decl = node
	}
}

@[inline]
fn (b &Binder) is_assignment_declaration(decl mem.NodeId) bool {
	k := b.sf.kind(decl)
	return k == .binary_expression || is_access_expression(b.sf, decl)
		|| k == .identifier || k == .call_expression
}

@[inline]
fn (b &Binder) is_effective_module_declaration(node mem.NodeId) bool {
	k := b.sf.kind(node)
	return k == .module_declaration || k == .identifier
}

// ============================================================================
// Scope Declaration Dispatchers
// ============================================================================

fn (mut b Binder) declare_module_member(node mem.NodeId, symbol_flags SymbolFlags, symbol_excludes SymbolFlags) mem.SymbolId {
	container := b.container
	container_sym := b.bound.symbol_of(container)
	has_export_mod := (get_combined_modifier_flags(b.sf, node) & ast.mf_export) != 0
		|| (is_implicitly_exported_js_doc_declaration(b.sf, node)
			&& b.block_scope_container == b.sf.root)

	k := b.sf.kind(node)
	if (symbol_flags & sym_alias) != 0 {
		if k == .export_specifier || (k == .import_equals_declaration && has_export_mod) {
			exports := b.get_container_exports(container)
			return b.declare_symbol(exports, container_sym, node, symbol_flags, symbol_excludes)
		}
		locals := b.get_locals(container)
		return b.declare_symbol(locals, mem.nil_symbol_id, node, symbol_flags, symbol_excludes)
	}

	if !is_ambient_module_atom(b.sf, node, b.cached.global_kw)
		&& (has_export_mod || (b.node_flags(container) & ast.nf_export_context) != 0) {
		if !is_locals_container(b.sf, container)
			|| (has_syntactic_modifier(b.sf, node, ast.mf_default)
				&& b.get_declaration_name(node) == internal_symbol_name_missing) {
			exports := b.get_container_exports(container)
			return b.declare_symbol(exports, container_sym, node, symbol_flags, symbol_excludes)
		}
		export_kind := if (symbol_flags & sym_value) != 0 {
			sym_export_value
		} else {
			sym_none
		}
		locals := b.get_locals(container)
		local := b.declare_symbol(locals, mem.nil_symbol_id, node, export_kind, symbol_excludes)
		exports := b.get_container_exports(container)
		exp_sym := b.declare_symbol(exports, container_sym, node, symbol_flags, symbol_excludes)
		b.bound.symbols.get_mut(local).export_symbol = exp_sym
		b.bound.set_local_symbol(node, local)
		return local
	}
	locals := b.get_locals(container)
	return b.declare_symbol(locals, mem.nil_symbol_id, node, symbol_flags, symbol_excludes)
}

fn (mut b Binder) declare_class_member(node mem.NodeId, symbol_flags SymbolFlags, symbol_excludes SymbolFlags) mem.SymbolId {
	class_sym := b.bound.symbol_of(b.container)
	table := if is_static(b.sf, node) {
		b.get_exports(class_sym, 4)
	} else {
		b.get_container_members(b.container)
	}
	return b.declare_symbol(table, class_sym, node, symbol_flags, symbol_excludes)
}

fn (mut b Binder) declare_source_file_member(node mem.NodeId, symbol_flags SymbolFlags, symbol_excludes SymbolFlags) mem.SymbolId {
	if is_external_module(b.sf) {
		return b.declare_module_member(node, symbol_flags, symbol_excludes)
	}
	locals := b.get_locals(b.sf.root)
	return b.declare_symbol(locals, mem.nil_symbol_id, node, symbol_flags, symbol_excludes)
}

fn (mut b Binder) declare_symbol_and_add_to_symbol_table(node mem.NodeId, symbol_flags SymbolFlags, symbol_excludes SymbolFlags) mem.SymbolId {
	container := b.container
	ck := b.sf.kind(container)
	match ck {
		.module_declaration {
			return b.declare_module_member(node, symbol_flags, symbol_excludes)
		}
		.source_file {
			return b.declare_source_file_member(node, symbol_flags, symbol_excludes)
		}
		.class_expression, .class_declaration {
			return b.declare_class_member(node, symbol_flags, symbol_excludes)
		}
		.enum_declaration {
			exports := b.get_container_exports(container)
			return b.declare_symbol(exports, b.bound.symbol_of(container), node, symbol_flags,
				symbol_excludes)
		}
		.type_literal, .object_literal_expression, .interface_declaration, .jsx_attributes {
			members := b.get_container_members(container)
			return b.declare_symbol(members, b.bound.symbol_of(container), node, symbol_flags,
				symbol_excludes)
		}
		else {
			// FunctionLike, Signature, MappedType, TypeAlias, ClassStaticBlockDeclaration
			locals := b.get_locals(container)
			return b.declare_symbol(locals, mem.nil_symbol_id, node, symbol_flags, symbol_excludes)
		}
	}
}

// ============================================================================
// Control-Flow Graph Allocation & Operations
// ============================================================================

@[inline]
fn (mut b Binder) new_flow_node(flags FlowFlags) mem.FlowId {
	return b.bound.flows.alloc(flags, b.flow_container)
}

@[inline]
fn (mut b Binder) new_flow_node_ex(flags FlowFlags, node mem.NodeId, antecedent mem.FlowId) mem.FlowId {
	return b.bound.flows.alloc_ex(flags, node, antecedent, b.flow_container)
}

@[inline]
fn (mut b Binder) create_loop_label() mem.FlowId {
	return b.new_flow_node(flow_loop_label)
}

fn (mut b Binder) create_branch_label() mem.FlowId {
	if b.free_labels.len > 0 {
		return b.free_labels.pop()
	}
	return b.new_flow_node(flow_branch_label)
}

fn (mut b Binder) create_reduce_label_from(target mem.FlowId, src_label mem.FlowId, antecedent mem.FlowId) mem.FlowId {
	return b.bound.flows.alloc_reduce_label_from(target, src_label, antecedent, b.flow_container)
}

fn (mut b Binder) set_flow_node_referenced(flow mem.FlowId) {
	if flow == mem.nil_flow_id {
		return
	}
	mut f := b.bound.flows.get_mut(flow)
	if (f.flags & flow_referenced) == 0 {
		f.flags |= flow_referenced
	} else {
		f.flags |= flow_shared
	}
}

fn (mut b Binder) create_flow_condition(flags FlowFlags, antecedent mem.FlowId, expression mem.NodeId) mem.FlowId {
	if antecedent == mem.nil_flow_id || (b.bound.flows.get(antecedent).flags & flow_unreachable) != 0 {
		return antecedent
	}
	if expression == mem.nil_node_id {
		if (flags & flow_true_condition) != 0 {
			return antecedent
		}
		return b.bound.unreachable_flow
	}
	if (flags & flow_non_nullish) != 0 {
		sk := b.sf.kind(skip_parentheses(b.sf, expression))
		if sk == .true_keyword || sk == .null_keyword {
			return b.bound.unreachable_flow
		}
	}
	ek := b.sf.kind(expression)
	if ((ek == .true_keyword && (flags & flow_false_condition) != 0)
		|| (ek == .false_keyword && (flags & flow_true_condition) != 0))
		&& !is_expression_of_optional_chain_root(b.sf, expression)
		&& !is_nullish_coalesce(b.sf, b.sf.tree.parent(expression)) {
		return b.bound.unreachable_flow
	}
	if !b.is_narrowing_expression(expression) {
		return antecedent
	}
	b.set_flow_node_referenced(antecedent)
	return b.new_flow_node_ex(flags, expression, antecedent)
}

fn (mut b Binder) create_flow_mutation(flags FlowFlags, antecedent mem.FlowId, node mem.NodeId) mem.FlowId {
	b.set_flow_node_referenced(antecedent)
	b.has_flow_effects = true
	res := b.new_flow_node_ex(flags, node, antecedent)
	if b.current_exception_target != mem.nil_flow_id {
		b.add_antecedent(b.current_exception_target, res)
	}
	return res
}

fn (mut b Binder) create_flow_switch_clause(antecedent mem.FlowId, switch_stmt mem.NodeId, clause_start int, clause_end int) mem.FlowId {
	b.set_flow_node_referenced(antecedent)
	return b.bound.flows.alloc_switch_clause(antecedent, switch_stmt, i32(clause_start),
		i32(clause_end), b.flow_container)
}

fn (mut b Binder) create_flow_call(antecedent mem.FlowId, node mem.NodeId) mem.FlowId {
	b.set_flow_node_referenced(antecedent)
	b.has_flow_effects = true
	return b.new_flow_node_ex(flow_call, node, antecedent)
}

fn (mut b Binder) add_antecedent(label mem.FlowId, antecedent mem.FlowId) {
	if label == mem.nil_flow_id || antecedent == mem.nil_flow_id {
		return
	}
	if (b.bound.flows.get(antecedent).flags & flow_unreachable) != 0 {
		return
	}
	if b.bound.flows.append_antecedent_unique(label, antecedent) {
		b.set_flow_node_referenced(antecedent)
	}
}

fn (mut b Binder) finish_flow_label(label mem.FlowId) mem.FlowId {
	if label == mem.nil_flow_id {
		return b.bound.unreachable_flow
	}
	n := b.bound.flows.antecedent_len(label)
	if n == 0 {
		b.bound.flows.get_mut(label).flow_container = b.flow_container
		b.free_labels << label
		return b.bound.unreachable_flow
	}
	if n == 1 {
		single := b.bound.flows.antecedent_at(label, 0)
		b.bound.flows.clear_antecedents(label)
		b.bound.flows.get_mut(label).flow_container = b.flow_container
		b.free_labels << label
		return single
	}
	return label
}

// ============================================================================
// Core Node Binding Traversal
// ============================================================================

const walk_list_mask = (u32(1) << ast.walk_parameters) | (u32(1) << ast.walk_top_level_statements) | (u32(1) << ast.walk_node_list)

const cf_needs_check = ContainerFlags(1) << 31

@[noinline]
fn build_container_flags_table() [ast.syntax_kind_count]ContainerFlags {
	mut tbl := [ast.syntax_kind_count]ContainerFlags{}
	tbl[int(ast.SyntaxKind.class_expression)] = container_is_container
	tbl[int(ast.SyntaxKind.class_declaration)] = container_is_container
	tbl[int(ast.SyntaxKind.enum_declaration)] = container_is_container
	tbl[int(ast.SyntaxKind.object_literal_expression)] = container_is_container
	tbl[int(ast.SyntaxKind.type_literal)] = container_is_container
	tbl[int(ast.SyntaxKind.jsx_attributes)] = container_is_container
	tbl[int(ast.SyntaxKind.interface_declaration)] = container_is_container | container_is_interface
	tbl[int(ast.SyntaxKind.module_declaration)] = container_is_container | container_has_locals
	tbl[int(ast.SyntaxKind.type_alias_declaration)] = container_is_container | container_has_locals
	tbl[int(ast.SyntaxKind.js_type_alias_declaration)] = container_is_container | container_has_locals
	tbl[int(ast.SyntaxKind.mapped_type)] = container_is_container | container_has_locals
	tbl[int(ast.SyntaxKind.index_signature)] = container_is_container | container_has_locals
	tbl[int(ast.SyntaxKind.source_file)] = container_is_container | container_is_control_flow_container | container_has_locals
	tbl[int(ast.SyntaxKind.get_accessor)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_is_this_container | cf_needs_check
	tbl[int(ast.SyntaxKind.set_accessor)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_is_this_container | cf_needs_check
	tbl[int(ast.SyntaxKind.method_declaration)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_is_this_container | cf_needs_check
	tbl[int(ast.SyntaxKind.constructor)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_is_this_container
	tbl[int(ast.SyntaxKind.function_declaration)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_is_this_container
	tbl[int(ast.SyntaxKind.class_static_block_declaration)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_is_this_container
	tbl[int(ast.SyntaxKind.method_signature)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_propagates_this_keyword
	tbl[int(ast.SyntaxKind.call_signature)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_propagates_this_keyword
	tbl[int(ast.SyntaxKind.function_type)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_propagates_this_keyword
	tbl[int(ast.SyntaxKind.construct_signature)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_propagates_this_keyword
	tbl[int(ast.SyntaxKind.constructor_type)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_propagates_this_keyword
	tbl[int(ast.SyntaxKind.function_expression)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_is_function_expression | container_is_this_container
	tbl[int(ast.SyntaxKind.arrow_function)] = container_is_container | container_is_control_flow_container | container_has_locals | container_is_function_like | container_is_function_expression | container_propagates_this_keyword
	tbl[int(ast.SyntaxKind.module_block)] = container_is_control_flow_container
	tbl[int(ast.SyntaxKind.property_declaration)] = cf_needs_check
	tbl[int(ast.SyntaxKind.catch_clause)] = container_is_block_scoped_container | container_has_locals
	tbl[int(ast.SyntaxKind.for_statement)] = container_is_block_scoped_container | container_has_locals
	tbl[int(ast.SyntaxKind.for_in_statement)] = container_is_block_scoped_container | container_has_locals
	tbl[int(ast.SyntaxKind.for_of_statement)] = container_is_block_scoped_container | container_has_locals
	tbl[int(ast.SyntaxKind.case_block)] = container_is_block_scoped_container | container_has_locals
	tbl[int(ast.SyntaxKind.block)] = cf_needs_check
	return tbl
}

const container_flags_by_kind = build_container_flags_table()

@[direct_array_access; inline]
fn get_container_flags_with_kind(sf &ast.SourceFileData, node mem.NodeId, k ast.SyntaxKind) ContainerFlags {
	idx := int(k)
	if idx < 0 || idx >= ast.syntax_kind_count {
		return container_none
	}
	base := container_flags_by_kind[idx]
	if (base & cf_needs_check) == 0 {
		return base
	}
	if k == .block {
		parent := sf.tree.parent(node)
		if parent != mem.nil_node_id && (ast.is_function_like_kind(sf.kind(parent))
			|| sf.kind(parent) == .class_static_block_declaration) {
			return container_none
		}
		return container_is_block_scoped_container | container_has_locals
	}
	if k == .property_declaration {
		if fast_init_of(sf, node) != mem.nil_node_id {
			return container_is_control_flow_container | container_is_this_container
		}
		return container_none
	}
	mut f := base & ~cf_needs_check
	if is_object_literal_or_class_expression_method_or_accessor(sf, node) {
		f |= container_is_object_literal_or_class_expr_method_or_accessor
	}
	return f
}

const bkf_passthrough_always = u8(1) << 0
const bkf_passthrough_skip_flow = u8(1) << 1
const bkf_suppress_flow = u8(1) << 2
const bkf_unsuppress_flow = u8(1) << 3
const bkf_skip_stmt_flow = u8(1) << 4

@[noinline]
fn build_passthrough_kinds_table() [ast.syntax_kind_count]u8 {
	mut tbl := [ast.syntax_kind_count]u8{}
	tbl[int(ast.SyntaxKind.type_reference)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.union_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.intersection_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.array_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.tuple_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.parenthesized_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.literal_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.named_tuple_member)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.indexed_access_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.conditional_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.infer_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.import_type)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.type_operator)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.rest_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.optional_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.type_predicate)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.type_query)] |= bkf_passthrough_always | bkf_unsuppress_flow
	tbl[int(ast.SyntaxKind.template_literal_type)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.template_literal_type_span)] |= bkf_passthrough_always | bkf_suppress_flow
	tbl[int(ast.SyntaxKind.heritage_clause)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.expression_with_type_arguments)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.import_declaration)] |= bkf_passthrough_always | bkf_suppress_flow | bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.named_imports)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.named_exports)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.variable_declaration_list)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.object_binding_pattern)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.array_binding_pattern)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.template_span)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.jsx_element)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.jsx_closing_element)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.jsx_expression)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.jsx_spread_attribute)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.as_expression)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.satisfies_expression)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.parenthesized_expression)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.type_assertion_expression)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.type_of_expression)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.void_expression)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.spread_assignment)] |= bkf_passthrough_always
	tbl[int(ast.SyntaxKind.computed_property_name)] |= bkf_passthrough_always | bkf_unsuppress_flow
	tbl[int(ast.SyntaxKind.variable_statement)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.expression_statement)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.empty_statement)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.missing_declaration)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.semicolon_class_element)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.qualified_name)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.meta_property)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.property_access_expression)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.element_access_expression)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.non_null_expression)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.conditional_expression)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.new_expression)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.array_literal_expression)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.spread_element)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.template_expression)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.tagged_template_expression)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.decorator)] |= bkf_passthrough_skip_flow
	tbl[int(ast.SyntaxKind.export_declaration)] |= bkf_suppress_flow | bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.import_equals_declaration)] |= bkf_suppress_flow | bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.namespace_export_declaration)] |= bkf_suppress_flow | bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.interface_declaration)] |= bkf_suppress_flow | bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.type_alias_declaration)] |= bkf_suppress_flow | bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.type_literal)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.mapped_type)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.property_signature)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.method_signature)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.call_signature)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.construct_signature)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.index_signature)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.type_parameter)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.function_type)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.constructor_type)] |= bkf_suppress_flow
	tbl[int(ast.SyntaxKind.class_declaration)] |= bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.function_declaration)] |= bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.enum_declaration)] |= bkf_skip_stmt_flow
	tbl[int(ast.SyntaxKind.module_declaration)] |= bkf_skip_stmt_flow
	return tbl
}

const bind_kind_flags = build_passthrough_kinds_table()

@[direct_array_access]
fn (mut b Binder) bind(node mem.NodeId) {
	if _unlikely_(node == mem.nil_node_id) {
		return
	}
	w0 := b.sf.tree.pool.words[node]
	k := unsafe { ast.SyntaxKind(u16(w0 & 0xffff)) }
	fl := b.sf.tree.pool.words[int(node) + 1]
	if u16(k) <= ast.kind_last_token_u16 {
		b.bind_token(node, k, fl)
		return
	}
	b.bind_non_token(node, k, fl, u8((w0 >> 16) & 0xff))
}

@[noinline]
fn (mut b Binder) bind_token_rare(child mem.NodeId, ck ast.SyntaxKind, fl ast.NodeFlags) {
	if (fl & ast.nf_has_jsdoc) != 0 {
		b.bind_jsdoc_for_node(child)
	}
	if ck == .this_keyword || ck == .super_keyword {
		if ck == .this_keyword {
			b.seen_this_keyword = true
		}
		if !b.skip_flow && b.current_flow != mem.nil_flow_id {
			b.bound.set_flow_nonzero(child, b.current_flow)
		}
	} else if ck == .private_identifier {
		b.check_private_identifier(child)
	}
	if (fl & ast.nf_this_node_has_error) != 0 {
		b.add_node_flags(child, ast.nf_this_node_or_any_sub_nodes_has_error)
		b.seen_parse_error = true
	}
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_token_with_flags(tok mem.NodeId, fl ast.NodeFlags) {
	w0 := b.sf.tree.pool.words[tok]
	ck := unsafe { ast.SyntaxKind(u16(w0 & 0xffff)) }
	if ck == .identifier {
		if (fl & ast.nf_has_jsdoc) != 0 {
			b.bind_jsdoc_for_node(tok)
		}
		if !b.skip_flow && !b.suppress_ident_flow && b.current_flow != mem.nil_flow_id {
			b.bound.set_flow_nonzero(tok, b.current_flow)
		}
		if (fl & (ast.nf_ambient | ast.nf_jsdoc)) == 0
			&& b.sf.parse_diagnostics.len == 0 {
			txt_idx := int(ast.slot_text[u8((w0 >> 16) & 0xff)])
			if txt_idx >= 0 {
				atom := mem.AtomId(b.sf.tree.pool.words[int(tok) + mem.node_header_words + txt_idx])
				if u32(atom) - 1 < b.cached.max_kw_atom {
					b.check_contextual_identifier_slow(tok, atom)
				}
			}
		}
		if (fl & ast.nf_this_node_has_error) != 0 {
			b.add_node_flags(tok, ast.nf_this_node_or_any_sub_nodes_has_error)
			b.seen_parse_error = true
		}
		return
	}
	b.bind_token_rare(tok, ck, fl)
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_child_cold(child mem.NodeId) {
	b.bind_child(child)
}

@[noinline]
fn (mut b Binder) bind_ident_rare_flags(child mem.NodeId, fl ast.NodeFlags) {
	if (fl & ast.nf_has_jsdoc) != 0 {
		b.bind_jsdoc_for_node(child)
	}
	if (fl & ast.nf_this_node_has_error) != 0 {
		b.add_node_flags(child, ast.nf_this_node_or_any_sub_nodes_has_error)
		b.seen_parse_error = true
	}
}

@[noinline]
fn (mut b Binder) bind_identifier_flow_managed(child mem.NodeId) {
	b.bound.set_flow_managed(child, b.current_flow)
}

@[direct_array_access; inline]
fn (mut b Binder) bind_identifier_child(child mem.NodeId, fl ast.NodeFlags, words &u32) {
	if !b.skip_flow && !b.suppress_ident_flow && _likely_(b.current_flow != mem.nil_flow_id) {
		if _likely_(b.bound.use_unmanaged_maps) {
			b.bound.set_flow_nonzero(child, b.current_flow)
		} else {
			b.bind_identifier_flow_managed(child)
		}
	}
	if (fl & (ast.nf_ambient | ast.nf_jsdoc)) == 0 && _likely_(!b.has_parse_diags) {
		// Identifier nodes always use class 1 (slot_text[1] == 0).
		atom := mem.AtomId(unsafe { words[int(child) + mem.node_header_words] })
		if _unlikely_(u32(atom) - 1 < b.max_kw_atom) {
			b.check_contextual_identifier_slow(child, atom)
		}
	}
	if _unlikely_((fl & (ast.nf_has_jsdoc | ast.nf_this_node_has_error)) != 0) {
		b.bind_ident_rare_flags(child, fl)
	}
}

@[direct_array_access; inline]
fn (mut b Binder) bind_child_with_words(child mem.NodeId, words &u32) {
	if _unlikely_(child == mem.nil_node_id) {
		return
	}
	w0 := unsafe { words[child] }
	ck := unsafe { ast.SyntaxKind(u16(w0 & 0xffff)) }
	fl := unsafe { words[int(child) + 1] }
	if u16(ck) > ast.kind_last_token_u16 {
		b.bind_non_token(child, ck, fl, u8((w0 >> 16) & 0xff))
		return
	}
	if ck == .identifier {
		b.bind_identifier_child(child, fl, words)
		return
	}
	// Bitmask on SyntaxKind - 80 covering private_identifier (0), super_keyword (27), this_keyword (29).
	diff := u32(ck) - u32(ast.SyntaxKind.private_identifier)
	if _unlikely_((fl & (ast.nf_has_jsdoc | ast.nf_this_node_has_error)) != 0
		|| (diff < 32 && ((u32(0x2800_0001) >> diff) & 1) != 0)) {
		b.bind_token_rare(child, ck, fl)
	}
}

@[direct_array_access; inline]
fn (mut b Binder) bind_child(child mem.NodeId) {
	b.bind_child_with_words(child, b.words)
}

@[noinline]
fn (mut b Binder) bind_token(node mem.NodeId, k ast.SyntaxKind, fl ast.NodeFlags) {
	if _unlikely_((fl & ast.nf_has_jsdoc) != 0) {
		b.bind_jsdoc_for_node(node)
	}
	if k == .identifier {
		if !b.skip_flow && !b.suppress_ident_flow && _likely_(b.current_flow != mem.nil_flow_id) {
			b.bound.set_flow_nonzero(node, b.current_flow)
		}
		if (fl & (ast.nf_ambient | ast.nf_jsdoc)) == 0
			&& _likely_(b.sf.parse_diagnostics.len == 0) {
			b.check_contextual_identifier(node)
		}
	} else if _unlikely_(k == .this_keyword || k == .super_keyword) {
		if k == .this_keyword {
			b.seen_this_keyword = true
		}
		if !b.skip_flow && b.current_flow != mem.nil_flow_id {
			b.bound.set_flow_nonzero(node, b.current_flow)
		}
	} else if _unlikely_(k == .private_identifier) {
		b.check_private_identifier(node)
	}
	if _unlikely_((fl & ast.nf_this_node_has_error) != 0) {
		b.add_node_flags(node, ast.nf_this_node_or_any_sub_nodes_has_error)
		b.seen_parse_error = true
	}
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_non_token(node mem.NodeId, k ast.SyntaxKind, fl ast.NodeFlags, cls u8) {
	// Bind preceding JSDoc tags (including @typedef/@callback/@import/@throws) before binding host node.
	if _unlikely_((fl & ast.nf_has_jsdoc) != 0) {
		b.bind_jsdoc_for_node(node)
	}

	kidx := int(k)
	kflags := if _likely_(kidx >= 0 && kidx < ast.syntax_kind_count) {
		bind_kind_flags[kidx]
	} else {
		u8(0)
	}
	prev_sup := b.suppress_ident_flow
	if _unlikely_((kflags & (bkf_suppress_flow | bkf_unsuppress_flow)) != 0) {
		if (kflags & bkf_suppress_flow) != 0 {
			b.suppress_ident_flow = true
		} else {
			b.suppress_ident_flow = false
		}
	}
	if _likely_((kflags & b.pass_mask) != 0) {
		mut this_err := (fl & ast.nf_this_node_has_error) != 0
		saved_err := b.seen_parse_error
		b.seen_parse_error = false
		b.bind_each_child_cls(node, cls)
		if _unlikely_(b.seen_parse_error) {
			this_err = true
		}
		if _unlikely_(this_err) {
			b.add_node_flags(node, ast.nf_this_node_or_any_sub_nodes_has_error)
		}
		b.seen_parse_error = saved_err || this_err
		b.suppress_ident_flow = prev_sup
		return
	}
	b.bind_non_token_slow(node, k, fl, cls, prev_sup)
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_non_token_slow(node mem.NodeId, k ast.SyntaxKind, fl ast.NodeFlags, cls u8, prev_sup bool) {
	match k {
		.qualified_name {
			if b.current_flow != mem.nil_flow_id && is_part_of_type_query(b.sf, node) {
				b.bound.set_flow_nonzero(node, b.current_flow)
			}
		}
		.meta_property {
			if b.current_flow != mem.nil_flow_id {
				b.bound.set_flow_nonzero(node, b.current_flow)
			}
		}
		.private_identifier {
			b.check_private_identifier(node)
		}
		.property_access_expression, .element_access_expression {
			if b.current_flow != mem.nil_flow_id && b.is_narrowable_reference(node) {
				b.bound.set_flow_nonzero(node, b.current_flow)
			}
		}
		.binary_expression {
			op := b.sf.kind(fast_op_tok_of(b.sf, node))
			if ast.is_assignment_operator_kind(op) {
				b.bind_non_token_binary_assignment(node, op)
			}
		}
		.postfix_unary_expression {
			op := fast_op_kind(b.sf, node)
			if op == .plus_plus_token || op == .minus_minus_token {
				b.add_assignment(node)
			}
			b.check_strict_mode_postfix_unary_expression(node)
		}
		.prefix_unary_expression {
			b.check_strict_mode_prefix_unary_expression(node)
		}
		.this_type {
			b.seen_this_keyword = true
		}
		.type_parameter {
			b.bind_type_parameter(node)
		}
		.parameter {
			b.bind_parameter(node)
		}
		.variable_declaration {
			b.bind_variable_declaration_or_binding_element(node)
		}
		.binding_element {
			if b.current_flow != mem.nil_flow_id {
				b.bound.set_flow_nonzero(node, b.current_flow)
			}
			b.bind_variable_declaration_or_binding_element(node)
		}
		.property_declaration, .property_signature {
			b.bind_property_worker(node)
		}
		.property_assignment, .shorthand_property_assignment {
			b.bind_property_or_method_or_accessor(node, sym_property, sym_property_excludes)
		}
		.enum_member {
			b.bind_property_or_method_or_accessor(node, sym_enum_member, sym_enum_member_excludes)
		}
		.call_signature, .construct_signature, .index_signature {
			b.declare_symbol_and_add_to_symbol_table(node, sym_signature, sym_none)
		}
		.method_declaration, .method_signature {
			excludes := if is_object_literal_method(b.sf, node) {
				sym_value
			} else {
				sym_method_excludes
			}
			b.bind_property_or_method_or_accessor(node, sym_method | get_optional_symbol_flag_for_node(b.sf,
				node), excludes)
		}
		.function_declaration {
			b.bind_function_declaration(node)
		}
		.constructor {
			b.declare_symbol_and_add_to_symbol_table(node, sym_constructor, sym_none)
		}
		.get_accessor {
			b.bind_property_or_method_or_accessor(node, sym_get_accessor, sym_get_accessor_excludes)
		}
		.set_accessor {
			b.bind_property_or_method_or_accessor(node, sym_set_accessor, sym_set_accessor_excludes)
		}
		.function_type, .constructor_type {
			b.bind_function_or_constructor_type(node)
		}
		.type_literal, .mapped_type {
			b.bind_anonymous_declaration_atom(node, sym_type_literal, b.cached.type_sym)
		}
		.object_literal_expression {
			b.bind_anonymous_declaration_atom(node, sym_object_literal, b.cached.object_sym)
		}
		.function_expression, .arrow_function {
			b.bind_function_expression(node)
		}
		.call_expression {
			if _unlikely_(b.in_js_file) {
				b.bind_non_token_call_js_expando(node)
			}
			b.bind_call_expression(node)
		}
		else {
			b.bind_non_token_rare(node, k)
		}
	}

	mut this_node_or_sub_has_err := (fl & ast.nf_this_node_has_error) != 0
	saved_err := b.seen_parse_error
	b.seen_parse_error = false
	kidx := int(k)
	cflags := if kidx >= 0 && kidx < ast.syntax_kind_count && container_flags_by_kind[kidx] != 0 {
		get_container_flags_with_kind(b.sf, node, k)
	} else {
		container_none
	}
	if cflags == container_none {
		b.bind_children_with_kind_cls(node, k, cls)
	} else {
		b.bind_container_with_kind(node, k, cflags)
	}
	if b.seen_parse_error {
		this_node_or_sub_has_err = true
	}
	b.seen_parse_error = saved_err
	b.suppress_ident_flow = prev_sup
	if this_node_or_sub_has_err {
		b.add_node_flags(node, ast.nf_this_node_or_any_sub_nodes_has_error)
		b.seen_parse_error = true
	}
}

@[noinline]
fn (mut b Binder) bind_non_token_rare(node mem.NodeId, k ast.SyntaxKind) {
	match k {
		.class_expression, .class_declaration {
			b.bind_class_like_declaration(node)
		}
		.interface_declaration {
			b.bind_block_scoped_declaration(node, sym_interface, sym_interface_excludes)
		}
		.type_alias_declaration {
			b.bind_block_scoped_declaration(node, sym_type_alias, sym_type_alias_excludes)
		}
		.js_type_alias_declaration {
			if b.sf.kind(b.block_scope_container) != .source_file {
				b.bind_block_scoped_declaration(node, sym_type_alias, sym_type_alias_excludes)
			}
		}
		.enum_declaration {
			b.bind_enum_declaration(node)
		}
		.module_declaration {
			b.bind_module_declaration(node)
		}
		.import_equals_declaration, .namespace_import, .import_specifier, .export_specifier {
			if k == .export_specifier {
				b.add_assignment(node)
			}
			b.declare_symbol_and_add_to_symbol_table(node, sym_alias, sym_alias_excludes)
		}
		.namespace_export_declaration {
			b.bind_namespace_export_declaration(node)
		}
		.import_clause {
			b.bind_import_clause(node)
		}
		.export_declaration {
			b.bind_export_declaration(node)
		}
		.export_assignment {
			b.bind_export_assignment(node)
		}
		.source_file {
			b.bind_source_file_if_external_module()
		}
		.jsx_attributes {
			b.bind_jsx_attributes(node)
		}
		.jsx_attribute {
			b.bind_jsx_attribute(node, sym_property, sym_property_excludes)
		}
		.for_in_statement, .for_of_statement {
			init := fast_init_of(b.sf, node)
			if init != mem.nil_node_id && b.sf.kind(init) != .variable_declaration_list {
				b.add_assignment(node)
			}
		}
		.catch_clause {
			b.check_strict_mode_catch_clause(node)
		}
		.delete_expression {
			b.check_strict_mode_delete_expression(node)
		}
		.with_statement {
			b.check_strict_mode_with_statement(node)
		}
		.labeled_statement {
			b.check_strict_mode_labeled_statement(node)
		}
		else {}
	}
}

@[noinline]
fn (mut b Binder) bind_non_token_binary_assignment(node mem.NodeId, op ast.SyntaxKind) {
	b.add_assignment(node)
	if op == .equals_token {
		match get_assignment_declaration_kind_atoms(b.sf, node, b.cached.module_kw,
			b.cached.exports_kw, b.cached.object_kw, b.cached.define_prop_kw) {
			.module_exports { b.bind_module_exports_assignment(node) }
			.exports_property { b.bind_exports_or_object_define_property(node) }
			.property { b.bind_expando_property_assignment(node) }
			.this_property { b.bind_this_property_assignment(node) }
			else {}
		}
	}
	b.check_strict_mode_binary_expression(node)
}

@[noinline]
fn (mut b Binder) bind_non_token_call_js_expando(node mem.NodeId) {
	match get_assignment_declaration_kind_atoms(b.sf, node, b.cached.module_kw,
		b.cached.exports_kw, b.cached.object_kw, b.cached.define_prop_kw) {
		.object_define_property_value { b.bind_expando_property_assignment(node) }
		.object_define_property_exports {
			b.bind_exports_or_object_define_property(node)
		}
		else {}
	}
}

fn (mut b Binder) add_assignment(node mem.NodeId) {
	b.bound.assignments << AssignmentInfo{
		pos:  b.sf.pos(node)
		node: node
	}
}

// ============================================================================
// JSDoc Binding (@typedef, @callback, @type, @import, @throws, @template)
// ============================================================================

@[noinline]
fn (mut b Binder) bind_jsdoc_for_node(host mem.NodeId) {
	jsdocs := b.sf.jsdoc_cache[u32(host)] or { return }
	for jd in jsdocs {
		tags := fast_tags_of(b.sf, jd)
		for tag in b.sf.tree.list_slice(tags) {
			tk := b.sf.kind(tag)
			match tk {
				.jsdoc_throws_tag {
					type_expr := fast_type_expr_of(b.sf, tag)
					type_node := if type_expr != mem.nil_node_id {
						fast_type_of(b.sf, type_expr)
					} else {
						mem.nil_node_id
					}
					idx := u32(b.bound.js_doc_throws.len + 1)
					b.bound.js_doc_throws << JSDocThrowsInfo{
						host_node: host
						tag_node:  tag
						type_node: type_node
					}
					if !b.bound.node_to_jsdoc_throws.contains(u32(host)) {
						b.bound.ensure_jsdoc_throws()
						b.bound.node_to_jsdoc_throws.set(u32(host), idx)
					}
					if type_expr != mem.nil_node_id {
						b.bind(type_expr)
					}
				}
				.jsdoc_typedef_tag, .jsdoc_callback_tag {
					if b.sf.is_js() {
						if b.sf.kind(b.block_scope_container) == .source_file {
							b.deferred_js_typedefs << DeferredJSTypedefInfo{
								tag:                   tag
								host:                  host
								container:             b.container
								block_scope_container: b.block_scope_container
							}
						} else {
							b.bind_js_typedef_or_callback_tag(tag)
						}
					}
				}
				.jsdoc_import_tag {
					if b.sf.is_js() {
						b.bind_js_import_tag(tag)
					}
				}
				.jsdoc_type_tag, .jsdoc_parameter_tag, .jsdoc_return_tag, .jsdoc_satisfies_tag,
				.jsdoc_this_tag, .jsdoc_property_tag, .jsdoc_overload_tag {
					if b.sf.is_js() {
						type_expr := fast_type_expr_of(b.sf, tag)
						if type_expr != mem.nil_node_id {
							b.bind(type_expr)
						}
					}
				}
				else {}
			}
		}
	}
}

fn (mut b Binder) bind_js_typedef_or_callback_tag(tag mem.NodeId) {
	name_node := fast_name_of(b.sf, tag)
	if name_node != mem.nil_node_id && !b.sf.tree.node_is_missing(name_node) {
		sym := b.bind_block_scoped_declaration(tag, sym_type_alias, sym_type_alias_excludes)
		// Also link any parser-synthesized js_type_alias_declaration for this tag
		key := (i64(b.sf.pos(tag)) << 32) | i64(u32(b.sf.end(tag)))
		if reparsed := lookup_pos_node(b.js_reparsed_by_pos, key) {
			b.bound.set_symbol(reparsed, sym)
			local := b.bound.local_symbol_of(tag)
			if local != mem.nil_symbol_id {
				b.bound.set_local_symbol(reparsed, local)
			}
		}
	}
	type_expr := fast_type_expr_of(b.sf, tag)
	if type_expr != mem.nil_node_id {
		b.bind(type_expr)
	}
}

fn (mut b Binder) bind_js_import_tag(tag mem.NodeId) {
	clause := fast_import_clause_of(b.sf, tag)
	if clause != mem.nil_node_id {
		b.bind(clause)
	}
	key := (i64(b.sf.pos(tag)) << 32) | i64(u32(b.sf.end(tag)))
	if ji := lookup_pos_node(b.js_imports_by_pos, key) {
		sym := b.bound.symbol_of(clause)
		if sym != mem.nil_symbol_id {
			b.bound.set_symbol(ji, sym)
		}
	}
}

// ============================================================================
// Declaration-Specific Binding Rules
// ============================================================================

fn (mut b Binder) note_async_function(node mem.NodeId) {
	if !b.sf.is_declaration_file && (b.sf.tree.flags(node) & ast.nf_ambient) == 0
		&& is_async_function(b.sf, node) {
		b.emit_flags |= ast.nf_has_async_functions
	}
}

@[noinline]
fn (mut b Binder) bind_property_worker(node mem.NodeId) {
	is_auto := is_auto_accessor_property_declaration(b.sf, node)
	includes := if is_auto { sym_accessor } else { sym_property }
	excludes := if is_auto { sym_accessor_excludes } else { sym_property_excludes }
	b.bind_property_or_method_or_accessor(node, includes | get_optional_symbol_flag_for_node(b.sf,
		node), excludes)
}

fn (mut b Binder) bind_source_file_if_external_module() {
	b.set_export_context_flag(b.sf.root)
	if b.is_external_or_common_js_module() {
		b.bind_source_file_as_external_module()
	} else if b.sf.script_kind == .json {
		b.bind_source_file_as_external_module()
		orig_sym := b.bound.symbol_of(b.sf.root)
		exports := b.get_exports(orig_sym, 1)
		b.declare_symbol(exports, orig_sym, b.sf.root, sym_property, sym_all)
		b.bound.set_symbol(b.sf.root, orig_sym)
		b.bound.symbol = orig_sym
	}
}

fn (mut b Binder) bind_source_file_as_external_module() {
	mod_atom := b.intern_quoted(fs.remove_file_extension(b.sf.file_name))
	sym := b.bind_anonymous_declaration_atom(b.sf.root, sym_value_module, mod_atom)
	b.bound.symbol = sym
}

@[noinline]
fn (mut b Binder) bind_module_declaration(node mem.NodeId) {
	b.set_export_context_flag(node)
	if is_ambient_module_atom(b.sf, node, b.cached.global_kw) {
		is_glob_aug := is_global_scope_augmentation_atom(b.sf, node, b.cached.global_kw)
		if is_glob_aug {
			b.bound.has_global_aug = true
		}
		if has_syntactic_modifier(b.sf, node, ast.mf_export) {
			b.error_on_first_token(node, 2668)
		}
		if is_module_augmentation_external(b.sf, node) {
			b.declare_module_symbol(node)
			b.bound.module_augmentations << node
		} else {
			name := fast_name_of(b.sf, node)
			sym := b.declare_symbol_and_add_to_symbol_table(node, sym_value_module, sym_value_module_excludes)
			mod_name := b.sf.tree.text_of(name)
			if !is_glob_aug {
				b.bound.ambient_modules << AmbientModuleInfo{
					name:   mod_name
					node:   node
					symbol: sym
				}
			}
			if b.sf.kind(name) == .string_literal {
				pattern := mod.try_parse_pattern(mod_name)
				if !pattern.is_valid() {
					b.error_on_first_token(name, 5061, mod_name)
				} else if pattern.star_index >= 0 {
					b.bound.pattern_ambient_modules << PatternAmbientModule{
						pattern: pattern
						symbol:  sym
					}
				}
			}
		}
	} else {
		state := b.declare_module_symbol(node)
		if state != .non_instantiated {
			sym_id := b.bound.symbol_of(node)
			mut sym := b.bound.symbols.get_mut(sym_id)
			const_enum_only := (sym.flags & (sym_function | sym_class | sym_regular_enum)) == 0
				&& state == .const_enum_only && sym_id !in b.not_const_enum_only_modules
			if const_enum_only {
				sym.flags |= sym_const_enum_only_module
			} else {
				sym.flags &= ~sym_const_enum_only_module
				if sym_id !in b.not_const_enum_only_modules {
					b.not_const_enum_only_modules << sym_id
				}
			}
		}
	}
}

fn (mut b Binder) declare_module_symbol(node mem.NodeId) ModuleInstanceState {
	if !b.has_module_cache {
		b.module_instance_cache = new_unmanaged_map_u32(8)
		b.has_module_cache = true
	}
	b.module_ancestors.clear()
	state := get_module_instance_state_unmanaged(b.sf, node, mut b.module_ancestors,
		mut b.module_instance_cache)
	instantiated := state != .non_instantiated
	flags := if instantiated { sym_value_module } else { sym_namespace_module }
	excludes := if instantiated { sym_value_module_excludes } else { sym_namespace_module_excludes }
	b.declare_symbol_and_add_to_symbol_table(node, flags, excludes)
	return state
}

@[noinline]
fn (mut b Binder) bind_namespace_export_declaration(node mem.NodeId) {
	if b.sf.tree.list_len(fast_mods_of(b.sf, node)) > 0 {
		b.error_on_node(node, 1184)
	}
	parent := b.sf.tree.parent(node)
	if b.sf.kind(parent) != .source_file {
		b.error_on_node(node, 1316)
	} else if !is_external_module(b.sf) {
		b.error_on_node(node, 1314)
	} else if !b.sf.is_declaration_file {
		b.error_on_node(node, 1315)
	} else {
		if b.bound.global_exports == nil_symbol_table_id {
			b.bound.global_exports = b.bound.symbol_tables.alloc(4)
		}
		b.declare_symbol(b.bound.global_exports, b.bound.symbol_of(b.sf.root), node, sym_alias,
			sym_alias_excludes)
	}
}

@[noinline]
fn (mut b Binder) bind_import_clause(node mem.NodeId) {
	if fast_name_of(b.sf, node) != mem.nil_node_id {
		b.declare_symbol_and_add_to_symbol_table(node, sym_alias, sym_alias_excludes)
	}
}

@[noinline]
fn (mut b Binder) bind_export_declaration(node mem.NodeId) {
	export_clause := fast_export_clause_of(b.sf, node)
	container_sym := b.bound.symbol_of(b.container)
	if container_sym == mem.nil_symbol_id {
		name := b.get_declaration_name(node)
		b.bind_anonymous_declaration(node, sym_export_star, name)
	} else if export_clause == mem.nil_node_id {
		exports := b.get_container_exports(b.container)
		b.declare_symbol(exports, container_sym, node, sym_export_star, sym_none)
	} else if b.sf.kind(export_clause) == .namespace_export {
		exports := b.get_container_exports(b.container)
		b.declare_symbol(exports, container_sym, export_clause, sym_alias, sym_alias_excludes)
	}
}

@[noinline]
fn (mut b Binder) bind_export_assignment(node mem.NodeId) {
	container_sym := b.bound.symbol_of(b.container)
	if container_sym == mem.nil_symbol_id {
		name := b.get_declaration_name(node)
		b.bind_anonymous_declaration(node, sym_value, name)
	} else {
		expr := fast_expr_of(b.sf, node)
		flags := if expression_is_alias(b.sf, expr) { sym_alias } else { sym_property }
		exports := b.get_container_exports(b.container)
		sym := b.declare_symbol(exports, container_sym, node, flags, sym_all)
		if b.sf.tree.has_bit(node, ast.nb_is_export_equals) {
			b.set_value_declaration(sym, node)
		}
	}
}

fn (mut b Binder) bind_jsx_attributes(node mem.NodeId) {
	if b.cached.jsx_attrs_sym == mem.empty_atom_id {
		b.cached.jsx_attrs_sym = b.intern(internal_symbol_name_jsx_attributes)
	}
	b.bind_anonymous_declaration_atom(node, sym_object_literal, b.cached.jsx_attrs_sym)
}

fn (mut b Binder) bind_jsx_attribute(node mem.NodeId, symbol_flags SymbolFlags, symbol_excludes SymbolFlags) {
	b.declare_symbol_and_add_to_symbol_table(node, symbol_flags, symbol_excludes)
}

fn (mut b Binder) set_export_context_flag(node mem.NodeId) {
	if (b.sf.tree.flags(node) & ast.nf_ambient) != 0 && !b.has_export_declarations(node) {
		b.add_node_flags(node, ast.nf_export_context)
	} else {
		b.clear_node_flags(node, ast.nf_export_context)
	}
}

fn (b &Binder) has_export_declarations(node mem.NodeId) bool {
	k := b.sf.kind(node)
	stmts := if k == .source_file {
		fast_stmts_of(b.sf, node)
	} else if k == .module_declaration {
		body := fast_body_of(b.sf, node)
		if body != mem.nil_node_id && b.sf.kind(body) == .module_block {
			fast_stmts_of(b.sf, body)
		} else {
			mem.nil_node_list_id
		}
	} else {
		mem.nil_node_list_id
	}
	for s in b.sf.tree.list_slice(stmts) {
		sk := b.sf.kind(s)
		if sk == .export_declaration || sk == .export_assignment {
			return true
		}
	}
	return false
}

@[noinline]
fn (mut b Binder) bind_function_expression(node mem.NodeId) {
	b.note_async_function(node)
	if b.current_flow != mem.nil_flow_id {
		b.bound.set_flow_nonzero(node, b.current_flow)
	}
	mut binding_atom := b.cached.fn_sym
	if b.sf.kind(node) == .function_expression {
		name_node := fast_name_of(b.sf, node)
		if name_node != mem.nil_node_id {
			b.check_strict_mode_function_name(node)
			if b.sf.kind(name_node) == .identifier {
				binding_atom = fast_ident_atom(b.sf, name_node)
			} else {
				binding_atom = b.intern(b.sf.tree.text_of(name_node))
			}
		}
	}
	b.bind_anonymous_declaration_atom(node, sym_function, binding_atom)
}

@[noinline]
fn (mut b Binder) bind_call_expression(node mem.NodeId) {
	if !b.skip_cjs_indicator && !b.seen_common_js_module_indicator
		&& is_require_call_atom(b.sf, node, false, b.cached.require_kw) {
		b.set_common_js_module_indicator(node)
	}
}

fn (mut b Binder) set_common_js_module_indicator(node mem.NodeId) bool {
	if b.sf.external_module_indicator != mem.nil_node_id
		&& b.sf.external_module_indicator != b.sf.root {
		return false
	}
	if !b.seen_common_js_module_indicator {
		b.seen_common_js_module_indicator = true
		b.bound.common_js_module_indicator = node
		if b.sf.external_module_indicator == mem.nil_node_id {
			b.bind_source_file_as_external_module()
		}
	}
	return true
}

@[noinline]
fn (mut b Binder) bind_class_like_declaration(node mem.NodeId) {
	if (b.sf.tree.flags(node) & ast.nf_ambient) == 0 {
		b.check_strict_mode_eval_or_arguments(node, fast_name_of(b.sf, node))
	}
	k := b.sf.kind(node)
	if k == .class_declaration {
		b.bind_block_scoped_declaration(node, sym_class, sym_class_excludes)
	} else {
		name_node := fast_name_of(b.sf, node)
		cname_atom := if name_node != mem.nil_node_id {
			if b.sf.kind(name_node) == .identifier {
				fast_ident_atom(b.sf, name_node)
			} else {
				b.intern(b.sf.tree.text_of(name_node))
			}
		} else {
			b.cached.cls_sym
		}
		b.bind_anonymous_declaration_atom(node, sym_class, cname_atom)
	}
	sym_id := b.bound.symbol_of(node)
	proto_atom := b.cached.prototype
	proto_sym := b.new_symbol(sym_property | sym_prototype, proto_atom)
	exports := b.get_exports(sym_id, 4)
	existing := b.bound.symbol_tables.get(exports, proto_atom)
	if existing != mem.nil_symbol_id {
		first_ed := b.bound.first_decl(existing)
		if first_ed != mem.nil_node_id {
			b.error_on_node(first_ed, 2300, 'prototype')
		}
	}
	b.bound.symbol_tables.set(exports, proto_atom, proto_sym)
	b.bound.symbols.get_mut(proto_sym).parent = sym_id
}

@[noinline]
fn (mut b Binder) bind_property_or_method_or_accessor(node mem.NodeId, symbol_flags SymbolFlags, symbol_excludes SymbolFlags) {
	b.note_async_function(node)
	if b.current_flow != mem.nil_flow_id
		&& is_object_literal_or_class_expression_method_or_accessor(b.sf, node) {
		b.bound.set_flow_nonzero(node, b.current_flow)
	}
	if has_dynamic_name(b.sf, node) {
		if b.cached.computed == mem.empty_atom_id {
			b.cached.computed = b.intern(internal_symbol_name_computed)
		}
		b.bind_anonymous_declaration_atom(node, symbol_flags, b.cached.computed)
	} else {
		b.declare_symbol_and_add_to_symbol_table(node, symbol_flags, symbol_excludes)
	}
}

@[noinline]
fn (mut b Binder) bind_function_or_constructor_type(node mem.NodeId) {
	name_atom := b.get_declaration_name_atom(node)
	sym := b.new_symbol(sym_signature, name_atom)
	b.add_declaration_to_symbol(sym, node, sym_signature)
	tl_sym := b.new_symbol(sym_type_literal, b.cached.type_sym)
	b.add_declaration_to_symbol(tl_sym, node, sym_type_literal)
	members := b.bound.symbol_tables.alloc(1)
	b.bound.symbol_tables.set(members, name_atom, sym)
	b.bound.symbols.get_mut(tl_sym).members = members
}

fn (mut b Binder) add_late_bound_assignment_declaration_to_symbol(node mem.NodeId, sym_id mem.SymbolId) {
	exports := b.get_exports(sym_id, 4)
	if b.cached.assign_decl_sym == mem.empty_atom_id {
		b.cached.assign_decl_sym = b.intern(internal_symbol_name_assignment_declaration)
	}
	assign_atom := b.cached.assign_decl_sym
	mut assign_sym := b.bound.symbol_tables.get(exports, assign_atom)
	if assign_sym == mem.nil_symbol_id {
		assign_sym = b.new_symbol(sym_none, assign_atom)
		b.bound.symbol_tables.set(exports, assign_atom, assign_sym)
	}
	b.bound.add_symbol_decl(assign_sym, node)
}

@[noinline]
fn (mut b Binder) bind_module_exports_assignment(node mem.NodeId) {
	if b.set_common_js_module_indicator(node) {
		file_sym := b.bound.symbol_of(b.sf.root)
		right := fast_right_of(b.sf, node)
		flags := if expression_is_alias(b.sf, right) { sym_alias } else { sym_property }
		exports := b.get_exports(file_sym, 4)
		sym := b.declare_symbol(exports, file_sym, node, flags, sym_none)
		b.set_value_declaration(sym, node)
	}
}

@[noinline]
fn (mut b Binder) bind_expando_property_assignment(node mem.NodeId) {
	b.expando_assignments << ExpandoAssignmentInfo{
		node:                  node
		container:             b.container
		block_scope_container: b.block_scope_container
	}
}

@[noinline]
fn (mut b Binder) bind_deferred_expando_assignments() {
	for info in b.expando_assignments {
		b.container = info.container
		b.block_scope_container = info.block_scope_container
		b.bind_deferred_expando_assignment(info.node)
	}
}

@[noinline]
fn (mut b Binder) bind_common_js_type_exports(module_sym mem.SymbolId) {
	if module_sym == mem.nil_symbol_id {
		return
	}
	module_exports := b.bound.symbols.get(module_sym).exports
	if module_exports == nil_symbol_table_id {
		return
	}
	if b.cached.export_equals == mem.empty_atom_id {
		b.cached.export_equals = b.intern(internal_symbol_name_export_equals)
	}
	export_equals_atom := b.cached.export_equals
	export_equals := b.bound.symbol_tables.get(module_exports, export_equals_atom)
	if export_equals == mem.nil_symbol_id {
		return
	}
	src_keys := b.bound.symbol_tables.keys(module_exports)
	n_keys := src_keys.len
	if n_keys == 0 {
		return
	}
	mut stack_buf := [64]mem.AtomId{}
	mut keys_ptr := unsafe { &stack_buf[0] }
	mut heap_keys := unsafe { &mem.AtomId(nil) }
	if n_keys > 64 {
		heap_keys = mem.alloc_noscan_array[mem.AtomId](n_keys)
		keys_ptr = heap_keys
	}
	unsafe {
		C.memcpy(keys_ptr, src_keys.data, uint(n_keys) * uint(sizeof(mem.AtomId)))
	}
	for i := 0; i < n_keys; i++ {
		k := unsafe { keys_ptr[i] }
		if k == export_equals_atom {
			continue
		}
		sym_id := b.bound.symbol_tables.get(module_exports, k)
		if sym_id == mem.nil_symbol_id {
			continue
		}
		if (b.bound.symbols.get(sym_id).flags & (sym_type | sym_namespace)) != 0 {
			ee_exports := b.get_exports(export_equals, 4)
			b.bound.symbol_tables.set(ee_exports, k, sym_id)
			b.bound.symbols.get_mut(export_equals).flags |= sym_namespace_module
		}
	}
	if heap_keys != unsafe { nil } {
		mem.free_noscan(heap_keys)
	}
}

fn (mut b Binder) bind_deferred_expando_assignment(node mem.NodeId) {
	parent := b.get_parent_of_property_assignment(node)
	mut sym := b.lookup_entity(parent, b.block_scope_container)
	if sym == mem.nil_symbol_id {
		sym = b.lookup_entity(parent, b.container)
	}
	sym = b.get_initializer_symbol(sym)
	if sym != mem.nil_symbol_id {
		b.bound.has_expando_assignments = true
		if has_dynamic_name(b.sf, node) {
			b.bind_anonymous_declaration(node, sym_property | sym_assignment, internal_symbol_name_computed)
			b.add_late_bound_assignment_declaration_to_symbol(node, sym)
		} else {
			exports := b.get_exports(sym, 4)
			name_atom := b.get_declaration_name_atom(node)
			existing := b.bound.symbol_tables.get(exports, name_atom)
			if existing == mem.nil_symbol_id
				|| (b.bound.symbols.get(existing).flags & sym_assignment) != 0 {
				b.declare_symbol(exports, sym, node, sym_property | sym_assignment, sym_property_excludes)
			}
		}
	}
}

fn (b &Binder) get_parent_of_property_assignment(node mem.NodeId) mem.NodeId {
	k := b.sf.kind(node)
	if k == .binary_expression {
		left := fast_left_of(b.sf, node)
		return fast_expr_of(b.sf, left)
	}
	if k == .call_expression {
		return b.sf.tree.list_at(fast_args_of(b.sf, node), 0)
	}
	return mem.nil_node_id
}

fn (mut b Binder) bind_exports_or_object_define_property(node mem.NodeId) {
	if b.set_common_js_module_indicator(node) {
		file_sym := b.bound.symbol_of(b.sf.root)
		mut flags := sym_function_scoped_variable
		if b.sf.kind(node) == .binary_expression {
			right := fast_right_of(b.sf, node)
			if expression_is_alias(b.sf, right) {
				flags = sym_alias
			}
		}
		exports := b.get_exports(file_sym, 4)
		b.declare_symbol(exports, file_sym, node, flags, sym_function_scoped_variable_excludes)
	}
}

fn (b &Binder) get_initializer_symbol(sym_id mem.SymbolId) mem.SymbolId {
	if sym_id == mem.nil_symbol_id {
		return mem.nil_symbol_id
	}
	decl := b.bound.symbols.get(sym_id).value_decl
	if decl == mem.nil_node_id {
		return mem.nil_symbol_id
	}
	dk := b.sf.kind(decl)
	in_js := is_in_js_file(b.sf, decl)
	if dk == .function_declaration || (in_js && dk == .class_declaration) {
		return sym_id
	}
	mut init := mem.nil_node_id
	if dk == .variable_declaration {
		vlist := b.sf.tree.parent(decl)
		is_const := vlist != mem.nil_node_id && (b.sf.tree.flags(vlist) & ast.nf_const) != 0
		if in_js || is_const {
			init = fast_init_of(b.sf, decl)
		} else {
			return mem.nil_symbol_id
		}
	} else if dk == .binary_expression && in_js {
		init = fast_right_of(b.sf, decl)
	} else {
		return mem.nil_symbol_id
	}
	if is_expando_initializer(b.sf, decl, init) {
		return b.bound.symbol_of(init)
	}
	return mem.nil_symbol_id
}

fn (mut b Binder) bind_this_property_assignment(node mem.NodeId) {
	if !is_in_js_file(b.sf, node) {
		return
	}
	left := fast_left_of(b.sf, node)
	if (b.sf.kind(left) == .property_access_expression
		&& b.sf.kind(fast_name_of(b.sf, left)) == .private_identifier)
		|| b.this_container == mem.nil_node_id {
		return
	}
	class_sym, sym_table := b.get_this_class_and_symbol_table()
	if sym_table != nil_symbol_table_id {
		if has_dynamic_name(b.sf, node) {
			b.declare_symbol_ex(sym_table, class_sym, node, sym_property, sym_none, true,
				true)
			b.add_late_bound_assignment_declaration_to_symbol(node, class_sym)
		} else {
			b.declare_symbol_ex(sym_table, class_sym, node, sym_property | sym_assignment,
				sym_none, true, false)
		}
	}
}

fn (mut b Binder) get_this_class_and_symbol_table() (mem.SymbolId, SymbolTableId) {
	if b.this_container == mem.nil_node_id {
		return mem.nil_symbol_id, nil_symbol_table_id
	}
	match b.sf.kind(b.this_container) {
		.constructor, .property_declaration, .method_declaration, .get_accessor, .set_accessor,
		.class_static_block_declaration {
			class_node := b.sf.tree.parent(b.this_container)
			class_sym := b.bound.symbol_of(class_node)
			if class_sym == mem.nil_symbol_id {
				return mem.nil_symbol_id, nil_symbol_table_id
			}
			tbl := if is_static(b.sf, b.this_container) {
				b.get_exports(class_sym, 4)
			} else {
				b.get_members(class_sym, 4)
			}
			return class_sym, tbl
		}
		else {
			return mem.nil_symbol_id, nil_symbol_table_id
		}
	}
}

fn (mut b Binder) bind_enum_declaration(node mem.NodeId) {
	if is_enum_const(b.sf, node) {
		b.bind_block_scoped_declaration(node, sym_const_enum, sym_const_enum_excludes)
	} else {
		b.bind_block_scoped_declaration(node, sym_regular_enum, sym_regular_enum_excludes)
	}
}

@[noinline]
fn (mut b Binder) bind_variable_declaration_or_binding_element(node mem.NodeId) {
	name := fast_name_of(b.sf, node)
	b.check_strict_mode_eval_or_arguments(node, name)
	if name != mem.nil_node_id && !is_binding_pattern(b.sf, name) {
		if b.sf.kind(name) == .identifier {
			if b.cached.kw_let != mem.empty_atom_id && fast_ident_atom(b.sf, name) == b.cached.kw_let {
				cf := get_combined_node_flags(b.sf, node)
				if (cf & (ast.nf_let | ast.nf_const)) != 0 && (cf & ast.nf_ambient) == 0 {
					b.error_on_node(name, 2480)
				}
			}
		}
		if !b.sf.is_declaration_file && b.sf.kind(name) == .identifier {
			nk := b.sf.kind(node)
			if nk == .binding_element {
				a := b.sf.tree.identifier_atom(name)
				eff_a := if a != mem.empty_atom_id {
					a
				} else {
					b.intern(b.sf.tree.identifier_text(name))
				}
				b.bound.has_flow_alias_bloom = true
				b.bound.flow_alias_bloom[(u32(eff_a) >> 6) & 3] |= u64(1) << (u32(eff_a) & 63)
			} else if nk == .variable_declaration
				&& (get_combined_node_flags(b.sf, node) & ast.nf_const) != 0 {
				vd := b.sf.tree.as_variable_decl(node)
				if vd.type_node == mem.nil_node_id && vd.initializer != mem.nil_node_id {
					a := b.sf.tree.identifier_atom(name)
					eff_a := if a != mem.empty_atom_id {
						a
					} else {
						b.intern(b.sf.tree.identifier_text(name))
					}
					b.bound.has_flow_alias_bloom = true
					b.bound.flow_alias_bloom[(u32(eff_a) >> 6) & 3] |= u64(1) << (u32(eff_a) & 63)
				}
			}
		}
		mut extra_def_assign := sym_none
		if !b.sf.is_declaration_file && b.sf.kind(node) == .variable_declaration {
			vd := b.sf.tree.as_variable_decl(node)
			if vd.initializer == mem.nil_node_id
				&& (get_combined_modifier_flags(b.sf, node) & ast.mf_ambient) == 0
				&& b.sf.tree.get_node_field_row(node, &ast.slot_exclamation_token) == mem.nil_node_id {
				parent := b.sf.tree.parent(node)
				mut in_for := false
				if parent != mem.nil_node_id {
					gp := b.sf.tree.parent(parent)
					if gp != mem.nil_node_id {
						gpk := b.sf.kind(gp)
						if gpk == .for_in_statement || gpk == .for_of_statement {
							in_for = true
						}
					}
				}
				if !in_for {
					extra_def_assign = sym_needs_def_assign
				}
			}
		}
		if is_variable_declaration_initialized_to_require_atom(b.sf, node, b.cached.require_kw) {
			b.declare_symbol_and_add_to_symbol_table(node, sym_alias, sym_alias_excludes)
		} else if is_block_or_catch_scoped(b.sf, node) {
			b.bind_block_scoped_declaration(node, sym_block_scoped_variable | extra_def_assign,
				sym_block_scoped_variable_excludes)
		} else if is_part_of_parameter_declaration(b.sf, node) {
			b.declare_symbol_and_add_to_symbol_table(node, sym_function_scoped_variable,
				sym_parameter_excludes)
		} else {
			b.declare_symbol_and_add_to_symbol_table(node, sym_function_scoped_variable | extra_def_assign,
				sym_function_scoped_variable_excludes)
		}
	}
}

@[noinline]
fn (mut b Binder) bind_parameter_binding_pattern(node mem.NodeId, parent mem.NodeId) {
	params := b.sf.tree.list_slice(fast_params_of(b.sf, parent))
	mut idx := -1
	for i, p in params {
		if p == node {
			idx = i
			break
		}
	}
	pname := match idx {
		0 { '__0' }
		1 { '__1' }
		2 { '__2' }
		3 { '__3' }
		4 { '__4' }
		5 { '__5' }
		6 { '__6' }
		7 { '__7' }
		else { '__${idx}' }
	}
	b.bind_anonymous_declaration(node, sym_function_scoped_variable, pname)
}

@[noinline]
fn (mut b Binder) bind_parameter_property(node mem.NodeId, parent mem.NodeId) {
	class_decl := b.sf.tree.parent(parent)
	class_sym := b.bound.symbol_of(class_decl)
	qtok := fast_q_token_of(b.sf, node)
	flags := sym_property | if qtok != mem.nil_node_id { sym_optional } else { sym_none }
	members := b.get_members(class_sym, 4)
	b.declare_symbol(members, class_sym, node, flags, sym_property_excludes)
}

@[noinline]
fn (mut b Binder) bind_parameter(node mem.NodeId) {
	name := fast_name_of(b.sf, node)
	parent := b.sf.tree.parent(node)
	if (b.sf.tree.flags(node) & ast.nf_ambient) == 0 {
		b.check_strict_mode_eval_or_arguments(node, name)
	}
	if _unlikely_(name != mem.nil_node_id && is_binding_pattern(b.sf, name)) {
		b.bind_parameter_binding_pattern(node, parent)
	} else {
		b.declare_symbol_and_add_to_symbol_table(node, sym_function_scoped_variable, sym_parameter_excludes)
	}
	if _unlikely_(parent != mem.nil_node_id && is_parameter_property_declaration(b.sf, node, parent)) {
		b.bind_parameter_property(node, parent)
	}
}

@[noinline]
fn (mut b Binder) bind_function_declaration(node mem.NodeId) {
	b.note_async_function(node)
	b.check_strict_mode_function_name(node)
	b.bind_block_scoped_declaration(node, sym_function, sym_function_excludes)
}

fn (mut b Binder) get_infer_type_container(node mem.NodeId) mem.NodeId {
	mut cur := node
	for cur != mem.nil_node_id {
		parent := b.sf.tree.parent(cur)
		if parent != mem.nil_node_id && b.sf.kind(parent) == .conditional_type
			&& fast_extends_type_of(b.sf, parent) == cur {
			return parent
		}
		cur = parent
	}
	return mem.nil_node_id
}

@[noinline]
fn (mut b Binder) bind_anonymous_declaration(node mem.NodeId, symbol_flags SymbolFlags, name string) mem.SymbolId {
	sym := b.new_symbol_str(symbol_flags, name)
	if (symbol_flags & (sym_enum_member | sym_class_member)) != 0 {
		b.bound.symbols.get_mut(sym).parent = b.bound.symbol_of(b.container)
	}
	b.add_declaration_to_symbol(sym, node, symbol_flags)
	return sym
}

@[noinline]
fn (mut b Binder) bind_anonymous_declaration_atom(node mem.NodeId, symbol_flags SymbolFlags, name_atom mem.AtomId) mem.SymbolId {
	sym := b.new_symbol(symbol_flags, name_atom)
	if (symbol_flags & (sym_enum_member | sym_class_member)) != 0 {
		b.bound.symbols.get_mut(sym).parent = b.bound.symbol_of(b.container)
	}
	b.add_declaration_to_symbol(sym, node, symbol_flags)
	return sym
}

@[noinline]
fn (mut b Binder) bind_block_scoped_declaration(node mem.NodeId, symbol_flags SymbolFlags, symbol_excludes SymbolFlags) mem.SymbolId {
	bsc := b.block_scope_container
	bsk := b.sf.kind(bsc)
	if bsk == .module_declaration
		|| (bsk == .source_file && b.is_external_or_common_js_module()) {
		return b.declare_module_member(node, symbol_flags, symbol_excludes)
	}
	locals := b.get_locals(bsc)
	return b.declare_symbol(locals, mem.nil_symbol_id, node, symbol_flags, symbol_excludes)
}

@[noinline]
fn (mut b Binder) bind_type_parameter(node mem.NodeId) {
	parent := b.sf.tree.parent(node)
	if parent != mem.nil_node_id && b.sf.kind(parent) == .infer_type {
		container := b.get_infer_type_container(parent)
		if container != mem.nil_node_id {
			locals := b.get_locals(container)
			b.declare_symbol(locals, mem.nil_symbol_id, node, sym_type_parameter, sym_type_parameter_excludes)
		} else {
			name := b.get_declaration_name(node)
			b.bind_anonymous_declaration(node, sym_type_parameter, name)
		}
	} else {
		b.declare_symbol_and_add_to_symbol_table(node, sym_type_parameter, sym_type_parameter_excludes)
	}
}

fn (mut b Binder) lookup_entity(node mem.NodeId, container mem.NodeId) mem.SymbolId {
	if node == mem.nil_node_id {
		return mem.nil_symbol_id
	}
	if b.sf.kind(node) == .identifier {
		return b.lookup_name(fast_ident_atom(b.sf, node), container)
	}
	expr := fast_expr_of(b.sf, node)
	mut tbl := nil_symbol_table_id
	if expr != mem.nil_node_id && b.sf.kind(expr) == .this_keyword {
		_, tbl = b.get_this_class_and_symbol_table()
	} else {
		init_sym := b.get_initializer_symbol(b.lookup_entity(expr, container))
		if init_sym != mem.nil_symbol_id {
			tbl = b.bound.symbols.get(init_sym).exports
		}
	}
	if tbl != nil_symbol_table_id {
		name_node := get_element_or_property_access_name(b.sf, node)
		if name_node != mem.nil_node_id {
			atom := if b.sf.kind(name_node) == .identifier {
				fast_ident_atom(b.sf, name_node)
			} else {
				b.intern(b.sf.tree.text_of(name_node))
			}
			return b.bound.symbol_tables.get(tbl, atom)
		}
	}
	return mem.nil_symbol_id
}

fn (mut b Binder) lookup_name(name mem.AtomId, start_container mem.NodeId) mem.SymbolId {
	mut container := start_container
	for container != mem.nil_node_id {
		locals := b.bound.locals_of(container)
		if locals != nil_symbol_table_id {
			local := b.bound.symbol_tables.get(locals, name)
			if local != mem.nil_symbol_id
				&& (b.bound.symbols.get(local).flags & (sym_value | sym_export_value | sym_alias)) != 0 {
				exp := b.bound.symbols.get(local).export_symbol
				return if exp != mem.nil_symbol_id { exp } else { local }
			}
		}
		csym := b.bound.symbol_of(container)
		if csym != mem.nil_symbol_id {
			exports := b.bound.symbols.get(csym).exports
			if exports != nil_symbol_table_id {
				sym := b.bound.symbol_tables.get(exports, name)
				if sym != mem.nil_symbol_id {
					return sym
				}
			}
		}
		if container == b.container {
			break
		}
		container = b.sf.tree.parent(container)
	}
	return mem.nil_symbol_id
}

// ============================================================================
// Strict-Mode & Contextual Identifier Checks
// ============================================================================

fn find_use_strict_prologue(sf &ast.SourceFileData, stmts mem.NodeListId) bool {
	if stmts <= mem.empty_node_list_id {
		return false
	}
	for stmt in sf.tree.list_slice(stmts) {
		if sf.kind(stmt) != .expression_statement {
			return false
		}
		expr := fast_expr_of(sf, stmt)
		if expr == mem.nil_node_id || sf.kind(expr) != .string_literal {
			return false
		}
		pos := skip_trivia(sf.text, int(sf.pos(expr)))
		end := int(sf.end(expr))
		if pos >= 0 && end <= sf.text.len && pos < end {
			if slice_eq_ascii(sf.text, pos, end, '"use strict"')
				|| slice_eq_ascii(sf.text, pos, end, "'use strict'") {
				return true
			}
		}
	}
	return false
}

@[inline]
fn (b &Binder) is_in_strict_mode(node mem.NodeId) bool {
	if b.file_is_strict {
		return true
	}
	mut cur := node
	for cur != mem.nil_node_id {
		k := b.sf.kind(cur)
		if k == .class_declaration || k == .class_expression {
			return true
		}
		if ast.is_function_like_kind(k) {
			body := fast_body_of(b.sf, cur)
			if body != mem.nil_node_id && b.sf.kind(body) == .block
				&& find_use_strict_prologue(b.sf, fast_stmts_of(b.sf, body)) {
				return true
			}
		}
		if k == .source_file {
			break
		}
		cur = b.sf.tree.parent(cur)
	}
	return false
}

@[noinline]
fn (mut b Binder) check_contextual_identifier_slow(node mem.NodeId, atom mem.AtomId) {
	c := &b.cached
	is_future := (c.kw_implements != mem.empty_atom_id && atom == c.kw_implements)
		|| (c.kw_interface != mem.empty_atom_id && atom == c.kw_interface)
		|| (c.kw_let != mem.empty_atom_id && atom == c.kw_let)
		|| (c.kw_package != mem.empty_atom_id && atom == c.kw_package)
		|| (c.kw_private != mem.empty_atom_id && atom == c.kw_private)
		|| (c.kw_protected != mem.empty_atom_id && atom == c.kw_protected)
		|| (c.kw_public != mem.empty_atom_id && atom == c.kw_public)
		|| (c.kw_static != mem.empty_atom_id && atom == c.kw_static)
		|| (c.kw_yield != mem.empty_atom_id && atom == c.kw_yield)
	is_await := c.kw_await != mem.empty_atom_id && atom == c.kw_await
	if !is_future && !is_await {
		return
	}
	flags := b.sf.tree.flags(node)
	if !is_identifier_name(b.sf, node) {
		if is_future {
			if b.is_in_strict_mode(node) {
				msg := b.get_strict_mode_identifier_message(node)
				b.error_on_node(node, msg, declaration_name_to_string(b.sf, node))
			} else if c.kw_yield != mem.empty_atom_id && atom == c.kw_yield
				&& (flags & ast.nf_yield_context) != 0 {
				b.error_on_node(node, 1359, declaration_name_to_string(b.sf, node))
			}
		} else if is_await {
			if is_external_module(b.sf) && is_in_top_level_context(b.sf, node) {
				b.error_on_node(node, 1262, declaration_name_to_string(b.sf, node))
			} else if (flags & ast.nf_await_context) != 0 {
				b.error_on_node(node, 1359, declaration_name_to_string(b.sf, node))
			}
		}
	}
}

@[inline]
fn (mut b Binder) check_contextual_identifier(node mem.NodeId) {
	atom := fast_ident_atom(b.sf, node)
	if _likely_(u32(atom) - 1 >= b.cached.max_kw_atom) {
		return
	}
	b.check_contextual_identifier_slow(node, atom)
}

@[inline]
fn (mut b Binder) check_private_identifier(node mem.NodeId) {
	if b.cached.hash_constructor != mem.empty_atom_id
		&& fast_ident_atom(b.sf, node) == b.cached.hash_constructor
		&& b.sf.parse_diagnostics.len == 0 {
		b.error_on_node(node, 18012, declaration_name_to_string(b.sf, node))
	}
}

fn (b &Binder) get_strict_mode_identifier_message(node mem.NodeId) u32 {
	if get_containing_class(b.sf, node) != mem.nil_node_id {
		return 1213
	}
	if b.sf.external_module_indicator != mem.nil_node_id {
		return 1214
	}
	return 1212
}

fn (mut b Binder) check_strict_mode_function_name(node mem.NodeId) {
	if (b.sf.tree.flags(node) & ast.nf_ambient) == 0 {
		b.check_strict_mode_eval_or_arguments(node, fast_name_of(b.sf, node))
	}
}

fn (mut b Binder) check_strict_mode_binary_expression(node mem.NodeId) {
	left := fast_left_of(b.sf, node)
	op := b.sf.kind(fast_op_tok_of(b.sf, node))
	if is_left_hand_side_expression(b.sf, left) && ast.is_assignment_operator_kind(op) {
		b.check_strict_mode_eval_or_arguments(node, left)
	}
}

fn (mut b Binder) check_strict_mode_catch_clause(node mem.NodeId) {
	vdecl := fast_var_decl_of(b.sf, node)
	if vdecl != mem.nil_node_id {
		b.check_strict_mode_eval_or_arguments(node, fast_name_of(b.sf, vdecl))
	}
}

fn (mut b Binder) check_strict_mode_delete_expression(node mem.NodeId) {
	expr := fast_expr_of(b.sf, node)
	if expr != mem.nil_node_id && b.sf.kind(expr) == .identifier && b.is_in_strict_mode(node) {
		b.error_on_node(expr, 1102)
	}
}

@[noinline]
fn (mut b Binder) check_strict_mode_postfix_unary_expression(node mem.NodeId) {
	op := fast_op_kind(b.sf, node)
	if op == .plus_plus_token || op == .minus_minus_token {
		b.check_strict_mode_eval_or_arguments(node, fast_operand_of(b.sf, node))
	}
}

@[noinline]
fn (mut b Binder) check_strict_mode_prefix_unary_expression(node mem.NodeId) {
	op := fast_op_kind(b.sf, node)
	if op == .plus_plus_token || op == .minus_minus_token {
		b.check_strict_mode_eval_or_arguments(node, fast_operand_of(b.sf, node))
	}
}

fn (mut b Binder) check_strict_mode_with_statement(node mem.NodeId) {
	if b.is_in_strict_mode(node) {
		b.error_on_first_token(node, 1101)
	}
}

fn (mut b Binder) check_strict_mode_labeled_statement(node mem.NodeId) {
	stmt := fast_stmt_of(b.sf, node)
	if is_declaration_statement(b.sf, stmt) || b.sf.kind(stmt) == .variable_statement {
		label := fast_label_of(b.sf, node)
		b.error_on_first_token(label, 1344)
	}
}

@[inline]
fn (b &Binder) is_eval_or_arguments_atom(node mem.NodeId) bool {
	if (b.cached.eval_kw == mem.empty_atom_id && b.cached.arguments_kw == mem.empty_atom_id)
		|| node == mem.nil_node_id || b.sf.kind(node) != .identifier {
		return false
	}
	a := fast_ident_atom(b.sf, node)
	return (b.cached.eval_kw != mem.empty_atom_id && a == b.cached.eval_kw)
		|| (b.cached.arguments_kw != mem.empty_atom_id && a == b.cached.arguments_kw)
}

@[inline]
fn (mut b Binder) check_strict_mode_eval_or_arguments(context_node mem.NodeId, name mem.NodeId) {
	if b.is_eval_or_arguments_atom(name) && b.is_in_strict_mode(context_node) {
		msg := b.get_strict_mode_eval_or_arguments_message(context_node)
		b.error_on_node(name, msg, b.sf.tree.identifier_text(name))
	}
}

fn (b &Binder) get_strict_mode_eval_or_arguments_message(node mem.NodeId) u32 {
	if is_class_like(b.sf, node) || get_containing_class(b.sf, node) != mem.nil_node_id {
		return 1210
	}
	if b.sf.external_module_indicator != mem.nil_node_id {
		return 1215
	}
	return 1100
}

// ============================================================================
// Container & Control-Flow Traversal
// ============================================================================

@[inline]
pub fn get_container_flags(sf &ast.SourceFileData, node mem.NodeId) ContainerFlags {
	return get_container_flags_with_kind(sf, node, sf.kind(node))
}

fn (mut b Binder) add_to_container_chain(next mem.NodeId) {
	if b.last_container != mem.nil_node_id {
		b.bound.set_next_container(b.last_container, next)
	}
	b.last_container = next
}

fn (mut b Binder) bind_container(node mem.NodeId, container_flags ContainerFlags) {
	b.bind_container_with_kind(node, b.sf.kind(node), container_flags)
}

@[noinline]
fn (mut b Binder) bind_container_with_kind(node mem.NodeId, k ast.SyntaxKind, container_flags ContainerFlags) {
	save_container := b.container
	save_this_container := b.this_container
	save_block_scope_container := b.block_scope_container

	if (container_flags & container_is_container) != 0 {
		b.container = node
		b.block_scope_container = node
		if (container_flags & container_has_locals) != 0 {
			b.add_to_container_chain(node)
		}
	} else if (container_flags & container_is_block_scoped_container) != 0 {
		b.block_scope_container = node
		b.add_to_container_chain(node)
	}
	if (container_flags & container_is_this_container) != 0 {
		b.this_container = node
	}
	if (container_flags & container_is_control_flow_container) != 0 {
		if b.skip_flow {
			save_seen_this_keyword := b.seen_this_keyword
			b.seen_this_keyword = false
			b.bind_children_with_kind(node, k)
			b.clear_node_flags(node, ast.nf_reachability_and_emit_flags | ast.nf_contains_this)
			if b.seen_this_keyword {
				b.add_node_flags(node, ast.nf_contains_this)
			}
			if k == .source_file && b.emit_flags != 0 {
				b.add_node_flags(node, b.emit_flags)
			}
			if (container_flags & container_propagates_this_keyword) != 0 {
				b.seen_this_keyword = save_seen_this_keyword || b.seen_this_keyword
			} else {
				b.seen_this_keyword = save_seen_this_keyword
			}
		} else {
			save_flow_container := b.flow_container
			save_current_flow := b.current_flow
			save_break_target := b.current_break_target
			save_continue_target := b.current_continue_target
			save_return_target := b.current_return_target
			save_exception_target := b.current_exception_target
			save_label_base := b.label_base
			save_has_explicit_return := b.has_explicit_return
			save_seen_this_keyword := b.seen_this_keyword

			is_gen_fn_expr := k == .function_expression
				&& fast_asterisk_of(b.sf, node) != mem.nil_node_id
			is_immediately_invoked := ((container_flags & container_is_function_expression) != 0
				&& !has_syntactic_modifier(b.sf, node, ast.mf_async) && !is_gen_fn_expr
				&& is_immediately_invoked_function_expression(b.sf, node) != mem.nil_node_id)
				|| k == .class_static_block_declaration

			if !is_immediately_invoked {
				b.flow_container = node
				start_flow := b.new_flow_node(flow_start)
				b.current_flow = start_flow
				if (container_flags & (container_is_function_expression | container_is_object_literal_or_class_expr_method_or_accessor)) != 0 {
					b.bound.flows.get_mut(start_flow).node = node
				}
			}

			if is_immediately_invoked || k == .constructor {
				b.current_return_target = b.create_branch_label()
			} else {
				b.current_return_target = mem.nil_flow_id
			}
			b.current_exception_target = mem.nil_flow_id
			b.current_break_target = mem.nil_flow_id
			b.current_continue_target = mem.nil_flow_id
			b.label_base = b.active_labels.len
			b.has_explicit_return = false
			b.seen_this_keyword = false

			b.bind_children_with_kind(node, k)

			b.clear_node_flags(node, ast.nf_reachability_and_emit_flags | ast.nf_contains_this)
			if b.current_flow != mem.nil_flow_id
				&& (b.bound.flows.get(b.current_flow).flags & flow_unreachable) == 0
				&& (container_flags & container_is_function_like) != 0 {
				body := fast_body_of(b.sf, node)
				if body != mem.nil_node_id {
					b.add_node_flags(node, ast.nf_has_implicit_return)
					if b.has_explicit_return {
						b.add_node_flags(node, ast.nf_has_explicit_return)
					}
					b.bound.set_end_flow(node, b.current_flow)
				}
			}
			if b.seen_this_keyword {
				b.add_node_flags(node, ast.nf_contains_this)
			}
			if k == .source_file && b.emit_flags != 0 {
				b.add_node_flags(node, b.emit_flags)
			}
			if b.current_return_target != mem.nil_flow_id {
				b.add_antecedent(b.current_return_target, b.current_flow)
				b.current_flow = b.finish_flow_label(b.current_return_target)
				if k == .constructor || k == .class_static_block_declaration {
					b.bound.set_return_flow(node, b.current_flow)
				}
			}
			if !is_immediately_invoked {
				b.flow_container = save_flow_container
				b.current_flow = save_current_flow
			}
			b.current_break_target = save_break_target
			b.current_continue_target = save_continue_target
			b.current_return_target = save_return_target
			b.current_exception_target = save_exception_target
			unsafe {
				b.active_labels.len = b.label_base
			}
			b.label_base = save_label_base
			b.has_explicit_return = save_has_explicit_return
			if (container_flags & container_propagates_this_keyword) != 0 {
				b.seen_this_keyword = save_seen_this_keyword || b.seen_this_keyword
			} else {
				b.seen_this_keyword = save_seen_this_keyword
			}
		}
	} else if (container_flags & container_is_interface) != 0 {
		save_seen_this := b.seen_this_keyword
		b.seen_this_keyword = false
		b.bind_children(node)
		if b.seen_this_keyword {
			b.add_node_flags(node, ast.nf_contains_this)
		} else {
			b.clear_node_flags(node, ast.nf_contains_this)
		}
		b.seen_this_keyword = save_seen_this
	} else {
		b.bind_children(node)
	}

	if _unlikely_(k == .source_file && b.sf.is_js()) {
		b.bind_container_js_source_post()
	}

	if _unlikely_((k == .source_file && b.is_external_or_common_js_module())
		|| is_ambient_module_atom(b.sf, node, b.cached.global_kw)) {
		b.bind_common_js_type_exports(b.bound.symbol_of(node))
	}

	b.container = save_container
	b.this_container = save_this_container
	b.block_scope_container = save_block_scope_container
}

@[noinline]
fn (mut b Binder) bind_container_js_source_post() {
	// Deferred top-level JS @typedef/@callback tags run after CommonJS indicators are detected
	if b.deferred_js_typedefs.len > 0 {
		mut deferred := unsafe { b.deferred_js_typedefs }
		b.deferred_js_typedefs = []DeferredJSTypedefInfo{}
		for info in deferred {
			b.container = info.container
			b.block_scope_container = info.block_scope_container
			b.bind_js_typedef_or_callback_tag(info.tag)
		}
		unsafe {
			if deferred.cap > 0 {
				deferred.free()
			}
		}
	}
	if b.seen_common_js_module_indicator {
		b.declare_common_js_variable('module')
		b.declare_common_js_variable('exports')
	}
}

@[noinline]
fn (mut b Binder) declare_common_js_variable(name string) {
	locals := b.get_locals(b.sf.root)
	atom := b.intern(name)
	if b.bound.symbol_tables.get(locals, atom) == mem.nil_symbol_id {
		sym := b.new_symbol(sym_function_scoped_variable | sym_module_exports, atom)
		mut s := b.bound.symbols.get_mut(sym)
		s.value_decl = b.sf.root
		b.bound.add_symbol_decl(sym, b.sf.root)
		if name == 'module' {
			exp_atom := b.intern('exports')
			exp_prop := b.new_symbol(sym_module_exports | sym_property, exp_atom)
			mut ep := b.bound.symbols.get_mut(exp_prop)
			ep.value_decl = b.sf.root
			ep.parent = sym
			b.bound.add_symbol_decl(exp_prop, b.sf.root)
			members := b.bound.symbol_tables.alloc(1)
			b.bound.symbol_tables.set(members, exp_atom, exp_prop)
			b.bound.symbols.get_mut(sym).members = members
		}
		b.bound.symbol_tables.set(locals, atom, sym)
	}
}

fn (mut b Binder) bind_children(node mem.NodeId) {
	b.bind_children_with_kind(node, b.sf.kind(node))
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_children_with_kind(node mem.NodeId, k ast.SyntaxKind) {
	w0 := unsafe { b.words[node] }
	b.bind_children_with_kind_cls(node, k, u8((w0 >> 16) & 0xff))
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_unreachable_node_cls(node mem.NodeId, cls u8, save_in_assign bool) {
	b.bound.delete_flow(node)
	if is_potentially_executable_node(b.sf, node) {
		b.add_node_flags(node, ast.nf_unreachable)
	}
	b.bind_each_child_cls(node, cls)
	b.in_assignment_pattern = save_in_assign
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_children_with_kind_cls(node mem.NodeId, k ast.SyntaxKind, cls u8) {
	save_in_assign := b.in_assignment_pattern
	b.in_assignment_pattern = false

	if b.skip_flow {
		if k == .source_file {
			stmts := fast_stmts_of(b.sf, node)
			b.bind_each_statement_functions_first(stmts)
			eof := fast_eof_of(b.sf, node)
			b.bind(eof)
		} else if k == .block || k == .module_block {
			stmts := fast_stmts_of(b.sf, node)
			b.bind_each_statement_functions_first(stmts)
		} else {
			b.bind_each_child_cls(node, cls)
		}
		b.in_assignment_pattern = save_in_assign
		return
	}

	if _unlikely_(b.current_flow == b.bound.unreachable_flow) {
		b.bind_unreachable_node_cls(node, cls, save_in_assign)
		return
	}

	if !b.suppress_ident_flow && u16(k) >= ast.kind_first_statement_u16
		&& u16(k) <= ast.kind_last_statement_u16
		&& (bind_kind_flags[int(k)] & bkf_skip_stmt_flow) == 0 {
		if b.current_flow != mem.nil_flow_id {
			b.bound.set_flow_nonzero(node, b.current_flow)
		}
	}

	match k {
		.while_statement {
			b.bind_while_statement(node)
		}
		.do_statement {
			b.bind_do_statement(node)
		}
		.for_statement {
			b.bind_for_statement(node)
		}
		.for_in_statement, .for_of_statement {
			b.bind_for_in_or_for_of_statement(node)
		}
		.if_statement {
			b.bind_if_statement(node)
		}
		.return_statement {
			b.bind_return_statement(node)
		}
		.throw_statement {
			b.bind_throw_statement(node)
		}
		.break_statement {
			b.bind_break_statement(node)
		}
		.continue_statement {
			b.bind_continue_statement(node)
		}
		.try_statement {
			b.bind_try_statement(node)
		}
		.switch_statement {
			b.bind_switch_statement(node)
		}
		.case_block {
			b.bind_case_block(node)
		}
		.case_clause, .default_clause {
			b.bind_case_or_default_clause(node)
		}
		.expression_statement {
			b.bind_expression_statement(node)
		}
		.labeled_statement {
			b.bind_labeled_statement(node)
		}
		.prefix_unary_expression {
			b.bind_prefix_unary_expression_flow(node)
		}
		.postfix_unary_expression {
			b.bind_postfix_unary_expression_flow(node)
		}
		.binary_expression {
			if is_destructuring_assignment(b.sf, node) {
				b.in_assignment_pattern = save_in_assign
				b.bind_destructuring_assignment_flow(node)
				return
			}
			b.bind_binary_expression_flow(node)
		}
		.delete_expression {
			b.bind_delete_expression_flow(node)
		}
		.conditional_expression {
			b.bind_conditional_expression_flow(node)
		}
		.variable_declaration {
			b.bind_variable_declaration_flow(node)
		}
		.property_access_expression, .element_access_expression {
			b.bind_access_expression_flow(node)
		}
		.call_expression {
			b.bind_call_expression_flow(node)
		}
		.non_null_expression {
			b.bind_non_null_expression_flow(node)
		}
		.source_file {
			stmts := fast_stmts_of(b.sf, node)
			b.bind_each_statement_functions_first(stmts)
			eof := fast_eof_of(b.sf, node)
			b.bind(eof)
		}
		.block, .module_block {
			stmts := fast_stmts_of(b.sf, node)
			b.bind_each_statement_functions_first(stmts)
		}
		.binding_element {
			b.bind_binding_element_flow(node)
		}
		.parameter {
			b.bind_parameter_flow(node)
		}
		.object_literal_expression, .array_literal_expression, .property_assignment,
		.spread_element {
			b.in_assignment_pattern = save_in_assign
			b.bind_each_child_cls(node, cls)
			return
		}
		else {
			b.bind_each_child_cls(node, cls)
		}
	}
	b.in_assignment_pattern = save_in_assign
}

@[direct_array_access; inline]
fn (mut b Binder) bind_each_child(node mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	b.bind_each_child_cls(node, b.sf.tree.class(node))
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_modifier_list(list_id mem.NodeListId) {
	if list_id <= mem.empty_node_list_id || int(list_id) >= b.list_metas_len {
		return
	}
	words := b.words
	meta := unsafe { b.list_metas_ptr[list_id] }
	start := int(meta.start)
	end := start + int(meta.len)
	list_nodes_ptr := b.list_nodes_ptr
	for i := start; i < end; i++ {
		child := unsafe { list_nodes_ptr[i] }
		if child != mem.nil_node_id {
			cw0 := unsafe { words[child] }
			ck := unsafe { ast.SyntaxKind(u16(cw0 & 0xffff)) }
			cfl := unsafe { words[int(child) + 1] }
			if ck == .decorator || (cfl & (ast.nf_this_node_has_error | ast.nf_has_jsdoc)) != 0 {
				b.bind_child_cold(child)
			}
		}
	}
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_each_child_walk_slow(node mem.NodeId, walk_in u64) {
	mut walk := walk_in
	words := b.words
	mut wp := unsafe { words + int(node) + mem.node_header_words }
	for {
		code := u8(walk & 0xf)
		val := unsafe { *wp }
		if val != 0 {
			// Bitmask 0x36 covers child node walks: walk_node (1), embedded_statement (2),
			// function_body (4), iteration_body (5).
			if _likely_(((u32(1) << code) & 0x36) != 0) {
				b.bind_child_with_words(mem.NodeId(val), words)
			} else if ((u32(1) << code) & walk_list_mask) != 0 {
				b.bind_node_list(mem.NodeListId(val))
			} else if code == ast.walk_modifier_list {
				b.bind_modifier_list(mem.NodeListId(val))
			} else if code == ast.walk_token {
				tok := mem.NodeId(val)
				tfl := unsafe { words[int(tok) + 1] }
				if _unlikely_((tfl & (ast.nf_this_node_has_error | ast.nf_has_jsdoc)) != 0) {
					b.bind_token_with_flags(tok, tfl)
				}
			}
		}
		walk >>= 4
		if walk == 0 {
			break
		}
		wp = unsafe { wp + 1 }
	}
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_each_child_cls(node mem.NodeId, cls u8) {
	walk := ast.class_walk[cls]
	if walk == 0 {
		return
	}
	words := b.words
	base := int(node) + mem.node_header_words
	if walk == 1 {
		val := unsafe { words[base] }
		if val != 0 {
			b.bind_child_with_words(mem.NodeId(val), words)
		}
		return
	}
	if walk == 8 {
		val := unsafe { words[base] }
		if val != 0 {
			b.bind_node_list(mem.NodeListId(val))
		}
		return
	}
	if walk == 0x11 {
		v0 := unsafe { words[base] }
		if v0 != 0 {
			b.bind_child_with_words(mem.NodeId(v0), words)
		}
		v1 := unsafe { words[base + 1] }
		if v1 != 0 {
			b.bind_child_with_words(mem.NodeId(v1), words)
		}
		return
	}
	if walk == 0x81 {
		v0 := unsafe { words[base] }
		if v0 != 0 {
			b.bind_child_with_words(mem.NodeId(v0), words)
		}
		v1 := unsafe { words[base + 1] }
		if v1 != 0 {
			b.bind_node_list(mem.NodeListId(v1))
		}
		return
	}
	if walk == 0x1a1 {
		v0 := unsafe { words[base] }
		if v0 != 0 {
			b.bind_child_with_words(mem.NodeId(v0), words)
		}
		tok := unsafe { mem.NodeId(words[base + 1]) }
		if tok != 0 {
			tfl := unsafe { words[int(tok) + 1] }
			if _unlikely_((tfl & (ast.nf_this_node_has_error | ast.nf_has_jsdoc)) != 0) {
				b.bind_token_with_flags(tok, tfl)
			}
		}
		v2 := unsafe { words[base + 2] }
		if v2 != 0 {
			b.bind_child_with_words(mem.NodeId(v2), words)
		}
		return
	}
	if walk == 0x111 {
		v0 := unsafe { words[base] }
		if v0 != 0 {
			b.bind_child_with_words(mem.NodeId(v0), words)
		}
		v1 := unsafe { words[base + 1] }
		if v1 != 0 {
			b.bind_child_with_words(mem.NodeId(v1), words)
		}
		v2 := unsafe { words[base + 2] }
		if v2 != 0 {
			b.bind_child_with_words(mem.NodeId(v2), words)
		}
		return
	}
	if walk == 0x19 {
		v0 := unsafe { words[base] }
		if v0 != 0 {
			b.bind_modifier_list(mem.NodeListId(v0))
		}
		v1 := unsafe { words[base + 1] }
		if v1 != 0 {
			b.bind_child_with_words(mem.NodeId(v1), words)
		}
		return
	}
	if walk == 0x119 {
		v0 := unsafe { words[base] }
		if v0 != 0 {
			b.bind_modifier_list(mem.NodeListId(v0))
		}
		v1 := unsafe { words[base + 1] }
		if v1 != 0 {
			b.bind_child_with_words(mem.NodeId(v1), words)
		}
		v2 := unsafe { words[base + 2] }
		if v2 != 0 {
			b.bind_child_with_words(mem.NodeId(v2), words)
		}
		return
	}
	if walk == 0x88a1 {
		v0 := unsafe { words[base] }
		if v0 != 0 {
			b.bind_child_with_words(mem.NodeId(v0), words)
		}
		tok := unsafe { mem.NodeId(words[base + 1]) }
		if tok != 0 {
			tfl := unsafe { words[int(tok) + 1] }
			if _unlikely_((tfl & (ast.nf_this_node_has_error | ast.nf_has_jsdoc)) != 0) {
				b.bind_token_with_flags(tok, tfl)
			}
		}
		v2 := unsafe { words[base + 2] }
		if v2 != 0 {
			b.bind_node_list(mem.NodeListId(v2))
		}
		v3 := unsafe { words[base + 3] }
		if v3 != 0 {
			b.bind_node_list(mem.NodeListId(v3))
		}
		return
	}
	if walk == 0x881 {
		v0 := unsafe { words[base] }
		if v0 != 0 {
			b.bind_child_with_words(mem.NodeId(v0), words)
		}
		v1 := unsafe { words[base + 1] }
		if v1 != 0 {
			b.bind_node_list(mem.NodeListId(v1))
		}
		v2 := unsafe { words[base + 2] }
		if v2 != 0 {
			b.bind_node_list(mem.NodeListId(v2))
		}
		return
	}
	b.bind_each_child_walk_slow(node, walk)
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_node_list(list_id mem.NodeListId) {
	if list_id <= mem.empty_node_list_id || int(list_id) >= b.list_metas_len {
		return
	}
	words := b.words
	meta := unsafe { b.list_metas_ptr[list_id] }
	start := int(meta.start)
	end := start + int(meta.len)
	list_nodes_ptr := b.list_nodes_ptr
	for i := start; i < end; i++ {
		child := unsafe { list_nodes_ptr[i] }
		if child != mem.nil_node_id {
			b.bind_child_with_words(child, words)
		}
	}
}

@[direct_array_access; noinline]
fn (mut b Binder) bind_each_statement_functions_first(statements mem.NodeListId) {
	if statements <= mem.empty_node_list_id || int(statements) >= b.sf.tree.list_metas.len {
		return
	}
	meta := b.sf.tree.list_metas[statements]
	n_len := int(meta.len)
	if n_len == 0 {
		return
	}
	start := int(meta.start)
	if n_len == 1 {
		n := b.sf.tree.list_nodes[start]
		if n != mem.nil_node_id {
			b.bind_child(n)
		}
		return
	}
	end := start + n_len
	mut has_fn := false
	mut non_fn_count := 0
	mut only_non_fn := mem.nil_node_id
	for i in start .. end {
		n := b.sf.tree.list_nodes[i]
		if n != mem.nil_node_id {
			if b.sf.kind(n) == .function_declaration {
				has_fn = true
				b.bind_child(n)
			} else {
				non_fn_count++
				only_non_fn = n
			}
		}
	}
	if non_fn_count == 0 {
		return
	}
	if non_fn_count == 1 {
		b.bind_child(only_non_fn)
		return
	}
	if !has_fn {
		for i in start .. end {
			n := b.sf.tree.list_nodes[i]
			if n != mem.nil_node_id {
				b.bind_child(n)
			}
		}
		return
	}
	for i in start .. end {
		n := b.sf.tree.list_nodes[i]
		if n != mem.nil_node_id && b.sf.kind(n) != .function_declaration {
			b.bind_child(n)
		}
	}
}

// ============================================================================
// Control-Flow Graph Construction for Statements & Expressions
// ============================================================================

fn (mut b Binder) set_continue_target(node_in mem.NodeId, target mem.FlowId) mem.FlowId {
	mut node := node_in
	mut idx := b.active_labels.len - 1
	for idx >= 0 {
		parent := b.sf.tree.parent(node)
		if parent == mem.nil_node_id || b.sf.kind(parent) != .labeled_statement {
			break
		}
		b.active_labels[idx].continue_target = target
		idx--
		node = parent
	}
	return target
}

fn (mut b Binder) bind_condition(node mem.NodeId, true_target mem.FlowId, false_target mem.FlowId) {
	saved_true := b.current_true_target
	saved_false := b.current_false_target
	b.current_true_target = true_target
	b.current_false_target = false_target
	b.bind(node)
	b.current_true_target = saved_true
	b.current_false_target = saved_false

	if node == mem.nil_node_id
		|| (!is_logical_assignment_expression(b.sf, node) && !is_logical_expression(b.sf, node)
			&& !(is_optional_chain(b.sf, node) && is_outermost_optional_chain(b.sf, node))) {
		tflow := b.create_flow_condition(flow_true_condition, b.current_flow, node)
		b.add_antecedent(true_target, tflow)
		fflow := b.create_flow_condition(flow_false_condition, b.current_flow, node)
		b.add_antecedent(false_target, fflow)
	}
}

fn is_logical_assignment_expression(sf &ast.SourceFileData, node mem.NodeId) bool {
	return is_logical_or_coalescing_assignment_expression(sf, skip_parentheses(sf, node))
}

fn (mut b Binder) bind_iterative_statement(node mem.NodeId, break_target mem.FlowId, continue_target mem.FlowId) {
	save_break := b.current_break_target
	save_continue := b.current_continue_target
	b.current_break_target = break_target
	b.current_continue_target = continue_target
	b.bind(node)
	b.current_break_target = save_break
	b.current_continue_target = save_continue
}

fn (mut b Binder) bind_assignment_target_flow(node mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	k := b.sf.kind(node)
	if k == .array_literal_expression {
		elems := fast_elems_of(b.sf, node)
		for e in b.sf.tree.list_slice(elems) {
			if b.sf.kind(e) == .spread_element {
				b.bind_assignment_target_flow(fast_expr_of(b.sf, e))
			} else {
				b.bind_destructuring_target_flow(e)
			}
		}
	} else if k == .object_literal_expression {
		props := fast_props_of(b.sf, node)
		for p in b.sf.tree.list_slice(props) {
			pk := b.sf.kind(p)
			if pk == .property_assignment {
				b.bind_destructuring_target_flow(fast_init_of(b.sf, p))
			} else if pk == .shorthand_property_assignment {
				b.bind_assignment_target_flow(fast_name_of(b.sf, p))
			} else if pk == .spread_assignment {
				b.bind_assignment_target_flow(fast_expr_of(b.sf, p))
			}
		}
	} else if b.is_narrowable_reference(node) {
		b.current_flow = b.create_flow_mutation(flow_assignment, b.current_flow, node)
	}
}

fn (mut b Binder) bind_destructuring_target_flow(node mem.NodeId) {
	if b.sf.kind(node) == .binary_expression
		&& b.sf.kind(fast_op_tok_of(b.sf, node)) == .equals_token {
		b.bind_assignment_target_flow(fast_left_of(b.sf, node))
	} else {
		b.bind_assignment_target_flow(node)
	}
}

@[noinline]
fn (mut b Binder) bind_while_statement(node mem.NodeId) {
	pre_while_label := b.set_continue_target(node, b.create_loop_label())
	pre_body_label := b.create_branch_label()
	post_while_label := b.create_branch_label()
	b.add_antecedent(pre_while_label, b.current_flow)
	b.current_flow = pre_while_label
	b.bind_condition(fast_expr_of(b.sf, node), pre_body_label, post_while_label)
	b.current_flow = b.finish_flow_label(pre_body_label)
	b.bind_iterative_statement(fast_stmt_of(b.sf, node),
		post_while_label, pre_while_label)
	b.add_antecedent(pre_while_label, b.current_flow)
	b.current_flow = b.finish_flow_label(post_while_label)
}

@[noinline]
fn (mut b Binder) bind_do_statement(node mem.NodeId) {
	pre_do_label := b.create_loop_label()
	pre_cond_label := b.set_continue_target(node, b.create_branch_label())
	post_do_label := b.create_branch_label()
	b.add_antecedent(pre_do_label, b.current_flow)
	b.current_flow = pre_do_label
	b.bind_iterative_statement(fast_stmt_of(b.sf, node),
		post_do_label, pre_cond_label)
	b.add_antecedent(pre_cond_label, b.current_flow)
	b.current_flow = b.finish_flow_label(pre_cond_label)
	b.bind_condition(fast_expr_of(b.sf, node), pre_do_label, post_do_label)
	b.current_flow = b.finish_flow_label(post_do_label)
}

@[noinline]
fn (mut b Binder) bind_for_statement(node mem.NodeId) {
	init := fast_init_of(b.sf, node)
	cond := fast_cond_of(b.sf, node)
	incr := fast_incr_of(b.sf, node)
	stmt := fast_stmt_of(b.sf, node)

	b.bind(init)
	if b.current_flow == b.bound.unreachable_flow {
		b.bind(cond)
		b.bind(stmt)
		b.bind(incr)
		return
	}
	pre_loop_label := b.set_continue_target(node, b.create_loop_label())
	pre_body_label := b.create_branch_label()
	pre_incr_label := b.create_branch_label()
	post_loop_label := b.create_branch_label()
	b.add_antecedent(pre_loop_label, b.current_flow)
	b.current_flow = pre_loop_label
	b.bind_condition(cond, pre_body_label, post_loop_label)
	b.current_flow = b.finish_flow_label(pre_body_label)
	b.bind_iterative_statement(stmt, post_loop_label, pre_incr_label)
	b.add_antecedent(pre_incr_label, b.current_flow)
	b.current_flow = b.finish_flow_label(pre_incr_label)
	b.bind(incr)
	b.add_antecedent(pre_loop_label, b.current_flow)
	b.current_flow = b.finish_flow_label(post_loop_label)
}

@[noinline]
fn (mut b Binder) bind_for_in_or_for_of_statement(node mem.NodeId) {
	expr := fast_expr_of(b.sf, node)
	init := fast_init_of(b.sf, node)
	stmt := fast_stmt_of(b.sf, node)
	b.bind(expr)
	if b.current_flow == b.bound.unreachable_flow {
		b.bind(init)
		b.bind(stmt)
		return
	}
	pre_loop_label := b.set_continue_target(node, b.create_loop_label())
	post_loop_label := b.create_branch_label()
	b.add_antecedent(pre_loop_label, b.current_flow)
	b.current_flow = pre_loop_label
	if b.sf.kind(node) == .for_of_statement {
		b.bind(fast_await_mod_of(b.sf, node))
	}
	b.add_antecedent(post_loop_label, b.current_flow)
	b.bind(init)
	if init != mem.nil_node_id && b.sf.kind(init) != .variable_declaration_list {
		b.bind_assignment_target_flow(init)
	}
	b.bind_iterative_statement(stmt, post_loop_label, pre_loop_label)
	b.add_antecedent(pre_loop_label, b.current_flow)
	b.current_flow = b.finish_flow_label(post_loop_label)
}

@[noinline]
fn (mut b Binder) bind_if_statement(node mem.NodeId) {
	then_label := b.create_branch_label()
	else_label := b.create_branch_label()
	post_if_label := b.create_branch_label()
	b.bind_condition(fast_expr_of(b.sf, node), then_label, else_label)
	b.current_flow = b.finish_flow_label(then_label)
	b.bind(fast_then_of(b.sf, node))
	b.add_antecedent(post_if_label, b.current_flow)
	b.current_flow = b.finish_flow_label(else_label)
	b.bind(fast_else_of(b.sf, node))
	b.add_antecedent(post_if_label, b.current_flow)
	b.current_flow = b.finish_flow_label(post_if_label)
}

@[noinline]
fn (mut b Binder) bind_return_statement(node mem.NodeId) {
	b.bind(fast_expr_of(b.sf, node))
	if b.current_return_target != mem.nil_flow_id {
		b.add_antecedent(b.current_return_target, b.current_flow)
	}
	b.current_flow = b.bound.unreachable_flow
	b.has_explicit_return = true
	b.has_flow_effects = true
}

@[noinline]
fn (mut b Binder) bind_throw_statement(node mem.NodeId) {
	b.bind(fast_expr_of(b.sf, node))
	b.current_flow = b.bound.unreachable_flow
	b.has_flow_effects = true
}

@[noinline]
fn (mut b Binder) bind_break_statement(node mem.NodeId) {
	b.bind_break_or_continue_statement(fast_label_of(b.sf, node),
		b.current_break_target, true)
}

@[noinline]
fn (mut b Binder) bind_continue_statement(node mem.NodeId) {
	b.bind_break_or_continue_statement(fast_label_of(b.sf, node),
		b.current_continue_target, false)
}

fn (mut b Binder) bind_break_or_continue_statement(label mem.NodeId, current_target mem.FlowId, is_break bool) {
	b.bind(label)
	if label != mem.nil_node_id {
		atom := fast_ident_atom(b.sf, label)
		for i := b.active_labels.len - 1; i >= b.label_base; i-- {
			if b.active_labels[i].name == atom {
				b.active_labels[i].referenced = true
				target := if is_break {
					b.active_labels[i].break_target
				} else {
					b.active_labels[i].continue_target
				}
				b.bind_break_or_continue_flow(target)
				break
			}
		}
	} else {
		b.bind_break_or_continue_flow(current_target)
	}
}

fn (mut b Binder) bind_break_or_continue_flow(flow_label mem.FlowId) {
	if flow_label != mem.nil_flow_id {
		b.add_antecedent(flow_label, b.current_flow)
		b.current_flow = b.bound.unreachable_flow
		b.has_flow_effects = true
	}
}

@[noinline]
fn (mut b Binder) bind_try_statement(node mem.NodeId) {
	try_block := fast_try_block_of(b.sf, node)
	catch_clause := fast_catch_of(b.sf, node)
	finally_block := fast_finally_of(b.sf, node)

	save_return_target := b.current_return_target
	save_exception_target := b.current_exception_target
	normal_exit_label := b.create_branch_label()
	return_label := b.create_branch_label()
	mut exception_label := b.create_branch_label()
	if finally_block != mem.nil_node_id {
		b.current_return_target = return_label
	}
	b.add_antecedent(exception_label, b.current_flow)
	b.current_exception_target = exception_label
	b.bind(try_block)
	b.add_antecedent(normal_exit_label, b.current_flow)

	if catch_clause != mem.nil_node_id {
		b.current_flow = b.finish_flow_label(exception_label)
		exception_label = b.create_branch_label()
		b.add_antecedent(exception_label, b.current_flow)
		b.current_exception_target = exception_label
		b.bind(catch_clause)
		b.add_antecedent(normal_exit_label, b.current_flow)
	}

	b.current_return_target = save_return_target
	b.current_exception_target = save_exception_target

	if finally_block != mem.nil_node_id {
		finally_label := b.create_branch_label()
		normal_len := b.bound.flows.antecedent_len(normal_exit_label)
		exc_len := b.bound.flows.antecedent_len(exception_label)
		ret_len := b.bound.flows.antecedent_len(return_label)
		b.bound.flows.combine_antecedents_into(finally_label, normal_exit_label, exception_label,
			return_label)
		b.current_flow = finally_label
		b.bind(finally_block)

		if (b.bound.flows.get(b.current_flow).flags & flow_unreachable) != 0 {
			b.current_flow = b.bound.unreachable_flow
		} else {
			if b.current_return_target != mem.nil_flow_id && ret_len > 0 {
				rl := b.create_reduce_label_from(finally_label, return_label, b.current_flow)
				b.add_antecedent(b.current_return_target, rl)
			}
			if b.current_exception_target != mem.nil_flow_id && exc_len > 0 {
				rl := b.create_reduce_label_from(finally_label, exception_label, b.current_flow)
				b.add_antecedent(b.current_exception_target, rl)
			}
			if normal_len > 0 {
				b.current_flow = b.create_reduce_label_from(finally_label, normal_exit_label,
					b.current_flow)
			} else {
				b.current_flow = b.bound.unreachable_flow
			}
		}
	} else {
		b.current_flow = b.finish_flow_label(normal_exit_label)
	}
}

@[noinline]
fn (mut b Binder) bind_switch_statement(node mem.NodeId) {
	post_switch_label := b.create_branch_label()
	b.bind(fast_expr_of(b.sf, node))
	save_break := b.current_break_target
	save_pre_switch := b.pre_switch_case_flow
	b.current_break_target = post_switch_label
	b.pre_switch_case_flow = b.current_flow
	case_block := fast_case_block_of(b.sf, node)
	b.bind(case_block)
	b.add_antecedent(post_switch_label, b.current_flow)

	clauses := b.sf.tree.list_slice(fast_clauses_of(b.sf, case_block))
	mut has_default := false
	for c in clauses {
		if b.sf.kind(c) == .default_clause {
			has_default = true
			break
		}
	}
	if !has_default {
		sc := b.create_flow_switch_clause(b.pre_switch_case_flow, node, 0, 0)
		b.add_antecedent(post_switch_label, sc)
	}
	b.current_break_target = save_break
	b.pre_switch_case_flow = save_pre_switch
	b.current_flow = b.finish_flow_label(post_switch_label)
}

@[noinline]
fn (mut b Binder) bind_case_block(node mem.NodeId) {
	switch_stmt := b.sf.tree.parent(node)
	clauses := b.sf.tree.list_slice(fast_clauses_of(b.sf, node))
	sw_expr := fast_expr_of(b.sf, switch_stmt)
	is_narrowing_switch := b.sf.kind(sw_expr) == .true_keyword
		|| b.is_narrowing_expression(sw_expr)
	mut fallthrough_flow := b.bound.unreachable_flow
	mut i := 0
	for i < clauses.len {
		clause_start := i
		for b.sf.tree.list_len(fast_stmts_of(b.sf, clauses[i])) == 0 && i + 1 < clauses.len {
			if fallthrough_flow == b.bound.unreachable_flow {
				b.current_flow = b.pre_switch_case_flow
			}
			b.bind(clauses[i])
			i++
		}
		pre_case_label := b.create_branch_label()
		mut pre_case_flow := b.pre_switch_case_flow
		if is_narrowing_switch {
			pre_case_flow = b.create_flow_switch_clause(b.pre_switch_case_flow, switch_stmt,
				clause_start, i + 1)
		}
		b.add_antecedent(pre_case_label, pre_case_flow)
		b.add_antecedent(pre_case_label, fallthrough_flow)
		b.current_flow = b.finish_flow_label(pre_case_label)
		clause := clauses[i]
		b.bind(clause)
		fallthrough_flow = b.current_flow
		if (b.bound.flows.get(b.current_flow).flags & flow_unreachable) == 0
			&& i != clauses.len - 1 {
			b.bound.set_fallthrough_flow(clause, b.current_flow)
		}
		i++
	}
}

@[noinline]
fn (mut b Binder) bind_case_or_default_clause(node mem.NodeId) {
	expr := fast_expr_of(b.sf, node)
	if expr != mem.nil_node_id {
		save_flow := b.current_flow
		b.current_flow = b.pre_switch_case_flow
		b.bind(expr)
		b.current_flow = save_flow
	}
	b.bind_node_list(fast_stmts_of(b.sf, node))
}

@[noinline]
fn (mut b Binder) bind_expression_statement(node mem.NodeId) {
	expr := fast_expr_of(b.sf, node)
	b.bind(expr)
	b.maybe_bind_expression_flow_if_call(expr)
}

fn (mut b Binder) maybe_bind_expression_flow_if_call(node mem.NodeId) {
	if node != mem.nil_node_id && b.sf.kind(node) == .call_expression {
		expr := fast_expr_of(b.sf, node)
		if b.sf.kind(expr) != .super_keyword && is_dotted_name(b.sf, expr) {
			b.current_flow = b.create_flow_call(b.current_flow, node)
		}
	}
}

@[noinline]
fn (mut b Binder) bind_labeled_statement(node mem.NodeId) {
	label := fast_label_of(b.sf, node)
	post_label := b.create_branch_label()
	b.active_labels << ActiveLabel{
		name:            fast_ident_atom(b.sf, label)
		break_target:    post_label
		continue_target: mem.nil_flow_id
		referenced:      false
	}
	b.bind(label)
	b.bind(fast_stmt_of(b.sf, node))
	popped := b.active_labels.pop()
	if !popped.referenced {
		b.add_node_flags(label, ast.nf_unreachable)
	}
	b.add_antecedent(post_label, b.current_flow)
	b.current_flow = b.finish_flow_label(post_label)
}

@[noinline]
fn (mut b Binder) bind_prefix_unary_expression_flow(node mem.NodeId) {
	op := fast_op_kind(b.sf, node)
	if op == .exclamation_token {
		save_true := b.current_true_target
		b.current_true_target = b.current_false_target
		b.current_false_target = save_true
		b.bind_each_child(node)
		b.current_false_target = b.current_true_target
		b.current_true_target = save_true
	} else {
		b.bind_each_child(node)
		if op == .plus_plus_token || op == .minus_minus_token {
			b.bind_assignment_target_flow(fast_operand_of(b.sf, node))
		}
	}
}

@[noinline]
fn (mut b Binder) bind_postfix_unary_expression_flow(node mem.NodeId) {
	op := fast_op_kind(b.sf, node)
	b.bind_each_child(node)
	if op == .plus_plus_token || op == .minus_minus_token {
		b.bind_assignment_target_flow(fast_operand_of(b.sf, node))
	}
}

@[noinline]
fn (mut b Binder) bind_destructuring_assignment_flow(node mem.NodeId) {
	left := fast_left_of(b.sf, node)
	op_tok := fast_op_tok_of(b.sf, node)
	right := fast_right_of(b.sf, node)
	type_node := fast_type_of(b.sf, node)

	if b.in_assignment_pattern {
		b.in_assignment_pattern = false
		b.bind(op_tok)
		b.bind(right)
		b.in_assignment_pattern = true
		b.bind(left)
		b.bind(type_node)
	} else {
		b.in_assignment_pattern = true
		b.bind(left)
		b.bind(type_node)
		b.in_assignment_pattern = false
		b.bind(op_tok)
		b.bind(right)
	}
	b.bind_assignment_target_flow(left)
}

@[noinline]
fn (mut b Binder) bind_binary_expression_flow(node mem.NodeId) {
	op_tok := fast_op_tok_of(b.sf, node)
	op := b.sf.kind(op_tok)
	if is_logical_or_coalescing_binary_operator(op)
		|| ast.is_logical_or_coalescing_assignment_operator_kind(op) {
		if b.is_top_level_logical_expression(node) {
			post_label := b.create_branch_label()
			save_flow := b.current_flow
			save_effects := b.has_flow_effects
			b.has_flow_effects = false
			b.bind_logical_like_expression(node, post_label, post_label)
			if b.has_flow_effects {
				b.current_flow = b.finish_flow_label(post_label)
			} else {
				b.current_flow = save_flow
			}
			b.has_flow_effects = b.has_flow_effects || save_effects
		} else {
			b.bind_logical_like_expression(node, b.current_true_target, b.current_false_target)
		}
	} else {
		left := fast_left_of(b.sf, node)
		right := fast_right_of(b.sf, node)
		type_node := fast_type_of(b.sf, node)
		b.bind(left)
		b.bind(type_node)
		if op == .comma_token {
			b.maybe_bind_expression_flow_if_call(left)
		}
		b.bind(op_tok)
		b.bind(right)
		if op == .comma_token {
			b.maybe_bind_expression_flow_if_call(right)
		}
		if ast.is_assignment_operator_kind(op) && !is_assignment_target(b.sf, node) {
			b.bind_assignment_target_flow(left)
			if op == .equals_token && b.sf.kind(left) == .element_access_expression
				&& b.is_narrowable_operand(fast_expr_of(b.sf, left)) {
				b.current_flow = b.create_flow_mutation(flow_array_mutation, b.current_flow, node)
			}
		}
	}
}

fn (mut b Binder) bind_logical_like_expression(node mem.NodeId, true_target mem.FlowId, false_target mem.FlowId) {
	left := fast_left_of(b.sf, node)
	op_tok := fast_op_tok_of(b.sf, node)
	right := fast_right_of(b.sf, node)
	op := b.sf.kind(op_tok)
	pre_right_label := b.create_branch_label()

	is_nullish := op == .question_question_token || op == .question_question_equals_token
	mut save_nullish_target := b.current_nullish_target
	mut save_falsy_target := b.current_falsy_target
	mut falsy_target := mem.nil_flow_id
	if is_nullish {
		parent := walk_up_parenthesized_expressions(b.sf, b.sf.tree.parent(node))
		falsy_target = if parent != mem.nil_node_id && is_optional_chain_root(b.sf, parent)
			&& skip_parentheses(b.sf, fast_expr_of(b.sf, parent)) == node {
			true_target
		} else if false_target == b.current_nullish_target {
			b.current_falsy_target
		} else {
			false_target
		}
		b.current_nullish_target = pre_right_label
		b.current_falsy_target = falsy_target
	}

	if op == .ampersand_ampersand_token || op == .ampersand_ampersand_equals_token {
		b.bind_condition(left, pre_right_label, false_target)
	} else {
		b.bind_condition(left, true_target, pre_right_label)
	}

	pre_right_flow := b.finish_flow_label(pre_right_label)
	if is_nullish {
		b.current_nullish_target = save_nullish_target
		b.current_falsy_target = save_falsy_target
		if is_logical_assignment_expression(b.sf, left) || is_logical_expression(b.sf, left) {
			b.add_antecedent(falsy_target, pre_right_flow)
		} else if falsy_target != true_target {
			fc := b.create_flow_condition(flow_false_condition | flow_non_nullish, b.current_flow,
				left)
			b.add_antecedent(falsy_target, fc)
		}
	}

	b.current_flow = pre_right_flow
	b.bind(op_tok)
	if ast.is_logical_or_coalescing_assignment_operator_kind(op) {
		saved_true := b.current_true_target
		saved_false := b.current_false_target
		b.current_true_target = true_target
		b.current_false_target = false_target
		b.bind(right)
		b.current_true_target = saved_true
		b.current_false_target = saved_false
		b.bind_assignment_target_flow(left)
		tf := b.create_flow_condition(flow_true_condition, b.current_flow, node)
		b.add_antecedent(true_target, tf)
		ff := b.create_flow_condition(flow_false_condition, b.current_flow, node)
		b.add_antecedent(false_target, ff)
	} else {
		b.bind_condition(right, true_target, false_target)
	}
}

@[noinline]
fn (mut b Binder) bind_delete_expression_flow(node mem.NodeId) {
	b.bind_each_child(node)
	expr := fast_expr_of(b.sf, node)
	if expr != mem.nil_node_id && b.sf.kind(expr) == .property_access_expression {
		b.bind_assignment_target_flow(expr)
	}
}

@[noinline]
fn (mut b Binder) bind_conditional_expression_flow(node mem.NodeId) {
	true_label := b.create_branch_label()
	false_label := b.create_branch_label()
	post_label := b.create_branch_label()
	save_flow := b.current_flow
	save_effects := b.has_flow_effects
	b.has_flow_effects = false

	b.bind_condition(fast_cond_of(b.sf, node), true_label,
		false_label)
	b.current_flow = b.finish_flow_label(true_label)
	b.bind(fast_q_token_of(b.sf, node))
	b.bind(fast_when_true_of(b.sf, node))
	b.add_antecedent(post_label, b.current_flow)
	b.current_flow = b.finish_flow_label(false_label)
	b.bind(fast_colon_of(b.sf, node))
	b.bind(fast_when_false_of(b.sf, node))
	b.add_antecedent(post_label, b.current_flow)
	if b.has_flow_effects {
		b.current_flow = b.finish_flow_label(post_label)
	} else {
		b.current_flow = save_flow
	}
	b.has_flow_effects = b.has_flow_effects || save_effects
}

@[inline]
fn (mut b Binder) bind_decl_name_no_flow(name mem.NodeId) {
	if name == mem.nil_node_id {
		return
	}
	if b.sf.kind(name) == .identifier {
		prev := b.suppress_ident_flow
		b.suppress_ident_flow = true
		b.bind_child(name)
		b.suppress_ident_flow = prev
		return
	}
	b.bind(name)
}

@[noinline]
fn (mut b Binder) bind_variable_declaration_flow(node mem.NodeId) {
	name := fast_name_of(b.sf, node)
	b.bind_decl_name_no_flow(name)
	excl := b.sf.tree.get_node_field_row(node, &ast.slot_exclamation_token)
	if excl != mem.nil_node_id {
		b.bind_child(excl)
	}
	ty := fast_type_of(b.sf, node)
	if ty != mem.nil_node_id {
		b.bind_child(ty)
	}
	init := fast_init_of(b.sf, node)
	if init != mem.nil_node_id {
		b.bind_child(init)
	}
	parent := b.sf.tree.parent(node)
	gp := if parent != mem.nil_node_id { b.sf.tree.parent(parent) } else { mem.nil_node_id }
	gpk := b.sf.kind(gp)
	if init != mem.nil_node_id || gpk == .for_in_statement || gpk == .for_of_statement {
		b.bind_initialized_variable_flow(node)
	}
}

fn (mut b Binder) bind_initialized_variable_flow(node mem.NodeId) {
	name := fast_name_of(b.sf, node)
	if name != mem.nil_node_id && is_binding_pattern(b.sf, name) {
		for child in b.sf.tree.list_slice(fast_elems_of(b.sf, name)) {
			b.bind_initialized_variable_flow(child)
		}
	} else {
		b.current_flow = b.create_flow_mutation(flow_assignment, b.current_flow, node)
	}
}

fn (mut b Binder) bind_access_expression_flow(node mem.NodeId) {
	if is_optional_chain(b.sf, node) {
		b.bind_optional_chain_flow(node)
	} else {
		b.bind_each_child(node)
	}
}

@[noinline]
fn (mut b Binder) bind_optional_chain_flow(node mem.NodeId) {
	if b.is_top_level_logical_expression(node) {
		post_label := b.create_branch_label()
		save_flow := b.current_flow
		save_effects := b.has_flow_effects
		b.bind_optional_chain(node, post_label, post_label)
		if b.has_flow_effects {
			b.current_flow = b.finish_flow_label(post_label)
		} else {
			b.current_flow = save_flow
		}
		b.has_flow_effects = b.has_flow_effects || save_effects
	} else {
		b.bind_optional_chain(node, b.current_true_target, b.current_false_target)
	}
}

fn (mut b Binder) bind_optional_chain(node mem.NodeId, true_target mem.FlowId, false_target mem.FlowId) {
	mut pre_chain_label := mem.nil_flow_id
	if is_optional_chain_root(b.sf, node) {
		pre_chain_label = b.create_branch_label()
	}
	eff_true := if pre_chain_label != mem.nil_flow_id { pre_chain_label } else { true_target }
	b.bind_optional_expression(fast_expr_of(b.sf, node), eff_true, false_target)
	if pre_chain_label != mem.nil_flow_id {
		b.current_flow = b.finish_flow_label(pre_chain_label)
	}
	saved_true := b.current_true_target
	saved_false := b.current_false_target
	b.current_true_target = true_target
	b.current_false_target = false_target
	b.bind_optional_chain_rest(node)
	b.current_true_target = saved_true
	b.current_false_target = saved_false
	if is_outermost_optional_chain(b.sf, node) {
		tf := b.create_flow_condition(flow_true_condition, b.current_flow, node)
		b.add_antecedent(true_target, tf)
		ff := b.create_flow_condition(flow_false_condition, b.current_flow, node)
		b.add_antecedent(false_target, ff)
	}
}

fn (mut b Binder) bind_optional_expression(node mem.NodeId, true_target mem.FlowId, false_target mem.FlowId) {
	saved_true := b.current_true_target
	saved_false := b.current_false_target
	b.current_true_target = true_target
	b.current_false_target = false_target
	b.bind(node)
	b.current_true_target = saved_true
	b.current_false_target = saved_false
	if !is_optional_chain(b.sf, node) || is_outermost_optional_chain(b.sf, node) {
		tf := b.create_flow_condition(flow_true_condition, b.current_flow, node)
		b.add_antecedent(true_target, tf)
		ff := b.create_flow_condition(flow_false_condition, b.current_flow, node)
		b.add_antecedent(false_target, ff)
	}
}

fn (mut b Binder) bind_optional_chain_rest(node mem.NodeId) {
	b.bind(fast_q_dot_of(b.sf, node))
	match b.sf.kind(node) {
		.property_access_expression {
			b.bind(fast_name_of(b.sf, node))
		}
		.element_access_expression {
			b.bind(fast_arg_expr_of(b.sf, node))
		}
		.call_expression {
			b.bind_node_list(fast_type_args_of(b.sf, node))
			b.bind_node_list(fast_args_of(b.sf, node))
		}
		else {}
	}
}

@[noinline]
fn (mut b Binder) bind_call_expression_flow(node mem.NodeId) {
	call_expr := fast_expr_of(b.sf, node)
	if is_optional_chain(b.sf, node) {
		b.bind_optional_chain_flow(node)
	} else {
		expr := skip_parentheses(b.sf, call_expr)
		ek := b.sf.kind(expr)
		if ek == .function_expression || ek == .arrow_function {
			b.bind_node_list(fast_type_args_of(b.sf, node))
			b.bind_node_list(fast_args_of(b.sf, node))
			b.bind(call_expr)
		} else {
			b.bind_each_child(node)
			if b.sf.kind(call_expr) == .super_keyword {
				b.current_flow = b.create_flow_call(b.current_flow, node)
			}
		}
	}
	if b.sf.kind(call_expr) == .property_access_expression {
		name := fast_name_of(b.sf, call_expr)
		if is_push_or_unshift_identifier_atom(b.sf, name, b.cached.push_kw, b.cached.unshift_kw)
			&& b.is_narrowable_operand(fast_expr_of(b.sf, call_expr)) {
			b.current_flow = b.create_flow_mutation(flow_array_mutation, b.current_flow, node)
		}
	}
}

fn (mut b Binder) bind_non_null_expression_flow(node mem.NodeId) {
	if is_optional_chain(b.sf, node) {
		b.bind_optional_chain_flow(node)
	} else {
		b.bind_each_child(node)
	}
}

@[noinline]
fn (mut b Binder) bind_binding_element_flow(node mem.NodeId) {
	b.bind(fast_dot_dot_dot_of(b.sf, node))
	b.bind(fast_prop_name_of(b.sf, node))
	b.bind_initializer(fast_init_of(b.sf, node))
	b.bind(fast_name_of(b.sf, node))
}

@[noinline]
fn (mut b Binder) bind_parameter_flow(node mem.NodeId) {
	b.bind_node_list(fast_mods_of(b.sf, node))
	b.bind(fast_dot_dot_dot_of(b.sf, node))
	b.bind(fast_q_token_of(b.sf, node))
	b.bind(fast_type_of(b.sf, node))
	b.bind_initializer(fast_init_of(b.sf, node))
	b.bind_decl_name_no_flow(fast_name_of(b.sf, node))
}

fn (mut b Binder) bind_initializer(node mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	entry_flow := b.current_flow
	b.bind(node)
	if entry_flow == b.bound.unreachable_flow || entry_flow == b.current_flow {
		return
	}
	exit_flow := b.create_branch_label()
	b.add_antecedent(exit_flow, entry_flow)
	b.add_antecedent(exit_flow, b.current_flow)
	b.current_flow = b.finish_flow_label(exit_flow)
}

// ============================================================================
// Narrowing Predicates
// ============================================================================

fn (b &Binder) is_narrowing_expression(expr mem.NodeId) bool {
	if expr == mem.nil_node_id {
		return false
	}
	match b.sf.kind(expr) {
		.identifier, .this_keyword {
			return true
		}
		.property_access_expression, .element_access_expression {
			return b.contains_narrowable_reference(expr)
		}
		.call_expression {
			return b.has_narrowable_argument(expr)
		}
		.parenthesized_expression, .non_null_expression, .type_of_expression {
			return b.is_narrowing_expression(fast_expr_of(b.sf, expr))
		}
		.binary_expression {
			return b.is_narrowing_binary_expression(expr)
		}
		.prefix_unary_expression {
			op := fast_op_kind(b.sf, expr)
			return op == .exclamation_token
				&& b.is_narrowing_expression(fast_operand_of(b.sf, expr))
		}
		else {
			return false
		}
	}
}

fn (b &Binder) contains_narrowable_reference(expr mem.NodeId) bool {
	if b.is_narrowable_reference(expr) {
		return true
	}
	if (b.sf.tree.flags(expr) & ast.nf_optional_chain) != 0 {
		match b.sf.kind(expr) {
			.property_access_expression, .element_access_expression, .call_expression,
			.non_null_expression {
				return b.contains_narrowable_reference(fast_expr_of(b.sf, expr))
			}
			else {}
		}
	}
	return false
}

fn (b &Binder) is_narrowable_reference(node mem.NodeId) bool {
	if node == mem.nil_node_id {
		return false
	}
	match b.sf.kind(node) {
		.identifier, .this_keyword, .super_keyword, .meta_property {
			return true
		}
		.property_access_expression, .parenthesized_expression, .non_null_expression {
			return b.is_narrowable_reference(fast_expr_of(b.sf, node))
		}
		.element_access_expression {
			arg := fast_arg_expr_of(b.sf, node)
			return is_string_or_numeric_literal_like(b.sf, arg)
				|| (is_entity_name_expression(b.sf, arg)
					&& b.is_narrowable_reference(fast_expr_of(b.sf, node)))
		}
		.binary_expression {
			op := b.sf.kind(fast_op_tok_of(b.sf, node))
			left := fast_left_of(b.sf, node)
			right := fast_right_of(b.sf, node)
			return (op == .comma_token && b.is_narrowable_reference(right))
				|| (ast.is_assignment_operator_kind(op) && is_left_hand_side_expression(b.sf, left))
		}
		else {
			return false
		}
	}
}

fn (b &Binder) has_narrowable_argument(expr mem.NodeId) bool {
	args := b.sf.tree.list_slice(fast_args_of(b.sf, expr))
	for a in args {
		if b.contains_narrowable_reference(a) {
			return true
		}
	}
	callee := fast_expr_of(b.sf, expr)
	if b.sf.kind(callee) == .property_access_expression {
		if b.contains_narrowable_reference(fast_expr_of(b.sf, callee)) {
			return true
		}
	}
	return false
}

fn (b &Binder) is_narrowing_binary_expression(expr mem.NodeId) bool {
	op := b.sf.kind(fast_op_tok_of(b.sf, expr))
	left := fast_left_of(b.sf, expr)
	right := fast_right_of(b.sf, expr)
	match op {
		.equals_token, .bar_bar_equals_token, .ampersand_ampersand_equals_token,
		.question_question_equals_token {
			return b.contains_narrowable_reference(left)
		}
		.equals_equals_token, .exclamation_equals_token, .equals_equals_equals_token,
		.exclamation_equals_equals_token {
			sl := skip_parentheses(b.sf, left)
			sr := skip_parentheses(b.sf, right)
			lk := b.sf.kind(sl)
			rk := b.sf.kind(sr)
			is_l_bool := lk == .true_keyword || lk == .false_keyword
			is_r_bool := rk == .true_keyword || rk == .false_keyword
			return b.is_narrowable_operand(sl) || b.is_narrowable_operand(sr)
				|| b.is_narrowing_type_of_operands(sr, sl)
				|| b.is_narrowing_type_of_operands(sl, sr)
				|| (is_r_bool && b.is_narrowing_expression(sl))
				|| (is_l_bool && b.is_narrowing_expression(sr))
		}
		.instance_of_keyword {
			return b.is_narrowable_operand(left)
		}
		.in_keyword, .comma_token {
			return b.is_narrowing_expression(right)
		}
		else {
			return false
		}
	}
}

fn (b &Binder) is_narrowable_operand(expr mem.NodeId) bool {
	k := b.sf.kind(expr)
	if k == .parenthesized_expression {
		return b.is_narrowable_operand(fast_expr_of(b.sf, expr))
	}
	if k == .binary_expression {
		op := b.sf.kind(fast_op_tok_of(b.sf, expr))
		if op == .equals_token {
			return b.is_narrowable_operand(fast_left_of(b.sf, expr))
		}
		if op == .comma_token {
			return b.is_narrowable_operand(fast_right_of(b.sf, expr))
		}
	}
	return b.contains_narrowable_reference(expr)
}

fn (b &Binder) is_narrowing_type_of_operands(expr1 mem.NodeId, expr2 mem.NodeId) bool {
	return b.sf.kind(expr1) == .type_of_expression
		&& b.is_narrowable_operand(fast_expr_of(b.sf, expr1))
		&& is_string_literal_like(b.sf, expr2)
}

fn (b &Binder) is_statement_condition(node mem.NodeId) bool {
	parent := b.sf.tree.parent(node)
	if parent == mem.nil_node_id {
		return false
	}
	match b.sf.kind(parent) {
		.if_statement, .while_statement, .do_statement {
			return fast_expr_of(b.sf, parent) == node
		}
		.for_statement, .conditional_expression {
			return fast_cond_of(b.sf, parent) == node
		}
		else {
			return false
		}
	}
}

fn (b &Binder) is_top_level_logical_expression(node_in mem.NodeId) bool {
	mut node := node_in
	for {
		parent := b.sf.tree.parent(node)
		if parent == mem.nil_node_id {
			break
		}
		pk := b.sf.kind(parent)
		if pk == .parenthesized_expression
			|| (pk == .prefix_unary_expression
				&& fast_op_kind(b.sf, parent) == .exclamation_token) {
			node = parent
			continue
		}
		break
	}
	parent := b.sf.tree.parent(node)
	return !b.is_statement_condition(node) && !is_logical_expression(b.sf, parent)
		&& !(is_optional_chain(b.sf, parent) && fast_expr_of(b.sf, parent) == node)
}

// ============================================================================
// Diagnostic Helpers
// ============================================================================

@[noinline]
fn (mut b Binder) error_on_node(node mem.NodeId, code u32, args ...string) {
	b.add_diagnostic(b.create_diagnostic_for_node(node, code, ...args))
}

@[noinline]
fn (mut b Binder) error_on_first_token(node mem.NodeId, code u32, args ...string) {
	span := get_range_of_token_at_position(b.sf, int(b.sf.pos(node)))
	len := if span.end > span.pos { span.end - span.pos } else { i32(0) }
	b.add_diagnostic(diag.new_diagnostic_by_code(b.sf.file_id, b.sf.file_name, span.pos, len,
		code, ...args))
}

@[noinline]
fn (b &Binder) create_diagnostic_for_node(node mem.NodeId, code u32, args ...string) diag.Diagnostic {
	span := get_error_range_for_node(b.sf, node)
	len := if span.end > span.pos { span.end - span.pos } else { i32(0) }
	return diag.new_diagnostic_by_code(b.sf.file_id, b.sf.file_name, span.pos, len, code, ...args)
}

@[noinline]
fn (mut b Binder) add_diagnostic(d diag.Diagnostic) {
	b.bound.bind_diagnostics << d
}

fn get_optional_symbol_flag_for_node(sf &ast.SourceFileData, node mem.NodeId) SymbolFlags {
	pt := fast_postfix_of(sf, node)
	if pt != mem.nil_node_id && sf.kind(pt) == .question_token {
		return sym_optional
	}
	qt := fast_q_token_of(sf, node)
	if qt != mem.nil_node_id && sf.kind(qt) == .question_token {
		return sym_optional
	}
	return sym_none
}
