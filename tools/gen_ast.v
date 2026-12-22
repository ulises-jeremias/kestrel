module main

// Offline AST class & slot table generator for Kestrel.
// Reads TypeScript-Go _scripts/ast.json and emits src/ast/ast_tables.v.

import os
import x.json2

struct FieldSpec {
mut:
	name  string
	typ   string
	list  string
	visit string
	go_only bool
	no_go bool
	is_bool bool
}

struct NodeLayout {
mut:
	slots []FieldSpec
	walk  u64
}

fn to_snake(name string) string {
	if name == 'JSDoc' {
		return 'jsdoc'
	}
	if name == 'text' {
		return 'comment_texts'
	}
	mut out := []u8{cap: name.len + 8}
	for i in 0 .. name.len {
		c := name[i]
		if c >= `A` && c <= `Z` {
			if i > 0 {
				prev := name[i - 1]
				next_is_lower := i + 1 < name.len && name[i + 1] >= `a` && name[i + 1] <= `z`
				if (prev >= `a` && prev <= `z`) || (prev >= `0` && prev <= `9`) || next_is_lower {
					out << `_`
				}
			}
			out << c + 32
		} else {
			out << c
		}
	}
	mut s := out.bytestr()
	s = s.replace('js_doc', 'jsdoc')
	return s
}

fn walk_code_for_field(f FieldSpec) u64 {
	if f.typ == 'string' || f.typ == 'TokenFlags' || f.typ == 'ImportPhaseModifierSyntaxKind'
		|| f.typ == 'kind_enum' || f.typ == 'any' {
		return 0
	}
	if f.list == 'ModifierList' || f.visit == 'modifiers' {
		return 9
	}
	if f.list == 'NodeList' {
		return match f.visit {
			'parameters' { u64(3) }
			'topLevelStatements' { u64(6) }
			else { u64(8) }
		}
	}
	if f.list == 'raw' {
		// SyntaxList.Children or JSDocTypeLiteral.JSDocPropertyTags
		if f.typ == 'string' {
			return 0
		}
		return 8
	}
	return match f.visit {
		'embeddedStatement' { u64(2) }
		'functionBody' { u64(4) }
		'iterationBody' { u64(5) }
		else {
			if f.typ.ends_with('Token') || f.typ.ends_with('Keyword') || f.typ == 'EndOfFile'
				|| f.typ == 'AssertsKeyword' || f.typ == 'AwaitKeyword' {
				u64(10)
			} else {
				u64(1)
			}
		}
	}
}

fn compute_walk(slots []FieldSpec) u64 {
	mut w := u64(0)
	mut shift := 0
	for s in slots {
		code := walk_code_for_field(s)
		if code != 0 {
			w |= (code << u64(shift))
			shift += 4
		}
	}
	return w
}

fn layout_key(slots []FieldSpec, walk u64) string {
	mut parts := []string{cap: slots.len + 1}
	for s in slots {
		parts << '${s.name}:${walk_code_for_field(s)}'
	}
	parts << 'w:${walk}'
	return parts.join('|')
}

fn parse_type_str(val json2.Any) string {
	match val {
		string {
			return val
		}
		[]json2.Any {
			// Array of SyntaxKind choices like ["SyntaxKind.PlusPlusToken", ...]
			if val.len > 0 {
				first := val[0].str()
				if first.starts_with('SyntaxKind.') || first.ends_with('Token') || first.ends_with('Keyword') {
					return 'kind_enum'
				}
			}
			return 'kind_enum'
		}
		else {
			return ''
		}
	}
}

fn collect_base_fields(bases map[string]json2.Any, base_name string, mut seen map[string]bool) []FieldSpec {
	if seen[base_name] {
		return []
	}
	seen[base_name] = true
	base_any := bases[base_name] or { return [] }
	base_obj := base_any.as_map()
	mut res := []FieldSpec{}
	if ext_any := base_obj['extends'] {
		for e in ext_any.as_array() {
			res << collect_base_fields(bases, e.str(), mut seen)
		}
	}
	if fields_any := base_obj['fields'] {
		for fname, fval in fields_any.as_map() {
			fobj := fval.as_map()
			typ := if t := fobj['type'] { parse_type_str(t) } else { '' }
			list := if l := fobj['list'] { l.str() } else { '' }
			visit := if v := fobj['visit'] { v.str() } else { '' }
			go_only := if g := fobj['goOnly'] { g.bool() } else { false }
			no_go := if ng := fobj['noGo'] { ng.bool() } else { false }
			res << FieldSpec{
				name: fname
				typ: typ
				list: list
				visit: visit
				go_only: go_only
				no_go: no_go
				is_bool: typ == 'bool'
			}
		}
	}
	return res
}

fn resolve_def_slots(bases map[string]json2.Any, def_obj map[string]json2.Any, name_first bool) []FieldSpec {
	mut field_map := map[string]FieldSpec{}
	mut base_order := []string{}
	mut seen := map[string]bool{}
	if ext_any := def_obj['extends'] {
		for e in ext_any.as_array() {
			for bf in collect_base_fields(bases, e.str(), mut seen) {
				if bf.name !in field_map {
					base_order << bf.name
					field_map[bf.name] = bf
				} else {
					mut cur := field_map[bf.name]
					if bf.typ.len > 0 {
						cur.typ = bf.typ
					}
					if bf.list.len > 0 {
						cur.list = bf.list
					}
					if bf.visit.len > 0 {
						cur.visit = bf.visit
					}
					cur.go_only = bf.go_only
					cur.no_go = bf.no_go
					cur.is_bool = cur.typ == 'bool'
					field_map[bf.name] = cur
				}
			}
		}
	}
	mut member_order := []string{}
	mut in_members := map[string]bool{}
	if mems_any := def_obj['members'] {
		for m_any in mems_any.as_array() {
			mobj := m_any.as_map()
			mname := mobj['name'] or { continue }.str()
			mut cur := field_map[mname] or { FieldSpec{name: mname} }
			if t := mobj['type'] {
				cur.typ = parse_type_str(t)
			}
			if l := mobj['list'] {
				cur.list = l.str()
			}
			if v := mobj['visit'] {
				cur.visit = v.str()
			}
			if g := mobj['goOnly'] {
				cur.go_only = g.bool()
			}
			if ng := mobj['noGo'] {
				cur.no_go = ng.bool()
			}
			cur.is_bool = cur.typ == 'bool'
			if !in_members[mname] {
				member_order << mname
				in_members[mname] = true
			}
			field_map[mname] = cur
		}
	}
	mut order := []string{cap: base_order.len + member_order.len}
	for mname in member_order {
		order << mname
	}
	for bname in base_order {
		if !in_members[bname] {
			order << bname
		}
	}

	mut slots := []FieldSpec{}
	for fname in order {
		f := field_map[fname]
		if fname == 'Flags' || fname == 'Kind' || fname == 'modifierFlags' || f.go_only || f.is_bool {
			continue
		}
		slots << f
	}
	// If type_first on JSDocParameterOrPropertyTag, put TypeExpression before name in slot/walk order
	if !name_first {
		mut name_idx := -1
		mut type_idx := -1
		for idx, s in slots {
			if s.name == 'name' {
				name_idx = idx
			} else if s.name == 'TypeExpression' {
				type_idx = idx
			}
		}
		if name_idx >= 0 && type_idx > name_idx {
			tmp := slots[name_idx]
			slots[name_idx] = slots[type_idx]
			slots[type_idx] = tmp
		}
	}
	return slots
}

struct GenContext {
mut:
	layouts    []NodeLayout
	layout_map map[string]int
}

fn (mut ctx GenContext) register_layout(slots []FieldSpec) int {
	// Pack child slots BEFORE non-child scalar slots so walk nibble k corresponds directly to slot k.
	mut child_slots := []FieldSpec{}
	mut scalar_slots := []FieldSpec{}
	for s in slots {
		if walk_code_for_field(s) != 0 {
			child_slots << s
		} else {
			scalar_slots << s
		}
	}
	mut ordered := []FieldSpec{cap: slots.len}
	ordered << child_slots
	ordered << scalar_slots
	w := compute_walk(ordered)
	key := layout_key(ordered, w)
	if existing := ctx.layout_map[key] {
		return existing
	}
	idx := ctx.layouts.len
	ctx.layouts << NodeLayout{
		slots: ordered
		walk: w
	}
	ctx.layout_map[key] = idx
	return idx
}

fn main() {
	mut input_path := '/home/ulisesjcf/.ai-workspace/repos/github.com/microsoft/typescript-go/_scripts/ast.json'
	mut output_path := 'src/ast/ast_tables.v'

	mut i := 1
	for i < os.args.len {
		if os.args[i] == '--input' && i + 1 < os.args.len {
			input_path = os.args[i + 1]
			i += 2
		} else if os.args[i] == '--output' && i + 1 < os.args.len {
			output_path = os.args[i + 1]
			i += 2
		} else {
			i++
		}
	}

	content := os.read_file(input_path) or {
		eprintln('gen_ast: failed to read ${input_path}: ${err}')
		exit(1)
	}
	raw := json2.decode[json2.Any](content) or {
		eprintln('gen_ast: failed to parse json: ${err}')
		exit(1)
	}
	root := raw.as_map()

	// 1. Collect kinds in exact index order
	mut kinds := []string{cap: 360}
	kinds_obj := root['kinds'] or { panic('missing kinds') }.as_map()
	elems := kinds_obj['elements'] or { panic('missing elements') }.as_array()
	for el in elems {
		match el {
			string {
				kinds << el
			}
			map[string]json2.Any {
				if kname := el['name'] {
					kinds << kname.str()
				}
			}
			else {}
		}
	}

	mut kind_index := map[string]int{}
	for idx, k in kinds {
		kind_index[k] = idx
	}

	bases := root['bases'] or { panic('missing bases') }.as_map()
	nodes_obj := root['nodes'] or { panic('missing nodes') }.as_map()
	defs := nodes_obj['definitions'] or { panic('missing definitions') }.as_map()

	// 2. Build AstClass registry (class 0 = empty/token class)
	mut ctx := GenContext{}
	ctx.layouts << NodeLayout{
		slots: []
		walk: 0
	}
	ctx.layout_map[layout_key([], 0)] = 0

	mut kind_to_class := []int{len: kinds.len, init: 0}

	mut jsdoc_param_name_first_cls := 0
	mut jsdoc_param_type_first_cls := 0

	for dname, dval in defs {
		dobj := dval.as_map()
		if dname == 'Token' || dname == 'KeywordExpression' || dname == 'KeywordTypeNode' {
			continue
		}
		if dname == 'JSDocParameterOrPropertyTag' {
			slots_nf := resolve_def_slots(bases, dobj, true)
			cls_nf := ctx.register_layout(slots_nf)
			jsdoc_param_name_first_cls = cls_nf
			slots_tf := resolve_def_slots(bases, dobj, false)
			cls_tf := ctx.register_layout(slots_tf)
			jsdoc_param_type_first_cls = cls_tf
			if kidx := kind_index['JSDocParameterTag'] {
				kind_to_class[kidx] = cls_nf
			}
			if kidx := kind_index['JSDocPropertyTag'] {
				kind_to_class[kidx] = cls_nf
			}
			continue
		}

		slots := resolve_def_slots(bases, dobj, true)
		cls := ctx.register_layout(slots)

		// Determine which SyntaxKinds map to this definition
		if k_any := dobj['kind'] {
			match k_any {
				string {
					if kidx := kind_index[k_any] {
						kind_to_class[kidx] = cls
					}
				}
				[]json2.Any {
					for item in k_any {
						if kidx := kind_index[item.str()] {
							kind_to_class[kidx] = cls
						}
					}
				}
				else {}
			}
		} else {
			// Check Kind member list or exact name
			mut mapped := false
			if mems_any := dobj['members'] {
				for m_any in mems_any.as_array() {
					mobj := m_any.as_map()
					if (mobj['name'] or { json2.Any('') }).str() == 'Kind' {
						if t_any := mobj['type'] {
							match t_any {
								[]json2.Any {
									for item in t_any {
										mut kn := item.str()
										if kn.starts_with('SyntaxKind.') {
											kn = kn['SyntaxKind.'.len..]
										}
										if kidx := kind_index[kn] {
											kind_to_class[kidx] = cls
											mapped = true
										}
									}
								}
								else {}
							}
						}
					}
				}
			}
			if !mapped {
				if kidx := kind_index[dname] {
					kind_to_class[kidx] = cls
				}
			}
		}
	}

	// JsxTextAllWhiteSpaces shares JsxText layout
	if jsx_txt := kind_index['JsxText'] {
		if jsx_ws := kind_index['JsxTextAllWhiteSpaces'] {
			kind_to_class[jsx_ws] = kind_to_class[jsx_txt]
		}
	}

	// 3. Collect all distinct slot field names
	layouts := ctx.layouts
	mut field_names_map := map[string]bool{}
	for lay in layouts {
		for s in lay.slots {
			field_names_map[s.name] = true
		}
	}
	mut field_names := field_names_map.keys()
	field_names.sort()

	// 4. Emit src/ast/ast_tables.v
	mut sb := []string{cap: 512}
	sb << '// Code generated by tools/gen_ast.v; DO NOT EDIT.'
	sb << '// Source: ${input_path}'
	sb << 'module ast'
	sb << ''
	sb << 'pub const num_ast_classes = ${layouts.len}'
	sb << 'pub const class_jsdoc_param_name_first = u8(${jsdoc_param_name_first_cls})'
	sb << 'pub const class_jsdoc_param_type_first = u8(${jsdoc_param_type_first_cls})'
	sb << ''
	sb << '// Walk nibble codes (4 bits per child slot, packed LSB-first; child slots always precede scalar slots).'
	sb << 'pub const walk_stop = u8(0)'
	sb << 'pub const walk_node = u8(1)'
	sb << 'pub const walk_embedded_statement = u8(2)'
	sb << 'pub const walk_parameters = u8(3)'
	sb << 'pub const walk_function_body = u8(4)'
	sb << 'pub const walk_iteration_body = u8(5)'
	sb << 'pub const walk_top_level_statements = u8(6)'
	sb << 'pub const walk_node_list = u8(8)'
	sb << 'pub const walk_modifier_list = u8(9)'
	sb << 'pub const walk_token = u8(10)'
	sb << ''
	sb << 'pub const kind_to_class = ['
	mut line := '\t'
	for idx, cls in kind_to_class {
		part := 'u8(${cls}), '
		if line.len + part.len > 100 {
			sb << line
			line = '\t'
		}
		line += part
		_ = idx
	}
	if line.len > 1 {
		sb << line
	}
	sb << ']!'
	sb << ''
	sb << 'pub const class_slots = ['
	line = '\t'
	for lay in layouts {
		part := 'u8(${lay.slots.len}), '
		if line.len + part.len > 100 {
			sb << line
			line = '\t'
		}
		line += part
	}
	if line.len > 1 {
		sb << line
	}
	sb << ']!'
	sb << ''
	sb << 'pub const class_walk = ['
	for lay in layouts {
		sb << '\tu64(0x${lay.walk:x}),'
	}
	sb << ']!'
	sb << ''

	// Emit slot offset tables (-1 = not present in class, >= 0 = u32 slot index)
	for fn_name in field_names {
		snake := to_snake(fn_name)
		sb << 'pub const slot_${snake} = ['
		mut row := '\t'
		for lay in layouts {
			mut pos := -1
			for s_idx, s in lay.slots {
				if s.name == fn_name {
					pos = s_idx
					break
				}
			}
			part := 'i8(${pos}), '
			if row.len + part.len > 100 {
				sb << row
				row = '\t'
			}
			row += part
		}
		if row.len > 1 {
			sb << row
		}
		sb << ']!'
	}

	os.write_file(output_path, sb.join('\n') + '\n') or {
		eprintln('gen_ast: failed to write ${output_path}: ${err}')
		exit(1)
	}
	println('generated ${layouts.len} AST classes and ${field_names.len} slot tables into ${output_path}')
}
