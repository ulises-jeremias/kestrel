module ast

import diag
import mem

fn test_node_header_size_and_syntax_kind_count() {
	assert sizeof(mem.NodeHeader) == 24
	assert syntax_kind_count == 351
	assert int(SyntaxKind.end_of_file) == 1
	assert int(SyntaxKind.identifier) == 79
	assert int(SyntaxKind.defer_keyword) == 166
	assert int(SyntaxKind.source_file) == 307
	assert int(SyntaxKind.not_emitted_type_element) == 350
}

fn test_ast_tree_slot_layout_and_typed_views() {
	mut atoms := mem.new_atom_table()
	mut tree := new_ast_tree(256, atoms)
	mut f := new_node_factory(&tree, true)

	// NodeListId 0 = nil, 1 = empty
	assert tree.list_len(mem.nil_node_list_id) == 0
	assert tree.list_len(mem.empty_node_list_id) == 0
	empty_list := f.new_node_list([]mem.NodeId{}, -1, -1)
	assert empty_list == mem.empty_node_list_id

	// Build: function foo(x: number): number { return x; }
	fn_name := f.new_identifier_str('foo', 9, 12, nf_none)
	p_name := f.new_identifier_str('x', 13, 14, nf_none)
	p_type := f.new_token(.number_keyword, 16, 22, nf_none)
	param := f.new_parameter_declaration(mem.nil_node_list_id, mem.nil_node_id, p_name, mem.nil_node_id,
		p_type, mem.nil_node_id, 13, 22, nf_none)
	params := f.new_node_list([param], 13, 22)
	ret_type := f.new_token(.number_keyword, 25, 31, nf_none)
	ret_expr := f.new_identifier_str('x', 41, 42, nf_none)
	ret_stmt := f.alloc(.return_statement, nb_none, nf_none, 34, 43)
	tree.set_field_row(ret_stmt, &slot_expression, u32(ret_expr))
	f.set_parent_if_needed(ret_expr, ret_stmt)

	stmts := f.new_node_list([ret_stmt], 34, 43)
	body := f.new_block(stmts, false, 32, 45, nf_none)
	fn_decl := f.new_function_declaration(mem.nil_node_list_id, mem.nil_node_id, fn_name,
		mem.nil_node_list_id, params, ret_type, body, 0, 45, nf_none)
	eof := f.new_token(.end_of_file, 45, 45, nf_none)
	sf_stmts := f.new_node_list([fn_decl], 0, 45)
	sf_node := f.new_source_file(sf_stmts, eof, 0, 45, nf_none)

	// Verify typed accessors
	id_view := tree.as_identifier(fn_name)
	assert id_view.text == 'foo'
	assert id_view.pos == 9
	assert id_view.end == 12

	fn_view := tree.as_function_decl(fn_decl)
	assert fn_view.name == fn_name
	assert fn_view.parameters == params
	assert fn_view.return_type == ret_type
	assert fn_view.body == body
	assert tree.parent(fn_name) == fn_decl
	assert tree.parent(param) == fn_decl

	sf_view := tree.as_source_file(sf_node)
	assert sf_view.statements == sf_stmts
	assert sf_view.end_of_file_token == eof
	assert tree.list_len(sf_stmts) == 1
	assert tree.list_at(sf_stmts, 0) == fn_decl

	// Visitor / collect_children
	children := collect_children(&tree, fn_decl)
	assert children.len == 4
	assert children[0] == fn_name
	assert children[1] == param
	assert children[2] == ret_type
	assert children[3] == body
	assert count_subtree_nodes(&tree, sf_node) == 11

	// Freeze enforces immutability
	mut sf := SourceFileData{
		file_id:          mem.FileId(1)
		file_name:        'test.ts'
		path:             'test.ts'
		text:             'function foo(x: number): number { return x; }'
		line_map:         diag.new_line_map('function foo(x: number): number { return x; }')
		root:             sf_node
		script_kind:      .ts
		language_variant: .standard
		tree:             tree
	}
	sf.freeze()
	assert sf.is_frozen()
	assert sf.as_function_decl(fn_decl).name == fn_name
	assert sf.as_identifier(fn_name).text == 'foo'

	// Verify walk_preorder and direct list_ptr / list_1 helpers
	mut cnt := &WalkCounter{}
	assert !walk_preorder(&sf.tree, sf_node, fn [mut cnt] (nid mem.NodeId) bool {
		cnt.n++
		return false
	})
	assert cnt.n == 11

	sf.free()
	atoms.free()
}

struct WalkCounter {
mut:
	n int
}

fn test_zero_alloc_list_and_row_helpers() {
	mut atoms := mem.new_atom_table()
	mut tree := new_ast_tree(64, atoms)
	mut f := new_node_factory(&tree, true)

	empty_id := f.new_empty_node_list(0, 0)
	assert tree.list_len(empty_id) == 0

	t1 := f.new_token(.export_keyword, 0, 6, nf_none)
	one_id := f.new_modifier_list_1(t1, 0, 6)
	assert tree.list_len(one_id) == 1
	assert tree.list_at(one_id, 0) == t1
	assert tree.list_modifier_flags(one_id) == mf_export

	mut arr := [3]mem.NodeId{}
	arr[0] = f.new_token(.public_keyword, 0, 6, nf_none)
	arr[1] = f.new_token(.async_keyword, 7, 12, nf_none)
	arr[2] = mem.nil_node_id
	ptr_id := f.new_modifier_list_ptr(&arr[0], 2, 0, 12)
	assert tree.list_len(ptr_id) == 2
	assert tree.list_modifier_flags(ptr_id) == (mf_public | mf_async)

	id_node := f.new_identifier_str('bar', 0, 3, nf_none)
	assert tree.get_field_row(id_node, &slot_text) == u32(tree.identifier_atom(id_node))

	tree.free()
	atoms.free()
}

fn test_wave19_freeze_tight_shrink_list_copy_and_text_views() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	// 1. Tree with oversized initial capacity & zero list nodes frees list_nodes cleanly on freeze()
	mut t_empty_lists := new_ast_tree_sized(2048, 256, 256, 4, atoms)
	mut f0 := new_node_factory(&t_empty_lists, true)
	id0 := f0.new_identifier_str('customLongIdentifierName_wave19', 0, 31, nf_none)
	assert t_empty_lists.identifier_text_view(id0) == 'customLongIdentifierName_wave19'
	assert t_empty_lists.text_view_of(id0) == 'customLongIdentifierName_wave19'
	assert t_empty_lists.text_of(id0) == 'customLongIdentifierName_wave19'
	t_empty_lists.freeze()
	assert t_empty_lists.pool.words.cap == t_empty_lists.pool.words.len
	assert t_empty_lists.list_metas.cap <= t_empty_lists.list_metas.len + 4
	assert t_empty_lists.list_nodes.cap == 0
	assert t_empty_lists.list_len(mem.empty_node_list_id) == 0
	assert t_empty_lists.list_at(mem.empty_node_list_id, 0) == mem.nil_node_id
	assert t_empty_lists.list_slice(mem.empty_node_list_id).len == 0
	t_empty_lists.free()

	// 2. alloc_list_ptr parity across count 0..15 (inline copy <= 8 and memcpy > 8) + tight freeze
	mut tree := new_ast_tree_sized(4096, 128, 512, 4, atoms)
	mut f := new_node_factory(&tree, true)
	mut tok_buf := [16]mem.NodeId{}
	for i in 0 .. 16 {
		tok_buf[i] = f.new_identifier_str('tok_${i}', i32(i * 6), i32(i * 6 + 5), nf_none)
	}
	for cnt in 0 .. 16 {
		lid := f.new_node_list_ptr(&tok_buf[0], cnt, 0, i32(cnt * 6))
		assert tree.list_len(lid) == cnt
		for j in 0 .. cnt {
			assert tree.list_at(lid, j) == tok_buf[j]
		}
	}
	tree.freeze()
	assert tree.pool.words.cap == tree.pool.words.len
	assert tree.list_metas.cap == tree.list_metas.len
	assert tree.list_nodes.cap == tree.list_nodes.len
	tree.free()
}

fn test_wave21_ast_sizing_and_text_prealloc() {
	assert sizeof(AstTree) <= 216

	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	// TS sizing hint (est_words / est_lists ~ 40 < 44) provides 1.625x words + 2x metas headroom
	mut ts_tree := new_ast_tree_sized(4000, 100, 166, 16, atoms)
	assert ts_tree.pool.words.cap >= 6000
	assert ts_tree.list_metas.cap >= 200
	assert ts_tree.list_nodes.cap >= 249
	assert ts_tree.init_text_cap >= 48
	mut f_ts := new_node_factory(&ts_tree, true)
	for i in 0 .. 40 {
		lit := f_ts.new_literal(.string_literal, 'str_${i}', tf_none, 0, 5, nf_none)
		assert ts_tree.literal_text(lit) == 'str_${i}'
	}
	assert ts_tree.texts.len == 41
	ts_tree.freeze()
	assert ts_tree.pool.words.cap == ts_tree.pool.words.len
	ts_tree.free()

	// .d.ts sizing hint (est_words / est_lists ~ 48 >= 44) uses 2.5x words + 2x list headroom (trimmed by freeze)
	mut dts_tree := new_ast_tree_sized(4800, 100, 200, 4, atoms)
	assert dts_tree.pool.words.cap == 12000
	assert dts_tree.list_metas.cap == 200
	assert dts_tree.list_nodes.cap == 400
	dts_tree.freeze()
	dts_tree.free()
}

fn test_wave22_alloc_identifier_fast_path_and_texts_trim() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut tree := new_ast_tree_sized(64, 16, 32, 4, atoms)
	mut f := new_node_factory(&tree, true)
	for i in 0 .. 24 {
		id := f.new_identifier_str('ident_w22_${i}', i32(i * 4), i32(i * 4 + 3), nf_none)
		assert tree.kind(id) == .identifier
		assert tree.identifier_text_view(id) == 'ident_w22_${i}'
		pid := f.new_private_identifier(atoms.intern('#priv_${i}'), 0, 4, nf_none)
		assert tree.kind(pid) == .private_identifier
		assert tree.identifier_text_view(pid) == '#priv_${i}'
	}
	// Oversized literal text array stays within clamped init_text_cap and frees cleanly
	mut big_tree := new_ast_tree_sized(8192, 200, 300, 4, atoms)
	mut fb := new_node_factory(&big_tree, true)
	lit := fb.new_literal(.string_literal, 'hello', tf_none, 0, 5, nf_none)
	assert big_tree.literal_text(lit) == 'hello'
	assert big_tree.texts.cap <= 96
	big_tree.freeze()
	big_tree.free()
	tree.free()
}

fn test_wave24_dense_ts_and_small_file_sizing() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	// <= 768B .ts file (est_words=768, est_lists=16 -> ratio 48) must NOT be misclassified as .d.ts!
	mut mid_ts := new_ast_tree_sized(768, 16, 40, 4, atoms)
	assert mid_ts.pool.words.cap == 768 * 2 + (768 >> 1) + (768 >> 3)
	assert mid_ts.list_nodes.cap == 40 * 2 + (40 >> 1)
	mid_ts.free()

	// Larger dense .ts file gets 2.625x words & 2.5x list_nodes headroom before freeze()
	mut dense_ts := new_ast_tree_sized(4000, 100, 200, 8, atoms)
	assert dense_ts.pool.words.cap == 10500
	assert dense_ts.list_nodes.cap == 500
	dense_ts.freeze()
	dense_ts.free()

	// Compact .d.ts (<= 4096 est_words) gets 3.5x words & 2x list_nodes; > 4096 gets 2.5x words
	mut dts := new_ast_tree_sized(2400, 50, 100, 4, atoms)
	assert dts.pool.words.cap == 8400
	assert dts.list_nodes.cap == 200
	dts.freeze()
	dts.free()

	mut big_dts := new_ast_tree_sized(6000, 120, 240, 4, atoms)
	assert big_dts.pool.words.cap == 15000
	assert big_dts.list_nodes.cap == 480
	big_dts.freeze()
	big_dts.free()
}
