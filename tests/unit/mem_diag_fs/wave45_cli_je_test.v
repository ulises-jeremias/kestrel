module mem_diag_fs

import os
import src.cli
import src.diag
import src.fs
import src.mem
import strings

fn test_wave45_diag_ascii_empty_text_formatting_and_cli_chunked_output() {
	// 1. Verify append_formatted_diagnostic formats exact (line, col) when text == '' && lm.is_ascii
	sample := 'const a = 1;\nconst b: number = "bad";\n'
	lm := diag.new_line_map(sample)
	assert lm.is_ascii
	d := diag.Diagnostic{
		file_name: '/proj/src/a.ts'
		start:     19
		length:    1
		code:      2322
		category:  .error
		message:   "Type 'string' is not assignable to type 'number'."
	}
	opts := diag.FormatOptions{
		pretty:                        false
		current_directory:             '/proj'
		use_case_sensitive_file_names: true
	}
	with_txt := diag.format_diagnostic(d, sample, &lm, opts)
	mut sb_no_txt := strings.new_builder(128)
	diag.append_formatted_diagnostic(mut sb_no_txt, d, '', &lm, opts)
	without_txt := unsafe { sb_no_txt.str_and_free() }
	assert with_txt == without_txt
	assert without_txt.starts_with('src/a.ts(2,7): error TS2322:')

	// 2. Verify cli.run_with_io chunked (>32KB) diagnostic buffering + --pretty false parity
	tmp := os.join_path(os.temp_dir(), 'kestrel_w45_cli_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut lines := []string{cap: 500}
	for i in 0 .. 450 {
		lines << 'const v${i}: number = "bad_${i}";'
	}
	ts_file := os.join_path(tmp, 'many.ts')
	os.write_file(ts_file, lines.join('\n')) or { panic(err) }

	mut chunks := []string{}
	chunks_ptr := voidptr(&chunks)
	fsys := fs.new_os_fs()
	rc := cli.run_with_io(['kestrel', '--noEmit', '--pretty', 'false', ts_file], tmp, fsys,
		cli.CliIo{
			out_fn: fn [chunks_ptr] (s string) {
				mut arr := unsafe { &[]string(chunks_ptr) }
				arr << s
			}
			err_fn: fn (s string) {}
			is_tty: false
		})
	assert rc == 2
	joined := chunks.join('')
	assert joined.len > 32768
	assert chunks.len >= 2
	assert joined.contains('many.ts(1,7): error TS2322:')
	assert joined.contains('many.ts(450,7): error TS2322:')
}

fn test_wave45_jemalloc_decay_atom_lockfree_and_flatmap_inline_init() {
	_ = mem.configure_allocator_decay(500, 0)
	_ = mem.configure_allocator_decay(100, 0)
	_ = mem.purge_allocator_pages()

	// Preseeded + dynamic AtomTable multi-threaded intern/lookup
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	worker := fn (tid int, a_ptr voidptr) {
		mut at := unsafe { &mem.AtomTable(a_ptr) }
		for i in 0 .. 600 {
			wk := mem.well_known_atom_text(mem.AtomId((i % mem.well_known_atom_count()) + 1))
			wid := at.intern(wk)
			assert at.text_view(wid) == wk

			name := 'atom_w45_${tid}_${i}'
			did := at.intern(name)
			assert at.equals_str(did, name)
			assert at.text_view(did) == name
		}
	}
	mut threads := []thread{}
	for t in 0 .. 4 {
		threads << spawn worker(t, voidptr(atoms))
	}
	for th in threads {
		th.wait()
	}
	assert atoms.count() == mem.well_known_atom_count() + 4 * 600

	// Exercise inline u64 zero/empty-fill at cap = 64, 128, 256, 512
	for cap in [32, 64, 128, 256] {
		mut fm := mem.new_flat_map_u64[u32](cap)
		mut sm := mem.new_swiss_map_u64[u32](cap)
		for i in u64(1) .. u64(cap + 1) {
			fm.set(i * 101, u32(i))
			sm.set(i * 101, u32(i))
		}
		for i in u64(1) .. u64(cap + 1) {
			assert (fm.get(i * 101) or { u32(0) }) == u32(i)
			assert (sm.get(i * 101) or { u32(0) }) == u32(i)
		}
		fm.free()
		sm.free()
	}
}
