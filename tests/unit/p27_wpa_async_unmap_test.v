module main

import os

fn p27_wpa_find_bin() string {
	env_bin := os.getenv('KESTREL_TEST_BIN')
	if env_bin != '' && os.is_executable(env_bin) {
		return env_bin
	}
	for rel in ['build/kestrel', 'kestrel'] {
		cand := os.join_path(os.getwd(), rel)
		if os.is_executable(cand) {
			return cand
		}
	}
	return ''
}

fn p27_wpa_run_captured(bin string, args []string, cwd string, extra_env map[string]string) (int, string, string) {
	mut env := os.environ()
	for k, v in extra_env {
		if v == '__UNSET__' {
			env.delete(k)
		} else {
			env[k] = v
		}
	}
	mut p := os.new_process(bin)
	p.set_args(args)
	p.set_work_folder(cwd)
	p.set_environment(env)
	p.set_redirect_stdio()
	p.run()
	out := p.stdout_slurp()
	err := p.stderr_slurp()
	p.wait()
	code := p.code
	p.close()
	return code, out, err
}

fn p27_wpa_count_my_zombies() int {
	my_pid := os.getpid().str()
	entries := os.ls('/proc') or { return 0 }
	mut zombies := 0
	for entry in entries {
		if entry == '' || entry[0] < `0` || entry[0] > `9` {
			continue
		}
		status := os.read_file('/proc/${entry}/status') or { continue }
		mut is_child := false
		mut is_zombie := false
		for line in status.split_into_lines() {
			if line.starts_with('PPid:') {
				if line[5..].trim_space() == my_pid {
					is_child = true
				}
			} else if line.starts_with('State:') {
				if line[6..].trim_space().starts_with('Z') {
					is_zombie = true
				}
			}
		}
		if is_child && is_zombie {
			zombies++
		}
	}
	return zombies
}

fn test_p27_wpa_main_source_guards() {
	src_path := os.join_path(os.getwd(), 'src', 'main.v')
	src := os.read_file(src_path) or {
		panic('failed to read ${src_path}: ${err}')
	}
	assert src.contains('kestrel_is_sanitizer_build()')
	assert src.contains('C.KESTREL_TSAN')
	assert src.contains('KESTREL_NO_ASYNC_UNMAP')
	assert src.contains('SYS_close_range')
	assert src.contains('SYS_rt_sigprocmask')
	assert src.contains('C.CLONE_VM')
	assert src.contains('C.O_CLOEXEC')
	assert src.contains('vgpreload')
	assert src.contains('TracerPid:')
	assert src.contains('VmRSS:')
	assert src.contains('async_unmap_orphans_are_reaped')
	assert !src.contains('C.CLONE_FILES')
	assert !src.contains('C.CLONE_THREAD')
	assert !src.contains('C.CLONE_SIGHAND')
	main_idx := src.index('fn main()') or { -1 }
	assert main_idx > 0
	main_body := src[main_idx..]
	fflush_idx := main_body.index('C.fflush(nil)') or { -1 }
	try_idx := main_body.index('try_unmap_after_exit()') or { -1 }
	exit_idx := main_body.index('C._exit(code)') or { -1 }
	assert fflush_idx > 0
	assert try_idx > fflush_idx
	assert exit_idx > try_idx
}

fn test_p27_wpa_exit_codes_pipe_eof_and_no_zombies() {
	bin := p27_wpa_find_bin()
	if bin == '' {
		return
	}
	tmp := os.join_path(os.temp_dir(), 'kestrel_p27_wpa_unit_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	// Construct a small project that loads default lib.dom.d.ts so RSS exceeds 16 MiB.
	mut ok_lines := []string{cap: 120}
	for i in 0 .. 120 {
		ok_lines << 'export const v${i}: number = ${i};'
	}
	ok_ts := os.join_path(tmp, 'ok.ts')
	os.write_file(ok_ts, ok_lines.join('\n') + '\n') or { panic(err) }

	bad_dir := os.join_path(tmp, 'bad')
	os.mkdir_all(bad_dir) or { panic(err) }
	os.write_file(os.join_path(bad_dir, 'tsconfig.json'), '{"compilerOptions":{"target":"ES2022","strict":true,"pretty":false}}') or {
		panic(err)
	}
	os.write_file(os.join_path(bad_dir, 'bad.ts'), 'export const x: string = 123;\n') or {
		panic(err)
	}

	async_env := {
		'KESTREL_NO_ASYNC_UNMAP': '__UNSET__'
	}
	sync_env := {
		'KESTREL_NO_ASYNC_UNMAP': '1'
	}

	// Exit code 0 (clean compile, --noEmit) + exact stdout/stderr parity.
	c0_a, o0_a, e0_a := p27_wpa_run_captured(bin, ['--noEmit', '--pretty', 'false', '--target',
		'ES2022', ok_ts], tmp, async_env)
	c0_s, o0_s, e0_s := p27_wpa_run_captured(bin, ['--noEmit', '--pretty', 'false', '--target',
		'ES2022', ok_ts], tmp, sync_env)
	assert c0_a == 0
	assert c0_s == 0
	assert o0_a == o0_s
	assert e0_a == e0_s

	// Exit code 1 (TS diagnostic with --noEmitOnError -> diagnostics_outputs_skipped).
	c1_a, o1_a, e1_a := p27_wpa_run_captured(bin, ['-p', bad_dir, '--noEmitOnError'], tmp,
		async_env)
	c1_s, o1_s, e1_s := p27_wpa_run_captured(bin, ['-p', bad_dir, '--noEmitOnError'], tmp,
		sync_env)
	assert c1_a == 1
	assert c1_s == 1
	assert o1_a == o1_s
	assert e1_a == e1_s
	assert o1_a.contains('TS2322')

	// Exit code 2 (TS diagnostic with --noEmit -> diagnostics_outputs_emitted).
	c2_a, o2_a, e2_a := p27_wpa_run_captured(bin, ['-p', bad_dir, '--noEmit'], tmp, async_env)
	c2_s, o2_s, e2_s := p27_wpa_run_captured(bin, ['-p', bad_dir, '--noEmit'], tmp, sync_env)
	assert c2_a == 2
	assert c2_s == 2
	assert o2_a == o2_s
	assert e2_a == e2_s
	assert o2_a.contains('TS2322')

	// Exit code 2 (TS diagnostic with emit -> diagnostics_outputs_emitted).
	c2e_a, o2e_a, e2e_a := p27_wpa_run_captured(bin, ['-p', bad_dir, '--outDir',
		os.join_path(tmp, 'out_a')], tmp, async_env)
	c2e_s, o2e_s, e2e_s := p27_wpa_run_captured(bin, ['-p', bad_dir, '--outDir',
		os.join_path(tmp, 'out_s')], tmp, sync_env)
	assert c2e_a == 2
	assert c2e_s == 2
	assert o2e_a == o2e_s
	assert e2e_a == e2e_s
	assert o2e_a.contains('TS2322')

	// 20 rapid runs: verify exit code 2, immediate pipe EOF, and 0 zombie children.
	for _ in 0 .. 20 {
		ci, oi, _ := p27_wpa_run_captured(bin, ['-p', bad_dir, '--noEmit'], tmp, async_env)
		assert ci == 2
		assert oi.contains('TS2322')
	}
	assert p27_wpa_count_my_zombies() == 0
}
