module main

import os
import src.ast
import src.binder
import src.checker
import src.diag
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

struct P24cFile {
	name string
	src  string
}

struct P24cProg {
mut:
	atoms &mem.AtomTable = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
}

fn p24c_build_prog(files []P24cFile, opts tsmod.CompilerOptions) P24cProg {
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
	return P24cProg{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
	}
}

fn (mut p P24cProg) free() {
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

fn p24c_collect_idents(sf &ast.SourceFileData, target string) []mem.NodeId {
	mut out := []mem.NodeId{cap: 16}
	for stmt in sf.statement_nodes() {
		p24c_collect_idents_rec(sf, stmt, target, mut out)
	}
	return out
}

fn p24c_collect_idents_rec(sf &ast.SourceFileData, node mem.NodeId, target string, mut out []mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	if sf.kind(node) == .identifier && sf.tree.identifier_text(node) == target {
		out << node
	}
	ast.for_each_child(&sf.tree, node, fn [sf, target, mut out] (child mem.NodeId) bool {
		p24c_collect_idents_rec(sf, child, target, mut out)
		return false
	})
}

fn p24c_run(files map[string]string, opts tsmod.CompilerOptions, single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p24c_unit_${os.getpid()}_${single}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut roots := []string{}
	for name, content in files {
		p := os.join_path(tmp, name)
		os.mkdir_all(os.dir(p)) or { panic(err) }
		os.write_file(p, content) or { panic(err) }
		roots << p
	}
	mut o := opts
	if single {
		o.single_threaded = .ts_true
	} else {
		o.fast = .ts_true
	}
	osfs := fs.new_os_fs_with_case(true)
	lib_dir := os.join_path(os.getwd(), 'lib')
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     o
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
	})
	diags := prog.check_and_emit(true)
	prog.free()
	return diags
}

fn test_p24c_st_res_sym_l1_allocation_and_alone_contract() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
	files := [
		P24cFile{
			name: '/proj/a.ts'
			src:  'export const x = 1;\nexport const y = x + x;\n'
		},
	]
	mut prog := p24c_build_prog(files, opts)
	defer {
		prog.free()
	}

	// Non-alone ST checker allocates res_sym_l1 and owns a sized non-shared TypeStore.
	mut c_st := checker.new_checker(prog.env, unsafe { nil }, [5]checker.RelationCache{},
		unsafe { nil }, .single_threaded, false, 0, unsafe { nil })
	assert !isnil(c_st.res_sym_l1)
	assert c_st.res_sym_l1_mask == u64(2047)
	assert !c_st.store.shared
	k := (u64(1) << 32) | (u64(42) << 4)
	c_st.res_sym_l1_put(k, 7)
	assert (c_st.res_sym_l1_get(k) or { u32(0) }) == 7
	c_st.free()
	assert isnil(c_st.res_sym_l1)
	unsafe {
		free(c_st)
	}

	// Isolated alone=true checker preserves legacy contract (res_sym_l1 stays nil).
	mut c_iso := checker.new_checker(prog.env, unsafe { nil }, [5]checker.RelationCache{},
		unsafe { nil }, .single_threaded, true, 0, unsafe { nil })
	assert isnil(c_iso.res_sym_l1)
	assert c_iso.res_sym_l1_mask == u64(0)
	c_iso.res_sym_l1_put(k, 9)
	assert c_iso.res_sym_l1_get(k) == none
	c_iso.free()
	unsafe {
		free(c_iso)
	}
}

fn test_p24c_st_res_sym_l1_cross_file_isolation_and_l2_refill() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
	files := [
		P24cFile{
			name: '/proj/a.ts'
			src:  'const dup = 1;\nexport function fa(p: number | undefined): number {\n  if (p !== undefined) { return p + dup; }\n  return dup + missingRef;\n}\n'
		},
		P24cFile{
			name: '/proj/b.ts'
			src:  'const dup = "hi";\nexport function fb(p: string | undefined): string {\n  if (p !== undefined) { return p + dup; }\n  return dup + missingRef;\n}\n'
		},
	]
	mut prog := p24c_build_prog(files, opts)
	defer {
		prog.free()
	}

	mut c := checker.new_checker(prog.env, unsafe { nil }, [5]checker.RelationCache{},
		unsafe { nil }, .single_threaded, false, 0, unsafe { nil })
	defer {
		c.free()
		unsafe {
			free(c)
		}
	}

	sf_a := prog.sfs[0]
	sf_b := prog.sfs[1]
	a_dups := p24c_collect_idents(sf_a, 'dup')
	b_dups := p24c_collect_idents(sf_b, 'dup')
	a_miss := p24c_collect_idents(sf_a, 'missingRef')
	assert a_dups.len >= 3
	assert b_dups.len >= 3
	assert a_miss.len == 1

	// Full ST check populates res_sym_l1 (mtag==0) and resolved_sym_cache across both files.
	diags_a := c.check_source_file(0)
	diags_b := c.check_source_file(1)
	assert diags_a.len >= 1
	assert diags_b.len >= 1

	key_a := (u64(u32(sf_a.file_id)) << 32) | (u64(u32(a_dups[a_dups.len - 1])) << 4)
	key_b := (u64(u32(sf_b.file_id)) << 32) | (u64(u32(b_dups[b_dups.len - 1])) << 4)
	key_miss := (u64(u32(sf_a.file_id)) << 32) | (u64(u32(a_miss[0])) << 4)

	val_a := c.res_sym_l1_get(key_a) or { panic('expected key_a in res_sym_l1') }
	val_b := c.res_sym_l1_get(key_b) or { panic('expected key_b in res_sym_l1') }
	assert val_a > 1
	assert val_b > 1
	assert val_a != val_b
	assert val_a == (c.store.resolved_sym_cache.get(key_a) or { u32(0) })
	assert val_b == (c.store.resolved_sym_cache.get(key_b) or { u32(0) })

	// Unresolved identifier caches sentinel 1 (nil_global_symbol_id + 1).
	val_miss := c.store.resolved_sym_cache.get(key_miss) or { u32(999) }
	assert val_miss == 1
	if l1_miss := c.res_sym_l1_get(key_miss) {
		assert l1_miss == 1
	}
}

fn test_p24c_st_vs_fast_parity_unused_and_flow() {
	mut opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
		no_unused_locals:       .ts_true
		no_unused_parameters:   .ts_true
	}
	files := {
		'mod_a.ts': 'export const shared = 1;\nexport function useA(v: number | undefined, unusedA: number): number {\n  const localVal = shared;\n  const deadA = 10;\n  if (v !== undefined) { return v + localVal + v; }\n  return localVal;\n}\n'
		'mod_b.ts': 'import { shared } from "./mod_a";\nexport function useB(s: string | undefined): string {\n  const localVal = "x";\n  const deadB = shared;\n  if (s !== undefined) { return s + localVal + s; }\n  return localVal;\n}\n'
		'entry.ts': 'import { useA } from "./mod_a";\nimport { useB } from "./mod_b";\nexport const out: number = useA(1, 2) + useB("ok").length + missingGlobal;\nexport const bad: string = useA(undefined, 1);\n'
	}
	st_diags := p24c_run(files, opts, true)
	fast_diags := p24c_run(files, opts, false)
	assert st_diags.len == fast_diags.len, 'ST=${st_diags.len} FAST=${fast_diags.len}\nST=${st_diags}\nFAST=${fast_diags}'
	mut st_msgs := st_diags.map('${it.code}:${it.message}')
	mut fast_msgs := fast_diags.map('${it.code}:${it.message}')
	st_msgs.sort()
	fast_msgs.sort()
	assert st_msgs == fast_msgs, 'ST vs FAST mismatch:\nST=${st_msgs}\nFAST=${fast_msgs}'
}
