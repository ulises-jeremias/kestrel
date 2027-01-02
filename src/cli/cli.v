module cli

import diag
import fs
import lsp
import mem
import module as tsmod
import os
import program
import strings
import time

#include "@VMODROOT/src/cli/san_detect.h"

fn C.fwrite(ptr voidptr, size uint, nmemb uint, stream voidptr) uint
fn C.kestrel_is_sanitizer_build() int

pub struct CliIo {
pub mut:
	out_fn    fn (string) = default_stdout_write
	err_fn    fn (string) = default_stderr_write
	is_tty    bool        = os.is_atty(1) > 0
	exit_fast bool
}

fn default_stdout_write(s string) {
	if s.len > 0 {
		unsafe {
			C.fwrite(s.str, 1, uint(s.len), C.stdout)
		}
	}
}

fn default_stderr_write(s string) {
	eprint(s)
}

fn (io &CliIo) write_out(s string) {
	f := io.out_fn
	f(s)
}

fn (io &CliIo) write_err(s string) {
	f := io.err_fn
	f(s)
}

// run executes the Kestrel `tsc` CLI with OS arguments and current working directory.
pub fn run(args []string) int {
	cur_dir := fs.normalize_path(os.getwd())
	fsys := fs.new_os_fs()
	io := CliIo{
		exit_fast: true
	}
	return run_with_io(args, cur_dir, fsys, io)
}

// run_with_io executes the CLI with injectable working directory, VFS, and output callbacks.
pub fn run_with_io(args []string, current_dir string, fsys fs.VFS, io CliIo) int {
	install_sigxfsz_handler()
	t_cli_start := time.sys_mono_now()
	cur_dir := if current_dir != '' && current_dir[0] == `/` && !current_dir.contains('\\')
		&& !current_dir.contains('/./') && !current_dir.contains('/../')
		&& !(current_dir.len > 1 && current_dir[current_dir.len - 1] == `/`) {
		current_dir
	} else {
		fs.normalize_path(current_dir)
	}
	raw_args := if args.len > 1 { args[1..] } else { []string{} }

	// 1. Check --lsp and --api modes (M7 Language Server & Programmatic Compiler API)
	mut is_lsp := false
	mut is_api := false
	for a in raw_args {
		if a == '--lsp' || (a.len == 5 && a.to_lower() == '--lsp') {
			is_lsp = true
		} else if a == '--api' || (a.len == 5 && a.to_lower() == '--api') {
			is_api = true
		}
	}
	if is_lsp && is_api {
		io.write_err("kestrel: '--lsp' and '--api' cannot be used together.\n")
		return int(diag.ExitStatus.invalid_cli_or_unimplemented)
	}
	if is_lsp {
		return run_lsp_cli(raw_args, cur_dir, io)
	}
	if is_api {
		return run_api_cli(raw_args, cur_dir, io)
	}

	// 2. Check -b / --build as first command-line argument (matching TS7 execute/tsc.go)
	if raw_args.len > 0 && is_build_flag(raw_args[0]) {
		return run_build_cli(raw_args, cur_dir, fsys, io)
	}

	// 3. Parse standard tsc CLI options
	parsed_cli := tsmod.parse_command_line(raw_args, fsys, cur_dir)
	opts := parsed_cli.compiler_options
	pretty := should_be_pretty(&opts, io.is_tty)

	if opts.locale != '' && !is_valid_bcp47_locale(opts.locale) {
		d := diag.new_diagnostic_by_code(0, '', 0, 0, 6048, 'en', 'ja-jp')
		print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
		return int(diag.ExitStatus.diagnostics_outputs_skipped)
	}
	cat := try_load_locale(opts.locale, cur_dir)

	if parsed_cli.errors.len > 0 {
		print_diagnostics(parsed_cli.errors, unsafe { nil }, cur_dir, fsys, pretty, io)
		return int(diag.ExitStatus.diagnostics_outputs_skipped)
	}

	if opts.init.is_true() {
		msg, err_diag, init_code := write_init_tsconfig(&opts, fsys, cur_dir)
		if d := err_diag {
			print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
			return init_code
		}
		io.write_out(msg)
		return init_code
	}

	if opts.version.is_true() {
		io.write_out(format_version_string(cat))
		return int(diag.ExitStatus.success)
	}

	if opts.help.is_true() || opts.all.is_true() {
		io.write_out(format_help_string(opts.all.is_true(), false, cat))
		return int(diag.ExitStatus.success)
	}

	if opts.watch.is_true() && opts.list_files_only.is_true() {
		d := diag.new_diagnostic_by_code(0, '', 0, 0, 6370, 'watch', 'listFilesOnly')
		print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
		return int(diag.ExitStatus.diagnostics_outputs_skipped)
	}

	mut sharded_fs := program.new_sharded_dir_cache(fsys)
	cached_fs := fs.VFS(sharded_fs)
	mut sharded_fs_owned := true
	defer {
		if sharded_fs_owned && !io.exit_fast {
			sharded_fs.free()
		}
	}

	// 4. Resolve config file (tsconfig.json) or positional files
	mut config_file_name := ''
	if opts.project != '' {
		if parsed_cli.file_names.len > 0 {
			d := diag.new_diagnostic_by_code(0, '', 0, 0, 5042)
			print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
			return int(diag.ExitStatus.diagnostics_outputs_skipped)
		}
		proj_path := fs.normalize_path(fs.get_normalized_absolute_path(opts.project, cur_dir))
		if cached_fs.directory_exists(proj_path) {
			config_file_name = fs.combine_paths(proj_path, 'tsconfig.json')
			if cached_fs.directory_exists(config_file_name) || !cached_fs.file_exists(config_file_name) {
				d := diag.new_diagnostic_by_code(0, '', 0, 0, 5081, config_file_name)
				print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
				return int(diag.ExitStatus.diagnostics_outputs_skipped)
			}
		} else {
			config_file_name = proj_path
			if !cached_fs.file_exists(config_file_name) {
				d := diag.new_diagnostic_by_code(0, '', 0, 0, 5058, proj_path)
				print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
				return int(diag.ExitStatus.diagnostics_outputs_skipped)
			}
		}
	} else if !opts.ignore_config.is_true() || parsed_cli.file_names.len == 0 {
		found_cfg := find_config_file(cur_dir, cached_fs, 'tsconfig.json')
		if parsed_cli.file_names.len > 0 {
			if found_cfg != '' {
				d := diag.new_diagnostic_by_code(0, '', 0, 0, 5112)
				print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
				return int(diag.ExitStatus.diagnostics_outputs_skipped)
			}
		} else if found_cfg == '' {
			if opts.show_config.is_true() {
				d := diag.new_diagnostic_by_code(0, '', 0, 0, 5081, cur_dir)
				print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
			} else {
				io.write_out(format_version_string(cat))
				io.write_out(format_help_string(false, false, cat))
			}
			return int(diag.ExitStatus.diagnostics_outputs_skipped)
		} else {
			config_file_name = found_cfg
		}
	}

	mut config_time_ns := u64(0)
	mut effective_opts := tsmod.CompilerOptions{}
	mut root_files := []string{}
	mut config_errors := []diag.Diagnostic{}
	mut parsed_cfg := tsmod.ParsedCommandLine{}

	if config_file_name != '' {
		t_cfg0 := time.sys_mono_now()
		ext_cache := tsmod.new_extended_config_cache()
		parsed_cfg = tsmod.parse_tsconfig_ex(config_file_name, cached_fs, cur_dir, opts,
			ext_cache, tsmod.DirEntriesHook{
				ctx:          voidptr(sharded_fs)
				get_unsorted: program.vfs_unsorted_entries_hook
			})
		config_time_ns = time.sys_mono_now() - t_cfg0
		effective_opts = parsed_cfg.compiler_options
		if !opts.list_files_only.is_unknown() {
			effective_opts.list_files_only = opts.list_files_only
		}
		if opts.show_config.is_true() {
			root_files = parsed_cfg.file_names.clone()
			config_errors = parsed_cfg.errors.clone()
		} else {
			root_files = parsed_cfg.file_names
			config_errors = parsed_cfg.errors
		}
		if config_errors.len > 0 {
			enrich_config_diagnostic_spans(config_file_name, cached_fs, mut config_errors)
			diag.sort_diagnostics(mut config_errors, map[u32]int{})
		}
	} else {
		effective_opts = opts.clone()
		root_files = parsed_cli.file_names.clone()
		parsed_cfg = tsmod.ParsedCommandLine{
			compiler_options: effective_opts
			file_names:       root_files
		}
	}

	eff_pretty := should_be_pretty(&effective_opts, io.is_tty)

	if opts.show_config.is_true() {
		if config_errors.len > 0 {
			print_diagnostics(config_errors, unsafe { nil }, cur_dir, fsys, eff_pretty, io)
			return int(diag.ExitStatus.diagnostics_outputs_emitted)
		}
		io.write_out(format_show_config(&parsed_cfg, cur_dir))
		return int(diag.ExitStatus.success)
	}

	if config_errors.len > 0 && (has_fatal_config_error(config_errors) || root_files.len == 0) {
		print_diagnostics(config_errors, unsafe { nil }, cur_dir, fsys, eff_pretty, io)
		return int(diag.ExitStatus.diagnostics_outputs_emitted)
	}

	// 5. Watch mode
	if effective_opts.watch.is_true() {
		_ = mem.configure_allocator_decay_if_unset(200, 0)
		mut cancel := unsafe { cli_watch_cancel }
		cancel.reset()
		mut ws := program.new_watch_session(program.WatchSessionConfig{
			is_build_mode:    false
			config_file_name: config_file_name
			root_names:       root_files
			compiler_options: effective_opts
			watch_options:    parsed_cli.watch_options
			fsys:             fsys
			current_dir:      cur_dir
			cancel:           cancel
			pretty:           eff_pretty
			write_out:        io.out_fn
		})
		install_watch_cancel_signals()
		ws.run_loop()
		return int(diag.ExitStatus.success)
	}

	// 6. Standard single compilation
	t_cp0 := time.sys_mono_now()
	can_skip_teardown := io.exit_fast && effective_opts.no_emit.is_true()
		&& !effective_opts.watch.is_true() && C.kestrel_is_sanitizer_build() == 0
		&& os.getenv('KESTREL_TRACE_MEM') != '1' && os.getenv('KESTREL_STRICT_FREE') != '1'
	mut lib_cache := new_cli_lib_cache()
	lib_cache.keep_in_memory = false
	mut prog := program.create_program(program.ProgramOptions{
		root_names:                      root_files
		literal_file_names_len:          if config_file_name != '' {
			parsed_cfg.literal_file_names_len
		} else {
			-1
		}
		options:                         effective_opts
		fsys:                            cached_fs
		sharded_fs_cache:                sharded_fs
		current_dir:                     cur_dir
		lib_cache:                       lib_cache
		config_diagnostics:              config_errors
		config_time_ns:                  config_time_ns
		explain_files:                   effective_opts.explain_files.is_true()
		project_references:              parsed_cfg.project_references
		release_non_pretty_no_emit_text: !effective_opts.pretty.is_true()
			&& effective_opts.no_emit.is_true()
		release_no_emit_text_for_cli:    effective_opts.no_emit.is_true() && fsys is fs.OsFS
		skip_teardown:                   can_skip_teardown
	})
	t_lc0 := time.sys_mono_now()
	if !effective_opts.list_files_only.is_true() {
		sharded_fs.clear()
	}
	t_ce0 := time.sys_mono_now()
	diags := prog.check_and_emit(true)
	t_ce1 := time.sys_mono_now()

	if effective_opts.trace_resolution.is_true() && prog.trace_lines.len > 0 {
		mut tsb := strings.new_builder(prog.trace_lines.len * 64)
		for tl in prog.trace_lines {
			tsb.write_string(tl)
			tsb.write_u8(`\n`)
		}
		io.write_out(unsafe { tsb.str_and_free() })
	}

	print_diagnostics(diags, prog, cur_dir, fsys, eff_pretty, io)
	if eff_pretty {
		summary := format_pretty_error_summary(diags, prog, cur_dir, fsys)
		if summary != '' {
			io.write_out(summary)
		}
	}
	t_pd1 := time.sys_mono_now()
	if os.getenv('KESTREL_TRACE_TIMINGS') == '1' {
		eprintln('[TRACE cli] pre_cp=${f64(t_cp0 - t_cli_start) / 1e6:.1f}ms create_prog=${f64(t_lc0 - t_cp0) / 1e6:.1f}ms lib_clear=${f64(t_ce0 - t_lc0) / 1e6:.1f}ms check_emit=${f64(t_ce1 - t_ce0) / 1e6:.1f}ms print_diags=${f64(t_pd1 - t_ce1) / 1e6:.1f}ms')
	}

	if effective_opts.list_emitted_files.is_true() && prog.emitted_files.len > 0 {
		mut sb := strings.new_builder(prog.emitted_files.len * 64)
		for ef in prog.emitted_files {
			sb.write_string('TSFILE: ')
			sb.write_string(ef.file_name)
			sb.write_u8(`\n`)
		}
		io.write_out(unsafe { sb.str_and_free() })
	}

	if (effective_opts.list_files.is_true() || effective_opts.list_files_only.is_true())
		&& prog.files.len > 0 {
		mut sb := strings.new_builder(prog.files.len * 80)
		for sf in prog.files {
			sb.write_string(sf.file_name)
			sb.write_u8(`\n`)
		}
		io.write_out(unsafe { sb.str_and_free() })
	}

	if effective_opts.explain_files.is_true() && prog.file_origins.len > 0 {
		mut sb := strings.new_builder(prog.file_origins.len * 96)
		for origin in prog.file_origins {
			sb.write_string(origin.file_name)
			sb.write_u8(`\n`)
			if origin.reason != '' {
				sb.write_string('  ')
				sb.write_string(origin.reason)
				sb.write_u8(`\n`)
			}
		}
		io.write_out(unsafe { sb.str_and_free() })
	}

	if effective_opts.diagnostics.is_true() || effective_opts.extended_diagnostics.is_true() {
		mut st := prog.stats
		st.total_time_ns = time.sys_mono_now() - t_cli_start
		io.write_out(format_statistics(&st))
	}

	mut status := diag.compute_exit_status(diags, prog.outputs_emitted)
	if config_errors.len > 0 && !opts.no_emit_on_error.is_true()
		&& status == .diagnostics_outputs_skipped {
		status = .diagnostics_outputs_emitted
	}
	if !io.exit_fast {
		prog.free()
		sharded_fs.free()
		sharded_fs_owned = false
	}
	return int(status)
}

@[noinline]
fn run_build_cli(raw_args []string, cur_dir string, fsys fs.VFS, io CliIo) int {
	t_cli_start := time.sys_mono_now()
	bcmd := tsmod.parse_build_command_line(raw_args, fsys, cur_dir)
	pretty := should_be_pretty(&bcmd.compiler_options, io.is_tty)
	if bcmd.compiler_options.locale != '' && !is_valid_bcp47_locale(bcmd.compiler_options.locale) {
		d := diag.new_diagnostic_by_code(0, '', 0, 0, 6048, 'en', 'ja-jp')
		print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
		return int(diag.ExitStatus.diagnostics_outputs_skipped)
	}
	cat := try_load_locale(bcmd.compiler_options.locale, cur_dir)

	if bcmd.errors.len > 0 {
		print_diagnostics(bcmd.errors, unsafe { nil }, cur_dir, fsys, pretty, io)
		return int(diag.ExitStatus.diagnostics_outputs_skipped)
	}

	if bcmd.compiler_options.version.is_true() {
		io.write_out(format_version_string(cat))
		return int(diag.ExitStatus.success)
	}

	if bcmd.compiler_options.help.is_true() {
		io.write_out(format_help_string(false, true, cat))
		return int(diag.ExitStatus.success)
	}

	if bcmd.compiler_options.watch.is_true() {
		_ = mem.configure_allocator_decay_if_unset(200, 0)
		mut cancel := unsafe { cli_watch_cancel }
		cancel.reset()
		mut ws := program.new_watch_session(program.WatchSessionConfig{
			is_build_mode:    true
			build_cmd:        bcmd
			compiler_options: bcmd.compiler_options
			watch_options:    bcmd.watch_options
			fsys:             fsys
			current_dir:      cur_dir
			cancel:           cancel
			pretty:           pretty
			write_out:        io.out_fn
		})
		install_watch_cancel_signals()
		ws.run_loop()
		return int(diag.ExitStatus.success)
	}

	res := program.run_build(program.BuildRunOptions{
		build_cmd:   bcmd
		fsys:        fsys
		current_dir: cur_dir
		lib_cache:   new_cli_lib_cache()
		log_fn:      fn [io] (msg string) {
			io.write_out('${msg}\n')
		}
	})

	print_diagnostics(res.diagnostics, unsafe { nil }, cur_dir, fsys, pretty, io)
	if pretty {
		summary := format_pretty_error_summary(res.diagnostics, unsafe { nil }, cur_dir,
			fsys)
		if summary != '' {
			io.write_out(summary)
		}
	}

	if bcmd.compiler_options.diagnostics.is_true()
		|| bcmd.compiler_options.extended_diagnostics.is_true() {
		mut st := res.statistics
		st.total_time_ns = time.sys_mono_now() - t_cli_start
		io.write_out(format_statistics(&st))
	}

	return int(res.status)
}

// is_build_flag returns true if `arg` is `-b`, `--b`, `-build`, or `--build`.
pub fn is_build_flag(arg string) bool {
	lower := arg.to_lower()
	return lower == '-b' || lower == '--b' || lower == '-build' || lower == '--build'
}

fn find_config_file(search_path string, fsys fs.VFS, config_name string) string {
	mut cur := fs.normalize_path(search_path)
	for {
		cand := fs.combine_paths(cur, config_name)
		if fsys.file_exists(cand) {
			return cand
		}
		parent := fs.get_directory_path(cur)
		if parent == cur || parent == '' {
			break
		}
		cur = parent
	}
	return ''
}

fn should_be_pretty(opts &tsmod.CompilerOptions, is_tty bool) bool {
	if !opts.pretty.is_unknown() {
		return opts.pretty.is_true()
	}
	force := os.getenv('FORCE_COLOR')
	if force != '' {
		return force == '1' || force == '2' || force == '3' || force == 'true'
	}
	if os.getenv('NO_COLOR') != '' {
		return false
	}
	if os.getenv('TERM') == 'dumb' {
		return false
	}
	return is_tty
}

@[noinline]
fn try_load_locale(locale_tag string, current_dir string) ?&diag.LocaleCatalog {
	if locale_tag == '' {
		return none
	}
	norm := diag.normalize_locale_tag(locale_tag)
	if norm == 'en' {
		return none
	}
	// Look for lib/loc beside executable or ancestors
	exe := os.executable()
	mut dirs := []string{}
	if exe != '' {
		ed := fs.normalize_path(os.dir(exe))
		dirs << fs.combine_paths(ed, 'loc')
		dirs << fs.combine_paths(ed, 'lib', 'loc')
		dirs << fs.combine_paths(fs.get_directory_path(ed), 'lib', 'loc')
	}
	dirs << fs.combine_paths(current_dir, 'lib', 'loc')
	dirs << fs.combine_paths(fs.normalize_path(os.getwd()), 'lib', 'loc')
	for d in dirs {
		if os.is_dir(d) {
			if cat := diag.load_locale_catalog(norm, d) {
				mut cat_ptr := &diag.LocaleCatalog{}
				unsafe {
					*cat_ptr = cat
				}
				return cat_ptr
			}
		}
	}
	return none
}

fn print_diagnostics(diags []diag.Diagnostic, prog &program.Program, current_dir string, fsys fs.VFS, pretty bool, io CliIo) {
	if diags.len == 0 {
		return
	}
	opts := diag.FormatOptions{
		pretty:                        pretty
		current_directory:             current_dir
		use_case_sensitive_file_names: fsys.use_case_sensitive_file_names()
	}
	is_os := fsys is fs.OsFS
	mut last_file := ''
	mut last_txt := ''
	mut last_lm := diag.empty_line_map
	mut last_txt_owned := false
	mut last_lm_owned := false
	flush_limit := if diags.len > 1024 {
		131072
	} else if diags.len > 256 {
		65536
	} else {
		32768
	}
	init_cap := if diags.len <= 256 { diags.len * 96 } else { flush_limit }
	mut sb := strings.new_builder(init_cap)
	for i, d in diags {
		if pretty && i > 0 {
			sb.write_u8(`\n`)
		}
		if d.file_name != '' {
			mut txt := ''
			mut lm := diag.empty_line_map
			mut found_sf := false
			if !isnil(prog) {
				if d.file_id != 0 {
					idx := int(d.file_id) - 1
					if idx >= 0 && idx < prog.files.len {
						sf := prog.files[idx]
						txt = sf.text
						lm = sf.line_map
						found_sf = true
					}
				}
				if !found_sf {
					if sf := prog.get_source_file(d.file_name) {
						txt = sf.text
						lm = sf.line_map
						found_sf = true
					}
				}
			}
			needs_text := if !found_sf || lm.line_starts.len == 0 {
				true
			} else if txt == '' {
				if pretty {
					true
				} else if d.start > 0 {
					d_line := lm.line_of_position(int(d.start))
					!lm.is_line_known_ascii(d_line)
				} else {
					false
				}
			} else {
				false
			}
			if needs_text {
				if d.file_name == last_file {
					txt = last_txt
					if !found_sf || lm.line_starts.len == 0 {
						lm = last_lm
					}
				} else {
					$if !gcboehm ? {
						if last_txt_owned && last_txt.len > 0 {
							unsafe {
								last_txt.free()
							}
						}
						if last_lm_owned && last_lm.line_starts.cap > 0 {
							unsafe {
								last_lm.line_starts.free()
							}
						}
					}
					last_file = d.file_name
					last_txt = ''
					last_txt_owned = false
					last_lm = diag.empty_line_map
					last_lm_owned = false
					read_opt := if is_os {
						program.read_os_file_direct(d.file_name)
					} else {
						fsys.read_file(d.file_name)
					}
					if read_txt := read_opt {
						txt = read_txt
						last_txt = read_txt
						last_txt_owned = is_os && read_txt.len > 0
						if !found_sf || lm.line_starts.len == 0 {
							if txt.len > 0 {
								lm = diag.new_line_map(txt)
								last_lm = lm
								last_lm_owned = true
							} else {
								lm = diag.empty_line_map
								last_lm = diag.empty_line_map
								last_lm_owned = false
							}
						}
					}
				}
			}
			diag.append_formatted_diagnostic(mut sb, d, txt, &lm, opts)
		} else {
			diag.append_formatted_diagnostic(mut sb, d, '', &diag.empty_line_map, opts)
		}
		if sb.len >= flush_limit {
			if io.exit_fast {
				io.write_out(unsafe {
					string{
						str:    sb.data
						len:    sb.len
						is_lit: 1
					}
				})
				sb.go_back_to(0)
			} else {
				io.write_out(unsafe { sb.str_and_free() })
				sb = strings.new_builder(flush_limit)
			}
		}
	}
	$if !gcboehm ? {
		if last_txt_owned && last_txt.len > 0 {
			unsafe {
				last_txt.free()
			}
		}
		if last_lm_owned && last_lm.line_starts.cap > 0 {
			unsafe {
				last_lm.line_starts.free()
			}
		}
	}
	if sb.len > 0 {
		io.write_out(unsafe { sb.str_and_free() })
	} else {
		unsafe {
			sb.free()
		}
	}
}

struct PrettyFileErrorGroup {
	first diag.Diagnostic
mut:
	count int
}

fn pretty_summary_eq_ignore_ascii_prefix(file_name string, prefix string) bool {
	if file_name.len < prefix.len {
		return false
	}
	for i in 0 .. prefix.len {
		mut a := file_name[i]
		mut b := prefix[i]
		if a >= `A` && a <= `Z` {
			a += 32
		}
		if b >= `A` && b <= `Z` {
			b += 32
		}
		if a != b {
			return false
		}
	}
	return true
}

fn pretty_summary_display_path(file_name string, current_dir string, case_sensitive bool) string {
	if current_dir == '' || file_name == '' {
		return file_name
	}
	has_slash := current_dir[current_dir.len - 1] == `/`
	prefix_len := if has_slash { current_dir.len } else { current_dir.len + 1 }
	if file_name.len <= prefix_len {
		return file_name
	}
	matches := if case_sensitive {
		file_name.starts_with(current_dir)
	} else {
		pretty_summary_eq_ignore_ascii_prefix(file_name, current_dir)
	}
	if matches && (has_slash || file_name[current_dir.len] == `/`) {
		return file_name[prefix_len..]
	}
	return file_name
}

fn pretty_summary_error_line(d diag.Diagnostic, prog &program.Program, fsys fs.VFS) int {
	if d.file_name == '' {
		return 0
	}
	if !isnil(prog) {
		if d.file_id != 0 {
			idx := int(d.file_id) - 1
			if idx >= 0 && idx < prog.files.len {
				sf := prog.files[idx]
				if sf.line_map.line_starts.len > 0 {
					return sf.line_map.line_of_position(int(d.start))
				}
			}
		}
		if sf := prog.get_source_file(d.file_name) {
			if sf.line_map.line_starts.len > 0 {
				return sf.line_map.line_of_position(int(d.start))
			}
		}
	}
	is_os := fsys is fs.OsFS
	read_opt := if is_os {
		program.read_os_file_direct(d.file_name)
	} else {
		fsys.read_file(d.file_name)
	}
	if txt := read_opt {
		if txt.len > 0 {
			mut lm := diag.new_line_map(txt)
			line := lm.line_of_position(int(d.start))
			$if !gcboehm ? {
				unsafe {
					lm.line_starts.free()
					if is_os {
						txt.free()
					}
				}
			}
			return line
		}
	}
	return 0
}

fn pretty_summary_file_location(d diag.Diagnostic, prog &program.Program, current_dir string, fsys fs.VFS, case_sensitive bool) string {
	display := pretty_summary_display_path(d.file_name, current_dir, case_sensitive)
	line := pretty_summary_error_line(d, prog, fsys)
	return '${display}\x1b[90m:${line + 1}\x1b[0m'
}

fn format_pretty_error_summary(diags []diag.Diagnostic, prog &program.Program, current_dir string, fsys fs.VFS) string {
	case_sensitive := fsys.use_case_sensitive_file_names()
	mut total := 0
	mut global_errors := 0
	mut groups := []PrettyFileErrorGroup{}
	mut group_idx := map[string]int{}
	for d in diags {
		if d.category != .error {
			continue
		}
		total++
		if d.file_name == '' {
			global_errors++
			continue
		}
		key := fs.get_canonical_file_name(d.file_name, case_sensitive)
		if idx := group_idx[key] {
			groups[idx].count++
		} else {
			group_idx[key] = groups.len
			groups << PrettyFileErrorGroup{
				first: d
				count: 1
			}
		}
	}
	$if !gcboehm ? {
		unsafe {
			group_idx.free()
		}
	}
	if total == 0 {
		return ''
	}
	if groups.len > 1 {
		groups.sort_with_compare(fn (a &PrettyFileErrorGroup, b &PrettyFileErrorGroup) int {
			if a.first.file_name < b.first.file_name {
				return -1
			}
			if a.first.file_name > b.first.file_name {
				return 1
			}
			return 0
		})
	}
	if total == 1 {
		if global_errors > 0 || groups.len == 0 {
			return '\n\nFound 1 error.\n\n'
		}
		loc := pretty_summary_file_location(groups[0].first, prog, current_dir, fsys,
			case_sensitive)
		return '\n\nFound 1 error in ${loc}\n\n'
	}
	if groups.len == 0 {
		return '\n\nFound ${total} errors.\n\n'
	}
	if groups.len == 1 {
		loc := pretty_summary_file_location(groups[0].first, prog, current_dir, fsys,
			case_sensitive)
		return '\n\nFound ${total} errors in the same file, starting at: ${loc}\n\n'
	}
	mut max_errors := 0
	for g in groups {
		if g.count > max_errors {
			max_errors = g.count
		}
	}
	header_row := 'Errors  Files'
	left_heading_len := 'Errors'.len
	count_width := max_errors.str().len
	left_padding_goal := if count_width > left_heading_len {
		count_width
	} else {
		left_heading_len
	}
	header_padding := if count_width > left_heading_len {
		count_width - left_heading_len
	} else {
		0
	}
	mut sb := strings.new_builder(96 + groups.len * 48)
	sb.write_string('\n\nFound ${total} errors in ${groups.len} files.\n\n')
	for _ in 0 .. header_padding {
		sb.write_u8(` `)
	}
	sb.write_string(header_row)
	sb.write_u8(`\n`)
	for g in groups {
		cnt_str := g.count.str()
		for _ in 0 .. (left_padding_goal - cnt_str.len) {
			sb.write_u8(` `)
		}
		sb.write_string(cnt_str)
		sb.write_string('  ')
		sb.write_string(pretty_summary_file_location(g.first, prog, current_dir, fsys,
			case_sensitive))
		sb.write_u8(`\n`)
	}
	sb.write_u8(`\n`)
	return unsafe { sb.str_and_free() }
}

// Signal cancel hook for --watch CLI sessions
const cli_watch_cancel = mem.new_cancel_token()

fn on_watch_sig(_ os.Signal) {
	mut c := unsafe { cli_watch_cancel }
	c.cancel()
}

fn install_watch_cancel_signals() {
	os.signal_opt(.int, on_watch_sig) or {}
	os.signal_opt(.term, on_watch_sig) or {}
}

fn on_xfsz_sig(_ os.Signal) {}

fn install_sigxfsz_handler() {
	os.signal_opt(.xfsz, on_xfsz_sig) or {}
}

fn new_cli_lib_cache() &program.LibSnapshotStore {
	if os.getenv('KESTREL_NO_LIB_CACHE') == '1' {
		return program.new_lib_snapshot_store('')
	}
	return program.new_lib_snapshot_store(program.default_lib_cache_dir())
}

const iso639_1_csv = ',aa,ab,ae,af,ak,am,an,ar,as,av,ay,az,ba,be,bg,bh,bi,bm,bn,bo,br,bs,ca,ce,ch,co,cr,cs,cu,cv,cy,da,de,dv,dz,ee,el,en,eo,es,et,eu,fa,ff,fi,fj,fo,fr,fy,ga,gd,gl,gn,gu,gv,ha,he,hi,ho,hr,ht,hu,hy,hz,ia,id,ie,ig,ii,ik,io,is,it,iu,ja,jv,ka,kg,ki,kj,kk,kl,km,kn,ko,kr,ks,ku,kv,kw,ky,la,lb,lg,li,ln,lo,lt,lu,lv,mg,mh,mi,mk,ml,mn,mr,ms,mt,my,na,nb,nd,ne,ng,nl,nn,no,nr,nv,ny,oc,oj,om,or,os,pa,pi,pl,ps,pt,qu,rm,rn,ro,ru,rw,sa,sc,sd,se,sg,si,sk,sl,sm,sn,so,sq,sr,ss,st,su,sv,sw,ta,te,tg,th,ti,tk,tl,tn,to,tr,ts,tt,tw,ty,ug,uk,ur,uz,ve,vi,vo,wa,wo,xh,yi,yo,za,zh,zu,'

@[noinline]
fn is_iso639_1_code(lang string) bool {
	if lang.len != 2 || !is_ascii_alpha(lang) {
		return false
	}
	return iso639_1_csv.contains(',${lang},')
}

fn is_ascii_alpha(s string) bool {
	if s == '' {
		return false
	}
	for c in s {
		if c < `a` || c > `z` {
			return false
		}
	}
	return true
}

fn is_ascii_digit(s string) bool {
	if s == '' {
		return false
	}
	for c in s {
		if c < `0` || c > `9` {
			return false
		}
	}
	return true
}

fn is_ascii_alnum(s string) bool {
	if s == '' {
		return false
	}
	for c in s {
		if !((c >= `a` && c <= `z`) || (c >= `0` && c <= `9`)) {
			return false
		}
	}
	return true
}

fn is_valid_bcp47_locale(raw string) bool {
	norm := raw.trim_space().replace('_', '-').to_lower()
	if norm == '' {
		return false
	}
	parts := norm.split('-')
	lang := parts[0]
	if lang == 'x' {
		if parts.len < 2 {
			return false
		}
		for i in 1 .. parts.len {
			if parts[i].len < 1 || parts[i].len > 8 || !is_ascii_alnum(parts[i]) {
				return false
			}
		}
		return true
	}
	if lang.len == 2 {
		if !is_iso639_1_code(lang) {
			return false
		}
	} else if lang.len == 3 {
		if !is_ascii_alpha(lang) {
			return false
		}
		in_private := lang >= 'qaa' && lang <= 'qtz'
		known_3 := match lang {
			'und', 'mul', 'fil', 'haw', 'yue', 'cmn', 'nan', 'wuu', 'prs', 'ast', 'ceb', 'chr',
			'dsb', 'hsb', 'kab', 'kok', 'mai', 'mni', 'sah', 'sat', 'scn', 'sma', 'smj', 'smn',
			'sms', 'syr', 'vec', 'zgh' {
				true
			}
			else {
				false
			}
		}
		if !in_private && !known_3 {
			return false
		}
	} else {
		return false
	}
	mut idx := 1
	// Optional script (4 alpha)
	if idx < parts.len && parts[idx].len == 4 && is_ascii_alpha(parts[idx]) {
		idx++
	}
	// Optional region (2 alpha excluding xx/zz, or 3 digit)
	if idx < parts.len {
		reg := parts[idx]
		if reg.len == 2 && is_ascii_alpha(reg) && reg != 'xx' && reg != 'zz' {
			idx++
		} else if reg.len == 3 && is_ascii_digit(reg) {
			idx++
		}
	}
	// Remaining subtags (variants / extensions / private use)
	for idx < parts.len {
		p := parts[idx]
		if p.len == 0 || p.len > 8 || !is_ascii_alnum(p) {
			return false
		}
		idx++
	}
	return true
}

fn has_fatal_config_error(errs []diag.Diagnostic) bool {
	for d in errs {
		if d.category != .error {
			continue
		}
		if d.code == 5092 || d.code == 18002 || d.code == 18003 {
			return true
		}
	}
	return false
}

fn find_json_prop_span(obj &tsmod.JsonValue, key string, on_key bool) (i32, i32, bool) {
	if obj.kind != .object_kind {
		return 0, 0, false
	}
	for i := obj.properties.len - 1; i >= 0; i-- {
		prop := obj.properties[i]
		if prop.key == key {
			if on_key {
				return prop.key_pos, prop.key_end - prop.key_pos, true
			}
			return prop.value.pos, prop.value.end - prop.value.pos, true
		}
	}
	return 0, 0, false
}

fn enrich_config_diagnostic_spans(config_file string, fsys fs.VFS, mut errs []diag.Diagnostic) {
	if config_file == '' {
		return
	}
	for mut d in errs {
		if d.start == 0 && d.length == 0 && (d.code == 5083 || d.code == 18003) {
			d.file_name = ''
		}
	}
	text := fsys.read_file(config_file) or { return }
	parsed := tsmod.parse_jsonc(text, tsmod.JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		allow_duplicate_keys:  true
		file_name:             config_file
	})
	if parsed.root.kind != .object_kind {
		return
	}
	co := parsed.root.get('compilerOptions') or { tsmod.JsonValue{} }
	for mut d in errs {
		if d.start != 0 || d.length != 0 {
			continue
		}
		if d.code == 5083 || d.code == 18003 {
			d.file_name = ''
			continue
		}
		if d.file_name == '' {
			d.file_name = config_file
		}
		if d.code == 18002 {
			p, l, ok := find_json_prop_span(&parsed.root, 'files', true)
			if ok {
				d.start = p
				d.length = l
			}
			continue
		}
		if d.code == 6304 {
			p, l, ok := find_json_prop_span(&co, 'declaration', true)
			if ok {
				d.start = p
				d.length = l
			}
			continue
		}
		if d.code == 6379 {
			p, l, ok := find_json_prop_span(&co, 'incremental', true)
			if ok {
				d.start = p
				d.length = l
			}
			continue
		}
		if d.code == 5091 && d.message_args.len > 0 {
			p, l, ok := find_json_prop_span(&co, 'preserveConstEnums', true)
			if ok {
				d.start = p
				d.length = l
				continue
			}
		}
		if d.message_args.len > 0 {
			opt_name := d.message_args[0]
			p, l, ok := find_json_prop_span(&co, opt_name, true)
			if ok {
				d.start = p
				d.length = l
				continue
			}
			p2, l2, ok2 := find_json_prop_span(&parsed.root, opt_name, true)
			if ok2 {
				d.start = p2
				d.length = l2
				continue
			}
			if d.code == 5102 || d.code == 5108 {
				d.file_name = ''
			}
		}
	}
}

struct ServerCliFlags {
mut:
	stdio     bool
	async     bool
	pipe_path string
	cwd       string
	callbacks []string
	err_msg   string
}

fn parse_server_cli_flags(raw_args []string, default_cwd string) ServerCliFlags {
	mut f := ServerCliFlags{
		cwd: default_cwd
	}
	mut i := 0
	for i < raw_args.len {
		arg := raw_args[i]
		lower := arg.to_lower()
		if lower == '--lsp' || lower == '--api' {
			i++
			continue
		}
		if lower == '--stdio' {
			f.stdio = true
			i++
			continue
		}
		if lower == '--async' {
			f.async = true
			i++
			continue
		}
		if lower == '--pipe' {
			if i + 1 >= raw_args.len {
				f.err_msg = "kestrel: '--pipe' requires a socket/pipe path.\n"
				return f
			}
			f.pipe_path = raw_args[i + 1]
			i += 2
			continue
		}
		if lower.starts_with('--pipe=') {
			f.pipe_path = arg['--pipe='.len..]
			i++
			continue
		}
		if lower == '--cwd' {
			if i + 1 >= raw_args.len {
				f.err_msg = "kestrel: '--cwd' requires a directory path.\n"
				return f
			}
			f.cwd = fs.get_normalized_absolute_path(raw_args[i + 1], default_cwd)
			i += 2
			continue
		}
		if lower.starts_with('--cwd=') {
			f.cwd = fs.get_normalized_absolute_path(arg['--cwd='.len..], default_cwd)
			i++
			continue
		}
		if lower == '--callbacks' {
			if i + 1 >= raw_args.len {
				f.err_msg = "kestrel: '--callbacks' requires a comma-separated list of callback names.\n"
				return f
			}
			for part in raw_args[i + 1].split(',') {
				p := part.trim_space()
				if p != '' {
					f.callbacks << p
				}
			}
			i += 2
			continue
		}
		if lower.starts_with('--callbacks=') {
			for part in arg['--callbacks='.len..].split(',') {
				p := part.trim_space()
				if p != '' {
					f.callbacks << p
				}
			}
			i++
			continue
		}
		i++
	}
	return f
}

@[noinline]
fn run_lsp_cli(raw_args []string, cur_dir string, io CliIo) int {
	_ = mem.configure_allocator_decay_if_unset(200, 0)
	flags := parse_server_cli_flags(raw_args, cur_dir)
	if flags.err_msg != '' {
		io.write_err(flags.err_msg)
		return int(diag.ExitStatus.invalid_cli_or_unimplemented)
	}
	if !flags.stdio && flags.pipe_path == '' {
		io.write_err("kestrel: '--lsp' requires '--stdio' or '--pipe <path>'.\n")
		return int(diag.ExitStatus.invalid_cli_or_unimplemented)
	}
	opts := lsp.LspRunOptions{
		current_dir: flags.cwd
		pipe_path:   flags.pipe_path
	}
	if flags.pipe_path != '' {
		return lsp.run_lsp_pipe(opts) or {
			io.write_err('kestrel: --lsp --pipe error: ${err}\n')
			return int(diag.ExitStatus.invalid_cli_or_unimplemented)
		}
	}
	return lsp.run_lsp_stdio(opts)
}

@[noinline]
fn run_api_cli(raw_args []string, cur_dir string, io CliIo) int {
	_ = mem.configure_allocator_decay_if_unset(200, 0)
	flags := parse_server_cli_flags(raw_args, cur_dir)
	if flags.err_msg != '' {
		io.write_err(flags.err_msg)
		return int(diag.ExitStatus.invalid_cli_or_unimplemented)
	}
	for cb in flags.callbacks {
		if !lsp.is_valid_callback_name(cb) {
			io.write_err("kestrel: unknown callback '${cb}'\n")
			return int(diag.ExitStatus.invalid_cli_or_unimplemented)
		}
	}
	opts := lsp.ApiRunOptions{
		current_dir: flags.cwd
		pipe_path:   flags.pipe_path
		async_mode:  flags.async
		callbacks:   flags.callbacks
	}
	if flags.pipe_path != '' {
		return lsp.run_api_pipe(opts) or {
			io.write_err('kestrel: --api --pipe error: ${err}\n')
			return int(diag.ExitStatus.invalid_cli_or_unimplemented)
		}
	}
	return lsp.run_api_stdio(opts) or {
		io.write_err('kestrel: --api error: ${err}\n')
		return int(diag.ExitStatus.invalid_cli_or_unimplemented)
	}
}
