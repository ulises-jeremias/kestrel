module program_unit_test

import os
import src.fs
import src.module as tsmod
import src.program
import sync

fn test_w59_lazy_option_tables_concurrent_and_lib_map_parity() {
	assert tsmod.lib_map_entries.len == 116
	assert (tsmod.get_lib_file_name('es2026.json') or { '' }) == 'lib.es2026.json.d.ts'
	assert (tsmod.get_lib_file_name('ESNext') or { '' }) == 'lib.esnext.d.ts'
	assert tsmod.format_enum_valid_keys('target').contains("'es2026'")
	assert tsmod.format_enum_valid_keys('lib').contains("'esnext.temporal'")
	assert tsmod.format_enum_valid_keys('nonexistent') == ''

	disk := fs.new_os_fs_with_case(true)
	mut threads := []thread bool{cap: 8}
	for tid in 0 .. 8 {
		threads << spawn fn [disk, tid] () bool {
			res := tsmod.parse_command_line(['--noEmit', '--target', 'es2026', '--module', 'nodenext',
				'src/main_${tid}.ts'], disk, '/w59')
			if res.errors.len != 0 || res.compiler_options.target != .es2026
				|| res.compiler_options.module != .nodenext {
				return false
			}
			bres := tsmod.parse_build_command_line(['-b', '--verbose', 'pkg_${tid}'],
				disk, '/w59')
			if bres.errors.len != 0 || !bres.build_options.verbose.is_true() {
				return false
			}
			c_decls := tsmod.options_declarations()
			b_decls := tsmod.build_options_declarations()
			w_decls := tsmod.watch_options_declarations()
			t_decls := tsmod.type_acquisition_declarations()
			return c_decls.len > 100 && b_decls.len > 10 && w_decls.len >= 6 && t_decls.len >= 3
		}()
	}
	for th in threads {
		ok := th.wait()
		assert ok
	}
}

fn test_w59_klib_skip_flows_directives_and_small_snapshot() {
	root := os.join_path(os.temp_dir(), 'kestrel_w59_klib_${os.getpid()}')
	os.rmdir_all(root) or {}
	os.mkdir_all(root) or { assert false }
	defer {
		os.rmdir_all(root) or {}
	}

	lib_path := os.join_path(root, 'lib.es5.d.ts')
	lib_text := '// @ts-ignore\n/// <amd-module name="w59lib" />\ndeclare const w59Val: number;\n'
	main_path := os.join_path(root, 'main.ts')
	os.write_file(lib_path, lib_text) or { assert false }
	os.write_file(main_path, 'export const x = w59Val;\n') or { assert false }

	fsys := fs.new_os_fs_with_case(true)
	cache_dir := os.join_path(root, 'cache')
	mut store := program.new_lib_snapshot_store(cache_dir)

	opts_full := tsmod.CompilerOptions{
		target:         .es2026
		lib:            ['lib.es5.d.ts']
		skip_lib_check: .ts_false
	}
	mut prog1 := program.create_program(program.ProgramOptions{
		root_names:  [main_path]
		options:     opts_full
		fsys:        fs.VFS(fsys)
		current_dir: root
		lib_dir:     root
		lib_cache:   store
	})
	assert prog1.files.len == 2
	assert prog1.files[0].comment_directives.len >= 1

	// Fresh disk-only snapshot store loads `.klib` directly with skip_flows=true and skips directives
	mut store_disk := &program.LibSnapshotStore{
		cache_dir:      cache_dir
		enabled:        true
		keep_in_memory: false
	}
	opts_skip := tsmod.CompilerOptions{
		target:         .es2026
		lib:            ['lib.es5.d.ts']
		skip_lib_check: .ts_true
		no_emit:        .ts_true
	}
	mut prog2 := program.create_program(program.ProgramOptions{
		root_names:  [main_path]
		options:     opts_skip
		fsys:        fs.VFS(fsys)
		current_dir: root
		lib_dir:     root
		lib_cache:   store_disk
	})
	assert prog2.files.len == 2
	assert prog2.files[0].comment_directives.len == 0

	// Third program with list_files_only exercises small `<4096` `.klib` pread path
	opts_lo := tsmod.CompilerOptions{
		target:          .es2026
		lib:             ['lib.es5.d.ts']
		list_files_only: .ts_true
		no_emit:         .ts_true
	}
	mut prog3 := program.create_program(program.ProgramOptions{
		root_names:  [main_path]
		options:     opts_lo
		fsys:        fs.VFS(fsys)
		current_dir: root
		lib_dir:     root
		lib_cache:   store_disk
	})
	assert prog3.files.len == 2
}

fn test_w59_sharded_dir_cache_accessible_entries_concurrent() {
	root := os.join_path(os.temp_dir(), 'kestrel_w59_ent_${os.getpid()}')
	os.rmdir_all(root) or {}
	dir_ok := os.join_path(root, 'src')
	dir_miss := os.join_path(root, 'missing_dir')
	os.mkdir_all(os.join_path(dir_ok, 'zdir')) or { assert false }
	os.mkdir_all(os.join_path(dir_ok, 'adir')) or { assert false }
	os.write_file(os.join_path(dir_ok, 'b.ts'), 'export const b = 1;') or { assert false }
	os.write_file(os.join_path(dir_ok, 'a.ts'), 'export const a = 2;') or { assert false }
	defer {
		os.rmdir_all(root) or {}
	}

	mut cache := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		cache.free()
	}
	mut wg := sync.new_waitgroup()
	wg.add(6)
	for i in 0 .. 6 {
		spawn fn [mut cache, dir_ok, dir_miss, mut wg, i] () {
			defer {
				wg.done()
			}
			ent := cache.get_accessible_entries(if (i & 1) == 0 { dir_ok } else { dir_ok + '/' })
			assert ent.files == ['a.ts', 'b.ts']
			assert ent.directories == ['adir', 'zdir']
			miss := cache.get_accessible_entries(dir_miss)
			assert miss.files.len == 0 && miss.directories.len == 0
		}()
	}
	wg.wait()
}
