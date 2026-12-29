module main

import src.fs
import src.module as tsmod

fn make_pr0_vfs(root string) &fs.OverlayFS {
	return fs.new_overlay_fs(fs.new_os_fs_with_case(true), root)
}

fn test_pr0_bundler_6402_trace_cjs_mode() {
	mut ov := make_pr0_vfs('/pr0_bundler')
	ov.set_overlay('/pr0_bundler/app.ts', 'import { useState } from "react";', 1)
	ov.set_overlay('/pr0_bundler/node_modules/preact/compat/package.json', '{"name":"preact-compat","version":"1.0.0","types":"./index.d.ts"}',
		1)
	ov.set_overlay('/pr0_bundler/node_modules/preact/compat/index.d.ts', 'export declare function useState(): void;',
		1)

	mut paths := tsmod.OrderedPaths{}
	paths.set('react', ['./node_modules/preact/compat/'])
	mut r := tsmod.new_module_resolver(ov, '/pr0_bundler', tsmod.CompilerOptions{
		module:            .preserve
		module_resolution: .bundler
		paths:             paths
		paths_base_path:   '/pr0_bundler'
		trace_resolution:  .ts_true
	})

	res, traces := r.resolve_module_name('react', '/pr0_bundler/app.ts', .esnext, none)
	assert res.is_resolved()
	assert res.resolved_file_name == '/pr0_bundler/node_modules/preact/compat/index.d.ts'
	assert traces.any(it.code == 6402
		&& it.format() == "Resolving in CJS mode with conditions 'import', 'types'.")
	r.clear_caches()
}

fn test_pr0_imports_root_wildcard_6272_trace_and_scope_traces() {
	mut ov := make_pr0_vfs('/pr0_imp')
	ov.set_overlay('/pr0_imp/with_pkg/package.json', '{"name":"app","imports":{"#/*":"./src/*"}}',
		1)
	ov.set_overlay('/pr0_imp/with_pkg/index.ts', 'export {};', 1)
	ov.set_overlay('/pr0_imp/with_pkg/src/foo.ts', 'export const x = 1;', 1)
	ov.set_overlay('/pr0_imp/no_imp_pkg/package.json', '{"name":"noimp"}', 1)
	ov.set_overlay('/pr0_imp/no_imp_pkg/index.ts', 'export {};', 1)
	ov.set_overlay('/pr0_imp/no_scope/index.ts', 'export {};', 1)

	// Node16 disallows `#/...` root wildcard and must trace 6272
	mut r16 := tsmod.new_module_resolver(ov, '/pr0_imp/with_pkg', tsmod.CompilerOptions{
		module:            .node16
		module_resolution: .node16
		trace_resolution:  .ts_true
	})
	res16, tr16 := r16.resolve_module_name('#/foo.js', '/pr0_imp/with_pkg/index.ts',
		.esnext, none)
	assert !res16.is_resolved()
	assert tr16.any(it.code == 6272
		&& it.format() == "Invalid import specifier '#/foo.js' has no possible resolutions.")

	// Missing import specifier traces 6271
	res_miss, tr_miss := r16.resolve_module_name('#missing', '/pr0_imp/with_pkg/index.ts',
		.esnext, none)
	assert !res_miss.is_resolved()
	assert tr_miss.any(it.code == 6271 && it.format().contains('#missing'))

	// Package scope without imports field traces 6273
	res_no_imp, tr_no_imp := r16.resolve_module_name('#anything', '/pr0_imp/no_imp_pkg/index.ts',
		.esnext, none)
	assert !res_no_imp.is_resolved()
	assert tr_no_imp.any(it.code == 6273 && it.format().contains('no imports defined'))

	// Missing package.json scope traces 6270
	res_no_scope, tr_no_scope := r16.resolve_module_name('#anything', '/pr0_imp/no_scope/index.ts',
		.esnext, none)
	assert !res_no_scope.is_resolved()
	assert tr_no_scope.any(it.code == 6270 && it.format().contains('no containing package.json scope'))
	r16.clear_caches()

	// NodeNext allows `#/...` root wildcard
	mut rnext := tsmod.new_module_resolver(ov, '/pr0_imp/with_pkg', tsmod.CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		trace_resolution:  .ts_true
	})
	res_next, tr_next := rnext.resolve_module_name('#/foo.js', '/pr0_imp/with_pkg/index.ts',
		.esnext, none)
	assert res_next.is_resolved()
	assert res_next.resolved_file_name == '/pr0_imp/with_pkg/src/foo.ts'
	assert !tr_next.any(it.code == 6272)
	rnext.clear_caches()
}

fn test_pr0_exports_conditional_traces_and_ambiguous_root_2209_2210() {
	mut ov := make_pr0_vfs('/pr0_exp')
	ov.set_overlay('/pr0_exp/app/index.ts', 'export {};', 1)
	ov.set_overlay('/pr0_exp/app/node_modules/cond/package.json', '{"name":"cond","version":"1.0.0","exports":{".":{"browser":"./browser.d.ts","import":{"types":"./esm/missing.d.ts","default":"./esm/index.mjs"}},"./blocked":null}}',
		1)
	ov.set_overlay('/pr0_exp/app/node_modules/cond/esm/index.mjs', 'export const ok = 1;',
		1)
	ov.set_overlay('/pr0_exp/ambig/package.json', '{"name":"ambig","version":"1.0.0","exports":{"./out":"./dist/index.js"},"imports":{"#out":"./dist/index.js"}}',
		1)
	ov.set_overlay('/pr0_exp/ambig/index.ts', 'export {};', 1)

	mut r := tsmod.new_module_resolver(ov, '/pr0_exp/app', tsmod.CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		trace_resolution:  .ts_true
	})
	res, tr := r.resolve_module_name('cond', '/pr0_exp/app/index.ts', .esnext, none)
	assert res.is_resolved()
	assert res.resolved_file_name == '/pr0_exp/app/node_modules/cond/esm/index.mjs'
	assert tr.any(it.code == 6413 && it.format() == 'Entering conditional exports.')
	assert tr.any(it.code == 6405 && it.format() == "Saw non-matching condition 'browser'.")
	assert tr.any(it.code == 6403 && it.format() == "Matched 'exports' condition 'import'.")
	assert tr.any(it.code == 6415 && it.format() == "Failed to resolve under condition 'types'.")
	assert tr.any(it.code == 6414 && it.format() == "Resolved under condition 'default'.")
	assert tr.any(it.code == 6416 && it.format() == 'Exiting conditional exports.')

	res_null, tr_null := r.resolve_module_name('cond/blocked', '/pr0_exp/app/index.ts',
		.esnext, none)
	assert !res_null.is_resolved()
	assert tr_null.any(it.code == 6274 && it.format().contains('explicitly maps specifier'))

	res_missing, tr_missing := r.resolve_module_name('cond/unknown', '/pr0_exp/app/index.ts',
		.esnext, none)
	assert !res_missing.is_resolved()
	assert tr_missing.any(it.code == 6276 && it.format().contains('Export specifier'))
	r.clear_caches()

	// Ambiguous rootDir diagnostics must use TS2209 (exports) and TS2210 (imports)
	mut r_amb := tsmod.new_module_resolver(ov, '/pr0_exp/ambig', tsmod.CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		out_dir:           '/pr0_exp/ambig/dist'
	})
	res_exp, _ := r_amb.resolve_module_name('ambig/out', '/pr0_exp/ambig/index.ts',
		.esnext, none)
	assert !res_exp.is_resolved()
	assert res_exp.resolution_diagnostics.any(it.code == 2209)

	res_imp, _ := r_amb.resolve_module_name('#out', '/pr0_exp/ambig/index.ts', .esnext,
		none)
	assert !res_imp.is_resolved()
	assert res_imp.resolution_diagnostics.any(it.code == 2210)
	r_amb.clear_caches()
}

fn test_pr0_types_versions_dir_check_no_bogus_index_probe() {
	mut ov := make_pr0_vfs('/pr0_tv')
	ov.set_overlay('/pr0_tv/main.ts', 'export {};', 1)
	ov.set_overlay('/pr0_tv/node_modules/ext/package.json', '{"name":"ext","version":"1.0.0","types":"index","typesVersions":{">=3.1.0-0":{"*":["ts3.1/*"]}}}',
		1)
	ov.set_overlay('/pr0_tv/node_modules/ext/ts3.1/index.d.ts', 'export const a = 1;',
		1)

	mut r := tsmod.new_module_resolver(ov, '/pr0_tv', tsmod.CompilerOptions{
		module:           .commonjs
		trace_resolution: .ts_true
	})
	res_missing, tr_missing := r.resolve_module_name('ext/other', '/pr0_tv/main.ts',
		.commonjs, none)
	assert !res_missing.is_resolved()
	assert !tr_missing.any(it.code == 6096
		&& it.format().contains('/node_modules/ext/ts3.1/other/index.ts'))
	assert tr_missing.any(it.code == 6148
		&& it.format().contains('/node_modules/ext/other/ts3.1'))
	r.clear_caches()
}

fn test_pr0_trace_resolution_deterministic_across_repeated_and_cached_lookups() {
	mut ov := make_pr0_vfs('/pr0_det')
	ov.set_overlay('/pr0_det/file.tsx', 'export const a = 1;', 1)
	ov.set_overlay('/pr0_det/other.tsx', 'export const b = 2;', 1)
	ov.set_overlay('/pr0_det/node_modules/@types/react/package.json', '{"name":"@types/react","version":"0.0.1","main":"","types":"index.d.ts"}',
		1)
	ov.set_overlay('/pr0_det/node_modules/@types/react/index.d.ts', 'export const x = 1;',
		1)
	ov.set_overlay('/pr0_det/node_modules/@types/react/jsx-runtime.d.ts', 'export const j = 1;',
		1)

	mut first_lines := []string{}
	for run in 0 .. 3 {
		mut r := tsmod.new_module_resolver(ov, '/pr0_det', tsmod.CompilerOptions{
			module:            .nodenext
			module_resolution: .nodenext
			trace_resolution:  .ts_true
		})
		res1, tr1 := r.resolve_module_name('react/jsx-runtime', '/pr0_det/file.tsx',
			.commonjs, none)
		assert res1.is_resolved()
		assert tr1.any(it.code == 6099
			&& it.format().contains('/node_modules/@types/react/package.json'))

		// Second lookup in the same resolver deterministically sees cached lookup (6239)
		res2, tr2 := r.resolve_module_name('react/jsx-runtime', '/pr0_det/other.tsx',
			.commonjs, none)
		assert res2.is_resolved()
		assert tr2.any(it.code == 6239
			&& it.format().contains('/node_modules/@types/react/package.json'))

		mut combined := []string{cap: tr1.len + tr2.len}
		for te in tr1 {
			combined << te.format()
		}
		for te in tr2 {
			combined << te.format()
		}
		if run == 0 {
			first_lines = combined.clone()
		} else {
			assert combined == first_lines
		}
		r.clear_caches()
		r.clear_caches()
	}
}
