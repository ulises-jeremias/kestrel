module main

import os
import src.cli
import src.fs
import src.module as tsmod
import src.program
import sync

fn test_w60_pretty_cli_no_emit_releases_text_and_renders_diags() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w60_pretty_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(os.join_path(tmp, 'src')) or { panic(err) }

	clean_p := os.join_path(tmp, 'src', 'clean.ts')
	err_p := os.join_path(tmp, 'src', 'err.ts')
	parse_err_p := os.join_path(tmp, 'src', 'bad.ts')
	dir_p := os.join_path(tmp, 'src', 'dir.ts')

	os.write_file(clean_p, 'export const ok: number = 123;\n') or { panic(err) }
	os.write_file(err_p, 'import { ok } from "./clean";\nexport const bad: number = "oops" + ok;\n') or {
		panic(err)
	}
	os.write_file(parse_err_p, 'export const broken = ;\n') or { panic(err) }
	os.write_file(dir_p, '// @ts-expect-error expected\nexport const suppressed: number = "ok";\n') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'tsconfig.json'), '{"compilerOptions":{"target":"es2022","module":"commonjs","strict":true,"noEmit":true,"pretty":true,"noLib":true,"skipLibCheck":true},"include":["src"]}\n') or {
		panic(err)
	}

	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	vfs := fs.VFS(sc)
	mut prog := program.create_program(program.ProgramOptions{
		root_names:                   [clean_p, err_p, dir_p]
		options:                      tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			pretty:         .ts_true
			skip_lib_check: .ts_true
			strict:         .ts_true
		}
		fsys:                         vfs
		sharded_fs_cache:             sc
		current_dir:                  tmp
		release_no_emit_text_for_cli: true
	})
	defer {
		prog.free()
	}

	for sf in prog.files {
		if sf.file_name == clean_p || sf.file_name == err_p {
			assert sf.text == ''
			assert sf.source_len() > 0
		} else if sf.file_name == dir_p {
			assert sf.text != ''
		}
	}
	diags := prog.check_and_emit(true)
	assert diags.len == 1
	assert diags[0].code == 2322

	mut prog_bad := program.create_program(program.ProgramOptions{
		root_names:                   [parse_err_p]
		options:                      tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			pretty:         .ts_true
			skip_lib_check: .ts_true
			strict:         .ts_true
		}
		fsys:                         vfs
		sharded_fs_cache:             sc
		current_dir:                  tmp
		release_no_emit_text_for_cli: true
	})
	defer {
		prog_bad.free()
	}
	assert prog_bad.files.len == 1
	assert prog_bad.files[0].text != ''
	bad_diags := prog_bad.check_and_emit(true)
	assert bad_diags.len >= 1
	assert bad_diags[0].code == 1109

	mut out_buf := []string{}
	mut out_ref := &out_buf
	io := cli.CliIo{
		out_fn:    fn [mut out_ref] (s string) {
			out_ref << s
		}
		err_fn:    fn (s string) {}
		is_tty:    false
		exit_fast: false
	}
	rc := cli.run_with_io(['kestrel', '-p', os.join_path(tmp, 'tsconfig.json'), '--singleThreaded'],
		tmp, osfs, io)
	assert rc != 0
	joined := out_buf.join('')
	assert joined.contains('TS1109')
	assert joined.contains('export const broken = ;')

	os.write_file(parse_err_p, 'export const fixed = 1;\n') or { panic(err) }
	out_buf.clear()
	rc2 := cli.run_with_io(['kestrel', '-p', os.join_path(tmp, 'tsconfig.json'), '--singleThreaded'],
		tmp, osfs, io)
	assert rc2 != 0
	joined2 := out_buf.join('')
	assert joined2.contains('TS2322')
	assert joined2.contains('export const bad: number = "oops" + ok;')
}

fn test_w60_lazy_option_tables_concurrent_and_ta() {
	osfs := fs.new_os_fs()
	cli_res := tsmod.parse_command_line(['--strict', '--noEmit', 'a.ts'], osfs, '/tmp')
	assert cli_res.errors.len == 0
	assert cli_res.compiler_options.strict.is_true()
	assert cli_res.file_names == ['a.ts']

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for _ in 0 .. 4 {
		spawn fn [mut wg, osfs] () {
			defer {
				wg.done()
			}
			decls := tsmod.build_options_declarations()
			assert decls.len > 10
			bcmd := tsmod.parse_build_command_line(['-b', '--verbose', 'proj'], osfs,
				'/tmp')
			assert bcmd.errors.len == 0
			assert bcmd.build_options.verbose.is_true()
		}()
	}
	wg.wait()

	tmp := os.join_path(os.temp_dir(), 'kestrel_w60_ta_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(tmp) or { panic(err) }
	os.write_file(os.join_path(tmp, 'a.ts'), 'export const x = 1;\n') or { panic(err) }
	cfg_path := os.join_path(tmp, 'tsconfig.json')
	os.write_file(cfg_path, '{"typeAcquisition":{"enable":true,"unknownTaOpt":true},"include":["a.ts"]}\n') or {
		panic(err)
	}
	parsed := tsmod.parse_tsconfig(cfg_path, osfs, tmp, none, none)
	assert parsed.errors.len >= 1
	assert parsed.type_acquisition.enable.is_true()
}

fn test_w60_sharded_dir_cache_hash_reuse_and_deep_absent_parent() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w60_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	sub := os.join_path(tmp, 'pkg', 'sub')
	os.mkdir_all(sub) or { panic(err) }
	os.write_file(os.join_path(sub, 'alpha.ts'), 'export const a = 1;\n') or { panic(err) }
	os.write_file(os.join_path(sub, 'beta.ts'), 'export const b = 2;\n') or { panic(err) }

	osfs := fs.new_os_fs_with_case(true)
	mut sdc := program.new_sharded_dir_cache(osfs)
	defer {
		sdc.free()
	}

	e1 := sdc.get_accessible_entries(sub)
	assert e1.files == ['alpha.ts', 'beta.ts']
	e2 := sdc.get_accessible_entries(sub)
	assert e2.files == e1.files

	assert sdc.file_exists(os.join_path(sub, 'alpha.ts'))
	assert !sdc.file_exists(os.join_path(sub, 'missing', 'a', 'b', 'c', 'package.json'))
	assert !sdc.directory_exists(os.join_path(sub, 'missing', 'a', 'b', 'node_modules'))
	assert !sdc.file_exists(os.join_path(sub, 'missing', 'a', 'b', 'c', 'index.ts'))
}
