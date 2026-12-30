module main

import src.emit
import src.fs
import src.module as tsmod
import src.program

fn new_mem_project_fs(root string) &fs.OverlayFS {
	disk := fs.new_os_fs_with_case(true)
	return fs.new_overlay_fs(disk, root)
}

fn test_b6_buildinfo_package_jsons_roundtrip() {
	mut info := emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			file_names:            ['./src/a.ts']
			file_infos:            [
				emit.BuildInfoFileInfo{
					version:   'abc123'
					signature: 'abc123'
				},
			]
			root:                  [emit.BuildInfoRoot{
				start: 1
			}]
			package_jsons:         ['./node_modules/pkg-a/package.json']
			missing_package_jsons: ['./node_modules/pkg-b/package.json']
		}
	}
	raw := info.to_json()
	// Must appear right after root in serialized JSON (matching TS7 snapshottobuildinfo)
	root_idx := raw.index('"root":') or { panic('missing root') }
	pj_idx := raw.index('"packageJsons":') or { panic('missing packageJsons') }
	mpj_idx := raw.index('"missingPackageJsons":') or { panic('missing missingPackageJsons') }
	fn_idx := raw.index('"fileNames":') or { panic('missing fileNames') }
	assert root_idx < pj_idx
	assert pj_idx < mpj_idx
	assert mpj_idx < fn_idx

	parsed := emit.parse_build_info(raw) or { panic(err) }
	prog := parsed.program or { panic('expected program') }
	assert prog.package_jsons == ['./node_modules/pkg-a/package.json']
	assert prog.missing_package_jsons == ['./node_modules/pkg-b/package.json']
}

fn test_b6_lib_replacement_resolves_typescript_lib_package() {
	root := '/b6_lib_rep'
	mut ov := new_mem_project_fs(root)
	ov.set_overlay('${root}/tsconfig.json', '{"compilerOptions": {"target": "es5", "incremental": true, "libReplacement": true}}',
		1)
	ov.set_overlay('${root}/index.ts', 'export const x: number = 1;\n', 1)
	ov.set_overlay('${root}/node_modules/@typescript/lib-es5/package.json', '{"name": "@typescript/lib-es5", "version": "1.0.0"}',
		1)
	ov.set_overlay('${root}/node_modules/@typescript/lib-es5/index.d.ts', 'interface Object {}\ninterface Function {}\ninterface String {}\ninterface Boolean {}\ninterface Number {}\ninterface Array<T> {}\ninterface RegExp {}\ninterface IArguments {}\ninterface CallableFunction {}\ninterface NewableFunction {}\n',
		1)

	mut opts := tsmod.CompilerOptions{
		config_file_path: '${root}/tsconfig.json'
		target:           .es5
		incremental:      .ts_true
		lib_replacement:  .ts_true
		out_dir:          '${root}/dist'
	}
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  ['${root}/index.ts']
		options:     opts
		fsys:        fs.VFS(ov)
		current_dir: root
	})
	defer {
		prog.free()
	}
	prog.check_and_emit(true)

	bi_text := fs.VFS(ov).read_file('${root}/dist/tsconfig.tsbuildinfo') or {
		panic('expected tsbuildinfo to be written')
	}
	bi := emit.parse_build_info(bi_text) or { panic(err) }
	bp := bi.program or { panic('expected BuildInfoProgram') }
	assert '../node_modules/@typescript/lib-es5/index.d.ts' in bp.file_names
	assert 'lib.es5.d.ts' !in bp.file_names
	assert '../node_modules/@typescript/lib-es5/package.json' in bp.package_jsons
}

fn test_b6_arbitrary_ext_referenced_map_sorted_and_no_errors_flag() {
	root := '/b6_arb_ext'
	mut ov := new_mem_project_fs(root)
	ov.set_overlay('${root}/tsconfig.json', '{"compilerOptions": {"incremental": true, "outDir": "./dist"}}',
		1)
	ov.set_overlay('${root}/a.ts', 'import css from "./styles.css";\nexport const v = css;\n',
		1)
	ov.set_overlay('${root}/b.ts', 'export const b = 1;\n', 1)
	ov.set_overlay('${root}/z.ts', 'import { b } from "./b";\nexport const z = b;\n', 1)
	ov.set_overlay('${root}/styles.d.css.ts', 'declare const css: string;\nexport default css;\n',
		1)

	mut opts := tsmod.CompilerOptions{
		config_file_path: '${root}/tsconfig.json'
		incremental:      .ts_true
		no_lib:           .ts_true
		out_dir:          '${root}/dist'
	}
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  ['${root}/z.ts', '${root}/a.ts', '${root}/b.ts', '${root}/styles.d.css.ts']
		options:     opts
		fsys:        fs.VFS(ov)
		current_dir: root
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(true)
	assert diags.any(it.code == 6263)

	bi_text := fs.VFS(ov).read_file('${root}/dist/tsconfig.tsbuildinfo') or {
		panic('expected tsbuildinfo to be written')
	}
	bi := emit.parse_build_info(bi_text) or { panic(err) }
	bp := bi.program or { panic('expected BuildInfoProgram') }
	// TS6263 is per-file semantic diag, NOT global BuildInfo.errors
	assert !bp.errors
	assert bp.semantic_diagnostics_per_file.any(fn (sd emit.BuildInfoSemanticDiagnostic) bool {
		if d := sd.diagnostics {
			return d.diagnostics.any(it.code == 6263)
		}
		return false
	})
	// referencedMap must contain a.ts -> styles.d.css.ts and z.ts -> b.ts, sorted by path (a.ts < z.ts)
	assert bp.referenced_map.len == 2
	a_id := bp.referenced_map[0].file_id
	z_id := bp.referenced_map[1].file_id
	assert bp.file_names[a_id - 1].ends_with('a.ts')
	assert bp.file_names[z_id - 1].ends_with('z.ts')
}

fn test_b6_incremental_option_change_skips_unaffected_emit_and_composite_dts() {
	root := '/b6_inc_opts'
	mut ov := new_mem_project_fs(root)
	ov.set_overlay('${root}/thing.ts', 'export function getThing(): number {\n  return 42;\n}\n',
		1)
	ov.set_overlay('${root}/index.ts', 'import { getThing } from "./thing";\nexport const out = getThing();\n',
		1)

	mut opts1 := tsmod.CompilerOptions{
		config_file_path: '${root}/tsconfig.json'
		composite:        .ts_true
		declaration:      .ts_true
		no_lib:           .ts_true
		out_dir:          '${root}/dist'
	}
	mut prog1 := program.create_program(program.ProgramOptions{
		root_names:  ['${root}/index.ts', '${root}/thing.ts']
		options:     opts1
		fsys:        fs.VFS(ov)
		current_dir: root
	})
	prog1.check_and_emit(true)
	mut wrote_js := prog1.emitted_files.any(it.file_name.ends_with('index.js'))
	mut wrote_dts := prog1.emitted_files.any(it.file_name.ends_with('index.d.ts'))
	assert wrote_js && wrote_dts
	prog1.free()

	// Build 2: change non-emit option (noErrorTruncation); files unchanged -> 0 JS/d.ts re-emits, only tsbuildinfo
	mut opts2 := opts1.clone()
	opts2.no_error_truncation = .ts_true
	mut prog2 := program.create_program(program.ProgramOptions{
		root_names:  ['${root}/index.ts', '${root}/thing.ts']
		options:     opts2
		fsys:        fs.VFS(ov)
		current_dir: root
	})
	prog2.check_and_emit(true)
	assert !prog2.emitted_files.any(it.file_name.ends_with('.js'))
	assert !prog2.emitted_files.any(it.file_name.ends_with('.d.ts'))
	assert prog2.emitted_files.any(it.file_name.ends_with('tsconfig.tsbuildinfo'))
	prog2.free()

	// Build 3: modify thing.ts body only (same .d.ts signature) -> thing.js emitted, thing.d.ts skipped by composite check
	ov.set_overlay('${root}/thing.ts', 'export function getThing(): number {\n  // changed body only\n  return 42;\n}\n',
		2)
	mut prog3 := program.create_program(program.ProgramOptions{
		root_names:  ['${root}/index.ts', '${root}/thing.ts']
		options:     opts2
		fsys:        fs.VFS(ov)
		current_dir: root
	})
	prog3.check_and_emit(true)
	assert prog3.emitted_files.any(it.file_name.ends_with('thing.js'))
	assert !prog3.emitted_files.any(it.file_name.ends_with('thing.d.ts'))
	prog3.free()
}

fn test_b7_package_json_selective_and_merge_options_parity() {
	pkg_raw := '{"\\u006eame": "demo", "version": "2.0.0", "types": "./dist/index.d.ts", "\\u0065xports": {".": {"types": "./dist/index.d.ts"}}, "imports": {"#sub": "./src/sub.js"}, "typesVersions": {"*": {"*": ["./ts/*"]}}, "peerDependencies": {"ts": "^5.0.0"}}'
	pkg, ok := tsmod.parse_package_json_selective(pkg_raw)
	assert ok
	assert pkg.name.valid && pkg.name.value == 'demo'
	assert pkg.version.valid && pkg.version.value == '2.0.0'
	assert pkg.types.valid && pkg.types.value == './dist/index.d.ts'
	assert pkg.exports.kind == .object_kind
	assert pkg.imports.kind == .object_kind
	assert pkg.types_versions.kind == .object_kind
	assert pkg.peer_dependencies.valid && pkg.peer_dependencies.value['ts'] == '^5.0.0'

	mut target := tsmod.CompilerOptions{
		strict:            .ts_true
		target:            .es2022
		jsx:               .react_jsx
		out_dir:           '/app/dist'
		custom_conditions: ['dev']
	}
	mut child := tsmod.CompilerOptions{
		no_implicit_any: .ts_true
	}
	raw := tsmod.parse_strict_json('{"strict": null, "outDir": null, "customConditions": null, "jsx": null}',
		'tsconfig.json')
	tsmod.merge_compiler_options(mut target, &child, raw.root)
	assert target.strict.is_unknown()
	assert target.out_dir == ''
	assert target.custom_conditions == none
	assert target.jsx == .none_
	assert target.target == .es2022
	assert target.no_implicit_any.is_true()
}
