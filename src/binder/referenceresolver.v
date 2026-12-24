module binder

import mem
import module as mod

// ============================================================================
// ReferenceResolver (binder-level symbol/declaration resolution for M5 emit)
// ============================================================================

pub struct ReferenceResolver {
pub:
	bound    &BoundFile = unsafe { nil }
	options  mod.CompilerOptions
	resolver NameResolver
}

pub fn new_reference_resolver(bound &BoundFile, options mod.CompilerOptions, globals SymbolTableId) ReferenceResolver {
	return ReferenceResolver{
		bound:    unsafe { bound }
		options:  options
		resolver: new_name_resolver(bound, options, globals)
	}
}

pub fn (r &ReferenceResolver) get_export_symbol_of_value_symbol_if_exported(sym_id mem.SymbolId) mem.SymbolId {
	if sym_id == mem.nil_symbol_id {
		return mem.nil_symbol_id
	}
	sym := r.bound.symbols.get(sym_id)
	if (sym.flags & sym_export_value) != 0 && sym.export_symbol != mem.nil_symbol_id {
		return sym.export_symbol
	}
	return sym_id
}

pub fn (r &ReferenceResolver) get_referenced_value_declaration(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id || isnil(r.bound) || isnil(r.bound.sf) {
		return mem.nil_node_id
	}
	name := r.bound.sf.tree.text_of(node)
	sym := r.resolver.resolve(node, name, sym_export_value | sym_value | sym_alias)
	if sym == mem.nil_symbol_id {
		return mem.nil_node_id
	}
	exp_sym := r.get_export_symbol_of_value_symbol_if_exported(sym)
	return r.bound.symbols.get(exp_sym).value_declaration
}

pub fn (r &ReferenceResolver) get_referenced_value_declarations(node mem.NodeId) []mem.NodeId {
	mut decls := []mem.NodeId{}
	if node == mem.nil_node_id || isnil(r.bound) || isnil(r.bound.sf) {
		return decls
	}
	name := r.bound.sf.tree.text_of(node)
	mut sym := r.resolver.resolve(node, name, sym_export_value | sym_value | sym_alias)
	if sym == mem.nil_symbol_id {
		return decls
	}
	sym = r.get_export_symbol_of_value_symbol_if_exported(sym)
	for decl in r.bound.symbols.get(sym).declarations {
		match r.bound.sf.kind(decl) {
			.variable_declaration, .parameter, .binding_element, .property_declaration,
			.property_assignment, .shorthand_property_assignment, .enum_member,
			.object_literal_expression, .function_declaration, .function_expression,
			.arrow_function, .class_declaration, .class_expression, .enum_declaration,
			.method_declaration, .get_accessor, .set_accessor, .module_declaration {
				decls << decl
			}
			else {}
		}
	}
	return decls
}

pub fn (r &ReferenceResolver) get_referenced_import_declaration(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id || isnil(r.bound) || isnil(r.bound.sf) {
		return mem.nil_node_id
	}
	name := r.bound.sf.tree.text_of(node)
	sym_id := r.resolver.resolve(node, name, sym_export_value | sym_value | sym_alias)
	if sym_id == mem.nil_symbol_id {
		return mem.nil_node_id
	}
	sym := r.bound.symbols.get(sym_id)
	if (sym.flags & sym_alias) != 0 && (sym.flags & sym_value) == 0 {
		for i := sym.declarations.len - 1; i >= 0; i-- {
			d := sym.declarations[i]
			dk := r.bound.sf.kind(d)
			if dk == .import_clause || dk == .import_specifier || dk == .namespace_import
				|| dk == .import_equals_declaration || dk == .export_specifier
				|| dk == .namespace_export || dk == .js_import_declaration {
				return d
			}
		}
	}
	return mem.nil_node_id
}

pub fn (r &ReferenceResolver) get_referenced_export_container(node mem.NodeId, prefix_locals bool) mem.NodeId {
	if node == mem.nil_node_id || isnil(r.bound) || isnil(r.bound.sf) {
		return mem.nil_node_id
	}
	sf := r.bound.sf
	parent := sf.tree.parent(node)
	mut loc := node
	if parent != mem.nil_node_id
		&& (sf.kind(parent) == .module_declaration || sf.kind(parent) == .enum_declaration)
		&& fast_name_of(sf, parent) == node {
		loc = sf.tree.parent(parent)
	}
	mut sym_id := r.resolver.resolve(loc, sf.tree.text_of(node), sym_export_value | sym_value | sym_alias)
	if sym_id == mem.nil_symbol_id {
		return mem.nil_node_id
	}
	sym := r.bound.symbols.get(sym_id)
	if (sym.flags & sym_export_value) != 0 && sym.export_symbol != mem.nil_symbol_id {
		exp_sym := r.bound.symbols.get(sym.export_symbol)
		if !prefix_locals && (exp_sym.flags & sym_export_has_local) != 0
			&& (exp_sym.flags & sym_variable) == 0 {
			return mem.nil_node_id
		}
		sym_id = sym.export_symbol
	}
	parent_sym := r.bound.symbols.get(sym_id).parent
	if parent_sym != mem.nil_symbol_id {
		ps := r.bound.symbols.get(parent_sym)
		if (ps.flags & sym_value_module) != 0 && ps.value_declaration == sf.root {
			return sf.root
		}
		mut cur := sf.tree.parent(node)
		for cur != mem.nil_node_id {
			ck := sf.kind(cur)
			if (ck == .module_declaration || ck == .enum_declaration)
				&& r.bound.symbol_of(cur) == parent_sym {
				return cur
			}
			cur = sf.tree.parent(cur)
		}
	}
	return mem.nil_node_id
}
