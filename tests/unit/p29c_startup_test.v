module main

import os
import src.fs
import src.module as tsmod
import src.program

fn unsorted_dir_hook(ctx voidptr, path string) fs.AccessibleEntries {
	return program.vfs_unsorted_entries_hook(ctx, path)
}

fn test_p29c_work_stealing_glob_and_unsorted_hook_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p29c_glob_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut expected := []string{}
	// Asymmetric tree: one deep subtree (triggers work-stealing donation) + small siblings
	for i in 0 .. 40 {
		dir := os.join_path(tmp, 'src', 'heavy', 'sub_${i:02d}', 'nested')
		os.mkdir_all(dir) or { panic(err) }
		f_ts := os.join_path(dir, 'mod.ts')
		f_dts := os.join_path(dir, 'mod.d.ts')
		os.write_file(f_ts, 'export const a = ${i};\n') or { panic(err) }
		os.write_file(f_dts, 'export declare const a: number;\n') or { panic(err) }
		expected << f_dts
		expected << f_ts
	}
	// Small sibling dirs
	for i in 0 .. 4 {
		dir := os.join_path(tmp, 'src', 'tiny_${i}')
		os.mkdir_all(dir) or { panic(err) }
		f := os.join_path(dir, 'index.ts')
		os.write_file(f, 'export const t = ${i};\n') or { panic(err) }
		expected << f
	}
	// Duplicate-stem files within TS/JS extension groups so WildcardStemTable dedup runs
	dup_dir := os.join_path(tmp, 'src', 'dups')
	os.mkdir_all(dup_dir) or { panic(err) }
	os.write_file(os.join_path(dup_dir, 'same.ts'), 'export const s = 1;\n') or { panic(err) }
	os.write_file(os.join_path(dup_dir, 'same.d.ts'), 'export declare const s: number;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(dup_dir, 'same.tsx'), 'export const sx = 1;\n') or { panic(err) }
	os.write_file(os.join_path(dup_dir, 'other.js'), 'export const o = 3;\n') or { panic(err) }
	os.write_file(os.join_path(dup_dir, 'other.jsx'), 'export const ox = 3;\n') or { panic(err) }

	os.write_file(os.join_path(tmp, 'tsconfig.json'), '{"compilerOptions":{"allowJs":true},"include":["src/**/*"]}') or {
		panic(err)
	}
	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	hook := tsmod.DirEntriesHook{
		ctx:          voidptr(sc)
		get_unsorted: unsorted_dir_hook
	}
	exts := ['.ts', '.tsx', '.d.ts', '.cts', '.d.cts', '.mts', '.d.mts', '.js', '.jsx', '.cjs',
		'.mjs']
	par_res := tsmod.read_directory_ex(fs.VFS(sc), tmp, tmp, exts, ['node_modules'], [
		'src/**/*',
	], tsmod.unlimited_depth, true, hook)
	seq_res := tsmod.read_directory_ex(fs.VFS(sc), tmp, tmp, exts, ['node_modules'], [
		'src/**/*',
	], tsmod.unlimited_depth, false, tsmod.DirEntriesHook{})
	assert par_res == seq_res
	assert par_res.len == expected.len + 5

	// parse_tsconfig_ex dedup: same.ts wins over same.tsx/same.d.ts; other.js wins over other.jsx
	cfg_par := tsmod.parse_tsconfig_ex(os.join_path(tmp, 'tsconfig.json'), fs.VFS(sc),
		tmp, tsmod.CompilerOptions{}, none, hook)
	cfg_seq := tsmod.parse_tsconfig(os.join_path(tmp, 'tsconfig.json'), fs.VFS(sc), tmp,
		tsmod.CompilerOptions{
			single_threaded: .ts_true
		}, none)
	assert cfg_par.file_names == cfg_seq.file_names
	assert os.join_path(dup_dir, 'same.ts') in cfg_par.file_names
	assert os.join_path(dup_dir, 'same.d.ts') !in cfg_par.file_names
	assert os.join_path(dup_dir, 'same.tsx') !in cfg_par.file_names
	assert os.join_path(dup_dir, 'other.js') in cfg_par.file_names
	assert os.join_path(dup_dir, 'other.jsx') !in cfg_par.file_names
	assert !cfg_par.has_errors()

	// Exercise unsorted symlinks (> 8 symlinks) including a cyclic symlink back to src
	sym_root := os.join_path(tmp, 'src', 'links')
	os.mkdir_all(sym_root) or { panic(err) }
	for i in 0 .. 12 {
		tgt := os.join_path(tmp, 'src', 'heavy', 'sub_${i:02d}')
		os.symlink(tgt, os.join_path(sym_root, 'lnk_${11 - i:02d}')) or { panic(err) }
	}
	os.symlink(os.join_path(tmp, 'src'), os.join_path(sym_root, 'cycle_to_src')) or { panic(err) }
	mut sc_sym := program.new_sharded_dir_cache(osfs)
	defer {
		sc_sym.free()
	}
	sym_hook := tsmod.DirEntriesHook{
		ctx:          voidptr(sc_sym)
		get_unsorted: unsorted_dir_hook
	}
	sym_res := tsmod.read_directory_ex(fs.VFS(sc_sym), tmp, tmp, exts, ['node_modules'],
		['src/**/*'], tsmod.unlimited_depth, true, sym_hook)
	mut real_seen := map[string]bool{}
	for p in sym_res {
		real_seen[os.real_path(p)] = true
	}
	assert sym_res.len == expected.len + 5
	assert real_seen.len == expected.len + 5
}

fn test_p29c_wildcard_stem_table_case_insensitive_and_multi_dir() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p29c_stem_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(os.join_path(tmp, 'a')) or { panic(err) }
	os.mkdir_all(os.join_path(tmp, 'b')) or { panic(err) }
	os.write_file(os.join_path(tmp, 'a', 'Foo.ts'), 'export const x = 1;\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'a', 'foo.tsx'), 'export const tx = 1;\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'a', 'foo.js'), 'export const x = 2;\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'a', 'Foo.jsx'), 'export const jx = 2;\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'b', 'Foo.ts'), 'export const y = 1;\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'b', 'Foo.d.ts'), 'export declare const y: number;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'root.ts'), 'export const r = 1;\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'tsconfig.json'), '{"compilerOptions":{"allowJs":true},"include":["**/*.ts","**/*.tsx","**/*.js","**/*.jsx"]}') or {
		panic(err)
	}

	osfs_ci := fs.new_os_fs_with_case(false)
	cfg_ci := tsmod.parse_tsconfig(os.join_path(tmp, 'tsconfig.json'), osfs_ci, tmp,
		none, none)
	assert !cfg_ci.has_errors()
	assert os.join_path(tmp, 'a', 'Foo.ts') in cfg_ci.file_names
	assert os.join_path(tmp, 'a', 'foo.tsx') !in cfg_ci.file_names
	assert os.join_path(tmp, 'a', 'foo.js') in cfg_ci.file_names
	assert os.join_path(tmp, 'a', 'Foo.jsx') !in cfg_ci.file_names
	assert os.join_path(tmp, 'b', 'Foo.ts') in cfg_ci.file_names
	assert os.join_path(tmp, 'b', 'Foo.d.ts') !in cfg_ci.file_names
	assert os.join_path(tmp, 'root.ts') in cfg_ci.file_names
}

fn test_p29c_program_map_reserve_wires_imports() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p29c_prog_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut entry := ''
	mut roots := []string{}
	for i in 0 .. 16 {
		p := os.join_path(tmp, 'm${i}.ts')
		os.write_file(p, 'export const v${i}: number = ${i};\n') or { panic(err) }
		entry += 'import { v${i} } from "./m${i}";\n'
		roots << p
	}
	entry += 'export const total: number = v0 + v1 + v15;\n'
	idx := os.join_path(tmp, 'index.ts')
	os.write_file(idx, entry) or { panic(err) }
	roots << idx

	osfs := fs.new_os_fs_with_case(true)
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     tsmod.CompilerOptions{
			no_emit: .ts_true
		}
		fsys:        osfs
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	assert prog.resolved_imports.len >= 16
	assert prog.file_by_path.len >= 17
	assert prog.root_file_ids.len == 17
}
