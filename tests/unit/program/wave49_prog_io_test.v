module program_unit_test

import os
import src.fs
import src.module as tsmod
import src.program

fn test_wave49_sharded_raw_entries_read_and_dot_tsconfig_program() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w49_unit_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	proj := os.join_path(tmp, '.work', 'app')
	src_dir := os.join_path(proj, 'src')
	sub_dir := os.join_path(src_dir, 'sub')
	link_target := os.join_path(tmp, 'external_target.ts')
	large_dir := os.join_path(proj, 'many_entries')
	os.mkdir_all(sub_dir) or { panic(err) }
	os.mkdir_all(large_dir) or { panic(err) }

	os.write_file(link_target, 'export const linked = 42;\n') or { panic(err) }
	os.write_file(os.join_path(src_dir, 'helper.ts'), 'export function add(a: number, b: number): number { return a + b; }\n') or {
		panic(err)
	}
	os.write_file(os.join_path(sub_dir, 'index.ts'), "import { add } from '../helper';\nexport const sum: number = add(1, 2);\n") or {
		panic(err)
	}
	$if linux {
		os.symlink(link_target, os.join_path(src_dir, 'link_mod.ts')) or { panic(err) }
	}
	// Large directory exceeding 64KB getdents64 head buffer (~2200 entries)
	for i in 0 .. 2200 {
		os.write_file(os.join_path(large_dir, 'entry_${i:04d}_long_name_for_overflow.txt'),
			'x') or { panic(err) }
	}

	bom_path := os.join_path(proj, 'bom_file.txt')
	os.write_file(bom_path, '\xEF\xBB\xBFhello_bom') or { panic(err) }
	big_path := os.join_path(proj, 'big_90kb.txt')
	big_body := 'x'.repeat(90000)
	os.write_file(big_path, big_body) or { panic(err) }

	cfg_path := os.join_path(proj, 'tsconfig.json')
	os.write_file(cfg_path, '{"compilerOptions":{"strict":true,"noEmit":true},"files":["src/helper.ts"],"include":["src/**/*.ts"]}') or {
		panic(err)
	}

	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	vfs := fs.VFS(sc)

	// Raw Linux ShardedDirCache.get_accessible_entries + symlinks + overflow + missing
	ent := sc.get_accessible_entries(src_dir)
	assert 'helper.ts' in ent.files
	assert 'sub' in ent.directories
	$if linux {
		assert 'link_mod.ts' in ent.files
		assert 'link_mod.ts' in ent.symlinks
	}
	large_ent := sc.get_accessible_entries(large_dir)
	assert large_ent.files.len == 2200
	miss_ent := sc.get_accessible_entries(os.join_path(proj, 'missing_folder'))
	assert miss_ent.files.len == 0
	assert miss_ent.directories.len == 0

	// Raw Linux ShardedDirCache.read_file small + BOM + >64KB + missing
	bom_txt := sc.read_file(bom_path) or { panic('expected bom file') }
	assert bom_txt == 'hello_bom'
	big_txt := sc.read_file(big_path) or { panic('expected big file') }
	assert big_txt == big_body
	assert sc.read_file(os.join_path(proj, 'absent.txt')) == none
	assert sc.read_file(src_dir) == none

	// End-to-end tsconfig + create_program inside `/.work/` path
	ext_cache := tsmod.new_extended_config_cache()
	parsed := tsmod.parse_tsconfig(cfg_path, vfs, proj, none, ext_cache)
	assert parsed.errors.len == 0
	assert parsed.literal_file_names_len == 1
	assert parsed.file_names.len >= 2

	mut prog := program.create_program(program.ProgramOptions{
		root_names:             parsed.file_names
		literal_file_names_len: parsed.literal_file_names_len
		options:                parsed.compiler_options
		fsys:                   vfs
		sharded_fs_cache:       sc
		current_dir:            proj
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(true)
	assert diags.len == 0
}
