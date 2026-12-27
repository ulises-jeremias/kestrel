module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W53TestFile {
	name string
	src  string
}

fn w53_check_files(files []W53TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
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
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				''
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn w53_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_wave53_intersection_union_dist_and_object_only_parity() {
	src := '
interface ObjA { a: string }
interface ObjB { b: number }
interface ObjC { c: boolean }
interface ObjD { d: symbol }

type DistL = (ObjA | ObjB) & ObjC;
type DistR = ObjC & (ObjA | ObjB);
const dlOk: DistL = { a: "x", c: true };
const dlBad: DistL = { a: "x" };
const drOk: DistR = { b: 1, c: false };

type MultiObj = ObjA & ObjB & ObjC & ObjD;
const moOk: MultiObj = { a: "1", b: 2, c: true, d: Symbol() };
const moBad: MultiObj = { a: "1", b: 2, c: true };

type DisjointPrim = (ObjA | string) & number;
const dpOk: DisjointPrim = 1 as never;
const dpBad: DisjointPrim = 5;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	files := [W53TestFile{
		name: 'isect_dist.ts'
		src:  src
	}]
	res_1t := w53_check_files(files, opts, .single_threaded, 1)
	codes_1t := w53_diag_codes(res_1t)
	assert codes_1t == [2322, 2741, 2322]

	for _ in 0 .. 4 {
		res_fast := w53_check_files(files, opts, .fast, 4)
		assert w53_diag_codes(res_fast) == codes_1t
	}
}

fn test_wave53_sig_mapper_pruning_class_ctors_and_2way_l2_determinism() {
	mut files := [
		W53TestFile{
			name: 'core.d.ts'
			src:  '
export interface EffectLike<A, E, R> {
	readonly _A: A;
	readonly _E: E;
	readonly _R: R;
	mapFn: (a: A) => A;
}
export declare function makeEff<A, E, R>(fn: (a: A) => A): EffectLike<A, E, R>;
export type AliasWithCond<T, U> = T extends string ? [T, U] : U;
'
		},
	]
	for i in 0 .. 10 {
		files << W53TestFile{
			name: 'm_${i}.ts'
			src:  '
import { EffectLike, makeEff, AliasWithCond } from "./core";
export class BaseBox {
	static tag = "base";
	x: number;
	constructor(x: number) { this.x = x; }
}
export class SubBox extends BaseBox {
	static sub = true;
}
export function useEff_${i}(e: EffectLike<number, "E${i}", "R${i}">): number {
	const m = makeEff<number, "E${i}", "R${i}">((v) => v + 1);
	const sb = new SubBox(m.mapFn(e._A));
	const a: AliasWithCond<string, number> = ["ok", sb.x];
	return a[1];
}
'
		}
	}
	files << W53TestFile{
		name: 'entry.ts'
		src:  '
import { useEff_0, SubBox } from "./m_0";
import { useEff_9 } from "./m_9";
const ok: number = useEff_0({ _A: 1, _E: "E0", _R: "R0", mapFn: (n) => n })
	+ useEff_9({ _A: 2, _E: "E9", _R: "R9", mapFn: (n) => n });
const tag: string = SubBox.tag;
const bad: string = ok;
'
	}
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_1t := w53_check_files(files, opts, .single_threaded, 1)
	codes_1t := w53_diag_codes(res_1t)
	assert codes_1t == [2322]

	for _ in 0 .. 6 {
		res_fast := w53_check_files(files, opts, .fast, 4)
		assert w53_diag_codes(res_fast) == codes_1t
	}
}
