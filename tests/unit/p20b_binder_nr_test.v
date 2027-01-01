module main

import src.ast
import src.binder
import src.mem
import src.module as tsmod
import src.parser

fn p20b_parse_and_bind(file_name string, src string, sk ast.ScriptKind) (mem.AtomTable, ast.SourceFileData, binder.BoundFile) {
	mut atoms := mem.new_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: file_name
		path:      '/${file_name}'
	}, src, sk, atoms, unsafe { nil })
	bf := binder.bind_source_file(&sf, tsmod.CompilerOptions{})
	return atoms, sf, bf
}

fn p20b_collect_nodes(sf &ast.SourceFileData, node mem.NodeId, kind ast.SyntaxKind, mut out []mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	if sf.kind(node) == kind {
		out << node
	}
	ast.for_each_child(&sf.tree, node, fn [sf, kind, mut out] (child mem.NodeId) bool {
		p20b_collect_nodes(sf, child, kind, mut out)
		return false
	})
}

fn p20b_collect_idents(sf &ast.SourceFileData, node mem.NodeId, text string, mut out []mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	if sf.kind(node) == .identifier && sf.tree.text_of(node) == text {
		out << node
	}
	ast.for_each_child(&sf.tree, node, fn [sf, text, mut out] (child mem.NodeId) bool {
		p20b_collect_idents(sf, child, text, mut out)
		return false
	})
}

fn test_p20b_pure_locals_and_conditional_type_scoping() {
	src := '
export function outer() {
	const x = 1;
	{
		const x = 2;
		const y = x;
		if (y > 0) {
			const z = x;
			void z;
		}
	}
	for (let i = 0; i < 3; i++) {
		const x = i;
		void x;
	}
	for (const k in { a: 1 }) {
		void k;
	}
	for (const v of [1, 2]) {
		void v;
	}
	switch (x) {
		case 1:
			const c = x;
			void c;
			break;
	}
	try {
		void x;
	} catch (err) {
		void err;
	}
	class C {
		static {
			const s = 1;
			void s;
		}
	}
	void C;
}
export type Unwrap<T> = T extends Promise<infer U> ? U : U;
export type AliasScope<A> = A extends object ? { [K in keyof A]: K } : never;
'
	mut atoms, mut sf, mut bf := p20b_parse_and_bind('scopes.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.has_locals_rank()
	nr := binder.new_name_resolver(&bf, tsmod.CompilerOptions{}, binder.nil_symbol_table_id)

	// Block shadowing: inner x resolves to inner const, not outer const.
	mut x_ids := []mem.NodeId{}
	p20b_collect_idents(&sf, sf.root, 'x', mut x_ids)
	assert x_ids.len >= 6
	outer_x := nr.resolve(x_ids[0], 'x', binder.sym_value)
	inner_x := nr.resolve(x_ids[1], 'x', binder.sym_value)
	y_rhs_x := nr.resolve(x_ids[2], 'x', binder.sym_value)
	nested_z_x := nr.resolve(x_ids[3], 'x', binder.sym_value)
	assert outer_x != mem.nil_symbol_id
	assert inner_x != mem.nil_symbol_id
	assert inner_x != outer_x
	assert y_rhs_x == inner_x
	assert nested_z_x == inner_x

	// for / for-in / for-of / case_block / catch_clause / class_static_block locals resolve.
	for name in ['i', 'k', 'v', 'c', 'err', 's'] {
		mut ids := []mem.NodeId{}
		p20b_collect_idents(&sf, sf.root, name, mut ids)
		assert ids.len >= 2
		sym := nr.resolve(ids[ids.len - 1], name, binder.sym_value)
		assert sym != mem.nil_symbol_id, 'expected ${name} to resolve'
	}

	// Conditional type `infer U` resolves ONLY in true_type, NOT in false_type.
	mut conds := []mem.NodeId{}
	p20b_collect_nodes(&sf, sf.root, .conditional_type, mut conds)
	assert conds.len >= 1
	cond_node := conds[0]
	true_ty := sf.tree.get_node_field_row(cond_node, &ast.slot_true_type)
	false_ty := sf.tree.get_node_field_row(cond_node, &ast.slot_false_type)
	assert nr.resolve(true_ty, 'U', binder.sym_type) != mem.nil_symbol_id
	assert nr.resolve(false_ty, 'U', binder.sym_type) == mem.nil_symbol_id

	// Type alias + mapped type locals resolve.
	mut a_ids := []mem.NodeId{}
	p20b_collect_idents(&sf, sf.root, 'A', mut a_ids)
	assert a_ids.len >= 2
	assert nr.resolve(a_ids[1], 'A', binder.sym_type) != mem.nil_symbol_id
	mut k_ids := []mem.NodeId{}
	p20b_collect_idents(&sf, sf.root, 'K', mut k_ids)
	assert k_ids.len >= 2
	assert nr.resolve(k_ids[1], 'K', binder.sym_type) != mem.nil_symbol_id

	bf.free()
	sf.free()
	atoms.free()
}

fn test_p20b_func_like_and_overflow_locals_and_special_scopes() {
	src := '
export function big<T>(a: number, b: string, c: boolean, d: T): T {
	const v1 = 1;
	const v2 = 2;
	const v3 = 3;
	const v4 = 4;
	const v5 = 5;
	const v6 = 6;
	const v7 = 7;
	const v8 = 8;
	const v9 = 9;
	return (v1 + v2 + v3 + v4 + v5 + v6 + v7 + v8 + v9 + a) ? d : d;
}
export const fe = function selfFn() {
	return selfFn;
};
export const ce = class SelfCls {
	m() { return SelfCls; }
};
export const arr = [1, 2] as const;
'
	mut atoms, mut sf, mut bf := p20b_parse_and_bind('func_ov.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.has_locals_rank()
	nr := binder.new_name_resolver(&bf, tsmod.CompilerOptions{}, binder.nil_symbol_table_id)

	// Overflow locals table (>8 entries) resolves via inlined/delegated lookup.
	mut v9_ids := []mem.NodeId{}
	p20b_collect_idents(&sf, sf.root, 'v9', mut v9_ids)
	assert v9_ids.len >= 2
	assert nr.resolve(v9_ids[1], 'v9', binder.sym_value) != mem.nil_symbol_id
	mut t_ids := []mem.NodeId{}
	p20b_collect_idents(&sf, sf.root, 'T', mut t_ids)
	assert t_ids.len >= 2
	assert nr.resolve(t_ids[1], 'T', binder.sym_type) != mem.nil_symbol_id

	// function_expression and class_expression self-names still work.
	mut sf_ids := []mem.NodeId{}
	p20b_collect_idents(&sf, sf.root, 'selfFn', mut sf_ids)
	assert sf_ids.len >= 2
	assert nr.resolve(sf_ids[1], 'selfFn', binder.sym_function) != mem.nil_symbol_id
	mut sc_ids := []mem.NodeId{}
	p20b_collect_idents(&sf, sf.root, 'SelfCls', mut sc_ids)
	assert sc_ids.len >= 2
	assert nr.resolve(sc_ids[1], 'SelfCls', binder.sym_class) != mem.nil_symbol_id

	// `as const` assertion returns nil symbol for `const`.
	mut as_nodes := []mem.NodeId{}
	p20b_collect_nodes(&sf, sf.root, .as_expression, mut as_nodes)
	assert as_nodes.len == 1
	assert nr.resolve(as_nodes[0], 'const', binder.sym_type) == mem.nil_symbol_id

	// Preserved across free_post_merge_tables & free_flows_after_check.
	bf.free_post_merge_tables()
	bf.free_flows_after_check()
	assert bf.has_locals_rank()
	assert nr.resolve(v9_ids[1], 'v9', binder.sym_value) != mem.nil_symbol_id

	// Double freeze & double free are safe.
	bf.freeze()
	assert bf.has_locals_rank()
	assert nr.resolve(v9_ids[1], 'v9', binder.sym_value) != mem.nil_symbol_id
	bf.free()
	bf.free()
	sf.free()
	atoms.free()
}

fn test_p20b_locals_rank_multi_word_dts_and_post_freeze_set() {
	// Generate >80 functions (>1000 AST nodes spanning many 64-uid bitmap words).
	mut buf := ''
	for i in 0 .. 85 {
		buf += 'export function f${i}(p${i}: number) { if (p${i} > 0) { return p${i}; } { const local${i} = p${i}; return local${i}; } }\n'
	}
	mut atoms, mut sf, mut bf := p20b_parse_and_bind('many.ts', buf, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.has_locals_rank()
	assert bf.locals_rank_cap() > 512

	nr := binder.new_name_resolver(&bf, tsmod.CompilerOptions{}, binder.nil_symbol_table_id)
	for i in [0, 1, 31, 32, 63, 64, 84] {
		mut ids := []mem.NodeId{}
		p20b_collect_idents(&sf, sf.root, 'local${i}', mut ids)
		assert ids.len == 2
		assert nr.resolve(ids[1], 'local${i}', binder.sym_value) != mem.nil_symbol_id
	}

	// Post-freeze set_locals overwrite on existing ranked node.
	orig_root_tbl := bf.locals_of(sf.root)
	assert orig_root_tbl != binder.nil_symbol_table_id
	bf.set_locals(sf.root, orig_root_tbl)
	assert bf.locals_of(sf.root) == orig_root_tbl

	// Post-freeze set_locals on a node that previously had no locals (falls back safely).
	mut if_blocks := []mem.NodeId{}
	p20b_collect_nodes(&sf, sf.root, .block, mut if_blocks)
	mut empty_blk := mem.nil_node_id
	for blk in if_blocks {
		if bf.locals_of(blk) == binder.nil_symbol_table_id {
			empty_blk = blk
			break
		}
	}
	assert empty_blk != mem.nil_node_id
	new_tbl := bf.symbol_tables.alloc(2)
	bf.set_locals(empty_blk, new_tbl)
	assert bf.locals_of(empty_blk) == new_tbl

	bf.free()
	sf.free()
	atoms.free()

	// .d.ts preserves u_locals for lib_snapshot compatibility.
	mut atoms_d, mut sf_d, mut bf_d := p20b_parse_and_bind('types.d.ts', 'export declare function g(x: number): number;\n', .ts)
	assert sf_d.is_declaration_file
	assert !bf_d.has_locals_rank()
	assert bf_d.u_locals.count() > 0
	assert bf_d.locals_of(sf_d.root) != binder.nil_symbol_table_id
	bf_d.free()
	sf_d.free()
	atoms_d.free()

	// Empty .ts file allocates neither locals_rank nor u_locals.
	mut atoms_e, mut sf_e, mut bf_e := p20b_parse_and_bind('empty.ts', '', .ts)
	assert !bf_e.has_locals_rank()
	assert bf_e.u_locals.count() == 0
	bf_e.free()
	sf_e.free()
	atoms_e.free()
}

fn test_p20b_has_mod_decls_cache_bits() {
	// Script without module declarations -> cached false (1).
	mut a1, mut sf1, mut bf1 := p20b_parse_and_bind('script.ts', 'const onlyVal = 1;\n', .ts)
	assert bf1.has_mod_decls_cached() == 1
	assert bf1.has_mod_decls() == false
	bf1.free()
	sf1.free()
	a1.free()

	// Script with namespace declaration -> cached true (2).
	mut a2, mut sf2, mut bf2 := p20b_parse_and_bind('ns.ts', 'namespace N { export const a = 1; }\n', .ts)
	assert bf2.has_mod_decls_cached() == 2
	assert bf2.has_mod_decls() == true
	bf2.free()
	sf2.free()
	a2.free()

	// External module -> matches compute_bf_has_mod_decls() (root carries sym_value_module).
	mut a3, mut sf3, mut bf3 := p20b_parse_and_bind('mod.ts', 'export const x = 1;\n', .ts)
	assert bf3.has_mod_decls_cached() == 2
	assert bf3.has_mod_decls() == true
	bf3.free()
	sf3.free()
	a3.free()

	// Unfrozen synthetic BoundFile -> cached == 0, read-only scan still accurate.
	mut raw_bf := binder.BoundFile{}
	raw_bf.symbols = binder.new_symbol_slab(4)
	assert raw_bf.has_mod_decls_cached() == 0
	assert raw_bf.has_mod_decls() == false
	_ = raw_bf.symbols.alloc(binder.sym_namespace_module, mem.empty_atom_id)
	assert raw_bf.has_mod_decls_cached() == 0
	assert raw_bf.has_mod_decls() == true
	raw_bf.freeze()
	assert raw_bf.has_mod_decls_cached() == 2
	assert raw_bf.has_mod_decls() == true
	raw_bf.free()
}
