module binder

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
pub const sym_all = (SymbolFlags(1) << 30) - 1 // All flags except sym_global_lookup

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
fn make_unmanaged_array[T](cap int, init_len int) []T {
	c := if cap < 8 {
		8
	} else if cap < init_len {
		init_len
	} else {
		cap
	}
	ptr := mem.alloc_noscan_array[T](c)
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

@[inline]
fn make_unmanaged_array_raw[T](cap int, init_len int) []T {
	c := if cap < 8 {
		8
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

fn grow_unmanaged_array[T](mut arr []T, min_cap int) {
	if arr.data == unsafe { nil } || arr.cap == 0 {
		new_cap := if min_cap < 8 { 8 } else { min_cap }
		arr = make_unmanaged_array[T](new_cap, arr.len)
		return
	}
	mut new_cap := arr.cap * 2
	if new_cap < min_cap {
		new_cap = min_cap
	}
	elem_sz := uint(sizeof(T))
	old_bytes := uint(arr.cap) * elem_sz
	new_bytes := uint(new_cap) * elem_sz
	next := mem.realloc_noscan_zero(arr.data, old_bytes, new_bytes)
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

fn shrink_unmanaged_array[T](mut arr []T) {
	if arr.data == unsafe { nil } || arr.len <= 0 || arr.cap <= arr.len {
		return
	}
	slack := arr.cap - arr.len
	if slack <= 8 || slack * 8 <= arr.cap {
		return
	}
	next := unsafe { C.realloc(arr.data, uint(arr.len) * uint(sizeof(T))) }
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
}

pub struct SymbolTableData {
pub mut:
	entries           mem.FlatMapU32
	keys              []mem.AtomId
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
	arena_keys       []mem.AtomId
	arena_vals       []mem.SymbolId
	use_small        bool
	unmanaged_tables bool
}

const small_table_max_cap = 8

pub fn new_symbol_table_pool(cap int) SymbolTablePool {
	return new_symbol_table_pool_ex(cap, 0, false)
}

pub fn new_symbol_table_pool_ex(cap int, arena_hint int, use_small bool) SymbolTablePool {
	if use_small {
		ak_cap := if arena_hint < 32 { 32 } else { arena_hint }
		t_cap := if cap < 8 { 8 } else { cap }
		return SymbolTablePool{
			tables:           make_unmanaged_array[SymbolTableData](t_cap, 1)
			arena_keys:       make_unmanaged_array_raw[mem.AtomId](ak_cap, 0)
			arena_vals:       make_unmanaged_array_raw[mem.SymbolId](ak_cap, 0)
			use_small:        true
			unmanaged_tables: true
		}
	}
	mut tables := []SymbolTableData{cap: if cap < 8 { 8 } else { cap }}
	// Index 0 = nil table
	tables << SymbolTableData{
		entries: unsafe { empty_flat_map_u32 }
		keys:    unsafe { empty_atom_ids }
	}
	return SymbolTablePool{
		tables: tables
	}
}

pub fn (mut p SymbolTablePool) alloc(initial_cap int) SymbolTableId {
	id := SymbolTableId(p.tables.len)
	if p.unmanaged_tables {
		if p.tables.len >= p.tables.cap {
			grow_unmanaged_array(mut p.tables, p.tables.len + 1)
		}
		if initial_cap <= small_table_max_cap {
			unsafe {
				mut slot := &(&SymbolTableData(p.tables.data))[id]
				slot.use_small = true
				p.tables.len++
			}
			return id
		}
		unsafe {
			if p.overflow.len >= p.overflow.cap {
				grow_unmanaged_array(mut p.overflow, p.overflow.len + 1)
			}
			ov_idx := u32(p.overflow.len)
			mut ov := &(&UnmanagedSymbolTableOverflow(p.overflow.data))[ov_idx]
			ov.u_entries = new_unmanaged_map_u32(initial_cap)
			ov.u_keys = make_unmanaged_array_raw[mem.AtomId](initial_cap, 0)
			p.overflow.len++
			mut slot := &(&SymbolTableData(p.tables.data))[id]
			slot.small_off = ov_idx
			slot.use_unmanaged_map = true
			p.tables.len++
		}
		return id
	}
	if p.use_small && initial_cap <= small_table_max_cap {
		p.tables << SymbolTableData{
			entries:   unsafe { empty_flat_map_u32 }
			keys:      unsafe { empty_atom_ids }
			use_small: true
		}
		return id
	}
	p.tables << SymbolTableData{
		entries: mem.new_flat_map_u32(initial_cap)
		keys:    []mem.AtomId{cap: if initial_cap < 2 { 2 } else { initial_cap }}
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
	if p.unmanaged_tables {
		mut m := new_unmanaged_map_u32(if n < 8 { 8 } else { n * 2 })
		mut k_arr := make_unmanaged_array_raw[mem.AtomId](if n < 8 { 8 } else { n * 2 }, n)
		for i := 0; i < n; i++ {
			k := p.arena_keys[off + i]
			v := p.arena_vals[off + i]
			unsafe {
				(&mem.AtomId(k_arr.data))[i] = k
			}
			m.set(u32(k), u32(v))
		}
		if p.overflow.len >= p.overflow.cap {
			grow_unmanaged_array(mut p.overflow, p.overflow.len + 1)
		}
		ov_idx := u32(p.overflow.len)
		unsafe {
			mut ov := &(&UnmanagedSymbolTableOverflow(p.overflow.data))[ov_idx]
			ov.u_entries = m
			ov.u_keys = k_arr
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
	tbl.entries = m
	tbl.keys = k_arr
	tbl.use_small = false
	tbl.small_off = 0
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
	if tbl.use_unmanaged_map {
		return mem.SymbolId(p.overflow[tbl.small_off].u_entries.get_or_zero(u32(atom)))
	}
	if val := tbl.entries.get(u32(atom)) {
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
			if ov.u_keys.len >= ov.u_keys.cap {
				grow_unmanaged_array_raw(mut ov.u_keys, ov.u_keys.len + 1)
			}
			unsafe {
				(&mem.AtomId(ov.u_keys.data))[ov.u_keys.len] = atom
				ov.u_keys.len++
			}
		}
		return
	}
	prev := tbl.entries.count()
	tbl.entries.set(u32(atom), u32(sym))
	if tbl.entries.count() != prev {
		tbl.keys << atom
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
			if ov.u_keys.len >= ov.u_keys.cap {
				grow_unmanaged_array_raw(mut ov.u_keys, ov.u_keys.len + 1)
			}
			unsafe {
				(&mem.AtomId(ov.u_keys.data))[ov.u_keys.len] = atom
				ov.u_keys.len++
			}
		}
		return
	}
	if tbl.entries.get(u32(atom)) == none {
		tbl.keys << atom
		tbl.entries.set(u32(atom), u32(sym))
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
	return tbl.entries.count()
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
	return tbl.keys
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
		for k in ov.u_keys {
			v := mem.SymbolId(ov.u_entries.get_or_zero(u32(k)))
			if v != mem.nil_symbol_id {
				out << v
			}
		}
		return out
	}
	mut out := []mem.SymbolId{cap: tbl.keys.len}
	for k in tbl.keys {
		if v := tbl.entries.get(u32(k)) {
			if v != u32(mem.nil_symbol_id) {
				out << mem.SymbolId(v)
			}
		}
	}
	return out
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
		p.overflow[i].u_entries.shrink_to_fit()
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
	for i in 1 .. p.tables.len {
		if !p.tables[i].use_small && !p.tables[i].use_unmanaged_map {
			p.tables[i].entries.free()
			if p.tables[i].keys.cap > 0 {
				unsafe {
					p.tables[i].keys.free()
				}
			}
		}
	}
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
// SymbolData & SymbolSlab (indexed by mem.SymbolId, 0 = nil)
// ============================================================================

pub struct SymbolData {
pub mut:
	flags             SymbolFlags
	check_flags       CheckFlags
	name_atom         mem.AtomId
	value_declaration mem.NodeId
	declarations      []mem.NodeId
	members           SymbolTableId
	exports           SymbolTableId
	parent            mem.SymbolId
	export_symbol     mem.SymbolId
}

pub struct SymbolSlab {
pub mut:
	items     []SymbolData
	unmanaged bool
}

pub fn new_symbol_slab(cap int) SymbolSlab {
	eff_cap := if cap < 16 { 16 } else { cap }
	return SymbolSlab{
		items:     make_unmanaged_array[SymbolData](eff_cap, 1)
		unmanaged: true
	}
}

@[direct_array_access; inline]
pub fn (mut s SymbolSlab) alloc(flags SymbolFlags, name_atom mem.AtomId) mem.SymbolId {
	id := mem.SymbolId(s.items.len)
	if s.unmanaged {
		if s.items.len >= s.items.cap {
			grow_unmanaged_array(mut s.items, s.items.len + 1)
		}
		unsafe {
			mut slot := &(&SymbolData(s.items.data))[id]
			slot.flags = flags
			slot.name_atom = name_atom
			s.items.len++
		}
		return id
	}
	s.items << SymbolData{
		flags:        flags
		name_atom:    name_atom
		declarations: unsafe { empty_node_ids }
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut s SymbolSlab) alloc_with_node_cap(sym_id mem.SymbolId, node mem.NodeId) {
	mut sym := s.get_mut(sym_id)
	dlen := sym.declarations.len
	if dlen == 0 {
		if s.unmanaged {
			mut d := make_unmanaged_array_raw[mem.NodeId](2, 1)
			unsafe {
				(&mem.NodeId(d.data))[0] = node
			}
			sym.declarations = d
		} else {
			sym.declarations = [node]
		}
		return
	}
	if dlen == 1 {
		first := sym.declarations[0]
		if first == node {
			return
		}
		if s.unmanaged {
			mut d := make_unmanaged_array_raw[mem.NodeId](4, 2)
			unsafe {
				(&mem.NodeId(d.data))[0] = first
				(&mem.NodeId(d.data))[1] = node
			}
			sym.declarations = d
		} else {
			sym.declarations = [first, node]
		}
		return
	}
	for existing in sym.declarations {
		if existing == node {
			return
		}
	}
	if s.unmanaged {
		if (sym.declarations.flags & .is_slice) != 0 || sym.declarations.cap == 0 {
			mut d := make_unmanaged_array_raw[mem.NodeId](dlen + 2, dlen + 1)
			unsafe {
				C.memcpy(d.data, sym.declarations.data, uint(dlen) * uint(sizeof(mem.NodeId)))
				(&mem.NodeId(d.data))[dlen] = node
			}
			sym.declarations = d
		} else {
			if sym.declarations.len >= sym.declarations.cap {
				grow_unmanaged_array_raw(mut sym.declarations, sym.declarations.len + 1)
			}
			unsafe {
				(&mem.NodeId(sym.declarations.data))[dlen] = node
				sym.declarations.len++
			}
		}
	} else {
		sym.declarations << node
	}
}

@[direct_array_access; inline]
pub fn (s &SymbolSlab) get(id mem.SymbolId) &SymbolData {
	if _unlikely_(id == mem.nil_symbol_id || int(id) >= s.items.len) {
		return &s.items[0]
	}
	return &s.items[id]
}

@[direct_array_access; inline]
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
	if !s.unmanaged || s.items.data == unsafe { nil } {
		return
	}
	for i in 0 .. s.items.len {
		d := &s.items[i].declarations
		if d.cap > 0 {
			ptr := u64(d.data)
			if arena_start == 0 || ptr < arena_start || ptr >= arena_end {
				mem.free_noscan(d.data)
				unsafe {
					s.items[i].declarations = empty_node_ids
				}
			}
		}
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
	for i in 0 .. s.items.len {
		d := &s.items[i].declarations
		if d.cap > 0 {
			ptr := u64(d.data)
			if arena_start == 0 || ptr < arena_start || ptr >= arena_end {
				unsafe {
					s.items[i].declarations.free()
				}
			}
		}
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
