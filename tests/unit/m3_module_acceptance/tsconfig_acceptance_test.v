module m3_module_acceptance

import src.fs
import src.module

fn make_cfg_vfs(root string) &fs.OverlayFS {
	disk := fs.new_os_fs_with_case(true)
	cached := fs.new_dir_cache(disk)
	return fs.new_overlay_fs(cached, root)
}

fn test_tsconfig_multilevel_array_package_extends_and_config_dir() {
	mut vfs := make_cfg_vfs('/mono')

	// Level 3 base: /mono/tsconfig.root.json
	vfs.set_overlay('/mono/tsconfig.root.json', '{
		"compilerOptions": {
			"target": "es2022",
			"strict": true,
			"noImplicitReturns": true,
			"baseUrl": "\${configDir}/src",
			"paths": {
				"@root/*": ["\${configDir}/shared/*"]
			}
		},
		"exclude": ["**/*.test.ts"]
	}', 1)

	// Level 2: /mono/tsconfig.mid.json extends tsconfig.root.json
	vfs.set_overlay('/mono/tsconfig.mid.json', '{
		"extends": "./tsconfig.root.json",
		"compilerOptions": {
			"module": "nodenext",
			"moduleResolution": "nodenext",
			"noImplicitReturns": false
		}
	}', 1)

	// Package extends via node_modules: direct tsconfig.json AND package.json "tsconfig" field
	vfs.set_overlay('/mono/packages/app/node_modules/@corp/tsconfig-base/tsconfig.json',
		'{
		"compilerOptions": {
			"sourceMap": true,
			"declarationMap": true
		}
	}', 1)
	vfs.set_overlay('/mono/packages/app/node_modules/cfg-custom/package.json', '{
		"name": "cfg-custom",
		"version": "1.0.0",
		"tsconfig": "./configs/strict.json"
	}', 1)
	vfs.set_overlay('/mono/packages/app/node_modules/cfg-custom/configs/strict.json', '{
		"compilerOptions": {
			"noUncheckedIndexedAccess": true,
			"sourceMap": false
		}
	}', 1)

	// Child tsconfig using array extends + ${configDir} + composite + references
	vfs.set_overlay('/mono/packages/app/tsconfig.json', '{
		"extends": [
			"../../tsconfig.mid.json",
			"@corp/tsconfig-base",
			"cfg-custom"
		],
		"compilerOptions": {
			"composite": true,
			"outDir": "\${configDir}/dist",
			"rootDir": "\${configDir}/src",
			"tsBuildInfoFile": "\${configDir}/.cache/app.tsbuildinfo"
		},
		"include": ["\${configDir}/src/**/*", "extra/?.ts"],
		"exclude": ["\${configDir}/src/ignored/**"],
		"references": [
			{ "path": "../lib" },
			{ "path": "../types/tsconfig.build.json" }
		]
	}', 1)

	vfs.set_overlay('/mono/packages/app/src/index.ts', 'export const idx = 1;', 1)
	vfs.set_overlay('/mono/packages/app/src/sub/helper.ts', 'export const h = 2;', 1)
	vfs.set_overlay('/mono/packages/app/src/sub/helper.test.ts', 'export const t = 3;',
		1)
	vfs.set_overlay('/mono/packages/app/src/ignored/skip.ts', 'export const s = 4;', 1)
	vfs.set_overlay('/mono/packages/app/extra/a.ts', 'export const a = 5;', 1)
	vfs.set_overlay('/mono/packages/app/extra/ab.ts', 'export const ab = 6;', 1)
	vfs.set_overlay('/mono/packages/app/dist/index.js', 'export const idx = 1;', 1)
	vfs.set_overlay('/mono/packages/app/node_modules/dep/index.ts', 'export const d = 7;',
		1)

	cache := module.new_extended_config_cache()
	parsed := module.parse_tsconfig('/mono/packages/app/tsconfig.json', vfs, '/mono',
		none, cache)
	assert parsed.errors.len == 0

	// Multi-level + array extends override ordering
	assert parsed.compiler_options.target == .es2022
	assert parsed.compiler_options.strict.is_true()
	assert parsed.compiler_options.no_implicit_returns.is_false()
	assert parsed.compiler_options.module == .nodenext
	assert parsed.compiler_options.declaration_map.is_true()
	assert parsed.compiler_options.source_map.is_false()
	assert parsed.compiler_options.no_unchecked_indexed_access.is_true()

	// composite: true enforces declaration + incremental
	assert parsed.compiler_options.composite.is_true()
	assert parsed.compiler_options.declaration.is_true()
	assert parsed.compiler_options.incremental.is_true()

	// ${configDir} expands relative to the child config directory (/mono/packages/app)
	assert parsed.compiler_options.out_dir == '/mono/packages/app/dist'
	assert parsed.compiler_options.root_dir == '/mono/packages/app/src'
	assert parsed.compiler_options.base_url == '/mono/packages/app/src'
	assert parsed.compiler_options.ts_build_info_file == '/mono/packages/app/.cache/app.tsbuildinfo'
	if p := parsed.compiler_options.paths {
		assert (p.get('@root/*') or { []string{} }) == ['/mono/packages/app/shared/*']
	} else {
		assert false
	}

	// Globs: '?' matches extra/a.ts (not extra/ab.ts), child exclude overrides parent exclude, default excludes node_modules
	assert parsed.file_names == [
		'/mono/packages/app/src/index.ts',
		'/mono/packages/app/src/sub/helper.test.ts',
		'/mono/packages/app/src/sub/helper.ts',
		'/mono/packages/app/extra/a.ts',
	]

	// Project references
	assert parsed.project_references.len == 2
	assert parsed.project_references[0].path == '/mono/packages/lib'
	assert module.resolve_project_reference_path(&parsed.project_references[0]) == '/mono/packages/lib/tsconfig.json'
	assert module.resolve_project_reference_path(&parsed.project_references[1]) == '/mono/packages/types/tsconfig.build.json'

	// Re-parsing with populated ExtendedConfigCache produces identical options
	parsed_cached := module.parse_tsconfig('/mono/packages/app/tsconfig.json', vfs, '/mono',
		none, cache)
	assert parsed_cached.errors.len == 0
	assert parsed_cached.file_names == parsed.file_names
	assert parsed_cached.compiler_options.no_unchecked_indexed_access.is_true()
}

fn test_tsconfig_default_out_dir_exclusion_and_files_glob_edge_cases() {
	mut vfs := make_cfg_vfs('/globs')
	vfs.set_overlay('/globs/tsconfig.json', '{
		"compilerOptions": {
			"outDir": "./dist",
			"allowJs": true
		}
	}', 1)
	vfs.set_overlay('/globs/src/main.ts', 'export const m = 1;', 1)
	vfs.set_overlay('/globs/src/app.min.js', 'var x=1;', 1)
	vfs.set_overlay('/globs/src/.hidden.ts', 'export const h = 1;', 1)
	vfs.set_overlay('/globs/dist/main.js', 'export const m = 1;', 1)
	vfs.set_overlay('/globs/node_modules/pkg/index.ts', 'export const p = 1;', 1)

	cfg := module.parse_tsconfig('/globs/tsconfig.json', vfs, '/globs', none, none)
	assert cfg.errors.len == 0
	// Default include ['**/*'] excludes outDir (dist), node_modules, .min.js, and hidden files
	assert cfg.file_names == ['/globs/src/main.ts']

	// files[] takes precedence and combines with explicit include
	vfs.set_overlay('/globs/tsconfig.files.json', '{
		"files": ["src/.hidden.ts"],
		"include": ["src/main.ts"]
	}', 1)
	cfg2 := module.parse_tsconfig('/globs/tsconfig.files.json', vfs, '/globs', none,
		none)
	assert cfg2.errors.len == 0
	assert cfg2.file_names == ['/globs/src/.hidden.ts', '/globs/src/main.ts']
}

fn test_tsconfig_circular_extends_and_composite_errors() {
	mut vfs := make_cfg_vfs('/circ')
	// 3-way cycle: a -> b -> c -> a
	vfs.set_overlay('/circ/a.json', '{ "extends": "./b.json" }', 1)
	vfs.set_overlay('/circ/b.json', '{ "extends": "./c.json" }', 1)
	vfs.set_overlay('/circ/c.json', '{ "extends": "./a.json" }', 1)
	vfs.set_overlay('/circ/index.ts', 'export const x = 1;', 1)

	res := module.parse_tsconfig('/circ/a.json', vfs, '/circ', none, none)
	assert res.errors.any(it.code == 18000)

	// composite: true with declaration: false, incremental: false, noEmit: true
	comp_bad := module.parse_tsconfig_from_text('/circ/bad_comp.json', '{
		"compilerOptions": {
			"composite": true,
			"declaration": false,
			"incremental": false,
			"noEmit": true
		},
		"files": ["index.ts"]
	}', vfs, '/circ', none, none)
	assert comp_bad.errors.any(it.code == 6304)
	assert comp_bad.errors.any(it.code == 6379)
	assert comp_bad.errors.any(it.code == 5053)
	assert comp_bad.compiler_options.declaration.is_true()
	assert comp_bad.compiler_options.incremental.is_true()
}
