module cli

import diag
import fs
import module as tsmod
import os
import program

fn test_extended_diagnostics_table_exact_alignment() {
	stats := program.ProgramStatistics{
		files:             91
		lines:             58774
		identifiers:       49870
		symbols:           59387
		types:             34675
		instantiations:    33953
		memory_used_bytes: 59443 * 1024 + 1000
		memory_allocs:     271214
		config_time_ns:    4_400_000
		parse_time_ns:     76_600_000
		bind_time_ns:      41_200_000
		check_time_ns:     386_700_000
		emit_time_ns:      200_000
		total_time_ns:     514_300_000
	}
	rendered := format_statistics(&stats)
	expected := 'Files:              91\n' + 'Lines:           58774\n' +
		'Identifiers:     49870\n' + 'Symbols:         59387\n' + 'Types:           34675\n' +
		'Instantiations:  33953\n' + 'Memory used:    59443K\n' + 'Memory allocs:  271214\n' +
		'Config time:    0.004s\n' + 'Parse time:     0.077s\n' + 'Bind time:      0.041s\n' +
		'Check time:     0.387s\n' + 'Emit time:      0.000s\n' + 'Total time:     0.514s\n'
	assert rendered == expected
}

fn test_aggregate_diagnostics_table() {
	stats := program.ProgramStatistics{
		is_aggregate:      true
		projects_in_scope: 3
		projects_built:    2
		timestamp_updates: 0
		files:             12
		lines:             340
		identifiers:       210
		symbols:           95
		types:             42
		instantiations:    5
		memory_used_bytes: 2048 * 1024
		memory_allocs:     500
		parse_time_ns:     12_000_000
		total_time_ns:     25_000_000
	}
	rendered := format_statistics(&stats)
	assert rendered.contains('Projects in scope:             3\n')
	assert rendered.contains('Projects built:                2\n')
	assert rendered.contains('Timestamps only updates:       0\n')
	assert rendered.contains('Aggregate Files:              12\n')
	assert rendered.contains('Aggregate Lines:             340\n')
	assert rendered.contains('Aggregate Total time:     0.025s\n')
}

struct TestOutBuf {
mut:
	text string
}

fn test_cli_version_help_init_show_config_and_stubs() {
	tmp := fs.normalize_path(os.join_path(os.temp_dir(), 'kestrel_cli_unit_${os.getpid()}'))
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	fsys := fs.new_os_fs()

	// --version
	mut out_v := &TestOutBuf{}
	io_v := CliIo{
		out_fn: fn [mut out_v] (s string) {
			out_v.text += s
		}
		err_fn: fn (s string) {}
		is_tty: false
	}
	code_ver := run_with_io(['kestrel', '--version'], tmp, fsys, io_v)
	assert code_ver == 0
	assert out_v.text.contains('Version 7.2.0-kestrel')

	// --lsp without --stdio/--pipe returns exit code 3; --api with unknown callback returns exit code 3
	mut err_lsp := &TestOutBuf{}
	assert run_with_io(['kestrel', '--lsp'], tmp, fsys, CliIo{
		out_fn: fn (s string) {}
		err_fn: fn [mut err_lsp] (s string) {
			err_lsp.text += s
		}
	}) == 3
	assert err_lsp.text.contains('--stdio')
	assert run_with_io(['kestrel', '--api', '--callbacks', 'bogus'], tmp, fsys, CliIo{
		out_fn: fn (s string) {}
		err_fn: fn (s string) {}
	}) == 3
	assert run_with_io(['kestrel', '--lsp', '--api'], tmp, fsys, CliIo{
		out_fn: fn (s string) {}
		err_fn: fn (s string) {}
	}) == 3

	// --init creates tsconfig.json
	code_init := run_with_io(['kestrel', '--init'], tmp, fsys, CliIo{
		out_fn: fn (s string) {}
		err_fn: fn (s string) {}
	})
	assert code_init == 0
	assert os.exists(fs.combine_paths(tmp, 'tsconfig.json'))

	// -b not as first argument produces TS6369 (exit 1)
	mut out_bad_b := &TestOutBuf{}
	code_bad_b := run_with_io(['kestrel', '--noEmit', '-b'], tmp, fsys, CliIo{
		out_fn: fn [mut out_bad_b] (s string) {
			out_bad_b.text += s
		}
		err_fn: fn (s string) {}
	})
	assert code_bad_b == 1
	assert out_bad_b.text.contains('TS6369')

	// Wave 56: verify --init extra options formatting & exit_fast diagnostic buffer reuse
	mut init_opts := tsmod.CompilerOptions{
		target:             .es2022
		module:             .nodenext
		strict:             .ts_true
		no_emit:            .ts_true
		no_implicit_any:    .ts_false
		ts_build_info_file: fs.combine_paths(tmp, 'build.tsbuildinfo')
	}
	init_txt := generate_tsconfig_text(&init_opts, tmp)
	assert init_txt.contains('"target": "es2022"')
	assert init_txt.contains('"strict": true')
	assert init_txt.contains('\n\n    "noEmit": true,')
	assert init_txt.contains('"noImplicitAny": false,')
	assert init_txt.contains('"tsBuildInfoFile": "./build.tsbuildinfo",')

	mut fast_diags := []diag.Diagnostic{cap: 1500}
	for i in 0 .. 1500 {
		fast_diags << diag.Diagnostic{
			code:     2322
			category: .error
			message:  'Diagnostic message ${i} padded to exceed diagnostic flush threshold reliably across chunks.'
		}
	}
	mut chunks := []string{}
	mut capture := &chunks
	print_diagnostics(fast_diags, unsafe { nil }, tmp, fsys, false, CliIo{
		exit_fast: true
		out_fn:    fn [mut capture] (s string) {
			capture << s.clone()
		}
		err_fn:    fn (s string) {}
	})
	assert chunks.len >= 2
	joined := chunks.join('')
	assert joined.contains('Diagnostic message 0 ')
	assert joined.contains('Diagnostic message 1499 ')
}
