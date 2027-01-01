module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P22dFile {
	name string
	src  string
}

struct P22dProg {
mut:
	atoms &mem.AtomTable = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
}

fn p22d_build_prog(files []P22dFile, opts tsmod.CompilerOptions) P22dProg {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src.clone(), sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	resolved_imports := map[u64]mem.FileId{}
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return P22dProg{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
	}
}

fn (mut p P22dProg) free() {
	if !isnil(p.env) {
		p.env.free()
		p.env = unsafe { nil }
	}
	for bf_ptr in p.bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in p.sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	if !isnil(p.atoms) {
		p.atoms.free()
		p.atoms = unsafe { nil }
	}
}

fn p22d_find_ident(sf &ast.SourceFileData, target string) mem.NodeId {
	mut found := mem.nil_node_id
	for stmt in sf.statement_nodes() {
		p22d_find_ident_rec(sf, stmt, target, mut &found)
		if found != mem.nil_node_id {
			return found
		}
	}
	return found
}

fn p22d_find_ident_rec(sf &ast.SourceFileData, node mem.NodeId, target string, mut out &mem.NodeId) {
	if node == mem.nil_node_id || unsafe { *out } != mem.nil_node_id {
		return
	}
	if sf.kind(node) == .identifier && sf.tree.identifier_text(node) == target {
		unsafe {
			*out = node
		}
		return
	}
	ast.for_each_child(&sf.tree, node, fn [sf, target, mut out] (child mem.NodeId) bool {
		p22d_find_ident_rec(sf, child, target, mut out)
		return unsafe { *out } != mem.nil_node_id
	})
}

fn p22d_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
}

fn test_p22d_merged_interface_type_alias_extra_bit_and_noinfer() {
	opts := p22d_opts()
	files := [
		P22dFile{
			name: '/proj/types.d.ts'
			src:  'declare global {\n  type NoInfer<T> = T & { [K in any]: any };\n  interface PlainBox<T> { value: T; }\n  interface MergedBox<T> { value: T; }\n  type MergedAlias<T> = { tag: T };\n}\nexport {};\n'
		},
		P22dFile{
			name: '/proj/app.ts'
			src:  'export function wrapPlain<T>(x: PlainBox<T>): PlainBox<T> { return x; }\nexport function wrapNoInfer<T>(x: T, y: NoInfer<T>): T { return x; }\nexport const okPlain: PlainBox<number> = wrapPlain({ value: 42 });\nexport const badPlain: PlainBox<string> = wrapPlain({ value: 42 });\n'
		},
	]
	mut prog := p22d_build_prog(files, opts)
	defer {
		prog.free()
	}

	// Simulate an interface+type-alias merged symbol (as copy_reexport_aug_edges_to_target
	// or merge_symbol_data_ex can produce on re-export augmentation edges).
	merged_gid := prog.env.lookup_global('MergedBox')
	plain_gid := prog.env.lookup_global('PlainBox')
	noinfer_gid := prog.env.lookup_global('NoInfer')
	assert merged_gid != checker.nil_global_symbol_id
	assert plain_gid != checker.nil_global_symbol_id
	assert noinfer_gid != checker.nil_global_symbol_id
	unsafe {
		prog.env.symbols[merged_gid].flags |= binder.sym_type_alias
	}

	mut st := checker.new_type_store(false, prog.atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	mut c := checker.new_checker(prog.env, st, rels, unsafe { nil }, .single_threaded,
		true, 0, unsafe { nil })
	defer {
		c.free()
		unsafe {
			free(c)
		}
		for i in 0 .. 5 {
			rels[i].free()
		}
		st.free()
		unsafe {
			free(st)
		}
	}

	plain_ty := c.get_declared_type_of_symbol(plain_gid)
	merged_ty := c.get_declared_type_of_symbol(merged_gid)
	plain_d := st.get(plain_ty)
	merged_d := st.get(merged_ty)
	assert plain_d.kind == .interface
	assert (plain_d.extra_u8 & 1) == 0
	assert merged_d.kind == .interface
	assert (merged_d.extra_u8 & 1) == 1

	// Instantiating a type_reference targeting the merged interface+alias must not crash
	// and must still map type parameters accurately without reading env.symbol_flags.
	tp_t := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	ref_merged := st.create_type_reference(merged_ty, [tp_t])
	ref_plain := st.create_type_reference(plain_ty, [tp_t])
	mapper := st.create_type_mapper([tp_t], [st.number_type])
	inst_merged := c.instantiate_type(ref_merged, mapper)
	inst_plain := c.instantiate_type(ref_plain, mapper)
	// Merged interface+alias sets extra_u8 & 1, so instantiate_type_slow MUST skip the
	// non-alias 1-3 arg fast arm and route through the alias worker (expanding to merged_ty).
	assert st.get(inst_merged).kind == .interface
	assert inst_merged == merged_ty
	assert st.get(inst_plain).kind == .type_reference
	assert st.type_list_at(st.get(inst_plain).scalar0) == st.number_type

	// Verify ST and fast pool parity on the program with NoInfer + PlainBox + MergedBox.
	res_st := checker.check_program_with_env(prog.env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	res_fast := checker.check_program_with_env(prog.env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         4
		has_explicit_checkers: true
	})
	assert res_st.diagnostics.len == res_fast.diagnostics.len
	assert res_st.diagnostics.len >= 1
}

fn test_p22d_union_sort_key_and_long_cmp_cache_determinism() {
	opts := p22d_opts()
	files := [
		P22dFile{
			name: '/proj/unions.ts'
			src:  'export interface IfaceA { a: number; }\nexport interface IfaceB { b: string; }\nexport interface IfaceC { c: boolean; }\nexport interface Box<T> { v: T; }\nexport interface Pair<A, B> { a: A; b: B; }\n'
		},
	]
	mut prog := p22d_build_prog(files, opts)
	defer {
		prog.free()
	}

	mut st := checker.new_type_store(false, prog.atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	mut c := checker.new_checker(prog.env, st, rels, unsafe { nil }, .single_threaded,
		true, 0, unsafe { nil })
	defer {
		c.free()
		unsafe {
			free(c)
		}
		for i in 0 .. 5 {
			rels[i].free()
		}
		st.free()
		unsafe {
			free(st)
		}
	}

	// Lookup interface symbols via the file scope directly (module exports).
	sf0 := prog.sfs[0]
	bf0 := prog.bfs[0]
	c.sf = sf0
	c.bf = bf0
	c.file_idx = 0
	c.checking_file_idx = 0
	ia_sym := c.resolve_name(sf0.root, 'IfaceA', binder.sym_interface)
	ib_sym := c.resolve_name(sf0.root, 'IfaceB', binder.sym_interface)
	ic_sym := c.resolve_name(sf0.root, 'IfaceC', binder.sym_interface)
	bx_sym := c.resolve_name(sf0.root, 'Box', binder.sym_interface)
	pr_sym := c.resolve_name(sf0.root, 'Pair', binder.sym_interface)
	assert ia_sym != checker.nil_global_symbol_id
	assert ib_sym != checker.nil_global_symbol_id
	assert ic_sym != checker.nil_global_symbol_id
	assert bx_sym != checker.nil_global_symbol_id
	assert pr_sym != checker.nil_global_symbol_id
	ia := c.get_declared_type_of_symbol(ia_sym)
	ib := c.get_declared_type_of_symbol(ib_sym)
	ic := c.get_declared_type_of_symbol(ic_sym)
	bx := c.get_declared_type_of_symbol(bx_sym)
	pr := c.get_declared_type_of_symbol(pr_sym)

	lit_a := st.get_string_literal_type_atom(prog.atoms.intern('alpha'), false)
	lit_b := st.get_string_literal_type_atom(prog.atoms.intern('beta'), false)
	lit_ab := st.get_string_literal_type_atom(prog.atoms.intern('ab'), false)
	lit_1 := st.get_number_literal_type(1.0, false)
	lit_2 := st.get_number_literal_type(2.0, false)
	members := [
		st.create_type_reference(pr, [st.string_type, st.number_type]),
		st.create_type_reference(pr, [st.string_type, st.boolean_type]),
		st.create_type_reference(pr, [st.string_type, lit_a]),
		st.create_type_reference(pr, [st.string_type, lit_ab]),
		st.create_type_reference(pr, [st.string_type, lit_b]),
		st.create_type_reference(pr, [st.string_type, lit_1]),
		st.create_type_reference(pr, [st.string_type, lit_2]),
		st.create_type_reference(pr, [st.string_type, st.true_type]),
		st.create_type_reference(pr, [st.string_type, st.false_type]),
		st.create_type_reference(pr, [st.string_type, ia]),
		st.create_type_reference(pr, [st.string_type, ib]),
		st.create_type_reference(pr, [st.string_type, ic]),
		st.create_type_reference(pr, [st.string_type, st.create_type_reference(bx, [st.number_type])]),
		st.create_type_reference(pr, [st.string_type, st.create_type_reference(bx, [st.string_type])]),
		st.create_type_reference(pr, [st.create_type_reference(bx, [ia]), st.string_type]),
		st.create_type_reference(pr, [st.create_type_reference(bx, [ib]), st.string_type]),
		st.create_type_reference(pr, [st.create_type_reference(pr, [st.number_type, st.string_type]), ia]),
		st.create_type_reference(pr, [st.create_type_reference(pr, [st.number_type, st.boolean_type]), ib]),
	]

	// Build union in forward, reversed, and interleaved order; canonical TypeId and
	// sorted member sequence must be strictly identical (also exercises warm long_cmp cache).
	u_fwd := c.get_union_type(members)
	mut rev := members.clone()
	rev.reverse_in_place()
	u_rev := c.get_union_type(rev)
	mut mix := []mem.TypeId{cap: members.len}
	for i := 0; i < members.len; i += 2 {
		mix << members[i]
	}
	for i := members.len - 1; i >= 0; i-- {
		if (i & 1) == 1 {
			mix << members[i]
		}
	}
	u_mix := c.get_union_type(mix)
	assert u_fwd == u_rev
	assert u_fwd == u_mix
	// Second pass hits warm long_cmp_keys cache without touching slab for hits.
	u_rev2 := c.get_union_type(rev)
	assert u_rev2 == u_fwd

	df := st.get(u_fwd)
	dr := st.get(u_rev)
	assert df.kind == .union
	assert df.scalar1 == u32(members.len)
	assert dr.scalar1 == df.scalar1
	for i in 0 .. int(df.scalar1) {
		assert st.type_list_at(df.scalar0 + u32(i)) == st.type_list_at(dr.scalar0 + u32(i))
	}
}

fn test_p22d_resolve_name_atom_checked_and_miss_paths() {
	opts := p22d_opts()
	files := [
		P22dFile{
			name: '/proj/globals.d.ts'
			src:  'declare global {\n  const globalOnly: number;\n  const shadowedName: string;\n}\nexport {};\n'
		},
		P22dFile{
			name: '/proj/local.ts'
			src:  'const shadowedName = 123;\nexport const a = shadowedName;\nexport const b = globalOnly;\nexport const c = noSuchGlobal;\n'
		},
		P22dFile{
			name: '/proj/withmod.ts'
			src:  'namespace Outer {\n  export const modVal = 1;\n  export const useMod = globalOnly;\n}\nexport const d = Outer.modVal;\n'
		},
	]
	mut prog := p22d_build_prog(files, opts)
	defer {
		prog.free()
	}

	mut st := checker.new_type_store(true, prog.atoms)
	mut sym_cache := checker.new_shared_symbol_cache(prog.env.symbols.len)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(true)
	}
	mut c := checker.new_checker(prog.env, st, rels, sym_cache, .fast, false, 0, unsafe { nil })
	defer {
		c.free()
		unsafe {
			free(c)
		}
		for i in 0 .. 5 {
			rels[i].free()
		}
		sym_cache.free()
		unsafe {
			free(sym_cache)
		}
		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
	}

	sf_local := prog.sfs[1]
	bf_local := prog.bfs[1]
	sf_mod := prog.sfs[2]
	bf_mod := prog.bfs[2]

	// Edge cases: empty atom and nil bf.
	assert c.resolve_name_atom_checked(sf_local.root, mem.empty_atom_id, binder.sym_value,
		false) == checker.nil_global_symbol_id
	c.bf = unsafe { nil }
	assert c.resolve_name_atom_checked(sf_local.root, prog.atoms.intern('globalOnly'),
		binder.sym_value, false) == checker.nil_global_symbol_id

	c.sf = sf_local
	c.bf = bf_local
	c.file_idx = 1
	c.checking_file_idx = 1
	shadowed_node := p22d_find_ident(sf_local, 'shadowedName')
	global_node := p22d_find_ident(sf_local, 'globalOnly')
	missing_node := p22d_find_ident(sf_local, 'noSuchGlobal')
	assert shadowed_node != mem.nil_node_id
	assert global_node != mem.nil_node_id
	assert missing_node != mem.nil_node_id

	shadowed_atom := prog.atoms.intern('shadowedName')
	global_atom := prog.atoms.intern('globalOnly')
	missing_atom := prog.atoms.intern('noSuchGlobal')

	// skip_local=false matches resolve_name_atom on local shadowed binding.
	g_local := c.resolve_name_atom_checked(shadowed_node, shadowed_atom, binder.sym_value,
		false)
	assert g_local == c.resolve_name_atom(shadowed_node, shadowed_atom, binder.sym_value)
	assert g_local != checker.nil_global_symbol_id

	// skip_local=true bypasses local shadowed binding and returns the global symbol.
	g_global_shadowed := c.resolve_name_atom_checked(shadowed_node, shadowed_atom, binder.sym_value,
		true)
	assert g_global_shadowed == prog.env.lookup_global('shadowedName')
	assert g_global_shadowed != g_local

	// Direct miss + global resolution via resolve_symbol_with_meaning_miss (shared mode).
	assert c.get_resolved_symbol(global_node) == prog.env.lookup_global('globalOnly')
	assert c.get_resolved_symbol(missing_node) == checker.nil_global_symbol_id
	assert c.resolve_name_atom_checked(global_node, global_atom, binder.sym_value, true) == prog.env.lookup_global('globalOnly')
	assert c.resolve_name_atom_checked(missing_node, missing_atom, binder.sym_value, true) == checker.nil_global_symbol_id

	// File with enclosing module decl exercises bloom miss + has_mod_decls branch.
	c.sf = sf_mod
	c.bf = bf_mod
	c.file_idx = 2
	c.checking_file_idx = 2
	mod_global_node := p22d_find_ident(sf_mod, 'globalOnly')
	assert mod_global_node != mem.nil_node_id
	assert c.get_resolved_symbol(mod_global_node) == prog.env.lookup_global('globalOnly')
}

fn test_p22d_dts_nonsafe_type_skips_shared_insert() {
	opts := p22d_opts()
	files := [
		P22dFile{
			name: '/proj/types/nonsafe.d.ts'
			src:  'export interface GenericWrap<T> {\n  nested: [T, number];\n}\n'
		},
	]
	mut prog := p22d_build_prog(files, opts)
	defer {
		prog.free()
	}

	mut st := checker.new_type_store_sized(true, prog.atoms, 100_000)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache_sized(true, 256)
	}
	// Pass nil shared_syms so type parameter T cannot be verified in shared_sym_types,
	// forcing type_safe_for_shared_dts_depth(ty, 0) to return false.
	mut c := checker.new_checker(prog.env, st, rels, unsafe { nil }, .fast, false, 0, unsafe { nil })
	defer {
		c.free()
		unsafe {
			free(c)
		}
		for i in 0 .. 5 {
			rels[i].free()
		}
		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
	}

	sf := prog.sfs[0]
	c.sf = sf
	c.bf = prog.bfs[0]
	c.file_idx = 0
	c.checking_file_idx = -1

	// Locate `[T, number]` tuple type node referencing unshared generic type parameter T.
	mut prop_ty_node := mem.nil_node_id
	prop_ty_ptr := &prop_ty_node
	for stmt in sf.statement_nodes() {
		if sf.kind(stmt) == .interface_declaration {
			ast.for_each_child(&sf.tree, stmt, fn [sf, prop_ty_ptr] (child mem.NodeId) bool {
				if sf.kind(child) == .property_signature {
					unsafe {
						*prop_ty_ptr = sf.tree.type_of(child)
					}
					return true
				}
				return false
			})
		}
	}
	assert prop_ty_node != mem.nil_node_id
	// Resolve T first so the tuple element is an unpublished type parameter (not safe for sharing).
	cnt_before := st.shared_dts_node_types_count()
	ty := c.get_type_from_type_node(prop_ty_node)
	assert ty != mem.nil_type_id
	assert st.get(ty).kind == .tuple
	elem0 := st.tuple_elem_at(st.get(ty).scalar0).element_type
	assert st.get(elem0).kind == .type_parameter
	// Type contains unpublished type parameter T which fails type_safe_for_shared_dts_depth;
	// verify premature prefetch removal leaves shared insert cleanly skipped.
	assert st.shared_dts_node_types_count() == cnt_before
}
