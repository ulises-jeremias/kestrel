module fs

import os
import time

fn test_tspath_operations() {
	assert normalize_slashes('a\\b\\c.ts') == 'a/b/c.ts'
	assert combine_paths('/a/b', 'c', 'd.ts') == '/a/b/c/d.ts'
	assert combine_paths('/a/b', '/c/d.ts') == '/c/d.ts'
	assert combine_paths('c:\\foo', 'bar\\baz.ts') == 'c:/foo/bar/baz.ts'

	assert get_directory_path('/a/b/c.ts') == '/a/b'
	assert get_directory_path('/') == '/'
	assert get_base_file_name('/a/b/c.ts') == 'c.ts'
	assert get_base_file_name('/a/b/') == 'b'

	assert resolve_path('/a/b', '../c/./d.ts') == '/a/c/d.ts'
	assert resolve_path('/a/b/', './c/') == '/a/b/c/'
	assert path_is_absolute('/foo')
	assert path_is_absolute('c:/foo')
	assert !path_is_absolute('foo/bar')
	assert path_is_relative('./foo')
	assert path_is_relative('../foo')

	assert extension('/a/b/file.ts') == '.ts'
	assert extension('/a/b/file.d.ts') == '.ts'
	assert is_declaration_file_name('foo.d.ts')
	assert is_declaration_file_name('foo.d.mts')
	assert is_declaration_file_name('foo.d.css.ts')
	assert !is_declaration_file_name('foo.ts')

	assert remove_file_extension('foo.d.ts') == 'foo'
	assert remove_file_extension('foo.tsx') == 'foo'
	assert change_extension('foo.ts', '.js') == 'foo.js'
	assert change_full_extension('foo.d.ts', '.js') == 'foo.js'

	// Case folding preserving \u0130
	assert to_file_name_lower_case('Foo/Bar.TS') == 'foo/bar.ts'
	assert to_file_name_lower_case('A\u0130B') == 'a\u0130b'

	opts := ComparePathsOptions{
		use_case_sensitive_file_names: true
		current_directory:             '/proj'
	}
	assert compare_paths('/proj/a/b.ts', 'a/b.ts', opts) == 0
	assert contains_path('/proj/src', '/proj/src/index.ts', opts)
	assert !contains_path('/proj/src', '/proj/tests/index.ts', opts)
	assert get_relative_path_from_directory('/proj/src', '/proj/tests/a.ts', opts) == '../tests/a.ts'
}

fn test_os_fs_dir_cache_and_overlay_fs() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_fs_test_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(os.join_path(tmp, 'sub')) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	mut osfs := new_os_fs()
	file_a := os.join_path(tmp, 'a.ts')
	file_b := os.join_path(tmp, 'sub', 'b.ts')
	osfs.write_file(file_a, 'export const a = 1;') or { panic(err) }
	osfs.write_file(file_b, 'export const b = 2;') or { panic(err) }

	assert osfs.file_exists(file_a)
	assert osfs.directory_exists(os.join_path(tmp, 'sub'))
	assert (osfs.read_file(file_a) or { '' }) == 'export const a = 1;'

	entries := osfs.get_accessible_entries(tmp)
	assert entries.files == ['a.ts']
	assert entries.directories == ['sub']

	mut cached := new_dir_cache(osfs)
	assert cached.file_exists(file_a)
	assert cached.directory_exists(os.join_path(tmp, 'sub'))
	c_entries := cached.get_accessible_entries(tmp)
	assert c_entries.files == ['a.ts']
	cached.invalidate(file_a)
	cached.disable_and_clear()

	mut ov := new_overlay_fs(osfs, tmp)
	ov_file := os.join_path(tmp, 'virtual', 'v.ts')
	ov.set_overlay(ov_file, 'export const v = 3;', 1)
	ov.set_overlay(file_a, 'export const a = 99;', 2)

	assert ov.has_overlay(ov_file)
	assert (ov.get_overlay_version(file_a) or { 0 }) == 2
	assert (ov.read_file(file_a) or { '' }) == 'export const a = 99;'
	assert (ov.read_file(ov_file) or { '' }) == 'export const v = 3;'
	assert ov.directory_exists(os.join_path(tmp, 'virtual'))

	ov_entries := ov.get_accessible_entries(tmp)
	assert 'a.ts' in ov_entries.files
	assert 'sub' in ov_entries.directories
	assert 'virtual' in ov_entries.directories

	ov.remove_overlay(file_a)
	assert (ov.read_file(file_a) or { '' }) == 'export const a = 1;'
}

fn test_file_watcher_polling_and_inotify() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_watch_test_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	mut osfs := new_os_fs()
	mut ov := new_overlay_fs(osfs, tmp)
	f1 := combine_paths(tmp, 'main.ts')
	ov.set_overlay(f1, 'v1', 1)

	// Polling watcher on OverlayFS
	mut pw := new_polling_watcher(ov)
	pw.watch_dir(tmp, true) or { panic(err) }
	assert pw.poll_events().len == 0

	f2 := combine_paths(tmp, 'extra.ts')
	ov.set_overlay(f2, 'hello', 1)
	ov.set_overlay(f1, 'v2_longer', 2)
	evs := pw.poll_events()
	assert evs.len == 2
	pw.close()

	// Real OS inotify watcher on Linux
	$if linux {
		disk_f := os.join_path(tmp, 'disk.ts')
		mut iw := new_inotify_watcher(osfs) or { panic(err) }
		iw.watch_dir(tmp, false) or { panic(err) }
		osfs.write_file(disk_f, 'export const x = 1;') or { panic(err) }
		time.sleep(5 * time.millisecond)
		ievs := iw.poll_events()
		assert ievs.len >= 1
		iw.close()
	}
}

fn test_osfs_entries_stat_and_fast_path_ops() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_osfs_entries_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(os.join_path(tmp, 'sub')) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	mut osfs := new_os_fs()
	osfs.write_file(os.join_path(tmp, 'a.ts'), 'export const a = 1;') or { panic(err) }
	os.symlink(os.join_path(tmp, 'a.ts'), os.join_path(tmp, 'link_a.ts')) or {}
	os.symlink(os.join_path(tmp, 'sub'), os.join_path(tmp, 'link_sub')) or {}

	entries := osfs.get_accessible_entries(tmp)
	assert 'a.ts' in entries.files
	assert 'sub' in entries.directories
	if os.exists(os.join_path(tmp, 'link_a.ts')) {
		assert 'link_a.ts' in entries.symlinks
		assert 'link_a.ts' in entries.files
	}
	if os.exists(os.join_path(tmp, 'link_sub')) {
		assert 'link_sub' in entries.symlinks
		assert 'link_sub' in entries.directories
	}

	st_file := osfs.stat(os.join_path(tmp, 'a.ts'))
	assert st_file.exists && st_file.is_file && !st_file.is_dir && !st_file.is_symlink

	st_dir := osfs.stat(os.join_path(tmp, 'sub'))
	assert st_dir.exists && st_dir.is_dir && !st_dir.is_file && !st_dir.is_symlink

	assert contains_path('/a/b', '/a/b/c', ComparePathsOptions{
		use_case_sensitive_file_names: true
	})
	assert !contains_path('/a/b', '/a/bc/d', ComparePathsOptions{
		use_case_sensitive_file_names: true
	})
	assert contains_path('/A/B', '/a/b/c', ComparePathsOptions{
		use_case_sensitive_file_names: false
	})
	assert starts_with_directory('/Foo/Bar/x.ts', '/foo/bar/', false)
	assert get_declaration_emit_extension_for_path('mod.mts') == '.d.mts'
}

fn test_fast_posix_path_reduction_and_extensions() {
	assert normalize_path('/a/b/../c/./d/') == '/a/c/d/'
	assert normalize_path('/a/b/../../..') == '/'
	assert get_normalized_absolute_path('../shared/util.ts', '/ws/pkg/src') == '/ws/pkg/shared/util.ts'
	assert get_normalized_absolute_path('../../..', '/a/b') == '/'
	assert combine_path2('/ws/pkg', 'src/index.ts') == '/ws/pkg/src/index.ts'
	assert combine_path2('/ws/pkg/', 'file:///c:/foo') == 'file:///c:/foo'
	assert get_encoded_root_length('@trpc/server/adapters:foo') == 0
	assert get_encoded_root_length('https://example.com/a.ts') < 0

	// Extension fast-path vs fallback
	assert try_get_extension_from_path('/dir/foo.d.ts') == '.d.ts'
	assert try_get_extension_from_path('/dir/foo.tsx') == '.tsx'
	assert try_get_extension_from_path('/dir/foo.json') == '.json'
	assert try_get_extension_from_path('/dir/foo.css') == ''
	assert try_get_extension_from_path('/dir/noext') == ''
	assert remove_file_extension('/dir/foo.d.mts') == '/dir/foo'
	assert remove_file_extension('/dir/foo.png') == '/dir/foo.png'

	// >128 segment fallback parity
	mut deep := ''
	for i in 0 .. 140 {
		deep += '/s${i}'
	}
	deep += '/../leaf'
	norm_deep := get_normalized_absolute_path(deep, '')
	assert norm_deep.ends_with('/s138/leaf')
	assert !norm_deep.contains('s139')
}

fn test_os_fs_read_file_3syscall_boundaries() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_fs_w31_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os_fs := new_os_fs()

	// Directory returns none
	assert os_fs.read_file(tmp) == none
	// Empty file
	empty_p := os.join_path(tmp, 'empty.txt')
	os.write_file(empty_p, '') or { panic(err) }
	assert (os_fs.read_file(empty_p) or { 'fail' }) == ''
	// Exact 4096B boundary + >4096B + UTF-8 BOM + UTF-16 LE BOM
	exact4k := 'a'.repeat(4096)
	over4k := 'b'.repeat(5000)
	p4k := os.join_path(tmp, 'exact4k.txt')
	p5k := os.join_path(tmp, 'over4k.txt')
	pbom := os.join_path(tmp, 'bom.txt')
	putf16 := os.join_path(tmp, 'utf16.txt')
	os.write_file(p4k, exact4k) or { panic(err) }
	os.write_file(p5k, over4k) or { panic(err) }
	os.write_file(pbom, '\xef\xbb\xbf' + over4k) or { panic(err) }
	os.write_file(putf16, '\xff\xfeA\x00B\x00') or { panic(err) }

	assert (os_fs.read_file(p4k) or { '' }) == exact4k
	assert (os_fs.read_file(p5k) or { '' }) == over4k
	assert (os_fs.read_file(pbom) or { '' }) == over4k
	assert (os_fs.read_file(putf16) or { '' }) == 'AB'
}

fn test_os_fs_read_file_16k_boundary_and_getdents64_symlinks() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_fs_w35_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut os_fs := new_os_fs()
	for sz in [16383, 16384, 16385, 40000] {
		payload := 'x'.repeat(sz)
		p := os.join_path(tmp, 'f_${sz}.ts')
		os.write_file(p, payload) or { panic(err) }
		got := os_fs.read_file(p) or { panic('read_file failed for ${sz}') }
		assert got.len == sz
		assert got == payload
	}
	sub := os.join_path(tmp, 'sub_dir')
	os.mkdir_all(sub) or { panic(err) }
	os.symlink(os.join_path(tmp, 'f_16384.ts'), os.join_path(tmp, 'link_file.ts')) or { panic(err) }
	os.symlink(sub, os.join_path(tmp, 'link_dir')) or { panic(err) }
	entries := os_fs.get_accessible_entries(tmp)
	assert 'link_file.ts' in entries.files
	assert 'link_dir' in entries.directories
	assert entries.symlinks.len == 2
}

fn test_relative_segments_at_vector_boundaries() {
	for i in 0 .. 66 {
		base := 'a'.repeat(i)
		for part in ['//', '/./', '/../'] {
			assert has_relative_path_segment(base + part + 'file.ts')
		}
		for part in ['/.', '/..'] {
			assert has_relative_path_segment(base + part)
		}
		for part in ['/.cache/', '/..hidden/', '/.../', '/x.y/', '/'] {
			assert !has_relative_path_segment(base + part + 'file.ts')
		}
		assert has_relative_path_segment(base + '/.cache/../file.ts')
	}
}
