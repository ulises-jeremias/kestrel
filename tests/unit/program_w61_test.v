module main

import os
import src.cli
import src.fs
import src.module as tsmod
import src.program

fn test_w61_wildcard_stem_collision_priority_and_interleaved_files() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w61_glob_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	sub := os.join_path(tmp, 'src')
	os.mkdir_all(sub) or { panic(err) }
	// Interleaved stem collisions (.d.ts, .test.ts, .ts, .tsx) + long names (>24 chars)
	os.write_file(os.join_path(sub, 'alpha.d.ts'), 'export declare const a: number;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(sub, 'alpha.test.ts'), 'export const t = 1;\n') or { panic(err) }
	os.write_file(os.join_path(sub, 'alpha.ts'), 'export const a = 1;\n') or { panic(err) }
	os.write_file(os.join_path(sub, 'alpha.tsx'), 'export const ax = 1;\n') or { panic(err) }
	os.write_file(os.join_path(sub, 'very_long_component_filename_over_24.ts'), 'export const long1 = 1;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(sub, 'very_long_component_filename_over_24.d.ts'), 'export declare const long1: number;\n') or {
		panic(err)
	}
	cfg_path := os.join_path(tmp, 'tsconfig.json')
	os.write_file(cfg_path, '{"compilerOptions":{"target":"es2022","module":"commonjs","jsx":"react","noEmit":true},"include":["src"]}\n') or {
		panic(err)
	}

	osfs := fs.new_os_fs_with_case(true)
	mut sdc := program.new_sharded_dir_cache(osfs)
	defer {
		sdc.free()
	}
	parsed_os := tsmod.parse_tsconfig(cfg_path, osfs, tmp, none, none)
	parsed_sdc := tsmod.parse_tsconfig(cfg_path, sdc, tmp, none, none)
	assert parsed_os.file_names == parsed_sdc.file_names
	assert parsed_os.file_names.any(it.ends_with('/alpha.ts'))
	assert parsed_os.file_names.any(it.ends_with('/alpha.test.ts'))
	assert !parsed_os.file_names.any(it.ends_with('/alpha.d.ts'))
	assert !parsed_os.file_names.any(it.ends_with('/alpha.tsx'))
	assert parsed_os.file_names.any(it.ends_with('/very_long_component_filename_over_24.ts'))
	assert !parsed_os.file_names.any(it.ends_with('/very_long_component_filename_over_24.d.ts'))
}

fn test_w61_skip_teardown_and_cli_exit_fast_diag_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w61_skip_td_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(tmp) or { panic(err) }
	p_err := os.join_path(tmp, 'err.ts')
	os.write_file(p_err, 'export const bad: number = "not_a_number";\n') or { panic(err) }
	cfg_path := os.join_path(tmp, 'tsconfig.json')
	os.write_file(cfg_path, '{"compilerOptions":{"target":"es2022","module":"commonjs","strict":true,"noEmit":true,"noLib":true,"skipLibCheck":true},"include":["*.ts"]}\n') or {
		panic(err)
	}

	osfs := fs.new_os_fs_with_case(true)
	mut out_full := []string{}
	mut out_full_ref := &out_full
	rc_full := cli.run_with_io(['kestrel', '-p', cfg_path, '--pretty', 'false'], tmp,
		osfs, cli.CliIo{
			out_fn:    fn [mut out_full_ref] (s string) {
				out_full_ref << s
			}
			err_fn:    fn (s string) {}
			is_tty:    false
			exit_fast: false
		})
	assert rc_full != 0

	mut prog := program.create_program(program.ProgramOptions{
		root_names:    [p_err]
		options:       tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			strict:         .ts_true
		}
		fsys:          osfs
		current_dir:   tmp
		skip_teardown: false
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(true)
	assert diags.len == 1
	assert diags[0].code == 2322
	assert out_full.join('').contains('TS2322')
}
