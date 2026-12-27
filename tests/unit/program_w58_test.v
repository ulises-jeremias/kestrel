module program_unit_test

import os
import src.fs
import src.module as tsmod
import src.program

fn test_w58_ancestor_negative_cache_node_modules_and_pkg_json() {
	root := os.join_path(os.temp_dir(), 'kestrel_w58_anc_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'node_modules', 'real-pkg')) or { assert false }
	os.mkdir_all(os.join_path(root, 'src')) or { assert false }
	os.write_file(os.join_path(root, 'node_modules', 'real-pkg', 'package.json'), '{"name":"real-pkg"}') or {
		assert false
	}
	os.write_file(os.join_path(root, 'src', 'entry.ts'), 'export const x = 1;\n') or {
		assert false
	}
	defer {
		os.rmdir_all(root) or {}
	}

	mut cache := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		cache.free()
	}

	// Scan `root/node_modules` via real-pkg lookup
	assert cache.directory_exists(os.join_path(root, 'node_modules', 'real-pkg'))

	ghost_dir := os.join_path(root, 'node_modules', 'ghost-pkg')
	ghost_pj := os.join_path(ghost_dir, 'package.json')
	ghost_nm := os.join_path(ghost_dir, 'node_modules')
	deep_dir := os.join_path(root, 'node_modules', '@ghost', 'sub')
	deep_entry := os.join_path(deep_dir, 'index.d.ts')

	// Directory probe populates ancestor-missing cache (node_modules already scanned),
	// and subsequent probes inside those missing dirs resolve false with 0 OS calls.
	assert !cache.directory_exists(ghost_dir)
	assert !cache.directory_exists(deep_dir)
	assert !cache.file_exists(ghost_pj)
	assert !cache.directory_exists(ghost_nm)
	assert !cache.file_exists(deep_entry)
	deep_entries := cache.get_accessible_entries(deep_dir)
	assert deep_entries.files.len == 0 && deep_entries.directories.len == 0

	// Mutate disk underneath cached negative entries; cache must still return negative until cleared
	os.mkdir_all(os.join_path(ghost_dir, 'node_modules')) or { assert false }
	os.mkdir_all(deep_dir) or { assert false }
	os.write_file(ghost_pj, '{"name":"ghost-pkg"}') or { assert false }
	os.write_file(deep_entry, 'export const z = 1;\n') or { assert false }

	assert !cache.file_exists(ghost_pj)
	assert !cache.directory_exists(ghost_nm)
	assert !cache.file_exists(deep_entry)
	if txt := cache.read_file(ghost_pj) {
		_ = txt
		assert false
	}

	// Clearing cache makes newly created files/dirs visible
	cache.clear()
	assert cache.file_exists(ghost_pj)
	assert cache.directory_exists(ghost_nm)
	assert cache.file_exists(deep_entry)
	assert (cache.read_file(ghost_pj) or { '' }) == '{"name":"ghost-pkg"}'
}

fn test_w58_read_file_enoent_vs_eisdir_vs_eacces_caching() {
	root := os.join_path(os.temp_dir(), 'kestrel_w58_rf_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'sub_dir')) or { assert false }
	ok_path := os.join_path(root, 'ok.json')
	miss_path := os.join_path(root, 'missing.json')
	sub_dir := os.join_path(root, 'sub_dir')
	locked_path := os.join_path(root, 'locked.json')
	os.write_file(ok_path, '{"ok":true}') or { assert false }
	os.write_file(locked_path, '{"secret":true}') or { assert false }
	os.chmod(locked_path, 0o000) or {}
	defer {
		os.chmod(locked_path, 0o644) or {}
		os.rmdir_all(root) or {}
	}

	mut cache := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		cache.free()
	}

	// 1) ENOENT on read_file caches vfs_kind_missing safely
	assert cache.read_file(miss_path) == none
	os.write_file(miss_path, '{"late":1}') or { assert false }
	assert !cache.file_exists(miss_path)
	assert !cache.directory_exists(miss_path)
	cache.invalidate(miss_path)
	assert cache.file_exists(miss_path)
	assert (cache.read_file(miss_path) or { '' }) == '{"late":1}'

	// 2) EISDIR on read_file must NOT poison directory_exists
	assert cache.read_file(sub_dir) == none
	assert !cache.file_exists(sub_dir)
	assert cache.directory_exists(sub_dir)

	// 3) Readable regular file works cleanly
	assert (cache.read_file(ok_path) or { '' }) == '{"ok":true}'
	assert cache.file_exists(ok_path)
	assert !cache.directory_exists(ok_path)

	// 4) EACCES (non-root) returns none from read_file without poisoning file_exists
	if os.geteuid() != 0 {
		assert cache.read_file(locked_path) == none
		assert cache.file_exists(locked_path)
	}
}

fn test_w58_resolver_pkg_json_and_at_types_parity() {
	root := os.join_path(os.temp_dir(), 'kestrel_w58_res_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(os.join_path(root, 'node_modules', '@types', 'needed')) or { assert false }
	os.mkdir_all(os.join_path(root, 'node_modules', '@types', 'unneeded')) or { assert false }
	os.mkdir_all(os.join_path(root, 'node_modules', '@types', 'no-pkg')) or { assert false }
	os.mkdir_all(os.join_path(root, 'node_modules', 'pkg-exp', 'dist')) or { assert false }
	os.mkdir_all(os.join_path(root, 'src')) or { assert false }

	os.write_file(os.join_path(root, 'node_modules', '@types', 'needed', 'package.json'),
		'{"name":"@types/needed","types":"index.d.ts"}') or { assert false }
	os.write_file(os.join_path(root, 'node_modules', '@types', 'needed', 'index.d.ts'),
		'declare module "needed" { export const a: number; }\n') or { assert false }
	os.write_file(os.join_path(root, 'node_modules', '@types', 'unneeded', 'package.json'),
		'{"name":"@types/unneeded","typings":null}') or { assert false }
	os.write_file(os.join_path(root, 'node_modules', '@types', 'no-pkg', 'index.d.ts'),
		'declare module "no-pkg" { export const b: string; }\n') or { assert false }
	os.write_file(os.join_path(root, 'node_modules', 'pkg-exp', 'package.json'), '{"name":"pkg-exp","exports":{".":{"types":"./dist/index.d.ts"}}}') or {
		assert false
	}
	os.write_file(os.join_path(root, 'node_modules', 'pkg-exp', 'dist', 'index.d.ts'),
		'export const expVal: number;\n') or { assert false }
	os.write_file(os.join_path(root, 'src', 'index.ts'), 'import { expVal } from "pkg-exp";\nexport { expVal };\n') or {
		assert false
	}
	defer {
		os.rmdir_all(root) or {}
	}

	mut cache := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		cache.free()
	}

	opts := tsmod.CompilerOptions{
		module_resolution: .bundler
		types:             ['*']
	}
	auto_types := tsmod.get_automatic_type_directive_names(opts, fs.VFS(cache), root)
	assert 'needed' in auto_types
	assert 'no-pkg' in auto_types
	assert 'unneeded' !in auto_types

	mut resolver := tsmod.new_module_resolver(fs.VFS(cache), root, opts)
	mut resolved := tsmod.ResolvedModule{}
	ok := resolver.resolve_module_name_into('pkg-exp', os.join_path(root, 'src', 'index.ts'),
		.esnext, none, mut resolved)
	assert ok
	assert resolved.resolved_file_name == os.join_path(root, 'node_modules', 'pkg-exp',
		'dist', 'index.d.ts')

	// Also verify traced path still resolves identically
	mut opts_trace := tsmod.CompilerOptions{
		module_resolution: .bundler
		trace_resolution:  .ts_true
	}
	mut resolver_trace := tsmod.new_module_resolver(fs.VFS(cache), root, opts_trace)
	res_tr, traces := resolver_trace.resolve_module_name('pkg-exp', os.join_path(root,
		'src', 'index.ts'), .esnext, none)
	assert res_tr.is_resolved()
	assert res_tr.resolved_file_name == os.join_path(root, 'node_modules', 'pkg-exp',
		'dist', 'index.d.ts')
	assert traces.len > 0
}
