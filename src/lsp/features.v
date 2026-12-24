module lsp

import ast
import binder
import checker
import diag
import fs
import mem
import module as tsmod

// ── AST Position Navigation ───────────────────────────────────────────────────

pub fn trimmed_node_range(sf &ast.SourceFileData, node mem.NodeId) ast.TextRange {
	if node == mem.nil_node_id || isnil(sf) {
		return ast.TextRange{
			pos: 0
			end: 0
		}
	}
	raw_pos := int(sf.pos(node))
	end_pos := int(sf.end(node))
	start := binder.skip_trivia(sf.text, raw_pos)
	eff_start := if start > end_pos { end_pos } else { start }
	return ast.TextRange{
		pos: i32(eff_start)
		end: i32(end_pos)
	}
}

pub fn get_touching_node(sf &ast.SourceFileData, pos int) mem.NodeId {
	if isnil(sf) || sf.root == mem.nil_node_id {
		return mem.nil_node_id
	}
	return find_deepest_touching_node(sf, sf.root, pos)
}

fn find_deepest_touching_node(sf &ast.SourceFileData, node mem.NodeId, pos int) mem.NodeId {
	if node == mem.nil_node_id {
		return mem.nil_node_id
	}
	children := ast.collect_children(&sf.tree, node)
	for child in children {
		tr := trimmed_node_range(sf, child)
		if pos >= int(tr.pos) && pos <= int(tr.end) {
			deeper := find_deepest_touching_node(sf, child, pos)
			if deeper != mem.nil_node_id {
				return deeper
			}
			return child
		}
	}
	return node
}

fn get_touching_property_name(sf &ast.SourceFileData, pos int) mem.NodeId {
	node := get_touching_node(sf, pos)
	if node == mem.nil_node_id {
		return mem.nil_node_id
	}
	// If inside a declaration whose name covers pos, prefer its name node
	k := sf.kind(node)
	if k != .identifier && k != .private_identifier && k != .string_literal {
		name_node := sf.tree.name_of(node)
		if name_node != mem.nil_node_id {
			tr := trimmed_node_range(sf, name_node)
			if pos >= int(tr.pos) && pos <= int(tr.end) {
				return name_node
			}
		}
	}
	return node
}

// ── Diagnostic Conversion ─────────────────────────────────────────────────────

pub fn lsp_severity(cat diag.DiagnosticCategory) int {
	return match cat {
		.error { 1 }
		.warning { 2 }
		.message { 3 }
		.suggestion { 4 }
	}
}

pub fn diagnostic_to_lsp_json(d diag.Diagnostic, sf &ast.SourceFileData, enc PositionEncoding) string {
	rng := if !isnil(sf) {
		span_to_lsp_range(sf.text, &sf.line_map, int(d.start), int(d.start + d.length),
			enc)
	} else {
		LspRange{}
	}
	return json_obj([
		JsonField{'range', rng.to_json()},
		JsonField{'severity', lsp_severity(d.category).str()},
		JsonField{'code', d.code.str()},
		JsonField{'source', json_str(if d.source != '' { d.source } else { 'ts' })},
		JsonField{'message', json_str(d.message)},
	])
}

pub fn diagnostics_list_json(diags []diag.Diagnostic, sf &ast.SourceFileData, enc PositionEncoding) string {
	mut items := []string{cap: diags.len}
	for d in diags {
		items << diagnostic_to_lsp_json(d, sf, enc)
	}
	return json_arr(items)
}

pub fn publish_diagnostics_params_json(uri string, version ?i32, diags []diag.Diagnostic, sf &ast.SourceFileData, enc PositionEncoding) string {
	mut fields := [
		JsonField{'uri', json_str(uri)},
		JsonField{'diagnostics', diagnostics_list_json(diags, sf, enc)},
	]
	if ver := version {
		fields << JsonField{'version', ver.str()}
	}
	return json_obj(fields)
}

pub fn pull_diagnostics_report_json(diags []diag.Diagnostic, sf &ast.SourceFileData, enc PositionEncoding) string {
	return json_obj([
		JsonField{'kind', json_str('full')},
		JsonField{'items', diagnostics_list_json(diags, sf, enc)},
	])
}

// ── Symbol & Type Resolution Helpers ──────────────────────────────────────────

fn resolve_target_node_and_symbol(mut snap Snapshot, file_idx int, node mem.NodeId) (mem.NodeId, checker.GlobalSymbolId, mem.TypeId) {
	sf := snap.prog.files[file_idx]
	if node == mem.nil_node_id || node == sf.root {
		return node, checker.nil_global_symbol_id, mem.nil_type_id
	}
	snap.mu.lock()
	defer {
		snap.mu.unlock()
	}
	prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
	defer {
		snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
	}

	parent := sf.tree.parent(node)
	pk := if parent != mem.nil_node_id { sf.kind(parent) } else { ast.SyntaxKind.unknown }

	// Property access `obj.prop`
	if pk == .property_access_expression && sf.tree.name_of(parent) == node {
		obj_expr := sf.tree.expression_of(parent)
		obj_ty := resolve_expr_type_locked(mut snap, sf, obj_expr)
		pname := sf.tree.text_of(node)
		if pname != '' && obj_ty != mem.nil_type_id {
			atom := unsafe { snap.env.atoms.intern(pname) }
			if prop := snap.chk.get_property_of_type(obj_ty, atom) {
				if prop.symbol != checker.nil_global_symbol_id {
					return node, prop.symbol, prop.prop_type
				}
				return node, checker.nil_global_symbol_id, prop.prop_type
			}
		}
		expr_ty := resolve_expr_type_locked(mut snap, sf, parent)
		return node, checker.nil_global_symbol_id, expr_ty
	}

	// Declaration name -> resolve parent declaration symbol
	mut query_node := node
	if parent != mem.nil_node_id && sf.tree.name_of(parent) == node {
		psym := snap.chk.get_resolved_symbol(parent)
		if psym != checker.nil_global_symbol_id {
			ty := get_symbol_display_type_locked(mut snap, psym, parent)
			return node, psym, ty
		}
		query_node = parent
	}

	mut sym_id := snap.chk.get_resolved_symbol(node)
	if sym_id == checker.nil_global_symbol_id && query_node != node {
		sym_id = snap.chk.get_resolved_symbol(query_node)
	}
	mut ty := mem.nil_type_id
	if sym_id != checker.nil_global_symbol_id {
		ty = get_symbol_display_type_locked(mut snap, sym_id, node)
	}
	// If expression node, check node_types cache or evaluate
	if ty == mem.nil_type_id {
		ty = resolve_expr_type_locked(mut snap, sf, node)
	}
	return node, sym_id, ty
}

fn resolve_expr_type_locked(mut snap Snapshot, sf &ast.SourceFileData, expr mem.NodeId) mem.TypeId {
	if expr == mem.nil_node_id {
		return mem.nil_type_id
	}
	key := (u64(sf.file_id) << 32) | u64(expr)
	if cached := snap.chk.node_types[key] {
		return cached
	}
	if is_expr_syntax_kind(sf.kind(expr)) {
		return snap.chk.check_expression(expr)
	}
	return mem.nil_type_id
}

fn is_expr_syntax_kind(k ast.SyntaxKind) bool {
	return k in [
		.identifier,
		.this_keyword,
		.super_keyword,
		.null_keyword,
		.true_keyword,
		.false_keyword,
		.numeric_literal,
		.big_int_literal,
		.string_literal,
		.no_substitution_template_literal,
		.regular_expression_literal,
		.template_expression,
		.parenthesized_expression,
		.array_literal_expression,
		.object_literal_expression,
		.property_access_expression,
		.element_access_expression,
		.call_expression,
		.new_expression,
		.tagged_template_expression,
		.as_expression,
		.type_assertion_expression,
		.satisfies_expression,
		.non_null_expression,
		.type_of_expression,
		.void_expression,
		.delete_expression,
		.await_expression,
		.yield_expression,
		.prefix_unary_expression,
		.postfix_unary_expression,
		.binary_expression,
		.conditional_expression,
		.arrow_function,
		.function_expression,
		.class_expression,
		.jsx_element,
		.jsx_self_closing_element,
		.jsx_fragment,
		.meta_property,
		.spread_element,
	]
}

fn get_symbol_display_type_locked(mut snap Snapshot, sym_id checker.GlobalSymbolId, node mem.NodeId) mem.TypeId {
	resolved := snap.chk.resolve_alias(sym_id)
	eff := if resolved != checker.nil_global_symbol_id { resolved } else { sym_id }
	sym := snap.env.get_symbol(eff)
	if (sym.flags & (binder.sym_interface | binder.sym_type_alias | binder.sym_type_parameter)) != 0
		&& (sym.flags & binder.sym_value) == 0 {
		return snap.chk.get_declared_type_of_symbol(eff)
	}
	if (sym.flags & binder.sym_class) != 0 {
		sf := snap.chk.sf
		if !isnil(sf) && node != mem.nil_node_id {
			p := sf.tree.parent(node)
			if p != mem.nil_node_id && sf.kind(p) == .type_reference {
				return snap.chk.get_declared_type_of_symbol(eff)
			}
		}
	}
	return snap.chk.get_type_of_symbol(eff)
}

fn format_quick_info_text(mut snap Snapshot, sf &ast.SourceFileData, node mem.NodeId, sym_id checker.GlobalSymbolId, ty mem.TypeId) string {
	snap.mu.lock()
	defer {
		snap.mu.unlock()
	}
	prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
	defer {
		snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
	}

	parent := sf.tree.parent(node)
	pk := if parent != mem.nil_node_id { sf.kind(parent) } else { ast.SyntaxKind.unknown }
	node_txt := sf.tree.text_of(node)

	if pk == .property_access_expression && sf.tree.name_of(parent) == node {
		ty_str := if ty != mem.nil_type_id { snap.chk.type_to_string(ty) } else { 'any' }
		return '(property) ${node_txt}: ${ty_str}'
	}

	if sym_id != checker.nil_global_symbol_id {
		resolved := snap.chk.resolve_alias(sym_id)
		eff := if resolved != checker.nil_global_symbol_id { resolved } else { sym_id }
		sym := snap.env.get_symbol(eff)
		orig_sym := snap.env.get_symbol(sym_id)
		name := if sym.name != '' { sym.name } else { node_txt }
		ty_str := if ty != mem.nil_type_id { snap.chk.type_to_string(ty) } else { 'any' }
		alias_prefix := if (orig_sym.flags & binder.sym_alias) != 0 && eff != sym_id {
			'(alias) '
		} else {
			''
		}
		flags := sym.flags
		if (flags & binder.sym_function) != 0 {
			return '${alias_prefix}function ${name}${format_callable_sig(mut snap, ty)}'
		}
		if (flags & binder.sym_method) != 0 {
			return '${alias_prefix}(method) ${name}${format_callable_sig(mut snap, ty)}'
		}
		if (flags & binder.sym_class) != 0 {
			return '${alias_prefix}class ${name}'
		}
		if (flags & binder.sym_interface) != 0 {
			return '${alias_prefix}interface ${name}'
		}
		if (flags & binder.sym_type_alias) != 0 {
			return '${alias_prefix}type ${name} = ${ty_str}'
		}
		if (flags & binder.sym_enum) != 0 {
			return '${alias_prefix}enum ${name}'
		}
		if (flags & binder.sym_enum_member) != 0 {
			return '${alias_prefix}(enum member) ${name} = ${ty_str}'
		}
		if (flags & binder.sym_property) != 0 {
			return '${alias_prefix}(property) ${name}: ${ty_str}'
		}
		if (flags & binder.sym_type_parameter) != 0 {
			return '(type parameter) ${name}'
		}
		if (flags & binder.sym_module) != 0 {
			return '${alias_prefix}namespace ${name}'
		}
		if (flags & binder.sym_variable) != 0 {
			mut prefix := 'let'
			if sym.value_decl != mem.nil_node_id {
				decl_sf := snap.env.source_file(sym.value_file)
				if !isnil(decl_sf) {
					if decl_sf.kind(decl_sf.tree.parent(sym.value_decl)) == .parameter {
						prefix = '(parameter)'
					} else if decl_sf.kind(sym.value_decl) == .parameter {
						prefix = '(parameter)'
					} else {
						vlist := decl_sf.tree.parent(sym.value_decl)
						if vlist != mem.nil_node_id && (decl_sf.tree.flags(vlist) & ast.nf_const) != 0 {
							prefix = 'const'
						} else if (flags & binder.sym_function_scoped_variable) != 0 {
							prefix = 'var'
						}
					}
				}
			}
			if prefix == '(parameter)' {
				return '(parameter) ${name}: ${ty_str}'
			}
			return '${alias_prefix}${prefix} ${name}: ${ty_str}'
		}
		return '${alias_prefix}${name}: ${ty_str}'
	}

	if ty != mem.nil_type_id {
		return snap.chk.type_to_string(ty)
	}
	return ''
}

fn format_callable_sig(mut snap Snapshot, ty mem.TypeId) string {
	if ty == mem.nil_type_id {
		return '(): any'
	}
	sigs := snap.chk.get_call_signatures_of_type(ty)
	if sigs.len == 0 {
		return ': ${snap.chk.type_to_string(ty)}'
	}
	mat_sid := snap.chk.materialize_signature(sigs[0])
	sig := snap.chk.store.get_sig(mat_sid)
	params := snap.chk.store.sig_param_slice(sig.params_start, sig.params_len)
	mut pstrs := []string{cap: params.len}
	for i, p in params {
		pn := if p.name_atom != mem.empty_atom_id {
			unsafe { snap.env.atoms.text(p.name_atom) }
		} else {
			'arg${i}'
		}
		dots := if p.is_rest { '...' } else { '' }
		opt := if p.is_optional { '?' } else { '' }
		pstrs << '${dots}${pn}${opt}: ${snap.chk.type_to_string(p.param_type)}'
	}
	ret := snap.chk.type_to_string(sig.resolved_ret_type)
	return '(${pstrs.join(', ')}): ${ret}'
}

fn extract_leading_jsdoc(sf &ast.SourceFileData, decl mem.NodeId) string {
	if isnil(sf) || decl == mem.nil_node_id {
		return ''
	}
	mut candidates := [decl]
	p1 := sf.tree.parent(decl)
	if p1 != mem.nil_node_id {
		candidates << p1
		p2 := sf.tree.parent(p1)
		if p2 != mem.nil_node_id {
			candidates << p2
		}
	}
	for cand in candidates {
		raw_pos := int(sf.pos(cand))
		start := binder.skip_trivia(sf.text, raw_pos)
		if start <= raw_pos {
			continue
		}
		trivia := sf.text[raw_pos..start]
		if idx := trivia.last_index('/**') {
			if end_idx := trivia.index_after('*/', idx + 3) {
				body := trivia[idx + 3..end_idx]
				mut lines := []string{}
				for raw_l in body.split('\n') {
					mut s := raw_l.trim_space()
					if s.starts_with('*') {
						s = s[1..].trim_space()
					}
					if s != '' {
						lines << s
					}
				}
				return lines.join('\n')
			}
		}
	}
	return ''
}

// ── 1. Hover ──────────────────────────────────────────────────────────────────

pub enum HoverFormat as u8 {
	plaintext
	markdown
}

pub fn provide_hover_json(mut snap Snapshot, file_path string, pos LspPosition, enc PositionEncoding) string {
	return provide_hover_json_with_format(mut snap, file_path, pos, enc, .plaintext)
}

pub fn provide_hover_json_with_format(mut snap Snapshot, file_path string, pos LspPosition, enc PositionEncoding, fmt HoverFormat) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return 'null'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	offset := lsp_pos_to_offset(sf.text, &sf.line_map, pos, enc)
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return 'null'
	}
	target_node, sym_id, ty := resolve_target_node_and_symbol(mut snap, fidx, node)
	quick := format_quick_info_text(mut snap, sf, target_node, sym_id, ty)
	if quick == '' {
		return 'null'
	}
	mut doc_str := ''
	if sym_id != checker.nil_global_symbol_id {
		snap.mu.lock()
		eff_sym_id := snap.chk.resolve_alias(sym_id)
		snap.mu.unlock()
		sym := snap.env.get_symbol(if eff_sym_id != checker.nil_global_symbol_id {
			eff_sym_id
		} else {
			sym_id
		})
		if sym.value_decl != mem.nil_node_id {
			dsf := snap.env.source_file(sym.value_file)
			doc_str = extract_leading_jsdoc(dsf, sym.value_decl)
		} else if sym.declarations.len > 0 {
			dsf := snap.env.source_file(sym.declarations[0].file_id)
			doc_str = extract_leading_jsdoc(dsf, sym.declarations[0].node)
		}
	}
	kind_str := if fmt == .markdown { 'markdown' } else { 'plaintext' }
	mut content := if fmt == .markdown {
		'```typescript\n${quick}\n```'
	} else {
		quick
	}
	if doc_str != '' {
		content += '\n\n' + doc_str
	}
	rng := text_range_to_lsp_range(sf, trimmed_node_range(sf, target_node), enc)
	return json_obj([
		JsonField{'contents', json_obj([
			JsonField{'kind', json_str(kind_str)},
			JsonField{'value', json_str(content)},
		])},
		JsonField{'range', rng.to_json()},
	])
}

pub fn provide_quick_info_obj_json(mut snap Snapshot, file_path string, offset int, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return 'null'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return 'null'
	}
	target_node, sym_id, ty := resolve_target_node_and_symbol(mut snap, fidx, node)
	quick := format_quick_info_text(mut snap, sf, target_node, sym_id, ty)
	if quick == '' {
		return 'null'
	}
	tr := trimmed_node_range(sf, target_node)
	mut doc_str := ''
	if sym_id != checker.nil_global_symbol_id {
		snap.mu.lock()
		eff_sym_id := snap.chk.resolve_alias(sym_id)
		snap.mu.unlock()
		sym := snap.env.get_symbol(if eff_sym_id != checker.nil_global_symbol_id {
			eff_sym_id
		} else {
			sym_id
		})
		if sym.value_decl != mem.nil_node_id {
			dsf := snap.env.source_file(sym.value_file)
			doc_str = extract_leading_jsdoc(dsf, sym.value_decl)
		} else if sym.declarations.len > 0 {
			dsf := snap.env.source_file(sym.declarations[0].file_id)
			doc_str = extract_leading_jsdoc(dsf, sym.declarations[0].node)
		}
	}
	return json_obj([
		JsonField{'displayString', json_str(quick)},
		JsonField{'documentation', json_str(doc_str)},
		JsonField{'start', tr.pos.str()},
		JsonField{'length', (tr.end - tr.pos).str()},
	])
}

// ── 2. Definition & TypeDefinition ────────────────────────────────────────────

fn find_declaration_locations(mut snap Snapshot, fidx int, offset int, enc PositionEncoding) []LspLocation {
	sf := snap.prog.files[fidx]
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return []LspLocation{}
	}

	// Check if cursor is on an import/export module specifier string literal
	parent := sf.tree.parent(node)
	if sf.kind(node) == .string_literal && parent != mem.nil_node_id {
		pk := sf.kind(parent)
		if pk == .import_declaration || pk == .export_declaration || pk == .external_module_reference {
			spec := sf.tree.literal_text(node)
			target_fid := snap.env.resolve_import_node(sf.file_id, parent, spec)
			if target_fid != mem.nil_file_id {
				tsf := snap.env.source_file(target_fid)
				if !isnil(tsf) {
					return [LspLocation{
						uri:   path_to_uri(tsf.file_name)
						range: LspRange{}
					}]
				}
			}
		}
	}

	target_node, sym_id, _ := resolve_target_node_and_symbol(mut snap, fidx, node)
	mut locs := []LspLocation{}
	if sym_id != checker.nil_global_symbol_id {
		snap.mu.lock()
		resolved := snap.chk.resolve_alias(sym_id)
		snap.mu.unlock()
		eff := if resolved != checker.nil_global_symbol_id { resolved } else { sym_id }
		sym := snap.env.get_symbol(eff)
		for decl in sym.declarations {
			dsf := snap.env.source_file(decl.file_id)
			if isnil(dsf) {
				continue
			}
			mut dnode := decl.node
			dname := dsf.tree.name_of(dnode)
			if dname != mem.nil_node_id {
				dnode = dname
			}
			locs << LspLocation{
				uri:   path_to_uri(dsf.file_name)
				range: text_range_to_lsp_range(dsf, trimmed_node_range(dsf, dnode), enc)
			}
		}
		return locs
	}

	// Property access fallback via ResolvedMembers decl_file / decl_node
	if parent != mem.nil_node_id && sf.kind(parent) == .property_access_expression
		&& sf.tree.name_of(parent) == target_node {
		snap.mu.lock()
		prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
		obj_ty := resolve_expr_type_locked(mut snap, sf, sf.tree.expression_of(parent))
		pname := sf.tree.text_of(target_node)
		if obj_ty != mem.nil_type_id && pname != '' {
			atom := unsafe { snap.env.atoms.intern(pname) }
			if prop := snap.chk.get_property_of_type(obj_ty, atom) {
				pfile := prop.decl_file()
				pnode := snap.chk.store.prop_decl_node(prop)
				if pfile != mem.nil_file_id && pnode != mem.nil_node_id {
					dsf := snap.env.source_file(pfile)
					if !isnil(dsf) {
						mut dnode := pnode
						dname := dsf.tree.name_of(dnode)
						if dname != mem.nil_node_id {
							dnode = dname
						}
						locs << LspLocation{
							uri:   path_to_uri(dsf.file_name)
							range: text_range_to_lsp_range(dsf, trimmed_node_range(dsf, dnode),
								enc)
						}
					}
				}
			}
		}
		snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
		snap.mu.unlock()
	}
	return locs
}

pub fn provide_definition_json(mut snap Snapshot, file_path string, pos LspPosition, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return 'null'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	offset := lsp_pos_to_offset(sf.text, &sf.line_map, pos, enc)
	locs := find_declaration_locations(mut snap, fidx, offset, enc)
	if locs.len == 0 {
		return 'null'
	}
	mut arr := []string{cap: locs.len}
	for l in locs {
		arr << l.to_json()
	}
	return json_arr(arr)
}

pub fn provide_type_definition_json(mut snap Snapshot, file_path string, pos LspPosition, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return 'null'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	offset := lsp_pos_to_offset(sf.text, &sf.line_map, pos, enc)
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return 'null'
	}
	_, _, ty := resolve_target_node_and_symbol(mut snap, fidx, node)
	if ty == mem.nil_type_id {
		return 'null'
	}
	snap.mu.lock()
	d := snap.chk.store.get(ty)
	mut sym_id := d.symbol
	if sym_id == checker.nil_global_symbol_id && d.type0 != mem.nil_type_id {
		sym_id = snap.chk.store.get(d.type0).symbol
	}
	snap.mu.unlock()
	if sym_id == checker.nil_global_symbol_id {
		return 'null'
	}
	sym := snap.env.get_symbol(sym_id)
	mut locs := []LspLocation{}
	for decl in sym.declarations {
		dsf := snap.env.source_file(decl.file_id)
		if isnil(dsf) {
			continue
		}
		mut dnode := decl.node
		dname := dsf.tree.name_of(dnode)
		if dname != mem.nil_node_id {
			dnode = dname
		}
		locs << LspLocation{
			uri:   path_to_uri(dsf.file_name)
			range: text_range_to_lsp_range(dsf, trimmed_node_range(dsf, dnode), enc)
		}
	}
	if locs.len == 0 {
		return 'null'
	}
	mut arr := []string{cap: locs.len}
	for l in locs {
		arr << l.to_json()
	}
	return json_arr(arr)
}

// ── 3. References & Rename ────────────────────────────────────────────────────

struct RefHit {
	file_idx int
	sf       &ast.SourceFileData
	node     mem.NodeId
	is_decl  bool
}

fn find_all_references(mut snap Snapshot, fidx int, offset int, include_decl bool) ([]RefHit, string) {
	sf := snap.prog.files[fidx]
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || node == sf.root {
		return []RefHit{}, ''
	}
	k := sf.kind(node)
	if k != .identifier && k != .private_identifier {
		return []RefHit{}, ''
	}
	target_name := sf.tree.text_of(node)
	_, sym_id, _ := resolve_target_node_and_symbol(mut snap, fidx, node)

	mut canonical_sym := sym_id
	if sym_id != checker.nil_global_symbol_id {
		snap.mu.lock()
		res := snap.chk.resolve_alias(sym_id)
		snap.mu.unlock()
		if res != checker.nil_global_symbol_id {
			canonical_sym = res
		}
	}

	mut hits := []RefHit{}
	mut seen_keys := map[u64]bool{}

	for i, cur_sf in snap.prog.files {
		if cur_sf.is_declaration_file && cur_sf.file_name.contains('lib.') {
			continue
		}
		if !cur_sf.text.contains(target_name) {
			continue
		}
		mut id_nodes := []mem.NodeId{}
		collect_matching_identifiers(&cur_sf.tree, cur_sf.root, target_name, mut id_nodes)
		for cand in id_nodes {
			_, cand_sym, _ := resolve_target_node_and_symbol(mut snap, i, cand)
			mut cand_canon := cand_sym
			if cand_sym != checker.nil_global_symbol_id {
				snap.mu.lock()
				cr := snap.chk.resolve_alias(cand_sym)
				snap.mu.unlock()
				if cr != checker.nil_global_symbol_id {
					cand_canon = cr
				}
			}

			mut matched := false
			if canonical_sym != checker.nil_global_symbol_id {
				if cand_sym == sym_id || cand_sym == canonical_sym || cand_canon == canonical_sym {
					matched = true
				}
			} else if cand_sym == checker.nil_global_symbol_id {
				// Unresolved or property-name match
				cp := cur_sf.tree.parent(cand)
				tp := sf.tree.parent(node)
				if cp != mem.nil_node_id && tp != mem.nil_node_id
					&& cur_sf.kind(cp) == .property_access_expression
					&& sf.kind(tp) == .property_access_expression {
					matched = true
				}
			}
			if !matched {
				continue
			}

			parent := cur_sf.tree.parent(cand)
			is_decl := parent != mem.nil_node_id && cur_sf.tree.name_of(parent) == cand
				&& is_declaration_kind(cur_sf.kind(parent))
			if is_decl && !include_decl {
				continue
			}
			key := (u64(cur_sf.file_id) << 32) | u64(cand)
			if key !in seen_keys {
				seen_keys[key] = true
				hits << RefHit{
					file_idx: i
					sf:       cur_sf
					node:     cand
					is_decl:  is_decl
				}
			}
		}
	}
	return hits, target_name
}

fn collect_matching_identifiers(tree &ast.AstTree, node mem.NodeId, target string, mut out []mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	k := tree.kind(node)
	if (k == .identifier || k == .private_identifier) && tree.text_of(node) == target {
		out << node
		return
	}
	for ch in ast.collect_children(tree, node) {
		collect_matching_identifiers(tree, ch, target, mut out)
	}
}

fn is_declaration_kind(k ast.SyntaxKind) bool {
	return k in [
		.variable_declaration,
		.function_declaration,
		.class_declaration,
		.interface_declaration,
		.type_alias_declaration,
		.enum_declaration,
		.enum_member,
		.parameter,
		.property_declaration,
		.property_signature,
		.method_declaration,
		.method_signature,
		.get_accessor,
		.set_accessor,
		.module_declaration,
		.type_parameter,
		.import_specifier,
		.import_clause,
		.namespace_import,
		.export_specifier,
	]
}

pub fn provide_references_json(mut snap Snapshot, file_path string, pos LspPosition, include_decl bool, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return '[]'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	offset := lsp_pos_to_offset(sf.text, &sf.line_map, pos, enc)
	hits, _ := find_all_references(mut snap, fidx, offset, include_decl)
	mut out := []string{cap: hits.len}
	for h in hits {
		loc := LspLocation{
			uri:   path_to_uri(h.sf.file_name)
			range: text_range_to_lsp_range(h.sf, trimmed_node_range(h.sf, h.node), enc)
		}
		out << loc.to_json()
	}
	return json_arr(out)
}

pub fn provide_prepare_rename_json(mut snap Snapshot, file_path string, pos LspPosition, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return 'null'
	}
	sf := snap.prog.files[fidx]
	offset := lsp_pos_to_offset(sf.text, &sf.line_map, pos, enc)
	node := get_touching_property_name(sf, offset)
	if node == mem.nil_node_id || (sf.kind(node) != .identifier && sf.kind(node) != .private_identifier) {
		return 'null'
	}
	rng := text_range_to_lsp_range(sf, trimmed_node_range(sf, node), enc)
	return json_obj([
		JsonField{'range', rng.to_json()},
		JsonField{'placeholder', json_str(sf.tree.text_of(node))},
	])
}

pub fn provide_rename_json(mut snap Snapshot, file_path string, pos LspPosition, new_name string, enc PositionEncoding) string {
	if new_name == '' {
		return 'null'
	}
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return 'null'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	offset := lsp_pos_to_offset(sf.text, &sf.line_map, pos, enc)
	hits, _ := find_all_references(mut snap, fidx, offset, true)
	if hits.len == 0 {
		return 'null'
	}
	mut edits_by_uri := map[string][]string{}
	for h in hits {
		uri := path_to_uri(h.sf.file_name)
		rng := text_range_to_lsp_range(h.sf, trimmed_node_range(h.sf, h.node), enc)
		edits_by_uri[uri] << json_obj([
			JsonField{'range', rng.to_json()},
			JsonField{'newText', json_str(new_name)},
		])
	}
	mut change_fields := []JsonField{cap: edits_by_uri.len}
	mut uris := edits_by_uri.keys()
	uris.sort()
	for u in uris {
		change_fields << JsonField{u, json_arr(edits_by_uri[u])}
	}
	return json_obj([
		JsonField{'changes', json_obj(change_fields)},
	])
}

// ── 4. Completions & CompletionItem/Resolve ───────────────────────────────────

fn lsp_completion_kind(flags binder.SymbolFlags) int {
	if (flags & binder.sym_method) != 0 {
		return 2 // Method
	}
	if (flags & binder.sym_function) != 0 {
		return 3 // Function
	}
	if (flags & binder.sym_constructor) != 0 {
		return 4 // Constructor
	}
	if (flags & binder.sym_class) != 0 {
		return 7 // Class
	}
	if (flags & binder.sym_interface) != 0 {
		return 8 // Interface
	}
	if (flags & binder.sym_module) != 0 {
		return 9 // Module
	}
	if (flags & binder.sym_property) != 0 {
		return 10 // Property
	}
	if (flags & binder.sym_enum) != 0 {
		return 13 // Enum
	}
	if (flags & binder.sym_enum_member) != 0 {
		return 20 // EnumMember
	}
	if (flags & binder.sym_type_parameter) != 0 {
		return 25 // TypeParameter
	}
	if (flags & binder.sym_type_alias) != 0 {
		return 22 // Struct / type alias
	}
	return 6 // Variable
}

struct CompletionEntry {
	label  string
	kind   int
	detail string
	doc    string
}

pub fn provide_completions_json(mut snap Snapshot, file_path string, pos LspPosition, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return '{"isIncomplete":false,"items":[]}'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	bf := snap.prog.bound_files[fidx]
	offset := lsp_pos_to_offset(sf.text, &sf.line_map, pos, enc)

	mut items := []CompletionEntry{}
	mut seen := map[string]bool{}

	// Check if preceded by `.` (member completion)
	mut cur_off := offset
	mut prefix := ''
	for cur_off > 0 && is_ident_char(sf.text[cur_off - 1]) {
		cur_off--
	}
	prefix = sf.text[cur_off..offset]
	mut dot_pos := cur_off - 1
	for dot_pos >= 0 && (sf.text[dot_pos] == ` ` || sf.text[dot_pos] == `\t`) {
		dot_pos--
	}

	if dot_pos >= 0 && sf.text[dot_pos] == `.` {
		// Resolve expression just before `.`
		mut expr_end := dot_pos
		for expr_end > 0 && (sf.text[expr_end - 1] == ` ` || sf.text[expr_end - 1] == `\t`) {
			expr_end--
		}
		if expr_end > 0 {
			target_node := get_touching_property_name(sf, expr_end - 1)
			mut recv_node := target_node
			if sf.tree.parent(target_node) != mem.nil_node_id
				&& sf.kind(sf.tree.parent(target_node)) == .property_access_expression
				&& sf.tree.name_of(sf.tree.parent(target_node)) == target_node {
				recv_node = sf.tree.parent(target_node)
			}
			_, _, obj_ty := resolve_target_node_and_symbol(mut snap, fidx, recv_node)
			if obj_ty != mem.nil_type_id {
				snap.mu.lock()
				prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
				rm := snap.chk.resolve_structured_type_members(obj_ty)
				for p in snap.chk.store.prop_slice(rm.props_start, rm.props_len) {
					pname := unsafe { snap.env.atoms.text(p.name_atom) }
					if pname == '' || pname in seen || (prefix != '' && !pname.starts_with(prefix)) {
						continue
					}
					seen[pname] = true
					items << CompletionEntry{
						label:  pname
						kind:   if p.is_method() { 2 } else { 10 }
						detail: snap.chk.type_to_string(p.prop_type)
					}
				}
				snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
				snap.mu.unlock()
			}
		}
	} else {
		// Lexical scope walk from touching node up to root
		mut loc := get_touching_node(sf, if offset > 0 { offset - 1 } else { 0 })
		if loc == mem.nil_node_id {
			loc = sf.root
		}
		for loc != mem.nil_node_id {
			tbl := bf.locals_of(loc)
			if tbl != binder.nil_symbol_table_id {
				for sym_id in bf.symbol_tables.values(tbl) {
					name := bf.symbol_display_name(sym_id)
					if name == '' || name.starts_with('\xfe') || name in seen {
						continue
					}
					if prefix != '' && !name.to_lower().starts_with(prefix.to_lower()) {
						continue
					}
					seen[name] = true
					sym := bf.symbols.get(sym_id)
					gid := snap.env.get_global_id(sf.file_id, sym_id)
					mut detail := ''
					if gid != checker.nil_global_symbol_id {
						snap.mu.lock()
						prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
						ty := get_symbol_display_type_locked(mut snap, gid, loc)
						detail = snap.chk.type_to_string(ty)
						snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
						snap.mu.unlock()
					}
					items << CompletionEntry{
						label:  name
						kind:   lsp_completion_kind(sym.flags)
						detail: detail
					}
				}
			}
			loc = sf.tree.parent(loc)
		}

		// File module exports / imports
		if bf.symbol != mem.nil_symbol_id {
			mod_sym := bf.symbols.get(bf.symbol)
			if mod_sym.exports != binder.nil_symbol_table_id {
				for sym_id in bf.symbol_tables.values(mod_sym.exports) {
					name := bf.symbol_display_name(sym_id)
					if name == '' || name == 'default' || name.starts_with('\xfe') || name in seen {
						continue
					}
					if prefix != '' && !name.to_lower().starts_with(prefix.to_lower()) {
						continue
					}
					seen[name] = true
					items << CompletionEntry{
						label: name
						kind:  lsp_completion_kind(bf.symbols.get(sym_id).flags)
					}
				}
			}
		}

		// ProgramEnv globals (non-builtin user globals + core globals)
		for _, gid in snap.env.globals {
			gsym := snap.env.get_symbol(gid)
			name := gsym.name
			if name == '' || name in seen {
				continue
			}
			if prefix != '' && !name.to_lower().starts_with(prefix.to_lower()) {
				continue
			}
			seen[name] = true
			items << CompletionEntry{
				label: name
				kind:  lsp_completion_kind(gsym.flags)
			}
			if items.len >= 200 {
				break
			}
		}

		// Core TypeScript keywords
		keywords := ['const', 'let', 'var', 'function', 'class', 'interface', 'type', 'enum', 'export',
			'import', 'return', 'if', 'else', 'for', 'while', 'switch', 'case', 'break', 'continue',
			'async', 'await', 'new', 'typeof', 'keyof', 'readonly', 'true', 'false', 'null', 'undefined']
		for kw in keywords {
			if kw !in seen && (prefix == '' || kw.starts_with(prefix)) {
				seen[kw] = true
				items << CompletionEntry{
					label: kw
					kind:  14 // Keyword
				}
			}
		}
	}

	mut item_jsons := []string{cap: items.len}
	for it in items {
		mut fields := [
			JsonField{'label', json_str(it.label)},
			JsonField{'kind', it.kind.str()},
		]
		if it.detail != '' {
			fields << JsonField{'detail', json_str(it.detail)}
		}
		if it.doc != '' {
			fields << JsonField{'documentation', json_str(it.doc)}
		}
		fields << JsonField{'data', json_obj([
			JsonField{'file', json_str(file_path)},
			JsonField{'label', json_str(it.label)},
		])}
		item_jsons << json_obj(fields)
	}
	return json_obj([
		JsonField{'isIncomplete', 'false'},
		JsonField{'items', json_arr(item_jsons)},
	])
}

pub fn resolve_completion_item_json(mut snap Snapshot, item tsmod.JsonValue) string {
	if item.kind != .object_kind {
		return 'null'
	}
	mut label := if lv := item.get('label') { lv.as_string() } else { '' }
	mut detail := if dv := item.get('detail') { dv.as_string() } else { '' }
	mut kind := if kv := item.get('kind') { int(kv.num_val) } else { 6 }
	mut doc := ''
	if data := item.get('data') {
		if fp := data.get('file') {
			fidx := snap.file_index(fp.as_string())
			if fidx >= 0 {
				sf := snap.prog.files[fidx]
				bf := snap.prog.bound_files[fidx]
				mut sym_id := bf.lookup_local(sf.root, label)
				if sym_id == mem.nil_symbol_id && bf.symbol != mem.nil_symbol_id {
					sym_id = bf.lookup_export(bf.symbol, label)
				}
				mut gid := if sym_id != mem.nil_symbol_id {
					snap.env.get_global_id(sf.file_id, sym_id)
				} else {
					snap.env.lookup_global(label)
				}
				if gid != checker.nil_global_symbol_id {
					snap.mu.lock()
					prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
					eff_gid := snap.chk.resolve_alias(gid)
					if eff_gid != checker.nil_global_symbol_id {
						gid = eff_gid
					}
					ty := get_symbol_display_type_locked(mut snap, gid, sf.root)
					if detail == '' {
						detail = snap.chk.type_to_string(ty)
					}
					snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
					snap.mu.unlock()
					gsym := snap.env.get_symbol(gid)
					if gsym.value_decl != mem.nil_node_id {
						doc = extract_leading_jsdoc(snap.env.source_file(gsym.value_file),
							gsym.value_decl)
					} else if gsym.declarations.len > 0 {
						doc = extract_leading_jsdoc(snap.env.source_file(gsym.declarations[0].file_id),
							gsym.declarations[0].node)
					}
				}
			}
		}
	}
	mut fields := [
		JsonField{'label', json_str(label)},
		JsonField{'kind', kind.str()},
	]
	if detail != '' {
		fields << JsonField{'detail', json_str(detail)}
	}
	if doc != '' {
		fields << JsonField{'documentation', json_str(doc)}
	}
	return json_obj(fields)
}

fn is_ident_char(c u8) bool {
	return (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`)
		|| c == `_` || c == `$`
}

// ── 5. SignatureHelp ──────────────────────────────────────────────────────────

pub fn provide_signature_help_json(mut snap Snapshot, file_path string, pos LspPosition, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return 'null'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	offset := lsp_pos_to_offset(sf.text, &sf.line_map, pos, enc)
	mut cur := get_touching_node(sf, if offset > 0 { offset - 1 } else { 0 })
	mut call_node := mem.nil_node_id
	for cur != mem.nil_node_id {
		k := sf.kind(cur)
		if k == .call_expression || k == .new_expression {
			call_node = cur
			break
		}
		cur = sf.tree.parent(cur)
	}
	if call_node == mem.nil_node_id {
		return 'null'
	}
	callee := sf.tree.expression_of(call_node)
	if callee == mem.nil_node_id {
		return 'null'
	}
	// Count commas between callee.end and offset to determine activeParameter
	mut active_param := 0
	scan_start := int(sf.end(callee))
	if offset > scan_start {
		mut depth := 0
		for i in scan_start .. offset {
			if i >= sf.text.len {
				break
			}
			ch := sf.text[i]
			if ch == `(` || ch == `[` || ch == `{` {
				depth++
			} else if ch == `)` || ch == `]` || ch == `}` {
				if depth > 0 {
					depth--
				}
			} else if ch == `,` && depth == 1 {
				active_param++
			}
		}
	}

	_, _, callee_ty := resolve_target_node_and_symbol(mut snap, fidx, callee)
	if callee_ty == mem.nil_type_id {
		return 'null'
	}
	snap.mu.lock()
	prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
	sigs := if sf.kind(call_node) == .new_expression {
		snap.chk.get_construct_signatures_of_type(callee_ty)
	} else {
		snap.chk.get_call_signatures_of_type(callee_ty)
	}
	mut sig_jsons := []string{cap: sigs.len}
	callee_name := sf.tree.text_of(callee)
	for sid in sigs {
		mat_sid := snap.chk.materialize_signature(sid)
		sig := snap.chk.store.get_sig(mat_sid)
		params := snap.chk.store.sig_param_slice(sig.params_start, sig.params_len)
		mut p_labels := []string{cap: params.len}
		mut p_jsons := []string{cap: params.len}
		for i, p in params {
			pn := if p.name_atom != mem.empty_atom_id {
				unsafe { snap.env.atoms.text(p.name_atom) }
			} else {
				'arg${i}'
			}
			dots := if p.is_rest { '...' } else { '' }
			opt := if p.is_optional { '?' } else { '' }
			plabel := '${dots}${pn}${opt}: ${snap.chk.type_to_string(p.param_type)}'
			p_labels << plabel
			p_jsons << json_obj([JsonField{'label', json_str(plabel)}])
		}
		ret := snap.chk.type_to_string(sig.resolved_ret_type)
		label := '${callee_name}(${p_labels.join(', ')}): ${ret}'
		sig_jsons << json_obj([
			JsonField{'label', json_str(label)},
			JsonField{'parameters', json_arr(p_jsons)},
		])
	}
	snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
	snap.mu.unlock()

	if sig_jsons.len == 0 {
		return 'null'
	}
	return json_obj([
		JsonField{'signatures', json_arr(sig_jsons)},
		JsonField{'activeSignature', '0'},
		JsonField{'activeParameter', active_param.str()},
	])
}

// ── 6. DocumentSymbol & WorkspaceSymbol ───────────────────────────────────────

fn lsp_symbol_kind(k ast.SyntaxKind) int {
	return match k {
		.function_declaration, .function_expression, .arrow_function { 12 } // Function
		.method_declaration, .method_signature { 6 } // Method
		.class_declaration, .class_expression { 5 } // Class
		.interface_declaration { 11 } // Interface
		.enum_declaration { 10 } // Enum
		.enum_member { 22 } // EnumMember
		.property_declaration, .property_signature { 7 } // Property
		.constructor { 9 } // Constructor
		.module_declaration { 2 } // Module
		.type_alias_declaration { 23 } // Struct / Type
		else { 13 } // Variable
	}
}

pub fn provide_document_symbols_json(mut snap Snapshot, file_path string, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return '[]'
	}
	sf := snap.prog.files[fidx]
	mut out := []string{}
	for st in sf.statement_nodes() {
		collect_doc_symbols(sf, st, enc, mut out)
	}
	return json_arr(out)
}

fn collect_doc_symbols(sf &ast.SourceFileData, node mem.NodeId, enc PositionEncoding, mut out []string) {
	if node == mem.nil_node_id {
		return
	}
	k := sf.kind(node)
	if k == .variable_statement {
		decl_list := sf.tree.get_node_field(node, ast.slot_declaration_list[..])
		if decl_list != mem.nil_node_id {
			for d in sf.tree.list_slice(sf.tree.get_list_field(decl_list, ast.slot_declarations[..])) {
				collect_doc_symbols(sf, d, enc, mut out)
			}
		}
		return
	}
	if !is_declaration_kind(k) {
		return
	}
	name_node := sf.tree.name_of(node)
	name := if name_node != mem.nil_node_id { sf.tree.text_of(name_node) } else { '<anonymous>' }
	if name == '' {
		return
	}
	full_rng := text_range_to_lsp_range(sf, trimmed_node_range(sf, node), enc)
	sel_rng := if name_node != mem.nil_node_id {
		text_range_to_lsp_range(sf, trimmed_node_range(sf, name_node), enc)
	} else {
		full_rng
	}
	mut child_jsons := []string{}
	if k == .class_declaration || k == .interface_declaration || k == .enum_declaration {
		for m in sf.tree.list_slice(sf.tree.members_of(node)) {
			collect_doc_symbols(sf, m, enc, mut child_jsons)
		}
	} else if k == .module_declaration {
		body := sf.tree.body_of(node)
		if body != mem.nil_node_id {
			for st in sf.tree.list_slice(sf.tree.statements_of(body)) {
				collect_doc_symbols(sf, st, enc, mut child_jsons)
			}
		}
	}
	mut fields := [
		JsonField{'name', json_str(name)},
		JsonField{'kind', lsp_symbol_kind(k).str()},
		JsonField{'range', full_rng.to_json()},
		JsonField{'selectionRange', sel_rng.to_json()},
	]
	if child_jsons.len > 0 {
		fields << JsonField{'children', json_arr(child_jsons)}
	}
	out << json_obj(fields)
}

pub fn provide_workspace_symbols_json(mut snap Snapshot, query string, enc PositionEncoding) string {
	q_lower := query.to_lower()
	mut out := []string{}
	for sf in snap.prog.files {
		if sf.is_declaration_file && sf.file_name.contains('lib.') {
			continue
		}
		uri := path_to_uri(sf.file_name)
		for st in sf.statement_nodes() {
			collect_ws_symbols(sf, uri, st, q_lower, enc, mut out)
			if out.len >= 200 {
				return json_arr(out)
			}
		}
	}
	return json_arr(out)
}

fn collect_ws_symbols(sf &ast.SourceFileData, uri string, node mem.NodeId, q_lower string, enc PositionEncoding, mut out []string) {
	if node == mem.nil_node_id || out.len >= 200 {
		return
	}
	k := sf.kind(node)
	if k == .variable_statement {
		decl_list := sf.tree.get_node_field(node, ast.slot_declaration_list[..])
		if decl_list != mem.nil_node_id {
			for d in sf.tree.list_slice(sf.tree.get_list_field(decl_list, ast.slot_declarations[..])) {
				collect_ws_symbols(sf, uri, d, q_lower, enc, mut out)
			}
		}
		return
	}
	if !is_declaration_kind(k) {
		return
	}
	name_node := sf.tree.name_of(node)
	name := if name_node != mem.nil_node_id { sf.tree.text_of(name_node) } else { '' }
	if name != '' && (q_lower == '' || name.to_lower().contains(q_lower)) {
		loc := LspLocation{
			uri:   uri
			range: text_range_to_lsp_range(sf, trimmed_node_range(sf, if name_node != mem.nil_node_id {
				name_node
			} else {
				node
			}), enc)
		}
		out << json_obj([
			JsonField{'name', json_str(name)},
			JsonField{'kind', lsp_symbol_kind(k).str()},
			JsonField{'location', loc.to_json()},
		])
	}
	if k == .class_declaration || k == .interface_declaration || k == .enum_declaration {
		for m in sf.tree.list_slice(sf.tree.members_of(node)) {
			collect_ws_symbols(sf, uri, m, q_lower, enc, mut out)
		}
	}
}

// ── 7. CodeActions (Auto-Import & Organize Imports) ───────────────────────────

pub fn provide_code_actions_json(mut snap Snapshot, file_path string, uri string, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return '[]'
	}
	diags := snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	mut actions := []string{}

	// Auto-import quickfixes for TS2304 ("Cannot find name '...'")
	mut suggested := map[string]bool{}
	for d in diags {
		if d.code != 2304 {
			continue
		}
		missing_name := sf.text[int(d.start)..int(d.start + d.length)]
		if missing_name == '' || missing_name in suggested {
			continue
		}
		for other_idx, osf in snap.prog.files {
			if other_idx == fidx || (osf.is_declaration_file && osf.file_name.contains('lib.')) {
				continue
			}
			obf := snap.prog.bound_files[other_idx]
			if obf.symbol == mem.nil_symbol_id {
				continue
			}
			exp_tbl := obf.symbols.get(obf.symbol).exports
			if obf.lookup_symbol(exp_tbl, missing_name) != mem.nil_symbol_id {
				suggested[missing_name] = true
				rel := fs.get_relative_path_from_file(sf.file_name, osf.file_name, fs.ComparePathsOptions{
					use_case_sensitive_file_names: snap.prog.fsys.use_case_sensitive_file_names()
					current_directory:             snap.current_dir
				})
				mod_spec := fs.remove_file_extension(rel)
				import_line := "import { ${missing_name} } from '${mod_spec}';\n"
				edit := json_obj([
					JsonField{'range', LspRange{}.to_json()},
					JsonField{'newText', json_str(import_line)},
				])
				diag_json := diagnostic_to_lsp_json(d, sf, enc)
				actions << json_obj([
					JsonField{'title', json_str("Import '${missing_name}' from '${mod_spec}'")},
					JsonField{'kind', json_str('quickfix')},
					JsonField{'diagnostics', json_arr([diag_json])},
					JsonField{'edit', json_obj([
						JsonField{'changes', json_obj([
							JsonField{uri, json_arr([edit])},
						])},
					])},
				])
				break
			}
		}
	}
	return json_arr(actions)
}

// ── 8. SemanticTokens/Full ────────────────────────────────────────────────────

pub const semantic_token_types = ['namespace', 'class', 'enum', 'interface', 'struct', 'typeParameter',
	'type', 'parameter', 'variable', 'property', 'enumMember', 'function', 'method', 'keyword']

pub const semantic_token_modifiers = ['declaration', 'readonly', 'static', 'async']

struct SemToken {
	line   int
	char   int
	length int
	ttype  int
	mods   int
}

pub fn provide_semantic_tokens_full_json(mut snap Snapshot, file_path string, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return '{"data":[]}'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	mut tokens := []SemToken{}
	collect_semantic_tokens(mut snap, fidx, sf.root, enc, mut tokens)
	tokens.sort_with_compare(fn (a &SemToken, b &SemToken) int {
		if a.line != b.line {
			return if a.line < b.line { -1 } else { 1 }
		}
		if a.char != b.char {
			return if a.char < b.char { -1 } else { 1 }
		}
		return 0
	})

	mut data := []string{cap: tokens.len * 5}
	mut prev_line := 0
	mut prev_char := 0
	for tok in tokens {
		d_line := tok.line - prev_line
		d_char := if d_line == 0 { tok.char - prev_char } else { tok.char }
		data << d_line.str()
		data << d_char.str()
		data << tok.length.str()
		data << tok.ttype.str()
		data << tok.mods.str()
		prev_line = tok.line
		prev_char = tok.char
	}
	return json_obj([
		JsonField{'data', json_arr(data)},
	])
}

fn collect_semantic_tokens(mut snap Snapshot, fidx int, node mem.NodeId, enc PositionEncoding, mut out []SemToken) {
	if node == mem.nil_node_id {
		return
	}
	sf := snap.prog.files[fidx]
	k := sf.kind(node)
	if k == .identifier {
		_, sym_id, _ := resolve_target_node_and_symbol(mut snap, fidx, node)
		mut ttype := 8 // variable
		mut mods := 0
		parent := sf.tree.parent(node)
		if parent != mem.nil_node_id && sf.tree.name_of(parent) == node && is_declaration_kind(sf.kind(parent)) {
			mods |= 1 // declaration
		}
		if sym_id != checker.nil_global_symbol_id {
			sym := snap.env.get_symbol(sym_id)
			flags := sym.flags
			if (flags & binder.sym_class) != 0 {
				ttype = 1
			} else if (flags & binder.sym_enum) != 0 {
				ttype = 2
			} else if (flags & binder.sym_interface) != 0 {
				ttype = 3
			} else if (flags & binder.sym_type_parameter) != 0 {
				ttype = 5
			} else if (flags & binder.sym_type_alias) != 0 {
				ttype = 6
			} else if (flags & binder.sym_function) != 0 {
				ttype = 11
			} else if (flags & binder.sym_method) != 0 {
				ttype = 12
			} else if (flags & binder.sym_property) != 0 {
				ttype = 9
			} else if (flags & binder.sym_enum_member) != 0 {
				ttype = 10
			} else if (flags & binder.sym_module) != 0 {
				ttype = 0
			}
		} else if parent != mem.nil_node_id && sf.kind(parent) == .property_access_expression
			&& sf.tree.name_of(parent) == node {
			ttype = 9
		}
		tr := trimmed_node_range(sf, node)
		if tr.end > tr.pos {
			sp := offset_to_lsp_pos(sf.text, &sf.line_map, int(tr.pos), enc)
			ep := offset_to_lsp_pos(sf.text, &sf.line_map, int(tr.end), enc)
			if sp.line == ep.line && ep.character > sp.character {
				out << SemToken{
					line:   sp.line
					char:   sp.character
					length: ep.character - sp.character
					ttype:  ttype
					mods:   mods
				}
			}
		}
		return
	}
	for ch in ast.collect_children(&sf.tree, node) {
		collect_semantic_tokens(mut snap, fidx, ch, enc, mut out)
	}
}

// ── 9. InlayHints ─────────────────────────────────────────────────────────────

pub fn provide_inlay_hints_json(mut snap Snapshot, file_path string, rng LspRange, enc PositionEncoding) string {
	fidx := snap.file_index(file_path)
	if fidx < 0 {
		return '[]'
	}
	snap.ensure_file_checked(fidx)
	sf := snap.prog.files[fidx]
	start_off := lsp_pos_to_offset(sf.text, &sf.line_map, rng.start, enc)
	end_off := lsp_pos_to_offset(sf.text, &sf.line_map, rng.end, enc)
	mut hints := []string{}
	collect_inlay_hints(mut snap, fidx, sf.root, start_off, end_off, enc, mut hints)
	return json_arr(hints)
}

fn collect_inlay_hints(mut snap Snapshot, fidx int, node mem.NodeId, start_off int, end_off int, enc PositionEncoding, mut out []string) {
	if node == mem.nil_node_id {
		return
	}
	sf := snap.prog.files[fidx]
	npos := int(sf.pos(node))
	nend := int(sf.end(node))
	if nend < start_off || npos > end_off {
		return
	}
	k := sf.kind(node)
	if k == .call_expression || k == .new_expression {
		callee := sf.tree.expression_of(node)
		args := sf.tree.list_slice(sf.tree.arguments_of(node))
		if callee != mem.nil_node_id && args.len > 0 {
			_, _, callee_ty := resolve_target_node_and_symbol(mut snap, fidx, callee)
			if callee_ty != mem.nil_type_id {
				snap.mu.lock()
				prev_sf, prev_bf, prev_idx := snap.chk.enter_file(sf.file_id)
				sigs := if k == .new_expression {
					snap.chk.get_construct_signatures_of_type(callee_ty)
				} else {
					snap.chk.get_call_signatures_of_type(callee_ty)
				}
				if sigs.len > 0 {
					mat_sid := snap.chk.materialize_signature(sigs[0])
					sig := snap.chk.store.get_sig(mat_sid)
					params := snap.chk.store.sig_param_slice(sig.params_start, sig.params_len)
					for i, arg in args {
						if i >= params.len {
							break
						}
						pn := if params[i].name_atom != mem.empty_atom_id {
							unsafe { snap.env.atoms.text(params[i].name_atom) }
						} else {
							''
						}
						if pn != '' && sf.kind(arg) != .identifier {
							ar := trimmed_node_range(sf, arg)
							lp := offset_to_lsp_pos(sf.text, &sf.line_map, int(ar.pos),
								enc)
							out << json_obj([
								JsonField{'position', lp.to_json()},
								JsonField{'label', json_str('${pn}:')},
								JsonField{'kind', '2'},
								JsonField{'paddingRight', 'true'},
							])
						}
					}
				}
				snap.chk.restore_file(prev_sf, prev_bf, prev_idx)
				snap.mu.unlock()
			}
		}
	}
	for ch in ast.collect_children(&sf.tree, node) {
		collect_inlay_hints(mut snap, fidx, ch, start_off, end_off, enc, mut out)
	}
}
