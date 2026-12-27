module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w52_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w52_check_sources(sources map[string]string, opts tsmod.CompilerOptions) []string {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut fid_by_name := map[string]mem.FileId{}
	mut fid := u32(1)
	for fname, src in sources {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(fid)
		fid_by_name[fname] = sf.file_id
		fid++
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	mut res_imp := map[u64]mem.FileId{}
	if types_fid := fid_by_name['/w52/types.ts'] {
		for sf in sfs {
			if sf.file_id == types_fid {
				continue
			}
			for st in sf.statement_nodes() {
				if sf.kind(st) == .import_declaration {
					res_imp[(u64(sf.file_id) << 32) | u64(st)] = types_fid
				}
			}
		}
	}
	res := checker.check_program(sfs, bfs, opts, res_imp, unsafe { nil })
	mut msgs := []string{}
	for d in res.diagnostics {
		msgs << 'TS${d.code}:${d.message}'
	}
	return msgs
}

fn test_w52_cross_file_discriminant_disjointness() {
	mut sources := map[string]string{}
	sources['/w52/types.ts'] = '
export type BaseShape = { id: string };
export type Rect = BaseShape & { type: "rect"; width: number };
export type Circle = BaseShape & { type: "circle"; radius: number };
export type Line = BaseShape & { type: "line"; length: number };
export type Shape = Rect | Circle | Line;
'
	for i in 0 .. 4 {
		sources['/w52/use_${i}.ts'] = '
import { Shape, Rect, Circle } from "./types";
export function area_${i}(s: Shape): number {
	if (s.type === "rect") {
		return s.width;
	} else if (s.type === "circle") {
		return s.radius;
	}
	return s.length;
}
export function isRect_${i}(s: Shape): s is Rect {
	return s.type === "rect";
}
export function narrowAssign_${i}(s: Rect | Circle): number {
	if (s.type === "circle") {
		const c: Circle = s;
		return c.radius;
	}
	const r: Rect = s;
	return r.width;
}
'
	}
	diags := w52_check_sources(sources, w52_strict_opts())
	assert diags.len == 0, 'unexpected cross-file discriminant diagnostics: ${diags}'
}

fn test_w52_deep_inference_and_relation_spill() {
	mut sources := map[string]string{}
	sources['/w52/spill.ts'] = '
declare function id<T>(x: T): T;
declare function pair<A, B>(a: A, b: B): [A, B];
declare function wrap<T>(x: T): { value: T };

export const deep = wrap(pair(id(wrap(pair(id(wrap(id(42))), id("ok")))), id(true)));

type DeepBox<T> = { v: { v: { v: { v: { v: T } } } } };
declare const boxA: DeepBox<number>;
export const boxB: DeepBox<number> = boxA;
'
	diags := w52_check_sources(sources, w52_strict_opts())
	assert diags.len == 0, 'unexpected deep inference/relation spill diagnostics: ${diags}'
}

fn test_w52_flow_start_calls_and_labels() {
	mut sources := map[string]string{}
	sources['/w52/flow.ts'] = '
function assertStr(x: unknown): asserts x is string {
	if (typeof x !== "string") throw new Error("nope");
}
function noop(v: unknown): void {}

export function walkFlow(x: string | number | boolean, cond: boolean): number {
	let y: string | number = 1;
	if (cond) {
		noop(x);
		if (typeof x === "string") {
			y = x;
		} else {
			y = 2;
		}
	} else {
		assertStr(x);
		y = x;
	}
	if (typeof y === "string") {
		return y.length;
	}
	return y + 1;
}

export function closureStart(v: string | number): number {
	if (typeof v !== "string") return 0;
	const fn1 = () => v.length;
	return fn1();
}
'
	diags := w52_check_sources(sources, w52_strict_opts())
	assert diags.len == 0, 'unexpected flow start/call/label diagnostics: ${diags}'
}

fn test_w52_parallel_merge_large_file_set_and_multi_decl() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := w52_strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for i in 0 .. 280 {
		fname := '/w52/m_${i}.ts'
		src := if i % 40 == 0 {
			'
export interface Merged_${i} { a: number; b: string; c: boolean; d: number; e: string; f: number; g: string; }
export interface Merged_${i} { h: boolean; }
export namespace Merged_${i} {
	export const x = ${i};
	export const y = "${i}";
	export const z = true;
}
export function fn_${i}(v: Merged_${i}): number { return v.a + v.d + Merged_${i}.x; }
'
		} else {
			'export const val_${i}: number = ${i};\nexport function f_${i}(x: number): number { return x + val_${i}; }\n'
		}
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(i + 1))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected parallel merge diagnostics: ${res.diagnostics}'
}
