module program_unit_test

import os
import src.cli
import src.diag
import src.fs
import src.module as tsmod
import src.program
import strings

fn test_wave51_extended_diagnostics_large_output_and_empty_line_map_intact() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w51_extdiag_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(tmp) or { panic(err) }

	// Generate >= 80 KB of diagnostic output across multiple files (with non-ASCII
	// lines so print_diagnostics reads files and manages last_lm_owned/last_txt_owned)
	// plus an invalid tsconfig diagnostic to exercise !found_sf as well.
	os.write_file(os.join_path(tmp, 'tsconfig.json'), '{"compilerOptions":{"noEmit":true,"strict":true,"skipLibCheck":true,"extendedDiagnostics":true}}') or {
		panic(err)
	}
	mut lines_a := strings.new_builder(64000)
	mut lines_b := strings.new_builder(64000)
	for i in 0 .. 700 {
		lines_a.write_string('const a_${i}: number = "err_😀_${i}";\n')
		lines_b.write_string('const b_${i}: string = ${i};\n')
	}
	os.write_file(os.join_path(tmp, 'a.ts'), unsafe { lines_a.str_and_free() }) or { panic(err) }
	os.write_file(os.join_path(tmp, 'b.ts'), unsafe { lines_b.str_and_free() }) or { panic(err) }

	mut out_buf := strings.new_builder(131072)
	mut err_buf := strings.new_builder(1024)
	mut out_ptr := &out_buf
	mut err_ptr := &err_buf
	osfs := fs.new_os_fs_with_case(true)
	io := cli.CliIo{
		out_fn: fn [mut out_ptr] (s string) {
			out_ptr.write_string(s)
		}
		err_fn: fn [mut err_ptr] (s string) {
			err_ptr.write_string(s)
		}
		is_tty: false
	}
	rc := cli.run_with_io(['kestrel', '-p', tmp, '--noEmit', '--fast', '--extendedDiagnostics'],
		tmp, osfs, io)
	out_str := unsafe { out_buf.str_and_free() }
	err_str := unsafe { err_buf.str_and_free() }

	assert rc == int(diag.ExitStatus.diagnostics_outputs_emitted)
	assert err_str == ''
	assert out_str.len >= 80 * 1024
	assert out_str.contains('Files:')
	assert out_str.contains('Total time:')
	assert diag.empty_line_map.line_starts.len == 1
	assert diag.empty_line_map.line_starts[0] == 0
}

fn test_wave51_borrowed_dts_skip_lib_check_and_package_json_probe() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w51_dts_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	nm_pkg := os.join_path(tmp, 'node_modules', 'w51pkg')
	os.mkdir_all(nm_pkg) or { panic(err) }
	os.write_file(os.join_path(nm_pkg, 'package.json'), '{"name":"w51pkg","version":"1.0.0","types":"./index.d.ts"}') or {
		panic(err)
	}
	// Regular .d.ts (borrowed & released with zero text copy)
	os.write_file(os.join_path(nm_pkg, 'index.d.ts'), '\xEF\xBB\xBFexport interface W51Value { ok: boolean; }\nexport const w51Val: W51Value;\n') or {
		panic(err)
	}
	// Ambient/global .d.ts (borrowed then materialized because of declare global / declare module)
	os.write_file(os.join_path(tmp, 'global.d.ts'), 'export {};\ndeclare global { interface W51Global { tag: string; } }\n') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'ambient.d.ts'), 'declare module "w51-ambient" { export const k: number; }\n') or {
		panic(err)
	}
	main_ts := os.join_path(tmp, 'main.ts')
	os.write_file(main_ts, 'import { w51Val } from "w51pkg";\nimport { k } from "w51-ambient";\nconst g: W51Global = { tag: w51Val.ok ? "a" : "b" };\nexport const out = k + g.tag.length;\n') or {
		panic(err)
	}

	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	vfs := fs.VFS(sc)

	// package.json probe fast-path returns exact existence without missing files or false positives
	assert vfs.file_exists(os.join_path(nm_pkg, 'package.json'))
	assert !vfs.file_exists(os.join_path(tmp, 'package.json'))

	mut opts := tsmod.CompilerOptions{
		no_emit:           .ts_true
		strict:            .ts_true
		skip_lib_check:    .ts_true
		module:            .node16
		module_resolution: .node16
	}
	mut prog := program.create_program(program.ProgramOptions{
		root_names:       [os.join_path(tmp, 'global.d.ts'), os.join_path(tmp, 'ambient.d.ts'),
			main_ts]
		options:          opts
		fsys:             vfs
		sharded_fs_cache: sc
		current_dir:      tmp
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(true)
	assert diags.len == 0, if diags.len > 0 { '${diags[0].code}: ${diags[0].message}' } else { '' }
}
