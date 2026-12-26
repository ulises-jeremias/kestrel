module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W39TestFile {
	name string
	src  string
}

fn w39_check_files(files []W39TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn test_wave39_dts_cache_api_and_relater_guards_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	files := [
		W39TestFile{
			name: 'w39_a.ts'
			src:  '
type NoInfer<T> = T & { [K in any]: never };
export interface OptTarget { a?: number; b?: string; }
export function pick<T>(x: T, y: NoInfer<T>): T { return x; }
export const ok1: string = pick("hi", "bye");
export const badWeak: OptTarget = { c: 1 };
export const badFresh: { x: number } = { x: 1, extra: 2 };
'
		},
		W39TestFile{
			name: 'w39_b.ts'
			src:  '
export type Small2 = { x: number; y: string };
export type Small3 = { x: number; y: string; z: boolean };
export const s2: Small2 = { x: 1, y: "ok" };
export const s3: Small3 = { x: 1, y: "ok", z: true };
export const bad2: Small2 = { x: "no", y: "ok" };
'
		},
	]
	r_1t := w39_check_files(files, opts, .single_threaded, 1)
	r_fast := w39_check_files(files, opts, .fast, 4)
	assert r_fast.diagnostics.len == r_1t.diagnostics.len
	for i in 0 .. r_1t.diagnostics.len {
		assert r_fast.diagnostics[i].code == r_1t.diagnostics[i].code
		assert r_fast.diagnostics[i].start == r_1t.diagnostics[i].start
	}
}
