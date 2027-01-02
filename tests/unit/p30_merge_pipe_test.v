module main

import os
import src.ast
import src.binder
import src.checker
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn test_resolve_module_specifier_bare_fast_path_and_relative_lookup() {
	atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	opts := tsmod.CompilerOptions{}
	mut sf1 := &ast.SourceFileData{}
	parser.parse_source_file_into(mut sf1, ast.SourceFileParseOptions{
		file_name: '/proj/src/a.ts'
		path:      '/proj/src/a.ts'
	}, 'export const a = 1;\n', .ts, atoms, unsafe { nil })
	sf1.file_id = mem.FileId(1)
	mut bf1 := &binder.BoundFile{}
	binder.bind_source_file_into_uninit_ref(mut bf1, sf1, &opts)

	mut sf2 := &ast.SourceFileData{}
	parser.parse_source_file_into(mut sf2, ast.SourceFileParseOptions{
		file_name: '/proj/src/b.ts'
		path:      '/proj/src/b.ts'
	}, 'export const b = 2;\n', .ts, atoms, unsafe { nil })
	sf2.file_id = mem.FileId(2)
	mut bf2 := &binder.BoundFile{}
	binder.bind_source_file_into_uninit_ref(mut bf2, sf2, &opts)

	resolved := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf1, sf2], [bf1, bf2], opts, resolved)
	defer {
		env.free()
		unsafe {
			bf1.free()
			bf2.free()
			sf1.free()
			sf2.free()
		}
	}
	// Bare specifiers (e.g. node:module) must return nil without needing file_by_path_hash.
	assert env.resolve_module_specifier(sf1.file_id, 'node:module') == mem.nil_file_id
	assert env.resolve_module_specifier(sf1.file_id, 'nonexistent-pkg') == mem.nil_file_id
	// Direct exact path match still works via the bare fast path.
	assert env.resolve_module_specifier(sf1.file_id, '/proj/src/b.ts') == sf2.file_id
	// Relative lookup triggers ensure_file_by_path and resolves ./b -> b.ts.
	assert env.resolve_module_specifier(sf1.file_id, './b') == sf2.file_id
	assert env.resolve_module_specifier(sf1.file_id, 'node:module') == mem.nil_file_id
}

fn test_parallel_merge_overlapped_resolved_imports_and_augmentations() {
	atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	opts := tsmod.CompilerOptions{}
	n_files := 132
	mut files := []&ast.SourceFileData{cap: n_files}
	mut bfs := []&binder.BoundFile{cap: n_files}
	mut resolved := map[u64]mem.FileId{}
	defer {
		unsafe {
			for i in 0 .. bfs.len {
				bfs[i].free()
			}
			for i in 0 .. files.len {
				files[i].free()
			}
			bfs.free()
			files.free()
			resolved.free()
		}
	}

	// Build a heavy filler declaration chunk so sym_cap >= 24_000 and parallel merge runs.
	mut filler_buf := []u8{cap: 16384}
	for k in 0 .. 190 {
		filler_buf << 'export interface I${k} { v${k}: number; }\n'.bytes()
	}
	filler_src := filler_buf.bytestr()

	for i in 0 .. n_files {
		fname := '/proj/src/f${i}.ts'
		src := if i == 0 {
			'export interface Target { a: number; }\nexport const t0 = 1;\n'
		} else if i == 1 {
			'import { Target } from "./f0";\nexport const u1: Target = { a: 1 };\n'
		} else if i == 2 {
			'import { Target } from "custom-bare-pkg";\nexport const u2: Target = { a: 1 };\n'
		} else if i == 3 {
			'declare module "./f0" { interface Target { b: string; } }\nexport const a3 = 1;\n'
		} else if i == 4 {
			'declare module "./f0" { interface Target { c: boolean; } }\nexport const a4 = 1;\n'
		} else if i == 5 {
			'declare module "custom-bare-pkg" { interface Target { d: number; } }\nexport const a5 = 1;\n'
		} else {
			filler_src
		}
		mut sf := &ast.SourceFileData{}
		parser.parse_source_file_into(mut sf, ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		sf.file_id = mem.FileId(i + 1)
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_into_uninit_ref(mut bf, sf, &opts)
		files << sf
		bfs << bf
	}
	// Wire bare import -> f0 and populate >= 4096 resolved_imports entries to activate aux_th overlap.
	assert files[2].imports.len >= 1
	resolved[(u64(files[2].file_id) << 32) | u64(files[2].imports[0])] = files[0].file_id
	for k in 0 .. 4100 {
		src_fid := u64(files[6 + (k % 64)].file_id)
		node_id := u64(10000 + k)
		resolved[(src_fid << 32) | node_id] = files[0].file_id
	}

	mut env := checker.build_program_env(files, bfs, opts, resolved)
	defer {
		env.free()
	}
	assert env.resolve_import_node(files[2].file_id, files[2].imports[0], 'custom-bare-pkg') == files[0].file_id
	assert env.resolve_import_node(files[6].file_id, mem.NodeId(10000), '') == files[0].file_id
	// Verify both relative augmentations and bare augmentation merged onto Target in f0.
	mod0 := env.module_symbols[0]
	assert mod0 != checker.nil_global_symbol_id
	target_sym := env.get_export(mod0, atoms.intern('Target')) or {
		assert false, 'missing Target export'
		return
	}
	assert env.symbol_decl_count(target_sym) >= 4
	assert env.get_member(target_sym, atoms.intern('a')) != none
	assert env.get_member(target_sym, atoms.intern('b')) != none
	assert env.get_member(target_sym, atoms.intern('c')) != none
	assert env.get_member(target_sym, atoms.intern('d')) != none
}

fn test_skip_teardown_post_merge_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p30_merge_pipe_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(tmp, 'a.ts'), 'export interface Box { x: number; }\nexport const ok: Box = { x: 1 };\n') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'b.ts'), 'import { Box } from "./a";\nexport const bad: Box = { x: "oops" };\n') or {
		panic(err)
	}
	mut opts := tsmod.CompilerOptions{}
	opts.no_emit = .ts_true
	opts.strict = .ts_true
	opts.pretty = .ts_false
	roots := [os.join_path(tmp, 'a.ts'), os.join_path(tmp, 'b.ts')]
	lib_dir := os.join_path(os.getwd(), 'lib')

	mut p_full := program.create_program(program.ProgramOptions{
		root_names:    roots
		options:       opts
		fsys:          fs.new_os_fs()
		current_dir:   tmp
		lib_dir:       lib_dir
		skip_teardown: false
	})
	d_full := p_full.check_and_emit(false)
	mut p_skip := program.create_program(program.ProgramOptions{
		root_names:    roots
		options:       opts
		fsys:          fs.new_os_fs()
		current_dir:   tmp
		lib_dir:       lib_dir
		skip_teardown: true
	})
	d_skip := p_skip.check_and_emit(false)
	assert d_full.len == d_skip.len
	assert d_full.len >= 1
	for i in 0 .. d_full.len {
		assert d_full[i].code == d_skip[i].code
		assert d_full[i].start == d_skip[i].start
		assert d_full[i].length == d_skip[i].length
	}
	p_full.free()
	p_skip.free()
}
