module binder

import ast
import mem
import module as mod

// ============================================================================
// NameResolver (binder-level lexical & scope lookup over BoundFile)
// ============================================================================

pub struct NameResolver {
pub:
	bound   &BoundFile = unsafe { nil }
	options mod.CompilerOptions
	globals SymbolTableId
}

pub fn new_name_resolver(bound &BoundFile, options mod.CompilerOptions, globals SymbolTableId) NameResolver {
	return NameResolver{
		bound:   unsafe { bound }
		options: options
		globals: globals
	}
}

@[inline]
pub fn (r &NameResolver) lookup_in_table_atom(table SymbolTableId, name_atom mem.AtomId, meaning SymbolFlags) mem.SymbolId {
	if _unlikely_(table == nil_symbol_table_id || name_atom == mem.empty_atom_id || meaning == 0) {
		return mem.nil_symbol_id
	}
	sym_id := r.bound.symbol_tables.get(table, name_atom)
	if sym_id != mem.nil_symbol_id && (r.bound.symbols.get(sym_id).flags & meaning) != 0 {
		return sym_id
	}
	return mem.nil_symbol_id
}

pub fn (r &NameResolver) lookup_in_table(table SymbolTableId, name string, meaning SymbolFlags) mem.SymbolId {
	if table == nil_symbol_table_id || meaning == 0 || isnil(r.bound) || isnil(r.bound.atoms) {
		return mem.nil_symbol_id
	}
	mut a := unsafe { r.bound.atoms }
	if atom := a.get(name) {
		return r.lookup_in_table_atom(table, atom, meaning)
	}
	return mem.nil_symbol_id
}

pub fn (r &NameResolver) resolve(location_in mem.NodeId, name string, meaning SymbolFlags) mem.SymbolId {
	if isnil(r.bound) || isnil(r.bound.sf) || isnil(r.bound.atoms) || location_in == mem.nil_node_id
		|| name.len == 0 {
		return mem.nil_symbol_id
	}
	mut a := unsafe { r.bound.atoms }
	name_atom := a.get(name) or { return mem.nil_symbol_id }
	return r.resolve_atom(location_in, name_atom, meaning)
}

pub fn (r &NameResolver) resolve_atom(location_in mem.NodeId, name_atom mem.AtomId, meaning SymbolFlags) mem.SymbolId {
	if isnil(r.bound) || isnil(r.bound.sf) || location_in == mem.nil_node_id
		|| name_atom == mem.empty_atom_id {
		return mem.nil_symbol_id
	}
	sf := r.bound.sf
	mut const_atom_checked := false
	mut const_atom := mem.empty_atom_id
	mut mod_atoms_checked := false
	mut default_atom := mem.empty_atom_id
	mut global_atom := mem.empty_atom_id
	mut location := location_in
	mut last_location := mem.nil_node_id

	for location != mem.nil_node_id {
		lk := sf.kind(location)
		if _unlikely_(lk == .as_expression) {
			if !const_atom_checked {
				const_atom_checked = true
				if !isnil(r.bound.atoms) {
					mut a := unsafe { r.bound.atoms }
					const_atom = a.get('const') or { mem.empty_atom_id }
				}
			}
			if name_atom == const_atom && const_atom != mem.empty_atom_id
				&& is_const_assertion_atom(sf, location, const_atom) {
				return mem.nil_symbol_id
			}
		}
		if (lk == .module_declaration || lk == .enum_declaration)
			&& last_location != mem.nil_node_id && fast_name_of(sf, location) == last_location {
			last_location = location
			location = sf.tree.parent(location)
			continue
		}

		locals := r.bound.locals_of(location)
		if locals != nil_symbol_table_id && !(lk == .source_file && !r.bound.is_external_module()) {
			res := r.lookup_in_table_atom(locals, name_atom, meaning)
			if res != mem.nil_symbol_id {
				mut use_res := true
				sym := r.bound.symbols.get(res)
				if ast.is_function_like_kind(lk) && last_location != mem.nil_node_id
					&& last_location != fast_body_of(sf, location) {
					if (meaning & sym.flags & sym_type) != 0 && sf.kind(last_location) != .jsdoc {
						lpk := sf.kind(last_location)
						use_res = (sym.flags & sym_type_parameter) != 0
							&& (last_location == fast_type_of(sf, location) || lpk == .parameter
								|| lpk == .type_parameter || lpk == .jsdoc_parameter_tag
								|| lpk == .jsdoc_return_tag)
					}
					if (meaning & sym.flags & sym_variable) != 0 {
						if (sym.flags & sym_function_scoped_variable) != 0 {
							lpk := sf.kind(last_location)
							use_res = lpk == .parameter
								|| (last_location == fast_type_of(sf, location)
									&& is_part_of_parameter_declaration(sf, sym.value_declaration))
						}
					}
				} else if lk == .conditional_type {
					use_res = last_location == fast_true_type_of(sf, location)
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
						if !mod_atoms_checked {
							mod_atoms_checked = true
							if !isnil(r.bound.atoms) {
								mut a := unsafe { r.bound.atoms }
								default_atom = a.get(internal_symbol_name_default) or { mem.empty_atom_id }
								global_atom = a.get('global') or { mem.empty_atom_id }
							}
						}
						mod_exports := r.bound.symbols.get(mod_sym).exports
						if default_atom != mem.empty_atom_id && (lk == .source_file
							|| (is_ambient_module_atom(sf, location, global_atom)
								&& !is_global_scope_augmentation_atom(sf, location, global_atom))) {
							def_sym := r.bound.symbol_tables.get(mod_exports, default_atom)
							if def_sym != mem.nil_symbol_id {
								local_sym := get_local_symbol_for_export_default(r.bound, def_sym)
								if local_sym != mem.nil_symbol_id
									&& (r.bound.symbols.get(def_sym).flags & meaning) != 0
									&& r.bound.symbols.get(local_sym).name_atom == name_atom {
									return def_sym
								}
							}
						}
						if name_atom != default_atom {
							res := r.lookup_in_table_atom(mod_exports, name_atom, meaning & sym_module_member)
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
					res := r.lookup_in_table_atom(r.bound.symbols.get(esym).exports, name_atom,
						meaning & sym_enum_member)
					if res != mem.nil_symbol_id {
						return res
					}
				}
			}
			.class_declaration, .class_expression, .interface_declaration {
				csym := r.bound.symbol_of(location)
				if csym != mem.nil_symbol_id {
					res := r.lookup_in_table_atom(r.bound.symbols.get(csym).members, name_atom,
						meaning & sym_type)
					if res != mem.nil_symbol_id && is_type_param_declared_in(r.bound, res, location) {
						if last_location != mem.nil_node_id && is_static(sf, last_location) {
							return mem.nil_symbol_id
						}
						return res
					}
				}
				if lk == .class_expression && (meaning & sym_class) != 0 {
					cname := fast_name_of(sf, location)
					if cname != mem.nil_node_id && sf.kind(cname) == .identifier
						&& fast_ident_atom(sf, cname) == name_atom {
						return r.bound.symbol_of(location)
					}
				}
			}
			.function_expression {
				if (meaning & sym_function) != 0 {
					fname := fast_name_of(sf, location)
					if fname != mem.nil_node_id && sf.kind(fname) == .identifier
						&& fast_ident_atom(sf, fname) == name_atom {
						return r.bound.symbol_of(location)
					}
				}
			}
			.infer_type {
				if (meaning & sym_type_parameter) != 0 {
					tp := fast_type_param_of(sf, location)
					tp_name := fast_name_of(sf, tp)
					if tp_name != mem.nil_node_id && sf.kind(tp_name) == .identifier
						&& fast_ident_atom(sf, tp_name) == name_atom {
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
		return r.lookup_in_table_atom(r.globals, name_atom, meaning | sym_global_lookup)
	}
	return mem.nil_symbol_id
}

@[inline]
fn is_const_assertion_atom(sf &ast.SourceFileData, node mem.NodeId, const_atom mem.AtomId) bool {
	if sf.kind(node) != .as_expression {
		return false
	}
	tn := fast_type_of(sf, node)
	if sf.kind(tn) != .type_reference {
		return false
	}
	tname := fast_type_name_of(sf, tn)
	return sf.kind(tname) == .identifier && fast_ident_atom(sf, tname) == const_atom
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
