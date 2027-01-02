module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P19fFile {
	name string
	src  string
}

struct P19fProg {
mut:
	atoms &mem.AtomTable = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
}

fn p19f_build_prog(files []P19fFile, opts tsmod.CompilerOptions) P19fProg {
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
	return P19fProg{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
	}
}

fn (mut p P19fProg) free() {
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

fn collect_ident_nodes(sf &ast.SourceFileData, target string) []mem.NodeId {
	mut out := []mem.NodeId{cap: 32}
	for stmt in sf.statement_nodes() {
		collect_ident_nodes_rec(sf, stmt, target, mut out)
	}
	return out
}

fn collect_ident_nodes_rec(sf &ast.SourceFileData, node mem.NodeId, target string, mut out []mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	if sf.kind(node) == .identifier && sf.tree.identifier_text(node) == target {
		out << node
	}
	ast.for_each_child(&sf.tree, node, fn [sf, target, mut out] (child mem.NodeId) bool {
		collect_ident_nodes_rec(sf, child, target, mut out)
		return false
	})
}

fn node_dense_id(sf &ast.SourceFileData, node mem.NodeId) u32 {
	return sf.tree.pool.get_header(node).id
}

fn test_p19f_st_cur_sym_direct_index_and_isolation() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
	files := [
		P19fFile{
			name: '/proj/a.ts'
			src:  'const alpha = 1;\nexport const useA = alpha + alpha;\nexport const missA = missingSym;\n'
		},
		P19fFile{
			name: '/proj/b.ts'
			src:  'const beta = "x";\nexport const useB = beta + beta;\nexport const missB = missingSym;\n'
		},
		P19fFile{
			name: '/proj/types.d.ts'
			src:  'declare const dtsVal: number;\nexport type DtsUse = typeof dtsVal;\n'
		},
	]
	mut prog := p19f_build_prog(files, opts)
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
		st.free()
		unsafe {
			free(st)
		}
	}

	assert isnil(c.st_cur_sym)
	assert c.st_cur_sym_file == -2

	sf_a := prog.sfs[0]
	sf_b := prog.sfs[1]
	sf_d := prog.sfs[2]

	alpha_refs := collect_ident_nodes(sf_a, 'alpha')
	miss_a_refs := collect_ident_nodes(sf_a, 'missingSym')
	beta_refs := collect_ident_nodes(sf_b, 'beta')
	miss_b_refs := collect_ident_nodes(sf_b, 'missingSym')
	dts_refs := collect_ident_nodes(sf_d, 'dtsVal')
	assert alpha_refs.len >= 2
	assert miss_a_refs.len == 1
	assert beta_refs.len >= 2
	assert miss_b_refs.len == 1
	assert dts_refs.len >= 1

	alpha_use := alpha_refs[alpha_refs.len - 1]
	beta_use := beta_refs[beta_refs.len - 1]
	miss_a := miss_a_refs[0]
	miss_b := miss_b_refs[0]
	dts_use := dts_refs[dts_refs.len - 1]

	// Resolve in file A as checking_file_idx = 0 (mtag == 1).
	c.sf = sf_a
	c.bf = prog.bfs[0]
	c.file_idx = 0
	c.checking_file_idx = 0
	rsym_before := st.resolved_sym_cache.count()
	sym_a1 := c.get_resolved_symbol(alpha_use)
	assert sym_a1 != checker.nil_global_symbol_id
	assert !isnil(c.st_cur_sym)
	assert c.st_cur_sym_file == 0
	assert voidptr(c.st_cur_sym_sf) == voidptr(sf_a)
	assert st.resolved_sym_cache.count() == rsym_before
	assert unsafe { c.st_cur_sym[node_dense_id(sf_a, alpha_use)] } == u32(sym_a1) + 1
	// Cache hit path returns identical symbol.
	assert c.get_resolved_symbol(alpha_use) == sym_a1
	// Nil resolution caches sentinel 1 without touching resolved_sym_cache.
	assert c.get_resolved_symbol(miss_a) == checker.nil_global_symbol_id
	assert unsafe { c.st_cur_sym[node_dense_id(sf_a, miss_a)] } == 1
	assert st.resolved_sym_cache.count() == rsym_before

	// Cross-file hop into file B while checking_file_idx remains 0 must NOT wipe or pollute st_cur_sym.
	prev_sf, prev_bf, prev_idx := c.enter_file(sf_b.file_id)
	assert c.file_idx == 1
	assert c.checking_file_idx == 0
	sym_b_cross := c.get_resolved_symbol(beta_use)
	assert sym_b_cross != checker.nil_global_symbol_id
	assert sym_b_cross != sym_a1
	assert c.st_cur_sym_file == 0
	assert voidptr(c.st_cur_sym_sf) == voidptr(sf_a)
	assert unsafe { c.st_cur_sym[node_dense_id(sf_a, alpha_use)] } == u32(sym_a1) + 1
	assert st.resolved_sym_cache.count() == rsym_before + 1
	c.restore_file(prev_sf, prev_bf, prev_idx)
	assert c.get_resolved_symbol(alpha_use) == sym_a1

	// mtag != 1 (get_resolved_type_symbol) stays in resolved_sym_cache, not st_cur_sym.
	rsym_mid := st.resolved_sym_cache.count()
	_ = c.get_resolved_type_symbol(alpha_use, binder.sym_value | binder.sym_alias)
	assert st.resolved_sym_cache.count() == rsym_mid + 1

	// Switch checking_file_idx to file B: st_cur_sym must re-prepare and never return stale file A symbols.
	c.sf = sf_b
	c.bf = prog.bfs[1]
	c.file_idx = 1
	c.checking_file_idx = 1
	sym_b_cur := c.get_resolved_symbol(beta_use)
	assert sym_b_cur == sym_b_cross
	assert c.st_cur_sym_file == 1
	assert voidptr(c.st_cur_sym_sf) == voidptr(sf_b)
	assert c.get_resolved_symbol(miss_b) == checker.nil_global_symbol_id
	assert unsafe { c.st_cur_sym[node_dense_id(sf_b, miss_b)] } == 1

	// Declaration files (.d.ts) stay in resolved_sym_cache even when file_idx == checking_file_idx.
	c.sf = sf_d
	c.bf = prog.bfs[2]
	c.file_idx = 2
	c.checking_file_idx = 2
	rsym_pre_dts := st.resolved_sym_cache.count()
	sym_d := c.get_resolved_symbol(dts_use)
	assert sym_d != checker.nil_global_symbol_id
	assert st.resolved_sym_cache.count() == rsym_pre_dts + 1

	// check_source_file clears st_cur_sym_file back to -2 on return (prev_checking was -1).
	c.checking_file_idx = -1
	_ = c.check_source_file(0)
	assert c.checking_file_idx == -1
	assert c.st_cur_sym_file == -2
	assert isnil(c.st_cur_sym_sf)
	_ = c.check_source_file(1)
	assert c.checking_file_idx == -1
	assert c.st_cur_sym_file == -2
	assert isnil(c.st_cur_sym_sf)
}

fn test_p19f_st_cur_sym_unused_and_parity_and_fast_nil() {
	opts := tsmod.CompilerOptions{
		strict:               .ts_true
		strict_null_checks:   .ts_true
		no_unused_locals:     .ts_true
		no_unused_parameters: .ts_true
		no_lib:               .ts_true
		skip_lib_check:       .ts_true
	}
	files := [
		P19fFile{
			name: '/proj/u1.ts'
			src:  'const usedLocal = 1;\nconst unusedLocal = 2;\nexport function f(usedP: number, unusedP: string) { return usedLocal + usedP; }\n'
		},
		P19fFile{
			name: '/proj/u2.ts'
			src:  'import { f } from "./u1";\nexport const x = f(1, "a");\nexport const bad: string = x;\n'
		},
	]
	mut prog := p19f_build_prog(files, opts)
	defer {
		prog.free()
	}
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
	assert res_st.diagnostics.len > 0
	assert res_st.diagnostics.len == res_fast.diagnostics.len

	// Verify --fast mode lazily allocates gen-stamped st_cur_sym on lookup.
	mut st_shared := checker.new_type_store_sized(true, prog.atoms, 10_000)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache_sized(true, 128)
	}
	mut c_fast := checker.new_checker(prog.env, st_shared, rels, unsafe { nil }, .fast,
		false, 0, unsafe { nil })
	assert isnil(c_fast.st_cur_sym)
	c_fast.sf = prog.sfs[0]
	c_fast.bf = prog.bfs[0]
	c_fast.file_idx = 0
	c_fast.checking_file_idx = 0
	refs := collect_ident_nodes(prog.sfs[0], 'usedLocal')
	assert refs.len >= 2
	_ = c_fast.get_resolved_symbol(refs[refs.len - 1])
	assert !isnil(c_fast.st_cur_sym)
	c_fast.free()
	unsafe {
		free(c_fast)
	}
	for i in 0 .. 5 {
		rels[i].free()
	}
	st_shared.reclaim_retired()
	st_shared.free()
	unsafe {
		free(st_shared)
	}
}

fn test_p19f_union_cmp_struct_top_weak_order() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
	files := [
		P19fFile{
			name: '/proj/unions.ts'
			src:  '
type Pair<A, B> = [A, B];
type U1 = Pair<number, string> | Pair<string, number> | Pair<boolean, number> | Pair<number, boolean>;
type U2 = Pair<number, boolean> | Pair<boolean, number> | Pair<string, number> | Pair<number, string>;
type Deep<T> = { a: { b: { c: T } } };
type D1 = Deep<1> | Deep<2> | Deep<3> | Deep<4>;
type D2 = Deep<4> | Deep<3> | Deep<2> | Deep<1>;
export const okU: U1 = null as unknown as U2;
export const okU2: U2 = null as unknown as U1;
export const okD: D1 = null as unknown as D2;
export const okD2: D2 = null as unknown as D1;
export const badU: number = null as unknown as U1;
export const badD: number = null as unknown as D1;
'
		},
	]
	mut prog := p19f_build_prog(files, opts)
	defer {
		prog.free()
	}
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
	assert res_st.diagnostics.len == 2
	assert res_fast.diagnostics.len == res_st.diagnostics.len
}
