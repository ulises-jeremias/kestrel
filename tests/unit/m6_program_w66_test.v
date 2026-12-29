module main

import os
import src.fs
import src.module as tsmod
import src.program

fn test_wave66_sharded_at_types_probe_and_cached_realpath() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w66_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}

	nm_dir := os.join_path(tmp, 'pkg', 'node_modules')
	types_dir := os.join_path(nm_dir, '@types', 'foo')
	sub_dir := os.join_path(tmp, 'pkg', 'dist')
	os.mkdir_all(types_dir) or { panic(err) }
	os.mkdir_all(sub_dir) or { panic(err) }
	idx_file := os.join_path(sub_dir, 'index.d.ts')
	types_idx := os.join_path(types_dir, 'index.d.ts')
	os.write_file(idx_file, 'export const x: number;\n') or { panic(err) }
	os.write_file(types_idx, 'export declare const foo: string;\n') or { panic(err) }

	// Also verify @types negative probe without scanning parent node_modules
	empty_nm := os.join_path(tmp, 'empty_pkg', 'node_modules')
	os.mkdir_all(empty_nm) or { panic(err) }

	os_fs := fs.new_os_fs()
	mut sc := program.new_sharded_dir_cache(fs.VFS(os_fs))
	defer {
		sc.free()
	}
	vfs := fs.VFS(sc)

	assert vfs.directory_exists(os.join_path(nm_dir, '@types'))
	assert !vfs.directory_exists(os.join_path(empty_nm, '@types'))
	assert vfs.file_exists(idx_file)
	assert vfs.file_exists(types_idx)

	mut resolver := tsmod.new_module_resolver(vfs, tmp, tsmod.CompilerOptions{
		module_resolution: .bundler
		target:            .es2022
		module:            .esnext
	})
	entry_file := os.join_path(tmp, 'pkg', 'src.ts')
	os.write_file(entry_file, 'import "foo";\n') or { panic(err) }
	resolved, _ := resolver.resolve_module_name('foo', entry_file, .esnext)
	assert resolved.is_resolved()
	assert resolved.resolved_file_name == fs.normalize_path(os.real_path(types_idx))
}

fn test_wave66_peer_dependency_package_id_with_and_without_trace() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w66_peer_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}

	real_store := os.join_path(tmp, 'node_modules', '.pnpm', 'lib-a@1.2.3', 'node_modules')
	real_a := os.join_path(real_store, 'lib-a')
	real_peer := os.join_path(real_store, 'peer-b')
	app_nm := os.join_path(tmp, 'app', 'node_modules')
	app_src := os.join_path(tmp, 'app', 'index.ts')
	os.mkdir_all(real_a) or { panic(err) }
	os.mkdir_all(real_peer) or { panic(err) }
	os.mkdir_all(app_nm) or { panic(err) }
	os.mkdir_all(os.dir(app_src)) or { panic(err) }

	os.write_file(os.join_path(real_a, 'package.json'), '{"name":"lib-a","version":"1.2.3","types":"./index.d.ts","peerDependencies":{"peer-b":"^2.0.0"}}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(real_a, 'index.d.ts'), 'export declare const a: number;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(real_peer, 'package.json'), '{"name":"peer-b","version":"2.4.0"}\n') or {
		panic(err)
	}
	os.write_file(app_src, 'import { a } from "lib-a";\nexport const v = a;\n') or { panic(err) }

	sym_a := os.join_path(app_nm, 'lib-a')
	os.symlink(real_a, sym_a) or {
		// Fall back if symlinks are unsupported
		return
	}

	os_fs := fs.new_os_fs()
	for trace_on in [false, true] {
		mut sc := program.new_sharded_dir_cache(fs.VFS(os_fs))
		mut resolver := tsmod.new_module_resolver(fs.VFS(sc), os.join_path(tmp, 'app'),
			tsmod.CompilerOptions{
				module_resolution: .bundler
				trace_resolution:  if trace_on {
					tsmod.Tristate.ts_true
				} else {
					tsmod.Tristate.ts_false
				}
			})
		res, _ := resolver.resolve_module_name('lib-a', app_src, .esnext)
		assert res.is_resolved()
		assert res.package_id.name == 'lib-a'
		assert res.package_id.version == '1.2.3'
		assert res.package_id.peer_dependencies == '+peer-b@2.4.0'
		assert res.resolved_file_name == fs.normalize_path(os.real_path(os.join_path(real_a,
			'index.d.ts')))
		sc.free()
	}
}
