module module

import fs
import os
import sync

fn make_test_vfs(root string) &fs.OverlayFS {
	disk := fs.new_os_fs_with_case(true)
	cached := fs.new_dir_cache(disk)
	return fs.new_overlay_fs(cached, root)
}

fn test_jsonc_comments_trailing_commas_and_escapes() {
	src := '// line comment\n{\n  /* block\n     comment */\n  "a": "hello\\n\\u0041\\uD83D\\uDE00",\n  "b": [1, -2.5e2, true, false, null,],\n}\n'
	res := parse_jsonc(src, JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		file_name:             'tsconfig.json'
	})
	assert !res.has_errors()
	assert res.root.kind == .object_kind
	assert (res.root.get('a') or { JsonValue{} }).as_string() == 'hello\nA😀'
	arr := (res.root.get('b') or { JsonValue{} }).as_array()
	assert arr.len == 5
	assert arr[0].as_number() == 1.0
	assert arr[1].as_number() == -250.0
	assert arr[2].as_bool() == true
	assert arr[3].as_bool() == false
	assert arr[4].is_null()

	// Strict JSON must reject comments and trailing commas with spans
	strict := parse_strict_json(src, 'package.json')
	assert strict.has_errors()
	assert strict.diagnostics[0].code == 1012
}

fn test_jsonc_error_recovery_and_unterminated() {
	bad := '{\n  "k": "unterminated\n}'
	res := parse_jsonc(bad, JsonParseOptions{
		file_name: 'bad.json'
	})
	assert res.has_errors()
	assert res.diagnostics[0].code == 1002

	unclosed_comment := '/* oops'
	res2 := parse_jsonc(unclosed_comment, JsonParseOptions{
		file_name: 'bad.json'
	})
	assert res2.has_errors()
	assert res2.diagnostics[0].code == 1010
}

fn test_compiler_options_defaults_and_table() {
	mut opts := CompilerOptions{}
	assert opts.get_emit_script_target() == .es2026
	assert opts.get_emit_module_kind() == .es2022
	assert opts.get_module_resolution_kind() == .bundler
	assert opts.get_strict_option_value(opts.strict_null_checks)
	opts.strict = .ts_false
	assert !opts.get_strict_option_value(opts.strict_null_checks)
	opts.strict_null_checks = .ts_true
	assert opts.get_strict_option_value(opts.strict_null_checks)

	opts.module = .nodenext
	assert opts.get_module_resolution_kind() == .nodenext
	assert opts.get_emit_module_detection_kind() == .force
	assert opts.get_resolve_json_module()

	decls := options_declarations()
	nmap := new_option_name_map(decls)
	assert (nmap.get('strictNullChecks') or { panic('missing') }).strict_flag
	assert (nmap.get_from_short('d') or { panic('missing') }).name == 'declaration'
	assert (nmap.get_from_short('p') or { panic('missing') }).name == 'project'
	assert (nmap.get('fast') or { panic('missing') }).name == 'fast'
	assert (nmap.get('singleThreaded') or { panic('missing') }).name == 'singleThreaded'
	assert (nmap.get('checkers') or { panic('missing') }).name == 'checkers'
	assert (nmap.get('erasableSyntaxOnly') or { panic('missing') }).name == 'erasableSyntaxOnly'
	assert (nmap.get('isolatedDeclarations') or { panic('missing') }).name == 'isolatedDeclarations'
	assert (nmap.get_spelling_suggestion('strictNulChecks') or { panic('missing') }).name == 'strictNullChecks'
}

fn test_cli_parsing_and_build_options() {
	mut vfs := make_test_vfs('/proj')
	vfs.set_overlay('/proj/args.rsp', '--strict --target es2022 "src/main.ts"', 1)

	res := parse_command_line(['--noEmit', '--checkers', '4', '--fast', '@args.rsp', '-d', '--lib',
		'es2022,dom'], vfs, '/proj')
	assert res.errors.len == 0
	assert res.compiler_options.no_emit.is_true()
	assert (res.compiler_options.checkers or { 0 }) == 4
	assert res.compiler_options.fast.is_true()
	assert res.compiler_options.strict.is_true()
	assert res.compiler_options.target == .es2022
	assert res.compiler_options.declaration.is_true()
	assert res.file_names == ['src/main.ts']
	assert (res.compiler_options.lib or { []string{} }) == ['lib.es2022.d.ts', 'lib.dom.d.ts']

	bres := parse_build_command_line(['-b', '--verbose', '--builders', '2', 'packages/a'],
		vfs, '/proj')
	assert bres.errors.len == 0
	assert bres.build_options.verbose.is_true()
	assert (bres.build_options.builders or { 0 }) == 2
	assert bres.projects == ['packages/a']
}

fn test_tsconfig_extends_chain_globs_and_composite() {
	mut vfs := make_test_vfs('/ws')
	vfs.set_overlay('/ws/tsconfig.base.json', '{
		"compilerOptions": {
			"strict": true,
			"target": "es2022",
			"module": "nodenext",
			"paths": { "@app/*": ["./src/*"] }
		},
		"exclude": ["**/*.spec.ts"]
	}', 1)
	vfs.set_overlay('/ws/packages/core/node_modules/@my/preset/tsconfig.json', '{
		"compilerOptions": {
			"composite": true,
			"declarationMap": true
		}
	}', 1)
	vfs.set_overlay('/ws/packages/core/tsconfig.json', '{
		"extends": ["../../tsconfig.base.json", "@my/preset"],
		"compilerOptions": {
			"outDir": "\${configDir}/dist",
			"rootDir": "\${configDir}/src"
		},
		"include": ["src/**/*"],
		"references": [{ "path": "../shared" }]
	}', 1)
	vfs.set_overlay('/ws/packages/core/src/index.ts', 'export const a = 1;', 1)
	vfs.set_overlay('/ws/packages/core/src/util.ts', 'export const b = 2;', 1)
	vfs.set_overlay('/ws/packages/core/src/util.spec.ts', 'export const t = 3;', 1)
	vfs.set_overlay('/ws/packages/core/dist/index.js', 'export const a = 1;', 1)

	cache := new_extended_config_cache()
	parsed := parse_tsconfig('/ws/packages/core/tsconfig.json', vfs, '/ws', none, cache)
	assert parsed.errors.len == 0
	assert parsed.compiler_options.composite.is_true()
	assert parsed.compiler_options.declaration.is_true()
	assert parsed.compiler_options.incremental.is_true()
	assert parsed.compiler_options.strict.is_true()
	assert parsed.compiler_options.target == .es2022
	assert parsed.compiler_options.module == .nodenext
	assert parsed.compiler_options.out_dir == '/ws/packages/core/dist'
	assert parsed.compiler_options.root_dir == '/ws/packages/core/src'
	assert parsed.compiler_options.paths_base_path == '/ws'
	assert parsed.project_references.len == 1
	assert parsed.project_references[0].path == '/ws/packages/shared'
	assert parsed.file_names == ['/ws/packages/core/src/index.ts', '/ws/packages/core/src/util.ts']

	// Composite disabling declaration/incremental must error
	bad := parse_tsconfig_from_text('/ws/bad.json', '{
		"compilerOptions": { "composite": true, "declaration": false, "incremental": false }
	}', vfs, '/ws', none, none)
	assert bad.errors.any(it.code == 6304)
	assert bad.errors.any(it.code == 6379)
}

fn test_tsconfig_circular_extends() {
	mut vfs := make_test_vfs('/circ')
	vfs.set_overlay('/circ/a.json', '{ "extends": "./b.json" }', 1)
	vfs.set_overlay('/circ/b.json', '{ "extends": "./a.json" }', 1)
	parsed := parse_tsconfig('/circ/a.json', vfs, '/circ', none, none)
	assert parsed.errors.any(it.code == 18000)
}

fn test_package_json_and_semver_types_versions() {
	raw := '{
		"name": "@acme/pkg",
		"version": "1.2.3",
		"type": "module",
		"exports": {
			".": {
				"types": "./dist/index.d.ts",
				"import": "./dist/index.mjs"
			},
			"./sub/*": "./dist/sub/*.js"
		},
		"imports": {
			"#internal/*": "./src/internal/*.ts"
		},
		"typesVersions": {
			">=5.0": {
				"*": ["ts5/*"]
			}
		}
	}'
	fields, ok := parse_package_json(raw)
	assert ok
	assert fields.name.value == '@acme/pkg'
	assert fields.pkg_type.value == 'module'
	assert classify_exports_or_imports(&fields.exports) == .subpaths
	assert classify_exports_or_imports(&fields.imports) == .imports

	mut pkg := PackageJson{
		fields:    fields
		parseable: true
	}
	mut tr := []TraceEntry{}
	vp := pkg.get_version_paths(mut tr, false)
	assert vp.exists
	assert (vp.paths.get('*') or { []string{} }) == ['ts5/*']
}

fn test_resolver_node16_nodenext_bundler_exports_imports_paths() {
	mut vfs := make_test_vfs('/app')
	vfs.set_overlay('/app/package.json', '{
		"name": "my-app",
		"version": "1.0.0",
		"type": "module",
		"imports": {
			"#utils/*": "./src/utils/*.ts"
		},
		"exports": {
			".": "./src/index.ts"
		}
	}', 1)
	vfs.set_overlay('/app/src/index.ts', 'export const x = 1;', 1)
	vfs.set_overlay('/app/src/helper.ts', 'export const h = 2;', 1)
	vfs.set_overlay('/app/src/utils/fmt.ts', 'export const fmt = 3;', 1)
	vfs.set_overlay('/app/src/shared/core.ts', 'export const c = 4;', 1)
	vfs.set_overlay('/app/node_modules/cool-lib/package.json', '{
		"name": "cool-lib",
		"version": "2.0.0",
		"exports": {
			".": {
				"types@>=6.0": "./dist/ts7.d.ts",
				"types": "./dist/index.d.ts",
				"import": "./dist/index.mjs",
				"require": "./dist/index.cjs"
			},
			"./feature/*": {
				"types": "./dist/features/*.d.ts",
				"default": "./dist/features/*.js"
			},
			"./blocked": null
		}
	}', 1)
	vfs.set_overlay('/app/node_modules/cool-lib/dist/ts7.d.ts', 'export declare const v: number;',
		1)
	vfs.set_overlay('/app/node_modules/cool-lib/dist/index.d.ts', 'export declare const old: number;',
		1)
	vfs.set_overlay('/app/node_modules/cool-lib/dist/features/auth.d.ts', 'export declare const auth: boolean;',
		1)
	vfs.set_overlay('/app/node_modules/@types/legacy/package.json', '{
		"name": "@types/legacy",
		"version": "1.0.0"
	}', 1)
	vfs.set_overlay('/app/node_modules/@types/legacy/index.d.ts', 'export declare const legacy: string;',
		1)

	mut paths := OrderedPaths{}
	paths.set('@shared/*', ['./src/shared/*'])

	opts := CompilerOptions{
		module:                        .nodenext
		module_resolution:             .nodenext
		paths:                         paths
		paths_base_path:               '/app'
		allow_importing_ts_extensions: .ts_true
		no_emit:                       .ts_true
	}
	mut resolver := new_module_resolver(vfs, '/app', opts)

	// 1. Relative ESM .js -> .ts replacement
	r1, _ := resolver.resolve_module_name('./helper.js', '/app/src/index.ts', .esnext, none)
	assert r1.resolved_file_name == '/app/src/helper.ts'

	// 2. #imports subpath pattern
	r2, _ := resolver.resolve_module_name('#utils/fmt', '/app/src/index.ts', .esnext, none)
	assert r2.resolved_file_name == '/app/src/utils/fmt.ts'

	// 3. Conditional exports with versioned types@>=6.0
	r3, _ := resolver.resolve_module_name('cool-lib', '/app/src/index.ts', .esnext, none)
	assert r3.resolved_file_name == '/app/node_modules/cool-lib/dist/ts7.d.ts'
	assert r3.package_id.name == 'cool-lib'

	// 4. Subpath exports pattern
	r4, _ := resolver.resolve_module_name('cool-lib/feature/auth', '/app/src/index.ts', .esnext,
		none)
	assert r4.resolved_file_name == '/app/node_modules/cool-lib/dist/features/auth.d.ts'

	// 5. Blocked export ("./blocked": null)
	r5, _ := resolver.resolve_module_name('cool-lib/blocked', '/app/src/index.ts', .esnext,
		none)
	assert !r5.is_resolved()

	// 6. tsconfig paths (nodenext ESM requires extension, bundler allows extensionless)
	r6, _ := resolver.resolve_module_name('@shared/core.js', '/app/src/index.ts', .esnext, none)
	assert r6.resolved_file_name == '/app/src/shared/core.ts'

	mut bundler_opts := opts.clone()
	bundler_opts.module = .esnext
	bundler_opts.module_resolution = .bundler
	mut bundler_res := new_module_resolver(vfs, '/app', bundler_opts)
	r6_bundler, _ := bundler_res.resolve_module_name('@shared/core', '/app/src/index.ts', .esnext,
		none)
	assert r6_bundler.resolved_file_name == '/app/src/shared/core.ts'

	// 7. @types fallback
	r7, _ := resolver.resolve_module_name('legacy', '/app/src/index.ts', .esnext, none)
	assert r7.resolved_file_name == '/app/node_modules/@types/legacy/index.d.ts'

	// 8. Self-name reference
	r8, _ := resolver.resolve_module_name('my-app', '/app/src/helper.ts', .esnext, none)
	assert r8.resolved_file_name == '/app/src/index.ts'
}

fn test_resolver_classic_and_node10_fallback() {
	mut vfs := make_test_vfs('/legacy')
	vfs.set_overlay('/legacy/a/b/c.ts', 'export const c = 1;', 1)
	vfs.set_overlay('/legacy/a/shared.ts', 'export const s = 2;', 1)
	vfs.set_overlay('/legacy/node_modules/oldpkg/package.json', '{
		"name": "oldpkg",
		"main": "lib/entry.js",
		"exports": { ".": "./esm/ignored.js" }
	}', 1)
	vfs.set_overlay('/legacy/node_modules/oldpkg/lib/entry.d.ts', 'export declare const x: number;',
		1)

	mut classic_res := new_module_resolver(vfs, '/legacy', CompilerOptions{
		module_resolution: .classic
	})
	rc, _ := classic_res.resolve_module_name('shared', '/legacy/a/b/c.ts', .none_, none)
	assert rc.resolved_file_name == '/legacy/a/shared.ts'

	mut node10_res := new_module_resolver(vfs, '/legacy', CompilerOptions{
		module_resolution: .node10
	})
	rn, _ := node10_res.resolve_module_name('oldpkg', '/legacy/a/b/c.ts', .commonjs, none)
	assert rn.resolved_file_name == '/legacy/node_modules/oldpkg/lib/entry.d.ts'
}

fn test_module_specifiers_generation() {
	mut vfs := make_test_vfs('/spec')
	vfs.set_overlay('/spec/src/index.ts', '', 1)
	vfs.set_overlay('/spec/src/features/user.ts', '', 1)
	vfs.set_overlay('/spec/node_modules/@types/lodash/index.d.ts', '', 1)
	vfs.set_overlay('/spec/node_modules/pkg/package.json', '{
		"name": "pkg",
		"exports": {
			"./sub": {
				"types": "./dist/sub.d.ts",
				"import": "./dist/sub.mjs"
			}
		}
	}', 1)
	vfs.set_overlay('/spec/node_modules/pkg/dist/sub.d.ts', '', 1)

	mut paths := OrderedPaths{}
	paths.set('@feat/*', ['./src/features/*'])
	opts := CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
		paths:             paths
		paths_base_path:   '/spec'
	}
	mut host := new_specifier_host(vfs, '/spec', opts)
	importing := SourceFileSpecifierInfo{
		file_name: '/spec/src/index.ts'
	}

	s1 := get_module_specifier(&opts, mut host, importing, '/spec/src/index.ts', '', '/spec/src/features/user.ts',
		ModuleSpecifierOptions{})
	assert s1 == '@feat/user' || s1 == './features/user'

	specs, kind := get_module_specifiers_for_file(importing, '/spec/src/features/user.ts',
		&opts, mut host, UserPreferences{
			import_module_specifier_preference: .non_relative
		}, ModuleSpecifierOptions{})
	assert kind == .paths
	assert specs == ['@feat/user']

	s_types := get_module_specifier(&opts, mut host, importing, '/spec/src/index.ts', '',
		'/spec/node_modules/@types/lodash/index.d.ts', ModuleSpecifierOptions{})
	assert s_types == 'lodash'

	s_exp := get_module_specifier(&opts, mut host, importing, '/spec/src/index.ts', '',
		'/spec/node_modules/pkg/dist/sub.d.ts', ModuleSpecifierOptions{})
	assert s_exp == 'pkg/sub'
}

fn test_concurrent_resolver_race_free() {
	mut vfs := make_test_vfs('/conc')
	vfs.set_overlay('/conc/node_modules/dep/package.json', '{
		"name": "dep",
		"version": "1.0.0",
		"exports": { ".": "./index.d.ts" }
	}', 1)
	vfs.set_overlay('/conc/node_modules/dep/index.d.ts', 'export const x: number;', 1)
	vfs.set_overlay('/conc/src/a.ts', '', 1)

	mut resolver := new_module_resolver(vfs, '/conc', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
	})

	mut wg := sync.new_waitgroup()
	for _ in 0 .. 8 {
		wg.add(1)
		spawn fn (mut r ModuleResolver, mut w sync.WaitGroup) {
			defer {
				w.done()
			}
			for _ in 0 .. 50 {
				res, _ := r.resolve_module_name('dep', '/conc/src/a.ts', .esnext, none)
				assert res.resolved_file_name == '/conc/node_modules/dep/index.d.ts'
			}
		}(mut resolver, mut wg)
	}
	wg.wait()
}

fn test_tsconfig_validation_and_jsconfig_defaults() {
	mut vfs := make_test_vfs('/val')
	vfs.set_overlay('/val/src/a.js', 'export const a = 1;', 1)
	js_cfg := parse_tsconfig_from_text('/val/jsconfig.json', '{}', vfs, '/val', none,
		none)
	assert js_cfg.errors.len == 0
	assert js_cfg.compiler_options.get_allow_js()
	assert (js_cfg.compiler_options.max_node_module_js_depth or { 0 }) == 2
	assert js_cfg.compiler_options.skip_lib_check.is_true()
	assert js_cfg.compiler_options.no_emit.is_true()
	assert js_cfg.type_acquisition.enable.is_true()

	// Invalid option combinations
	bad1 := parse_tsconfig_from_text('/val/bad1.json', '{
		"compilerOptions": {
			"strict": false,
			"exactOptionalPropertyTypes": true,
			"isolatedDeclarations": true,
			"allowJs": true,
			"allowImportingTsExtensions": true,
			"paths": {
				"a/*/*": ["./src/*"],
				"b/*": [],
				"c/*": ["src/*"]
			}
		},
		"include": ["src/**", "a/**/.."],
		"files": []
	}', vfs, '/val', none, none)
	assert bad1.errors.any(it.code == 5052)
	assert bad1.errors.any(it.code == 5053)
	assert bad1.errors.any(it.code == 5069)
	assert bad1.errors.any(it.code == 5096)
	assert bad1.errors.any(it.code == 5061)
	assert bad1.errors.any(it.code == 5066)
	assert bad1.errors.any(it.code == 5090)
	assert bad1.errors.any(it.code == 5010)
	assert bad1.errors.any(it.code == 5065)
	assert bad1.errors.any(it.code == 18002)

	// extends via package.json "tsconfig" field
	vfs.set_overlay('/val/node_modules/cfg-pkg/package.json', '{"name":"cfg-pkg","tsconfig":"./base.tsconfig.json"}',
		1)
	vfs.set_overlay('/val/node_modules/cfg-pkg/base.tsconfig.json', '{"compilerOptions":{"noUncheckedIndexedAccess":true}}',
		1)
	ext_cfg := parse_tsconfig_from_text('/val/tsconfig.json', '{"extends":"cfg-pkg","files":["src/a.js"]}',
		vfs, '/val', none, none)
	assert ext_cfg.compiler_options.no_unchecked_indexed_access.is_true()
}

fn test_resolver_custom_conditions_types_versions_suffixes_and_typeref() {
	mut vfs := make_test_vfs('/adv')
	vfs.set_overlay('/adv/src/app.ts', '', 1)
	vfs.set_overlay('/adv/src/btn.ios.ts', 'export const ios = true;', 1)
	vfs.set_overlay('/adv/node_modules/cond-pkg/package.json', '{
		"name": "cond-pkg",
		"exports": {
			".": {
				"my-custom": "./src/custom.ts",
				"default": "./dist/index.js"
			}
		}
	}', 1)
	vfs.set_overlay('/adv/node_modules/cond-pkg/src/custom.ts', 'export const c = 1;', 1)
	vfs.set_overlay('/adv/node_modules/tv-pkg/package.json', '{
		"name": "tv-pkg",
		"typesVersions": {
			">=5.0": {
				"*": ["ts5/*"]
			}
		}
	}', 1)
	vfs.set_overlay('/adv/node_modules/tv-pkg/ts5/sub.d.ts', 'export declare const sub: number;',
		1)
	vfs.set_overlay('/adv/node_modules/@types/node/index.d.ts', 'declare module "fs" {}',
		1)
	vfs.set_overlay('/adv/node_modules/@types/skip-me/package.json', '{"name":"@types/skip-me","typings":null}',
		1)

	opts := CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
		custom_conditions: ['my-custom']
		module_suffixes:   ['.ios', '']
		trace_resolution:  .ts_true
		types:             ['*']
	}
	mut resolver := new_module_resolver(vfs, '/adv', opts)

	rc, tr := resolver.resolve_module_name('cond-pkg', '/adv/src/app.ts', .esnext, none)
	assert rc.resolved_file_name == '/adv/node_modules/cond-pkg/src/custom.ts'
	assert tr.len > 0

	rs, _ := resolver.resolve_module_name('./btn', '/adv/src/app.ts', .esnext, none)
	assert rs.resolved_file_name == '/adv/src/btn.ios.ts'

	rtv, _ := resolver.resolve_module_name('tv-pkg/sub', '/adv/src/app.ts', .esnext, none)
	assert rtv.resolved_file_name == '/adv/node_modules/tv-pkg/ts5/sub.d.ts'

	trd, _ := resolver.resolve_type_reference_directive('node', '/adv/src/app.ts', .none_,
		none)
	assert trd.is_resolved()
	assert trd.resolved_file_name == '/adv/node_modules/@types/node/index.d.ts'

	auto_types := get_automatic_type_directive_names(&opts, vfs, '/adv')
	assert 'node' in auto_types
	assert 'skip-me' !in auto_types
}

fn test_es2026_libs_and_config_span_diagnostics() {
	assert get_default_lib_file_name(&CompilerOptions{
		target: .es2026
	}) == 'lib.es2026.full.d.ts'
	assert (get_lib_file_name('es2026') or { '' }) == 'lib.es2026.d.ts'
	assert (get_lib_file_name('es2026.array') or { '' }) == 'lib.es2026.array.d.ts'
	assert (get_lib_file_name('es2026.collection') or { '' }) == 'lib.es2026.collection.d.ts'
	assert (get_lib_file_name('es2026.error') or { '' }) == 'lib.es2026.error.d.ts'
	assert (get_lib_file_name('es2026.iterator') or { '' }) == 'lib.es2026.iterator.d.ts'
	assert (get_lib_file_name('es2026.json') or { '' }) == 'lib.es2026.json.d.ts'
	assert (get_lib_file_name('es2026.math') or { '' }) == 'lib.es2026.math.d.ts'
	assert (get_lib_file_name('es2026.typedarrays') or { '' }) == 'lib.es2026.typedarrays.d.ts'
	assert (get_lib_file_name('esnext.array') or { '' }) == 'lib.es2026.array.d.ts'
	assert (get_lib_file_name('esnext.collection') or { '' }) == 'lib.es2026.collection.d.ts'
	assert (get_lib_file_name('esnext.error') or { '' }) == 'lib.es2026.error.d.ts'
	assert (get_lib_file_name('esnext.typedarrays') or { '' }) == 'lib.es2026.typedarrays.d.ts'
	assert (get_lib_file_name('esnext.iterator') or { '' }) == 'lib.esnext.iterator.d.ts'
	assert (get_lib_file_name('esnext.modulesource') or { '' }) == 'lib.esnext.modulesource.d.ts'
	assert (get_lib_file_name('esnext.promise') or { '' }) == 'lib.esnext.promise.d.ts'

	mut vfs := make_test_vfs('/cfgspan')
	vfs.set_overlay('/cfgspan/a.ts', 'export const a = 1;', 1)
	txt := '{"compilerOptions":{"moduleResolution":123,"lib":[456]},"include":["missing/**","a/**/../b",789]}'
	parsed := parse_tsconfig_from_text('/cfgspan/tsconfig.json', txt, vfs, '/cfgspan',
		none, none)

	mut saw_mr_enum := false
	mut saw_lib_enum := false
	mut saw_5010 := false
	mut saw_5065 := false
	mut saw_inc_str := false
	for d in parsed.errors {
		if d.code == 5024 && d.message.contains("'moduleResolution'") {
			assert d.message.contains('value of type enum')
			assert d.start == txt.index('123') or { -1 }
			saw_mr_enum = true
		}
		if d.code == 5024 && d.message.contains("'lib'") {
			assert d.message.contains('value of type enum')
			assert d.start == txt.index('456') or { -1 }
			saw_lib_enum = true
		}
		if d.code == 5010 {
			assert d.start == txt.index('"missing/**"') or { -1 }
			assert d.length == '"missing/**"'.len
			saw_5010 = true
		}
		if d.code == 5065 {
			assert d.start == txt.index('"a/**/../b"') or { -1 }
			assert d.length == '"a/**/../b"'.len
			saw_5065 = true
		}
		if d.code == 5024 && d.message.contains("'include'") {
			assert d.message.contains('value of type string')
			assert d.start == txt.index('789') or { -1 }
			saw_inc_str = true
		}
	}
	assert saw_mr_enum
	assert saw_lib_enum
	assert saw_5010
	assert saw_5065
	assert saw_inc_str
}

fn test_exports_types_condition_and_malformed_package_json() {
	mut vfs := make_test_vfs('/pkgtest')
	vfs.set_overlay('/pkgtest/package.json', '{"type":"module"}', 1)
	vfs.set_overlay('/pkgtest/src/index.ts', 'import { greet } from "pkg";', 1)
	vfs.set_overlay('/pkgtest/node_modules/pkg/package.json', '{"name":"pkg","version":"1.0.0","exports":{".":{"types":"./dist/index.d.ts","default":"./dist/index.js"}}}',
		1)
	vfs.set_overlay('/pkgtest/node_modules/pkg/dist/index.d.ts', 'export declare function greet(name: string): string;',
		1)
	// Invalid exports target "." (does not start with "./") must reject resolution
	vfs.set_overlay('/pkgtest/node_modules/badexp/package.json', '{"name":"p","exports":".","types":""}',
		1)
	vfs.set_overlay('/pkgtest/node_modules/badexp/index.d.ts', 'export declare const x: string;',
		1)
	// Malformed JSON package.json falls back to index.d.ts per TS7
	vfs.set_overlay('/pkgtest/node_modules/badjson/package.json', '{"name<": "", "exports": ".", "bad',
		1)
	vfs.set_overlay('/pkgtest/node_modules/badjson/index.d.ts', 'export declare const x: string;',
		1)

	opts := CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
	}
	mut resolver := new_module_resolver(vfs, '/pkgtest', opts)
	assert resolver.get_default_resolution_mode_for_file('/pkgtest/src/index.ts') == .esnext
	assert resolver.get_default_resolution_mode_for_file('/pkgtest/node_modules/badjson/index.d.ts') == .commonjs

	r_ok, _ := resolver.resolve_module_name('pkg', '/pkgtest/src/index.ts', .esnext, none)
	assert r_ok.is_resolved()
	assert r_ok.resolved_file_name == '/pkgtest/node_modules/pkg/dist/index.d.ts'

	r_bad_exp, _ := resolver.resolve_module_name('badexp', '/pkgtest/src/index.ts', .esnext,
		none)
	assert !r_bad_exp.is_resolved()

	r_bad_json, _ := resolver.resolve_module_name('badjson', '/pkgtest/src/index.ts',
		.esnext, none)
	assert r_bad_json.is_resolved()
	assert r_bad_json.resolved_file_name == '/pkgtest/node_modules/badjson/index.d.ts'

	resolver.clear_caches()
	r_ok2, _ := resolver.resolve_module_name('pkg', '/pkgtest/src/index.ts', .esnext, none)
	assert r_ok2.resolved_file_name == '/pkgtest/node_modules/pkg/dist/index.d.ts'
}

fn test_subpath_types_directive_uses_config_dir_across_cwds() {
	mut vfs := make_test_vfs('/outer')
	vfs.set_overlay('/outer/repo/packages/server/tsconfig.json', '{"compilerOptions":{"module":"preserve","moduleResolution":"bundler","types":["vitest/globals","@rspack/core/module"]}}',
		1)
	vfs.set_overlay('/outer/repo/node_modules/vitest/package.json', '{"name":"vitest","exports":{"./globals":{"import":{"types":"./globals.d.ts"}}}}',
		1)
	vfs.set_overlay('/outer/repo/node_modules/vitest/globals.d.ts', 'declare global { const vi: unknown; }',
		1)
	vfs.set_overlay('/outer/repo/node_modules/@rspack/core/package.json', '{"name":"@rspack/core","exports":{"./module":"./module.d.ts"}}',
		1)
	vfs.set_overlay('/outer/repo/node_modules/@rspack/core/module.d.ts', 'declare module "*.css" {}',
		1)

	opts := CompilerOptions{
		module:            .preserve
		module_resolution: .bundler
		types:             ['vitest/globals', '@rspack/core/module']
		config_file_path:  '/outer/repo/packages/server/tsconfig.json'
	}
	// Simulate invoking kestrel from /outer instead of /outer/repo/packages/server
	mut resolver := new_module_resolver(vfs, '/outer', opts)
	dummy_inferred := '/outer/__inferred type names__.ts'

	r_vit, _ := resolver.resolve_type_reference_directive('vitest/globals', dummy_inferred,
		.commonjs, none)
	assert r_vit.is_resolved()
	assert r_vit.resolved_file_name == '/outer/repo/node_modules/vitest/globals.d.ts'

	r_rsp, _ := resolver.resolve_type_reference_directive('@rspack/core/module', dummy_inferred,
		.commonjs, none)
	assert r_rsp.is_resolved()
	assert r_rsp.resolved_file_name == '/outer/repo/node_modules/@rspack/core/module.d.ts'
}

fn test_ts6046_lib_valid_keys_matches_lib_map() {
	keys_str := format_enum_valid_keys('lib')
	assert keys_str.starts_with("'es5', 'es6', 'es2015', 'es7'")
	assert keys_str.contains("'es2026', 'esnext'")
	assert keys_str.contains("'esnext.modulesource'")
	assert keys_str.ends_with("'decorators', 'decorators.legacy'")
	parsed := parse_command_line(['--lib', 'bogus_lib'], make_test_vfs('/'), '/')
	assert parsed.errors.any(it.code == 6046 && it.message.contains('--lib')
		&& it.message.contains(keys_str))
}

fn test_bundler_ignores_package_json_module_field_prefers_root_index_dts() {
	mut vfs := make_test_vfs('/popper')
	vfs.set_overlay('/popper/src/app.ts', 'import { createPopper } from "@popperjs/core";',
		1)
	vfs.set_overlay('/popper/node_modules/@popperjs/core/package.json', '{"name":"@popperjs/core","main":"dist/cjs/popper.js","module":"lib/index.js"}',
		1)
	vfs.set_overlay('/popper/node_modules/@popperjs/core/index.d.ts', 'export * from "./lib";',
		1)
	vfs.set_overlay('/popper/node_modules/@popperjs/core/lib/index.d.ts', 'export declare function createPopper(): void;',
		1)

	mut resolver := new_module_resolver(vfs, '/popper', CompilerOptions{
		module:            .preserve
		module_resolution: .bundler
	})
	res, _ := resolver.resolve_module_name('@popperjs/core', '/popper/src/app.ts', .esnext,
		none)
	assert res.is_resolved()
	assert res.resolved_file_name == '/popper/node_modules/@popperjs/core/index.d.ts'
}

fn test_paths_validation_exact_spans_and_merge_nulls_fast_path() {
	mut vfs := make_test_vfs('/paths')
	vfs.set_overlay('/paths/a.ts', 'export const a = 1;', 1)
	txt := '{"compilerOptions":{"paths":{"*":["*","generated/*"],"components/*":["shared/components/*"]}},"files":["a.ts"]}'
	parsed := parse_tsconfig_from_text('/paths/tsconfig.json', txt, vfs, '/paths', none,
		none)
	mut s5090 := []int{}
	for d in parsed.errors {
		if d.code == 5090 {
			s5090 << d.start
		}
	}
	assert s5090.len == 3
	assert s5090[0] == (txt.index('["*"') or { -2 }) + 1
	assert s5090[1] == txt.index('"generated/*"') or { -1 }
	assert s5090[2] == txt.index('"shared/components/*"') or { -1 }

	// merge_compiler_options fast path (no nulls) and explicit null reset
	mut dst := CompilerOptions{
		strict:  .ts_true
		no_emit: .ts_true
	}
	merge_compiler_options(mut dst, &CompilerOptions{
		source_map: .ts_true
	}, JsonValue{})
	assert dst.strict.is_true()
	assert dst.source_map.is_true()

	null_json := parse_strict_json('{"strict": null}', 't.json')
	merge_compiler_options(mut dst, &CompilerOptions{}, null_json.root)
	assert dst.strict == .unknown
	assert dst.no_emit.is_true()
}

fn test_jsonc_ts1328_malformed_properties_and_values() {
	r1 := parse_jsonc('{"" }', JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		allow_duplicate_keys:  true
		file_name:             'tsconfig.json'
	})
	assert r1.diagnostics.len == 2
	assert r1.diagnostics[0].code == 1328 && r1.diagnostics[0].start == 3
	assert r1.diagnostics[1].code == 1005 && r1.diagnostics[1].start == 4

	r2 := parse_jsonc('{"a"\n}', JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		allow_duplicate_keys:  true
		file_name:             'tsconfig.json'
	})
	assert r2.diagnostics.len == 2
	assert r2.diagnostics[0].code == 1328 && r2.diagnostics[0].start == 4
	assert r2.diagnostics[1].code == 1005 && r2.diagnostics[1].start == 5

	r3 := parse_jsonc('{"": }', JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		allow_duplicate_keys:  true
		file_name:             'tsconfig.json'
	})
	assert r3.diagnostics.len == 2
	assert r3.diagnostics[0].code == 1328 && r3.diagnostics[0].start == 4
	assert r3.diagnostics[1].code == 1109 && r3.diagnostics[1].start == 5

	r4 := parse_jsonc('{"a": foo}', JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		allow_duplicate_keys:  true
		file_name:             'tsconfig.json'
	})
	assert r4.diagnostics.any(it.code == 1328)
	assert !r4.diagnostics.any(it.code == 1012)
}

fn test_get_resolution_diagnostic_code() {
	arb := ResolvedModule{
		resolved_file_name: '/p/styles.d.css.ts'
		extension:          '.d.css.ts'
	}
	assert (get_resolution_diagnostic_code(&CompilerOptions{}, &arb, false) or { u32(0) }) == 6263
	assert get_resolution_diagnostic_code(&CompilerOptions{
		allow_arbitrary_extensions: .ts_true
	}, &arb, false) == none
	assert get_resolution_diagnostic_code(&CompilerOptions{}, &arb, true) == none

	extra := ResolvedModule{
		resolved_file_name:       '/p/App.vue'
		extension:                '.vue'
		resolved_using_extra_ext: true
	}
	assert get_resolution_diagnostic_code(&CompilerOptions{}, &extra, false) == none

	tsx_mod := ResolvedModule{
		resolved_file_name: '/p/a.tsx'
		extension:          '.tsx'
	}
	assert (get_resolution_diagnostic_code(&CompilerOptions{}, &tsx_mod, false) or { u32(0) }) == 6142
	assert get_resolution_diagnostic_code(&CompilerOptions{
		jsx: .react_jsx
	}, &tsx_mod, false) == none

	json_mod := ResolvedModule{
		resolved_file_name: '/p/data.json'
		extension:          '.json'
	}
	assert (get_resolution_diagnostic_code(&CompilerOptions{
		module_resolution: .node16
	}, &json_mod, false) or { u32(0) }) == 7042
	assert get_resolution_diagnostic_code(&CompilerOptions{
		module_resolution: .bundler
	}, &json_mod, false) == none

	js_mod := ResolvedModule{
		resolved_file_name: '/p/a.js'
		extension:          '.js'
	}
	assert (get_resolution_diagnostic_code(&CompilerOptions{
		strict: .ts_true
	}, &js_mod, false) or { u32(0) }) == 7016
	assert get_resolution_diagnostic_code(&CompilerOptions{
		strict:   .ts_true
		allow_js: .ts_true
	}, &js_mod, false) == none
}

fn test_custom_conditions_specifier_fallback_vs_custom() {
	mut vfs := make_test_vfs('/proj')
	vfs.set_overlay('/proj/index.ts', '', 1)
	vfs.set_overlay('/proj/node_modules/fixture/package.json', '{"name":"fixture","exports":{"./special":{"custom":"./deep/nested/thing.d.ts","default":"./unused.d.ts"},"./fallback":"./deep/nested/thing.d.ts"}}',
		1)
	vfs.set_overlay('/proj/node_modules/fixture/deep/nested/thing.d.ts', 'export interface Thing {}',
		1)

	importing := SourceFileSpecifierInfo{
		file_name: '/proj/index.ts'
	}

	opts_none := CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
	}
	mut host_none := new_specifier_host(vfs, '/proj', opts_none)
	spec_none := get_module_specifier(&opts_none, mut host_none, importing, '/proj/index.ts',
		'', '/proj/node_modules/fixture/deep/nested/thing.d.ts', ModuleSpecifierOptions{})
	assert spec_none == 'fixture/fallback'

	opts_custom := CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		custom_conditions: ['custom']
	}
	mut host_custom := new_specifier_host(vfs, '/proj', opts_custom)
	spec_custom := get_module_specifier(&opts_custom, mut host_custom, importing, '/proj/index.ts',
		'', '/proj/node_modules/fixture/deep/nested/thing.d.ts', ModuleSpecifierOptions{})
	assert spec_custom == 'fixture/special'
}

fn test_glob_nfa_mask_and_trace_resolution_codes() {
	mut vfs := make_test_vfs('/g')
	vfs.set_overlay('/g/src/a.ts', 'export const a = 1;', 1)
	vfs.set_overlay('/g/src/nested/b.tsx', 'export const b = 2;', 1)
	vfs.set_overlay('/g/src/nested/skip.min.js', 'console.log(1)', 1)
	vfs.set_overlay('/g/src/.hidden/h.ts', 'export const h = 1;', 1)
	vfs.set_overlay('/g/src/dist/out.ts', 'export const d = 1;', 1)
	vfs.set_overlay('/g/node_modules/pkg/index.ts', 'export const p = 1;', 1)

	files := read_directory(vfs, '/g', '/g', ['.ts', '.tsx', '.js'], ['**/dist/**'],
		['src'], unlimited_depth)
	assert files == ['/g/src/a.ts', '/g/src/nested/b.tsx']

	mut tfs := make_test_vfs('/root')
	tfs.set_overlay('/root/folder1/file1.ts', 'import "folder2/file1"; import "missing";',
		1)
	tfs.set_overlay('/root/folder2/file1.ts', 'export const x = 1;', 1)
	mut paths := OrderedPaths{}
	paths.set('*', ['*', 'generated/*'])
	opts := CompilerOptions{
		paths:            paths
		paths_base_path:  '/root'
		trace_resolution: .ts_true
	}
	mut resolver := new_module_resolver(tfs, '/root', opts)
	r_ok, tr_ok := resolver.resolve_module_name('folder2/file1', '/root/folder1/file1.ts',
		.commonjs, none)
	assert r_ok.is_resolved()
	assert tr_ok.any(it.code == 6086 && it.format().contains('Resolving module'))
	assert tr_ok.any(it.code == 6088 && it.format().contains("using 'Bundler'"))
	assert tr_ok.any(it.code == 6402 && it.format().contains('Resolving in CJS mode'))
	assert tr_ok.any(it.code == 6091 && it.format().contains("'paths' option is specified"))
	assert tr_ok.any(it.code == 6092 && it.format().contains("matched pattern '*'"))
	assert tr_ok.any(it.code == 6093 && it.format().contains("Trying substitution '*'"))
	assert tr_ok.any(it.code == 6095 && it.format().contains('Loading module as file / folder'))
	assert tr_ok.any(it.code == 6097 && it.format().contains('exists - use it'))
	assert tr_ok.any(it.code == 6089 && it.format().contains('was successfully resolved'))

	r_miss, tr_miss := resolver.resolve_module_name('missing', '/root/folder1/file1.ts',
		.commonjs, none)
	assert !r_miss.is_resolved()
	assert tr_miss.any(it.code == 6096 && it.format().contains('does not exist'))
	assert tr_miss.any(it.code == 6098 && it.format().contains("from 'node_modules' folder"))
	assert tr_miss.any(it.code == 6148 && it.format().contains('skipping all lookups'))
	assert tr_miss.any(it.code == 6090 && it.format().contains('was not resolved'))
}

fn test_resolver_dir_listing_cache_and_invalidation() {
	mut ov := fs.new_overlay_fs(fs.new_os_fs_with_case(true), '/dircache')
	ov.set_overlay('/dircache/src/main.ts', 'import "./util";', 1)
	ov.set_overlay('/dircache/src/util.ts', 'export const u = 1;', 1)

	mut resolver := new_module_resolver(ov, '/dircache', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})

	// Initial resolution populates dir_listing_shards for /dircache/src and /dircache
	r1, _ := resolver.resolve_module_name('./util', '/dircache/src/main.ts', .esnext,
		none)
	assert r1.is_resolved()
	assert r1.resolved_file_name == '/dircache/src/util.ts'

	// Missing subpath hits grandparent negative cache cleanly
	r_miss, _ := resolver.resolve_module_name('./missing_dir/file', '/dircache/src/main.ts',
		.esnext, none)
	assert !r_miss.is_resolved()

	// After adding new file + clear_caches(), newly created file resolves
	ov.set_overlay('/dircache/src/missing_dir/file.ts', 'export const f = 2;', 1)
	resolver.clear_caches()
	r2, _ := resolver.resolve_module_name('./missing_dir/file', '/dircache/src/main.ts',
		.esnext, none)
	assert r2.is_resolved()
	assert r2.resolved_file_name == '/dircache/src/missing_dir/file.ts'
}

fn test_parse_package_json_selective_parity() {
	valid_json := '{
		"name": "sample-pkg",
		"version": "1.2.3",
		"type": "module",
		"scripts": {"build": "tsc", "test": "vitest", "arr": [1, 2, -3.5e+2, true, false, null]},
		"dependencies": {"a": "^1.0.0", "b": "~2.0.0"},
		"devDependencies": {"vitest": "^3.0.0"},
		"main": "./dist/index.js",
		"types": "./dist/index.d.ts",
		"exports": {".": {"types": "./dist/index.d.ts", "default": "./dist/index.js"}},
		"imports": {"#internal/*": "./src/internal/*.js"},
		"typesVersions": {">=5.0": {"*": ["./ts5/*"]}},
		"peerDependencies": {"react": ">=18"},
		"sideEffects": false
	}'
	full_fields, full_ok := parse_package_json(valid_json)
	slim_fields, slim_ok := parse_package_json_selective(valid_json)
	assert full_ok
	assert slim_ok
	assert slim_fields.name.value == full_fields.name.value
	assert slim_fields.version.value == full_fields.version.value
	assert slim_fields.pkg_type.value == full_fields.pkg_type.value
	assert slim_fields.main.value == full_fields.main.value
	assert slim_fields.types.value == full_fields.types.value
	assert slim_fields.exports.kind == full_fields.exports.kind
	assert slim_fields.imports.kind == full_fields.imports.kind
	assert slim_fields.types_versions.kind == full_fields.types_versions.kind
	assert slim_fields.side_effects.kind == .bool_kind
	assert slim_fields.peer_dependencies.valid
	assert slim_fields.peer_dependencies.value['react'] == '>=18'

	bad_cases := [
		'{"name": "x",}',
		'{"name": "x", "scripts": {"a": 01}}',
		'{"name": "x" // comment\n}',
		'{"name": \'single\'}',
		'{"name": "x", "arr": [1, ]}',
		'{"name": "x"} trailing',
		'[]',
		'',
	]
	for bad in bad_cases {
		_, ok_s := parse_package_json_selective(bad)
		assert !ok_s, 'expected selective parse failure for: ${bad}'
	}
}

fn test_package_json_cache_by_dir_and_nm_chain_invalidation() {
	mut cache := new_package_json_cache('/ws', true)
	entry := &InfoCacheEntry{
		package_directory: '/ws/pkg'
		directory_exists:  true
	}
	cache.set_by_dir('/ws/pkg', entry)
	got := cache.get_by_dir('/ws/pkg') or { panic('missing dir cache entry') }
	assert got.package_directory == '/ws/pkg'
	cache.clear()
	if _ := cache.get_by_dir('/ws/pkg') {
		assert false, 'expected cache.clear() to clear dir_entries'
	}

	mut ov := fs.new_overlay_fs(fs.new_os_fs_with_case(true), '/nmcache')
	ov.set_overlay('/nmcache/app/src/index.ts', 'import "dep";', 1)
	mut resolver := new_module_resolver(ov, '/nmcache/app', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})
	r1, _ := resolver.resolve_module_name('dep', '/nmcache/app/src/index.ts', .esnext,
		none)
	assert !r1.is_resolved()

	ov.set_overlay('/nmcache/node_modules/dep/index.d.ts', 'export const x: number;',
		1)
	resolver.clear_caches()
	r2, _ := resolver.resolve_module_name('dep', '/nmcache/app/src/index.ts', .esnext,
		none)
	assert r2.is_resolved()
	assert r2.resolved_file_name == '/nmcache/node_modules/dep/index.d.ts'
}

fn test_nonrel_cache_across_subdirs_and_invalidation() {
	mut ov := fs.new_overlay_fs(fs.new_os_fs_with_case(true), '/nonrel')
	ov.set_overlay('/nonrel/app/package.json', '{"name": "app"}', 1)
	ov.set_overlay('/nonrel/app/src/a/one.ts', 'import "lib";', 1)
	ov.set_overlay('/nonrel/app/src/b/two.ts', 'import "lib";', 1)
	ov.set_overlay('/nonrel/app/node_modules/lib/index.d.ts', 'export const v = 1;',
		1)

	mut resolver := new_module_resolver(ov, '/nonrel/app', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})

	ra, _ := resolver.resolve_module_name('lib', '/nonrel/app/src/a/one.ts', .esnext,
		none)
	assert ra.is_resolved()
	assert ra.resolved_file_name == '/nonrel/app/node_modules/lib/index.d.ts'

	// Sibling directory hits nonrel cache cleanly
	rb, _ := resolver.resolve_module_name('lib', '/nonrel/app/src/b/two.ts', .esnext,
		none)
	assert rb.is_resolved()
	assert rb.resolved_file_name == '/nonrel/app/node_modules/lib/index.d.ts'

	// Nested directory with its own node_modules overrides root chain cleanly
	ov.set_overlay('/nonrel/app/src/b/node_modules/lib/index.d.ts', 'export const v = 2;',
		1)
	resolver.clear_caches()
	rb2, _ := resolver.resolve_module_name('lib', '/nonrel/app/src/b/two.ts', .esnext,
		none)
	assert rb2.is_resolved()
	assert rb2.resolved_file_name == '/nonrel/app/src/b/node_modules/lib/index.d.ts'

	ra2, _ := resolver.resolve_module_name('lib', '/nonrel/app/src/a/one.ts', .esnext,
		none)
	assert ra2.is_resolved()
	assert ra2.resolved_file_name == '/nonrel/app/node_modules/lib/index.d.ts'
}

fn test_jsonc_simd_long_strings_comments_boundary_escapes() {
	// Test plain strings, escapes, and control characters across 16B / 32B / 64B boundaries
	lengths := [15, 16, 17, 31, 32, 33, 64, 70]
	for len in lengths {
		plain := 'x'.repeat(len)
		doc := '{"val": "${plain}"}'
		res := parse_strict_json(doc, 'long.json')
		assert !res.has_errors()
		assert (res.root.get('val') or { JsonValue{} }).as_string() == plain

		// Escape right at the end of a long prefix spanning 16B/32B boundary
		prefix := 'a'.repeat(len)
		esc_doc := '{"val": "${prefix}\\"end\\n"}'
		esc_res := parse_strict_json(esc_doc, 'esc.json')
		assert !esc_res.has_errors()
		assert (esc_res.root.get('val') or { JsonValue{} }).as_string() == '${prefix}"end\n'
	}

	// Long // line comments including UTF-8 0xE2 bytes (em-dash / arrow) and long /* ... */ comments with inner '*'
	comment_doc := '// ' + 'long-comment-'.repeat(4) + '—→ 0xe2 bytes should not terminate early\n' +
		'/* ' + 'block*star*'.repeat(5) + ' **/\n' + '{ "ok": true }\n'
	cres := parse_jsonc(comment_doc, JsonParseOptions{
		allow_comments: true
		file_name:      'comments.jsonc'
	})
	assert !cres.has_errors()
	assert (cres.root.get('ok') or { JsonValue{} }).as_bool()
}

fn test_jsonc_simd_strict_control_chars_and_utf8_boundaries() {
	// Control chars (< 0x20) at boundary offsets in 48B strict JSON strings must be rejected
	offsets := [0, 15, 16, 17, 31, 32, 33, 47]
	for off in offsets {
		mut chars := []u8{len: 48, init: `a`}
		chars[off] = 0x09 // raw tab (< 0x20)
		s := chars.bytestr()
		doc := '{"k": "${s}"}'
		res := parse_strict_json(doc, 'ctrl.json')
		assert res.has_errors(), 'expected control char error at offset ${off}'
		assert res.diagnostics[0].code == 1012
		assert res.diagnostics[0].start == i32(7 + off)

		_, ok_sel := parse_package_json_selective('{"name": "${s}"}')
		assert !ok_sel, 'expected selective package.json failure on value ctrl at offset ${off}'

		_, ok_key := parse_package_json_selective('{"${s}": "1"}')
		assert !ok_key, 'expected selective package.json failure on key ctrl at offset ${off}'
	}

	// Valid UTF-8 >= 0x80 and space 0x20 spanning 16B/32B must NOT trigger false < 0x20 errors
	utf8_val := ' '.repeat(16) + '€—🚀'.repeat(4) + ' '.repeat(16)
	ok_res := parse_strict_json('{"msg": "${utf8_val}"}', 'utf8.json')
	assert !ok_res.has_errors()
	assert (ok_res.root.get('msg') or { JsonValue{} }).as_string() == utf8_val

	fields_sel, ok_sel := parse_package_json_selective('{"name": "${utf8_val}"}')
	assert ok_sel
	assert fields_sel.name.value == utf8_val
}

fn test_specifiers_long_package_exports_imports_paths_wildcards() {
	mut vfs := make_test_vfs('/longspec')
	vfs.set_overlay('/longspec/package.json', '{
		"name": "long-workspace-app",
		"imports": {
			"#internal/very/long/namespace/*": "./src/very/long/internal/modules/*.ts"
		}
	}', 1)
	vfs.set_overlay('/longspec/src/entry.ts', '', 1)
	vfs.set_overlay('/longspec/src/very/long/internal/modules/feature_helper.ts', '',
		1)
	vfs.set_overlay('/longspec/packages/very-long-workspace-package/src/widget_core.ts',
		'', 1)
	vfs.set_overlay('/longspec/node_modules/@acme/very-long-package-name/package.json',
		'{
		"name": "@acme/very-long-package-name",
		"exports": {
			"./very/long/subpath/category/*": {
				"types": "./dist/very/long/subpath/generated/*.d.ts",
				"import": "./dist/very/long/subpath/generated/*.mjs"
			}
		}
	}', 1)
	vfs.set_overlay('/longspec/node_modules/@acme/very-long-package-name/dist/very/long/subpath/generated/alpha_beta.d.ts',
		'export declare const ab: number;', 1)

	mut paths := OrderedPaths{}
	paths.set('@acme/very-long-workspace-alias/*', ['./packages/very-long-workspace-package/src/*'])
	opts := CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		paths:             paths
		paths_base_path:   '/longspec'
	}

	mut resolver := new_module_resolver(vfs, '/longspec', opts)
	r_exp, _ := resolver.resolve_module_name('@acme/very-long-package-name/very/long/subpath/category/alpha_beta',
		'/longspec/src/entry.ts', .esnext, none)
	assert r_exp.resolved_file_name == '/longspec/node_modules/@acme/very-long-package-name/dist/very/long/subpath/generated/alpha_beta.d.ts'

	mut host := new_specifier_host(vfs, '/longspec', opts)
	importing := SourceFileSpecifierInfo{
		file_name: '/longspec/src/entry.ts'
	}
	s_exp := get_module_specifier(&opts, mut host, importing, '/longspec/src/entry.ts',
		'', '/longspec/node_modules/@acme/very-long-package-name/dist/very/long/subpath/generated/alpha_beta.d.ts',
		ModuleSpecifierOptions{})
	assert s_exp == '@acme/very-long-package-name/very/long/subpath/category/alpha_beta'

	specs, kind := get_module_specifiers_for_file(importing, '/longspec/packages/very-long-workspace-package/src/widget_core.ts',
		&opts, mut host, UserPreferences{
			import_module_specifier_preference: .non_relative
		}, ModuleSpecifierOptions{})
	assert kind == .paths
	assert specs == ['@acme/very-long-workspace-alias/widget_core']

	s_imp := get_module_specifier_with_preferences(&opts, mut host, importing, '/longspec/src/entry.ts',
		'', '/longspec/src/very/long/internal/modules/feature_helper.ts', UserPreferences{
			import_module_specifier_preference: .non_relative
		}, ModuleSpecifierOptions{})
	assert s_imp == '#internal/very/long/namespace/feature_helper'
}

fn test_resolver_dir_state_and_file_package_edge_cases() {
	mut ov := fs.new_overlay_fs(fs.new_os_fs_with_case(true), '/dirstate')
	ov.set_overlay('/dirstate/app/src/a/entry.ts', '', 1)
	ov.set_overlay('/dirstate/app/src/shared/index.ts', 'export const s = 1;', 1)
	ov.set_overlay('/dirstate/node_modules/filepkg.d.ts', 'export declare const fp: number;',
		1)
	ov.set_overlay('/dirstate/node_modules/pkg/package.json', '{
		"name": "pkg",
		"exports": {
			"./sub": "./dist/sub.d.ts",
			"./bad": "./dist/../escape.d.ts"
		}
	}', 1)
	ov.set_overlay('/dirstate/node_modules/pkg/dist/sub.d.ts', 'export declare const sub: string;',
		1)
	ov.set_overlay('/dirstate/node_modules/pkg/escape.d.ts', 'export declare const esc: string;',
		1)

	mut resolver := new_module_resolver(ov, '/dirstate/app', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})

	// 1. ../shared directory index resolution
	r_rel, _ := resolver.resolve_module_name('../shared', '/dirstate/app/src/a/entry.ts',
		.esnext, none)
	assert r_rel.resolved_file_name == '/dirstate/app/src/shared/index.ts'

	// 2. File-only package in parent node_modules (directory does not exist, .d.ts exists)
	r_fp, _ := resolver.resolve_module_name('filepkg', '/dirstate/app/src/a/entry.ts',
		.esnext, none)
	assert r_fp.resolved_file_name == '/dirstate/node_modules/filepkg.d.ts'

	// 3. Subpath export resolves cleanly via root pkg_dir exports first
	r_exp, _ := resolver.resolve_module_name('pkg/sub', '/dirstate/app/src/a/entry.ts',
		.esnext, none)
	assert r_exp.resolved_file_name == '/dirstate/node_modules/pkg/dist/sub.d.ts'

	// 4. Exports target with disallowed '..' segment is rejected
	r_bad, _ := resolver.resolve_module_name('pkg/bad', '/dirstate/app/src/a/entry.ts',
		.esnext, none)
	assert !r_bad.is_resolved()

	// 5. Missing package subpath fails cleanly without false hits
	r_miss, _ := resolver.resolve_module_name('missingpkg/sub/path', '/dirstate/app/src/a/entry.ts',
		.esnext, none)
	assert !r_miss.is_resolved()
}

fn test_vitest_chai_and_config_stem_priority_parity() {
	mut ov := fs.new_overlay_fs(fs.new_os_fs_with_case(true), '/vitchai')
	ov.set_overlay('/vitchai/node_modules/@types/chai/package.json', '{"name":"@types/chai","version":"4.3.0"}',
		1)
	ov.set_overlay('/vitchai/node_modules/@types/chai/index.d.ts', 'declare namespace Chai { export interface Assert { (expr: any): void; } } declare module "chai" { export const assert: Chai.Assert; }',
		1)
	ov.set_overlay('/vitchai/node_modules/chai/package.json', '{"name":"chai","version":"4.3.6","main":"./index"}',
		1)
	ov.set_overlay('/vitchai/node_modules/@vitest/expect/package.json', '{"name":"@vitest/expect","version":"3.0.6","exports":{".":{"types":"./index.d.ts","default":"./dist/index.js"}}}',
		1)
	ov.set_overlay('/vitchai/node_modules/@vitest/expect/index.d.ts', "import './dist/chai.cjs';\nexport * from './dist/index.js';",
		1)
	ov.set_overlay('/vitchai/node_modules/@vitest/expect/dist/chai.d.cts', 'declare namespace Chai { export interface Assert { (expr: any): asserts expr; } }',
		1)
	ov.set_overlay('/vitchai/node_modules/@vitest/expect/dist/index.d.ts', 'export interface ExpectStatic {}',
		1)
	ov.set_overlay('/vitchai/node_modules/vitest/package.json', '{"name":"vitest","version":"3.0.6","exports":{".":{"types":"./dist/index.d.ts"},"./globals":"./globals.d.ts"}}',
		1)
	ov.set_overlay('/vitchai/node_modules/vitest/globals.d.ts', 'declare global { const assert: typeof import("vitest")["assert"]; } export {};',
		1)
	ov.set_overlay('/vitchai/node_modules/vitest/dist/index.d.ts', "import '@vitest/expect';\nexport { assert } from 'chai';",
		1)
	ov.set_overlay('/vitchai/src/a.test.ts', '', 1)

	mut resolver := new_module_resolver(ov, '/vitchai', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})
	tr, _ := resolver.resolve_type_reference_directive('vitest/globals', '/vitchai/__inferred type names__.ts',
		.none_, none)
	assert tr.resolved_file_name == '/vitchai/node_modules/vitest/globals.d.ts'

	rv, _ := resolver.resolve_module_name('vitest', '/vitchai/node_modules/vitest/globals.d.ts',
		.esnext, none)
	assert rv.resolved_file_name == '/vitchai/node_modules/vitest/dist/index.d.ts'

	re, _ := resolver.resolve_module_name('@vitest/expect', '/vitchai/node_modules/vitest/dist/index.d.ts',
		.esnext, none)
	assert re.resolved_file_name == '/vitchai/node_modules/@vitest/expect/index.d.ts'

	r_cjs, _ := resolver.resolve_module_name('./dist/chai.cjs', '/vitchai/node_modules/@vitest/expect/index.d.ts',
		.esnext, none)
	assert r_cjs.resolved_file_name == '/vitchai/node_modules/@vitest/expect/dist/chai.d.cts'

	rc, _ := resolver.resolve_module_name('chai', '/vitchai/node_modules/vitest/dist/index.d.ts',
		.esnext, none)
	assert rc.resolved_file_name == '/vitchai/node_modules/@types/chai/index.d.ts'

	// Stem priority parity in tsconfig globbing (fast-path + collision path)
	ov.set_overlay('/vitchai/cfg/tsconfig.json', '{"compilerOptions":{"allowJs":true,"resolveJsonModule":true},"include":["src/**/*"]}',
		1)
	ov.set_overlay('/vitchai/cfg/src/only_ts.ts', 'export const a = 1;', 1)
	ov.set_overlay('/vitchai/cfg/src/dup.ts', 'export const b = 1;', 1)
	ov.set_overlay('/vitchai/cfg/src/dup.tsx', 'export const b2 = 1;', 1)
	ov.set_overlay('/vitchai/cfg/src/dup.d.ts', 'export declare const b3: number;',
		1)
	ov.set_overlay('/vitchai/cfg/src/dup.js', 'export const b4 = 1;', 1)
	ov.set_overlay('/vitchai/cfg/src/data.json', '{"k":1}', 1)
	parsed := parse_tsconfig('/vitchai/cfg/tsconfig.json', ov, '/vitchai/cfg', none,
		none)
	assert parsed.errors.len == 0
	assert parsed.file_names == ['/vitchai/cfg/src/dup.js', '/vitchai/cfg/src/dup.ts',
		'/vitchai/cfg/src/only_ts.ts']
}

fn test_resolver_clear_caches_and_stack_probe_parity() {
	mut ov := make_test_vfs('/modmem')
	// UTF-8 BOM package.json with wildcard exports, #imports, typesVersions, peerDependencies
	ov.set_overlay('/modmem/node_modules/peer-dep/package.json', '{"name":"peer-dep","version":"1.2.3"}',
		1)
	ov.set_overlay('/modmem/node_modules/peer-dep/index.d.ts', 'export const p: number;',
		1)
	ov.set_overlay('/modmem/node_modules/bom-pkg/package.json', '\xef\xbb\xbf{"name":"bom-pkg","version":"2.0.0","exports":{".":{"types":"./dist/index.d.ts","default":"./dist/index.js"},"./*":{"types":"./dist/*.d.ts","default":"./dist/*.js"}},"imports":{"#sub/*":"./src/sub/*.ts"},"peerDependencies":{"peer-dep":"^1.0.0"}}',
		1)
	ov.set_overlay('/modmem/node_modules/bom-pkg/dist/index.d.ts', 'export const ok: boolean;',
		1)
	ov.set_overlay('/modmem/node_modules/bom-pkg/dist/util.d.ts', 'export const u: string;',
		1)
	ov.set_overlay('/modmem/node_modules/bom-pkg/src/sub/helper.ts', 'export const h = 1;',
		1)
	ov.set_overlay('/modmem/src/nested/deep/app.ts', "import 'bom-pkg';\nimport 'bom-pkg/util';\nimport './rel';\nimport 'missing-pkg';",
		1)
	ov.set_overlay('/modmem/src/nested/deep/rel.tsx', 'export const R = () => null;', 1)

	mut resolver := new_module_resolver(ov, '/modmem', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
	})
	r_root, _ := resolver.resolve_module_name('bom-pkg', '/modmem/src/nested/deep/app.ts',
		.esnext, none)
	assert r_root.resolved_file_name == '/modmem/node_modules/bom-pkg/dist/index.d.ts'
	assert r_root.package_id.name == 'bom-pkg'
	assert r_root.package_id.version == '2.0.0'
	assert r_root.package_id.peer_dependencies == '+peer-dep@1.2.3'

	r_sub, _ := resolver.resolve_module_name('bom-pkg/util', '/modmem/src/nested/deep/app.ts',
		.esnext, none)
	assert r_sub.resolved_file_name == '/modmem/node_modules/bom-pkg/dist/util.d.ts'

	r_imp, _ := resolver.resolve_module_name('#sub/helper', '/modmem/node_modules/bom-pkg/src/entry.ts',
		.esnext, none)
	assert r_imp.resolved_file_name == '/modmem/node_modules/bom-pkg/src/sub/helper.ts'

	r_rel, _ := resolver.resolve_module_name('./rel', '/modmem/src/nested/deep/app.ts',
		.commonjs, none)
	assert r_rel.resolved_file_name == '/modmem/src/nested/deep/rel.tsx'

	r_miss, _ := resolver.resolve_module_name('missing-pkg', '/modmem/src/nested/deep/app.ts',
		.esnext, none)
	assert !r_miss.is_resolved()

	// clear_caches() must be idempotent, preserve returned PackageId values, and allow clean re-resolution.
	resolver.clear_caches()
	resolver.clear_caches()
	assert r_root.package_id.name == 'bom-pkg'
	assert r_root.package_id.version == '2.0.0'
	assert r_root.package_id.peer_dependencies == '+peer-dep@1.2.3'

	r_sub2, _ := resolver.resolve_module_name('bom-pkg/util', '/modmem/src/nested/deep/app.ts',
		.esnext, none)
	assert r_sub2.resolved_file_name == '/modmem/node_modules/bom-pkg/dist/util.d.ts'

	mut parsed_json := parse_jsonc('{"a":"hello","b":[1,"world",{"nested":"ok"}]}', JsonParseOptions{
		allow_comments: true
	})
	assert !parsed_json.has_errors()
	free_json_value(mut parsed_json.root)
	assert parsed_json.root.kind == .not_present
}

fn test_wave31_resolver_mru_dir_simd_and_trace_builder() {
	long_path := '/workspace/packages/server/src/adapters/fastify/fastifyTRPCPlugin.ts'
	assert res_has_u8(long_path, `/`)
	assert !res_has_u8(long_path, `\\`)
	assert res_index_u8(long_path, `:`) == -1
	assert res_index_u8(long_path, `.`) == long_path.len - 3
	assert format_conditions_trace(['import', 'types', 'node']) == "'import', 'types', 'node'"
	assert format_conditions_trace([]) == ''

	mut ov := make_test_vfs('/w31')
	ov.set_overlay('/w31/src/a/one.ts', 'export const a = 1;', 1)
	ov.set_overlay('/w31/src/b/two.tsx', 'export const b = 2;', 1)
	ov.set_overlay('/w31/src/c/dir/index.d.ts', 'export const c: number;', 1)
	ov.set_overlay('/w31/src/entry.ts', '', 1)

	mut resolver := new_module_resolver(ov, '/w31', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		trace_resolution:  .ts_true
	})
	r1, t1 := resolver.resolve_module_name('./a/one', '/w31/src/entry.ts', .commonjs,
		none)
	assert r1.resolved_file_name == '/w31/src/a/one.ts'
	assert t1.len > 0

	r2, _ := resolver.resolve_module_name('./b/two', '/w31/src/entry.ts', .commonjs, none)
	assert r2.resolved_file_name == '/w31/src/b/two.tsx'

	r3, _ := resolver.resolve_module_name('./c/dir', '/w31/src/entry.ts', .commonjs, none)
	assert r3.resolved_file_name == '/w31/src/c/dir/index.d.ts'

	resolver.clear_caches()
}

fn test_wave34_batched_ext_probe_and_lockfree_paths_cache() {
	mut ov := make_test_vfs('/w34')
	ov.set_overlay('/w34/src/entry.ts', '', 1)
	ov.set_overlay('/w34/src/only_dts.d.ts', 'export const d: number;', 1)
	ov.set_overlay('/w34/src/only_tsx.tsx', 'export const x = 1;', 1)
	ov.set_overlay('/w34/src/esm.mts', 'export const m = 1;', 1)
	ov.set_overlay('/w34/src/sub_dir/index.ts', 'export const idx = 1;', 1)
	ov.set_overlay('/w34/src/shared/mapped.ts', 'export const mapped = 1;', 1)

	mut paths := OrderedPaths{}
	paths.set('@shared/*', ['src/shared/*'])
	mut resolver := new_module_resolver(ov, '/w34', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		paths_base_path:   '/w34'
		paths:             paths
	})
	defer {
		resolver.clear_caches()
	}

	// Lock-free paths cache & relative batched directory listing extension probes
	r_path, _ := resolver.resolve_module_name('@shared/mapped', '/w34/src/entry.ts',
		.commonjs, none)
	assert r_path.resolved_file_name == '/w34/src/shared/mapped.ts'

	r_dts, _ := resolver.resolve_module_name('./only_dts', '/w34/src/entry.ts', .commonjs,
		none)
	assert r_dts.resolved_file_name == '/w34/src/only_dts.d.ts'

	r_tsx, _ := resolver.resolve_module_name('./only_tsx', '/w34/src/entry.ts', .commonjs,
		none)
	assert r_tsx.resolved_file_name == '/w34/src/only_tsx.tsx'

	r_mts, _ := resolver.resolve_module_name('./esm.mjs', '/w34/src/entry.ts', .esnext,
		none)
	assert r_mts.resolved_file_name == '/w34/src/esm.mts'

	r_dir, _ := resolver.resolve_module_name('./sub_dir', '/w34/src/entry.ts', .commonjs,
		none)
	assert r_dir.resolved_file_name == '/w34/src/sub_dir/index.ts'

	r_miss_dir, _ := resolver.resolve_module_name('./missing_dir/foo', '/w34/src/entry.ts',
		.commonjs, none)
	assert !r_miss_dir.is_resolved()

	// Fast repeat lookup warms paths_parsed_atomic & ModuleCacheShard
	r_path2, _ := resolver.resolve_module_name('@shared/mapped', '/w34/src/entry.ts',
		.commonjs, none)
	assert r_path2.resolved_file_name == '/w34/src/shared/mapped.ts'
}

fn test_wave36_resolver_realloc_cache_growth_and_clear() {
	mut ov := make_test_vfs('/w36')
	ov.set_overlay('/w36/package.json', '{"name":"w36-root","exports":{"./*":"./src/*.ts"}}',
		1)
	ov.set_overlay('/w36/node_modules/pkg_w36/package.json', '{"name":"pkg_w36","version":"1.0.0","exports":{".":"./dist/index.d.ts","./*":"./dist/*.d.ts"}}',
		1)
	ov.set_overlay('/w36/node_modules/pkg_w36/dist/index.d.ts', 'export const x: number;',
		1)
	ov.set_overlay('/w36/node_modules/pkg_w36/dist/sub.d.ts', 'export const y: number;',
		1)
	ov.set_overlay('/w36/src/app.ts', '', 1)
	mut resolver := new_module_resolver(ov, '/w36', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
	})

	// Force >32 entries across shards so res_entries_push exercises C.realloc growth
	for i in 0 .. 1200 {
		mod_name := 'pkg_w36/missing_${i}'
		r_miss, _ := resolver.resolve_module_name(mod_name, '/w36/src/app.ts', .esnext,
			none)
		assert !r_miss.is_resolved()
	}
	r_hit, _ := resolver.resolve_module_name('pkg_w36/sub', '/w36/src/app.ts', .esnext,
		none)
	assert r_hit.resolved_file_name == '/w36/node_modules/pkg_w36/dist/sub.d.ts'

	// clear_caches() must release all C.realloc buffers & cloned keys cleanly under -gc none
	resolver.clear_caches()
	r_after, _ := resolver.resolve_module_name('pkg_w36', '/w36/src/app.ts', .esnext,
		none)
	assert r_after.resolved_file_name == '/w36/node_modules/pkg_w36/dist/index.d.ts'
	resolver.clear_caches()
}

fn test_wave37_split_parent_base_view_and_dir_listing_zero_leak() {
	p1, b1 := split_parent_base_view('/a/b/c.ts')
	assert p1 == '/a/b' && b1 == 'c.ts'
	p2, b2 := split_parent_base_view('/root.ts')
	assert p2 == '/' && b2 == 'root.ts'
	p3, b3 := split_parent_base_view('/a/b/')
	assert p3 == '' && b3 == ''
	assert trim_trailing_sep_view('/a/b///') == '/a/b'
	assert trim_trailing_sep_view('/') == '/'

	mut ov := make_test_vfs('/w37')
	ov.set_overlay('/w37/src/sub/target.ts', 'export const ok = 1;', 1)
	ov.set_overlay('/w37/src/entry.ts', '', 1)
	mut resolver := new_module_resolver(ov, '/w37', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
	})
	assert resolver.cached_file_exists('/w37/src/sub/target.ts')
	assert !resolver.cached_file_exists('/w37/src/sub/nope.ts')
	assert !resolver.cached_dir_exists('/w37/src/missing_parent/sub')
	assert resolver.cached_dir_exists('/w37/src/sub/')
	resolver.clear_caches()
}

fn test_wave38_res_dir_view_package_view_trailer_and_trace_safety() {
	d1, b1 := res_dir_view_checked('/a/b/c.ts')
	assert d1 == '/a/b' && b1
	d2, b2 := res_dir_view_checked('/root.ts')
	assert d2 == '/' && b2
	d3, b3 := res_dir_view_checked('c:/root/folder1/file1.ts')
	assert d3 == 'c:/root/folder1' && !b3
	res_free_unowned(d3, b3)

	for spec in ['lodash', 'lodash/fp', '@scope/pkg', '@scope/pkg/sub/path'] {
		p_a, r_a := parse_package_name(spec)
		p_b, r_b := parse_package_name_view(spec)
		assert p_a == p_b && r_a == r_b
	}

	assert !matches_pattern_with_trailer('./a*a', './a')
	assert matches_pattern_with_trailer('./a*a', './aa')
	assert matches_pattern_with_trailer('./a*a', './axya')
	assert matches_pattern_with_trailer('./*.js', './foo.js')

	mut ov := make_test_vfs('/w38trace')
	ov.set_overlay('/w38trace/root/tsconfig.json', '{"compilerOptions":{"baseUrl":".","paths":{"*":["*","generated/*"]}}}',
		1)
	ov.set_overlay('/w38trace/root/folder1/file1.ts', '', 1)
	ov.set_overlay('/w38trace/root/generated/folder3/file2.ts', 'export const y = 1;', 1)
	ov.set_overlay('/w38trace/node_modules/@types/react/package.json', '{"name":"@types/react","version":"0.0.1","main":"","types":"index.d.ts"}',
		1)
	ov.set_overlay('/w38trace/node_modules/@types/react/index.d.ts', 'export const x = 1;',
		1)
	ov.set_overlay('/w38trace/node_modules/@types/react/jsx-runtime.d.ts', 'import "./";',
		1)

	mut w38_paths := OrderedPaths{}
	w38_paths.set('*', ['*', 'generated/*'])
	mut tr_res := new_module_resolver(ov, '/w38trace/root', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		trace_resolution:  .ts_true
		base_url:          '/w38trace/root'
		paths_base_path:   '/w38trace/root'
		paths:             w38_paths
	})
	rm, traces := tr_res.resolve_module_name('folder3/file2', '/w38trace/root/folder1/file1.ts',
		.commonjs, none)
	assert rm.is_resolved()
	assert rm.resolved_file_name == '/w38trace/root/generated/folder3/file2.ts'
	assert traces.len > 0
	for te in traces {
		line := te.format()
		assert line.len > 0
		assert !line.contains('\x00')
	}
	rj, rj_traces := tr_res.resolve_module_name('./', '/w38trace/node_modules/@types/react/jsx-runtime.d.ts',
		.commonjs, none)
	assert rj.resolved_file_name == '/w38trace/node_modules/@types/react/index.d.ts'
	for te in rj_traces {
		line := te.format()
		assert line.len > 0
		assert !line.contains('\x00')
	}
	tr_res.clear_caches()
}

fn test_wave38_nested_node_modules_chain_clear_caches_no_double_free() {
	mut ov := make_test_vfs('/nm_df')
	// Nested ancestor node_modules + @types directories shared across multiple child directories
	ov.set_overlay('/nm_df/node_modules/root-pkg/package.json', '{"name":"root-pkg","types":"index.d.ts"}',
		1)
	ov.set_overlay('/nm_df/node_modules/root-pkg/index.d.ts', 'export const r = 1;',
		1)
	ov.set_overlay('/nm_df/node_modules/@types/typed-root/package.json', '{"name":"@types/typed-root","types":"index.d.ts"}',
		1)
	ov.set_overlay('/nm_df/node_modules/@types/typed-root/index.d.ts', 'export const tr = 1;',
		1)
	ov.set_overlay('/nm_df/packages/node_modules/pkgs-only/package.json', '{"name":"pkgs-only","types":"index.d.ts"}',
		1)
	ov.set_overlay('/nm_df/packages/node_modules/pkgs-only/index.d.ts', 'export const p = 1;',
		1)
	ov.set_overlay('/nm_df/packages/shared/node_modules/shared-pkg/package.json', '{"name":"shared-pkg","types":"index.d.ts"}',
		1)
	ov.set_overlay('/nm_df/packages/shared/node_modules/shared-pkg/index.d.ts', 'export const s = 1;',
		1)
	ov.set_overlay('/nm_df/packages/shared/node_modules/@types/shared-t/package.json', '{"name":"@types/shared-t","types":"index.d.ts"}',
		1)
	ov.set_overlay('/nm_df/packages/shared/node_modules/@types/shared-t/index.d.ts', 'export const st = 1;',
		1)
	ov.set_overlay('/nm_df/packages/shared/src/a.ts', '', 1)
	ov.set_overlay('/nm_df/packages/shared/src/sub/b.ts', '', 1)
	ov.set_overlay('/nm_df/packages/other/src/c.ts', '', 1)

	mut res := new_module_resolver(ov, '/nm_df', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
	})

	// Populate multiple nm_chain_shards entries sharing ancestor NmDirPair strings
	r1, _ := res.resolve_module_name('root-pkg', '/nm_df/packages/shared/src/sub/b.ts',
		.esnext, none)
	assert r1.resolved_file_name == '/nm_df/node_modules/root-pkg/index.d.ts'
	r2, _ := res.resolve_module_name('shared-pkg', '/nm_df/packages/shared/src/a.ts',
		.esnext, none)
	assert r2.resolved_file_name == '/nm_df/packages/shared/node_modules/shared-pkg/index.d.ts'
	r3, _ := res.resolve_module_name('pkgs-only', '/nm_df/packages/other/src/c.ts', .esnext,
		none)
	assert r3.resolved_file_name == '/nm_df/packages/node_modules/pkgs-only/index.d.ts'
	r4, _ := res.resolve_module_name('typed-root', '/nm_df/packages/shared/src/sub/b.ts',
		.esnext, none)
	assert r4.resolved_file_name == '/nm_df/node_modules/@types/typed-root/index.d.ts'
	r5, _ := res.resolve_module_name('shared-t', '/nm_df/packages/shared/src/a.ts', .esnext,
		none)
	assert r5.resolved_file_name == '/nm_df/packages/shared/node_modules/@types/shared-t/index.d.ts'

	// Must not double-free shared NmDirPair.nm_dir / types_dir strings under -gc none
	res.clear_caches()
	res.clear_caches()

	// Re-resolve cleanly after clearing caches and clear again
	r6, _ := res.resolve_module_name('root-pkg', '/nm_df/packages/shared/src/sub/b.ts',
		.esnext, none)
	assert r6.resolved_file_name == '/nm_df/node_modules/root-pkg/index.d.ts'
	res.clear_caches()
}

fn test_wave39_subpath_package_id_and_trace_fields() {
	mut ov := make_test_vfs('/w39tr')
	ov.set_overlay('/w39tr/file.tsx', 'export {};', 1)
	ov.set_overlay('/w39tr/node_modules/@types/react/package.json', '{"name":"@types/react","version":"0.0.1","main":"","types":"index.d.ts"}',
		1)
	ov.set_overlay('/w39tr/node_modules/@types/react/index.d.ts', 'export const r = 1;',
		1)
	ov.set_overlay('/w39tr/node_modules/@types/react/jsx-runtime.d.ts', 'import "./";',
		1)

	mut res := new_module_resolver(ov, '/w39tr', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		trace_resolution:  .ts_true
	})
	rt, rt_traces := res.resolve_module_name('react/jsx-runtime', '/w39tr/file.tsx',
		.commonjs, none)
	assert rt.is_resolved()
	assert rt.resolved_file_name == '/w39tr/node_modules/@types/react/jsx-runtime.d.ts'
	assert rt.package_id.name == '@types/react'
	assert rt.package_id.version == '0.0.1'
	assert rt.package_id.sub_module_name == 'jsx-runtime.d.ts'
	assert rt_traces.any(it.code == 6100 && it.format().contains("'typesVersions'"))
	assert rt_traces.any(it.code == 6100 && it.format().contains("'peerDependencies'"))
	assert rt_traces.any(it.code == 6130 && it.format().contains('Resolving real path for'))
	assert rt_traces.any(it.code == 6218 && it.format().contains('@types/react/jsx-runtime.d.ts@0.0.1'))

	rel, rel_traces := res.resolve_module_name('./', '/w39tr/node_modules/@types/react/jsx-runtime.d.ts',
		.commonjs, none)
	assert rel.resolved_file_name == '/w39tr/node_modules/@types/react/index.d.ts'
	assert rel_traces.any(it.code == 6100 && it.format().contains("'typings'"))
	assert rel_traces.any(it.code == 6101 && it.format().contains("'types'"))
	res.clear_caches()
}

fn test_wave40_cached_lookup_trace_and_types_versions_trace() {
	mut ov := make_test_vfs('/w40tr')
	ov.set_overlay('/w40tr/proj/file.tsx', 'export {};', 1)
	ov.set_overlay('/w40tr/proj/node_modules/ext/package.json', '{"name":"ext","version":"1.0.0","types":"index","typesVersions":{">=3.1.0-0":{"*":["ts3.1/*"]}}}',
		1)
	ov.set_overlay('/w40tr/proj/node_modules/ext/ts3.1/index.d.ts', 'export const x = 1;',
		1)

	// Step 1: non-trace implied mode primes package_json_cache (check_dir_exists=false)
	mut non_trace_res := new_module_resolver(ov, '/w40tr/proj', CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
	})
	_ = non_trace_res.get_default_resolution_mode_for_file('/w40tr/proj/file.tsx')

	// Step 2: trace resolver sharing package_json_cache should report cached negative lookup (6240)
	// and typesVersions 6208 without duplicate 6091
	mut tr_res := new_module_resolver_with_options(ov, '/w40tr/proj', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
		trace_resolution:  .ts_true
	}, '', '', []string{}, non_trace_res.package_json_cache)

	r_ext, ext_traces := tr_res.resolve_module_name('ext', '/w40tr/proj/file.tsx', .commonjs,
		none)
	assert r_ext.resolved_file_name == '/w40tr/proj/node_modules/ext/ts3.1/index.d.ts'
	assert ext_traces.any(it.code == 6240 && it.format().contains('does not exist according to earlier cached lookups'))
	assert ext_traces.any(it.code == 6208 && it.format().contains('matching compiler version') == false && it.format().contains('matches compiler version'))
	assert !ext_traces.any(it.code == 6091)
	tr_res.clear_caches()
}

fn test_wave46_concurrent_package_json_single_flight() {
	mut ov := make_test_vfs('/w46sf')
	ov.set_overlay('/w46sf/app/src/main.ts', 'export const a = 1;', 1)
	ov.set_overlay('/w46sf/app/node_modules/alpha/package.json', '{"name":"alpha","version":"1.0.0","types":"./index.d.ts"}',
		1)
	ov.set_overlay('/w46sf/app/node_modules/alpha/index.d.ts', 'export const alpha: number;',
		1)
	ov.set_overlay('/w46sf/app/node_modules/empty-pj/package.json', '', 1)
	ov.set_overlay('/w46sf/app/node_modules/empty-pj/index.d.ts', 'export const emp: number;',
		1)
	ov.set_overlay('/w46sf/app/node_modules/no-pj/index.d.ts', 'export const nopj: number;',
		1)

	mut r := new_module_resolver(ov, '/w46sf/app', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for _ in 0 .. 8 {
		spawn fn (mut res ModuleResolver, mut w sync.WaitGroup) {
			defer {
				w.done()
			}
			_ = res.get_default_resolution_mode_for_file('/w46sf/app/src/main.ts')
			ra, _ := res.resolve_module_name('alpha', '/w46sf/app/src/main.ts', .esnext,
				none)
			assert ra.resolved_file_name == '/w46sf/app/node_modules/alpha/index.d.ts'
			re, _ := res.resolve_module_name('empty-pj', '/w46sf/app/src/main.ts',
				.esnext, none)
			assert re.resolved_file_name == '/w46sf/app/node_modules/empty-pj/index.d.ts'
			rn, _ := res.resolve_module_name('no-pj', '/w46sf/app/src/main.ts', .esnext,
				none)
			assert rn.resolved_file_name == '/w46sf/app/node_modules/no-pj/index.d.ts'
			rm, _ := res.resolve_module_name('missing-pkg', '/w46sf/app/src/main.ts',
				.esnext, none)
			assert !rm.is_resolved()
		}(mut r, mut wg)
	}
	wg.wait()
	r.clear_caches()
}

fn test_wave46_parallel_read_directory_equivalence() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w46_par_glob_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	for i in 0 .. 40 {
		sub := os.join_path(tmp, 'src', 'mod_${i:02d}')
		os.mkdir_all(sub) or { panic(err) }
		os.write_file(os.join_path(sub, 'index.ts'), 'export const v = ${i};') or { panic(err) }
		os.write_file(os.join_path(sub, 'view.tsx'), 'export const c = null;') or { panic(err) }
		os.write_file(os.join_path(sub, 'notes.txt'), 'skip') or { panic(err) }
		ign := os.join_path(sub, 'ignored')
		os.mkdir_all(ign) or { panic(err) }
		os.write_file(os.join_path(ign, 'bad.ts'), 'export const bad = 1;') or { panic(err) }
	}
	osfs := fs.new_os_fs_with_case(true)
	exts := ['.ts', '.tsx', '.d.ts']
	incs := ['src/**/*']
	excs := ['**/ignored/**']
	par_res := read_directory(osfs, tmp, tmp, exts, excs, incs, unlimited_depth)
	seq_res := read_directory(osfs, tmp, tmp, exts, excs, incs, 100000)
	assert par_res.len == 80
	assert par_res == seq_res
}

fn test_wave47_resolver_shard_slices_local_and_nonlocal_clear_cycles() {
	mut ov := make_test_vfs('/w47sh')
	ov.set_overlay('/w47sh/app/a.ts', 'export const a = 1;', 1)
	ov.set_overlay('/w47sh/app/b.ts', 'export const b = 2;', 1)

	// 1. Local FS path (use_local_fs_cache = true -> dir_listing_shards initialized)
	mut r_local := new_module_resolver(ov, '/w47sh/app', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})
	assert r_local.use_local_fs_cache
	assert r_local.dir_listing_shards.len == dir_listing_shards
	r1, _ := r_local.resolve_module_name('./b', '/w47sh/app/a.ts', .esnext, none)
	assert r1.resolved_file_name == '/w47sh/app/b.ts'
	r_local.clear_caches()
	r2, _ := r_local.resolve_module_name('./b', '/w47sh/app/a.ts', .esnext, none)
	assert r2.resolved_file_name == '/w47sh/app/b.ts'
	r_local.clear_caches()

	// 2. Non-local VFS wrapper (DirCache -> use_local_fs_cache = false -> skips dir_listing_shards)
	dc := fs.new_dir_cache(ov)
	mut r_nonlocal := new_module_resolver(dc, '/w47sh/app', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})
	assert !r_nonlocal.use_local_fs_cache
	assert r_nonlocal.dir_listing_shards.len == 0
	r3, _ := r_nonlocal.resolve_module_name('./b', '/w47sh/app/a.ts', .esnext, none)
	assert r3.resolved_file_name == '/w47sh/app/b.ts'
	r_nonlocal.clear_caches()
	r4, _ := r_nonlocal.resolve_module_name('./b', '/w47sh/app/a.ts', .esnext, none)
	assert r4.resolved_file_name == '/w47sh/app/b.ts'
	r_nonlocal.clear_caches()
}

fn test_wave54_compact_module_cache_extra_roundtrip_and_clear() {
	mut ov := make_test_vfs('/w54mod')
	ov.set_overlay('/w54mod/app/src/a.ts', 'export const a = 1;', 1)
	ov.set_overlay('/w54mod/app/src/rel.ts', 'export const r = 2;', 1)
	ov.set_overlay('/w54mod/app/node_modules/pkg-x/package.json', '{"name":"pkg-x","version":"2.3.4","types":"dist/index.d.ts"}',
		1)
	ov.set_overlay('/w54mod/app/node_modules/pkg-x/dist/index.d.ts', 'export declare const px: number;',
		1)

	mut r := new_module_resolver(ov, '/w54mod/app', CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})

	// 1) Relative import hits fast compact slot (extra_idx == -1, ext_code == .ts)
	mut out := ResolvedModule{}
	assert r.resolve_module_name_into('./rel', '/w54mod/app/src/a.ts', .esnext, none, mut
		out)
	assert out.resolved_file_name == '/w54mod/app/src/rel.ts'
	assert out.extension == fs.ext_ts
	assert out.package_id.name == ''
	assert !out.is_external_library_import

	// 2) External package import stores PackageId in shard `extras`
	assert r.resolve_module_name_into('pkg-x', '/w54mod/app/src/a.ts', .esnext, none, mut
		out)
	assert out.resolved_file_name == '/w54mod/app/node_modules/pkg-x/dist/index.d.ts'
	assert out.extension != ''
	assert out.package_id.name == 'pkg-x'
	assert out.package_id.version == '2.3.4'
	assert out.is_external_library_import
	legacy_px, _ := r.resolve_module_name('pkg-x', '/w54mod/app/src/a.ts', .esnext, none)
	assert out.extension == legacy_px.extension

	// 3) Re-using `out` on relative cache hit must cleanly clear `package_id` & `is_external_library_import`
	assert r.resolve_module_name_into('./rel', '/w54mod/app/src/a.ts', .esnext, none, mut
		out)
	assert out.resolved_file_name == '/w54mod/app/src/rel.ts'
	assert out.package_id.name == ''
	assert out.package_id.version == ''
	assert !out.is_external_library_import

	// 4) Unresolved entry clears reused `out`
	assert !r.resolve_module_name_into('missing-w54', '/w54mod/app/src/a.ts', .esnext,
		none, mut out)
	assert !out.is_resolved()
	assert out.extension == ''
	assert out.package_id.name == ''

	// 5) Fallback extension roundtrip via set_cached_module_ptr / get_cached_module_into
	custom := ResolvedModule{
		resolved_file_name:          '/w54mod/app/src/custom.xyz'
		extension:                   '.xyz'
		original_path:               '/w54mod/app/src/link.xyz'
		alternate_result:            '/w54mod/app/src/alt.xyz'
		resolved_using_ts_extension: true
		resolved_using_extra_ext:    true
		package_id:                  PackageId{
			name:    'custom'
			version: '0.1.0'
		}
	}
	r.set_cached_module_ptr('/w54mod/app/src', 'custom-spec', .esnext, '', &custom)
	assert r.get_cached_module_into('/w54mod/app/src', 'custom-spec', .esnext, '', mut
		out) == 2
	assert out.resolved_file_name == '/w54mod/app/src/custom.xyz'
	assert out.extension == '.xyz'
	assert out.original_path == '/w54mod/app/src/link.xyz'
	assert out.alternate_result == '/w54mod/app/src/alt.xyz'
	assert out.resolved_using_ts_extension
	assert out.resolved_using_extra_ext
	assert out.package_id.name == 'custom'

	r.clear_caches()
	assert r.get_cached_module_into('/w54mod/app/src', 'custom-spec', .esnext, '', mut
		out) == 0
}

fn test_selective_json_skipped_string_after_escape() {
	prefix := '{"ignored":"' + 'a'.repeat(31) + r'\"\u0041' + 'b'.repeat(32)
	fields, ok := parse_package_json_selective(prefix + r'\\","name":"after"}')
	assert ok
	assert fields.name.value == 'after'
	for suffix in ['\t"}', r'\q"}', r'\u00xz"}', r'\u00', '\\', ''] {
		_, valid := parse_package_json_selective(prefix + suffix)
		assert !valid
	}
}
