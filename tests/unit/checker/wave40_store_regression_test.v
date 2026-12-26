module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W40TestFile {
	name string
	src  string
}

fn w40_check_files(files []W40TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_wave40_signatures_callbacks_and_big_interfaces_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	files := [
		W40TestFile{
			name: 'w40_sigs.ts'
			src:  '
export type ZeroFn = () => number;
export type VoidFn = () => void;
export const ok0: ZeroFn = () => 42;
export const okVoid: VoidFn = () => "ignored";
export const bad0: () => string = () => 42;

export function takeCb(cb: (n: number) => void): void { cb(1); }
export function takeOptCb(cb?: (s: string) => number): void { if (cb) cb("x"); }
takeCb((x: number) => { const _y: number = x; });
takeOptCb((s: string) => s.length);
takeCb((x: string) => {});

export interface BigCfg {
	p00?: number; p01?: number; p02?: number; p03?: number;
	p04?: number; p05?: number; p06?: number; p07?: number;
	p08?: number; p09?: number; p10?: number; p11?: number;
	p12?: number; p13?: number; p14?: number; p15?: number;
	p16?: number; p17?: number; p18?: number; p19?: number;
}
export const okBigOpt: BigCfg = { p00: 1, p19: 2 };
export const badBigWeak: BigCfg = { unknownKey: 1 };
export const badBigType: BigCfg = { p05: "wrong" };
'
		},
		W40TestFile{
			name: 'w40_unions.ts'
			src:  '
export type PairU = string | number;
export type TriU = string | number | boolean;
export type ObjA = { kind: "a"; val: number };
export type ObjB = { kind: "b"; val: string };
export const u1: PairU = "hi";
export const u2: TriU = true;
export const badU: PairU = false;
export function handle(x: ObjA | ObjB): number | string {
	return x.kind === "a" ? x.val : x.val;
}
'
		},
	]
	r_1t := w40_check_files(files, opts, .single_threaded, 1)
	r_fast := w40_check_files(files, opts, .fast, 4)
	assert r_1t.diagnostics.len >= 4
	assert r_fast.diagnostics.len == r_1t.diagnostics.len
	for i in 0 .. r_1t.diagnostics.len {
		assert r_fast.diagnostics[i].code == r_1t.diagnostics[i].code
		assert r_fast.diagnostics[i].start == r_1t.diagnostics[i].start
	}
}
