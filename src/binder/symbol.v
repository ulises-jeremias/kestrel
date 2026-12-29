module binder

import math.bits
import mem

// ============================================================================
// SymbolFlags (exact 1:1 TypeScript 7 bitset)
// ============================================================================

pub type SymbolFlags = u32

pub const sym_none = SymbolFlags(0)
pub const sym_function_scoped_variable = SymbolFlags(1) << 0 // Variable (var) or parameter
pub const sym_block_scoped_variable = SymbolFlags(1) << 1 // Block-scoped variable (let, const, using, await using)
pub const sym_property = SymbolFlags(1) << 2 // Property or enum member
pub const sym_enum_member = SymbolFlags(1) << 3 // Enum member
pub const sym_function = SymbolFlags(1) << 4 // Function
pub const sym_class = SymbolFlags(1) << 5 // Class
pub const sym_interface = SymbolFlags(1) << 6 // Interface
pub const sym_const_enum = SymbolFlags(1) << 7 // Const enum
pub const sym_regular_enum = SymbolFlags(1) << 8 // Regular enum
pub const sym_value_module = SymbolFlags(1) << 9 // Instantiated module
pub const sym_namespace_module = SymbolFlags(1) << 10 // Uninstantiated module
pub const sym_type_literal = SymbolFlags(1) << 11 // Type Literal or mapped type
pub const sym_object_literal = SymbolFlags(1) << 12 // Object Literal
pub const sym_method = SymbolFlags(1) << 13 // Method
pub const sym_constructor = SymbolFlags(1) << 14 // Constructor
pub const sym_get_accessor = SymbolFlags(1) << 15 // Get accessor
pub const sym_set_accessor = SymbolFlags(1) << 16 // Set accessor
pub const sym_signature = SymbolFlags(1) << 17 // Call, construct, or index signature
pub const sym_type_parameter = SymbolFlags(1) << 18 // Type parameter
pub const sym_type_alias = SymbolFlags(1) << 19 // Type alias
pub const sym_export_value = SymbolFlags(1) << 20 // Exported value marker
pub const sym_alias = SymbolFlags(1) << 21 // Alias for another symbol
pub const sym_prototype = SymbolFlags(1) << 22 // Prototype property
pub const sym_export_star = SymbolFlags(1) << 23 // Export * declaration
pub const sym_optional = SymbolFlags(1) << 24 // Optional property
pub const sym_transient = SymbolFlags(1) << 25 // Transient symbol (created during type check)
pub const sym_assignment = SymbolFlags(1) << 26 // Assignment to property acting as declaration
pub const sym_module_exports = SymbolFlags(1) << 27 // Symbol for CommonJS `module` of `module.exports`
pub const sym_const_enum_only_module = SymbolFlags(1) << 28 // Module contains only const enums or modules with only const enums
pub const sym_replaceable_by_method = SymbolFlags(1) << 29 // JS constructor-declared property replaceable by method
pub const sym_global_lookup = SymbolFlags(1) << 30 // Flag to signal global lookup
pub const sym_needs_def_assign = SymbolFlags(1) << 31 // Non-ambient VariableDeclaration without initializer or `!`, outside for-in/for-of
pub const sym_all = (SymbolFlags(1) << 30) - 1 // All flags except sym_global_lookup / sym_needs_def_assign

// Composite symbol flag masks
pub const sym_enum = sym_regular_enum | sym_const_enum
pub const sym_variable = sym_function_scoped_variable | sym_block_scoped_variable
pub const sym_value = sym_variable | sym_property | sym_enum_member | sym_object_literal | sym_function | sym_class | sym_enum | sym_value_module | sym_method | sym_get_accessor | sym_set_accessor
pub const sym_type = sym_class | sym_interface | sym_enum | sym_enum_member | sym_type_literal | sym_type_parameter | sym_type_alias
pub const sym_namespace = sym_value_module | sym_namespace_module | sym_enum
pub const sym_module = sym_value_module | sym_namespace_module
pub const sym_accessor = sym_get_accessor | sym_set_accessor

// Declaration merging exclusion masks
pub const sym_function_scoped_variable_excludes = sym_value & ~sym_function_scoped_variable
pub const sym_block_scoped_variable_excludes = sym_value
pub const sym_parameter_excludes = sym_value
pub const sym_property_excludes = sym_value & ~(sym_property | sym_accessor)
pub const sym_enum_member_excludes = sym_value | sym_type
pub const sym_function_excludes = sym_value & ~(sym_function | sym_value_module | sym_class)
pub const sym_class_excludes = (sym_value | sym_type) & ~(sym_value_module | sym_interface | sym_function)
pub const sym_interface_excludes = sym_type & ~(sym_interface | sym_class)
pub const sym_regular_enum_excludes = (sym_value | sym_type) & ~(sym_regular_enum | sym_value_module)
pub const sym_const_enum_excludes = (sym_value | sym_type) & ~sym_const_enum
pub const sym_value_module_excludes = sym_value & ~(sym_function | sym_class | sym_regular_enum | sym_value_module)
pub const sym_namespace_module_excludes = sym_none
pub const sym_method_excludes = sym_value & ~sym_method
pub const sym_get_accessor_excludes = sym_value & ~(sym_set_accessor | sym_property)
pub const sym_set_accessor_excludes = sym_value & ~(sym_get_accessor | sym_property)
pub const sym_accessor_excludes = sym_value & ~sym_property
pub const sym_type_parameter_excludes = sym_type & ~sym_type_parameter
pub const sym_type_alias_excludes = sym_type
pub const sym_alias_excludes = sym_alias

pub const sym_module_member = sym_variable | sym_function | sym_class | sym_interface | sym_enum | sym_module | sym_type_alias | sym_alias
pub const sym_export_has_local = sym_function | sym_class | sym_enum | sym_value_module
pub const sym_block_scoped = sym_block_scoped_variable | sym_class | sym_enum
pub const sym_property_or_accessor = sym_property | sym_accessor
pub const sym_class_member = sym_method | sym_accessor | sym_property
pub const sym_export_supports_default_modifier = sym_class | sym_function | sym_interface
pub const sym_export_does_not_support_default_modifier = ~sym_export_supports_default_modifier
pub const sym_late_binding_container = sym_class | sym_interface | sym_type_literal | sym_object_literal | sym_function

// ============================================================================
// CheckFlags (shared with M4 checker)
// ============================================================================

pub type CheckFlags = u32

pub const chk_none = CheckFlags(0)
pub const chk_instantiated = CheckFlags(1) << 0
pub const chk_synthetic_property = CheckFlags(1) << 1
pub const chk_synthetic_method = CheckFlags(1) << 2
pub const chk_readonly = CheckFlags(1) << 3
pub const chk_read_partial = CheckFlags(1) << 4
pub const chk_write_partial = CheckFlags(1) << 5
pub const chk_has_non_uniform_type = CheckFlags(1) << 6
pub const chk_has_literal_type = CheckFlags(1) << 7
pub const chk_contains_public = CheckFlags(1) << 8
pub const chk_contains_protected = CheckFlags(1) << 9
pub const chk_contains_private = CheckFlags(1) << 10
pub const chk_contains_static = CheckFlags(1) << 11
pub const chk_late = CheckFlags(1) << 12
pub const chk_reverse_mapped = CheckFlags(1) << 13
pub const chk_optional_parameter = CheckFlags(1) << 14
pub const chk_rest_parameter = CheckFlags(1) << 15
pub const chk_deferred_type = CheckFlags(1) << 16
pub const chk_has_never_type = CheckFlags(1) << 17
pub const chk_mapped = CheckFlags(1) << 18
pub const chk_strip_optional = CheckFlags(1) << 19
pub const chk_unresolved = CheckFlags(1) << 20
pub const chk_is_discriminant_computed = CheckFlags(1) << 21
pub const chk_is_discriminant = CheckFlags(1) << 22
pub const chk_index_symbol = CheckFlags(1) << 23

// ============================================================================
// Internal Symbol Names
// ============================================================================

pub const internal_symbol_name_prefix = '\xfe'
pub const internal_symbol_name_call = '\xfecall'
pub const internal_symbol_name_constructor = '\xfeconstructor'
pub const internal_symbol_name_new = '\xfenew'
pub const internal_symbol_name_index = '\xfeindex'
pub const internal_symbol_name_export_star = '\xfeexport'
pub const internal_symbol_name_global = '\xfeglobal'
pub const internal_symbol_name_missing = '\xfemissing'
pub const internal_symbol_name_type = '\xfetype'
pub const internal_symbol_name_object = '\xfeobject'
pub const internal_symbol_name_jsx_attributes = '\xfejsxAttributes'
pub const internal_symbol_name_class = '\xfeclass'
pub const internal_symbol_name_function = '\xfefunction'
pub const internal_symbol_name_computed = '\xfecomputed'
pub const internal_symbol_name_assignment_declaration = '\xfeassignment'
pub const internal_symbol_name_instantiation_expression = '\xfeinstantiationExpression'
pub const internal_symbol_name_import_attributes = '\xfeimportAttributes'
pub const internal_symbol_name_export_equals = 'export='
pub const internal_symbol_name_default = 'default'
pub const internal_symbol_name_this = 'this'
pub const internal_symbol_name_module_exports = 'module.exports'

pub fn escape_all_internal_symbol_names(name string) string {
	return name.replace(internal_symbol_name_prefix, '__')
}

pub fn escape_internal_symbol_name(name string) string {
	if name.starts_with(internal_symbol_name_prefix) {
		return '__' + name[1..]
	}
	return name
}

pub fn escape_symbol_name(name string) string {
	if name.starts_with(internal_symbol_name_prefix) {
		return '__' + name[1..]
	}
	if name.len >= 2 && name[0] == `_` && name[1] == `_` {
		return '_' + name
	}
	return name
}

// ============================================================================
// SymbolTableId & SymbolTablePool (mem.FlatMapU32 backed: AtomId -> SymbolId)
// ============================================================================

pub type SymbolTableId = u32

pub const nil_symbol_table_id = SymbolTableId(0)

const empty_node_ids = []mem.NodeId{}
const empty_atom_ids = []mem.AtomId{}
const empty_flat_map_u32 = mem.FlatMapU32{}

@[inline]
fn make_unmanaged_array_raw[T](cap int, init_len int) []T {
	c := if cap < 2 {
		2
	} else if cap < init_len {
		init_len
	} else {
		cap
	}
	ptr := mem.alloc_noscan_raw(uint(c) * uint(sizeof(T)))
	return unsafe {
		array{
			data:         ptr
			len:          init_len
			cap:          c
			element_size: int(sizeof(T))
			flags:        .noscan
		}
	}
}

fn grow_unmanaged_array_raw[T](mut arr []T, min_cap int) {
	if arr.data == unsafe { nil } || arr.cap == 0 {
		new_cap := if min_cap < 8 { 8 } else { min_cap }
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
			flags:        .noscan
		}
	}
}

@[inline]
fn binder_je_bin_size(b uint) uint {
	if b <= 8 {
		return 8
	}
	if b <= 128 {
		return (b + 15) & ~uint(15)
	}
	v := u64(b - 1)
	msb := bits.len_64(v) - 1
	step := uint(1) << (msb - 2)
	return uint((v + u64(step)) & ~u64(step - 1))
}

fn shrink_unmanaged_array[T](mut arr []T) {
	shrink_unmanaged_array_slack(mut arr, 1)
}

fn shrink_unmanaged_array_slack[T](mut arr []T, min_save uint) {
	if arr.data == unsafe { nil } {
		return
	}
	if arr.len <= 0 {
		mem.free_noscan(arr.data)
		unsafe {
			arr = []T{}
		}
		return
	}
	if arr.cap <= arr.len {
		return
	}
	keep_bytes := uint(arr.len) * uint(sizeof(T))
	cap_bytes := uint(arr.cap) * uint(sizeof(T))
	keep_bin := binder_je_bin_size(keep_bytes)
	cap_bin := binder_je_bin_size(cap_bytes)
	if keep_bin >= cap_bin || (cap_bin - keep_bin) < min_save {
		return
	}
	next := unsafe { C.realloc(arr.data, keep_bytes) }
	if next != unsafe { nil } {
		unsafe {
			arr.data = next
			arr.cap = arr.len
		}
	}
}

pub struct UnmanagedSymbolTableOverflow {
pub mut:
	u_entries UnmanagedMapU32
	u_keys    []mem.AtomId
	u_vals    []mem.SymbolId
}

pub struct LegacySymbolTableOverflow {
pub mut:
	entries mem.FlatMapU32
	keys    []mem.AtomId
}

pub struct SymbolTableData {
pub mut:
	small_off         u32
	small_len         u16
	small_cap         u16
	use_small         bool
	use_unmanaged_map bool
}

pub struct SymbolTablePool {
pub mut:
	tables           []SymbolTableData
	overflow         []UnmanagedSymbolTableOverflow
	legacy_overflow  []LegacySymbolTableOverflow
	arena_keys       []mem.AtomId
	arena_vals       []mem.SymbolId
	use_small        bool
	unmanaged_tables bool
}

const small_table_max_cap = 8

pub fn new_symbol_table_pool(cap int) SymbolTablePool {
	return new_symbol_table_pool_ex(cap, 0, false)
}

const empty_unmanaged_overflow = []UnmanagedSymbolTableOverflow{}
const empty_legacy_overflow = []LegacySymbolTableOverflow{}

pub fn init_symbol_table_pool_ex_into(mut p SymbolTablePool, cap int, arena_hint int, use_small bool) {
	if use_small {
		ak_cap := if arena_hint < 8 { 8 } else { arena_hint }
		t_cap := if cap < 4 { 4 } else { cap }
		tables := make_unmanaged_array_raw[SymbolTableData](t_cap, 1)
		unsafe {
			C.memset(tables.data, 0, sizeof(SymbolTableData))
		}
		p.tables = tables
		p.overflow = unsafe { empty_unmanaged_overflow }
		p.legacy_overflow = unsafe { empty_legacy_overflow }
		p.arena_keys = make_unmanaged_array_raw[mem.AtomId](ak_cap, 0)
		p.arena_vals = make_unmanaged_array_raw[mem.SymbolId](ak_cap, 0)
		p.use_small = true
		p.unmanaged_tables = true
		return
	}
	mut tables := []SymbolTableData{cap: if cap < 8 { 8 } else { cap }}
	// Index 0 = nil table
	tables << SymbolTableData{}
	p.tables = tables
	p.overflow = unsafe { empty_unmanaged_overflow }
	p.legacy_overflow = unsafe { empty_legacy_overflow }
	p.arena_keys = unsafe { empty_atom_ids }
	p.arena_vals = unsafe { []mem.SymbolId{} }
	p.use_small = false
	p.unmanaged_tables = false
}

pub fn new_symbol_table_pool_ex(cap int, arena_hint int, use_small bool) SymbolTablePool {
	mut p := SymbolTablePool{}
	init_symbol_table_pool_ex_into(mut p, cap, arena_hint, use_small)
	return p
}

pub fn (mut p SymbolTablePool) alloc(initial_cap int) SymbolTableId {
	id := SymbolTableId(p.tables.len)
	if p.unmanaged_tables {
		if p.tables.len >= p.tables.cap {
			grow_unmanaged_array_raw(mut p.tables, p.tables.len + 1)
		}
		if initial_cap <= small_table_max_cap {
			unsafe {
				mut slot := &(&SymbolTableData(p.tables.data))[id]
				slot.small_off = 0
				slot.small_len = 0
				slot.small_cap = 0
				slot.use_small = true
				slot.use_unmanaged_map = false
				p.tables.len++
			}
			return id
		}
		unsafe {
			if p.overflow.cap == 0 {
				p.overflow = make_unmanaged_array_raw[UnmanagedSymbolTableOverflow](2, 0)
			} else if p.overflow.len >= p.overflow.cap {
				grow_unmanaged_array_raw(mut p.overflow, p.overflow.len + 1)
			}
			ov_idx := u32(p.overflow.len)
			mut ov := &(&UnmanagedSymbolTableOverflow(p.overflow.data))[ov_idx]
			*ov = UnmanagedSymbolTableOverflow{
				u_entries: new_unmanaged_map_u32(initial_cap)
				u_keys:    make_unmanaged_array_raw[mem.AtomId](initial_cap, 0)
				u_vals:    make_unmanaged_array_raw[mem.SymbolId](initial_cap, 0)
			}
			p.overflow.len++
			mut slot := &(&SymbolTableData(p.tables.data))[id]
			slot.small_off = ov_idx
			slot.small_len = 0
			slot.small_cap = 0
			slot.use_small = false
			slot.use_unmanaged_map = true
			p.tables.len++
		}
		return id
	}
	if p.use_small && initial_cap <= small_table_max_cap {
		p.tables << SymbolTableData{
			use_small: true
		}
		return id
	}
	ov_idx := u32(p.legacy_overflow.len)
	p.legacy_overflow << LegacySymbolTableOverflow{
		entries: mem.new_flat_map_u32(initial_cap)
		keys:    []mem.AtomId{cap: if initial_cap < 2 { 2 } else { initial_cap }}
	}
	p.tables << SymbolTableData{
		small_off: ov_idx
	}
	return id
}

@[direct_array_access]
fn (mut p SymbolTablePool) small_alloc_chunk(count int) u32 {
	need := p.arena_keys.len + count
	if need > p.arena_keys.cap {
		grow_unmanaged_array_raw(mut p.arena_keys, need)
		grow_unmanaged_array_raw(mut p.arena_vals, need)
	}
	off := u32(p.arena_keys.len)
	unsafe {
		p.arena_keys.len = need
		p.arena_vals.len = need
	}
	return off
}

@[direct_array_access]
fn (mut p SymbolTablePool) promote_small(table_id SymbolTableId) {
	mut tbl := &p.tables[table_id]
	n := int(tbl.small_len)
	off := int(tbl.small_off)
	cap_was := int(tbl.small_cap)
	if p.unmanaged_tables {
		init_m := if n < 8 { 8 } else { n + 4 }
		init_kv := if n < 8 { 8 } else { n * 2 }
		mut m := new_unmanaged_map_u32(init_m)
		mut k_arr := make_unmanaged_array_raw[mem.AtomId](init_kv, n)
		mut v_arr := make_unmanaged_array_raw[mem.SymbolId](init_kv, n)
		for i := 0; i < n; i++ {
			k := p.arena_keys[off + i]
			v := p.arena_vals[off + i]
			unsafe {
				(&mem.AtomId(k_arr.data))[i] = k
				(&mem.SymbolId(v_arr.data))[i] = v
			}
			m.set(u32(k), u32(v))
		}
		if cap_was > 0 && off + cap_was == p.arena_keys.len {
			unsafe {
				p.arena_keys.len = off
				p.arena_vals.len = off
			}
		}
		if p.overflow.cap == 0 {
			p.overflow = make_unmanaged_array_raw[UnmanagedSymbolTableOverflow](2, 0)
		} else if p.overflow.len >= p.overflow.cap {
			grow_unmanaged_array_raw(mut p.overflow, p.overflow.len + 1)
		}
		ov_idx := u32(p.overflow.len)
		unsafe {
			mut ov := &(&UnmanagedSymbolTableOverflow(p.overflow.data))[ov_idx]
			*ov = UnmanagedSymbolTableOverflow{
				u_entries: m
				u_keys:    k_arr
				u_vals:    v_arr
			}
			p.overflow.len++
		}
		tbl = &p.tables[table_id]
		tbl.small_off = ov_idx
		tbl.use_small = false
		tbl.use_unmanaged_map = true
		tbl.small_len = 0
		tbl.small_cap = 0
		return
	}
	mut m := mem.new_flat_map_u32(if n < 8 { 8 } else { n * 2 })
	mut k_arr := []mem.AtomId{cap: if n < 8 { 16 } else { n * 2 }}
	for i := 0; i < n; i++ {
		k := p.arena_keys[off + i]
		v := p.arena_vals[off + i]
		k_arr << k
		m.set(u32(k), u32(v))
	}
	if cap_was > 0 && off + cap_was == p.arena_keys.len {
		unsafe {
			p.arena_keys.len = off
			p.arena_vals.len = off
		}
	}
	ov_idx := u32(p.legacy_overflow.len)
	p.legacy_overflow << LegacySymbolTableOverflow{
		entries: m
		keys:    k_arr
	}
	tbl.small_off = ov_idx
	tbl.use_small = false
	tbl.use_unmanaged_map = false
	tbl.small_len = 0
	tbl.small_cap = 0
}

@[direct_array_access; inline]
pub fn (p &SymbolTablePool) get(table_id SymbolTableId, atom mem.AtomId) mem.SymbolId {
	if _unlikely_(table_id == nil_symbol_table_id || int(table_id) >= p.tables.len) {
		return mem.nil_symbol_id
	}
	tbl := &p.tables[table_id]
	if _likely_(tbl.use_small) {
		n := int(tbl.small_len)
		off := int(tbl.small_off)
		for i := off; i < off + n; i++ {
			if p.arena_keys[i] == atom {
				return p.arena_vals[i]
			}
		}
		return mem.nil_symbol_id
	}
	if _likely_(tbl.use_unmanaged_map) {
		return mem.SymbolId(p.overflow[tbl.small_off].u_entries.get_or_zero(u32(atom)))
	}
	if int(tbl.small_off) >= p.legacy_overflow.len {
		return mem.nil_symbol_id
	}
	if val := p.legacy_overflow[tbl.small_off].entries.get(u32(atom)) {
		return mem.SymbolId(val)
	}
	return mem.nil_symbol_id
}

@[direct_array_access]
pub fn (mut p SymbolTablePool) set(table_id SymbolTableId, atom mem.AtomId, sym mem.SymbolId) {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return
	}
	mut tbl := &p.tables[table_id]
	if tbl.use_small {
		n := int(tbl.small_len)
		off := int(tbl.small_off)
		for i := off; i < off + n; i++ {
			if p.arena_keys[i] == atom {
				p.arena_vals[i] = sym
				return
			}
		}
		if n < int(tbl.small_cap) {
			p.arena_keys[off + n] = atom
			p.arena_vals[off + n] = sym
			tbl.small_len++
			return
		}
		if n < small_table_max_cap {
			if tbl.small_cap > 0 && off + int(tbl.small_cap) == p.arena_keys.len {
				p.small_alloc_chunk(small_table_max_cap - int(tbl.small_cap))
				p.arena_keys[off + n] = atom
				p.arena_vals[off + n] = sym
				tbl.small_cap = u16(small_table_max_cap)
				tbl.small_len = u16(n + 1)
				return
			}
			new_cap := if tbl.small_cap == 0 { 4 } else { small_table_max_cap }
			new_off := p.small_alloc_chunk(new_cap)
			mut t2 := &p.tables[table_id]
			for i := 0; i < n; i++ {
				p.arena_keys[int(new_off) + i] = p.arena_keys[off + i]
				p.arena_vals[int(new_off) + i] = p.arena_vals[off + i]
			}
			p.arena_keys[int(new_off) + n] = atom
			p.arena_vals[int(new_off) + n] = sym
			t2.small_off = new_off
			t2.small_cap = u16(new_cap)
			t2.small_len = u16(n + 1)
			return
		}
		p.promote_small(table_id)
		tbl = &p.tables[table_id]
	}
	if tbl.use_unmanaged_map {
		mut ov := &p.overflow[tbl.small_off]
		if ov.u_entries.set_returning_inserted(u32(atom), u32(sym)) {
			sync_vals := ov.u_vals.len == ov.u_keys.len && ov.u_vals.cap > 0
			if ov.u_keys.len >= ov.u_keys.cap {
				grow_unmanaged_array_raw(mut ov.u_keys, ov.u_keys.len + 1)
			}
			if sync_vals && ov.u_vals.len >= ov.u_vals.cap {
				grow_unmanaged_array_raw(mut ov.u_vals, ov.u_vals.len + 1)
			}
			unsafe {
				(&mem.AtomId(ov.u_keys.data))[ov.u_keys.len] = atom
				ov.u_keys.len++
				if sync_vals {
					(&mem.SymbolId(ov.u_vals.data))[ov.u_vals.len] = sym
					ov.u_vals.len++
				}
			}
		} else if ov.u_vals.len == ov.u_keys.len && ov.u_vals.len > 0 {
			for i := 0; i < ov.u_keys.len; i++ {
				if unsafe { (&mem.AtomId(ov.u_keys.data))[i] } == atom {
					unsafe {
						(&mem.SymbolId(ov.u_vals.data))[i] = sym
					}
					break
				}
			}
		}
		return
	}
	mut lov := &p.legacy_overflow[tbl.small_off]
	prev := lov.entries.count()
	lov.entries.set(u32(atom), u32(sym))
	if lov.entries.count() != prev {
		lov.keys << atom
	}
}

@[direct_array_access]
pub fn (mut p SymbolTablePool) add(table_id SymbolTableId, atom mem.AtomId, sym mem.SymbolId) {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return
	}
	mut tbl := &p.tables[table_id]
	if tbl.use_small {
		n := int(tbl.small_len)
		off := int(tbl.small_off)
		for i := off; i < off + n; i++ {
			if p.arena_keys[i] == atom {
				return
			}
		}
		if n < int(tbl.small_cap) {
			p.arena_keys[off + n] = atom
			p.arena_vals[off + n] = sym
			tbl.small_len++
			return
		}
		if n < small_table_max_cap {
			if tbl.small_cap > 0 && off + int(tbl.small_cap) == p.arena_keys.len {
				p.small_alloc_chunk(small_table_max_cap - int(tbl.small_cap))
				p.arena_keys[off + n] = atom
				p.arena_vals[off + n] = sym
				tbl.small_cap = u16(small_table_max_cap)
				tbl.small_len = u16(n + 1)
				return
			}
			new_cap := if tbl.small_cap == 0 { 4 } else { small_table_max_cap }
			new_off := p.small_alloc_chunk(new_cap)
			mut t2 := &p.tables[table_id]
			for i := 0; i < n; i++ {
				p.arena_keys[int(new_off) + i] = p.arena_keys[off + i]
				p.arena_vals[int(new_off) + i] = p.arena_vals[off + i]
			}
			p.arena_keys[int(new_off) + n] = atom
			p.arena_vals[int(new_off) + n] = sym
			t2.small_off = new_off
			t2.small_cap = u16(new_cap)
			t2.small_len = u16(n + 1)
			return
		}
		p.promote_small(table_id)
		tbl = &p.tables[table_id]
	}
	if tbl.use_unmanaged_map {
		mut ov := &p.overflow[tbl.small_off]
		if ov.u_entries.set_if_absent(u32(atom), u32(sym)) {
			sync_vals := ov.u_vals.len == ov.u_keys.len && ov.u_vals.cap > 0
			if ov.u_keys.len >= ov.u_keys.cap {
				grow_unmanaged_array_raw(mut ov.u_keys, ov.u_keys.len + 1)
			}
			if sync_vals && ov.u_vals.len >= ov.u_vals.cap {
				grow_unmanaged_array_raw(mut ov.u_vals, ov.u_vals.len + 1)
			}
			unsafe {
				(&mem.AtomId(ov.u_keys.data))[ov.u_keys.len] = atom
				ov.u_keys.len++
				if sync_vals {
					(&mem.SymbolId(ov.u_vals.data))[ov.u_vals.len] = sym
					ov.u_vals.len++
				}
			}
		}
		return
	}
	mut lov := &p.legacy_overflow[tbl.small_off]
	if lov.entries.get(u32(atom)) == none {
		lov.keys << atom
		lov.entries.set(u32(atom), u32(sym))
	}
}

@[direct_array_access; noinline]
fn (mut p SymbolTablePool) get_or_insert_new_decl_cold(table_id SymbolTableId, atom mem.AtomId, mut symbols SymbolSlab, flags SymbolFlags, decl mem.NodeId, parent mem.SymbolId, value_decl mem.NodeId) (mem.SymbolId, bool) {
	if table_id != nil_symbol_table_id && int(table_id) < p.tables.len {
		tbl := &p.tables[table_id]
		if int(tbl.small_off) < p.legacy_overflow.len {
			mut lov := &p.legacy_overflow[tbl.small_off]
			if val := lov.entries.get(u32(atom)) {
				return mem.SymbolId(val), false
			}
			sym := symbols.alloc_decl(flags, atom, decl, parent, value_decl)
			lov.keys << atom
			lov.entries.set(u32(atom), u32(sym))
			return sym, true
		}
	}
	return symbols.alloc_decl(flags, atom, decl, parent, value_decl), true
}

// get_or_insert_new_decl looks up `atom` in `table_id` and returns `(sym_id, is_new)`.
// On a miss, it allocates a fresh `SymbolData` initialized with `(flags, atom, decl, parent, value_decl)`
// and inserts it directly without re-scanning small tables or double-probing on insert.
@[direct_array_access]
pub fn (mut p SymbolTablePool) get_or_insert_new_decl(table_id SymbolTableId, atom mem.AtomId, mut symbols SymbolSlab, flags SymbolFlags, decl mem.NodeId, parent mem.SymbolId, value_decl mem.NodeId) (mem.SymbolId, bool) {
	if _unlikely_(table_id == nil_symbol_table_id || int(table_id) >= p.tables.len) {
		return p.get_or_insert_new_decl_cold(table_id, atom, mut symbols, flags, decl,
			parent, value_decl)
	}
	mut tbl := &p.tables[table_id]
	if _likely_(tbl.use_small) {
		n := int(tbl.small_len)
		off := int(tbl.small_off)
		for i := off; i < off + n; i++ {
			if p.arena_keys[i] == atom {
				return p.arena_vals[i], false
			}
		}
		sym := symbols.alloc_decl(flags, atom, decl, parent, value_decl)
		if _likely_(n < int(tbl.small_cap)) {
			p.arena_keys[off + n] = atom
			p.arena_vals[off + n] = sym
			tbl.small_len++
			return sym, true
		}
		p.insert_new_small_grow(table_id, atom, sym)
		return sym, true
	}
	if _likely_(tbl.use_unmanaged_map) {
		ov_idx := tbl.small_off
		existing := p.overflow[ov_idx].u_entries.get_or_zero(u32(atom))
		if existing != 0 {
			return mem.SymbolId(existing), false
		}
		sym := symbols.alloc_decl(flags, atom, decl, parent, value_decl)
		p.insert_new_overflow(ov_idx, atom, sym)
		return sym, true
	}
	return p.get_or_insert_new_decl_cold(table_id, atom, mut symbols, flags, decl,
		parent, value_decl)
}

@[direct_array_access; noinline]
fn (mut p SymbolTablePool) insert_new_small_grow(table_id SymbolTableId, atom mem.AtomId, sym mem.SymbolId) {
	mut tbl := &p.tables[table_id]
	n := int(tbl.small_len)
	off := int(tbl.small_off)
	if n < small_table_max_cap {
		if tbl.small_cap > 0 && off + int(tbl.small_cap) == p.arena_keys.len {
			p.small_alloc_chunk(small_table_max_cap - int(tbl.small_cap))
			p.arena_keys[off + n] = atom
			p.arena_vals[off + n] = sym
			tbl.small_cap = u16(small_table_max_cap)
			tbl.small_len = u16(n + 1)
			return
		}
		new_cap := if tbl.small_cap == 0 { 4 } else { small_table_max_cap }
		new_off := p.small_alloc_chunk(new_cap)
		mut t2 := &p.tables[table_id]
		for i := 0; i < n; i++ {
			p.arena_keys[int(new_off) + i] = p.arena_keys[off + i]
			p.arena_vals[int(new_off) + i] = p.arena_vals[off + i]
		}
		p.arena_keys[int(new_off) + n] = atom
		p.arena_vals[int(new_off) + n] = sym
		t2.small_off = new_off
		t2.small_cap = u16(new_cap)
		t2.small_len = u16(n + 1)
		return
	}
	p.promote_small(table_id)
	tbl = &p.tables[table_id]
	if tbl.use_unmanaged_map {
		p.insert_new_overflow(tbl.small_off, atom, sym)
		return
	}
	mut lov := &p.legacy_overflow[tbl.small_off]
	lov.keys << atom
	lov.entries.set(u32(atom), u32(sym))
}

@[direct_array_access; noinline]
fn (mut p SymbolTablePool) insert_new_overflow(ov_idx u32, atom mem.AtomId, sym mem.SymbolId) {
	mut ov := &p.overflow[ov_idx]
	if _likely_(u32(atom) != 0) {
		ov.u_entries.insert_absent_nonzero(u32(atom), u32(sym))
	} else if !ov.u_entries.set_if_absent(0, u32(sym)) {
		return
	}
	sync_vals := ov.u_vals.len == ov.u_keys.len && ov.u_vals.cap > 0
	if ov.u_keys.len >= ov.u_keys.cap {
		grow_unmanaged_array_raw(mut ov.u_keys, ov.u_keys.len + 1)
	}
	if sync_vals && ov.u_vals.len >= ov.u_vals.cap {
		grow_unmanaged_array_raw(mut ov.u_vals, ov.u_vals.len + 1)
	}
	unsafe {
		(&mem.AtomId(ov.u_keys.data))[ov.u_keys.len] = atom
		ov.u_keys.len++
		if sync_vals {
			(&mem.SymbolId(ov.u_vals.data))[ov.u_vals.len] = sym
			ov.u_vals.len++
		}
	}
}

@[direct_array_access; inline]
pub fn (p &SymbolTablePool) len(table_id SymbolTableId) int {
	if _unlikely_(table_id == nil_symbol_table_id || int(table_id) >= p.tables.len) {
		return 0
	}
	tbl := &p.tables[table_id]
	if tbl.use_small {
		return int(tbl.small_len)
	}
	if tbl.use_unmanaged_map {
		return p.overflow[tbl.small_off].u_entries.count()
	}
	if int(tbl.small_off) >= p.legacy_overflow.len {
		return 0
	}
	return p.legacy_overflow[tbl.small_off].entries.count()
}

@[direct_array_access]
pub fn (p &SymbolTablePool) keys(table_id SymbolTableId) []mem.AtomId {
	if _unlikely_(table_id == nil_symbol_table_id || int(table_id) >= p.tables.len) {
		return unsafe { empty_atom_ids }
	}
	tbl := &p.tables[table_id]
	if tbl.use_small {
		if tbl.small_len == 0 {
			return unsafe { empty_atom_ids }
		}
		off := int(tbl.small_off)
		return unsafe { p.arena_keys[off..off + int(tbl.small_len)] }
	}
	if tbl.use_unmanaged_map {
		return p.overflow[tbl.small_off].u_keys
	}
	if int(tbl.small_off) >= p.legacy_overflow.len {
		return unsafe { empty_atom_ids }
	}
	return p.legacy_overflow[tbl.small_off].keys
}

@[direct_array_access]
pub fn (p &SymbolTablePool) values(table_id SymbolTableId) []mem.SymbolId {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return []mem.SymbolId{}
	}
	tbl := &p.tables[table_id]
	if tbl.use_small {
		n := int(tbl.small_len)
		off := int(tbl.small_off)
		mut out := []mem.SymbolId{cap: n}
		for i := off; i < off + n; i++ {
			v := p.arena_vals[i]
			if v != mem.nil_symbol_id {
				out << v
			}
		}
		return out
	}
	if tbl.use_unmanaged_map {
		ov := &p.overflow[tbl.small_off]
		mut out := []mem.SymbolId{cap: ov.u_keys.len}
		if ov.u_vals.len == ov.u_keys.len && ov.u_vals.len > 0 {
			for i in 0 .. ov.u_vals.len {
				v := ov.u_vals[i]
				if v != mem.nil_symbol_id {
					out << v
				}
			}
		} else {
			for k in ov.u_keys {
				v := mem.SymbolId(ov.u_entries.get_or_zero(u32(k)))
				if v != mem.nil_symbol_id {
					out << v
				}
			}
		}
		return out
	}
	if int(tbl.small_off) >= p.legacy_overflow.len {
		return []mem.SymbolId{}
	}
	lov := &p.legacy_overflow[tbl.small_off]
	mut out := []mem.SymbolId{cap: lov.keys.len}
	for k in lov.keys {
		if v := lov.entries.get(u32(k)) {
			if v != u32(mem.nil_symbol_id) {
				out << mem.SymbolId(v)
			}
		}
	}
	return out
}

// has_large_table reports whether `table_id` promoted past inline small-arena storage.
@[inline]
pub fn (p &SymbolTablePool) has_large_table(table_id SymbolTableId) bool {
	if _unlikely_(table_id == nil_symbol_table_id || int(table_id) >= p.tables.len) {
		return false
	}
	return !p.tables[table_id].use_small
}

// each_entry invokes `cb` for every `(atom, sym)` entry in `table_id` without allocating key slices.
@[direct_array_access]
pub fn (p &SymbolTablePool) each_entry(table_id SymbolTableId, cb fn (mem.AtomId, mem.SymbolId)) {
	if _unlikely_(table_id == nil_symbol_table_id || int(table_id) >= p.tables.len) {
		return
	}
	tbl := &p.tables[table_id]
	if tbl.use_small {
		n := int(tbl.small_len)
		off := int(tbl.small_off)
		for i := off; i < off + n; i++ {
			cb(p.arena_keys[i], p.arena_vals[i])
		}
		return
	}
	if tbl.use_unmanaged_map {
		ov := &p.overflow[tbl.small_off]
		if ov.u_vals.len == ov.u_keys.len && ov.u_vals.len > 0 {
			for i in 0 .. ov.u_keys.len {
				cb(ov.u_keys[i], ov.u_vals[i])
			}
		} else {
			for k in ov.u_keys {
				cb(k, mem.SymbolId(ov.u_entries.get_or_zero(u32(k))))
			}
		}
		return
	}
	if int(tbl.small_off) >= p.legacy_overflow.len {
		return
	}
	lov := &p.legacy_overflow[tbl.small_off]
	for k in lov.keys {
		if v := lov.entries.get(u32(k)) {
			cb(k, mem.SymbolId(v))
		}
	}
}

pub fn (mut p SymbolTablePool) freeze() {
	if !p.unmanaged_tables {
		return
	}
	shrink_unmanaged_array(mut p.tables)
	shrink_unmanaged_array(mut p.arena_keys)
	shrink_unmanaged_array(mut p.arena_vals)
	shrink_unmanaged_array(mut p.overflow)
	for i in 0 .. p.overflow.len {
		shrink_unmanaged_array(mut p.overflow[i].u_keys)
		if p.overflow[i].u_vals.cap > 0 {
			shrink_unmanaged_array(mut p.overflow[i].u_vals)
		}
		p.overflow[i].u_entries.shrink_to_fit_readonly_floor(16)
	}
}

pub fn (mut p SymbolTablePool) free_unmanaged() {
	for i in 0 .. p.overflow.len {
		p.overflow[i].u_entries.free()
		if p.overflow[i].u_keys.cap > 0 {
			mem.free_noscan(p.overflow[i].u_keys.data)
			unsafe {
				p.overflow[i].u_keys = empty_atom_ids
			}
		}
		if p.overflow[i].u_vals.cap > 0 {
			mem.free_noscan(p.overflow[i].u_vals.data)
			unsafe {
				p.overflow[i].u_vals = empty_symbol_ids
			}
		}
	}
	if p.overflow.data != unsafe { nil } {
		mem.free_noscan(p.overflow.data)
		unsafe {
			p.overflow = []UnmanagedSymbolTableOverflow{}
		}
	}
	if p.arena_keys.data != unsafe { nil } {
		mem.free_noscan(p.arena_keys.data)
		unsafe {
			p.arena_keys = empty_atom_ids
		}
	}
	if p.arena_vals.data != unsafe { nil } {
		mem.free_noscan(p.arena_vals.data)
		unsafe {
			p.arena_vals = empty_symbol_ids
		}
	}
	if p.unmanaged_tables && p.tables.data != unsafe { nil } {
		mem.free_noscan(p.tables.data)
		unsafe {
			p.tables = []SymbolTableData{}
		}
		p.unmanaged_tables = false
	}
}

pub fn (mut p SymbolTablePool) free() {
	p.free_unmanaged()
	for i in 0 .. p.legacy_overflow.len {
		p.legacy_overflow[i].entries.free()
		if p.legacy_overflow[i].keys.cap > 0 {
			unsafe {
				p.legacy_overflow[i].keys.free()
			}
		}
	}
	if p.legacy_overflow.cap > 0 {
		unsafe {
			p.legacy_overflow.free()
		}
	}
	p.legacy_overflow = []LegacySymbolTableOverflow{}
	if p.tables.cap > 0 {
		unsafe {
			p.tables.free()
		}
	}
	unsafe {
		p.tables = []SymbolTableData{}
	}
}

// ============================================================================
// SymbolData & SymbolSlab (compact 40-byte POD indexed by mem.SymbolId, 0 = nil)
// ============================================================================

pub struct SymbolData {
pub mut:
	flags         SymbolFlags
	check_flags   CheckFlags
	name_atom     mem.AtomId
	value_decl    mem.NodeId
	decl_start    u32 // NodeId directly when decl_len == 1, else start index in BoundFile.decl_arena
	decl_len      u32
	members       SymbolTableId
	exports       SymbolTableId
	parent        mem.SymbolId
	export_symbol mem.SymbolId
}

pub struct SymbolSlab {
pub mut:
	items     []SymbolData
	unmanaged bool
}

pub fn init_symbol_slab_into(mut s SymbolSlab, cap int) {
	eff_cap := if cap < 8 { 8 } else { cap }
	items := make_unmanaged_array_raw[SymbolData](eff_cap, 1)
	unsafe {
		C.memset(items.data, 0, sizeof(SymbolData))
	}
	s.items = items
	s.unmanaged = true
}

pub fn new_symbol_slab(cap int) SymbolSlab {
	mut s := SymbolSlab{}
	init_symbol_slab_into(mut s, cap)
	return s
}

@[direct_array_access; inline]
pub fn (mut s SymbolSlab) alloc(flags SymbolFlags, name_atom mem.AtomId) mem.SymbolId {
	id := mem.SymbolId(s.items.len)
	if s.unmanaged {
		if s.items.len >= s.items.cap {
			grow_unmanaged_array_raw(mut s.items, s.items.len + 1)
		}
		unsafe {
			mut slot := &(&SymbolData(s.items.data))[id]
			*slot = SymbolData{
				flags:     flags
				name_atom: name_atom
			}
			s.items.len++
		}
		return id
	}
	s.items << SymbolData{
		flags:     flags
		name_atom: name_atom
	}
	return id
}

@[noinline]
fn (mut s SymbolSlab) alloc_decl_managed(flags SymbolFlags, name_atom mem.AtomId, decl mem.NodeId, parent mem.SymbolId, value_decl mem.NodeId) mem.SymbolId {
	id := mem.SymbolId(s.items.len)
	s.items << SymbolData{
		flags:      flags
		name_atom:  name_atom
		value_decl: value_decl
		parent:     parent
		decl_start: u32(decl)
		decl_len:   1
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut s SymbolSlab) alloc_decl(flags SymbolFlags, name_atom mem.AtomId, decl mem.NodeId, parent mem.SymbolId, value_decl mem.NodeId) mem.SymbolId {
	if _unlikely_(!s.unmanaged) {
		return s.alloc_decl_managed(flags, name_atom, decl, parent, value_decl)
	}
	id := mem.SymbolId(s.items.len)
	if _unlikely_(s.items.len >= s.items.cap) {
		grow_unmanaged_array_raw(mut s.items, s.items.len + 1)
	}
	unsafe {
		mut slot := &(&SymbolData(s.items.data))[id]
		slot.flags = flags
		slot.check_flags = chk_none
		slot.name_atom = name_atom
		slot.value_decl = value_decl
		slot.decl_start = u32(decl)
		slot.decl_len = 1
		slot.members = nil_symbol_table_id
		slot.exports = nil_symbol_table_id
		slot.parent = parent
		slot.export_symbol = mem.nil_symbol_id
		s.items.len++
	}
	return id
}

@[direct_array_access; inline; noalloc]
pub fn (s &SymbolSlab) get(id mem.SymbolId) &SymbolData {
	if _unlikely_(id == mem.nil_symbol_id || int(id) >= s.items.len) {
		return &s.items[0]
	}
	return &s.items[id]
}

@[direct_array_access; inline; noalloc]
pub fn (mut s SymbolSlab) get_mut(id mem.SymbolId) &SymbolData {
	if _unlikely_(id == mem.nil_symbol_id || int(id) >= s.items.len) {
		return &s.items[0]
	}
	return &s.items[id]
}

@[inline; noalloc]
pub fn (s &SymbolSlab) count() int {
	return if s.items.len > 0 { s.items.len - 1 } else { 0 }
}

pub fn (mut s SymbolSlab) freeze() {
	if !s.unmanaged {
		return
	}
	shrink_unmanaged_array(mut s.items)
}

pub fn (mut s SymbolSlab) free() {
	s.free_with_arena(0, 0)
}

pub fn (mut s SymbolSlab) free_unmanaged_with_arena(arena_start u64, arena_end u64) {
	_ = arena_start
	_ = arena_end
	if !s.unmanaged || s.items.data == unsafe { nil } {
		return
	}
	mem.free_noscan(s.items.data)
	unsafe {
		s.items = []SymbolData{}
	}
	s.unmanaged = false
}

pub fn (mut s SymbolSlab) free_with_arena(arena_start u64, arena_end u64) {
	if s.unmanaged {
		s.free_unmanaged_with_arena(arena_start, arena_end)
		return
	}
	if s.items.cap > 0 {
		unsafe {
			s.items.free()
		}
	}
	unsafe {
		s.items = []SymbolData{}
	}
}
