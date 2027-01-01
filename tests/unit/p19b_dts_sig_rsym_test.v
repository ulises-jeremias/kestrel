module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import strings
import sync

struct P19bFile {
	name string
	src  string
}

fn p19b_check_files(files []P19bFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

struct P19bWorkerCtx {
	env       &checker.ProgramEnv        = unsafe { nil }
	store     &checker.TypeStore         = unsafe { nil }
	sym_cache &checker.SharedSymbolCache = unsafe { nil }
	rels      [5]checker.RelationCache
	type_node mem.NodeId
	id_node   mem.NodeId
	bad_tp    mem.TypeId
	file_id   mem.FileId
mut:
	out_ty  [8]u32
	out_sym [8]u32
}

fn p19b_worker_run(ctx &P19bWorkerCtx, wid int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut mc := unsafe { ctx }
	mut c := checker.new_checker(mc.env, mc.store, mc.rels, mc.sym_cache, .fast, false,
		wid, unsafe { nil })
	defer {
		c.free()
		unsafe {
			free(c)
		}
	}
	c.sf = mc.env.source_file(mc.file_id)
	c.bf = mc.env.bound_file(mc.file_id)
	c.file_idx = mc.env.file_index(mc.file_id)
	c.checking_file_idx = -1
	ty := c.get_type_from_type_node(mc.type_node)
	assert ty != mem.nil_type_id
	assert ty != mc.bad_tp
	sym := c.get_resolved_symbol(mc.id_node)
	assert sym != checker.nil_global_symbol_id
	unsafe {
		mc.out_ty[wid] = u32(ty)
		mc.out_sym[wid] = u32(sym)
	}
}

fn test_p19b_dts_symmetric_bounds_and_parity() {
	// Build a .d.ts type node with 80 properties (exceeds old read cap of 64, within 256)
	// and a depth-20 nested array/object type (exceeds old read depth of 16, within 32).
	mut dts_sb := strings.new_builder(4096)
	dts_sb.writeln('declare module "p19bbig" {')
	dts_sb.write_string('  export type Wide80 = { ')
	for i in 0 .. 80 {
		dts_sb.write_string('p${i}: number; ')
	}
	dts_sb.writeln('};')
	mut deep := 'string'
	for _ in 0 .. 20 {
		deep = '{ next: ${deep} }'
	}
	dts_sb.writeln('  export type Deep20 = ${deep};')
	dts_sb.writeln('  export const makeWide: () => Wide80;')
	dts_sb.writeln('  export const makeDeep: () => Deep20;')
	dts_sb.writeln('}')

	mut files := [
		P19bFile{
			name: '/proj/types/p19bbig.d.ts'
			src:  dts_sb.str()
		},
	]
	for w in 0 .. 8 {
		mut sb := strings.new_builder(1024)
		sb.writeln('import { Wide80, Deep20, makeWide, makeDeep } from "p19bbig";')
		sb.writeln('export const w_${w}: Wide80 = makeWide();')
		sb.writeln('export const d_${w}: Deep20 = makeDeep();')
		sb.writeln('export const ok_p_${w}: number = w_${w}.p79;')
		sb.writeln('export const bad_p_${w}: string = w_${w}.p79;')
		sb.writeln('export const bad_d_${w}: number = d_${w};')
		files << P19bFile{
			name: '/proj/src/w${w}.ts'
			src:  sb.str()
		}
	}
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
	res_st := p19b_check_files(files, opts, .single_threaded, 1)
	res_fast := p19b_check_files(files, opts, .fast, 8)
	assert res_st.diagnostics.len == 16
	assert res_fast.diagnostics.len == res_st.diagnostics.len
}

fn find_first_type_alias_type_and_id(sf &ast.SourceFileData) (mem.NodeId, mem.NodeId) {
	stmts := sf.statement_nodes()
	for st in stmts {
		if sf.kind(st) == .type_alias_declaration {
			ty_node := sf.tree.type_of(st)
			name_node := sf.tree.name_of(st)
			if ty_node != mem.nil_node_id && name_node != mem.nil_node_id {
				return ty_node, name_node
			}
		}
	}
	return mem.nil_node_id, mem.nil_node_id
}

fn test_p19b_had_dts_hit_no_reinsert_and_8_thread_race() {
	// Pre-populate shared_dts_node_types for a .d.ts type node with an unshared type parameter
	// so type_matches_worker_for_shared_dts_depth returns false; verify all 8 workers skip
	// re-inserting over the existing slot while still resolving the real type cleanly.
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
	dts_src := 'export interface BaseBox { value: number; }\nexport type AliasBox = { value: number; label: string; };\n'
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/proj/types/box.d.ts'
		path:      '/proj/types/box.d.ts'
	}, dts_src.clone(), .ts, atoms, unsafe { nil })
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
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	mut sym_cache := checker.new_shared_symbol_cache(env.symbols.len)
	rings := mem.alloc_noscan_array[checker.UnionCallRing](8)
	sym_cache.tags[1] = u64(rings)
	sym_cache.tags[2] = u64(8)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache_sized(true, 256)
	}
	defer {
		for i in 0 .. 5 {
			rels[i].free()
		}
		mem.free_noscan(rings)
		sym_cache.free()
		unsafe {
			free(sym_cache)
		}
		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
		env.free()
		bf_ptr.free()
		sf_ptr.free()
		unsafe {
			free(bf_ptr)
			free(sf_ptr)
		}
		atoms.free()
	}

	ty_node, id_node := find_first_type_alias_type_and_id(sf_ptr)
	assert ty_node != mem.nil_node_id
	assert id_node != mem.nil_node_id

	// Unshared type parameter (nil symbol) forces type_matches_worker_for_shared_dts_depth = false.
	bad_tp := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	prev := st.insert_dts_node_type(sf_ptr.file_id, ty_node, bad_tp)
	assert prev == bad_tp
	count_before := st.shared_dts_node_types_count()

	ctx := &P19bWorkerCtx{
		env:       env
		store:     st
		sym_cache: sym_cache
		rels:      rels
		type_node: ty_node
		id_node:   id_node
		bad_tp:    bad_tp
		file_id:   sf_ptr.file_id
	}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for w in 0 .. 8 {
		spawn p19b_worker_run(ctx, w, mut wg)
	}
	wg.wait()

	// Entry must remain unchanged (no re-insert attempted on had_dts_hit).
	got_after := st.get_dts_node_type(sf_ptr.file_id, ty_node) or { panic('missing dts slot') }
	assert got_after == bad_tp
	assert st.shared_dts_node_types_count() == count_before
	for w in 0 .. 8 {
		assert ctx.out_ty[w] != 0
		assert ctx.out_ty[w] != u32(bad_tp)
		assert ctx.out_sym[w] == ctx.out_sym[0]
	}
}
