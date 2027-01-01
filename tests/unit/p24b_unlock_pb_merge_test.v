module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn test_parse_worker_count_unlocks_above_8_and_respects_flags() {
	assert program.parse_worker_count_for_program(10, 10000, true, false, false, true) == 1
	assert program.parse_worker_count_for_program(12, 10000, false, true, false, true) == 1
	assert program.parse_worker_count_for_program(10, 10000, false, false, false, true) == 10
	assert program.parse_worker_count_for_program(12, 10000, false, false, false, true) == 12
	assert program.parse_worker_count_for_program(16, 4096, false, false, false, true) == 16
	assert program.parse_worker_count_for_program(12, 4095, false, false, false, true) == 8
	assert program.parse_worker_count_for_program(12, 10000, false, false, false, false) == 8
	assert program.parse_worker_count_for_program(6, 10000, false, false, false, false) == 6
	assert program.parse_worker_count_for_program(0, 10000, false, false, false, true) == 1
	assert program.parse_worker_count_for_program(12, 10, false, false, true, true) == 4
	assert program.parse_worker_count_for_program(12, 100, false, false, true, false) == 12
	assert program.parse_worker_count_for_program(3, 10, false, false, true, true) == 3
}

fn test_merge_worker_count_and_sym_arena_populate_thresholds() {
	assert checker.merge_worker_count_for_env(12, 64, 50_000) == 1
	assert checker.merge_worker_count_for_env(12, 200, 10_000) == 1
	assert checker.merge_worker_count_for_env(12, 200, 50_000) == 2
	assert checker.merge_worker_count_for_env(12, 300, 50_000) == 4
	assert checker.merge_worker_count_for_env(12, 200, 300_000) == 6
	assert checker.merge_worker_count_for_env(12, 10_000, 2_600_000) == 6
	assert checker.merge_worker_count_for_env(4, 10_000, 2_600_000) == 4
	assert checker.merge_worker_count_for_env(1, 10_000, 2_600_000) == 1

	assert !checker.should_populate_sym_arena(1_048_576)
	assert checker.should_populate_sym_arena(2_097_152)
	assert checker.should_populate_sym_arena(64 * 1024 * 1024)
	assert !checker.should_populate_sym_arena(80 * 1024 * 1024)
	assert !checker.should_populate_sym_arena(114 * 1024 * 1024)
}

fn test_resolve_import_node_uses_live_sf_imports_without_building_specs_map() {
	atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	opts := tsmod.CompilerOptions{}
	mut sf1 := &ast.SourceFileData{}
	parser.parse_source_file_into(mut sf1, ast.SourceFileParseOptions{
		file_name: '/proj/a.ts'
		path:      '/proj/a.ts'
	}, 'import { x } from "./b"; export const y = x;\n', .ts, atoms, unsafe { nil })
	sf1.file_id = mem.FileId(1)
	mut bf1 := &binder.BoundFile{}
	binder.bind_source_file_into_uninit_ref(mut bf1, sf1, &opts)

	mut sf2 := &ast.SourceFileData{}
	parser.parse_source_file_into(mut sf2, ast.SourceFileParseOptions{
		file_name: '/proj/b.ts'
		path:      '/proj/b.ts'
	}, 'export const x = 1;\n', .ts, atoms, unsafe { nil })
	sf2.file_id = mem.FileId(2)
	mut bf2 := &binder.BoundFile{}
	binder.bind_source_file_into_uninit_ref(mut bf2, sf2, &opts)

	assert sf1.imports.len >= 1
	imp0 := sf1.imports[0]
	mut resolved := map[u64]mem.FileId{}
	resolved[(u64(sf1.file_id) << 32) | u64(imp0)] = sf2.file_id
	mut env := checker.build_program_env([sf1, sf2], [bf1, bf2], opts, resolved)
	defer {
		env.free()
		unsafe {
			bf1.free()
			bf2.free()
			sf1.free()
			sf2.free()
		}
	}
	// Passing nil_node_id forces spec lookup through sf.imports fast path.
	assert env.resolve_import_node(sf1.file_id, mem.nil_node_id, './b') == sf2.file_id
	assert env.resolve_import_node(sf1.file_id, mem.nil_node_id, './missing') == mem.nil_file_id
}
