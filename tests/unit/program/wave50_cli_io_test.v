module program_unit_test

import os
import src.diag
import src.fs
import src.mem
import src.module as tsmod
import src.program

fn test_wave50_linemap_non_ascii_bounds_and_formatter() {
	// File with UTF-8 copyright/comment ONLY on line 1 (0-based), pure ASCII on lines 0, 2, 3
	src := '// header\n// Copyright © 2026\nconst a: number = "bad";\nconst b: number = "bad2";\n'
	lm := diag.new_line_map(src)
	assert !lm.is_ascii
	assert lm.has_non_ascii_bounds
	assert lm.first_non_ascii_line == 1
	assert lm.last_non_ascii_line == 1
	assert lm.is_line_known_ascii(0)
	assert !lm.is_line_known_ascii(1)
	assert lm.is_line_known_ascii(2)
	assert lm.is_line_known_ascii(3)

	t2322 := diag.diagnostic_by_code(2322) or { panic('missing TS2322') }
	// Error on line 2 (`const a: ...`), formatted with empty `text` uses UTF-8 fast column (exact!)
	line2_start := int(lm.line_starts[2])
	d_line2 := diag.new_diagnostic(mem.FileId(1), '/proj/app.ts', i32(line2_start + 6),
		1, t2322, 'string', 'number')
	plain_no_text := diag.format_diagnostic(d_line2, '', &lm, diag.FormatOptions{
		pretty:            false
		current_directory: '/proj'
	})
	plain_with_text := diag.format_diagnostic(d_line2, src, &lm, diag.FormatOptions{
		pretty:            false
		current_directory: '/proj'
	})
	assert plain_no_text == plain_with_text
	assert plain_no_text.starts_with('app.ts(3,7): error TS2322:')

	// Pure ASCII file keeps has_non_ascii_bounds == false and is_line_known_ascii true
	asc_lm := diag.new_line_map('let x = 1;\nlet y = 2;\n')
	assert asc_lm.is_ascii
	assert !asc_lm.has_non_ascii_bounds
	assert asc_lm.is_line_known_ascii(0)
	assert asc_lm.is_line_known_ascii(1)
}

fn test_wave50_read_os_file_direct_and_large_program_diags() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w50_unit_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(tmp) or { panic(err) }

	small_p := os.join_path(tmp, 'small.txt')
	os.write_file(small_p, '\xEF\xBB\xBFhello_w50') or { panic(err) }
	big_p := os.join_path(tmp, 'big_160kb.ts')
	// > 131072 bytes exercises read_os_source_slow_fd path too
	big_src := '// UTF-8 note: —\n' + 'const k = 1;\n'.repeat(12500) +
		'const bad: number = "err";\n'
	os.write_file(big_p, big_src) or { panic(err) }
	na_p := os.join_path(tmp, 'utf8_line.ts')
	na_src := 'const s = "😀"; const x: number = "oops";\n'
	os.write_file(na_p, na_src) or { panic(err) }

	assert (program.read_os_file_direct(small_p) or { '' }) == 'hello_w50'
	assert (program.read_os_file_direct(big_p) or { '' }) == big_src
	assert program.read_os_file_direct(tmp) == none
	assert program.read_os_file_direct(os.join_path(tmp, 'missing.ts')) == none

	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	vfs := fs.VFS(sc)
	mut opts := tsmod.CompilerOptions{
		no_emit: .ts_true
		strict:  .ts_true
	}
	mut prog := program.create_program(program.ProgramOptions{
		root_names:       [big_p, na_p]
		options:          opts
		fsys:             vfs
		sharded_fs_cache: sc
		current_dir:      tmp
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(true)
	assert diags.len >= 2
	// Verify UTF-16 column on na_src ('😀' = 4 bytes, 2 UTF-16 units)
	mut saw_big := false
	mut saw_na := false
	for d in diags {
		if d.file_name == big_p {
			saw_big = true
			sf := prog.files[int(d.file_id) - 1]
			line, col := sf.line_map.line_and_utf8_column(int(d.start))
			assert sf.line_map.is_line_known_ascii(line)
			assert col == 6
		} else if d.file_name == na_p {
			saw_na = true
			sf := prog.files[int(d.file_id) - 1]
			line, col := sf.line_map.line_and_utf16_column(na_src, int(d.start))
			assert !sf.line_map.is_line_known_ascii(line)
			// 'const s = "' (11) + '😀' (2) + '"; const ' (9) = 22
			assert col == 22
		}
	}
	assert saw_big && saw_na
}
