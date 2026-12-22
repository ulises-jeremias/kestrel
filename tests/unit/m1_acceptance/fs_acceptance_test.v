module m1_acceptance

import os
import src.fs

fn test_tspath_unc_posix_dos_urls_relative_dots_and_extensions() {
	// Root lengths & path classification: POSIX, UNC, DOS, untitled, URLs (matching TS7 GetEncodedRootLength)
	assert fs.get_root_length('/') == 1
	assert fs.get_root_length('/usr/local/bin') == 1
	assert fs.get_root_length('//server/share/dir/file.ts') == 9
	assert fs.get_root_length('\\\\server\\share\\dir\\file.ts') == 9
	assert fs.get_root_length('//server') == 8
	assert fs.get_root_length('C:/') == 3
	assert fs.get_root_length('C:\\foo') == 3
	assert fs.get_root_length('C:') == 2
	assert fs.get_root_length('^/untitled/ts-1') == 2
	assert fs.is_dynamic_file_name('^/untitled/ts-1')
	assert fs.is_url('https://example.com/a/b.ts')
	assert fs.get_root_length('file:///C:/proj/a.ts') == 11
	assert fs.get_root_length('file:///C%3A/proj/a.ts') == 13
	assert fs.is_disk_path_root('/')
	assert fs.is_disk_path_root('C:/')
	assert fs.is_disk_path_root('//server/')
	assert !fs.is_disk_path_root('/a')

	// UNC normalization & directory/base extraction
	assert fs.normalize_path('//server/share/a/../b/./c.ts') == '//server/share/b/c.ts'
	assert fs.normalize_path('\\\\server\\share\\a\\..\\b\\c.ts') == '//server/share/b/c.ts'
	assert fs.get_directory_path('//server/share/dir/file.ts') == '//server/share/dir'
	assert fs.get_directory_path('//server/') == '//server/'
	assert fs.get_base_file_name('//server/share/dir/file.ts') == 'file.ts'
	assert fs.get_base_file_name('//server/') == ''

	// Relative & dot segments
	assert fs.path_is_relative('.')
	assert fs.path_is_relative('..')
	assert fs.path_is_relative('./foo')
	assert fs.path_is_relative('../foo')
	assert fs.path_is_relative('.\\foo')
	assert fs.path_is_relative('..\\foo')
	assert !fs.path_is_relative('foo/bar')
	assert !fs.path_is_relative('...foo')
	assert fs.normalize_path('./a/b/../c/./d.ts') == 'a/c/d.ts'
	assert fs.normalize_path('a/b/../../c.ts') == 'c.ts'
	assert fs.normalize_path('../../a/b/../c.ts') == '../../a/c.ts'
	assert fs.normalize_path('/a/b/../../../../c.ts') == '/c.ts'
	assert fs.get_normalized_absolute_path('../lib/index.ts', '/workspace/packages/app') == '/workspace/packages/lib/index.ts'
	assert fs.combine_paths('/workspace/app', '', './src', '../dist/index.js') == '/workspace/app/./src/../dist/index.js'
	assert fs.resolve_path('/workspace/app', './src', '../dist/index.js') == '/workspace/app/dist/index.js'

	// node_modules & directory containment / relative path generation
	cs_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: true
		current_directory: '/repo/packages/app'
	}
	ci_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: false
		current_directory: '/repo/packages/app'
	}
	nm_pkg := '/repo/node_modules/@scope/pkg/dist/index.d.mts'
	assert fs.contains_path('/repo/node_modules', nm_pkg, cs_opts)
	assert !fs.contains_path('/repo/node_modules_other', nm_pkg, cs_opts)
	assert fs.starts_with_directory(nm_pkg, '/repo/node_modules/@scope/pkg', true)
	assert fs.starts_with_directory(nm_pkg, '/REPO/NODE_MODULES/@SCOPE/PKG', false)
	assert !fs.starts_with_directory(nm_pkg, '/REPO/NODE_MODULES/@SCOPE/PKG', true)
	assert fs.compare_paths('/repo/packages/app/src/a.ts', 'src/a.ts', cs_opts) == 0
	assert fs.compare_paths('/repo/packages/app/SRC/a.ts', 'src/a.ts', ci_opts) == 0
	assert fs.compare_paths('/repo/packages/app/SRC/a.ts', 'src/a.ts', cs_opts) != 0

	assert fs.get_relative_path_from_directory('/repo/packages/app', nm_pkg, cs_opts) == '../../node_modules/@scope/pkg/dist/index.d.mts'
	assert fs.get_relative_path_from_file('/repo/packages/app/src/index.ts', '/repo/packages/app/src/util.ts',
		cs_opts) == './util.ts'
	assert fs.convert_to_relative_path('/repo/packages/app/src/index.ts', cs_opts) == 'src/index.ts'
	assert fs.ensure_path_is_non_module_name('pkg/sub') == './pkg/sub'
	assert fs.ensure_path_is_non_module_name('./pkg/sub') == './pkg/sub'
	assert fs.is_external_module_name_relative('./x')
	assert fs.is_external_module_name_relative('../x')
	assert fs.is_external_module_name_relative('/x')
	assert !fs.is_external_module_name_relative('@scope/pkg')

	// .d.mts, .d.cts, .d.ts, .d.css.ts, .mts, .cts, .mjs, .cjs
	assert fs.is_declaration_file_name('/nm/pkg/index.d.mts')
	assert fs.is_declaration_file_name('/nm/pkg/index.d.cts')
	assert fs.is_declaration_file_name('/nm/pkg/index.d.ts')
	assert fs.is_declaration_file_name('/src/app.module.css.d.css.ts')
	assert !fs.is_declaration_file_name('/src/index.mts')
	assert fs.get_declaration_file_extension('/nm/pkg/index.d.mts') == '.d.mts'
	assert fs.get_declaration_file_extension('/nm/pkg/index.d.cts') == '.d.cts'
	assert fs.get_declaration_file_extension('/src/a.d.css.ts') == '.d.css.ts'
	assert fs.has_ts_file_extension('a.mts')
	assert fs.has_ts_file_extension('a.cts')
	assert fs.has_ts_file_extension('a.d.mts')
	assert fs.has_implementation_ts_file_extension('a.mts')
	assert fs.has_implementation_ts_file_extension('a.cts')
	assert !fs.has_implementation_ts_file_extension('a.d.mts')
	assert !fs.has_implementation_ts_file_extension('a.d.cts')
	assert fs.has_js_file_extension('a.mjs')
	assert fs.has_js_file_extension('a.cjs')
	assert fs.has_json_file_extension('package.json')
	assert fs.remove_file_extension('foo.d.mts') == 'foo'
	assert fs.remove_file_extension('foo.d.cts') == 'foo'
	assert fs.remove_file_extension('foo.mts') == 'foo'
	assert fs.remove_any_file_extension('foo.yaml') == 'foo'
	assert fs.change_extension('foo.mts', '.mjs') == 'foo.mjs'
	assert fs.change_full_extension('foo.d.mts', '.mts') == 'foo.mts'
	assert fs.get_declaration_emit_extension_for_path('a.mts') == '.d.mts'
	assert fs.get_declaration_emit_extension_for_path('a.mjs') == '.d.mts'
	assert fs.get_declaration_emit_extension_for_path('a.cts') == '.d.cts'
	assert fs.get_declaration_emit_extension_for_path('a.cjs') == '.d.cts'
	assert fs.get_declaration_emit_extension_for_path('a.ts') == '.d.ts'
	assert fs.get_declaration_emit_extension_for_path('a.css') == '.d.css.ts'

	// Case canonicalization including Turkish U+0130 preservation
	assert fs.to_file_name_lower_case('Node_Modules/Pkg/Index.D.MTS') == 'node_modules/pkg/index.d.mts'
	assert fs.to_file_name_lower_case('İzmir.TS') == 'İzmir.ts'
	assert fs.to_path('src/../dist/./out.d.mts', '/Workspace/App', false) == '/workspace/app/dist/out.d.mts'

	// Extension boundary: exact extension stem (".ts" has no basename stem) & mismatched roots
	assert !fs.file_extension_is('.ts', '.ts')
	assert !fs.has_ts_file_extension('.ts')
	assert fs.get_relative_path_from_directory('C:/a', '/b', cs_opts) == '/b'
}

fn test_os_fs_and_dir_cache_operations_and_concurrency() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_m1_osfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	mut osfs := fs.new_os_fs()
	mut cache := fs.new_dir_cache(osfs)

	nested := os.join_path(tmp, 'node_modules', 'pkg', 'index.d.mts')
	osfs.write_file(nested, 'export declare const v: number;\n') or { panic(err) }

	// First queries populate cache
	assert cache.file_exists(nested)
	assert cache.directory_exists(os.join_path(tmp, 'node_modules', 'pkg'))
	st := cache.stat(nested)
	assert st.exists && st.is_file && !st.is_dir && st.size == 32
	assert cache.realpath(nested) != ''
	entries := cache.get_accessible_entries(os.join_path(tmp, 'node_modules', 'pkg'))
	assert entries.files == ['index.d.mts']

	// Remove directly on osfs (bypassing cache): DirCache retains stale cached positive hit
	osfs.remove(nested) or { panic(err) }
	assert cache.file_exists(nested)
	cache.invalidate(nested)
	assert !cache.file_exists(nested)

	// Write via cache invalidates automatically
	cache.write_file(nested, 'export declare const v2: string;\n') or { panic(err) }
	assert cache.file_exists(nested)
	assert (cache.read_file(nested) or { '' }) == 'export declare const v2: string;\n'

	// Symlink realpath & accessible entries
	$if linux {
		link_path := os.join_path(tmp, 'node_modules', 'pkg', 'link.d.mts')
		os.symlink(nested, link_path) or {}
		if os.is_link(link_path) {
			assert cache.realpath(link_path) == cache.realpath(nested)
			mut cached2 := fs.new_dir_cache(osfs)
			e2 := cached2.get_accessible_entries(os.join_path(tmp, 'node_modules', 'pkg'))
			assert 'link.d.mts' in e2.symlinks
		}
	}

	// Concurrent reads/writes/invalidations on DirCache under -race
	mut threads := []thread{}
	for t in 0 .. 6 {
		threads << spawn fn [mut cache, tmp, t] () {
			f := os.join_path(tmp, 'conc_${t}.ts')
			for round in 0 .. 25 {
				cache.write_file(f, 'export const r = ${round};') or { panic(err) }
				assert cache.file_exists(f)
				_ = cache.stat(f)
				_ = cache.get_accessible_entries(tmp)
				assert (cache.read_file(f) or { '' }) == 'export const r = ${round};'
				cache.invalidate(f)
			}
			cache.remove(f) or {}
		}()
	}
	threads.wait()

	cache.disable_and_clear()
	assert !cache.file_exists(os.join_path(tmp, 'conc_0.ts'))
	cache.enable()
}

fn test_overlay_fs_concurrent_reads_writes_and_snapshot_isolation() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_m1_overlay_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(os.join_path(tmp, 'src')) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	mut osfs := fs.new_os_fs()
	mut cache := fs.new_dir_cache(osfs)
	disk_a := fs.resolve_path(tmp, 'src', 'a.ts')
	disk_b := fs.resolve_path(tmp, 'src', 'b.ts')
	osfs.write_file(disk_a, 'export const a = "disk";') or { panic(err) }
	osfs.write_file(disk_b, 'export const b = "disk";') or { panic(err) }

	// Two independent OverlayFS snapshots backed by the same base DirCache/OsFS
	mut ov1 := fs.new_overlay_fs(cache, tmp)
	mut ov2 := fs.new_overlay_fs(cache, tmp)

	// Virtual edits and tombstones in ov1 must not affect ov2 or disk
	ov1.set_overlay(disk_a, 'export const a = "ov1";', 1)
	ov1.remove(disk_b) or { panic(err) }
	ov1_new := fs.resolve_path(tmp, 'virtual', 'extra.ts')
	ov1.set_overlay(ov1_new, 'export const extra = 1;', 1)

	assert (ov1.read_file(disk_a) or { '' }) == 'export const a = "ov1";'
	assert ov1.read_file(disk_b) == none
	assert !ov1.file_exists(disk_b)
	assert ov1.file_exists(ov1_new)
	assert ov1.directory_exists(fs.resolve_path(tmp, 'virtual'))
	assert ov1.stat(disk_b) == fs.FileStat{}
	assert ov1.stat(ov1_new).size == 23

	ov1_src_entries := ov1.get_accessible_entries(fs.resolve_path(tmp, 'src'))
	assert ov1_src_entries.files == ['a.ts']

	// ov2 remains completely isolated and sees unmodified base files
	assert (ov2.read_file(disk_a) or { '' }) == 'export const a = "disk";'
	assert (ov2.read_file(disk_b) or { '' }) == 'export const b = "disk";'
	assert !ov2.has_overlay(ov1_new)
	assert !ov2.directory_exists(fs.resolve_path(tmp, 'virtual'))
	assert ov2.get_accessible_entries(fs.resolve_path(tmp, 'src')).files == ['a.ts', 'b.ts']
	assert (osfs.read_file(disk_a) or { '' }) == 'export const a = "disk";'
	assert osfs.file_exists(disk_b)

	// Concurrent readers & writers on a shared OverlayFS under -race
	mut shared_ov := fs.new_overlay_fs(cache, tmp)
	shared_ov.set_overlay(disk_a, 'init', 1)

	mut threads := []thread{}
	for t in 0 .. 8 {
		threads << spawn fn [mut shared_ov, tmp, disk_a, t] () {
			own := fs.resolve_path(tmp, 'concurrent', 'worker_${t}.ts')
			for step in 1 .. 60 {
				content := 'worker=${t};step=${step};'
				shared_ov.set_overlay(own, content, i32(step))
				assert shared_ov.has_overlay(own)
				assert (shared_ov.get_overlay_version(own) or { -1 }) == i32(step)
				assert (shared_ov.read_file(own) or { '' }) == content
				// Concurrent reads against shared file & directory listing
				_ = shared_ov.read_file(disk_a)
				_ = shared_ov.file_exists(disk_a)
				_ = shared_ov.directory_exists(fs.resolve_path(tmp, 'concurrent'))
				_ = shared_ov.stat(own)
				_ = shared_ov.overlay_paths()
				_ = shared_ov.get_accessible_entries(fs.resolve_path(tmp, 'concurrent'))
			}
			shared_ov.write_file(own, 'final_${t}') or { panic(err) }
			assert (shared_ov.get_overlay_version(own) or { 0 }) == 60
		}()
	}
	threads.wait()

	paths := shared_ov.overlay_paths()
	assert paths.len == 9 // disk_a + 8 worker files
	shared_ov.clear_overlays()
	assert shared_ov.overlay_paths().len == 0
	assert (shared_ov.read_file(disk_a) or { '' }) == 'export const a = "disk";'
}
