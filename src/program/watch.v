module program

import diag
import fs
import mem
import module as tsmod
import os
import time

pub struct WatchSessionConfig {
pub mut:
	is_build_mode    bool
	build_cmd        tsmod.ParsedBuildCommandLine
	config_file_name string
	root_names       []string
	compiler_options tsmod.CompilerOptions
	watch_options    tsmod.WatchOptions
	fsys             fs.VFS = fs.new_os_fs()
	current_dir      string
	lib_dir          string
	lib_cache        &LibSnapshotStore = unsafe { nil }
	watcher          &fs.FileWatcher   = unsafe { nil }
	cancel           &mem.CancelToken  = unsafe { nil }
	pretty           bool
	write_out        fn (string) = unsafe { nil }
	debounce_ms      int         = 50
	poll_interval_ms int         = 100
}

pub struct WatchSession {
pub mut:
	cfg            WatchSessionConfig
	file_cache     &ProgramFileCache
	lib_cache      &LibSnapshotStore
	watcher        &fs.FileWatcher
	watched_paths  map[string]bool
	config_files   []string
	wildcard_dirs  map[string]bool
	last_diags     []diag.Diagnostic
	cycle_count    int
	last_error_cnt int
}

// new_watch_session constructs a WatchSession with file cache and FileWatcher.
pub fn new_watch_session(cfg WatchSessionConfig) &WatchSession {
	cur_dir := if cfg.current_dir != '' {
		fs.normalize_path(cfg.current_dir)
	} else {
		fs.normalize_path(os.getwd())
	}
	mut c := cfg
	c.current_dir = cur_dir
	w := if isnil(cfg.watcher) { fs.new_file_watcher(cfg.fsys) } else { unsafe { cfg.watcher } }
	lc := if isnil(cfg.lib_cache) { new_lib_snapshot_store('') } else { unsafe { cfg.lib_cache } }
	return &WatchSession{
		cfg:        c
		file_cache: new_program_file_cache()
		lib_cache:  lc
		watcher:    w
	}
}

fn (s &WatchSession) emit_out(txt string) {
	if !isnil(s.cfg.write_out) {
		cb := s.cfg.write_out
		cb(txt)
	} else {
		print(txt)
	}
}

fn (s &WatchSession) should_clear_screen() bool {
	return !s.cfg.compiler_options.preserve_watch_output.is_true()
		&& !s.cfg.compiler_options.diagnostics.is_true()
		&& !s.cfg.compiler_options.extended_diagnostics.is_true()
}

fn format_watch_time(now time.Time) string {
	hr12 := now.hour % 12
	disp_hr := if hr12 == 0 { 12 } else { hr12 }
	ampm := if now.hour >= 12 { 'PM' } else { 'AM' }
	return '${disp_hr:02}:${now.minute:02}:${now.second:02} ${ampm}'
}

fn (s &WatchSession) report_status(code u32, args ...string) {
	d := diag.new_diagnostic_by_code(0, '', 0, 0, code, ...args)
	ts := format_watch_time(time.now())
	if s.cfg.pretty {
		s.emit_out('[\x1b[90m${ts}\x1b[0m] ${d.message}\n\n')
	} else {
		s.emit_out('${ts} - ${d.message}\n\n')
	}
}

// start performs the initial watch compilation and prints the watch startup banner.
pub fn (mut s WatchSession) start() {
	if s.should_clear_screen() {
		s.emit_out('\x1b[2J\x1b[3J\x1b[H')
	}
	s.report_status(6031) // Starting compilation in watch mode...
	s.run_cycle_build()
}

// do_cycle polls the FileWatcher, debounces bursts, and runs an incremental rebuild if anything changed.
// Returns true if a rebuild ran.
pub fn (mut s WatchSession) do_cycle() bool {
	if !isnil(s.cfg.cancel) && s.cfg.cancel.is_cancelled() {
		return false
	}
	mut events := s.watcher.poll_events()
	if events.len == 0 {
		return false
	}
	// Debounce rapid successive edits
	if s.cfg.debounce_ms > 0 {
		time.sleep(s.cfg.debounce_ms * time.millisecond)
		more := s.watcher.poll_events()
		for ev in more {
			events << ev
		}
	}

	mut relevant := false
	mut config_changed := false
	for ev in events {
		norm := fs.normalize_path(ev.path)
		s.file_cache.invalidate(norm)
		if norm in s.config_files {
			config_changed = true
			relevant = true
		} else if norm in s.watched_paths || fs.has_ts_file_extension(norm)
			|| fs.has_js_file_extension(norm) || fs.has_json_file_extension(norm) {
			relevant = true
		}
	}
	if !relevant {
		return false
	}
	if config_changed {
		s.file_cache.clear()
	}

	if s.should_clear_screen() {
		s.emit_out('\x1b[2J\x1b[3J\x1b[H')
	}
	s.report_status(6032) // File change detected. Starting incremental compilation...
	s.run_cycle_build()
	return true
}

// run_loop runs the debounced `--watch` event loop until cancelled.
pub fn (mut s WatchSession) run_loop() {
	s.start()
	interval := if iv := s.cfg.watch_options.interval {
		if iv > 10 { iv } else { 10 }
	} else {
		s.cfg.poll_interval_ms
	}
	for {
		if !isnil(s.cfg.cancel) && s.cfg.cancel.is_cancelled() {
			break
		}
		s.do_cycle()
		if !isnil(s.cfg.cancel) && s.cfg.cancel.is_cancelled() {
			break
		}
		time.sleep(interval * time.millisecond)
	}
	s.close()
}

fn (mut s WatchSession) run_cycle_build() {
	s.cycle_count++
	mut watch_files := []string{}
	mut watch_dirs := map[string]bool{}
	mut diags := []diag.Diagnostic{}

	if s.cfg.is_build_mode {
		res := run_build(BuildRunOptions{
			build_cmd:   s.cfg.build_cmd
			fsys:        s.cfg.fsys
			current_dir: s.cfg.current_dir
			lib_dir:     s.cfg.lib_dir
			lib_cache:   s.lib_cache
			cancel:      s.cfg.cancel
		})
		diags = res.diagnostics
		for p in s.cfg.build_cmd.projects {
			cfg_path := resolve_project_config_path(p, s.cfg.fsys, s.cfg.current_dir)
			watch_files << cfg_path
			dir := fs.get_directory_path(cfg_path)
			if dir != '' {
				watch_dirs[dir] = true
			}
		}
	} else {
		mut roots := s.cfg.root_names.clone()
		mut opts := s.cfg.compiler_options.clone()
		mut cfg_files := []string{}
		if s.cfg.config_file_name != '' {
			cfg_files << s.cfg.config_file_name
			parsed := tsmod.parse_tsconfig(s.cfg.config_file_name, s.cfg.fsys, s.cfg.current_dir,
				s.cfg.compiler_options, unsafe { nil })
			for e in parsed.errors {
				diags << e
			}
			for ef in parsed.extended_source_files {
				cfg_files << ef
			}
			for f in parsed.file_names {
				if f !in roots {
					roots << f
				}
			}
			opts = parsed.compiler_options
			for wd, rec in parsed.wildcard_directories {
				watch_dirs[wd] = rec
			}
		}
		s.config_files = cfg_files

		mut prog := create_program(ProgramOptions{
			root_names:  roots
			options:     opts
			fsys:        s.cfg.fsys
			current_dir: s.cfg.current_dir
			lib_dir:     s.cfg.lib_dir
			lib_cache:   s.lib_cache
			file_cache:  s.file_cache
			cancel:      s.cfg.cancel
		})
		pdiags := prog.check_and_emit(true)
		for d in pdiags {
			diags << d
		}
		for sf in prog.files {
			if !sf.is_declaration_file || !fs.get_base_file_name(sf.file_name).starts_with('lib.') {
				watch_files << sf.file_name
			}
		}
		for cf in cfg_files {
			watch_files << cf
		}

		// Format & emit diagnostics
		if diags.len > 0 {
			fmt_opts := diag.FormatOptions{
				pretty:                        s.cfg.pretty
				current_directory:             s.cfg.current_dir
				use_case_sensitive_file_names: s.cfg.fsys.use_case_sensitive_file_names()
			}
			formatted := diag.format_diagnostics(diags, fn [prog] (fname string) string {
				if sf := prog.get_source_file(fname) {
					return sf.text
				}
				return ''
			}, fn [prog] (fname string) &diag.LineMap {
				if sf := prog.get_source_file(fname) {
					return &sf.line_map
				}
				return &diag.LineMap{
					line_starts: [i32(0)]
					is_ascii:    true
				}
			}, fmt_opts)
			if formatted != '' {
				s.emit_out(formatted)
			}
		}
		prog.free()
	}

	if s.cfg.is_build_mode && diags.len > 0 {
		fmt_opts := diag.FormatOptions{
			pretty:                        s.cfg.pretty
			current_directory:             s.cfg.current_dir
			use_case_sensitive_file_names: s.cfg.fsys.use_case_sensitive_file_names()
		}
		for d in diags {
			mut txt := ''
			if d.file_name != '' {
				txt = s.cfg.fsys.read_file(d.file_name) or { '' }
			}
			lm := diag.new_line_map(txt)
			s.emit_out(diag.format_diagnostic(d, txt, &lm, fmt_opts))
		}
	}

	s.sync_watches(watch_files, watch_dirs)
	s.last_diags = diags
	mut err_cnt := 0
	for d in diags {
		if d.category == .error {
			err_cnt++
		}
	}
	s.last_error_cnt = err_cnt
	if err_cnt == 1 {
		s.report_status(6193)
	} else {
		s.report_status(6194, '${err_cnt}')
	}
}

fn (mut s WatchSession) sync_watches(files []string, dirs map[string]bool) {
	mut next_files := map[string]bool{}
	for f in files {
		norm := fs.normalize_path(f)
		next_files[norm] = true
		if norm !in s.watched_paths {
			s.watcher.watch_file(norm) or {}
		}
	}
	for old_f, _ in s.watched_paths {
		if old_f !in next_files {
			s.watcher.unwatch(old_f)
		}
	}
	s.watched_paths = next_files

	for dir, rec in dirs {
		norm := fs.normalize_path(dir)
		if norm !in s.wildcard_dirs {
			s.watcher.watch_dir(norm, rec) or {}
		}
	}
	s.wildcard_dirs = dirs.clone()
}

// close stops the underlying FileWatcher and releases cached files.
pub fn (mut s WatchSession) close() {
	s.watcher.close()
	s.file_cache.free()
}
