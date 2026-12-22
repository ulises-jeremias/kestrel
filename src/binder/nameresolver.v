module binder

import ast
import mem
import module as mod

// ============================================================================
// NameResolver (binder-level lexical & scope lookup over BoundFile)
// ============================================================================

pub struct NameResolver {
pub:
	bound   &BoundFile          = unsafe { nil }
	options mod.CompilerOptions
	globals SymbolTableId
}

pub fn new_name_resolver(bound &BoundFile, options mod.CompilerOptions, globals SymbolTableId) NameResolver {
	return NameResolver{
		bound: unsafe { bound }
		options: options
		globals: globals
	}
}

pub fn (r &NameResolver) lookup_in_table(table SymbolTableId, name string, meaning SymbolFlags) mem.SymbolId {
	if table == nil_symbol_table_id || meaning == 0 {
		return mem.nil_symbol_id
	}
	sym_id := r.bound.lookup_symbol(table, name)
	if sym_id != mem.nil_symbol_id && (r.bound.symbols.get(sym_id).flags & meaning) != 0 {
		return sym_id
	}
	return mem.nil_symbol_id
}

pub fn (r &NameResolver) resolve(location_in mem.NodeId, name string, meaning SymbolFlags) mem.SymbolId {
	if isnil(r.bound) || isnil(r.bound.sf) || location_in == mem.nil_node_id {
		return mem.nil_symbol_id
	}
	sf := r.bound.sf
	mut location := location_in
	mut last_location := mem.nil_node_id

	for location != mem.nil_node_id {
		if name == 'const' && is_const_assertion(sf, location) {
			return mem.nil_symbol_id
		}
		lk := sf.kind(location)
		if (lk == .module_declaration || lk == .enum_declaration)
			&& last_location != mem.nil_node_id && sf.tree.name_of(location) == last_location {
			last_location = location
			location = sf.tree.parent(location)
			continue
		}

		locals := r.bound.locals_of(location)
		if locals != nil_symbol_table_id && !(lk == .source_file && !is_external_module(sf)) {
			res := r.lookup_in_table(locals, name, meaning)
			if res != mem.nil_symbol_id {
				mut use_res := true
				sym := r.bound.symbols.get(res)
				if ast.is_function_like_kind(lk) && last_location != mem.nil_node_id
					&& last_location != sf.tree.body_of(location) {
					if (meaning & sym.flags & sym_type) != 0 && sf.kind(last_location) != .jsdoc {
						lpk := sf.kind(last_location)
						use_res = (sym.flags & sym_type_parameter) != 0
							&& (last_location == sf.tree.type_of(location) || lpk == .parameter
							|| lpk == .type_parameter || lpk == .jsdoc_parameter_tag
							|| lpk == .jsdoc_return_tag)
					}
					if (meaning & sym.flags & sym_variable) != 0 {
						if (sym.flags & sym_function_scoped_variable) != 0 {
							lpk := sf.kind(last_location)
							use_res = lpk == .parameter
								|| (last_location == sf.tree.type_of(location)
								&& is_part_of_parameter_declaration(sf, sym.value_declaration))
						}
					}
				} else if lk == .conditional_type {
					use_res = last_location == sf.tree.get_node_field(location, ast.slot_true_type[..])
				}
				if use_res {
					return res
				}
			}
		}

		match lk {
			.source_file, .module_declaration {
				if lk == .source_file && !r.bound.is_external_or_commonjs_module() {
					// Script source file locals live in globals
				} else {
					mod_sym := r.bound.symbol_of(location)
					if mod_sym != mem.nil_symbol_id {
						mod_exports := r.bound.symbols.get(mod_sym).exports
						if lk == .source_file || (is_ambient_module(sf, location)
							&& !is_global_scope_augmentation(sf, location)) {
							def_sym := r.bound.lookup_symbol(mod_exports, internal_symbol_name_default)
							if def_sym != mem.nil_symbol_id {
								local_sym := get_local_symbol_for_export_default(r.bound, def_sym)
								if local_sym != mem.nil_symbol_id
									&& (r.bound.symbols.get(def_sym).flags & meaning) != 0
									&& r.bound.symbol_name(local_sym) == name {
									return def_sym
								}
							}
						}
						if name != internal_symbol_name_default {
							res := r.lookup_in_table(mod_exports, name, meaning & sym_module_member)
							if res != mem.nil_symbol_id {
								if !(lk == .source_file
									&& r.bound.common_js_module_indicator != mem.nil_node_id
									&& (r.bound.symbols.get(res).flags & sym_type) == 0) {
									return res
								}
							}
						}
					}
				}
			}
			.enum_declaration {
				esym := r.bound.symbol_of(location)
				if esym != mem.nil_symbol_id {
					res := r.lookup_in_table(r.bound.symbols.get(esym).exports, name, meaning & sym_enum_member)
					if res != mem.nil_symbol_id {
						return res
					}
				}
			}
			.class_declaration, .class_expression, .interface_declaration {
				csym := r.bound.symbol_of(location)
				if csym != mem.nil_symbol_id {
					res := r.lookup_in_table(r.bound.symbols.get(csym).members, name, meaning & sym_type)
					if res != mem.nil_symbol_id && is_type_param_declared_in(r.bound, res, location) {
						if last_location != mem.nil_node_id && is_static(sf, last_location) {
							return mem.nil_symbol_id
						}
						return res
					}
				}
				if lk == .class_expression && (meaning & sym_class) != 0 {
					cname := sf.tree.name_of(location)
					if cname != mem.nil_node_id && sf.tree.identifier_text(cname) == name {
						return r.bound.symbol_of(location)
					}
				}
			}
			.function_expression {
				if (meaning & sym_function) != 0 {
					fname := sf.tree.name_of(location)
					if fname != mem.nil_node_id && sf.tree.identifier_text(fname) == name {
						return r.bound.symbol_of(location)
					}
				}
			}
			.infer_type {
				if (meaning & sym_type_parameter) != 0 {
					tp := sf.tree.get_node_field(location, ast.slot_type_parameter[..])
					tp_name := sf.tree.name_of(tp)
					if tp_name != mem.nil_node_id && sf.tree.identifier_text(tp_name) == name {
						return r.bound.symbol_of(tp)
					}
				}
			}
			else {}
		}

		last_location = location
		location = sf.tree.parent(location)
	}

	if r.globals != nil_symbol_table_id {
		return r.lookup_in_table(r.globals, name, meaning | sym_global_lookup)
	}
	return mem.nil_symbol_id
}

fn is_const_assertion(sf &ast.SourceFileData, node mem.NodeId) bool {
	return sf.kind(node) == .as_expression
		&& sf.kind(sf.tree.type_of(node)) == .type_reference
		&& sf.tree.text_of(sf.tree.get_node_field(sf.tree.type_of(node), ast.slot_type_name[..])) == 'const'
}

fn is_type_param_declared_in(bound &BoundFile, sym_id mem.SymbolId, container mem.NodeId) bool {
	for decl in bound.symbols.get(sym_id).declarations {
		if bound.sf.kind(decl) == .type_parameter && bound.sf.tree.parent(decl) == container {
			return true
		}
	}
	return false
}

pub fn get_local_symbol_for_export_default(bound &BoundFile, sym_id mem.SymbolId) mem.SymbolId {
	sym := bound.symbols.get(sym_id)
	if sym.declarations.len == 0
		|| !has_syntactic_modifier(bound.sf, sym.declarations[0], ast.mf_default) {
		return mem.nil_symbol_id
	}
	for decl in sym.declarations {
		local := bound.local_symbol_of(decl)
		if local != mem.nil_symbol_id {
			return local
		}
	}
	return mem.nil_symbol_id
}
