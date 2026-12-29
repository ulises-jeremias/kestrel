module emit

import ast
import mem
import module as tsmod
import strings

struct JsxTransformer {
pub mut:
	ctx               &EmitContext = unsafe { nil }
	f                 EmitNodeFactory
	resolver          EmitResolver
	opts              TransformOptions
	mode              tsmod.JsxEmit
	factory_expr_str  string
	fragment_expr_str string
	import_source     string
	used_jsx          bool
	used_jsxs         bool
	used_jsxdev       bool
	used_fragment     bool
}

// transform_jsx implements the emit transform jsx operation.
pub fn transform_jsx(mut ctx EmitContext, root mem.NodeId, resolver EmitResolver, opts TransformOptions) mem.NodeId {
	if opts.jsx == .none_ {
		return root
	}
	mut factory_str := opts.compiler_options.jsx_factory
	if factory_str.len == 0 {
		factory_str = resolver.get_jsx_factory_entity(root)
	}
	if factory_str.len == 0 {
		factory_str = 'React.createElement'
	}
	mut frag_str := opts.compiler_options.jsx_fragment_factory
	if frag_str.len == 0 {
		frag_str = resolver.get_jsx_fragment_factory_entity(root)
	}
	if frag_str.len == 0 {
		frag_str = 'React.Fragment'
	}
	mut imp_src := opts.compiler_options.jsx_import_source
	if imp_src.len == 0 {
		imp_src = 'react'
	}
	mut t := JsxTransformer{
		ctx:               unsafe { ctx }
		f:                 new_emit_node_factory(ctx)
		resolver:          resolver
		opts:              opts
		mode:              opts.jsx
		factory_expr_str:  factory_str
		fragment_expr_str: frag_str
		import_source:     imp_src
	}
	return t.visit_source_file(root)
}

fn visit_jsx_node_cb(state voidptr, id mem.NodeId) mem.NodeId {
	mut t := unsafe { &JsxTransformer(state) }
	return t.visit(id)
}

fn (mut t JsxTransformer) visit_source_file(sf_node mem.NodeId) mem.NodeId {
	stmts := t.ctx.statements_of(sf_node)
	new_stmts := visit_node_list_ctx(mut t.ctx, stmts, unsafe { voidptr(&t) }, visit_jsx_node_cb)
	mut final_stmts := new_stmts
	// Inject automatic JSX runtime imports for react-jsx / react-jsxdev
	if (t.mode == .react_jsx || t.mode == .react_jsxdev)
		&& (t.used_jsx || t.used_jsxs || t.used_jsxdev || t.used_fragment) {
		mut specs := []mem.NodeId{}
		if t.used_jsx {
			specs << t.f.new_import_specifier(false, t.f.new_identifier('jsx'), t.f.new_identifier('_jsx'))
		}
		if t.used_jsxs {
			specs << t.f.new_import_specifier(false, t.f.new_identifier('jsxs'), t.f.new_identifier('_jsxs'))
		}
		if t.used_jsxdev {
			specs << t.f.new_import_specifier(false, t.f.new_identifier('jsxDEV'), t.f.new_identifier('_jsxDEV'))
		}
		if t.used_fragment {
			specs << t.f.new_import_specifier(false, t.f.new_identifier('Fragment'),
				t.f.new_identifier('_Fragment'))
		}
		runtime_pkg := if t.mode == .react_jsxdev {
			'${t.import_source}/jsx-dev-runtime'
		} else {
			'${t.import_source}/jsx-runtime'
		}
		named := t.f.new_named_imports(t.f.new_node_list(specs))
		clause := t.f.new_import_clause(.unknown, mem.nil_node_id, named)
		imp := t.f.new_import_declaration(mem.nil_node_list_id, clause, t.f.new_string_literal(runtime_pkg,
			false), mem.nil_node_id)
		items := t.ctx.list_slice(new_stmts)
		mut prepended := []mem.NodeId{cap: items.len + 1}
		prepended << imp
		for item in items {
			prepended << item
		}
		final_stmts = t.f.new_node_list(prepended)
	}
	if final_stmts == stmts {
		return sf_node
	}
	eof := t.ctx.get_node_field_row(sf_node, &ast.slot_end_of_file_token)
	res := t.f.new_source_file(final_stmts, eof)
	t.ctx.set_original(res, sf_node)
	return res
}

fn (mut t JsxTransformer) visit(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return node
	}
	k := t.ctx.kind(node)
	if t.mode == .preserve || t.mode == .react_native {
		match k {
			.jsx_self_closing_element {
				targs := t.ctx.type_arguments_of(node)
				attrs := t.visit(t.ctx.get_node_field_row(node, &ast.slot_attributes))
				if targs <= mem.empty_node_list_id
					&& attrs == t.ctx.get_node_field_row(node, &ast.slot_attributes) {
					return node
				}
				res := t.f.alloc(.jsx_self_closing_element, ast.nb_none, ast.nf_none)
				t.f.set_field_row(res, &ast.slot_tag_name, u32(t.ctx.get_node_field_row(node,
					&ast.slot_tag_name)))
				t.f.set_field_row(res, &ast.slot_type_arguments, u32(mem.nil_node_list_id))
				t.f.set_field_row(res, &ast.slot_attributes, u32(attrs))
				t.ctx.set_original(res, node)
				return res
			}
			.jsx_opening_element {
				targs := t.ctx.type_arguments_of(node)
				attrs := t.visit(t.ctx.get_node_field_row(node, &ast.slot_attributes))
				if targs <= mem.empty_node_list_id
					&& attrs == t.ctx.get_node_field_row(node, &ast.slot_attributes) {
					return node
				}
				res := t.f.alloc(.jsx_opening_element, ast.nb_none, ast.nf_none)
				t.f.set_field_row(res, &ast.slot_tag_name, u32(t.ctx.get_node_field_row(node,
					&ast.slot_tag_name)))
				t.f.set_field_row(res, &ast.slot_type_arguments, u32(mem.nil_node_list_id))
				t.f.set_field_row(res, &ast.slot_attributes, u32(attrs))
				t.ctx.set_original(res, node)
				return res
			}
			else {
				return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_jsx_node_cb)
			}
		}
	}

	match k {
		.jsx_element {
			opening := t.ctx.get_node_field_row(node, &ast.slot_opening_element)
			tname := t.ctx.get_node_field_row(opening, &ast.slot_tag_name)
			attrs := t.ctx.get_node_field_row(opening, &ast.slot_attributes)
			children := t.ctx.get_list_field_row(node, &ast.slot_children)
			res := t.lower_jsx_call(tname, attrs, children, false)
			t.ctx.set_original(res, node)
			return res
		}
		.jsx_self_closing_element {
			tname := t.ctx.get_node_field_row(node, &ast.slot_tag_name)
			attrs := t.ctx.get_node_field_row(node, &ast.slot_attributes)
			res := t.lower_jsx_call(tname, attrs, mem.empty_node_list_id, false)
			t.ctx.set_original(res, node)
			return res
		}
		.jsx_fragment {
			children := t.ctx.get_list_field_row(node, &ast.slot_children)
			res := t.lower_jsx_call(mem.nil_node_id, mem.nil_node_id, children, true)
			t.ctx.set_original(res, node)
			return res
		}
		else {
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_jsx_node_cb)
		}
	}
}

fn (mut t JsxTransformer) lower_jsx_call(tag_node mem.NodeId, attrs_node mem.NodeId, children_list mem.NodeListId, is_fragment bool) mem.NodeId {
	tag_expr := if is_fragment {
		if t.mode == .react_jsx || t.mode == .react_jsxdev {
			t.used_fragment = true
			t.f.new_identifier('_Fragment')
		} else {
			t.dotted_name_to_expr(t.fragment_expr_str)
		}
	} else {
		t.transform_jsx_tag_name(tag_node)
	}

	child_exprs := t.transform_jsx_children(children_list)

	if t.mode == .react_jsx || t.mode == .react_jsxdev {
		// Separate `key` from props, inject `children` into props
		props_obj, key_expr := t.build_jsx_props_object(attrs_node, child_exprs, true)
		mut args := []mem.NodeId{}
		args << tag_expr
		args << props_obj
		if key_expr != mem.nil_node_id {
			args << key_expr
		}
		callee_name := if t.mode == .react_jsxdev {
			t.used_jsxdev = true
			'_jsxDEV'
		} else if child_exprs.len > 1 {
			t.used_jsxs = true
			'_jsxs'
		} else {
			t.used_jsx = true
			'_jsx'
		}
		return t.f.new_call_expression(t.f.new_identifier(callee_name), mem.nil_node_id,
			mem.nil_node_list_id, t.f.new_node_list(args))
	}

	// Classic React.createElement(tag, props, ...children)
	props_expr, _ := t.build_jsx_props_object(attrs_node, []mem.NodeId{}, false)
	mut args := []mem.NodeId{cap: 2 + child_exprs.len}
	args << tag_expr
	args << props_expr
	for ch in child_exprs {
		args << ch
	}
	callee := t.dotted_name_to_expr(t.factory_expr_str)
	return t.f.new_call_expression(callee, mem.nil_node_id, mem.nil_node_list_id,
		t.f.new_node_list(args))
}

fn (mut t JsxTransformer) transform_jsx_tag_name(tag_node mem.NodeId) mem.NodeId {
	if tag_node == mem.nil_node_id {
		return t.f.new_token(.null_keyword)
	}
	k := t.ctx.kind(tag_node)
	if k == .identifier {
		name := t.ctx.text_of(tag_node)
		// Intrinsic HTML/SVG tag starts with lowercase ASCII letter -> string literal
		if name.len > 0 && name[0] >= `a` && name[0] <= `z` {
			return t.f.new_string_literal(name, false)
		}
		return tag_node
	}
	if k == .jsx_namespaced_name {
		ns := t.ctx.text_of(t.ctx.get_node_field_row(tag_node, &ast.slot_namespace))
		nm := t.ctx.text_of(t.ctx.name_of(tag_node))
		return t.f.new_string_literal('${ns}:${nm}', false)
	}
	return tag_node
}

fn (mut t JsxTransformer) build_jsx_props_object(attrs_node mem.NodeId, child_exprs []mem.NodeId, include_children bool) (mem.NodeId, mem.NodeId) {
	mut props := []mem.NodeId{}
	mut key_expr := mem.nil_node_id

	if attrs_node != mem.nil_node_id {
		attr_list := t.ctx.list_slice(t.ctx.properties_of(attrs_node))
		for attr in attr_list {
			ak := t.ctx.kind(attr)
			if ak == .jsx_spread_attribute {
				expr := t.visit(t.ctx.expression_of(attr))
				props << t.f.new_spread_assignment(expr)
				continue
			}
			if ak == .jsx_attribute {
				name_node := t.ctx.name_of(attr)
				attr_name := if t.ctx.kind(name_node) == .jsx_namespaced_name {
					ns := t.ctx.text_of(t.ctx.get_node_field_row(name_node, &ast.slot_namespace))
					nm := t.ctx.text_of(t.ctx.name_of(name_node))
					'${ns}:${nm}'
				} else {
					t.ctx.text_of(name_node)
				}
				init := t.ctx.initializer_of(attr)
				val_expr := if init == mem.nil_node_id {
					t.f.new_token(.true_keyword)
				} else if t.ctx.kind(init) == .jsx_expression {
					inner := t.ctx.expression_of(init)
					if inner == mem.nil_node_id {
						t.f.new_token(.true_keyword)
					} else {
						t.visit(inner)
					}
				} else {
					t.visit(init)
				}
				if include_children && attr_name == 'key' {
					key_expr = val_expr
					continue
				}
				key_node := if is_valid_js_ident(attr_name) {
					t.f.new_identifier(attr_name)
				} else {
					t.f.new_string_literal(attr_name, false)
				}
				props << t.f.new_property_assignment(key_node, val_expr)
			}
		}
	}

	if include_children && child_exprs.len > 0 {
		ch_val := if child_exprs.len == 1 {
			child_exprs[0]
		} else {
			t.f.new_array_literal_expression(t.f.new_node_list(child_exprs), false)
		}
		props << t.f.new_property_assignment(t.f.new_identifier('children'), ch_val)
	}

	if props.len == 0 {
		if include_children {
			return t.f.new_object_literal_expression(mem.empty_node_list_id, false), key_expr
		}
		return t.f.new_token(.null_keyword), key_expr
	}
	return t.f.new_object_literal_expression(t.f.new_node_list(props), false), key_expr
}

fn (mut t JsxTransformer) transform_jsx_children(list_id mem.NodeListId) []mem.NodeId {
	if list_id <= mem.empty_node_list_id {
		return []mem.NodeId{}
	}
	items := t.ctx.list_slice(list_id)
	mut out := []mem.NodeId{}
	for ch in items {
		ck := t.ctx.kind(ch)
		match ck {
			.jsx_text_all_white_spaces {
				continue
			}
			.jsx_text {
				cleaned := clean_jsx_text(t.ctx.literal_text(ch))
				if cleaned.len > 0 {
					out << t.f.new_string_literal(cleaned, false)
				}
			}
			.jsx_expression {
				expr := t.ctx.expression_of(ch)
				if expr != mem.nil_node_id {
					if t.ctx.get_node_field_row(ch, &ast.slot_dot_dot_dot_token) != mem.nil_node_id {
						out << t.f.new_spread_element(t.visit(expr))
					} else {
						out << t.visit(expr)
					}
				}
			}
			.jsx_element, .jsx_self_closing_element, .jsx_fragment {
				out << t.visit(ch)
			}
			else {
				out << t.visit(ch)
			}
		}
	}
	return out
}

fn (mut t JsxTransformer) dotted_name_to_expr(dotted string) mem.NodeId {
	parts := dotted.split('.')
	mut expr := t.f.new_identifier(parts[0])
	for i := 1; i < parts.len; i++ {
		expr = t.f.new_property_access_str(expr, parts[i])
	}
	return expr
}

fn is_valid_js_ident(s string) bool {
	if s == '' {
		return false
	}
	for i := 0; i < s.len; i++ {
		b := s[i]
		ok := (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || b == `_` || b == `$`
			|| (i > 0 && b >= `0` && b <= `9`)
		if !ok {
			return false
		}
	}
	return true
}

// clean_jsx_text implements TypeScript/Babel JSX whitespace normalization:
// trims leading/trailing whitespace on lines containing newlines and collapses
// inter-line whitespace to a single space.
fn clean_jsx_text(raw string) string {
	if !raw.contains('\n') && !raw.contains('\r') {
		return raw
	}
	lines := raw.replace('\r\n', '\n').split('\n')
	mut sb := strings.new_builder(raw.len)
	mut non_empty_count := 0
	mut last_non_empty := -1
	for i, line in lines {
		trimmed := line.trim(' \t')
		if trimmed.len > 0 {
			last_non_empty = i
		}
	}
	for i, line in lines {
		is_first := i == 0
		is_last := i == lines.len - 1
		mut trimmed := line
		if !is_first {
			trimmed = trimmed.trim_left(' \t')
		}
		if !is_last {
			trimmed = trimmed.trim_right(' \t')
		}
		if trimmed.len == 0 {
			continue
		}
		if non_empty_count > 0 && (i <= last_non_empty) {
			sb.write_u8(` `)
		}
		sb.write_string(trimmed)
		non_empty_count++
	}
	return unsafe { sb.str_and_free() }
}
