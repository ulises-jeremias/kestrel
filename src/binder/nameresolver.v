module binder

import ast
import math.bits
import mem
import module as mod

// ============================================================================
// NameResolver (binder-level lexical & scope lookup over BoundFile)
// ============================================================================

pub struct NameResolver {
pub:
	bound        &BoundFile = unsafe { nil }
	globals      SymbolTableId
	default_atom mem.AtomId
	global_atom  mem.AtomId
	const_atom   mem.AtomId
}

@[inline]
pub fn new_name_resolver(bound &BoundFile, options mod.CompilerOptions, globals SymbolTableId) NameResolver {
	_ = options
	mut def_a := mem.empty_atom_id
	mut glob_a := mem.empty_atom_id
	mut const_a := mem.empty_atom_id
	if !isnil(bound) {
		if (bound.lazy_init_mask & bf_atoms_cached) != 0 {
			def_a = bound.cached_default_atom
			glob_a = bound.cached_global_atom
			const_a = bound.cached_const_atom
		} else if !isnil(bound.atoms) {
			mut a := unsafe { bound.atoms }
			def_a = a.get(internal_symbol_name_default) or { mem.empty_atom_id }
			glob_a = a.get('global') or { mem.empty_atom_id }
			const_a = a.get('const') or { mem.empty_atom_id }
		}
	}
	return NameResolver{
		bound:        unsafe { bound }
		globals:      globals
		default_atom: def_a
		global_atom:  glob_a
		const_atom:   const_a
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
		|| name == '' {
		return mem.nil_symbol_id
	}
	mut a := unsafe { r.bound.atoms }
	name_atom := a.get(name) or { return mem.nil_symbol_id }
	return r.resolve_atom(location_in, name_atom, meaning)
}

const nr_kind_has_locals = u8(1) << 0
const nr_kind_has_match = u8(1) << 1
const nr_kind_is_func_like = u8(1) << 2
const nr_kind_skip_scope = u8(1) << 3
const nr_kind_is_cond_type = u8(1) << 4

@[inline]
fn is_class_element_kind(k ast.SyntaxKind) bool {
	return k in [.constructor, .property_declaration, .method_declaration, .get_accessor,
		.set_accessor, .index_signature, .class_static_block_declaration, .semicolon_class_element]
}

fn build_nr_scope_kind_table() [ast.syntax_kind_count]u8 {
	mut tbl := [ast.syntax_kind_count]u8{}
	locals_kinds := [
		ast.SyntaxKind.source_file,
		.module_declaration,
		.type_alias_declaration,
		.js_type_alias_declaration,
		.mapped_type,
		.conditional_type,
		.index_signature,
		.block,
		.for_statement,
		.for_in_statement,
		.for_of_statement,
		.case_block,
		.catch_clause,
		.function_declaration,
		.function_expression,
		.arrow_function,
		.method_declaration,
		.method_signature,
		.constructor,
		.get_accessor,
		.set_accessor,
		.call_signature,
		.construct_signature,
		.function_type,
		.constructor_type,
		.class_static_block_declaration,
	]
	for k in locals_kinds {
		tbl[int(k)] |= nr_kind_has_locals
		if ast.is_function_like_kind(k) {
			tbl[int(k)] |= nr_kind_is_func_like
		}
	}
	match_kinds := [
		ast.SyntaxKind.source_file,
		.module_declaration,
		.enum_declaration,
		.class_declaration,
		.class_expression,
		.interface_declaration,
		.function_expression,
		.infer_type,
		.as_expression,
	]
	for k in match_kinds {
		tbl[int(k)] |= nr_kind_has_match
	}
	tbl[int(ast.SyntaxKind.conditional_type)] |= nr_kind_is_cond_type
	tbl[int(ast.SyntaxKind.decorator)] |= nr_kind_skip_scope
	tbl[int(ast.SyntaxKind.export_specifier)] |= nr_kind_skip_scope
	return tbl
}

const nr_scope_flags_by_kind = build_nr_scope_kind_table()

@[direct_array_access; noinline]
fn resolve_atom_match_scope(r &NameResolver, sf &ast.SourceFileData, location mem.NodeId, last_location mem.NodeId, lk ast.SyntaxKind, name_atom mem.AtomId, meaning SymbolFlags, default_atom mem.AtomId, check_default bool) (mem.SymbolId, bool) {
	match lk {
		.source_file, .module_declaration {
			is_sf := lk == .source_file
			if is_sf && !r.bound.is_external_or_commonjs_module() {
				return mem.nil_symbol_id, true
			}
			mod_sym := if is_sf { r.bound.symbol } else { r.bound.symbol_of(location) }
			if mod_sym != mem.nil_symbol_id {
				mod_exports := r.bound.symbols.get(mod_sym).exports
				if mod_exports != nil_symbol_table_id {
					is_glob_aug := !is_sf
						&& is_global_scope_augmentation_atom(sf, location, r.global_atom)
					is_ext_or_ambient_mod := is_sf
						|| ((sf.tree.flags(location) & ast.nf_ambient) != 0 && !is_glob_aug)
					mut skip_export_alias := false
					mut pre_lookup_res := mem.nil_symbol_id
					mut has_pre_lookup := false
					if is_ext_or_ambient_mod {
						if check_default && default_atom != mem.empty_atom_id {
							def_sym := r.bound.symbol_tables.get(mod_exports, default_atom)
							if def_sym != mem.nil_symbol_id
								&& (r.bound.symbols.get(def_sym).flags & meaning) != 0 {
								local_sym := get_local_symbol_for_export_default(r.bound,
									def_sym)
								if local_sym != mem.nil_symbol_id
									&& r.bound.symbols.get(local_sym).name_atom == name_atom {
									return def_sym, true
								}
							}
						}
						if name_atom != default_atom {
							pre_lookup_res = r.bound.symbol_tables.get(mod_exports, name_atom)
							has_pre_lookup = true
							if pre_lookup_res != mem.nil_symbol_id
								&& r.bound.symbols.get(pre_lookup_res).flags == sym_alias {
								dcnt := r.bound.decl_count(pre_lookup_res)
								for di := 0; di < dcnt; di++ {
									dk := sf.kind(r.bound.decl_at(pre_lookup_res, di))
									if dk == .export_specifier || dk == .namespace_export
										|| dk == .namespace_export_declaration {
										skip_export_alias = true
										break
									}
								}
							}
						}
					}
					if !skip_export_alias && (meaning & sym_module_member) != 0
						&& name_atom != default_atom {
						res := if has_pre_lookup {
							pre_lookup_res
						} else {
							r.bound.symbol_tables.get(mod_exports, name_atom)
						}
						if res != mem.nil_symbol_id {
							sym_flags := r.bound.symbols.get(res).flags
							if (sym_flags & meaning & sym_module_member) != 0 {
								if !(is_sf
									&& r.bound.common_js_module_indicator != mem.nil_node_id
									&& (sym_flags & sym_type) == 0) {
									return res, true
								}
							}
							if is_glob_aug {
								return mem.nil_symbol_id, true
							}
						}
					}
				}
			}
			if is_sf {
				return mem.nil_symbol_id, true
			}
		}
		.enum_declaration {
			if (meaning & sym_enum_member) != 0 {
				esym := r.bound.symbol_of(location)
				if esym != mem.nil_symbol_id {
					res := r.lookup_in_table_atom(r.bound.symbols.get(esym).exports, name_atom,
						meaning & sym_enum_member)
					if res != mem.nil_symbol_id {
						return res, true
					}
				}
			}
		}
		.class_declaration, .class_expression, .interface_declaration {
			if (meaning & sym_type) != 0 {
				csym := r.bound.symbol_of(location)
				if csym != mem.nil_symbol_id {
					res := r.lookup_in_table_atom(r.bound.symbols.get(csym).members, name_atom,
						meaning & sym_type)
					if res != mem.nil_symbol_id && is_type_param_declared_in(r.bound, res, location) {
						if last_location != mem.nil_node_id && is_static(sf, last_location) {
							return mem.nil_symbol_id, true
						}
						return res, true
					}
				}
			}
			if lk == .class_expression && (meaning & sym_class) != 0 {
				cname := fast_name_of(sf, location)
				if cname != mem.nil_node_id && sf.kind(cname) == .identifier
					&& fast_ident_atom(sf, cname) == name_atom {
					return r.bound.symbol_of(location), true
				}
			}
		}
		.function_expression {
			if (meaning & sym_function) != 0 {
				fname := fast_name_of(sf, location)
				if fname != mem.nil_node_id && sf.kind(fname) == .identifier
					&& fast_ident_atom(sf, fname) == name_atom {
					return r.bound.symbol_of(location), true
				}
			}
		}
		.infer_type {
			if (meaning & sym_type_parameter) != 0 {
				tp := fast_type_param_of(sf, location)
				tp_name := fast_name_of(sf, tp)
				if tp_name != mem.nil_node_id && sf.kind(tp_name) == .identifier
					&& fast_ident_atom(sf, tp_name) == name_atom {
					return r.bound.symbol_of(tp), true
				}
			}
		}
		else {}
	}
	return mem.nil_symbol_id, false
}

@[direct_array_access; noinline]
fn resolve_atom_hash(r &NameResolver, bound &BoundFile, sf &ast.SourceFileData, words &u32, location_in mem.NodeId, name_atom mem.AtomId, meaning SymbolFlags, default_atom mem.AtomId, const_atom mem.AtomId, check_default bool) mem.SymbolId {
	mut location := location_in
	mut last_location := mem.nil_node_id

	for location != mem.nil_node_id {
		lk := unsafe { ast.SyntaxKind(u16(words[location] & 0xffff)) }
		kidx := int(lk)
		kflags := if _likely_(kidx >= 0 && kidx < ast.syntax_kind_count) {
			nr_scope_flags_by_kind[kidx]
		} else {
			u8(0)
		}
		if kflags == 0 {
			last_location = location
			location = unsafe { mem.NodeId(words[location + 2]) }
			continue
		}
		if kflags == nr_kind_has_locals {
			locals := SymbolTableId(bound.u_locals.get_or_zero(u32(location)))
			if locals != nil_symbol_table_id {
				res := bound.symbol_tables.get(locals, name_atom)
				if res != mem.nil_symbol_id && (bound.symbols.get(res).flags & meaning) != 0 {
					return res
				}
			}
			last_location = location
			location = unsafe { mem.NodeId(words[location + 2]) }
			continue
		}
		if _unlikely_(lk == .as_expression) {
			if name_atom == const_atom && const_atom != mem.empty_atom_id
				&& is_const_assertion_atom(sf, location, const_atom) {
				return mem.nil_symbol_id
			}
			last_location = location
			location = unsafe { mem.NodeId(words[location + 2]) }
			continue
		}
		if (lk == .module_declaration || lk == .enum_declaration)
			&& last_location != mem.nil_node_id && fast_name_of(sf, location) == last_location {
			last_location = location
			location = unsafe { mem.NodeId(words[location + 2]) }
			continue
		}
		if (kflags & nr_kind_has_locals) != 0 {
			is_root_sf := lk == .source_file
			if is_root_sf && !bound.is_external_or_commonjs_module() {
				break
			}
			locals := if is_root_sf {
				bound.locals
			} else {
				SymbolTableId(bound.u_locals.get_or_zero(u32(location)))
			}
			if locals != nil_symbol_table_id {
				res := bound.symbol_tables.get(locals, name_atom)
				if res != mem.nil_symbol_id {
					sym := bound.symbols.get(res)
					if (sym.flags & meaning) != 0 {
						mut use_res := true
						if (kflags & nr_kind_is_func_like) != 0
							&& last_location != mem.nil_node_id
							&& last_location != fast_body_of(sf, location) {
							lpk := unsafe { ast.SyntaxKind(u16(words[last_location] & 0xffff)) }
							if (meaning & sym.flags & sym_type) != 0 && lpk != .jsdoc {
								use_res = (sym.flags & sym_type_parameter) != 0
									&& (last_location == fast_type_of(sf, location)
										|| lpk == .parameter || lpk == .type_parameter
										|| lpk == .jsdoc_parameter_tag
										|| lpk == .jsdoc_return_tag)
							}
							if (meaning & sym.flags & sym_variable) != 0 {
								if (sym.flags & sym_function_scoped_variable) != 0 {
									use_res = lpk == .parameter
										|| (last_location == fast_type_of(sf, location)
											&& is_part_of_parameter_declaration(sf,
												sym.value_decl))
								}
							}
						} else if (kflags & nr_kind_is_cond_type) != 0 {
							use_res = last_location == fast_true_type_of(sf, location)
						}
						if use_res {
							return res
						}
					}
				}
			}
		}
		if (kflags & nr_kind_has_match) != 0 {
			m_res, stop := resolve_atom_match_scope(r, sf, location, last_location, lk,
				name_atom, meaning, default_atom, check_default)
			if stop {
				if m_res != mem.nil_symbol_id {
					return m_res
				}
				break
			}
		}
		if (kflags & nr_kind_skip_scope) != 0 {
			location = nr_skip_scope_step(sf, words, location, last_location, lk)
		}
		last_location = location
		location = unsafe { mem.NodeId(words[location + 2]) }
	}
	if _unlikely_(r.globals != nil_symbol_table_id) {
		return r.lookup_in_table_atom(r.globals, name_atom, meaning | sym_global_lookup)
	}
	return mem.nil_symbol_id
}

@[direct_array_access; inline]
fn nr_skip_scope_step(sf &ast.SourceFileData, words &u32, location_in mem.NodeId, last_location mem.NodeId, lk ast.SyntaxKind) mem.NodeId {
	mut location := location_in
	if lk == .decorator {
		p1 := unsafe { mem.NodeId(words[location + 2]) }
		if p1 != mem.nil_node_id && unsafe { ast.SyntaxKind(u16(words[p1] & 0xffff)) } == .parameter {
			location = p1
		}
		p2 := unsafe { mem.NodeId(words[location + 2]) }
		if p2 != mem.nil_node_id {
			p2k := unsafe { ast.SyntaxKind(u16(words[p2] & 0xffff)) }
			if p2k == .class_declaration || is_class_element_kind(p2k) {
				location = p2
			}
		}
	} else if lk == .export_specifier {
		if last_location != mem.nil_node_id && last_location == fast_prop_name_of(sf, location) {
			named_exps := unsafe { mem.NodeId(words[location + 2]) }
			if named_exps != mem.nil_node_id {
				exp_decl := unsafe { mem.NodeId(words[named_exps + 2]) }
				if exp_decl != mem.nil_node_id && fast_mod_spec_of(sf, exp_decl) != mem.nil_node_id {
					exp_parent := unsafe { mem.NodeId(words[exp_decl + 2]) }
					if exp_parent != mem.nil_node_id {
						location = exp_parent
					}
				}
			}
		}
	}
	return location
}

@[direct_array_access]
pub fn (r &NameResolver) resolve_atom(location_in mem.NodeId, name_atom mem.AtomId, meaning SymbolFlags) mem.SymbolId {
	if _unlikely_(isnil(r.bound) || isnil(r.bound.sf) || location_in == mem.nil_node_id
		|| name_atom == mem.empty_atom_id) {
		return mem.nil_symbol_id
	}
	bound := r.bound
	sf := bound.sf
	words := unsafe { &u32(sf.tree.pool.words.data) }
	default_atom := r.default_atom
	const_atom := r.const_atom
	check_default := (bound.lazy_init_mask & bf_atoms_cached) == 0
		|| (bound.lazy_init_mask & bf_has_default_export) != 0
	if _unlikely_(isnil(bound.u_locals.slots) || bound.u_locals.grow != 0) {
		return resolve_atom_hash(r, bound, sf, words, location_in, name_atom, meaning,
			default_atom, const_atom, check_default)
	}
	rank_ptr := unsafe { &u64(voidptr(bound.u_locals.slots)) }
	rank_cap := bound.u_locals.len
	rank_nwords := (rank_cap + 63) >> 6
	rank_bases := unsafe { &u16(voidptr(&u8(rank_ptr) + (rank_nwords * 8))) }
	rank_vals_off := ((rank_nwords * 10) + 3) & ~u32(3)
	rank_vals := unsafe { &SymbolTableId(voidptr(&u8(rank_ptr) + rank_vals_off)) }
	mut location := location_in
	mut last_location := mem.nil_node_id

	for location != mem.nil_node_id {
		lk := unsafe { ast.SyntaxKind(u16(words[location] & 0xffff)) }
		kidx := int(lk)
		kflags := if _likely_(kidx >= 0 && kidx < ast.syntax_kind_count) {
			nr_scope_flags_by_kind[kidx]
		} else {
			u8(0)
		}
		if kflags == 0 {
			last_location = location
			location = unsafe { mem.NodeId(words[location + 2]) }
			continue
		}
		if kflags != nr_kind_has_locals {
			if _unlikely_(lk == .as_expression) {
				if name_atom == const_atom && const_atom != mem.empty_atom_id
					&& is_const_assertion_atom(sf, location, const_atom) {
					return mem.nil_symbol_id
				}
				last_location = location
				location = unsafe { mem.NodeId(words[location + 2]) }
				continue
			}
			if (lk == .module_declaration || lk == .enum_declaration)
				&& last_location != mem.nil_node_id && fast_name_of(sf, location) == last_location {
				last_location = location
				location = unsafe { mem.NodeId(words[location + 2]) }
				continue
			}
		}

		if (kflags & nr_kind_has_locals) != 0 {
			is_root_sf := lk == .source_file
			mut locals := nil_symbol_table_id
			if is_root_sf {
				if !bound.is_external_or_commonjs_module() {
					break
				}
				locals = bound.locals
			} else {
				uid := unsafe { words[location + 5] }
				if _likely_(uid < rank_cap) {
					w := uid >> 6
					bit := u64(1) << (uid & 63)
					mask := unsafe { rank_ptr[w] }
					if (mask & bit) != 0 {
						idx := u32(unsafe { rank_bases[w] }) + u32(bits.ones_count_64(mask & (bit - 1)))
						locals = unsafe { rank_vals[idx] }
					}
				}
			}
			if locals != nil_symbol_table_id {
				res := bound.symbol_tables.get(locals, name_atom)
				if res != mem.nil_symbol_id {
					sym := bound.symbols.get(res)
					if (sym.flags & meaning) != 0 {
						if kflags == nr_kind_has_locals {
							return res
						}
						mut use_res := true
						if (kflags & nr_kind_is_func_like) != 0
							&& last_location != mem.nil_node_id
							&& last_location != fast_body_of(sf, location) {
							lpk := unsafe { ast.SyntaxKind(u16(words[last_location] & 0xffff)) }
							if (meaning & sym.flags & sym_type) != 0 && lpk != .jsdoc {
								use_res = (sym.flags & sym_type_parameter) != 0
									&& (last_location == fast_type_of(sf, location)
										|| lpk == .parameter || lpk == .type_parameter
										|| lpk == .jsdoc_parameter_tag
										|| lpk == .jsdoc_return_tag)
							}
							if (meaning & sym.flags & sym_variable) != 0 {
								if (sym.flags & sym_function_scoped_variable) != 0 {
									use_res = lpk == .parameter
										|| (last_location == fast_type_of(sf, location)
											&& is_part_of_parameter_declaration(sf,
												sym.value_decl))
								}
							}
						} else if (kflags & nr_kind_is_cond_type) != 0 {
							use_res = last_location == fast_true_type_of(sf, location)
						}
						if use_res {
							return res
						}
					}
				}
			}
			if kflags == nr_kind_has_locals {
				last_location = location
				location = unsafe { mem.NodeId(words[location + 2]) }
				continue
			}
		}

		if (kflags & nr_kind_has_match) != 0 {
			m_res, stop := resolve_atom_match_scope(r, sf, location, last_location, lk,
				name_atom, meaning, default_atom, check_default)
			if stop {
				if m_res != mem.nil_symbol_id {
					return m_res
				}
				break
			}
		}

		if (kflags & nr_kind_skip_scope) != 0 {
			location = nr_skip_scope_step(sf, words, location, last_location, lk)
		}

		last_location = location
		location = unsafe { mem.NodeId(words[location + 2]) }
	}

	if _unlikely_(r.globals != nil_symbol_table_id) {
		return r.lookup_in_table_atom(r.globals, name_atom, meaning | sym_global_lookup)
	}
	return mem.nil_symbol_id
}

@[inline]
fn is_const_assertion_atom(sf &ast.SourceFileData, node mem.NodeId, const_atom mem.AtomId) bool {
	tn := fast_type_of(sf, node)
	if sf.kind(tn) != .type_reference {
		return false
	}
	tname := fast_type_name_of(sf, tn)
	return sf.kind(tname) == .identifier && fast_ident_atom(sf, tname) == const_atom
}

fn is_type_param_declared_in(bound &BoundFile, sym_id mem.SymbolId, container mem.NodeId) bool {
	sym := bound.symbols.get(sym_id)
	if sym.decl_len == 0 {
		return false
	}
	if sym.decl_len == 1 {
		decl := mem.NodeId(sym.decl_start)
		return bound.sf.kind(decl) == .type_parameter && bound.sf.tree.parent(decl) == container
	}
	for decl in bound.symbol_decls(sym_id) {
		if bound.sf.kind(decl) == .type_parameter && bound.sf.tree.parent(decl) == container {
			return true
		}
	}
	return false
}

pub fn get_local_symbol_for_export_default(bound &BoundFile, sym_id mem.SymbolId) mem.SymbolId {
	sym := bound.symbols.get(sym_id)
	if sym.decl_len == 0 {
		return mem.nil_symbol_id
	}
	if sym.decl_len == 1 {
		decl := mem.NodeId(sym.decl_start)
		if !has_syntactic_modifier(bound.sf, decl, ast.mf_default) {
			return mem.nil_symbol_id
		}
		return bound.local_symbol_of(decl)
	}
	decls := bound.symbol_decls(sym_id)
	if !has_syntactic_modifier(bound.sf, decls[0], ast.mf_default) {
		return mem.nil_symbol_id
	}
	for decl in decls {
		local := bound.local_symbol_of(decl)
		if local != mem.nil_symbol_id {
			return local
		}
	}
	return mem.nil_symbol_id
}
