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

pub struct SymbolTableData {
pub mut:
	entries mem.FlatMapU32
	keys    []mem.AtomId
}

pub struct SymbolTablePool {
pub mut:
	tables []SymbolTableData
}

pub fn new_symbol_table_pool(cap int) SymbolTablePool {
	mut tables := []SymbolTableData{cap: if cap < 8 { 8 } else { cap }}
	// Index 0 = nil table
	tables << SymbolTableData{}
	return SymbolTablePool{
		tables: tables
	}
}

pub fn (mut p SymbolTablePool) alloc(initial_cap int) SymbolTableId {
	id := SymbolTableId(p.tables.len)
	p.tables << SymbolTableData{
		entries: mem.new_flat_map_u32(initial_cap)
		keys: []mem.AtomId{cap: if initial_cap < 2 { 2 } else { initial_cap }}
	}
	return id
}

@[direct_array_access; inline]
pub fn (p &SymbolTablePool) get(table_id SymbolTableId, atom mem.AtomId) mem.SymbolId {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return mem.nil_symbol_id
	}
	if val := p.tables[table_id].entries.get(u32(atom)) {
		return mem.SymbolId(val)
	}
	return mem.nil_symbol_id
}

@[direct_array_access; inline]
pub fn (mut p SymbolTablePool) set(table_id SymbolTableId, atom mem.AtomId, sym mem.SymbolId) {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return
	}
	mut tbl := &p.tables[table_id]
	prev := tbl.entries.count()
	tbl.entries.set(u32(atom), u32(sym))
	if tbl.entries.count() != prev {
		tbl.keys << atom
	}
}

@[direct_array_access; inline]
pub fn (mut p SymbolTablePool) add(table_id SymbolTableId, atom mem.AtomId, sym mem.SymbolId) {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return
	}
	mut tbl := &p.tables[table_id]
	if tbl.entries.get(u32(atom)) == none {
		tbl.keys << atom
		tbl.entries.set(u32(atom), u32(sym))
	}
}

@[direct_array_access; inline]
pub fn (p &SymbolTablePool) len(table_id SymbolTableId) int {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return 0
	}
	return p.tables[table_id].entries.count()
}

@[direct_array_access]
pub fn (p &SymbolTablePool) keys(table_id SymbolTableId) []mem.AtomId {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return []mem.AtomId{}
	}
	return p.tables[table_id].keys
}

@[direct_array_access]
pub fn (p &SymbolTablePool) values(table_id SymbolTableId) []mem.SymbolId {
	if table_id == nil_symbol_table_id || int(table_id) >= p.tables.len {
		return []mem.SymbolId{}
	}
	tbl := &p.tables[table_id]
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

pub fn (mut p SymbolTablePool) free() {
	for i in 1 .. p.tables.len {
		p.tables[i].entries.free()
		unsafe {
			p.tables[i].keys.free()
		}
	}
	unsafe {
		p.tables.free()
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
	items []SymbolData
}

pub fn new_symbol_slab(cap int) SymbolSlab {
	mut items := []SymbolData{cap: if cap < 16 { 16 } else { cap }}
	// Index 0 = nil symbol
	items << SymbolData{}
	return SymbolSlab{
		items: items
	}
}

@[direct_array_access; inline]
pub fn (mut s SymbolSlab) alloc(flags SymbolFlags, name_atom mem.AtomId) mem.SymbolId {
	id := mem.SymbolId(s.items.len)
	s.items << SymbolData{
		flags: flags
		name_atom: name_atom
	}
	return id
}

@[direct_array_access; inline]
pub fn (s &SymbolSlab) get(id mem.SymbolId) &SymbolData {
	if id == mem.nil_symbol_id || int(id) >= s.items.len {
		return &s.items[0]
	}
	return &s.items[id]
}

@[direct_array_access; inline]
pub fn (mut s SymbolSlab) get_mut(id mem.SymbolId) &SymbolData {
	if id == mem.nil_symbol_id || int(id) >= s.items.len {
		return &s.items[0]
	}
	return &s.items[id]
}

@[inline]
pub fn (s &SymbolSlab) count() int {
	return if s.items.len > 0 { s.items.len - 1 } else { 0 }
}

pub fn (mut s SymbolSlab) free() {
	s.free_with_arena(0, 0)
}

pub fn (mut s SymbolSlab) free_with_arena(arena_start u64, arena_end u64) {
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
	unsafe {
		s.items.free()
	}
}
