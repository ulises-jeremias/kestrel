module program_unit_test

import os
import src.cli
import src.fs
import src.module as tsmod
import src.program

fn test_wave53_resolver_cache_chunks_and_into_parity() {
	disk := fs.new_os_fs_with_case(true)
	cached := fs.new_dir_cache(disk)
	mut ov := fs.new_overlay_fs(cached, '/w53res')
	ov.set_overlay('/w53res/tsconfig.json', '{"compilerOptions": {"moduleResolution": "bundler"}}',
		1)
	ov.set_overlay('/w53res/node_modules/pkg-a/package.json', '{"name": "pkg-a", "version": "1.0.0", "types": "index.d.ts"}',
		1)
	ov.set_overlay('/w53res/node_modules/pkg-a/index.d.ts', 'export const a: number;\n',
		1)
	for i in 0 .. 72 {
		ov.set_overlay('/w53res/src/mod_${i}.ts', 'export const v${i} = ${i};\n', 1)
		ov.set_overlay('/w53res/node_modules/pkg-${i}/package.json', '{"name": "pkg-${i}", "version": "1.0.0", "types": "index.d.ts"}',
			1)
		ov.set_overlay('/w53res/node_modules/pkg-${i}/index.d.ts', 'export const p${i}: number;\n',
			1)
	}
	ov.set_overlay('/w53res/src/entry.ts', '', 1)
	ov.set_overlay('/w53res/src/other/file.ts', '', 1)

	mut resolver := tsmod.new_module_resolver(fs.VFS(ov), '/w53res', tsmod.CompilerOptions{
		module_resolution: .bundler
	})

	// 1) Resolve > 72 distinct relative & node_modules targets (exercises val_chunks > 32 across shards)
	for i in 0 .. 72 {
		mut r_rel := tsmod.ResolvedModule{}
		ok_rel := resolver.resolve_module_name_into('./mod_${i}', '/w53res/src/entry.ts',
			.esnext, none, mut r_rel)
		assert ok_rel
		assert r_rel.resolved_file_name == '/w53res/src/mod_${i}.ts'

		mut r_pkg := tsmod.ResolvedModule{}
		ok_pkg := resolver.resolve_module_name_into('pkg-${i}', '/w53res/src/entry.ts',
			.esnext, none, mut r_pkg)
		assert ok_pkg
		assert r_pkg.resolved_file_name == '/w53res/node_modules/pkg-${i}/index.d.ts'
		assert r_pkg.package_id.name == 'pkg-${i}'
	}

	// 2) Re-use a populated ResolvedModule `out` on an unresolved module -> must reset cleanly
	mut out_reuse := tsmod.ResolvedModule{}
	assert resolver.resolve_module_name_into('pkg-a', '/w53res/src/entry.ts', .esnext,
		none, mut out_reuse)
	assert out_reuse.is_resolved()
	assert !resolver.resolve_module_name_into('missing-w53-pkg-1', '/w53res/src/entry.ts',
		.esnext, none, mut out_reuse)
	assert !out_reuse.is_resolved()
	assert out_reuse.resolved_file_name == ''
	assert out_reuse.package_id.name == ''

	// 3) Second lookup hits cached unresolved entry (val_ptr == nil path in both mod and nonrel shards)
	mut out_miss := tsmod.ResolvedModule{}
	assert !resolver.resolve_module_name_into('missing-w53-pkg-1', '/w53res/src/other/file.ts',
		.esnext, none, mut out_miss)
	assert !out_miss.is_resolved()
	assert !resolver.resolve_module_name_into('missing-w53-pkg-1', '/w53res/src/other/file.ts',
		.esnext, none, mut out_miss)
	assert !out_miss.is_resolved()

	// 4) Parity with legacy tuple-returning resolve_module_name + clear_caches safety
	legacy_ok, _ := resolver.resolve_module_name('pkg-a', '/w53res/src/entry.ts', .esnext,
		none)
	assert legacy_ok.resolved_file_name == '/w53res/node_modules/pkg-a/index.d.ts'
	resolver.clear_caches()

	mut after_clear := tsmod.ResolvedModule{}
	assert resolver.resolve_module_name_into('pkg-a', '/w53res/src/entry.ts', .esnext,
		none, mut after_clear)
	assert after_clear.resolved_file_name == '/w53res/node_modules/pkg-a/index.d.ts'
}

fn test_wave53_parallel_glob_visitor_masks_and_sharded_visited() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w53_glob_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut expected := []string{}
	for i in 0 .. 36 {
		dir := os.join_path(tmp, 'src', 'pkg_${i:02d}', 'sub')
		os.mkdir_all(dir) or { panic(err) }
		f := os.join_path(dir, 'index.ts')
		os.write_file(f, 'export const x = ${i};\n') or { panic(err) }
		expected << f
	}
	os.mkdir_all(os.join_path(tmp, 'build')) or { panic(err) }
	os.write_file(os.join_path(tmp, 'build', 'ignored.ts'), 'export const ig = 1;\n') or {
		panic(err)
	}
	os.mkdir_all(os.join_path(tmp, 'node_modules', 'dep')) or { panic(err) }
	os.write_file(os.join_path(tmp, 'node_modules', 'dep', 'index.ts'), 'export const nm = 1;\n') or {
		panic(err)
	}
	expected.sort()

	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	files := tsmod.read_directory(fs.VFS(sc), tmp, tmp, ['.ts'], ['build', 'node_modules'],
		['src/**/*'], tsmod.unlimited_depth)
	assert files == expected
}

fn test_wave53_cli_init_generate_tsconfig_text_with_optional_flags() {
	txt_default := cli.generate_tsconfig_text(tsmod.CompilerOptions{}, '/tmp/w53init')
	assert txt_default.contains('// "noImplicitReturns": true,')
	assert txt_default.contains('"skipLibCheck": true,')
	assert !txt_default.contains('"allowJs":')

	opts := tsmod.CompilerOptions{
		no_implicit_returns:            .ts_true
		no_unused_locals:               .ts_false
		allow_js:                       .ts_true
		no_emit:                        .ts_true
		strict_null_checks:             .ts_false
		use_unknown_in_catch_variables: .ts_true
		declaration_dir:                '/tmp/w53init/types'
		ts_build_info_file:             '/tmp/w53init/.tsbuildinfo'
		jsx_factory:                    'h'
	}
	txt_opts := cli.generate_tsconfig_text(opts, '/tmp/w53init')
	assert txt_opts.contains('    "noImplicitReturns": true,\n')
	assert txt_opts.contains('    "noUnusedLocals": false,\n')
	assert txt_opts.contains('    "allowJs": true,\n')
	assert txt_opts.contains('    "noEmit": true,\n')
	assert txt_opts.contains('    "strictNullChecks": false,\n')
	assert txt_opts.contains('    "useUnknownInCatchVariables": true,\n')
	assert txt_opts.contains('    "declarationDir": "types",\n')
	assert txt_opts.contains('    "tsBuildInfoFile": "./.tsbuildinfo",\n')
	assert txt_opts.contains('    "jsxFactory": "h",\n')
}

fn test_wave53_program_lazy_pool_and_non_lib_drain() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w53_prog_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(os.join_path(tmp, 'src')) or { panic(err) }

	mut entry_lines := ''
	for i in 0 .. 12 {
		p := os.join_path(tmp, 'src', 'm${i}.ts')
		os.write_file(p, 'export const val${i}: number = ${i};\n') or { panic(err) }
		entry_lines += 'import { val${i} } from "./m${i}";\n'
	}
	entry_lines += 'import { missing } from "./does_not_exist";\nexport const sum: number = val0 + val1 + missing;\n'
	entry_p := os.join_path(tmp, 'src', 'index.ts')
	os.write_file(entry_p, entry_lines) or { panic(err) }

	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	mut prog := program.create_program(program.ProgramOptions{
		root_names:       [entry_p]
		options:          tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			strict:         .ts_true
		}
		fsys:             fs.VFS(sc)
		sharded_fs_cache: sc
		current_dir:      tmp
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(true)
	assert prog.files.len == 13
	mut has_ts2307 := false
	for d in diags {
		if d.code == 2307 {
			has_ts2307 = true
		}
	}
	assert has_ts2307
}
