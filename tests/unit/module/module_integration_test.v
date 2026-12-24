module module_unit_test

import os
import src.fs
import src.module

fn test_end_to_end_tsconfig_and_symlink_resolution_on_disk() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_m3_mod_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}

	real_pkg := os.join_path(tmp, 'packages', 'real-lib')
	nm_dir := os.join_path(tmp, 'app', 'node_modules')
	src_dir := os.join_path(tmp, 'app', 'src')
	os.mkdir_all(os.join_path(real_pkg, 'dist')) or { panic(err) }
	os.mkdir_all(nm_dir) or { panic(err) }
	os.mkdir_all(src_dir) or { panic(err) }

	os.write_file(os.join_path(real_pkg, 'package.json'), '{"name":"real-lib","version":"3.1.0","exports":{".":{"types":"./dist/index.d.ts","import":"./dist/index.mjs"}}}') or {
		panic(err)
	}
	os.write_file(os.join_path(real_pkg, 'dist', 'index.d.ts'), 'export declare const ok: boolean;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(src_dir, 'main.ts'), 'import { ok } from "real-lib";\nexport const v = ok;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'app', 'tsconfig.json'), '{
		"compilerOptions": {
			"target": "es2024",
			"module": "nodenext",
			"moduleResolution": "nodenext",
			"strict": true,
			"composite": true,
			"rootDir": "./src",
			"outDir": "./dist"
		},
		"include": ["src/**/*.ts"]
	}') or { panic(err) }

	link_path := os.join_path(nm_dir, 'real-lib')
	os.symlink(real_pkg, link_path) or { panic(err) }

	disk := fs.new_os_fs()
	cached := fs.new_dir_cache(disk)
	app_dir := os.join_path(tmp, 'app')
	cfg := module.parse_tsconfig(os.join_path(app_dir, 'tsconfig.json'), cached, app_dir,
		none, none)
	assert cfg.errors.len == 0
	assert cfg.compiler_options.composite.is_true()
	assert cfg.compiler_options.declaration.is_true()
	assert cfg.compiler_options.incremental.is_true()
	assert cfg.file_names == [fs.normalize_path(os.join_path(src_dir, 'main.ts'))]

	mut resolver := module.new_module_resolver(cached, app_dir, cfg.compiler_options)
	resolved, _ := resolver.resolve_module_name('real-lib', cfg.file_names[0], .esnext, none)
	assert resolved.is_resolved()
	assert resolved.resolved_file_name == fs.normalize_path(os.join_path(real_pkg, 'dist',
		'index.d.ts'))
	assert resolved.original_path == fs.normalize_path(os.join_path(link_path, 'dist', 'index.d.ts'))
	assert resolved.is_external_library_import

	// With preserveSymlinks: true, original_path stays empty and symlink path is kept
	mut opts_sym := cfg.compiler_options.clone()
	opts_sym.preserve_symlinks = .ts_true
	mut resolver_sym := module.new_module_resolver(cached, app_dir, opts_sym)
	resolved_sym, _ := resolver_sym.resolve_module_name('real-lib', cfg.file_names[0], .esnext,
		none)
	assert resolved_sym.resolved_file_name == fs.normalize_path(os.join_path(link_path, 'dist',
		'index.d.ts'))
	assert resolved_sym.original_path == ''
}

fn test_root_dirs_and_base_url_resolution() {
	disk := fs.new_os_fs()
	mut vfs := fs.new_overlay_fs(disk, '/proj')
	vfs.set_overlay('/proj/src/views/home.ts', 'import "./generated";', 1)
	vfs.set_overlay('/proj/gen/views/generated.ts', 'export const g = 1;', 1)
	vfs.set_overlay('/proj/lib/util.ts', 'export const u = 2;', 1)

	opts := module.CompilerOptions{
		module_resolution: .bundler
		root_dirs:         ['/proj/src', '/proj/gen']
		base_url:          '/proj/lib'
	}
	mut resolver := module.new_module_resolver(vfs, '/proj', opts)

	r_rd, _ := resolver.resolve_module_name('./generated', '/proj/src/views/home.ts', .esnext,
		none)
	assert r_rd.resolved_file_name == '/proj/gen/views/generated.ts'

	r_bu, _ := resolver.resolve_module_name('util', '/proj/src/views/home.ts', .esnext, none)
	assert r_bu.resolved_file_name == '/proj/lib/util.ts'

	mut sh := module.new_specifier_host(vfs, '/proj', opts)
	spec := module.get_module_specifier(&opts, mut sh, module.SourceFileSpecifierInfo{
		file_name: '/proj/src/views/home.ts'
	}, '/proj/src/views/home.ts', '', '/proj/gen/views/generated.ts', module.ModuleSpecifierOptions{})
	assert spec == './generated'
}

fn test_excluded_directory_pruning_and_extension_priority() {
	disk := fs.new_os_fs()
	mut vfs := fs.new_overlay_fs(disk, '/prio')
	vfs.set_overlay('/prio/tsconfig.json', '{
		"compilerOptions": { "allowJs": true },
		"files": ["src/explicit.ts"],
		"include": ["src/**/*"],
		"exclude": ["src/ignored", "dist"]
	}', 1)
	vfs.set_overlay('/prio/src/explicit.ts', 'export const e = 1;', 1)
	vfs.set_overlay('/prio/src/explicit.tsx', 'export const e = 1;', 1)
	vfs.set_overlay('/prio/src/mod.ts', 'export const m = 1;', 1)
	vfs.set_overlay('/prio/src/mod.tsx', 'export const m = 2;', 1)
	vfs.set_overlay('/prio/src/mod.js', 'export const mj = 2;', 1)
	vfs.set_overlay('/prio/src/only_js.js', 'export const j = 3;', 1)
	vfs.set_overlay('/prio/src/ignored/deep/skip.ts', 'export const s = 4;', 1)
	vfs.set_overlay('/prio/dist/out.js', 'export const o = 5;', 1)

	cfg := module.parse_tsconfig('/prio/tsconfig.json', vfs, '/prio', none, none)
	assert cfg.errors.len == 0
	assert cfg.file_names == [
		'/prio/src/explicit.ts',
		'/prio/src/mod.js',
		'/prio/src/mod.ts',
		'/prio/src/only_js.js',
	]
}
