module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W41TestFile {
	name string
	src  string
}

fn w41_check_files(files []W41TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_wave41_dts_intersections_tuples_and_excess_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	files := [
		W41TestFile{
			name: 'w41_lib.d.ts'
			src:  '
export declare function makePair(a: string, b: number): { a: string; b: number; c: boolean; d: number };
export declare const symTag: unique symbol;
export interface WideOpts {
	k00?: number; k01?: number; k02?: number; k03?: number;
	k04?: number; k05?: number; k06?: number; k07?: number;
	k08?: number; k09?: number; k10?: number; k11?: number;
	k12?: number; k13?: number; k14?: number; k15?: number;
	k16?: number; k17?: number; k18?: number; k19?: number;
	k20?: number; k21?: number; k22?: number; k23?: number;
	k24?: number;
}
'
		},
		W41TestFile{
			name: 'w41_main.ts'
			src:  '
import { makePair, WideOpts } from "./w41_lib";
export type AB = { a: number } & { b: string };
export const okAB: AB = { a: 1, b: "ok" };
export const badAB: AB = { a: 1, b: 2 };

export const okTup: [string, ...number[]] = ["x", 1, 2];
export const badTup: [string, number] = ["x"];

export const okWide: WideOpts = { k00: 1, k24: 2 };
export const badWideWeak: WideOpts = { nope: 1 };
export const badWideExcess: WideOpts = { k00: 1, nope: 2 };

export const p4 = makePair("hi", 7);
export const p4Bad: { a: string; b: string; c: boolean; d: number } = p4;
'
		},
	]
	r_1t := w41_check_files(files, opts, .single_threaded, 1)
	r_fast := w41_check_files(files, opts, .fast, 4)
	assert r_1t.diagnostics.len >= 5
	assert r_fast.diagnostics.len == r_1t.diagnostics.len
	for i in 0 .. r_1t.diagnostics.len {
		assert r_fast.diagnostics[i].code == r_1t.diagnostics[i].code
		assert r_fast.diagnostics[i].start == r_1t.diagnostics[i].start
	}
}
