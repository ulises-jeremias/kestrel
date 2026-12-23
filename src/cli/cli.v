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

pub struct CliIo {
pub mut:
	out_fn fn (string) = default_stdout_write
	err_fn fn (string) = default_stderr_write
	is_tty bool        = os.is_atty(1) > 0
}

fn default_stdout_write(s string) {
	print(s)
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

pub fn run(args []string) int {
	cur_dir := fs.normalize_path(os.getwd())
	fsys := fs.new_os_fs()
	io := CliIo{}
	return run_with_io(args, cur_dir, fsys, io)
}

pub fn run_with_io(args []string, current_dir string, fsys fs.VFS, io CliIo) int {
	t_cli_start := time.sys_mono_now()
	cur_dir := fs.normalize_path(current_dir)
	raw_args := if args.len > 1 { args[1..] } else { []string{} }

	// 1. Check --lsp and --api modes (M7 Language Server & Programmatic Compiler API)
	mut is_lsp := false
	mut is_api := false
	for a in raw_args {
		lower := a.to_lower()
		if lower == '--lsp' {
			is_lsp = true
		} else if lower == '--api' {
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
	cat := try_load_locale(opts.locale, cur_dir)
	pretty := should_be_pretty(&opts, io.is_tty)

	if parsed_cli.errors.len > 0 {
		print_diagnostics(parsed_cli.errors, unsafe { nil }, cur_dir, fsys, pretty, io)
		return int(diag.ExitStatus.diagnostics_outputs_skipped)
	}

	if opts.init.is_true() {
		msg, err_diag := write_init_tsconfig(&opts, fsys, cur_dir)
		if d := err_diag {
			print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
			return int(diag.ExitStatus.diagnostics_outputs_skipped)
		}
		io.write_out(msg)
		return int(diag.ExitStatus.success)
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

	// 4. Resolve config file (tsconfig.json) or positional files
	mut config_file_name := ''
	if opts.project != '' {
		if parsed_cli.file_names.len > 0 {
			d := diag.new_diagnostic_by_code(0, '', 0, 0, 5042)
			print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
			return int(diag.ExitStatus.diagnostics_outputs_skipped)
		}
		proj_path := fs.normalize_path(fs.get_normalized_absolute_path(opts.project, cur_dir))
		if fsys.directory_exists(proj_path) {
			config_file_name = fs.combine_paths(proj_path, 'tsconfig.json')
			if !fsys.file_exists(config_file_name) {
				d := diag.new_diagnostic_by_code(0, '', 0, 0, 5057, config_file_name)
				print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
				return int(diag.ExitStatus.diagnostics_outputs_skipped)
			}
		} else {
			config_file_name = proj_path
			if !fsys.file_exists(config_file_name) {
				d := diag.new_diagnostic_by_code(0, '', 0, 0, 5058, proj_path)
				print_diagnostics([d], unsafe { nil }, cur_dir, fsys, pretty, io)
				return int(diag.ExitStatus.diagnostics_outputs_skipped)
			}
		}
	} else if !opts.ignore_config.is_true() || parsed_cli.file_names.len == 0 {
		found_cfg := find_config_file(cur_dir, fsys, 'tsconfig.json')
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
	mut effective_opts := opts.clone()
	mut root_files := parsed_cli.file_names.clone()
	mut config_errors := []diag.Diagnostic{}
	mut parsed_cfg := tsmod.ParsedCommandLine{
		compiler_options: effective_opts
		file_names: root_files
	}

	if config_file_name != '' {
		t_cfg0 := time.sys_mono_now()
		ext_cache := tsmod.new_extended_config_cache()
		parsed_cfg = tsmod.parse_tsconfig(config_file_name, fsys, cur_dir, opts, ext_cache)
		config_time_ns = time.sys_mono_now() - t_cfg0
		effective_opts = parsed_cfg.compiler_options
		if !opts.list_files_only.is_unknown() {
			effective_opts.list_files_only = opts.list_files_only
		}
		root_files = parsed_cfg.file_names.clone()
		config_errors = parsed_cfg.errors.clone()
	}

	eff_pretty := should_be_pretty(&effective_opts, io.is_tty)

	if opts.show_config.is_true() {
		if config_errors.len > 0 {
			print_diagnostics(config_errors, unsafe { nil }, cur_dir, fsys, eff_pretty, io)
			return int(diag.ExitStatus.diagnostics_outputs_skipped)
		}
		io.write_out(format_show_config(&parsed_cfg, cur_dir))
		return int(diag.ExitStatus.success)
	}

	if config_errors.len > 0 {
		print_diagnostics(config_errors, unsafe { nil }, cur_dir, fsys, eff_pretty, io)
		return int(diag.ExitStatus.diagnostics_outputs_skipped)
	}

	// 5. Watch mode
	if effective_opts.watch.is_true() {
		mut cancel := unsafe { cli_watch_cancel }
		cancel.reset()
		mut ws := program.new_watch_session(program.WatchSessionConfig{
			is_build_mode: false
			config_file_name: config_file_name
			root_names: root_files
			compiler_options: effective_opts
			watch_options: parsed_cli.watch_options
			fsys: fsys
			current_dir: cur_dir
			cancel: cancel
			pretty: eff_pretty
			write_out: io.out_fn
		})
		install_watch_cancel_signals()
		ws.run_loop()
		return int(diag.ExitStatus.success)
	}

	// 6. Standard single compilation
	mut prog := program.create_program(program.ProgramOptions{
		root_names: root_files
		options: effective_opts
		fsys: fsys
		current_dir: cur_dir
		config_time_ns: config_time_ns
	})
	diags := prog.check_and_emit(true)

	print_diagnostics(diags, prog, cur_dir, fsys, eff_pretty, io)
	if eff_pretty {
		summary := format_pretty_error_summary(diags, cur_dir, fsys.use_case_sensitive_file_names())
		if summary != '' {
			io.write_out(summary)
		}
	}

	if effective_opts.list_emitted_files.is_true() {
		for ef in prog.emitted_files {
			io.write_out('TSFILE: ${ef.file_name}\n')
		}
	}

	if effective_opts.list_files.is_true() || effective_opts.list_files_only.is_true() {
		for sf in prog.files {
			io.write_out('${sf.file_name}\n')
		}
	}

	if effective_opts.explain_files.is_true() {
		for origin in prog.file_origins {
			io.write_out('${origin.file_name}\n')
			if origin.reason != '' {
				io.write_out('  ${origin.reason}\n')
			}
		}
	}

	if effective_opts.diagnostics.is_true() || effective_opts.extended_diagnostics.is_true() {
		mut st := prog.stats
		st.total_time_ns = time.sys_mono_now() - t_cli_start
		io.write_out(format_statistics(&st))
	}

	status := diag.compute_exit_status(diags, prog.outputs_emitted)
	prog.free()
	return int(status)
}

fn run_build_cli(raw_args []string, cur_dir string, fsys fs.VFS, io CliIo) int {
	t_cli_start := time.sys_mono_now()
	bcmd := tsmod.parse_build_command_line(raw_args, fsys, cur_dir)
	cat := try_load_locale(bcmd.compiler_options.locale, cur_dir)
	pretty := should_be_pretty(&bcmd.compiler_options, io.is_tty)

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
		mut cancel := unsafe { cli_watch_cancel }
		cancel.reset()
		mut ws := program.new_watch_session(program.WatchSessionConfig{
			is_build_mode: true
			build_cmd: bcmd
			compiler_options: bcmd.compiler_options
			watch_options: bcmd.watch_options
			fsys: fsys
			current_dir: cur_dir
			cancel: cancel
			pretty: pretty
			write_out: io.out_fn
		})
		install_watch_cancel_signals()
		ws.run_loop()
		return int(diag.ExitStatus.success)
	}

	res := program.run_build(program.BuildRunOptions{
		build_cmd: bcmd
		fsys: fsys
		current_dir: cur_dir
		log_fn: fn [io] (msg string) {
			io.write_out('${msg}\n')
		}
	})

	print_diagnostics(res.diagnostics, unsafe { nil }, cur_dir, fsys, pretty, io)
	if pretty {
		summary := format_pretty_error_summary(res.diagnostics, cur_dir, fsys.use_case_sensitive_file_names())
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
		pretty: pretty
		current_directory: current_dir
		use_case_sensitive_file_names: fsys.use_case_sensitive_file_names()
	}
	mut lm_cache := map[string]diag.LineMap{}
	mut txt_cache := map[string]string{}
	mut sb := strings.new_builder(diags.len * 96)
	for i, d in diags {
		if pretty && i > 0 {
			sb.write_u8(`\n`)
		}
		if d.file_name != '' {
			mut txt := ''
			mut lm := diag.LineMap{
				line_starts: [i32(0)]
				is_ascii: true
			}
			if !isnil(prog) {
				if sf := prog.get_source_file(d.file_name) {
					txt = sf.text
					lm = sf.line_map
				}
			}
			if txt == '' {
				if cached_txt := txt_cache[d.file_name] {
					txt = cached_txt
					lm = lm_cache[d.file_name]
				} else if read_txt := fsys.read_file(d.file_name) {
					txt = read_txt
					lm = diag.new_line_map(txt)
					txt_cache[d.file_name] = txt
					lm_cache[d.file_name] = lm
				}
			}
			sb.write_string(diag.format_diagnostic(d, txt, &lm, opts))
		} else {
			empty_lm := diag.LineMap{
				line_starts: [i32(0)]
				is_ascii: true
			}
			sb.write_string(diag.format_diagnostic(d, '', &empty_lm, opts))
		}
	}
	io.write_out(sb.str())
}

fn format_pretty_error_summary(diags []diag.Diagnostic, current_dir string, case_sensitive bool) string {
	mut total := 0
	mut files := map[string]bool{}
	for d in diags {
		if d.category != .error {
			continue
		}
		total++
		if d.file_name != '' {
			files[fs.get_canonical_file_name(d.file_name, case_sensitive)] = true
		}
	}
	if total == 0 {
		return ''
	}
	if total == 1 && files.len <= 1 {
		return '\nFound 1 error.\n'
	}
	if files.len == 1 {
		return '\nFound ${total} errors in the same file.\n'
	}
	_ = current_dir
	return '\nFound ${total} errors in ${files.len} files.\n'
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

fn run_lsp_cli(raw_args []string, cur_dir string, io CliIo) int {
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
		pipe_path: flags.pipe_path
	}
	if flags.pipe_path != '' {
		return lsp.run_lsp_pipe(opts) or {
			io.write_err('kestrel: --lsp --pipe error: ${err}\n')
			return int(diag.ExitStatus.invalid_cli_or_unimplemented)
		}
	}
	return lsp.run_lsp_stdio(opts)
}

fn run_api_cli(raw_args []string, cur_dir string, io CliIo) int {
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
		pipe_path: flags.pipe_path
		async_mode: flags.async
		callbacks: flags.callbacks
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
