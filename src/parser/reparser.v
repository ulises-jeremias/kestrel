module parser

import ast
import mem

// ── JS / JSDoc Reparsing (tsconfig/JS-in-TS support) ──────────────────────────

// reparse_node_with_jsdoc checks JSDoc tags attached to a JS statement/declaration
// and synthesizes JS-mode AST nodes (@typedef -> JsTypeAliasDeclaration,
// @import -> JsImportDeclaration) when appropriate, matching TS7 parser/reparser.go.
fn (mut p Parser) reparse_node_with_jsdoc(host mem.NodeId, jsdoc_nodes []mem.NodeId) mem.NodeId {
	if !p.is_js() || jsdoc_nodes.len == 0 {
		return host
	}
	for jd in jsdoc_nodes {
		tags := p.tree.get_list_field_row(jd, &ast.slot_tags)
		for tag in p.tree.list_slice(tags) {
			tk := p.tree.kind(tag)
			if tk == .jsdoc_typedef_tag {
				name := p.tree.get_node_field_row(tag, &ast.slot_name)
				type_expr := p.tree.get_node_field_row(tag, &ast.slot_type_expression)
				inner_type := if type_expr != mem.nil_node_id {
					p.tree.get_node_field_row(type_expr, &ast.slot_type)
				} else {
					mem.nil_node_id
				}
				tpos := p.tree.pos(tag)
				tend := p.tree.end(tag)
				if name != mem.nil_node_id && inner_type != mem.nil_node_id {
					ta := p.factory.alloc(.js_type_alias_declaration, ast.nb_none,
						ast.nf_reparsed | ast.nf_java_script_file, tpos, tend)
					p.tree.set_field_row(ta, &ast.slot_name, u32(name))
					p.tree.set_field_row(ta, &ast.slot_type, u32(inner_type))
					p.jsdoc_cache[u32(ta)] = jsdoc_nodes.clone()
					p.tree.add_flags(ta, ast.nf_has_jsdoc)
				}
			} else if tk == .jsdoc_import_tag {
				clause := p.tree.get_node_field_row(tag, &ast.slot_import_clause)
				mod_spec := p.tree.get_node_field_row(tag, &ast.slot_module_specifier)
				attrs := p.tree.get_node_field_row(tag, &ast.slot_attributes)
				tpos := p.tree.pos(tag)
				tend := p.tree.end(tag)
				if mod_spec != mem.nil_node_id {
					ji := p.factory.alloc(.js_import_declaration, ast.nb_none,
						ast.nf_reparsed | ast.nf_java_script_file, tpos, tend)
					p.tree.set_field_row(ji, &ast.slot_import_clause, u32(clause))
					p.tree.set_field_row(ji, &ast.slot_module_specifier, u32(mod_spec))
					p.tree.set_field_row(ji, &ast.slot_attributes, u32(attrs))
					p.jsdoc_cache[u32(ji)] = jsdoc_nodes.clone()
					p.tree.add_flags(ji, ast.nf_has_jsdoc)
				}
			}
		}
	}
	return host
}
