module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct S2bEnvBundle {
mut:
	atoms &mem.AtomTable     = unsafe { nil }
	sf    &ast.SourceFileData = unsafe { nil }
	bf    &binder.BoundFile   = unsafe { nil }
	env   &checker.ProgramEnv = unsafe { nil }
}

fn new_s2b_env(src string) S2bEnvBundle {
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 's2b.ts'
		path:      's2b.ts'
	}, src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	sfs := [sf_ptr]
	bfs := [bf_ptr]
	resolved := map[u64]mem.FileId{}
	env := checker.build_program_env(sfs, bfs, opts, resolved)
	return S2bEnvBundle{
		atoms: atoms
		sf:    sf_ptr
		bf:    bf_ptr
		env:   env
	}
}

fn (mut b S2bEnvBundle) free() {
	b.env.free()
	b.bf.free()
	unsafe {
		free(b.bf)
	}
	b.sf.free()
	unsafe {
		free(b.sf)
	}
	b.atoms.free()
}

fn new_s2b_tp(mut st checker.TypeStore, sym_id u32) mem.TypeId {
	return st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_type_parameter
		kind:   .type_parameter
		symbol: checker.GlobalSymbolId(sym_id)
	})
}

fn new_s2b_checker(env &checker.ProgramEnv, st &checker.TypeStore, worker_id int) &checker.Checker {
	return checker.new_checker(env, st, [5]checker.RelationCache{}, unsafe { nil }, .fast,
		true, worker_id, unsafe { nil })
}

fn make_s2b_sig_fn(mut st checker.TypeStore, tps []mem.TypeId, param_tys []mem.TypeId, ret_ty mem.TypeId) mem.TypeId {
	tp_start, tp_len := st.alloc_type_list(tps)
	mut params := []checker.SignatureParam{cap: param_tys.len}
	for i, pt in param_tys {
		params << checker.SignatureParam{
			name_atom:  st.atoms.intern('p${i}')
			param_type: pt
		}
	}
	p_start, p_len := st.sig_params.alloc_slice(params)
	sig_id := st.alloc_signature(checker.SignatureData{
		kind:              .call
		min_arg_count:     u16(param_tys.len)
		type_params_start: tp_start
		type_params_len:   u16(tp_len)
		params_start:      p_start
		params_len:        p_len
		resolved_ret_type: ret_ty
	})
	return st.get_or_create_function_type(sig_id, checker.of_single_signature_type)
}

fn make_s2b_obj(mut st checker.TypeStore, props []checker.PropertyInfo) mem.TypeId {
	ty, _ := unsafe {
		st.get_or_create_anon_obj_raw(checker.of_anonymous, &checker.PropertyInfo(props.data),
			props.len, nil, 0, nil, 0, nil, 0)
	}
	if st.get_members(ty) == none {
		st.publish_members(ty, props, []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{})
	}
	return ty
}

fn test_p14_s2b_relater_lazy_conditionals() {
	mut b := new_s2b_env('export const __ok = 1;\n')
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2b_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	tp_t := new_s2b_tp(mut st, 9301)
	tp_u := new_s2b_tp(mut st, 9302)
	root := st.alloc_conditional_type(tp_t, st.string_type, tp_t, tp_u, 0, 0)
	m_num_bool := st.create_type_mapper([tp_t, tp_u], [st.number_type, st.boolean_type])
	m_num_void := st.create_type_mapper([tp_t, tp_u], [st.number_type, st.void_type])

	// relate_identical: differing check_t/extends_t short-circuits without forcing branches.
	id_a := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_num_bool))
	id_b := st.alloc_conditional_type(st.boolean_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_num_bool))
	assert !c.is_type_identical_to(id_a, id_b)
	assert st.cond_branch_raw(st.get(id_a), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(id_a), false) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(id_b), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(id_b), false) == mem.nil_type_id

	// relate_identical: matching lazy conditionals force and compare accurately.
	id_c := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_num_bool))
	eager_c := st.alloc_conditional_type(st.number_type, st.string_type, st.number_type,
		st.boolean_type, 0, 0)
	assert c.is_type_identical_to(id_c, eager_c)
	assert st.cond_branch_raw(st.get(id_c), true) == st.number_type
	assert st.cond_branch_raw(st.get(id_c), false) == st.boolean_type

	// relate_simplifiable_types_slow: source lazy cond assignable to union of branches.
	tp_x := new_s2b_tp(mut st, 9303)
	root_src := st.alloc_conditional_type(tp_x, st.string_type, tp_t, tp_u, 0, 0)
	lazy_src := st.alloc_conditional_type(tp_x, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_src), u32(m_num_bool))
	u_nb := c.get_union_type_2(st.number_type, st.boolean_type)
	assert c.is_type_assignable_to(lazy_src, u_nb)
	assert st.cond_branch_raw(st.get(lazy_src), true) == st.number_type
	assert st.cond_branch_raw(st.get(lazy_src), false) == st.boolean_type

	// relate_simplifiable_types_slow: target lazy cond (non-TP check_t containing TP so
	// get_simplified_conditional_type stays deferred) fails true branch -> false branch stays lazy.
	u_tx_s := c.get_union_type_2(tp_x, st.string_type)
	lazy_tgt_fail := st.alloc_conditional_type(u_tx_s, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_src), u32(m_num_void))
	assert !c.is_type_assignable_to(st.string_type, lazy_tgt_fail)
	assert st.cond_branch_raw(st.get(lazy_tgt_fail), true) == st.number_type
	assert st.cond_branch_raw(st.get(lazy_tgt_fail), false) == mem.nil_type_id

	// relate_simplifiable_types_slow: target lazy cond (non-TP check_t) where source satisfies both branches.
	m_num_num := st.create_type_mapper([tp_t, tp_u], [st.number_type, st.number_type])
	lazy_tgt_ok := st.alloc_conditional_type(u_tx_s, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_src), u32(m_num_num))
	assert c.is_type_assignable_to(st.number_type, lazy_tgt_ok)
	assert st.cond_branch_raw(st.get(lazy_tgt_ok), true) == st.number_type
	assert st.cond_branch_raw(st.get(lazy_tgt_ok), false) == st.number_type

	// relate_simplifiable_types_slow: both source and target are lazy conditionals.
	lazy_both_a := st.alloc_conditional_type(tp_x, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_src), u32(m_num_bool))
	m_num_any := st.create_type_mapper([tp_t, tp_u], [st.number_type, st.any_type])
	lazy_both_b := st.alloc_conditional_type(tp_x, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_src), u32(m_num_any))
	assert c.is_type_assignable_to(lazy_both_a, lazy_both_b)
	assert st.cond_branch_raw(st.get(lazy_both_a), true) == st.number_type
	assert st.cond_branch_raw(st.get(lazy_both_a), false) == st.boolean_type
	assert st.cond_branch_raw(st.get(lazy_both_b), true) == st.number_type
	assert st.cond_branch_raw(st.get(lazy_both_b), false) == st.any_type
}

fn test_p14_s2b_inference_pure_and_forcing() {
	mut b := new_s2b_env("export const s = 'a';\n")
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2b_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	tp_t := new_s2b_tp(mut st, 9401)
	tp_u := new_s2b_tp(mut st, 9402)
	tp_ctx := new_s2b_tp(mut st, 9403)
	tp_ctx2 := new_s2b_tp(mut st, 9404)
	tp_unrelated := new_s2b_tp(mut st, 9405)

	root := st.alloc_conditional_type(tp_t, st.string_type, tp_t, tp_u, 0, 0)
	m_no_ctx := st.create_type_mapper([tp_t, tp_u], [st.number_type, st.boolean_type])
	lazy_no_ctx := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_no_ctx))

	// Pure ctx_has_tp_worker must NOT force lazy branches when no ctx TP is referenced.
	mut ctx0 := c.create_inference_context([tp_ctx])
	c.infer_types(mut ctx0, st.string_type, lazy_no_ctx, false, 0)
	res0 := c.get_inferred_types(mut ctx0)
	assert res0.len == 1 && res0[0] == st.unknown_type
	assert st.cond_branch_raw(st.get(lazy_no_ctx), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_no_ctx), false) == mem.nil_type_id

	// Pure ctx_has_tp_under_mapper must NOT force lazy branches on an instantiated sig param.
	sig_tmpl_fn := make_s2b_sig_fn(mut st, []mem.TypeId{}, [lazy_no_ctx], st.void_type)
	m_unrel := st.create_simple_type_mapper(tp_unrelated, st.string_type)
	inst_fn := c.instantiate_type(sig_tmpl_fn, m_unrel)
	src_fn := make_s2b_sig_fn(mut st, []mem.TypeId{}, [st.string_type], st.void_type)
	mut ctx_m := c.create_inference_context([tp_ctx])
	c.infer_types(mut ctx_m, src_fn, inst_fn, false, 0)
	assert st.cond_branch_raw(st.get(lazy_no_ctx), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_no_ctx), false) == mem.nil_type_id

	// infer_types_conditional: non-conditional source -> lazy target with ctx TP in true branch only.
	m_true_ctx := st.create_type_mapper([tp_t, tp_u], [tp_ctx, st.number_type])
	lazy_true_ctx := st.alloc_conditional_type(tp_unrelated, st.unknown_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_true_ctx))
	mut ctx1 := c.create_inference_context([tp_ctx])
	c.infer_types(mut ctx1, st.string_type, lazy_true_ctx, false, 0)
	res1 := c.get_inferred_types(mut ctx1)
	assert res1[0] == st.string_type
	assert st.cond_branch_raw(st.get(lazy_true_ctx), true) == tp_ctx
	assert st.cond_branch_raw(st.get(lazy_true_ctx), false) == mem.nil_type_id

	// infer_types_conditional: non-conditional source -> lazy target with concrete false branch
	// skips forcing false branch via cond_branch_ctx_has_tp.
	lazy_true_ctx2 := st.alloc_conditional_type(tp_unrelated, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_true_ctx))
	mut ctx2 := c.create_inference_context([tp_ctx])
	c.infer_types(mut ctx2, st.boolean_type, lazy_true_ctx2, false, 0)
	res2 := c.get_inferred_types(mut ctx2)
	assert res2[0] == st.boolean_type
	assert st.cond_branch_raw(st.get(lazy_true_ctx2), true) == tp_ctx
	assert st.cond_branch_raw(st.get(lazy_true_ctx2), false) == mem.nil_type_id

	// infer_types_conditional: lazy source -> lazy target.
	lazy_src := st.alloc_conditional_type(tp_unrelated, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_no_ctx))
	m_both_ctx := st.create_type_mapper([tp_t, tp_u], [tp_ctx, tp_ctx2])
	lazy_tgt := st.alloc_conditional_type(tp_unrelated, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_both_ctx))
	mut ctx3 := c.create_inference_context([tp_ctx, tp_ctx2])
	c.infer_types(mut ctx3, lazy_src, lazy_tgt, false, 0)
	res3 := c.get_inferred_types(mut ctx3)
	assert res3[0] == st.number_type
	assert res3[1] == st.boolean_type
	assert st.cond_branch_raw(st.get(lazy_src), true) == st.number_type
	assert st.cond_branch_raw(st.get(lazy_src), false) == st.boolean_type

	// infer_types_target_union & infer_types_target_union_large_slow:
	// lazy Exclude-like conditional adds fallback candidate WITHOUT forcing branches.
	root_excl := st.alloc_conditional_type(tp_t, st.string_type, tp_t, st.never_type, 0, 0)
	m_excl := st.create_simple_type_mapper(tp_t, tp_ctx)
	lazy_excl := st.alloc_conditional_type(tp_ctx, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_excl), u32(m_excl))
	small_u := c.get_union_type([tp_ctx2, lazy_excl, st.null_type])
	mut ctx_su := c.create_inference_context([tp_ctx, tp_ctx2])
	c.infer_types(mut ctx_su, st.number_type, small_u, false, 0)
	res_su := c.get_inferred_types(mut ctx_su)
	assert res_su[0] == st.number_type
	assert st.cond_branch_raw(st.get(lazy_excl), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_excl), false) == mem.nil_type_id

	mut large_members := []mem.TypeId{cap: 20}
	large_members << tp_ctx2
	large_members << lazy_excl
	for i in 0 .. 18 {
		large_members << st.get_number_literal_type(f64(i + 1), false)
	}
	large_u := c.get_union_type(large_members)
	mut ctx_lu := c.create_inference_context([tp_ctx, tp_ctx2])
	c.infer_types(mut ctx_lu, st.boolean_type, large_u, false, 0)
	res_lu := c.get_inferred_types(mut ctx_lu)
	assert res_lu[0] == st.boolean_type
	assert st.cond_branch_raw(st.get(lazy_excl), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_excl), false) == mem.nil_type_id

	// resolve_deferred_conditional_for_sig (true branch): false branch is non-callable so
	// get_call_signatures_of_type yields [] and resolve_deferred_conditional_for_sig selects true.
	fn_num := make_s2b_sig_fn(mut st, []mem.TypeId{}, []mem.TypeId{}, st.number_type)
	fn_str := make_s2b_sig_fn(mut st, []mem.TypeId{}, []mem.TypeId{}, st.string_type)
	root_call := st.alloc_conditional_type(tp_t, c.get_union_type_2(st.number_type, st.string_type),
		tp_u, tp_unrelated, 0, 0)
	m_call_t := st.create_type_mapper([tp_u, tp_unrelated], [fn_num, st.string_type])
	lazy_call_t := st.alloc_conditional_type(st.number_type,
		c.get_union_type_2(st.number_type, st.string_type), mem.nil_type_id, mem.nil_type_id,
		u32(root_call), u32(m_call_t))
	call_prev_sf, call_prev_bf, call_prev_idx := c.enter_file(mem.FileId(1))
	_, ret_t := c.resolve_call(mem.nil_node_id, lazy_call_t, false, []mem.TypeId{}, []mem.NodeId{})
	assert ret_t == st.number_type
	assert st.cond_branch_raw(st.get(lazy_call_t), true) == fn_num

	// resolve_deferred_conditional_for_sig (false branch) invokes collect_free_tps_in_type
	// on check_t containing a nested lazy conditional; nested lazy stays unforced.
	tp_k := new_s2b_tp(mut st, 9406)
	nested_lazy := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_no_ctx))
	check_obj := make_s2b_obj(mut st, [
		st.make_prop(b.atoms.intern('k'), checker.nil_global_symbol_id, tp_k, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
		st.make_prop(b.atoms.intern('inner'), checker.nil_global_symbol_id, nested_lazy,
			mem.nil_type_id, 0, mem.FileId(1), mem.nil_node_id),
	])
	m_call_f := st.create_type_mapper([tp_u, tp_unrelated], [st.number_type, fn_str])
	lazy_call_f := st.alloc_conditional_type(check_obj, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_call), u32(m_call_f))
	_, ret_f := c.resolve_call(mem.nil_node_id, lazy_call_f, false, []mem.TypeId{}, []mem.NodeId{})
	c.restore_file(call_prev_sf, call_prev_bf, call_prev_idx)
	assert ret_f == st.string_type
	assert st.cond_branch_raw(st.get(lazy_call_f), false) == fn_str
	assert st.cond_branch_raw(st.get(nested_lazy), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(nested_lazy), false) == mem.nil_type_id
	// param_prefers_literal_inference_depth via resolve_call with lazy conditional param.
	tp_lit := new_s2b_tp(mut st, 9407)
	a_lit := st.get_string_literal_type('a', false)
	b_lit := st.get_string_literal_type('b', false)
	st.set_type_parameter_bounds(tp_lit, c.get_union_type_2(a_lit, b_lit), mem.nil_type_id)
	m_lit := st.create_type_mapper([tp_t, tp_u], [tp_lit, st.never_type])
	lazy_param := st.alloc_conditional_type(tp_lit, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_lit))
	gen_fn := make_s2b_sig_fn(mut st, [tp_lit], [lazy_param], tp_lit)
	stmts := b.sf.tree.list_slice(b.sf.statements())
	assert stmts.len > 0
	decl_list := b.sf.tree.get_node_field_row(stmts[0], &ast.slot_declaration_list)
	decls := b.sf.tree.list_slice(b.sf.tree.get_list_field_row(decl_list, &ast.slot_declarations))
	assert decls.len > 0
	lit_node := b.sf.tree.initializer_of(decls[0])
	assert lit_node != mem.nil_node_id && b.sf.kind(lit_node) == .string_literal
	lit_prev_sf, lit_prev_bf, lit_prev_idx := c.enter_file(mem.FileId(1))
	_, lit_ret := c.resolve_call(mem.nil_node_id, gen_fn, false, []mem.TypeId{}, [lit_node])
	c.restore_file(lit_prev_sf, lit_prev_bf, lit_prev_idx)
	assert st.get_regular_type_of_literal_type(lit_ret) == a_lit
}

fn find_return_ident(sf &ast.SourceFileData, target_name string) (mem.NodeId, mem.NodeId) {
	stmts := sf.tree.list_slice(sf.statements())
	if stmts.len == 0 {
		return mem.nil_node_id, mem.nil_node_id
	}
	fn_id := stmts[0]
	body := sf.tree.body_of(fn_id)
	if body == mem.nil_node_id {
		return fn_id, mem.nil_node_id
	}
	body_stmts := sf.tree.list_slice(sf.tree.statements_of(body))
	if body_stmts.len == 0 {
		return fn_id, mem.nil_node_id
	}
	if_stmt := body_stmts[0]
	then_stmt := sf.tree.get_node_field_row(if_stmt, &ast.slot_then_statement)
	if then_stmt == mem.nil_node_id {
		return fn_id, mem.nil_node_id
	}
	then_stmts := sf.tree.list_slice(sf.tree.statements_of(then_stmt))
	if then_stmts.len == 0 {
		return fn_id, mem.nil_node_id
	}
	expr := sf.tree.expression_of(then_stmts[0])
	if expr != mem.nil_node_id && sf.kind(expr) == .identifier
		&& sf.tree.identifier_text(expr) == target_name {
		return fn_id, expr
	}
	return fn_id, mem.nil_node_id
}

fn test_p14_s2b_flow_exclude_extract_non_forcing() {
	src := "function f(v: any) {\n  if (v.kind === 'a') {\n    return v;\n  }\n  return v;\n}\n"
	mut b := new_s2b_env(src)
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2b_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	kind_atom := b.atoms.intern('kind')
	opt_a := make_s2b_obj(mut st, [
		st.make_prop(kind_atom, checker.nil_global_symbol_id,
			st.get_string_literal_type('a', false), mem.nil_type_id, 0, mem.FileId(1),
			mem.nil_node_id),
		st.make_prop(b.atoms.intern('x'), checker.nil_global_symbol_id, st.number_type,
			mem.nil_type_id, 0, mem.FileId(1), mem.nil_node_id),
	])
	opt_b := make_s2b_obj(mut st, [
		st.make_prop(kind_atom, checker.nil_global_symbol_id,
			st.get_string_literal_type('b', false), mem.nil_type_id, 0, mem.FileId(1),
			mem.nil_node_id),
		st.make_prop(b.atoms.intern('y'), checker.nil_global_symbol_id, st.string_type,
			mem.nil_type_id, 0, mem.FileId(1), mem.nil_node_id),
	])
	opt_c := make_s2b_obj(mut st, [
		st.make_prop(kind_atom, checker.nil_global_symbol_id,
			st.get_string_literal_type('c', false), mem.nil_type_id, 0, mem.FileId(1),
			mem.nil_node_id),
		st.make_prop(b.atoms.intern('z'), checker.nil_global_symbol_id, st.boolean_type,
			mem.nil_type_id, 0, mem.FileId(1), mem.nil_node_id),
	])
	abc := c.get_union_type([opt_a, opt_b, opt_c])
	ab := c.get_union_type_2(opt_a, opt_b)

	tp_t := new_s2b_tp(mut st, 9501)
	tp_u := new_s2b_tp(mut st, 9502)
	root_excl := st.alloc_conditional_type(tp_t, tp_u, st.never_type, tp_t, 0, 0)
	m_excl := st.create_type_mapper([tp_t, tp_u], [abc, opt_c])
	lazy_excl := st.alloc_conditional_type(abc, opt_c, mem.nil_type_id, mem.nil_type_id,
		u32(root_excl), u32(m_excl))

	root_extr := st.alloc_conditional_type(tp_t, tp_u, tp_t, st.never_type, 0, 0)
	m_extr := st.create_type_mapper([tp_t, tp_u], [abc, ab])
	lazy_extr := st.alloc_conditional_type(abc, ab, mem.nil_type_id, mem.nil_type_id,
		u32(root_extr), u32(m_extr))

	prev_sf, prev_bf, prev_idx := c.enter_file(mem.FileId(1))
	fn_id, ret_v := find_return_ident(b.sf, 'v')
	assert fn_id != mem.nil_node_id && ret_v != mem.nil_node_id

	got_excl := c.get_flow_type_of_reference(ret_v, lazy_excl, lazy_excl, fn_id)
	assert c.is_type_identical_to(got_excl, opt_a)
	assert st.cond_branch_raw(st.get(lazy_excl), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_excl), false) == mem.nil_type_id

	got_extr := c.get_flow_type_of_reference(ret_v, lazy_extr, lazy_extr, fn_id)
	assert c.is_type_identical_to(got_extr, opt_a)
	assert st.cond_branch_raw(st.get(lazy_extr), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_extr), false) == mem.nil_type_id
	c.restore_file(prev_sf, prev_bf, prev_idx)
}

fn test_p14_s2b_checker_has_callable_contextual_type() {
	src := 'type LazyCtx = number;\nexport const fn_val: LazyCtx = (x) => x;\n'
	mut b := new_s2b_env(src)
	mut st := checker.new_type_store(false, b.atoms)
	mut syms := checker.new_shared_symbol_cache(b.env.symbols.len + 16)
	defer {
		syms.free()
		st.free()
		b.free()
	}

	tp_t := new_s2b_tp(mut st, 9601)
	fn_nn := make_s2b_sig_fn(mut st, []mem.TypeId{}, [st.number_type], st.number_type)
	root_cb := st.alloc_conditional_type(tp_t, st.string_type, fn_nn, fn_nn, 0, 0)
	m_cb := st.create_simple_type_mapper(tp_t, st.number_type)
	lazy_cb := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_cb), u32(m_cb))

	// Inject lazy_cb as the declared/resolved type of LazyCtx before checking.
	mut gid := checker.nil_global_symbol_id
	for i in 1 .. b.env.symbols.len {
		if b.env.symbols[i].name_atom == b.atoms.intern('LazyCtx') {
			gid = checker.GlobalSymbolId(i)
			break
		}
	}
	assert gid != checker.nil_global_symbol_id
	unsafe {
		syms.buf[gid] = (u64(lazy_cb) << 32) | u64(lazy_cb)
	}

	mut c := checker.new_checker(b.env, st, [5]checker.RelationCache{}, syms, .fast, true, 0,
		unsafe { nil })
	defer {
		c.free()
	}
	diags := c.check_source_file(0)
	// Must NOT panic or emit false TS7006 on x (has_callable_contextual_type sees fn_nn template).
	for d in diags {
		assert d.code != 7006
	}
	// Also verify unresolved 2-hop lazy conditional and non-callable lazy conditional do not panic.
	src2 := 'type LazyCtx2 = number;\nexport const fn_val2: LazyCtx2 = (x) => x;\n'
	mut b2 := new_s2b_env(src2)
	mut st2 := checker.new_type_store(false, b2.atoms)
	mut syms2 := checker.new_shared_symbol_cache(b2.env.symbols.len + 16)
	defer {
		syms2.free()
		st2.free()
		b2.free()
	}
	tp_t2 := new_s2b_tp(mut st2, 9611)
	fn_nn2 := make_s2b_sig_fn(mut st2, []mem.TypeId{}, [st2.number_type], st2.number_type)
	root_hop0 := st2.alloc_conditional_type(tp_t2, st2.string_type, fn_nn2, fn_nn2, 0, 0)
	m_hop1 := st2.create_simple_type_mapper(tp_t2, st2.number_type)
	lazy_hop1 := st2.alloc_conditional_type(tp_t2, st2.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_hop0), u32(m_hop1))
	lazy_hop2 := st2.alloc_conditional_type(tp_t2, st2.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(lazy_hop1), u32(m_hop1))
	mut gid2 := checker.nil_global_symbol_id
	for i in 1 .. b2.env.symbols.len {
		if b2.env.symbols[i].name_atom == b2.atoms.intern('LazyCtx2') {
			gid2 = checker.GlobalSymbolId(i)
			break
		}
	}
	assert gid2 != checker.nil_global_symbol_id
	unsafe {
		syms2.buf[gid2] = (u64(lazy_hop2) << 32) | u64(lazy_hop2)
	}
	mut c2 := checker.new_checker(b2.env, st2, [5]checker.RelationCache{}, syms2, .fast, true,
		0, unsafe { nil })
	defer {
		c2.free()
	}
	diags2 := c2.check_source_file(0)
	for d in diags2 {
		assert d.code != 7006
	}

	// Non-callable lazy conditional must emit TS7006 cleanly without panic or reading 0.
	src3 := 'type LazyCtx3 = number;\nexport const fn_val3: LazyCtx3 = (x) => x;\n'
	mut b3 := new_s2b_env(src3)
	mut st3 := checker.new_type_store(false, b3.atoms)
	mut syms3 := checker.new_shared_symbol_cache(b3.env.symbols.len + 16)
	defer {
		syms3.free()
		st3.free()
		b3.free()
	}
	tp_t3 := new_s2b_tp(mut st3, 9621)
	root_nc := st3.alloc_conditional_type(tp_t3, st3.string_type, st3.number_type,
		st3.boolean_type, 0, 0)
	m_nc := st3.create_simple_type_mapper(tp_t3, st3.number_type)
	lazy_nc := st3.alloc_conditional_type(tp_t3, st3.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_nc), u32(m_nc))
	mut gid3 := checker.nil_global_symbol_id
	for i in 1 .. b3.env.symbols.len {
		if b3.env.symbols[i].name_atom == b3.atoms.intern('LazyCtx3') {
			gid3 = checker.GlobalSymbolId(i)
			break
		}
	}
	assert gid3 != checker.nil_global_symbol_id
	unsafe {
		syms3.buf[gid3] = (u64(lazy_nc) << 32) | u64(lazy_nc)
	}
	mut c3 := checker.new_checker(b3.env, st3, [5]checker.RelationCache{}, syms3, .fast, true,
		0, unsafe { nil })
	defer {
		c3.free()
	}
	diags3 := c3.check_source_file(0)
	assert diags3.any(it.code == 7006)
}

struct S2bRaceWorker {
	env       &checker.ProgramEnv
	st        &checker.TypeStore
	cids      []mem.TypeId
	exp_t     []mem.TypeId
	exp_f     []mem.TypeId
	tp_ctx    mem.TypeId
	worker_id int
}

fn run_s2b_race_worker(w &S2bRaceWorker) {
	mut c := new_s2b_checker(w.env, w.st, w.worker_id)
	defer {
		c.free()
	}
	for i, cid in w.cids {
		if i > 0 {
			_ = c.is_type_identical_to(cid, w.cids[i - 1])
		}
		_ = c.is_type_assignable_to(cid, w.st.unknown_type)
		mut ctx := c.create_inference_context([w.tp_ctx])
		c.infer_types(mut ctx, w.st.string_type, cid, false, 0)
		_ = c.get_inferred_types(mut ctx)
		assert c.cond_true_type(cid) == w.exp_t[i]
		assert c.cond_false_type(cid) == w.exp_f[i]
		assert w.st.cond_branch_raw(w.st.get(cid), true) == w.exp_t[i]
		assert w.st.cond_branch_raw(w.st.get(cid), false) == w.exp_f[i]
	}
}

fn test_p14_s2b_concurrent_relate_and_infer_race() {
	mut b := new_s2b_env('export const __ok = 1;\n')
	mut st := checker.new_type_store(true, b.atoms)
	defer {
		st.free()
		b.free()
	}

	tp_t := new_s2b_tp(mut st, 9701)
	tp_u := new_s2b_tp(mut st, 9702)
	tp_ctx := new_s2b_tp(mut st, 9703)
	root := st.alloc_conditional_type(tp_t, st.string_type, tp_t, tp_u, 0, 0)
	cands := [st.number_type, st.boolean_type, st.void_type, st.undefined_type, st.null_type,
		st.never_type, st.unknown_type, st.big_int_type]
	n_conds := 48
	mut cids := []mem.TypeId{cap: n_conds}
	mut exp_t := []mem.TypeId{cap: n_conds}
	mut exp_f := []mem.TypeId{cap: n_conds}
	for i in 0 .. n_conds {
		tt := cands[i % cands.len]
		ft := cands[(i + 3) % cands.len]
		ck := st.get_number_literal_type(f64(i + 1), false)
		m := st.create_type_mapper([tp_t, tp_u], [tt, ft])
		cids << st.alloc_conditional_type(ck, st.string_type, mem.nil_type_id,
			mem.nil_type_id, u32(root), u32(m))
		exp_t << tt
		exp_f << ft
	}

	n_workers := 8
	mut threads := []thread{cap: n_workers}
	for wi in 0 .. n_workers {
		w := &S2bRaceWorker{
			env:       b.env
			st:        st
			cids:      cids
			exp_t:     exp_t
			exp_f:     exp_f
			tp_ctx:    tp_ctx
			worker_id: wi
		}
		threads << spawn run_s2b_race_worker(w)
	}
	threads.wait()

	for i, cid in cids {
		assert st.cond_branch_raw(st.get(cid), true) == exp_t[i]
		assert st.cond_branch_raw(st.get(cid), false) == exp_f[i]
	}
}
