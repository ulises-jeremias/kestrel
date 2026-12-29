module main

import os
import src.fs
import src.module as tsmod
import src.program
import sync
import sync.stdatomic
import time

struct CountingDelayVFS {
	base fs.VFS
mut:
	probe_count i64
	read_count  i64
	delay_first bool
}

fn (v &CountingDelayVFS) use_case_sensitive_file_names() bool {
	return v.base.use_case_sensitive_file_names()
}

fn (v &CountingDelayVFS) file_exists(path string) bool {
	mut self := unsafe { v }
	if path.contains('sf_probe_target') {
		n := stdatomic.add_i64(&self.probe_count, 1)
		if self.delay_first && n == 1 {
			time.sleep(5 * time.millisecond)
		}
	}
	return self.base.file_exists(path)
}

fn (v &CountingDelayVFS) directory_exists(path string) bool {
	return v.base.directory_exists(path)
}

fn (v &CountingDelayVFS) read_file(path string) ?string {
	mut self := unsafe { v }
	if path.contains('sf-pkg/package.json') {
		n := stdatomic.add_i64(&self.read_count, 1)
		if self.delay_first && n == 1 {
			time.sleep(5 * time.millisecond)
		}
	}
	return self.base.read_file(path)
}

fn (mut v CountingDelayVFS) write_file(path string, data string) ! {
	v.base.write_file(path, data)!
}

fn (mut v CountingDelayVFS) remove(path string) ! {
	v.base.remove(path)!
}

fn (v &CountingDelayVFS) realpath(path string) string {
	return v.base.realpath(path)
}

fn (v &CountingDelayVFS) stat(path string) fs.FileStat {
	return v.base.stat(path)
}

fn (mut v CountingDelayVFS) get_accessible_entries(path string) fs.AccessibleEntries {
	return v.base.get_accessible_entries(path)
}

fn test_pr5_cross_worker_singleflight_import_miss_dedup() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_pr5_sf_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	src_a := os.join_path(tmp, 'src', 'a')
	src_b := os.join_path(tmp, 'src', 'b')
	pkg_dir := os.join_path(tmp, 'node_modules', 'sf-pkg')
	os.mkdir_all(src_a) or { panic(err) }
	os.mkdir_all(src_b) or { panic(err) }
	os.mkdir_all(pkg_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(pkg_dir, 'package.json'), '{"name":"sf-pkg","version":"1.0.0","types":"./index.d.ts"}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(pkg_dir, 'index.d.ts'), 'export declare const sfVal: number;\n') or {
		panic(err)
	}
	target_rel := os.join_path(src_a, 'sf_probe_target.ts')
	os.write_file(target_rel, 'export const t = 1;\n') or { panic(err) }
	file_a := os.join_path(src_a, 'entry.ts')
	file_b := os.join_path(src_b, 'entry.ts')
	os.write_file(file_a, 'export const a = 1;\n') or { panic(err) }
	os.write_file(file_b, 'export const b = 2;\n') or { panic(err) }

	// Same-dir simultaneous relative miss -> singleflight deduplicates to 1 resolution
	mut cvfs := &CountingDelayVFS{
		base:        fs.new_os_fs()
		delay_first: true
	}
	opts := tsmod.CompilerOptions{
		module:            .commonjs
		module_resolution: .node10
		target:            .es2022
		no_lib:            .ts_true
	}
	mut resolver := tsmod.new_module_resolver(fs.VFS(cvfs), tmp, opts)
	defer {
		resolver.clear_caches()
	}

	mut wg := sync.new_waitgroup()
	mut ready := i64(0)
	mut ok_results := []bool{len: 8}
	mut resolved_paths := []string{len: 8}
	mut miss_results := []bool{len: 8}
	wg.add(8)
	for wi in 0 .. 8 {
		spawn fn (idx int, mut r tsmod.ModuleResolver, fa string, mut ready_ptr &i64, mut oks []bool, mut paths []string, mut misses []bool, mut w sync.WaitGroup) {
			defer {
				w.done()
			}
			stdatomic.add_i64(ready_ptr, 1)
			for stdatomic.load_i64(ready_ptr) < 8 {
			}
			mut out := tsmod.ResolvedModule{}
			oks[idx] = r.resolve_module_name_into('./sf_probe_target', fa, .commonjs,
				none, mut out)
			paths[idx] = out.resolved_file_name

			mut miss_out := tsmod.ResolvedModule{}
			misses[idx] = r.resolve_module_name_into('./definitely_missing_pr5', fa, .commonjs,
				none, mut miss_out)
		}(wi, mut resolver, file_a, mut &ready, mut ok_results, mut resolved_paths, mut
			miss_results, mut wg)
	}
	wg.wait()

	for wi in 0 .. 8 {
		assert ok_results[wi]
		assert resolved_paths[wi] == target_rel
		assert !miss_results[wi]
	}
	// Only the singleflight leader should have probed sf_probe_target.
	assert stdatomic.load_i64(&cvfs.probe_count) == 1

	// Cross-directory non-relative miss across sibling dirs -> singleflight on nonrel deduplicates package.json reads
	mut wg2 := sync.new_waitgroup()
	mut ready2 := i64(0)
	mut pkg_oks := []bool{len: 8}
	mut pkg_paths := []string{len: 8}
	wg2.add(8)
	for wi in 0 .. 8 {
		cf := if (wi & 1) == 0 { file_a } else { file_b }
		spawn fn (idx int, mut r tsmod.ModuleResolver, f string, mut ready_ptr &i64, mut oks []bool, mut paths []string, mut w sync.WaitGroup) {
			defer {
				w.done()
			}
			stdatomic.add_i64(ready_ptr, 1)
			for stdatomic.load_i64(ready_ptr) < 8 {
			}
			mut out := tsmod.ResolvedModule{}
			oks[idx] = r.resolve_module_name_into('sf-pkg', f, .commonjs, none, mut out)
			paths[idx] = out.resolved_file_name
		}(wi, mut resolver, cf, mut &ready2, mut pkg_oks, mut pkg_paths, mut wg2)
	}
	wg2.wait()
	expected_pkg_dts := os.join_path(pkg_dir, 'index.d.ts')
	for wi in 0 .. 8 {
		assert pkg_oks[wi]
		assert pkg_paths[wi] == expected_pkg_dts
	}
	assert stdatomic.load_i64(&cvfs.read_count) == 1
}

fn test_pr5_resolution_key_conditions_redirect_and_fs_generation() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_pr5_keys_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	pkg_dir := os.join_path(tmp, 'node_modules', 'cond-pkg')
	src_dir := os.join_path(tmp, 'src')
	os.mkdir_all(pkg_dir) or { panic(err) }
	os.mkdir_all(src_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(pkg_dir, 'package.json'), '{"name":"cond-pkg","version":"1.0.0","exports":{".":{"custom-a":"./a.d.ts","import":"./esm.d.ts","require":"./cjs.d.ts"}}}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(pkg_dir, 'esm.d.ts'), 'export const esm = 1;\n') or { panic(err) }
	os.write_file(os.join_path(pkg_dir, 'cjs.d.ts'), 'export const cjs = 1;\n') or { panic(err) }
	os.write_file(os.join_path(pkg_dir, 'a.d.ts'), 'export const a = 1;\n') or { panic(err) }
	entry := os.join_path(src_dir, 'index.ts')
	os.write_file(entry, 'export const x = 1;\n') or { panic(err) }

	mut sc := program.new_sharded_dir_cache(fs.new_os_fs())
	defer {
		sc.free()
	}
	opts := tsmod.CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		target:            .es2022
		no_lib:            .ts_true
	}
	mut resolver := tsmod.new_module_resolver(fs.VFS(sc), tmp, opts)
	resolver.set_fs_generation_ptr(sc.fs_generation_ptr())
	defer {
		resolver.clear_caches()
	}

	mut out_esm := tsmod.ResolvedModule{}
	assert resolver.resolve_module_name_into('cond-pkg', entry, .esnext, none, mut out_esm)
	assert out_esm.resolved_file_name == os.join_path(pkg_dir, 'esm.d.ts')

	mut out_cjs := tsmod.ResolvedModule{}
	assert resolver.resolve_module_name_into('cond-pkg', entry, .commonjs, none, mut out_cjs)
	assert out_cjs.resolved_file_name == os.join_path(pkg_dir, 'cjs.d.ts')

	// Project redirect with different custom_conditions must not collide in cache
	redir := tsmod.ResolvedProjectRef{
		config_name:      os.join_path(tmp, 'tsconfig.custom.json')
		compiler_options: tsmod.CompilerOptions{
			module:            .nodenext
			module_resolution: .nodenext
			custom_conditions: ['custom-a']
		}
	}
	mut out_redir := tsmod.ResolvedModule{}
	assert resolver.resolve_module_name_into('cond-pkg', entry, .esnext, redir, mut out_redir)
	assert out_redir.resolved_file_name == os.join_path(pkg_dir, 'a.d.ts')

	// Negative -> positive cache invalidation via fs_generation bump
	late_file := os.join_path(src_dir, 'late_added.ts')
	mut out_late := tsmod.ResolvedModule{}
	assert !resolver.resolve_module_name_into('./late_added.js', entry, .esnext, none, mut
		out_late)
	os.write_file(late_file, 'export const late = 1;\n') or { panic(err) }
	sc.invalidate(late_file)
	assert resolver.resolve_module_name_into('./late_added.js', entry, .esnext, none, mut
		out_late)
	assert out_late.resolved_file_name == late_file

	// Positive -> negative invalidation via remove + fs_generation bump
	os.rm(late_file) or { panic(err) }
	sc.invalidate(late_file)
	mut out_gone := tsmod.ResolvedModule{}
	assert !resolver.resolve_module_name_into('./late_added.js', entry, .esnext, none, mut
		out_gone)
}

fn test_pr5_single_threaded_parity_and_trace_resolution_determinism() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_pr5_parity_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(os.join_path(tmp, 'sub')) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(tmp, 'data.json'), '{"v": 42}\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'sub', 'helper.ts'), 'export const h = 1;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'b.ts'), 'import { h } from "./sub/helper";\nimport d from "./data.json";\nexport const b = h + d.v;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'a.ts'), 'import { b } from "./b";\nimport { h } from "./sub/helper";\nimport d from "./data.json";\nexport const a = b + h + d.v;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'c.ts'), 'import { h } from "./sub/helper";\nimport "./missing_mod";\nexport const c = h;\n') or {
		panic(err)
	}
	roots := [os.join_path(tmp, 'a.ts'), os.join_path(tmp, 'c.ts')]

	mut multi_files := []string{}
	mut single_files := []string{}
	mut multi_diag_cnt := 0
	mut single_diag_cnt := 0

	for st in [false, true] {
		mut p := program.create_program(program.ProgramOptions{
			root_names:  roots
			options:     tsmod.CompilerOptions{
				module:              .commonjs
				module_resolution:   .node10
				target:              .es2022
				no_lib:              .ts_true
				no_emit:             .ts_true
				resolve_json_module: .ts_false
				single_threaded:     if st { .ts_true } else { .ts_false }
			}
			current_dir: tmp
		})
		for sf in p.files {
			if st {
				single_files << sf.file_name
			} else {
				multi_files << sf.file_name
			}
		}
		diags := p.check_and_emit(true)
		if st {
			single_diag_cnt = diags.len
		} else {
			multi_diag_cnt = diags.len
		}
		p.free()
	}
	assert multi_files == single_files
	assert multi_diag_cnt == single_diag_cnt
	assert multi_diag_cnt > 0

	// traceResolution determinism across repeated runs
	mut trace1 := []string{}
	mut trace2 := []string{}
	for run in 0 .. 2 {
		mut p := program.create_program(program.ProgramOptions{
			root_names:  roots
			options:     tsmod.CompilerOptions{
				module:            .commonjs
				module_resolution: .node10
				target:            .es2022
				no_lib:            .ts_true
				no_emit:           .ts_true
				trace_resolution:  .ts_true
			}
			current_dir: tmp
		})
		if run == 0 {
			trace1 = p.trace_lines.clone()
		} else {
			trace2 = p.trace_lines.clone()
		}
		p.free()
	}
	assert trace1.len > 0
	assert trace1 == trace2
}

fn test_pr5_lazy_getdents64_unsorted_then_sorted_and_negative_memo() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_pr5_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	sub := os.join_path(tmp, 'sub_z')
	os.mkdir_all(sub) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	for name in ['z.ts', 'a.ts', 'm.ts', 'b.ts'] {
		os.write_file(os.join_path(tmp, name), 'export const x = 1;\n') or { panic(err) }
	}

	mut sc := program.new_sharded_dir_cache(fs.new_os_fs())
	defer {
		sc.free()
	}
	gen0 := sc.fs_generation()

	// Unsorted lookup populates cache without breaking subsequent sorted enumeration
	unsorted := sc.get_accessible_entries_unsorted(tmp)
	assert unsorted.files.len == 4
	assert 'a.ts' in unsorted.files
	assert 'z.ts' in unsorted.files
	assert unsorted.directories == ['sub_z']

	sorted := sc.get_accessible_entries(tmp)
	assert sorted.files == ['a.ts', 'b.ts', 'm.ts', 'z.ts']
	assert sorted.directories == ['sub_z']

	// Negative dir memoization + invalidation on creation
	absent := os.join_path(tmp, 'no_such_dir')
	miss := sc.get_accessible_entries_unsorted(absent)
	assert miss.files.len == 0 && miss.directories.len == 0
	assert sc.fs_generation() == gen0

	os.mkdir_all(absent) or { panic(err) }
	os.write_file(os.join_path(absent, 'found.ts'), 'export const f = 1;\n') or { panic(err) }
	sc.invalidate(absent)
	assert sc.fs_generation() > gen0

	after := sc.get_accessible_entries(absent)
	assert after.files == ['found.ts']
}
