module program

import ast
import binder
import diag
import fs
import mem
import module as tsmod
import os
import parser
import sync

fn make_temp_dir(name string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel_prog_test_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

fn test_lib_snapshot_roundtrip_and_binary_codec() {
	tmp := make_temp_dir('lib_snap')
	defer {
		os.rmdir_all(tmp) or {}
	}
	sample_lib := '
interface MiniArray<T> {
	readonly length: number;
	push(item: T): number;
}
declare function miniLog(msg: string): void;
declare const MINI_VERSION: 1;
'
	atoms1 := mem.new_preseeded_atom_table()
	defer {
		atoms1.free()
	}
	sf1_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'lib.mini.d.ts'
		path:      'lib.mini.d.ts'
	}, sample_lib, .ts, atoms1, unsafe { nil })
	mut sf1 := &ast.SourceFileData{}
	unsafe {
		*sf1 = sf1_val
	}
	bf1_val := binder.bind_source_file(sf1, tsmod.CompilerOptions{})
	mut bf1 := &binder.BoundFile{}
	unsafe {
		*bf1 = bf1_val
	}

	mut store := &LibSnapshotStore{
		cache_dir: tmp
		enabled:   true
	}
	store.save_snapshot('lib.mini.d.ts', sample_lib, int(tsmod.ScriptTarget.es2022),
		sf1, bf1)

	// Fresh store reading from disk .klib only into a fresh AtomTable
	mut store2 := &LibSnapshotStore{
		cache_dir: tmp
		enabled:   true
	}
	atoms2 := mem.new_atom_table()
	defer {
		atoms2.free()
	}
	sf2, bf2 := store2.try_instantiate('lib.mini.d.ts', '/virtual/lib.mini.d.ts', '/virtual/lib.mini.d.ts',
		sample_lib, int(tsmod.ScriptTarget.es2022), atoms2, mem.FileId(7)) or {
		panic('expected .klib snapshot hit from disk')
	}

	assert sf2.file_id == mem.FileId(7)
	assert sf2.is_frozen()
	assert sf2.node_count == sf1.node_count
	assert sf2.identifier_count == sf1.identifier_count
	assert sf2.line_starts == sf1.line_starts
	assert bf2.symbol_count == bf1.symbol_count
	assert bf2.flow_count == bf1.flow_count
	assert bf2.locals != binder.nil_symbol_table_id
	assert bf2.lookup_symbol(bf2.locals, 'MiniArray') != mem.nil_symbol_id
	assert bf2.lookup_symbol(bf2.locals, 'miniLog') != mem.nil_symbol_id
	assert bf2.lookup_symbol(bf2.locals, 'MINI_VERSION') != mem.nil_symbol_id

	// Verify content-hash mismatch misses cleanly
	assert store2.try_instantiate('lib.mini.d.ts', '/virtual/lib.mini.d.ts', '/virtual/lib.mini.d.ts',
		sample_lib + '\n// changed', int(tsmod.ScriptTarget.es2022), atoms2, mem.FileId(8)) == none

	mut sf2_mut := unsafe { sf2 }
	mut bf2_mut := unsafe { bf2 }
	bf2_mut.free()
	sf2_mut.free()
	bf1.free()
	sf1.free()
}

fn test_program_parallel_load_check_emit_and_modes_determinism() {
	tmp := make_temp_dir('prog_modes')
	defer {
		os.rmdir_all(tmp) or {}
	}
	src_dir := fs.combine_paths(tmp, 'src')
	out_dir := fs.combine_paths(tmp, 'dist')
	os.mkdir_all(src_dir) or { panic(err) }

	os.write_file(fs.combine_paths(src_dir, 'math.ts'), '
export function add(a: number, b: number): number {
	return a + b;
}
export const PI = 3.14;
') or { panic(err) }

	os.write_file(fs.combine_paths(src_dir, 'index.ts'), '
import { add } from "./math";
export const total: number = add(1, 2);
export const bad: string = add(1, 2);
') or { panic(err) }

	mut diags_by_mode := [][]diag.Diagnostic{}
	for mode_idx in 0 .. 3 {
		mut opts := tsmod.CompilerOptions{
			strict:         .ts_true
			skip_lib_check: .ts_true
			target:         .es2022
			module:         .esnext
			out_dir:        out_dir
			root_dir:       src_dir
			declaration:    .ts_true
			source_map:     .ts_true
			no_emit:        if mode_idx == 0 {
				tsmod.Tristate.ts_false
			} else {
				tsmod.Tristate.ts_true
			}
		}
		if mode_idx == 1 {
			opts.single_threaded = .ts_true
		} else if mode_idx == 2 {
			opts.fast = .ts_true
		}
		mut prog := create_program(ProgramOptions{
			root_names:  [fs.combine_paths(src_dir, 'index.ts')]
			options:     opts
			current_dir: tmp
		})
		ds := prog.check_and_emit(mode_idx == 0)
		diags_by_mode << ds

		assert prog.stats.files >= 2
		assert prog.stats.lines > 0
		assert prog.stats.identifiers > 0
		assert prog.stats.symbols > 0
		if mode_idx == 0 {
			assert os.exists(fs.combine_paths(out_dir, 'index.js'))
			assert os.exists(fs.combine_paths(out_dir, 'index.js.map'))
			assert os.exists(fs.combine_paths(out_dir, 'index.d.ts'))
			assert os.exists(fs.combine_paths(out_dir, 'math.js'))
			assert os.exists(fs.combine_paths(out_dir, 'math.d.ts'))
		}
		prog.free()
	}

	if diags_by_mode[0].len != 1 {
		for d in diags_by_mode[0] {
			eprintln('[mode0] ${d.file_name}:${d.start} TS${d.code}: ${d.message}')
		}
	}
	assert diags_by_mode[0].len == 1
	assert diags_by_mode[0][0].code == 2322
	assert diags_by_mode[1].len == diags_by_mode[0].len
	assert diags_by_mode[2].len == diags_by_mode[0].len
	assert diags_by_mode[1][0].code == diags_by_mode[0][0].code
	assert diags_by_mode[2][0].code == diags_by_mode[0][0].code
}

fn test_build_dag_incremental_clean_and_cycle() {
	tmp := make_temp_dir('build_dag')
	defer {
		os.rmdir_all(tmp) or {}
	}
	pkg_a := fs.combine_paths(tmp, 'a')
	pkg_b := fs.combine_paths(tmp, 'b')
	os.mkdir_all(pkg_a) or { panic(err) }
	os.mkdir_all(pkg_b) or { panic(err) }

	os.write_file(fs.combine_paths(pkg_a, 'tsconfig.json'), '{
  "compilerOptions": {
    "composite": true,
    "skipLibCheck": true,
    "outDir": "./dist",
    "rootDir": "."
  },
  "include": ["index.ts"]
}') or { panic(err) }
	os.write_file(fs.combine_paths(pkg_a, 'index.ts'), 'export const valA: number = 10;\n') or {
		panic(err)
	}

	os.write_file(fs.combine_paths(pkg_b, 'tsconfig.json'), '{
  "compilerOptions": {
    "composite": true,
    "skipLibCheck": true,
    "outDir": "./dist",
    "rootDir": "."
  },
  "references": [{ "path": "../a" }],
  "include": ["index.ts"]
}') or { panic(err) }
	os.write_file(fs.combine_paths(pkg_b, 'index.ts'), 'import { valA } from "../a/index";\nexport const valB: number = valA + 1;\n') or {
		panic(err)
	}

	fsys := fs.new_os_fs()
	// 1. Initial build
	bcmd1 := tsmod.parse_build_command_line([pkg_b], fsys, tmp)
	assert bcmd1.errors.len == 0
	res1 := run_build(BuildRunOptions{
		build_cmd:   bcmd1
		fsys:        fsys
		current_dir: tmp
	})
	if res1.status != .success {
		for d in res1.diagnostics {
			eprintln('[res1] ${d.file_name}:${d.start} TS${d.code}: ${d.message}')
		}
	}
	assert res1.status == .success
	assert res1.built_count == 2
	assert res1.skipped_count == 0
	assert os.exists(fs.combine_paths(pkg_a, 'dist/index.js'))
	assert os.exists(fs.combine_paths(pkg_a, 'dist/index.d.ts'))
	assert os.exists(fs.combine_paths(pkg_a, 'dist/tsconfig.tsbuildinfo'))
	assert os.exists(fs.combine_paths(pkg_b, 'dist/index.js'))

	// 2. Second build should skip both projects (up-to-date)
	bcmd2 := tsmod.parse_build_command_line([pkg_b], fsys, tmp)
	res2 := run_build(BuildRunOptions{
		build_cmd:   bcmd2
		fsys:        fsys
		current_dir: tmp
	})
	assert res2.status == .success
	assert res2.built_count == 0
	assert res2.skipped_count == 2

	// 3. --force builds both again
	bcmd_force := tsmod.parse_build_command_line(['--force', pkg_b], fsys, tmp)
	res_force := run_build(BuildRunOptions{
		build_cmd:   bcmd_force
		fsys:        fsys
		current_dir: tmp
	})
	assert res_force.status == .success
	assert res_force.built_count == 2

	// 4. --clean removes emitted files
	bcmd_clean := tsmod.parse_build_command_line(['--clean', pkg_b], fsys, tmp)
	res_clean := run_build(BuildRunOptions{
		build_cmd:   bcmd_clean
		fsys:        fsys
		current_dir: tmp
	})
	assert res_clean.status == .success
	assert !os.exists(fs.combine_paths(pkg_a, 'dist/index.js'))
	assert !os.exists(fs.combine_paths(pkg_b, 'dist/index.js'))

	// 5. Cycle detection returns ExitStatus.project_reference_invalid (4)
	os.write_file(fs.combine_paths(pkg_a, 'tsconfig.json'), '{
  "compilerOptions": { "composite": true },
  "references": [{ "path": "../b" }],
  "include": ["index.ts"]
}') or { panic(err) }
	bcmd_cyc := tsmod.parse_build_command_line([pkg_b], fsys, tmp)
	res_cyc := run_build(BuildRunOptions{
		build_cmd:   bcmd_cyc
		fsys:        fsys
		current_dir: tmp
	})
	assert res_cyc.status == .project_reference_invalid
	assert res_cyc.diagnostics.any(it.code == 6202)
}

fn test_watch_session_incremental_rebuild_and_cancel() {
	tmp := make_temp_dir('watch_sess')
	defer {
		os.rmdir_all(tmp) or {}
	}
	file_a := fs.combine_paths(tmp, 'app.ts')
	os.write_file(file_a, 'const x: number = 1;\n') or { panic(err) }
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{
  "compilerOptions": { "noEmit": true, "strict": true, "skipLibCheck": true },
  "include": ["app.ts"]
}') or { panic(err) }

	fsys := fs.new_os_fs()
	mut cancel := mem.new_cancel_token()
	mut poll_w := fs.new_polling_watcher(fsys)
	mut logs := []string{}
	mut ws := new_watch_session(WatchSessionConfig{
		config_file_name: fs.combine_paths(tmp, 'tsconfig.json')
		compiler_options: tsmod.CompilerOptions{
			preserve_watch_output: .ts_true
		}
		fsys:             fsys
		current_dir:      tmp
		watcher:          poll_w
		cancel:           cancel
		debounce_ms:      0
	})
	ws.start()
	assert ws.cycle_count == 1
	assert ws.last_error_cnt == 0
	assert !ws.do_cycle()

	// Modify file_a to introduce a type error (ensure size changes for polling stat)
	os.write_file(file_a, 'const x: number = "not a number";\n') or { panic(err) }
	assert ws.do_cycle()
	assert ws.cycle_count == 2
	assert ws.last_error_cnt == 1

	cancel.cancel()
	assert !ws.do_cycle()
	ws.close()
	_ = logs
}

fn test_require_extra_imports_js_only() {
	tmp := make_temp_dir('req_js_only')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'only_ts.ts'), 'const m = require("./ignored_from_ts");\nexport const a = m;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'ignored_from_ts.ts'), 'export const ig = 1;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'only_js.js'), 'const m = require("./loaded_from_js");\nmodule.exports = m;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'loaded_from_js.ts'), 'export const ld = 2;\n') or {
		panic(err)
	}

	mut prog := create_program(ProgramOptions{
		root_names:  [fs.combine_paths(tmp, 'only_ts.ts'), fs.combine_paths(tmp, 'only_js.js')]
		options:     tsmod.CompilerOptions{
			target:   .es2022
			module:   .commonjs
			allow_js: .ts_true
			no_lib:   .ts_true
			no_emit:  .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	mut names := []string{}
	for sf in prog.files {
		names << fs.get_base_file_name(sf.file_name)
	}
	assert 'ignored_from_ts.ts' !in names
	assert 'loaded_from_js.ts' in names
}

fn test_program_free_releases_unmanaged_memory_idempotently() {
	tmp := make_temp_dir('prog_free')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'a.ts'), 'export const a: number = 1;\nexport function f(x: number) { return x + a; }\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'b.ts'), 'import { f } from "./a";\nexport const b = f(2);\n') or {
		panic(err)
	}

	mut sharded := new_sharded_dir_cache(fs.new_os_fs())
	mut prog := create_program(ProgramOptions{
		root_names:       [fs.combine_paths(tmp, 'b.ts')]
		options:          tsmod.CompilerOptions{
			target:  .es2022
			module:  .commonjs
			no_lib:  .ts_true
			no_emit: .ts_true
		}
		fsys:             fs.VFS(sharded)
		sharded_fs_cache: sharded
		current_dir:      tmp
	})
	assert prog.files.len == 2
	diags := prog.check_and_emit(false)
	assert diags.len == 0
	prog.free()
	// Calling free() twice must remain safe and leave cleared slices
	prog.free()
	assert prog.files.len == 0
	assert prog.bound_files.len == 0
}

fn test_lib_snapshot_stat_fast_path_and_direct_mmap() {
	tmp := make_temp_dir('lib_fast')
	defer {
		os.rmdir_all(tmp) or {}
	}
	cache_dir := fs.combine_paths(tmp, 'cache')
	lib_path := fs.combine_paths(tmp, 'lib.fast.d.ts')
	lib_txt := 'declare interface FastBox<T> { value: T; }\ndeclare function makeFast<T>(v: T): FastBox<T>;\n'
	os.write_file(lib_path, lib_txt) or { panic(err) }

	atoms1 := mem.new_preseeded_atom_table()
	defer {
		atoms1.free()
	}
	sf1_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: lib_path
		path:      lib_path
	}, lib_txt, .ts, atoms1, unsafe { nil })
	mut sf1 := &ast.SourceFileData{}
	unsafe {
		*sf1 = sf1_val
	}
	bf1_val := binder.bind_source_file(sf1, tsmod.CompilerOptions{})
	mut bf1 := &binder.BoundFile{}
	unsafe {
		*bf1 = bf1_val
	}

	mut store1 := &LibSnapshotStore{
		cache_dir:      cache_dir
		enabled:        true
		keep_in_memory: true
	}
	store1.save_snapshot_with_stat('lib.fast.d.ts', lib_path, lib_txt, '', int(tsmod.ScriptTarget.es2022),
		sf1, bf1)
	bf1.free()
	sf1.free()

	// Single-shot CLI mode: keep_in_memory = false uses direct 1-pass mmap instantiation
	mut store2 := &LibSnapshotStore{
		cache_dir:      cache_dir
		enabled:        true
		keep_in_memory: false
	}
	atoms2 := mem.new_preseeded_atom_table()
	defer {
		atoms2.free()
	}
	sf2, bf2, read_txt, chash := store2.try_instantiate_fast('lib.fast.d.ts', lib_path,
		lib_path, int(tsmod.ScriptTarget.es2022), atoms2, mem.FileId(3), true, false) or {
		panic('expected stat-matched .klib v6 direct hit')
	}
	assert read_txt == lib_txt
	assert chash != ''
	assert sf2.file_id == mem.FileId(3)
	assert sf2.is_frozen()
	assert bf2.lookup_symbol(bf2.locals, 'FastBox') != mem.nil_symbol_id
	assert bf2.lookup_symbol(bf2.locals, 'makeFast') != mem.nil_symbol_id
	mut sf2_mut := unsafe { sf2 }
	mut bf2_mut := unsafe { bf2 }
	bf2_mut.free()
	sf2_mut.free()

	// skip_text fast-path skips reading disk .d.ts text while preserving line_starts and symbols
	sf3, bf3, skipped_txt, chash3 := store2.try_instantiate_fast('lib.fast.d.ts', lib_path,
		lib_path, int(tsmod.ScriptTarget.es2022), atoms2, mem.FileId(5), false, true) or {
		panic('expected stat-matched .klib v6 skip_text hit')
	}
	assert skipped_txt == ''
	assert sf3.text == ''
	assert sf3.line_starts.len > 1
	assert chash3 == ''
	assert bf3.lookup_symbol(bf3.locals, 'FastBox') != mem.nil_symbol_id
	assert bf3.lookup_symbol(bf3.locals, 'makeFast') != mem.nil_symbol_id
	mut sf3_mut := unsafe { sf3 }
	mut bf3_mut := unsafe { bf3 }
	bf3_mut.free()
	sf3_mut.free()

	// Non-preseeded AtomTable fallback still remaps well-known preseeded atoms cleanly
	atoms_unseeded := mem.new_atom_table()
	defer {
		atoms_unseeded.free()
	}
	sf4, bf4, _, _ := store2.try_instantiate_fast('lib.fast.d.ts', lib_path, lib_path,
		int(tsmod.ScriptTarget.es2022), atoms_unseeded, mem.FileId(6), false, true) or {
		panic('expected fallback remap on non-preseeded AtomTable')
	}
	assert bf4.lookup_symbol(bf4.locals, 'FastBox') != mem.nil_symbol_id
	assert bf4.lookup_symbol(bf4.locals, 'makeFast') != mem.nil_symbol_id
	mut sf4_mut := unsafe { sf4 }
	mut bf4_mut := unsafe { bf4 }
	bf4_mut.free()
	sf4_mut.free()

	// Modifying source file invalidates stat check cleanly
	os.write_file(lib_path, lib_txt + '\ndeclare const EXTRA_FAST: number;\n') or { panic(err) }
	assert store2.try_instantiate_fast('lib.fast.d.ts', lib_path, lib_path, int(tsmod.ScriptTarget.es2022),
		atoms2, mem.FileId(4), false, false) == none
}

fn test_sharded_dir_cache_accessible_entries_and_missing_dirs() {
	tmp := make_temp_dir('vfs_entries')
	defer {
		os.rmdir_all(tmp) or {}
	}
	sub := fs.combine_paths(tmp, 'sub')
	os.mkdir_all(sub) or { panic(err) }
	os.write_file(fs.combine_paths(tmp, 'a.ts'), 'export const a = 1;\n') or { panic(err) }
	os.write_file(fs.combine_paths(sub, 'b.ts'), 'export const b = 2;\n') or { panic(err) }

	mut cache := new_sharded_dir_cache(fs.new_os_fs())
	defer {
		cache.free()
	}
	entries := cache.get_accessible_entries(tmp)
	assert 'a.ts' in entries.files
	assert 'sub' in entries.directories
	assert cache.file_exists(fs.combine_paths(tmp, 'a.ts'))
	assert cache.directory_exists(sub)
	assert !cache.file_exists(fs.combine_paths(tmp, 'missing.ts'))

	miss_entries := cache.get_accessible_entries(fs.combine_paths(tmp, 'does_not_exist'))
	assert miss_entries.files.len == 0
	assert miss_entries.directories.len == 0
}

fn test_purge_allocator_pages_and_dead_dts_drop() {
	// purge_allocator_pages must be a safe no-op when jemalloc is not loaded and succeed if loaded
	_ = purge_allocator_pages()

	tmp := make_temp_dir('dead_dts_drop')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'types.d.ts'), 'export interface Box<T> { value: T; get?(): T; }\nexport declare function boxIt<T>(v: T): Box<T>;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'main.ts'), 'import { boxIt } from "./types";\nexport const x = boxIt(42);\nexport const bad: string = x.value;\n') or {
		panic(err)
	}

	mut prog := create_program(ProgramOptions{
		root_names:  [fs.combine_paths(tmp, 'main.ts')]
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	assert prog.stats.identifiers > 0
	for sf in prog.files {
		assert sf.identifiers.len == 0
	}
	diags := prog.check_and_emit(false)
	assert diags.len == 1
	assert diags[0].code == 2322
	for i, sf in prog.files {
		assert sf.text == ''
		assert sf.source_len() > 0
		if sf.is_declaration_file {
			assert prog.bound_files[i].flows.nodes.len == 0
		}
	}
}

fn test_skip_flows_klib_and_dts_computed_prop_safety() {
	tmp := make_temp_dir('skip_flows_dts_prop')
	defer {
		os.rmdir_all(tmp) or {}
	}
	cache_dir := fs.combine_paths(tmp, 'cache')
	lib_path := fs.combine_paths(tmp, 'lib.flows.d.ts')
	lib_txt := 'declare interface FlowBox<T> { value: T; }\ndeclare function makeFlow<T>(v: T): FlowBox<T>;\n'
	os.write_file(lib_path, lib_txt) or { panic(err) }

	atoms1 := mem.new_preseeded_atom_table()
	defer {
		atoms1.free()
	}
	sf1_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: lib_path
		path:      lib_path
	}, lib_txt, .ts, atoms1, unsafe { nil })
	mut sf1 := &ast.SourceFileData{}
	unsafe {
		*sf1 = sf1_val
	}
	bf1_val := binder.bind_source_file(sf1, tsmod.CompilerOptions{})
	mut bf1 := &binder.BoundFile{}
	unsafe {
		*bf1 = bf1_val
	}
	mut store := &LibSnapshotStore{
		cache_dir:      cache_dir
		enabled:        true
		keep_in_memory: false
	}
	store.save_snapshot_with_stat('lib.flows.d.ts', lib_path, lib_txt, '', int(tsmod.ScriptTarget.es2022),
		sf1, bf1)
	bf1.free()
	sf1.free()

	atoms2 := mem.new_preseeded_atom_table()
	defer {
		atoms2.free()
	}
	sf_sf, bf_sf, txt_sf, _ := store.try_instantiate_fast_ex('lib.flows.d.ts', lib_path,
		lib_path, int(tsmod.ScriptTarget.es2022), atoms2, mem.FileId(2), false, true,
		true) or {
		panic('expected skip_flows hit')
	}
	assert txt_sf == ''
	assert sf_sf.text == ''
	assert sf_sf.text_len_cached == u32(lib_txt.len)
	assert bf_sf.flows.nodes.len == 0
	assert bf_sf.lookup_symbol(bf_sf.locals, 'FlowBox') != mem.nil_symbol_id
	mut sf_sf_mut := unsafe { sf_sf }
	mut bf_sf_mut := unsafe { bf_sf }
	bf_sf_mut.free()
	sf_sf_mut.free()

	// Also verify list_only klib instantiation skips BoundFile while preserving metadata
	mut scratch := []u8{}
	mut dyn_buf := []mem.AtomId{}
	defer {
		if dyn_buf.cap > 0 {
			mem.free_unmanaged_array(mut dyn_buf)
		}
	}
	sf_lo, bf_lo, txt_lo, _ := store.try_instantiate_fast_ex_buf('lib.flows.d.ts', lib_path,
		lib_path, int(tsmod.ScriptTarget.es2022), atoms2, mem.FileId(3), false, true,
		true, true, mut scratch, mut dyn_buf) or {
		panic('expected list_only klib hit')
	}
	assert txt_lo == ''
	assert sf_lo.text == ''
	assert sf_lo.node_count > 0
	assert bf_lo.symbols.items.len == 0
	mut sf_lo_mut := unsafe { sf_lo }
	mut bf_lo_mut := unsafe { bf_lo }
	bf_lo_mut.free()
	sf_lo_mut.free()

	// Exercise computed property names & ambient patterns across .d.ts text release in default & --fast modes
	os.write_file(fs.combine_paths(tmp, 'types.d.ts'), 'export enum Sym { A = "propA" }\nexport const Key = "propB";\nexport declare class Base { [Sym.A](): number; [Key]: string; get?(): void; }\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'ambient.d.ts'), 'declare module "*.css" { const s: string; export default s; }\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'main.ts'), 'import { Sym, Key, Base } from "./types";\nimport style from "./app.css";\nexport const stLen: number = style.length;\nexport class Sub extends Base {\n  [Sym.A](): number { return 1; }\n  [Key]: string = "ok";\n}\n') or {
		panic(err)
	}
	for use_fast in [false, true] {
		mut prog := create_program(ProgramOptions{
			root_names:  [fs.combine_paths(tmp, 'main.ts'), fs.combine_paths(tmp, 'ambient.d.ts')]
			options:     tsmod.CompilerOptions{
				target:         .es2022
				module:         .commonjs
				no_lib:         .ts_true
				no_emit:        .ts_true
				skip_lib_check: .ts_true
				fast:           if use_fast { .ts_true } else { .ts_false }
			}
			current_dir: tmp
		})
		diags := prog.check_and_emit(false)
		assert diags.len == 0
		for sf in prog.files {
			if sf.is_declaration_file {
				assert sf.text == ''
			}
		}
		prog.free()
	}
}

fn test_hash_joined_bytes_64_parity() {
	base_dir := '/home/user/workspace/project/node_modules/package_alpha/dist/esm/subpath/very/long/directory/prefix/to/exercise/multi/block/hashing/beyond/128/bytes'
	base_name := 'index.d.ts.extra.segment.with.very.long.filename.for.hash.parity.testing.0123456789'
	for dlen in 0 .. base_dir.len + 1 {
		for nlen in 1 .. base_name.len + 1 {
			d := base_dir[..dlen]
			n := base_name[..nlen]
			full_no_sep := '${d}/${n}'
			assert hash_joined_bytes_64(d.str, d.len, false, n.str, n.len) == hash_bytes_64(full_no_sep.str,
				full_no_sep.len)
			if dlen > 0 {
				d_sep := '${d}/'
				full_sep := '${d_sep}${n}'
				assert hash_joined_bytes_64(d_sep.str, d_sep.len, true, n.str, n.len) == hash_bytes_64(full_sep.str,
					full_sep.len)
			}
		}
	}
}

fn test_sharded_dir_cache_large_directory_getdents64() {
	tmp := make_temp_dir('large_dir_getdents64')
	defer {
		os.rmdir_all(tmp) or {}
	}
	big_dir := fs.combine_paths(tmp, 'many_entries')
	os.mkdir_all(big_dir) or { panic(err) }
	// 450 entries with ~55-byte filenames -> > 32 KiB of linux_dirent64 records
	mut names := []string{cap: 450}
	for i in 0 .. 450 {
		nm := 'long_module_entry_name_for_getdents64_overflow_test_${i:04}.d.ts'
		names << nm
		os.write_file(fs.combine_paths(big_dir, nm), 'export const v${i}: number;\n') or {
			panic(err)
		}
	}
	mut cache := new_sharded_dir_cache(fs.new_os_fs())
	defer {
		cache.free()
	}
	for nm in names {
		p := fs.combine_paths(big_dir, nm)
		assert cache.file_exists(p)
		assert !cache.directory_exists(p)
	}
	assert !cache.file_exists(fs.combine_paths(big_dir, 'nonexistent_entry_9999.d.ts'))
}

fn test_klib_list_only_and_path_helpers() {
	tmp := make_temp_dir('klib_list_only')
	defer {
		os.rmdir_all(tmp) or {}
	}
	assert join_clean_child('/tmp/klib', 'lib.es5.d.ts') == '/tmp/klib/lib.es5.d.ts'
	assert fast_join_clean_rel('/tmp/proj/src', './sub/a.d.ts') == '/tmp/proj/src/sub/a.d.ts'
	assert fast_join_clean_rel('/tmp/proj/src', '../up/a.d.ts') == '/tmp/proj/up/a.d.ts'

	cache_dir := fs.combine_paths(tmp, 'cache')
	lib_path := fs.combine_paths(tmp, 'lib.listonly.d.ts')
	os.write_file(lib_path, 'interface FastOnly { id: number; }\n') or { panic(err) }

	mut store1 := new_lib_snapshot_store(cache_dir)
	store1.keep_in_memory = false
	atoms1 := mem.new_preseeded_atom_table()
	sf1 := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: lib_path
		path:      lib_path
	}, 'interface FastOnly { id: number; }\n', .ts, atoms1, mem.new_cancel_token())
	bf1 := binder.bind_source_file(&sf1, tsmod.CompilerOptions{})
	store1.save_snapshot_with_stat('lib.listonly.d.ts', lib_path, sf1.text, 'h_lo', 9,
		&sf1, &bf1)

	mut store2 := new_lib_snapshot_store(cache_dir)
	store2.keep_in_memory = false
	atoms2 := mem.new_preseeded_atom_table()
	mut scratch := []u8{}
	mut dyn_remap := []mem.AtomId{}
	mut sf_lo, mut bf_lo, txt_lo, _ := store2.try_instantiate_fast_ex_buf('lib.listonly.d.ts',
		lib_path, lib_path, 9, atoms2, 1, false, true, true, true, mut scratch, mut dyn_remap) or {
		panic('expected .v6.klib list_only hit')
	}
	assert txt_lo == ''
	assert sf_lo.file_name == lib_path
	assert sf_lo.line_starts.len == 0
	assert sf_lo.node_count == sf1.node_count
	assert isnil(bf_lo.sf)
	unsafe {
		if !isnil(bf_lo) {
			bf_lo.free()
		}
		if !isnil(sf_lo) {
			sf_lo.free()
		}
		scratch.free()
	}
	if dyn_remap.cap > 0 {
		mem.free_unmanaged_array(mut dyn_remap)
	}
	atoms2.free()
	mut m_bf1 := bf1
	mut m_sf1 := sf1
	m_bf1.free()
	m_sf1.free()
	atoms1.free()
}

fn test_lib_snapshot_cold_cache_uninit_bound_file() {
	tmp := make_temp_dir('klib_cold_uninit')
	defer {
		os.rmdir_all(tmp) or {}
	}
	cache_dir := fs.combine_paths(tmp, 'empty_cache')
	lib_path := fs.combine_paths(tmp, 'lib.coldtest.d.ts')
	src_text := '
interface ColdBox<T> {
	readonly value: T;
	get?(): T;
}
declare function makeColdBox<T>(val: T): ColdBox<T>;
'
	os.write_file(lib_path, src_text) or { panic(err) }

	atoms1 := mem.new_preseeded_atom_table()
	defer {
		atoms1.free()
	}
	mut sf1 := unsafe { &ast.SourceFileData(C.malloc(sizeof(ast.SourceFileData))) }
	unsafe {
		C.memset(voidptr(sf1), 0xA5, sizeof(ast.SourceFileData))
	}
	parser.parse_source_file_into(mut sf1, ast.SourceFileParseOptions{
		file_name: lib_path
		path:      lib_path
	}, src_text, .ts, atoms1, unsafe { nil })

	mut bf1 := unsafe { &binder.BoundFile(C.malloc(sizeof(binder.BoundFile))) }
	unsafe {
		C.memset(voidptr(bf1), 0xA5, sizeof(binder.BoundFile))
	}
	opts := tsmod.CompilerOptions{}
	binder.bind_source_file_into_uninit_ref(mut bf1, sf1, &opts)

	mut store1 := new_lib_snapshot_store(cache_dir)
	store1.keep_in_memory = false
	store1.save_snapshot_with_stat('lib.coldtest.d.ts', lib_path, src_text, 'cold_hash_1',
		int(tsmod.ScriptTarget.es2022), sf1, bf1)

	// Reload from freshly written .v6.klib on disk into a clean AtomTable
	mut store2 := new_lib_snapshot_store(cache_dir)
	store2.keep_in_memory = false
	atoms2 := mem.new_preseeded_atom_table()
	defer {
		atoms2.free()
	}
	mut scratch := []u8{}
	mut dyn_remap := []mem.AtomId{}
	sf2, bf2, text2, chash2 := store2.try_instantiate_fast_ex_buf('lib.coldtest.d.ts',
		lib_path, lib_path, int(tsmod.ScriptTarget.es2022), atoms2, mem.FileId(5), true,
		false, false, false, mut scratch, mut dyn_remap) or {
		panic('expected cold-written .v6.klib disk hit')
	}
	assert text2 == src_text
	assert chash2 == 'cold_hash_1'
	assert sf2.file_id == mem.FileId(5)
	assert sf2.node_count == sf1.node_count
	assert bf2.symbol_count == bf1.symbol_count
	assert bf2.lookup_symbol(bf2.locals, 'ColdBox') != mem.nil_symbol_id
	assert bf2.lookup_symbol(bf2.locals, 'makeColdBox') != mem.nil_symbol_id

	mut m_bf2 := unsafe { bf2 }
	mut m_sf2 := unsafe { sf2 }
	unsafe {
		m_bf2.free()
		m_sf2.free()
		scratch.free()
	}
	if dyn_remap.cap > 0 {
		mem.free_unmanaged_array(mut dyn_remap)
	}
	bf1.free_unmanaged()
	unsafe {
		sf1.free()
		C.free(voidptr(bf1))
		C.free(voidptr(sf1))
	}
}

fn test_dts_declare_global_augmentations_with_skip_lib_check() {
	tmp := make_temp_dir('dts_declare_global')
	defer {
		os.rmdir_all(tmp) or {}
	}
	// 1. External module .d.ts with `declare global` (like vitest/globals & jest-dom)
	os.write_file(fs.combine_paths(tmp, 'ext_global.d.ts'), 'export {};
declare global {
	interface Array<T> {
		kestrelCustomLen(): number;
	}
	var kestrelExpect: (v: unknown) => { not: boolean };
	function kestrelDescribe(name: string, fn: () => void): void;
}
') or {
		panic(err)
	}
	// 2. Nested `global { ... }` inside `declare module "..."` (like @types/node/process.d.ts)
	os.write_file(fs.combine_paths(tmp, 'nested_global.d.ts'), 'declare module "fake-node-env" {
	global {
		namespace NodeJS {
			interface ProcessEnv {
				KESTREL_PORT?: string;
			}
		}
		interface FakeAbortSignal {
			aborted: boolean;
		}
	}
}
') or {
		panic(err)
	}
	// 3. Script .d.ts with top-level `declare global` and separate `declare namespace global`
	os.write_file(fs.combine_paths(tmp, 'script_global.d.ts'), 'declare global {
	const kestrelScriptFlag: boolean;
}
declare namespace global {
	export const shouldNotLeak: number;
}
') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'app.ts'), 'import "./ext_global";
import "fake-node-env";

declare interface Array<T> {
	readonly length: number;
}
export function checkGlobals(arr: number[], env: NodeJS.ProcessEnv, sig: FakeAbortSignal): number {
	kestrelDescribe("suite", () => {
		const r = kestrelExpect(arr.kestrelCustomLen());
		if (r.not && kestrelScriptFlag && sig.aborted && env.KESTREL_PORT) {
			return 1;
		}
	});
	return 0;
}
export const leaked = shouldNotLeak;
') or {
		panic(err)
	}

	for mode in [0, 1, 2] {
		mut prog := create_program(ProgramOptions{
			root_names:  [fs.combine_paths(tmp, 'app.ts'), fs.combine_paths(tmp, 'nested_global.d.ts'),
				fs.combine_paths(tmp, 'script_global.d.ts')]
			options:     tsmod.CompilerOptions{
				target:          .es2022
				module:          .commonjs
				no_lib:          .ts_true
				no_emit:         .ts_true
				skip_lib_check:  .ts_true
				fast:            if mode == 1 {
					tsmod.Tristate.ts_true
				} else {
					tsmod.Tristate.ts_false
				}
				single_threaded: if mode == 2 {
					tsmod.Tristate.ts_true
				} else {
					tsmod.Tristate.ts_false
				}
			}
			current_dir: tmp
		})
		diags := prog.check_and_emit(false)
		// Only `shouldNotLeak` (`TS2304`) should be reported; all `declare global` symbols & augmentations must resolve.
		assert diags.len == 1, 'mode=${mode} unexpected diags: ${diags.map(it.message)}'
		assert diags[0].code == 2304
		assert diags[0].message.contains('shouldNotLeak')
		for sf in prog.files {
			if sf.is_declaration_file {
				assert sf.text == ''
			}
		}
		prog.free()
	}
}

fn test_wave28_leaf_release_and_flow_cleanup() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w28_leaf_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	dep_path := fs.combine_paths(tmp, 'dep.ts')
	leaf_path := fs.combine_paths(tmp, 'leaf.ts')
	gaug_path := fs.combine_paths(tmp, 'global_aug.ts')
	script_path := fs.combine_paths(tmp, 'script.ts')

	os.write_file(dep_path, 'export function greet(x: string | number): string {\n\tif (typeof x === "string") return x;\n\treturn String(x);\n}\n') or {
		panic(err)
	}
	os.write_file(leaf_path, 'import { greet } from "./dep";\nexport const msg: number = greet("hi");\n') or {
		panic(err)
	}
	os.write_file(gaug_path, 'export {};\ndeclare global { interface Window { __w28?: string; } }\n') or {
		panic(err)
	}
	os.write_file(script_path, 'const globalOnlyValue = 42;\n') or { panic(err) }

	mut prog := create_program(ProgramOptions{
		root_names:  [leaf_path, gaug_path, script_path]
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	assert prog.leaf_release_allowed.len == prog.files.len
	mut idx_dep := -1
	mut idx_leaf := -1
	mut idx_gaug := -1
	mut idx_script := -1
	for i, sf in prog.files {
		if sf.file_name == dep_path {
			idx_dep = i
		} else if sf.file_name == leaf_path {
			idx_leaf = i
		} else if sf.file_name == gaug_path {
			idx_gaug = i
		} else if sf.file_name == script_path {
			idx_script = i
		}
	}
	assert idx_dep >= 0 && idx_leaf >= 0 && idx_gaug >= 0 && idx_script >= 0
	assert !prog.leaf_release_allowed[idx_dep]
	assert prog.leaf_release_allowed[idx_leaf]
	assert !prog.leaf_release_allowed[idx_gaug]
	assert !prog.leaf_release_allowed[idx_script]

	mut dep_bf := prog.bound_files[idx_dep]
	exports_tbl := dep_bf.symbols.get(dep_bf.symbol).exports
	mut seen_greet := false
	seen_ptr := &seen_greet
	dep_bf.symbol_tables.each_entry(exports_tbl, fn [seen_ptr, dep_bf] (a mem.AtomId, _ mem.SymbolId) {
		if dep_bf.atoms.text_view(a) == 'greet' {
			unsafe {
				*seen_ptr = true
			}
		}
	})
	assert seen_greet
	assert !dep_bf.symbol_tables.has_large_table(exports_tbl)

	assert dep_bf.lookup_symbol(exports_tbl, 'greet') != mem.nil_symbol_id

	diags := prog.check_and_emit(false)
	assert diags.len >= 1

	dep_bf.free_flows_after_check()
	assert dep_bf.flow_count == 0
	// After check_and_emit completes under Tarjan SCC release, dep's BoundFile is released once all importers settle.
	if !prog.files[idx_dep].tree_freed {
		assert dep_bf.lookup_symbol(exports_tbl, 'greet') != mem.nil_symbol_id
	}

	prog.release_checked_file(idx_leaf)
	leaf_sf := prog.files[idx_leaf]
	assert leaf_sf.tree_freed
	assert leaf_sf.text == ''
	assert leaf_sf.line_starts.len > 0
	// Calling release_checked_file again + prog.free() must remain 100% idempotent
	prog.release_checked_file(idx_leaf)
	prog.free()
}

fn test_wave29_ts_text_release_comment_directive_and_source_len() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w29_ts_text_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os_fs := fs.new_os_fs()

	plain_src := 'export const label: string = "hello_w29";\nexport const bad: number = label;\n'
	plain_path := fs.combine_paths(tmp, 'plain.ts')
	directive_src := '// @ts-expect-error\n// comment between\n\nexport const ok: number = "suppressed";\n'
	directive_path := fs.combine_paths(tmp, 'directive.ts')
	ref_target_src := 'export const fromRef = 123;\n'
	ref_target_path := fs.combine_paths(tmp, 'ref_target.ts')
	ref_caller_src := '/// <reference path="./ref_target.ts" />\nexport const callerVal = "ok";\n'
	ref_caller_path := fs.combine_paths(tmp, 'ref_caller.ts')
	bom_path := fs.combine_paths(tmp, 'bom.txt')
	empty_path := fs.combine_paths(tmp, 'empty.txt')

	os.write_file(plain_path, plain_src) or { panic(err) }
	os.write_file(directive_path, directive_src) or { panic(err) }
	os.write_file(ref_target_path, ref_target_src) or { panic(err) }
	os.write_file(ref_caller_path, ref_caller_src) or { panic(err) }
	os.write_file(bom_path, '\xef\xbb\xbfhello bom') or { panic(err) }
	os.write_file(empty_path, '') or { panic(err) }

	assert (os_fs.read_file(bom_path) or { '' }) == 'hello bom'
	assert (os_fs.read_file(empty_path) or { 'bad' }) == ''
	assert os_fs.read_file(fs.combine_paths(tmp, 'does_not_exist.txt')) == none

	mut prog := create_program(ProgramOptions{
		root_names:  [plain_path, directive_path, ref_caller_path]
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	mut idx_plain := -1
	mut idx_dir := -1
	mut idx_ref_target := -1
	mut idx_ref_caller := -1
	for i, sf in prog.files {
		if sf.file_name == plain_path {
			idx_plain = i
		} else if sf.file_name == directive_path {
			idx_dir = i
		} else if sf.file_name == ref_target_path {
			idx_ref_target = i
		} else if sf.file_name == ref_caller_path {
			idx_ref_caller = i
		}
	}
	assert idx_plain >= 0 && idx_dir >= 0 && idx_ref_target >= 0 && idx_ref_caller >= 0
	// Triple-slash target must NOT be eligible for leaf release; caller is a leaf.
	assert !prog.leaf_release_allowed[idx_ref_target]
	assert prog.leaf_release_allowed[idx_ref_caller]
	assert prog.files[idx_dir].comment_directives.len == 1
	assert prog.files[idx_dir].comment_directives[0].target_line == 3

	diags := prog.check_and_emit(false)
	assert diags.len == 1
	assert diags[0].file_name == plain_path
	assert prog.files[idx_plain].text == ''
	assert prog.files[idx_plain].source_len() == plain_src.len
	assert prog.files[idx_plain].line_starts.len > 0
	// directive.ts is also a verified leaf external module, so checker releases it after applying @ts-expect-error
	assert prog.files[idx_dir].tree_freed
	assert prog.files[idx_dir].text == ''
	assert prog.files[idx_dir].source_len() == directive_src.len
	prog.free()

	mut prog_pretty := create_program(ProgramOptions{
		root_names:  [plain_path]
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			pretty:         .ts_true
		}
		current_dir: tmp
	})
	_ = prog_pretty.check_and_emit(false)
	mut found_pretty_plain := false
	for sf in prog_pretty.files {
		if sf.file_name == plain_path {
			found_pretty_plain = true
			assert sf.text == plain_src
			assert sf.source_len() == plain_src.len
		}
	}
	assert found_pretty_plain
	prog_pretty.free()
}

fn test_wave29_program_check_and_emit_leaf_release_wiring() {
	tmp := make_temp_dir('w29_leaf_wiring')
	defer {
		os.rmdir_all(tmp) or {}
	}
	dep_path := fs.combine_paths(tmp, 'dep.ts')
	leaf_path := fs.combine_paths(tmp, 'leaf.ts')
	leaf2_path := fs.combine_paths(tmp, 'leaf2.ts')

	os.write_file(dep_path, 'export function fmtValue(x: string | number): string {\n\tif (typeof x === "string") return x;\n\treturn String(x);\n}\n') or {
		panic(err)
	}
	os.write_file(leaf_path, 'import { fmtValue } from "./dep";\nexport const bad: number = fmtValue(42);\n') or {
		panic(err)
	}
	os.write_file(leaf2_path, 'import { fmtValue } from "./dep";\nexport const ok: string = fmtValue("hi");\n') or {
		panic(err)
	}

	for mode in [0, 1, 2] {
		mut prog := create_program(ProgramOptions{
			root_names:  [leaf_path, leaf2_path]
			options:     tsmod.CompilerOptions{
				target:          .es2022
				module:          .commonjs
				no_lib:          .ts_true
				no_emit:         .ts_true
				skip_lib_check:  .ts_true
				fast:            if mode == 1 {
					tsmod.Tristate.ts_true
				} else {
					tsmod.Tristate.ts_false
				}
				single_threaded: if mode == 2 {
					tsmod.Tristate.ts_true
				} else {
					tsmod.Tristate.ts_false
				}
			}
			current_dir: tmp
		})
		mut idx_dep := -1
		mut idx_leaf := -1
		mut idx_leaf2 := -1
		for i, sf in prog.files {
			if sf.file_name == dep_path {
				idx_dep = i
			} else if sf.file_name == leaf_path {
				idx_leaf = i
			} else if sf.file_name == leaf2_path {
				idx_leaf2 = i
			}
		}
		assert idx_dep >= 0 && idx_leaf >= 0 && idx_leaf2 >= 0
		assert !prog.leaf_release_allowed[idx_dep]
		assert prog.leaf_release_allowed[idx_leaf]
		assert prog.leaf_release_allowed[idx_leaf2]

		diags := prog.check_and_emit(false)
		assert diags.len == 1, 'mode=${mode} unexpected diags=${diags}'
		assert diags[0].code == 2322
		assert diags[0].file_name == leaf_path

		// Parallel modes (0: default, 1: --fast) release dep once all its importers settle via Tarjan SCC.
		assert prog.files[idx_dep].tree_freed == (mode != 2)
		assert prog.files[idx_leaf].tree_freed
		assert prog.files[idx_leaf2].tree_freed
		assert prog.files[idx_leaf].text == ''
		assert prog.files[idx_leaf2].text == ''
		assert prog.files[idx_leaf].line_starts.len > 0
		assert prog.bound_files[idx_dep].flow_count == 0
		prog.free()
	}
}

fn test_wave30_precheck_ts_text_release_exact_error_spans() {
	tmp := make_temp_dir('w30_precheck_spans')
	defer {
		os.rmdir_all(tmp) or {}
	}
	dep_path := fs.combine_paths(tmp, 'dep.ts')
	app_path := fs.combine_paths(tmp, 'app.ts')
	dep_src := 'export const depVal: number = "err_in_dep";\nexport class Box {\n    constructor(x: number) {}\n}\n'
	app_src := 'import { depVal, Box } from "./dep";\nexport const sym = Symbol("k");\nexport const   badVar: number = depVal ? "bad" : "bad2";\nconst b = new Box("wrong");\nconst obj = { [sym]: 1 };\nexport const cpErr: string = obj[sym];\n'
	os.write_file(dep_path, dep_src) or { panic(err) }
	os.write_file(app_path, app_src) or { panic(err) }

	mut prog := create_program(ProgramOptions{
		root_names:  [app_path]
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	diags := prog.check_and_emit(false)
	mut found_bad_var := false
	mut bad_var_start := -1
	for d in diags {
		if d.file_name == app_path && d.code == 2322 {
			// Verify `badVar` error starts at `badVar`, not on leading spaces after `const`
			if app_src[d.start..d.start + d.length] == 'badVar' {
				found_bad_var = true
				bad_var_start = int(d.start)
			}
		}
	}
	assert found_bad_var, 'expected exact badVar span in ${diags}'
	assert app_src.index('badVar') or { -1 } == bad_var_start
	for sf in prog.files {
		assert sf.text == ''
		assert sf.source_len() > 0
	}
	prog.free()
}

fn test_wave31_3syscall_scratch_read_boundaries_and_sharded_read_file() {
	tmp := make_temp_dir('w31_3syscall_read')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os_fs := fs.new_os_fs()
	mut sc := new_sharded_dir_cache(os_fs)
	defer {
		sc.free()
	}

	// Test ShardedDirCache.read_file on exact 4096B, >4096B, BOM, empty, dir
	exact4k := 'x'.repeat(4096)
	over4k := 'y'.repeat(6000)
	p4k := fs.combine_paths(tmp, 'exact4k.txt')
	p5k := fs.combine_paths(tmp, 'over4k.txt')
	pbom := fs.combine_paths(tmp, 'bom.txt')
	os.write_file(p4k, exact4k) or { panic(err) }
	os.write_file(p5k, over4k) or { panic(err) }
	os.write_file(pbom, '\xef\xbb\xbfhello') or { panic(err) }
	assert sc.read_file(tmp) == none
	assert (sc.read_file(p4k) or { '' }) == exact4k
	assert (sc.read_file(p5k) or { '' }) == over4k
	assert (sc.read_file(pbom) or { '' }) == 'hello'

	// Test Program worker 64KB read_scratch boundaries (small, exact 65536B, >65536B)
	small_ts := fs.combine_paths(tmp, 'small.ts')
	exact64k_ts := fs.combine_paths(tmp, 'exact64k.ts')
	big70k_ts := fs.combine_paths(tmp, 'big70k.ts')
	pad64k := '// ' + 'z'.repeat(65536 - 27) + '\nexport const e64: number = "bad";\n'
	// Construct exact 65536B valid TS file
	exact_body := 'export const ok64 = 1;\n'
	exact_src := '// ' + 'a'.repeat(65536 - exact_body.len - 4) + '\n' + exact_body
	assert exact_src.len == 65536
	big_src := '// ' + 'b'.repeat(70000) + '\nexport const bigErr: number = "oops";\n'
	_ = pad64k

	os.write_file(small_ts, 'export const ok1: number = 1;\n') or { panic(err) }
	os.write_file(exact64k_ts, exact_src) or { panic(err) }
	os.write_file(big70k_ts, big_src) or { panic(err) }

	mut prog := create_program(ProgramOptions{
		root_names:  [small_ts, exact64k_ts, big70k_ts]
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	diags := prog.check_and_emit(false)
	assert diags.len == 1
	assert diags[0].file_name == big70k_ts
	assert diags[0].code == 2322
	for sf in prog.files {
		if sf.file_name == exact64k_ts {
			assert sf.source_len() == 65536
		} else if sf.file_name == big70k_ts {
			assert sf.source_len() == big_src.len
		}
	}
	prog.free()
}

fn test_wave32_simd_ident_name_cache_and_directive_gating() {
	tmp := make_temp_dir('w32_simd_nc_dir')
	defer {
		os.rmdir_all(tmp) or {}
	}
	dep_ts := fs.combine_paths(tmp, 'dep.ts')
	check_js := fs.combine_paths(tmp, 'check_me.js')
	nocheck_js := fs.combine_paths(tmp, 'nocheck_me.js')
	main_ts := fs.combine_paths(tmp, 'main.ts')

	// Exercise 1B, 2..11B keywords, 16B, 17..32B, and >32B identifiers + single-pass JSDoc tags + directives
	os.write_file(dep_ts, '
/**
 * @deprecated use somethingElse
 * @see https://example.com
 * @link foo
 */
export const a = 1;
export const constructorName17 = 2;
export const veryLongIdentifierExceedingThirtyTwoBytesHere = 3;
/* @ts-ignore */
export const okIgnore: number = "ignored";
') or {
		panic(err)
	}
	os.write_file(check_js, '// @ts-check\nexport let jsErr = 1;\njsErr = "bad";\n') or {
		panic(err)
	}
	os.write_file(nocheck_js, '// @ts-nocheck\nexport let jsIgnored = 1;\njsIgnored = "ok";\n') or {
		panic(err)
	}
	os.write_file(main_ts, '/// <reference path="./dep.ts" />
import { a, constructorName17, veryLongIdentifierExceedingThirtyTwoBytesHere } from "./dep";
export const x: number = a + constructorName17 + veryLongIdentifierExceedingThirtyTwoBytesHere;
export const bad: number = "fail";
') or {
		panic(err)
	}

	mut prog := create_program(ProgramOptions{
		root_names:  [main_ts, check_js, nocheck_js]
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			allow_js:       .ts_true
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	assert prog.files.len == 4
	diags := prog.check_and_emit(false)
	mut has_main_2322 := false
	mut has_js_2322 := false
	mut has_nocheck_err := false
	for d in diags {
		if d.file_name == main_ts && d.code == 2322 {
			has_main_2322 = true
		} else if d.file_name == check_js && d.code == 2322 {
			has_js_2322 = true
		} else if d.file_name == nocheck_js {
			has_nocheck_err = true
		}
	}
	assert has_main_2322
	assert has_js_2322
	assert !has_nocheck_err

	// Direct parse_source_file_into_with_cache reuse across multiple inputs
	mut atoms := mem.new_preseeded_atom_table()
	mut nc := mem.new_name_cache()
	mut sf1 := ast.SourceFileData{}
	mut sf2 := ast.SourceFileData{}
	parser.parse_source_file_into_with_cache(mut sf1, ast.SourceFileParseOptions{
		file_name: '/tmp/a.ts'
		path:      '/tmp/a.ts'
	}, 'export interface InterfaceTwentyOne21 { x: number; }\nconst z = 1;\n', .ts, atoms, mut
		nc, unsafe { nil })
	parser.parse_source_file_into_with_cache(mut sf2, ast.SourceFileParseOptions{
		file_name: '/tmp/b.ts'
		path:      '/tmp/b.ts'
	}, 'export interface InterfaceTwentyOne21 { x: string; }\nexport const long33CharsIdentName1234567890 = 2;\n',
		.ts, atoms, mut nc, unsafe { nil })
	a1 := atoms.get('InterfaceTwentyOne21') or { mem.empty_atom_id }
	a2 := atoms.get('long33CharsIdentName1234567890') or { mem.empty_atom_id }
	assert a1 != mem.empty_atom_id
	assert a2 != mem.empty_atom_id
	assert sf1.referenced_files.len == 0
	assert sf2.referenced_files.len == 0
	sf1.free()
	sf2.free()
	nc.free()
	atoms.free()
	prog.free()
}

fn collect_resolved_import_pairs(p &Program) []string {
	mut pairs := []string{cap: p.resolved_imports.len}
	for k, dst_fid in p.resolved_imports {
		src_fid := mem.FileId(k >> 32)
		imp_node := mem.NodeId(u32(k))
		src_idx := int(src_fid) - 1
		dst_idx := int(dst_fid) - 1
		if src_idx >= 0 && src_idx < p.files.len && dst_idx >= 0 && dst_idx < p.files.len {
			spec, _ := extract_import_specifier_and_node(p.files[src_idx], imp_node)
			pairs << '${p.files[src_idx].file_name}::${spec}->${p.files[dst_idx].file_name}'
		}
	}
	pairs.sort()
	return pairs
}

fn test_wave33_worker_pool_dfs_edge_integrity_vs_single_threaded() {
	tmp := make_temp_dir('w33_dfs_edge_integrity')
	defer {
		os.rmdir_all(tmp) or {}
	}
	shared_leaf := fs.combine_paths(tmp, 'shared_leaf.ts')
	os.write_file(shared_leaf, 'export interface SharedVal { id: number; label: string; }\nexport const sharedBase = 42;\n') or {
		panic(err)
	}
	mut roots := []string{}
	for g in 0 .. 4 {
		mid_a := fs.combine_paths(tmp, 'mid_${g}_a.ts')
		mid_b := fs.combine_paths(tmp, 'mid_${g}_b.ts')
		os.write_file(mid_a, 'import { SharedVal, sharedBase } from "./shared_leaf";\nexport function makeA${g}(): SharedVal { return { id: sharedBase + ${g}, label: "a" }; }\n') or {
			panic(err)
		}
		os.write_file(mid_b, 'import { SharedVal } from "./shared_leaf";\nimport { makeA${g} } from "./mid_${g}_a";\nexport function makeB${g}(): SharedVal { return { id: makeA${g}().id, label: "b" }; }\n') or {
			panic(err)
		}
		for k in 0 .. 4 {
			leaf := fs.combine_paths(tmp, 'entry_${g}_${k}.ts')
			bad_line := if k == 3 { 'export const bad_${g}: number = "err";\n' } else { '' }
			os.write_file(leaf, 'import { makeA${g} } from "./mid_${g}_a";\nimport { makeB${g} } from "./mid_${g}_b";\nimport { sharedBase } from "./shared_leaf";\nexport const val_${g}_${k} = makeA${g}().id + makeB${g}().id + sharedBase;\n${bad_line}') or {
				panic(err)
			}
			roots << leaf
		}
	}

	mut prog_mt := create_program(ProgramOptions{
		root_names:  roots
		options:     tsmod.CompilerOptions{
			target:          .es2022
			module:          .commonjs
			no_lib:          .ts_true
			no_emit:         .ts_true
			skip_lib_check:  .ts_true
			single_threaded: .ts_false
		}
		current_dir: tmp
	})
	mut prog_st := create_program(ProgramOptions{
		root_names:  roots
		options:     tsmod.CompilerOptions{
			target:          .es2022
			module:          .commonjs
			no_lib:          .ts_true
			no_emit:         .ts_true
			skip_lib_check:  .ts_true
			single_threaded: .ts_true
		}
		current_dir: tmp
	})
	assert prog_mt.files.len == 25
	assert prog_mt.files.len == prog_st.files.len
	for i in 0 .. prog_mt.files.len {
		assert prog_mt.files[i].file_name == prog_st.files[i].file_name
	}
	mt_edges := collect_resolved_import_pairs(prog_mt)
	st_edges := collect_resolved_import_pairs(prog_st)
	assert mt_edges.len > 0
	assert mt_edges == st_edges

	diags_mt := prog_mt.check_and_emit(false)
	diags_st := prog_st.check_and_emit(false)
	assert diags_mt.len == 4
	assert diags_mt.len == diags_st.len
	for i in 0 .. diags_mt.len {
		assert diags_mt[i].file_name == diags_st[i].file_name
		assert diags_mt[i].code == diags_st[i].code
		assert diags_mt[i].start == diags_st[i].start
	}
	prog_mt.free()
	prog_st.free()
}

fn test_osfs_read_file_32k_boundary_and_bom() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_osfs_read_32k_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	osfs := fs.new_os_fs()
	sizes := [0, 1, 4095, 4096, 4097, 32767, 32768, 32769, 80000]
	for sz in sizes {
		p := os.join_path(tmp, 'f_${sz}.txt')
		payload := 'a'.repeat(sz)
		os.write_file(p, payload) or { panic(err) }
		got := osfs.read_file(p) or { panic('failed to read ${p}') }
		assert got.len == sz
		assert got == payload
	}
	bom_p := os.join_path(tmp, 'bom_32k.txt')
	bom_body := 'b'.repeat(32770)
	mut bom_bytes := [u8(0xEF), 0xBB, 0xBF]
	bom_bytes << bom_body.bytes()
	os.write_file_array(bom_p, bom_bytes) or { panic(err) }
	got_bom := osfs.read_file(bom_p) or { panic('failed to read bom file') }
	assert got_bom == bom_body
	assert osfs.read_file(tmp) == none
	assert osfs.read_file(os.join_path(tmp, 'does_not_exist.ts')) == none
}

fn test_osfs_get_accessible_entries_large_getdents64_and_symlinks() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_osfs_getdents_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut osfs := fs.new_os_fs()
	for i in 0 .. 450 {
		p := os.join_path(tmp, 'entry_with_long_name_for_getdents_wrap_${i:04}.ts')
		os.write_file(p, 'export const v${i} = ${i};\n') or { panic(err) }
	}
	for d in 0 .. 3 {
		sub := os.join_path(tmp, 'subdir_${d}')
		os.mkdir_all(sub) or { panic(err) }
	}
	target_f := os.join_path(tmp, 'entry_with_long_name_for_getdents_wrap_0000.ts')
	target_d := os.join_path(tmp, 'subdir_0')
	os.symlink(target_f, os.join_path(tmp, 'sym_file.ts')) or { panic(err) }
	os.symlink(target_d, os.join_path(tmp, 'sym_dir')) or { panic(err) }

	entries := osfs.get_accessible_entries(tmp)
	assert entries.files.len == 451
	assert entries.directories.len == 4
	assert entries.symlinks.len == 2
	assert 'sym_file.ts' in entries.files
	assert 'sym_dir' in entries.directories
	assert 'entry_with_long_name_for_getdents_wrap_0449.ts' in entries.files
	assert 'subdir_2' in entries.directories

	empty_sub := os.join_path(tmp, 'subdir_1')
	empty_entries := osfs.get_accessible_entries(empty_sub)
	assert empty_entries.files.len == 0
	assert empty_entries.directories.len == 0
	assert empty_entries.symlinks.len == 0

	missing_entries := osfs.get_accessible_entries(os.join_path(tmp, 'missing_dir'))
	assert missing_entries.files.len == 0
	assert missing_entries.directories.len == 0
}

fn test_sharded_dir_cache_read_file_boundaries() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_vfs_w35_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	osfs := fs.new_os_fs()
	cache := new_sharded_dir_cache(osfs)
	for sz in [0, 4095, 4096, 4097, 20000] {
		payload := 'z'.repeat(sz)
		p := os.join_path(tmp, 'v_${sz}.ts')
		os.write_file(p, payload) or { panic(err) }
		got := cache.read_file(p) or { panic('cache.read_file failed for ${sz}') }
		assert got.len == sz
		assert got == payload
	}
	assert cache.read_file(tmp) == none
}

fn test_wave37_composite_with_no_emit_enables_leaf_release_and_skips_hashes() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w37_comp_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	dep_path := fs.combine_paths(tmp, 'dep.ts')
	leaf_path := fs.combine_paths(tmp, 'leaf.ts')
	cfg_path := fs.combine_paths(tmp, 'tsconfig.json')
	os.write_file(dep_path, 'export const a = 1;\n') or { panic(err) }
	os.write_file(leaf_path, 'import { a } from "./dep";\nexport const b: string = a;\n') or {
		panic(err)
	}
	os.write_file(cfg_path, '{"compilerOptions":{"composite":true,"target":"es2022"}}') or {
		panic(err)
	}

	mut prog := create_program(ProgramOptions{
		root_names:  [leaf_path]
		options:     tsmod.CompilerOptions{
			target:           .es2022
			module:           .commonjs
			composite:        .ts_true
			incremental:      .ts_true
			config_file_path: cfg_path
			no_lib:           .ts_true
			no_emit:          .ts_true
			skip_lib_check:   .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	assert prog.file_hashes.len == 0
	assert prog.file_deps.len == 0
	assert prog.leaf_release_allowed.len == prog.files.len
	mut leaf_idx := -1
	for i, sf in prog.files {
		if sf.file_name == leaf_path {
			leaf_idx = i
		}
	}
	assert leaf_idx >= 0
	assert prog.leaf_release_allowed[leaf_idx]

	diags := prog.check_and_emit(false)
	assert diags.len >= 1
	assert prog.files[leaf_idx].tree_freed
}

fn test_wave37_no_check_drops_line_starts_and_preserves_line_count() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w37_nc_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	app_path := fs.combine_paths(tmp, 'app.ts')
	os.write_file(app_path, 'const x = 1;\nconst y = 2;\nconst z = 3;\n') or { panic(err) }

	osfs := fs.new_os_fs()
	mut sharded := new_sharded_dir_cache(osfs)
	defer {
		sharded.free()
	}
	mut prog := create_program(ProgramOptions{
		root_names:       [app_path]
		options:          tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			no_check:       .ts_true
			skip_lib_check: .ts_true
		}
		fsys:             sharded
		sharded_fs_cache: sharded
		current_dir:      tmp
	})
	defer {
		prog.free()
	}
	assert prog.files.len == 1
	assert prog.stats.lines == 4
	assert prog.files[0].tree_freed
	assert prog.files[0].line_starts.cap == 0
	diags := prog.check_and_emit(false)
	assert diags.len == 0
}

fn test_wave38_trace_resolution_strings_valid_under_no_gc() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w38_trace_${os.getpid()}')
	pkg_dir := os.join_path(tmp, 'node_modules', '@types', 'react')
	os.mkdir_all(pkg_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(pkg_dir, 'package.json'), '{"name":"@types/react","version":"0.0.1","main":"","types":"index.d.ts"}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(pkg_dir, 'index.d.ts'), 'declare namespace JSX { interface IntrinsicElements { [x: string]: any; } }\n') or {
		panic(err)
	}
	os.write_file(os.join_path(pkg_dir, 'jsx-runtime.d.ts'), 'import "./";\n') or { panic(err) }
	app_path := fs.combine_paths(tmp, 'file.tsx')
	os.write_file(app_path, 'export const a = <div></div>;\n') or { panic(err) }

	mut prog := create_program(ProgramOptions{
		root_names:  [app_path]
		options:     tsmod.CompilerOptions{
			target:           .es2015
			module:           .nodenext
			jsx:              .react_jsx
			trace_resolution: .ts_true
			no_lib:           .ts_true
			no_emit:          .ts_true
			skip_lib_check:   .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	assert prog.trace_lines.len > 0
	joined := prog.trace_lines.join('\n')
	assert joined.contains("Resolving module 'react/jsx-runtime'")
	assert joined.contains("Resolving module './'")
	for tl in prog.trace_lines {
		assert tl.len > 0
		assert !tl.contains('\x00')
	}
}

fn test_wave38_sharded_get_accessible_entries_populates_kind_cache() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w38_vfs_${os.getpid()}')
	sub := os.join_path(tmp, 'sub')
	os.mkdir_all(sub) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	f1 := os.join_path(tmp, 'a.ts')
	os.write_file(f1, 'export const x = 1;\n') or { panic(err) }

	mut osfs := fs.new_os_fs()
	mut sc := new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	entries := sc.get_accessible_entries(tmp)
	assert 'a.ts' in entries.files
	assert 'sub' in entries.directories
	si := vfs_shard_idx(tmp)
	assert sc.shards[si].dirs_scanned.get(tmp) == 1
	assert sc.file_exists(f1)
	assert sc.directory_exists(sub)
	assert !sc.file_exists(os.join_path(tmp, 'missing.ts'))
}

fn test_wave39_elided_side_effect_js_import_no_ts2882() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w39_se_${os.getpid()}')
	nm_pkg := os.join_path(tmp, 'node_modules', 'server-only')
	os.mkdir_all(nm_pkg) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(nm_pkg, 'package.json'), '{"name":"server-only","version":"0.0.1","main":"index.js"}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(nm_pkg, 'index.js'), 'throw new Error();\n') or { panic(err) }
	local_js := fs.combine_paths(tmp, 'local.js')
	os.write_file(local_js, 'export const v = 1;\n') or { panic(err) }

	// 1. Elided node_modules .js with allowJs: true and maxNodeModuleJsDepth == 0
	entry1 := fs.combine_paths(tmp, 'a.ts')
	os.write_file(entry1, "import 'server-only';\nexport const x = 1;\n") or { panic(err) }
	mut prog1 := create_program(ProgramOptions{
		root_names:  [entry1]
		options:     tsmod.CompilerOptions{
			target:                           .es2015
			module:                           .esnext
			module_resolution:                .bundler
			allow_js:                         .ts_true
			no_unchecked_side_effect_imports: .ts_true
			no_lib:                           .ts_true
			no_emit:                          .ts_true
			skip_lib_check:                   .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog1.free()
	}
	diags1 := prog1.check_and_emit(false)
	for d in diags1 {
		assert d.code != 2882
	}
	assert diags1.len == 0

	// 2. Elided local .js with allowJs: false, plus genuinely missing module still gets TS2882
	entry2 := fs.combine_paths(tmp, 'b.ts')
	os.write_file(entry2, "import './local.js';\nimport 'genuinely-missing-mod';\n") or {
		panic(err)
	}
	mut prog2 := create_program(ProgramOptions{
		root_names:  [entry2]
		options:     tsmod.CompilerOptions{
			target:                           .es2015
			module:                           .esnext
			module_resolution:                .bundler
			allow_js:                         .ts_false
			no_unchecked_side_effect_imports: .ts_true
			no_lib:                           .ts_true
			no_emit:                          .ts_true
			skip_lib_check:                   .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog2.free()
	}
	diags2 := prog2.check_and_emit(false)
	assert diags2.len == 1
	assert diags2[0].code == 2882
	assert diags2[0].message.contains('genuinely-missing-mod')
}

fn test_wave39_trace_resolution_pre_order() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w39_trace_${os.getpid()}')
	pkg_dir := os.join_path(tmp, 'node_modules', '@types', 'react')
	os.mkdir_all(pkg_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(pkg_dir, 'package.json'), '{"name":"@types/react","version":"0.0.1","main":"","types":"index.d.ts"}\n') or {
		panic(err)
	}
	idx_dts := fs.combine_paths(pkg_dir, 'index.d.ts')
	jsx_rt := fs.combine_paths(pkg_dir, 'jsx-runtime.d.ts')
	jsx_dev := fs.combine_paths(pkg_dir, 'jsx-dev-runtime.d.ts')
	os.write_file(idx_dts, 'declare namespace JSX { interface IntrinsicElements { [x: string]: any; } }\n') or {
		panic(err)
	}
	os.write_file(jsx_rt, 'import "./";\n') or { panic(err) }
	os.write_file(jsx_dev, 'import "./";\n') or { panic(err) }
	app_path := fs.combine_paths(tmp, 'file.tsx')
	os.write_file(app_path, 'export const a = <div></div>;\n') or { panic(err) }

	mut prog := create_program(ProgramOptions{
		root_names:  [app_path, idx_dts, jsx_rt, jsx_dev]
		options:     tsmod.CompilerOptions{
			target:           .es2015
			module:           .nodenext
			jsx:              .react_jsx
			trace_resolution: .ts_true
			no_lib:           .ts_true
			no_emit:          .ts_true
			skip_lib_check:   .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	joined := prog.trace_lines.join('\n')
	idx_jsx := joined.index("Resolving module 'react/jsx-runtime' from '${app_path}'") or { -1 }
	idx_rel := joined.index("Resolving module './' from '${jsx_rt}'") or { -1 }
	idx_dev := joined.index("Resolving module './' from '${jsx_dev}'") or { -1 }
	assert idx_jsx >= 0
	assert idx_rel > idx_jsx
	assert idx_dev > idx_rel
}

fn test_wave39_composite_no_check_drop_slabs_no_crash() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w39_comp_nc_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	cfg_path := fs.combine_paths(tmp, 'tsconfig.json')
	root_ts := fs.combine_paths(tmp, 'index.ts')
	dep_ts := fs.combine_paths(tmp, 'extra.ts')
	os.write_file(cfg_path, '{"compilerOptions":{"composite":true},"files":["index.ts"]}\n') or {
		panic(err)
	}
	os.write_file(root_ts, "import { y } from './extra';\nexport const x = y;\n") or { panic(err) }
	os.write_file(dep_ts, 'export const y = 42;\n') or { panic(err) }

	mut prog := create_program(ProgramOptions{
		root_names:             [root_ts]
		options:                tsmod.CompilerOptions{
			composite:        .ts_true
			config_file_path: cfg_path
			no_check:         .ts_true
			no_emit:          .ts_true
			no_lib:           .ts_true
			skip_lib_check:   .ts_true
		}
		current_dir:            tmp
		drop_slabs_on_no_check: true
	})
	defer {
		prog.free()
	}
	assert prog.files.len == 2
	assert prog.files[0].tree_freed
	assert prog.program_diagnostics.len == 1
	assert prog.program_diagnostics[0].code == 6307
	assert prog.program_diagnostics[0].file_name == root_ts
	assert prog.program_diagnostics[0].start > 0
	diags := prog.check_and_emit(false)
	assert diags.len == 0
}

fn test_wave40_scanner_invalid_unicode_escape_start_no_ts1134() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w40_scan_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	ts_path := fs.combine_paths(tmp, 'test.ts')
	// \uE59F is not an identifier part: scanner emits TS1127 on '\' (len 1), leaves 'uE59F' as ident, no TS1134.
	os.write_file(ts_path, 'var  _\\uD4A5\\u7204\\uC316\\uE59F  = 1;\n') or { panic(err) }
	mut prog := create_program(ProgramOptions{
		root_names:  [ts_path]
		options:     tsmod.CompilerOptions{
			target:         .es2015
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(false)
	mut codes := []u32{}
	for d in diags {
		codes << d.code
		assert d.code != 1134
	}
	assert u32(1127) in codes
}

fn test_wave40_many_roots_parallel_validation_no_uaf() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w40_many_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut roots := []string{cap: 530}
	for i in 0 .. 529 {
		p := fs.combine_paths(tmp, 'm_${i}.ts')
		os.write_file(p, 'export const v${i} = ${i};\n') or { panic(err) }
		roots << p
	}
	err_ts := fs.combine_paths(tmp, 'err_file.ts')
	os.write_file(err_ts, 'export const bad: number = "oops";\n') or { panic(err) }
	roots << err_ts

	mut prog := create_program(ProgramOptions{
		root_names:  roots
		options:     tsmod.CompilerOptions{
			target:         .es2015
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	diags := prog.check_and_emit(false)
	assert diags.len == 1
	assert diags[0].code == 2322
	assert diags[0].file_name == err_ts
}

fn test_wave41_classic_trace_resolution_caches_pkg_json() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w41_classic_trace_${os.getpid()}')
	dir := os.join_path(tmp, 'src')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	entry := fs.combine_paths(dir, 'file1.ts')
	os.write_file(entry, "import { y } from 'mod_missing';\nexport const x = y;\n") or {
		panic(err)
	}
	mut prog := create_program(ProgramOptions{
		root_names:  [entry]
		options:     tsmod.CompilerOptions{
			target:           .es2015
			module:           .commonjs
			paths_base_path:  tmp
			paths:            tsmod.OrderedPaths{
				entries: [tsmod.PathMapping{
					pattern:       '*'
					substitutions: ['*', 'generated/*']
				}]
			}
			trace_resolution: .ts_true
			no_lib:           .ts_true
			no_emit:          .ts_true
			skip_lib_check:   .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	joined := prog.trace_lines.join('\n')
	pkg_path := fs.combine_paths(dir, 'package.json')
	assert joined.contains("File '${pkg_path}' does not exist according to earlier cached lookups.")
}

fn test_wave41_no_check_skip_bind_and_borrowed_text_with_diags() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w41_nocheck_borrow_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut roots := []string{cap: 80}
	for i in 0 .. 79 {
		p := fs.combine_paths(tmp, 'f_${i}.ts')
		if i > 0 {
			os.write_file(p, "import { v0 } from './f_0';\nexport const v${i} = v0 + ${i};\n") or {
				panic(err)
			}
		} else {
			os.write_file(p, 'export const v0 = 1;\n') or { panic(err) }
		}
		roots << p
	}
	bad := fs.combine_paths(tmp, 'broken.ts')
	os.write_file(bad, 'export const broken = ;\n') or { panic(err) }
	roots << bad

	mut prog := create_program(ProgramOptions{
		root_names:             roots
		options:                tsmod.CompilerOptions{
			target:         .es2015
			no_check:       .ts_true
			no_emit:        .ts_true
			no_lib:         .ts_true
			skip_lib_check: .ts_true
		}
		current_dir:            tmp
		drop_slabs_on_no_check: true
	})
	defer {
		prog.free()
	}
	assert prog.files.len == 80
	assert prog.files[0].tree_freed
	assert isnil(prog.bound_files[0])
	diags := prog.check_and_emit(false)
	assert diags.len >= 1
	assert diags[0].file_name == bad
	assert diags[0].code == 1109
}

fn test_wave42_klib_v7_fast_prefix_list_only_with_line_count() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w42_klib7_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	cache_dir := fs.combine_paths(tmp, 'cache')
	lib_path := fs.combine_paths(tmp, 'lib.w42.d.ts')
	src_text := '/// <reference lib="es5" />\ninterface W42A { a: number; }\ninterface W42B { b: string; }\n'
	os.write_file(lib_path, src_text) or { panic(err) }

	mut store1 := new_lib_snapshot_store(cache_dir)
	store1.keep_in_memory = false
	atoms1 := mem.new_preseeded_atom_table()
	sf1 := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: lib_path
		path:      lib_path
	}, src_text, .ts, atoms1, mem.new_cancel_token())
	bf1 := binder.bind_source_file(&sf1, tsmod.CompilerOptions{})
	store1.save_snapshot_with_stat('lib.w42.d.ts', lib_path, sf1.text, 'h_w42', 11,
		&sf1, &bf1)

	mut store2 := new_lib_snapshot_store(cache_dir)
	store2.keep_in_memory = false
	atoms2 := mem.new_preseeded_atom_table()
	mut scratch := []u8{}
	mut dyn_remap := []mem.AtomId{}
	mut sf_lo, mut bf_lo, txt_lo, _, lcnt := store2.try_instantiate_fast_ex_buf_with_lines('lib.w42.d.ts',
		lib_path, lib_path, 11, atoms2, 1, false, true, true, true, mut scratch, mut dyn_remap) or {
		panic('expected .v7.klib list_only prefix hit')
	}
	assert txt_lo == ''
	assert lcnt == u32(sf1.line_map.line_count())
	assert sf_lo.node_count == sf1.node_count
	assert sf_lo.identifier_count == sf1.identifier_count
	assert sf_lo.lib_directives.len == 1
	assert sf_lo.lib_directives[0].file_name == 'es5'
	assert bf_lo.symbol_count == bf1.symbol_count
	assert sf_lo.line_starts.len == 0
	unsafe {
		if !isnil(bf_lo) {
			bf_lo.free()
		}
		if !isnil(sf_lo) {
			sf_lo.free()
		}
	}
}

fn test_wave42_single_threaded_node_next_esm_trace_resolution() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w42_esm_st_${os.getpid()}')
	pkg_dir := os.join_path(tmp, 'node_modules', '@types', 'react')
	os.mkdir_all(pkg_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(tmp, 'package.json'), '{"type":"module"}\n') or { panic(err) }
	pkg_json_path := fs.combine_paths(pkg_dir, 'package.json')
	os.write_file(pkg_json_path, '{"name":"@types/react","version":"0.0.1","main":"","types":"index.d.ts","exports":{"./*.js":"./*.js","./*":"./*.js"}}\n') or {
		panic(err)
	}
	idx_dts := fs.combine_paths(pkg_dir, 'index.d.ts')
	jsx_rt := fs.combine_paths(pkg_dir, 'jsx-runtime.d.ts')
	jsx_dev := fs.combine_paths(pkg_dir, 'jsx-dev-runtime.d.ts')
	os.write_file(idx_dts, 'declare namespace JSX { interface IntrinsicElements { [x: string]: any; } }\n') or {
		panic(err)
	}
	os.write_file(jsx_rt, 'import "./";\n') or { panic(err) }
	os.write_file(jsx_dev, 'import "./";\n') or { panic(err) }
	app_path := fs.combine_paths(tmp, 'file.tsx')
	os.write_file(app_path, 'export const a = <div></div>;\n') or { panic(err) }

	mut prog := create_program(ProgramOptions{
		root_names:  [app_path, idx_dts, jsx_rt, jsx_dev]
		options:     tsmod.CompilerOptions{
			target:           .es2015
			module:           .nodenext
			jsx:              .react_jsx
			single_threaded:  .ts_true
			trace_resolution: .ts_true
			no_lib:           .ts_true
			no_emit:          .ts_true
			skip_lib_check:   .ts_true
		}
		current_dir: tmp
	})
	defer {
		prog.free()
	}
	joined := prog.trace_lines.join('\n')
	assert joined.contains("File '${pkg_json_path}' exists according to earlier cached lookups.")
	idx_jsx := joined.index("Resolving module 'react/jsx-runtime' from '${app_path}'") or { -1 }
	idx_rel := joined.index("Resolving module './' from '${jsx_rt}'") or { -1 }
	assert idx_jsx >= 0 && idx_rel > idx_jsx
}

fn test_wave44_klib_stale_mtime_self_heal() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w44_klib_heal_${os.getpid()}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	cache_dir := fs.combine_paths(tmp, 'cache')
	lib_path := fs.combine_paths(tmp, 'lib.w44.d.ts')
	src_text := 'interface W44Heal { value: number; }\n'
	os.write_file(lib_path, src_text) or { panic(err) }

	mut store1 := new_lib_snapshot_store(cache_dir)
	store1.keep_in_memory = false
	atoms1 := mem.new_preseeded_atom_table()
	sf1 := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: lib_path
		path:      lib_path
	}, src_text, .ts, atoms1, mem.new_cancel_token())
	bf1 := binder.bind_source_file(&sf1, tsmod.CompilerOptions{})
	store1.save_snapshot_with_stat('lib.w44.d.ts', lib_path, sf1.text, 'h_w44', 11,
		&sf1, &bf1)

	// Simulate fresh checkout / stale mtime with identical file contents.
	os.utime(lib_path, 1700000100, 1700000100) or { panic(err) }

	mut store2 := new_lib_snapshot_store(cache_dir)
	store2.keep_in_memory = false
	atoms2 := mem.new_preseeded_atom_table()
	mut scratch := []u8{}
	mut dyn_remap := []mem.AtomId{}
	if _, _, _, _, _ := store2.try_instantiate_fast_ex_buf_with_lines('lib.w44.d.ts',
		lib_path, lib_path, 11, atoms2, 1, false, true, true, true, mut scratch, mut dyn_remap) {
		panic('expected stale mtime to miss stat fast check before healing')
	}

	// Text-verified fallback should hit AND heal `.v7.klib` stat header in place.
	mut sf_h, mut bf_h := store2.try_instantiate('lib.w44.d.ts', lib_path, lib_path,
		src_text, 11, atoms2, 1) or { panic('expected text-verified klib hit') }
	unsafe {
		if !isnil(bf_h) {
			bf_h.free()
		}
		if !isnil(sf_h) {
			sf_h.free()
		}
	}

	// Next fast stat check must succeed without reading disk source text.
	mut store3 := new_lib_snapshot_store(cache_dir)
	store3.keep_in_memory = false
	atoms3 := mem.new_preseeded_atom_table()
	mut sf_fast, mut bf_fast, txt_fast, _, lcnt := store3.try_instantiate_fast_ex_buf_with_lines('lib.w44.d.ts',
		lib_path, lib_path, 11, atoms3, 1, false, true, true, true, mut scratch, mut dyn_remap) or {
		panic('expected healed .v7.klib stat fast hit')
	}
	assert txt_fast == ''
	assert lcnt == u32(sf1.line_map.line_count())
	assert sf_fast.node_count == sf1.node_count
	unsafe {
		if !isnil(bf_fast) {
			bf_fast.free()
		}
		if !isnil(sf_fast) {
			sf_fast.free()
		}
	}
}

fn test_wave46_sharded_dir_cache_read_file_negative_cache_and_parallel_glob() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w46_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	scan_dir := os.join_path(tmp, 'scan_dir')
	os.mkdir_all(scan_dir) or { panic(err) }
	os.write_file(os.join_path(scan_dir, 'present.txt'), 'hello') or { panic(err) }

	mut sc := new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		sc.free()
	}
	ent := sc.get_accessible_entries(scan_dir)
	assert ent.files == ['present.txt']

	// Bypass ShardedDirCache to test that scanned directories short-circuit missing read_file.
	late_pj := os.join_path(scan_dir, 'package.json')
	os.write_file(late_pj, '{"name":"late"}') or { panic(err) }
	if _ := sc.read_file(late_pj) {
		panic('expected ShardedDirCache.read_file to short-circuit absent file in scanned dir')
	}
	sc.invalidate(late_pj)
	got := sc.read_file(late_pj) or { panic('expected read_file to succeed after invalidate') }
	assert got == '{"name":"late"}'

	for i in 0 .. 40 {
		sub := os.join_path(tmp, 'pkg', 'd_${i:02d}')
		os.mkdir_all(sub) or { panic(err) }
		os.write_file(os.join_path(sub, 'a.ts'), 'export const a = ${i};') or { panic(err) }
	}
	par := tsmod.read_directory(sc, tmp, tmp, ['.ts'], []string{}, ['pkg/**/*'], tsmod.unlimited_depth)
	seq := tsmod.read_directory(sc, tmp, tmp, ['.ts'], []string{}, ['pkg/**/*'], 100000)
	assert par.len == 40
	assert par == seq
}

fn test_wave47_sharded_concurrent_scan_and_large_scratch_read() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w47_io_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	many_dir := os.join_path(tmp, 'many')
	os.mkdir_all(many_dir) or { panic(err) }
	for i in 0 .. 120 {
		os.write_file(os.join_path(many_dir, 'f_${i:03d}.d.ts'), 'export declare const v${i}: number;\n') or {
			panic(err)
		}
	}

	mut sc := new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		sc.free()
	}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for wi in 0 .. 8 {
		spawn fn (mut cache ShardedDirCache, dir string, seed int, mut w sync.WaitGroup) {
			defer {
				w.done()
			}
			for j in 0 .. 120 {
				idx := (j + seed * 13) % 120
				fp := os.join_path(dir, 'f_${idx:03d}.d.ts')
				assert cache.file_exists(fp)
				assert !cache.file_exists(os.join_path(dir, 'missing_${idx}.ts'))
			}
			ent := cache.get_accessible_entries(dir)
			assert ent.files.len == 120
		}(mut sc, many_dir, wi, mut wg)
	}
	wg.wait()

	// Exercise read_os_source_fast_buf_opt across 64KB..131072 and >131072 fallback paths
	scratch := unsafe { &u8(mem.alloc_noscan_raw(131073)) }
	defer {
		unsafe {
			mem.free_noscan(scratch)
		}
	}
	mid_path := os.join_path(tmp, 'mid_90kb.ts')
	mid_body := 'export const s = "' + 'a'.repeat(90000) + '";\n'
	os.write_file(mid_path, mid_body) or { panic(err) }
	st_mid, txt_mid, b_mid := read_os_source_fast_buf_opt(mid_path, scratch, 131072, true, false)
	assert st_mid == 1
	assert b_mid
	assert txt_mid == mid_body

	big_path := os.join_path(tmp, 'big_140kb.ts')
	big_body := '\xEF\xBB\xBFexport const b = "' + 'z'.repeat(145000) + '";\n'
	os.write_file(big_path, big_body) or { panic(err) }
	st_big, txt_big, b_big := read_os_source_fast_buf_opt(big_path, scratch, 131072, true, false)
	assert st_big == 1
	assert !b_big
	assert txt_big == big_body[3..]
	$if !gcboehm ? {
		unsafe {
			txt_big.free()
		}
	}

	// Empty directory known_dir fast-path + missing file status
	empty_sub := os.join_path(tmp, 'empty_known_sub')
	os.mkdir_all(empty_sub) or { panic(err) }
	assert sc.directory_exists(empty_sub)
	empty_ent := sc.get_accessible_entries(empty_sub)
	assert empty_ent.files.len == 0
	assert empty_ent.directories.len == 0
	missing_ent := sc.get_accessible_entries(os.join_path(tmp, 'does_not_exist_dir'))
	assert missing_ent.files.len == 0
	assert missing_ent.directories.len == 0
	st_miss, txt_miss, _ := read_os_source_fast_buf_opt(os.join_path(tmp, 'no_such_file.ts'),
		scratch, 131072, true, false)
	assert st_miss == 2
	assert txt_miss.len == 0
	st_dir, txt_dir, _ := read_os_source_fast_buf_opt(empty_sub, scratch, 131072, true, false)
	assert st_dir == 2
	assert txt_dir.len == 0
}

fn test_wave49_needs_path_norm_and_dot_dir_cache_population() {
	assert !needs_path_norm('/home/user/.work/bench/repos/typeorm/src/index.ts')
	assert !needs_path_norm('/repo/node_modules/.pnpm/pkg@1.0/node_modules/pkg')
	assert !needs_path_norm('/repo/.github/workflows')
	assert !needs_path_norm('/repo/..hidden')
	assert needs_path_norm('/repo/./src')
	assert needs_path_norm('/repo/.')
	assert needs_path_norm('/repo/../src')
	assert needs_path_norm('/repo/..')
	assert needs_path_norm('/repo//src')
	assert needs_path_norm('C:\\repo\\src')
	assert needs_path_norm('/repo/src/')

	tmp := os.join_path(os.temp_dir(), 'kestrel_w49_dot_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	dot_dir := os.join_path(tmp, '.work', 'proj', 'src')
	os.mkdir_all(dot_dir) or { panic(err) }
	os.write_file(os.join_path(dot_dir, 'mod.ts'), 'export const x = 1;\n') or { panic(err) }

	mut sc := new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		sc.free()
	}
	ent := sc.get_accessible_entries(dot_dir)
	assert ent.files == ['mod.ts']
	si := vfs_shard_idx(dot_dir)
	sc.shards[si].mu.rlock()
	ds := sc.shards[si].dirs_scanned.get(dot_dir)
	k_mod := sc.shards[si].kind_.get(os.join_path(dot_dir, 'mod.ts'))
	sc.shards[si].mu.runlock()
	assert ds == 1
	assert k_mod == vfs_kind_file

	// Grandparent scan already missing `missing_sub` -> scanning `missing_sub/nested.ts` skips OS open
	assert !sc.file_exists(os.join_path(dot_dir, 'missing_sub', 'nested.ts'))
	assert !sc.directory_exists(os.join_path(dot_dir, 'node_modules'))
}

fn test_wave54_symlink_target_probe_worker_res_dedup_and_single_read_klib() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w54_io_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	nm_dir := os.join_path(tmp, 'node_modules')
	real_pkg := os.join_path(tmp, '.pnpm', 'pkg_real')
	os.mkdir_all(nm_dir) or { panic(err) }
	os.mkdir_all(real_pkg) or { panic(err) }
	real_file := os.join_path(real_pkg, 'index.d.ts')
	os.write_file(real_file, 'export declare const ok: number;\n') or { panic(err) }

	dir_link := os.join_path(nm_dir, 'pkg-dir')
	file_link := os.join_path(nm_dir, 'pkg-file.d.ts')
	dangling_link := os.join_path(nm_dir, 'pkg-dangling')
	os.symlink(real_pkg, dir_link) or { panic(err) }
	os.symlink(real_file, file_link) or { panic(err) }
	os.symlink(os.join_path(tmp, 'does_not_exist'), dangling_link) or { panic(err) }

	mut sc := new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		sc.free()
	}
	// Trigger directory scan + symlink target probing via scan_and_lookup_kind
	assert sc.directory_exists(dir_link)
	assert sc.file_exists(file_link)
	assert !sc.directory_exists(file_link)
	assert !sc.file_exists(dangling_link)
	assert !sc.directory_exists(dangling_link)

	// WorkerModResCache dir deduplication + rehash_dirs (> 64 distinct directories)
	mut wmr := WorkerModResCache{}
	defer {
		wmr.free()
	}
	for di in 0 .. 80 {
		dir := '/w54/packages/p_${di}/src/nested'
		for si in 0 .. 4 {
			spec := './mod_${si}'
			h := hash_mod_res_key(dir, spec, u8(tsmod.ResolutionMode.esnext))
			idx := wmr.put_hashed_fields(dir, spec, u8(tsmod.ResolutionMode.esnext),
				h, '${dir}/mod_${si}.ts', '${dir}/mod_${si}.ts', '', -1, wmr_flag_resolved)
			assert idx >= 0
		}
	}
	assert wmr.dirs.len == 80
	assert wmr.entries.len == 320
	for di in 0 .. 80 {
		dir := '/w54/packages/p_${di}/src/nested'
		h := hash_mod_res_key(dir, './mod_2', u8(tsmod.ResolutionMode.esnext))
		got := wmr.get_idx_hashed(dir, './mod_2', u8(tsmod.ResolutionMode.esnext), h)
		assert got >= 0
		assert wmr.entries[got].target_abs == '${dir}/mod_2.ts'
	}

	// `.v7.klib` single-read fast path (< 262144 bytes, non-list-only, unzeroed scratch)
	cache_dir := os.join_path(tmp, 'klib_cache')
	os.mkdir_all(cache_dir) or { panic(err) }
	lib_path := os.join_path(tmp, 'lib.w54.d.ts')
	lib_text := 'interface W54Lib { id: number; name: string; }\n'
	os.write_file(lib_path, lib_text) or { panic(err) }
	atoms := mem.new_preseeded_atom_table()
	sf0 := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: lib_path
		path:      lib_path
	}, lib_text, .ts, atoms, mem.new_cancel_token())
	mut store := new_lib_snapshot_store(cache_dir)
	store.keep_in_memory = false
	bf1 := binder.bind_source_file(&sf0, tsmod.CompilerOptions{})
	store.save_snapshot_with_stat('lib.w54.d.ts', lib_path, lib_text, '', 11, &sf0,
		&bf1)
	unsafe {
		bf1.free()
		sf0.free()
	}

	mut store2 := new_lib_snapshot_store(cache_dir)
	store2.keep_in_memory = false
	atoms2 := mem.new_preseeded_atom_table()
	mut klib_buf := []u8{}
	defer {
		if klib_buf.cap > 0 {
			$if !gcboehm ? {
				mem.free_unmanaged_array(mut klib_buf)
			} $else {
				unsafe {
					klib_buf.free()
				}
			}
		}
	}
	mut dyn_remap := []mem.AtomId{}
	defer {
		if dyn_remap.cap > 0 {
			mem.free_unmanaged_array(mut dyn_remap)
		}
	}
	sf2, bf2, txt2, _, lcnt2 := store2.try_instantiate_fast_ex_buf_with_lines('lib.w54.d.ts',
		lib_path, lib_path, 11, atoms2, 1, false, true, true, false, mut klib_buf, mut
		dyn_remap) or { panic('expected single-read klib fast hit') }
	assert txt2 == ''
	assert lcnt2 > 0
	assert sf2.node_count > 0
	assert klib_buf.cap >= 262144
	unsafe {
		bf2.free()
		sf2.free()
	}
}

fn test_wave55_chunked_unmanaged_str_map_and_drain_bfs_worker_cache() {
	// 1) Multi-chunk UnmanagedStrU8Map (> 65536 bytes total arena) via set, set_joined, and reserve_additional
	mut umap := UnmanagedStrU8Map{}
	defer {
		umap.clear()
	}
	long_dir := '/w55/packages/very/long/directory/prefix/nested/deeply/inside/monorepo/src'
	umap.reserve_additional(1200, long_dir.len + 24)
	for i in 0 .. 900 {
		name := 'module_file_name_${i:04d}.ts'
		umap.set_joined(long_dir, name.str, name.len, u8((i % 7) + 1))
	}
	umap.set('/w55/standalone/custom.ts', vfs_kind_file)
	assert umap.arena_chunks.len >= 2
	assert umap.get('${long_dir}/module_file_name_0000.ts') == 1
	assert umap.get('${long_dir}/module_file_name_0899.ts') == u8((899 % 7) + 1)
	assert umap.get('/w55/standalone/custom.ts') == vfs_kind_file
	assert umap.get('/w55/standalone/missing.ts') == 0

	// 2) Multi-file Program exercising drain_bfs_queue pointer refs, WorkerModResCache.scratch_resolved, and check_diag
	tmp := os.join_path(os.temp_dir(), 'kestrel_w55_bfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(os.join_path(tmp, 'src')) or { panic(err) }
	os.write_file(os.join_path(tmp, 'src', 'data.json'), '{"a": 1}\n') or { panic(err) }
	mut root_imports := ''
	mut roots := []string{}
	for i in 0 .. 16 {
		p := os.join_path(tmp, 'src', 'f_${i}.ts')
		if i == 0 {
			os.write_file(p, 'import data from "./data.json";\nimport { miss } from "./missing_${i}";\nexport const v0 = data;\n') or {
				panic(err)
			}
		} else {
			os.write_file(p, 'import { v0 } from "./f_0";\nimport { m${i} } from "./missing_${i}";\nexport const v${i} = v0;\n') or {
				panic(err)
			}
		}
		roots << p
		root_imports = root_imports
	}

	osfs := fs.new_os_fs_with_case(true)
	mut sc := new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	mut prog := create_program(ProgramOptions{
		root_names:       roots
		options:          tsmod.CompilerOptions{
			target:              .es2022
			module:              .commonjs
			no_lib:              .ts_true
			no_emit:             .ts_true
			resolve_json_module: .ts_true
			skip_lib_check:      .ts_true
		}
		fsys:             fs.VFS(sc)
		sharded_fs_cache: sc
		current_dir:      tmp
	})
	defer {
		prog.free()
	}
	assert prog.files.len == 17
	diags := prog.check_and_emit(true)
	assert diags.len >= 16
}

fn test_wave56_vfs_ggp_miss_and_large_dir_getdents() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w56_vfs_${os.getpid()}')
	os.mkdir_all(os.join_path(tmp, 'big')) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	// >64 KiB of dirent64 entries forces read_os_dir_raw_linux overflow chunk path
	for i in 0 .. 1800 {
		os.write_file(os.join_path(tmp, 'big', 'file_with_long_name_for_getdents_${i:04d}.ts'),
			'export const x${i} = ${i};\n') or { panic(err) }
	}
	mut sc := new_sharded_dir_cache(fs.new_os_fs())
	entries := sc.get_accessible_entries(os.join_path(tmp, 'big'))
	assert entries.files.len == 1800
	assert sc.file_exists(os.join_path(tmp, 'big', 'file_with_long_name_for_getdents_1799.ts'))
	assert !sc.file_exists(os.join_path(tmp, 'big', 'does_not_exist.ts'))

	// Probe parent dir so missing node_modules is cached, then verify deep ggp lookup returns false
	assert !sc.directory_exists(os.join_path(tmp, 'node_modules'))
	assert !sc.file_exists(os.join_path(tmp, 'node_modules', '@scope', 'pkg', 'index.ts'))
}

fn test_wave57_realpath_readlink_and_pnpm_symlinks() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w57_rp_${os.getpid()}')
	real_pkg := os.join_path(tmp, 'node_modules', '.pnpm', 'pkg@1.0.0', 'node_modules', 'pkg')
	nm_dir := os.join_path(tmp, 'packages', 'app', 'node_modules')
	os.mkdir_all(real_pkg) or { panic(err) }
	os.mkdir_all(nm_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(real_pkg, 'index.d.ts'), 'export const ok: number;\n') or {
		panic(err)
	}
	sym_pkg := os.join_path(nm_dir, 'pkg')
	os.symlink('../../../node_modules/.pnpm/pkg@1.0.0/node_modules/pkg', sym_pkg) or { panic(err) }
	sym_broken := os.join_path(nm_dir, 'broken')
	os.symlink('../../../does/not/exist', sym_broken) or { panic(err) }

	mut sc := new_sharded_dir_cache(fs.new_os_fs())
	expected_pkg := os.real_path(real_pkg)
	assert sc.realpath(sym_pkg) == expected_pkg
	assert sc.realpath(os.join_path(sym_pkg, 'index.d.ts')) == os.join_path(expected_pkg,
		'index.d.ts')
	// Broken symlink matches OsFS fallback semantics (returns normalized symlink path)
	assert sc.realpath(sym_broken) == fs.normalize_slashes(sym_broken)
}
