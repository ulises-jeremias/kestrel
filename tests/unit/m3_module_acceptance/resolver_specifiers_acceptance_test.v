module m3_module_acceptance

import os
import src.fs
import src.module
import sync

fn make_res_vfs(root string) &fs.OverlayFS {
	disk := fs.new_os_fs_with_case(true)
	cached := fs.new_dir_cache(disk)
	return fs.new_overlay_fs(cached, root)
}

fn test_resolver_modes_conditional_exports_imports_and_semver() {
	mut vfs := make_res_vfs('/ws')
	vfs.set_overlay('/ws/package.json', '{
		"name": "self-pkg",
		"version": "1.0.0",
		"type": "module",
		"imports": {
			"#local/*": "./src/internal/*.ts",
			"#/root-only": "./src/root.ts",
			"#blocked": null,
			"#dep-alias": "cond-pkg"
		},
		"exports": {
			".": {
				"types": "./src/public.ts",
				"default": "./dist/public.js"
			},
			"./sub/*": "./src/sub/*.ts"
		}
	}', 1)
	vfs.set_overlay('/ws/src/entry.ts', '', 1)
	vfs.set_overlay('/ws/src/entry.cjs', '', 1)
	vfs.set_overlay('/ws/src/public.ts', 'export const p = 1;', 1)
	vfs.set_overlay('/ws/src/sub/item.ts', 'export const item = 2;', 1)
	vfs.set_overlay('/ws/src/internal/helper.ts', 'export const h = 3;', 1)
	vfs.set_overlay('/ws/src/root.ts', 'export const r = 4;', 1)

	vfs.set_overlay('/ws/node_modules/cond-pkg/package.json', '{
		"name": "cond-pkg",
		"version": "4.2.0",
		"exports": {
			".": {
				"types@<6.0": "./dist/legacy.d.ts",
				"types@>=7.0": {
					"edge": "./dist/edge.d.ts",
					"import": "./dist/esm.d.ts",
					"require": "./dist/cjs.d.ts",
					"node": "./dist/node.d.ts",
					"default": "./dist/def.d.ts"
				}
			},
			"./glob/*.js": {
				"types": "./dist/glob/*.d.ts",
				"default": "./dist/glob/*.js"
			},
			"./secret/*": null
		}
	}', 1)
	vfs.set_overlay('/ws/node_modules/cond-pkg/dist/legacy.d.ts', '', 1)
	vfs.set_overlay('/ws/node_modules/cond-pkg/dist/edge.d.ts', '', 1)
	vfs.set_overlay('/ws/node_modules/cond-pkg/dist/esm.d.ts', '', 1)
	vfs.set_overlay('/ws/node_modules/cond-pkg/dist/cjs.d.ts', '', 1)
	vfs.set_overlay('/ws/node_modules/cond-pkg/dist/node.d.ts', '', 1)
	vfs.set_overlay('/ws/node_modules/cond-pkg/dist/def.d.ts', '', 1)
	vfs.set_overlay('/ws/node_modules/cond-pkg/dist/glob/mod.d.ts', '', 1)
	vfs.set_overlay('/ws/node_modules/cond-pkg/dist/secret/hidden.d.ts', '', 1)

	// 1. nodenext ESM vs CJS condition selection, types@>=7.0 semver, trailer wildcard, null blocking
	mut nn_res := module.new_module_resolver(vfs, '/ws', module.CompilerOptions{
		module: .nodenext
		module_resolution: .nodenext
	})
	r_esm, _ := nn_res.resolve_module_name('cond-pkg', '/ws/src/entry.ts', .esnext, none)
	assert r_esm.resolved_file_name == '/ws/node_modules/cond-pkg/dist/esm.d.ts'

	r_cjs, _ := nn_res.resolve_module_name('cond-pkg', '/ws/src/entry.cjs', .commonjs, none)
	assert r_cjs.resolved_file_name == '/ws/node_modules/cond-pkg/dist/cjs.d.ts'

	// Wildcard with trailer ("./glob/*.js")
	r_trailer, _ := nn_res.resolve_module_name('cond-pkg/glob/mod.js', '/ws/src/entry.ts',
		.esnext, none)
	assert r_trailer.resolved_file_name == '/ws/node_modules/cond-pkg/dist/glob/mod.d.ts'

	// Null blocked subpath
	r_null, _ := nn_res.resolve_module_name('cond-pkg/secret/hidden', '/ws/src/entry.ts',
		.esnext, none)
	assert !r_null.is_resolved()

	// #imports: local wildcard, bare package alias, blocked null, and #/ root import (nodenext)
	r_imp, _ := nn_res.resolve_module_name('#local/helper', '/ws/src/entry.ts', .esnext,
		none)
	assert r_imp.resolved_file_name == '/ws/src/internal/helper.ts'
	r_imp_alias, _ := nn_res.resolve_module_name('#dep-alias', '/ws/src/entry.ts', .esnext,
		none)
	assert r_imp_alias.resolved_file_name == '/ws/node_modules/cond-pkg/dist/esm.d.ts'
	r_imp_null, _ := nn_res.resolve_module_name('#blocked', '/ws/src/entry.ts', .esnext,
		none)
	assert !r_imp_null.is_resolved()
	r_imp_root_nn, _ := nn_res.resolve_module_name('#/root-only', '/ws/src/entry.ts', .esnext,
		none)
	assert r_imp_root_nn.resolved_file_name == '/ws/src/root.ts'

	// Self-referencing via package name + subpath
	r_self, _ := nn_res.resolve_module_name('self-pkg', '/ws/src/internal/helper.ts',
		.esnext, none)
	assert r_self.resolved_file_name == '/ws/src/public.ts'
	r_self_sub, _ := nn_res.resolve_module_name('self-pkg/sub/item', '/ws/src/entry.ts',
		.esnext, none)
	assert r_self_sub.resolved_file_name == '/ws/src/sub/item.ts'

	// 2. node16: #/ root imports are NOT supported in node16
	mut n16_res := module.new_module_resolver(vfs, '/ws', module.CompilerOptions{
		module: .node16
		module_resolution: .node16
	})
	r_imp_root_n16, _ := n16_res.resolve_module_name('#/root-only', '/ws/src/entry.ts',
		.esnext, none)
	assert !r_imp_root_n16.is_resolved()

	// 3. bundler + customConditions ("edge")
	mut bund_res := module.new_module_resolver(vfs, '/ws', module.CompilerOptions{
		module: .esnext
		module_resolution: .bundler
		custom_conditions: ['edge']
	})
	r_edge, _ := bund_res.resolve_module_name('cond-pkg', '/ws/src/entry.ts', .esnext, none)
	assert r_edge.resolved_file_name == '/ws/node_modules/cond-pkg/dist/edge.d.ts'

	// 4. classic: ignores node_modules exports and walks ancestor dirs for bare specifier
	vfs.set_overlay('/ws/classic_top.ts', 'export const ct = 1;', 1)
	mut classic_res := module.new_module_resolver(vfs, '/ws', module.CompilerOptions{
		module_resolution: .classic
	})
	r_classic, _ := classic_res.resolve_module_name('classic_top', '/ws/src/internal/helper.ts',
		.none_, none)
	assert r_classic.resolved_file_name == '/ws/classic_top.ts'
	r_classic_nm, _ := classic_res.resolve_module_name('cond-pkg', '/ws/src/entry.ts',
		.none_, none)
	assert !r_classic_nm.is_resolved()
}

fn test_resolver_paths_base_url_root_dirs_suffixes_and_at_types() {
	mut vfs := make_res_vfs('/p')
	vfs.set_overlay('/p/src/app.ts', '', 1)
	vfs.set_overlay('/p/src/features/auth.ts', '', 1)
	vfs.set_overlay('/p/gen/views/list.ts', '', 1)
	vfs.set_overlay('/p/base/common/log.ts', '', 1)
	vfs.set_overlay('/p/src/widget.android.ts', '', 1)
	vfs.set_overlay('/p/src/widget.ts', '', 1)
	vfs.set_overlay('/p/node_modules/@types/org__client/package.json', '{
		"name": "@types/org__client",
		"version": "1.2.3"
	}', 1)
	vfs.set_overlay('/p/node_modules/@types/org__client/index.d.ts', '', 1)

	mut paths := module.OrderedPaths{}
	paths.set('@feat/*', ['./nonexistent/*', './src/features/*'])

	opts := module.CompilerOptions{
		module_resolution: .bundler
		paths: paths
		paths_base_path: '/p'
		base_url: '/p/base'
		root_dirs: ['/p/src', '/p/gen']
		module_suffixes: ['.android', '']
	}
	mut resolver := module.new_module_resolver(vfs, '/p', opts)

	// paths fallback array
	rp, _ := resolver.resolve_module_name('@feat/auth', '/p/src/app.ts', .esnext, none)
	assert rp.resolved_file_name == '/p/src/features/auth.ts'

	// baseUrl
	rbu, _ := resolver.resolve_module_name('common/log', '/p/src/app.ts', .esnext, none)
	assert rbu.resolved_file_name == '/p/base/common/log.ts'

	// rootDirs cross-root relative import
	rrd, _ := resolver.resolve_module_name('./views/list', '/p/src/app.ts', .esnext, none)
	assert rrd.resolved_file_name == '/p/gen/views/list.ts'

	// moduleSuffixes priority (.android before '')
	rsuf, _ := resolver.resolve_module_name('./widget', '/p/src/app.ts', .esnext, none)
	assert rsuf.resolved_file_name == '/p/src/widget.android.ts'

	// Scoped @types mangling (@org/client -> @types/org__client)
	rat, _ := resolver.resolve_module_name('@org/client', '/p/src/app.ts', .esnext, none)
	assert rat.resolved_file_name == '/p/node_modules/@types/org__client/index.d.ts'
	assert rat.package_id.name == '@types/org__client'
}

fn test_resolver_symlink_realpath_vs_preserve_symlinks_and_race() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_m3_sym_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}

	real_pkg := os.join_path(tmp, 'store', 'sym-pkg')
	nm_dir := os.join_path(tmp, 'proj', 'node_modules')
	src_dir := os.join_path(tmp, 'proj', 'src')
	os.mkdir_all(real_pkg) or { panic(err) }
	os.mkdir_all(nm_dir) or { panic(err) }
	os.mkdir_all(src_dir) or { panic(err) }

	os.write_file(os.join_path(real_pkg, 'package.json'), '{"name":"sym-pkg","version":"1.0.0","exports":{".":"./index.d.ts"}}') or {
		panic(err)
	}
	os.write_file(os.join_path(real_pkg, 'index.d.ts'), 'export declare const s: number;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(src_dir, 'index.ts'), 'export const x = 1;\n') or { panic(err) }

	link_pkg := os.join_path(nm_dir, 'sym-pkg')
	os.symlink(real_pkg, link_pkg) or { panic(err) }

	disk := fs.new_os_fs()
	cached := fs.new_dir_cache(disk)
	proj_dir := os.join_path(tmp, 'proj')
	entry := fs.normalize_path(os.join_path(src_dir, 'index.ts'))

	// preserveSymlinks: false -> realpath in resolved_file_name, symlink in original_path
	mut res_real := module.new_module_resolver(cached, proj_dir, module.CompilerOptions{
		module: .nodenext
		module_resolution: .nodenext
	})
	rr, _ := res_real.resolve_module_name('sym-pkg', entry, .esnext, none)
	assert rr.resolved_file_name == fs.normalize_path(os.join_path(real_pkg, 'index.d.ts'))
	assert rr.original_path == fs.normalize_path(os.join_path(link_pkg, 'index.d.ts'))

	// preserveSymlinks: true -> symlink path retained, original_path empty
	mut res_pres := module.new_module_resolver(cached, proj_dir, module.CompilerOptions{
		module: .nodenext
		module_resolution: .nodenext
		preserve_symlinks: .ts_true
	})
	rp, _ := res_pres.resolve_module_name('sym-pkg', entry, .esnext, none)
	assert rp.resolved_file_name == fs.normalize_path(os.join_path(link_pkg, 'index.d.ts'))
	assert rp.original_path == ''

	// Concurrent ModuleResolver stress under v -race across 8 threads
	mut wg := sync.new_waitgroup()
	for t in 0 .. 8 {
		wg.add(1)
		spawn fn [mut res_real, entry, t] (mut w sync.WaitGroup) {
			defer {
				w.done()
			}
			for i in 0 .. 40 {
				if (t + i) % 2 == 0 {
					r, _ := res_real.resolve_module_name('sym-pkg', entry, .esnext, none)
					assert r.is_resolved()
				} else {
					tr, _ := res_real.resolve_type_reference_directive('missing-types',
						entry, .esnext, none)
					assert !tr.is_resolved()
				}
			}
		}(mut wg)
	}
	wg.wait()

	res_real.clear_caches()
	rr_after, _ := res_real.resolve_module_name('sym-pkg', entry, .esnext, none)
	assert rr_after.is_resolved()
}

fn test_specifiers_relative_paths_exports_imports_and_at_types() {
	mut vfs := make_res_vfs('/sp')
	vfs.set_overlay('/sp/package.json', '{
		"name": "sp-app",
		"version": "1.0.0",
		"type": "module",
		"imports": {
			"#priv/*": "./src/private/*.ts"
		}
	}', 1)
	vfs.set_overlay('/sp/src/main.ts', '', 1)
	vfs.set_overlay('/sp/src/a/one.ts', '', 1)
	vfs.set_overlay('/sp/src/private/secret.ts', '', 1)
	vfs.set_overlay('/sp/src/aliased/deep/target.ts', '', 1)
	vfs.set_overlay('/sp/node_modules/@types/babel__core/index.d.ts', '', 1)
	vfs.set_overlay('/sp/node_modules/ui-kit/package.json', '{
		"name": "ui-kit",
		"exports": {
			"./button": {
				"types": "./dist/button.d.ts",
				"import": "./dist/button.mjs"
			},
			"./icons/*": {
				"types": "./dist/icons/*.d.ts",
				"import": "./dist/icons/*.mjs"
			}
		}
	}', 1)
	vfs.set_overlay('/sp/node_modules/ui-kit/dist/button.d.ts', '', 1)
	vfs.set_overlay('/sp/node_modules/ui-kit/dist/icons/star.d.ts', '', 1)

	mut paths := module.OrderedPaths{}
	paths.set('@alias/*', ['./src/aliased/*'])

	opts := module.CompilerOptions{
		module: .esnext
		module_resolution: .bundler
		paths: paths
		paths_base_path: '/sp'
	}
	mut host := module.new_specifier_host(vfs, '/sp', opts)
	importing := module.SourceFileSpecifierInfo{
		file_name: '/sp/src/main.ts'
	}

	// Shortest relative
	s_rel := module.get_module_specifier(&opts, mut host, importing, '/sp/src/main.ts',
		'', '/sp/src/a/one.ts', module.ModuleSpecifierOptions{})
	assert s_rel == './a/one'

	// paths mapping (shorter component count than deep relative or non-relative pref)
	s_paths := module.get_module_specifier(&opts, mut host, importing, '/sp/src/main.ts',
		'', '/sp/src/aliased/deep/target.ts', module.ModuleSpecifierOptions{})
	assert s_paths == '@alias/deep/target'

	// #imports mapping
	s_imp := module.get_module_specifier(&opts, mut host, importing, '/sp/src/main.ts',
		'', '/sp/src/private/secret.ts', module.ModuleSpecifierOptions{})
	assert s_imp == '#priv/secret'

	// package.json exports exact & pattern
	s_exp_exact := module.get_module_specifier(&opts, mut host, importing, '/sp/src/main.ts',
		'', '/sp/node_modules/ui-kit/dist/button.d.ts', module.ModuleSpecifierOptions{})
	assert s_exp_exact == 'ui-kit/button'

	s_exp_pat := module.get_module_specifier(&opts, mut host, importing, '/sp/src/main.ts',
		'', '/sp/node_modules/ui-kit/dist/icons/star.d.ts', module.ModuleSpecifierOptions{})
	assert s_exp_pat == 'ui-kit/icons/star'

	// @types unmangling
	s_at_types := module.get_module_specifier(&opts, mut host, importing, '/sp/src/main.ts',
		'', '/sp/node_modules/@types/babel__core/index.d.ts', module.ModuleSpecifierOptions{})
	assert s_at_types == '@babel/core'

	// nodenext enforces .js extension on relative specifiers
	nn_opts := module.CompilerOptions{
		module: .nodenext
		module_resolution: .nodenext
	}
	mut nn_host := module.new_specifier_host(vfs, '/sp', nn_opts)
	s_nn_rel := module.get_module_specifier(&nn_opts, mut nn_host, importing, '/sp/src/main.ts',
		'', '/sp/src/a/one.ts', module.ModuleSpecifierOptions{})
	assert s_nn_rel == './a/one.js'
}
