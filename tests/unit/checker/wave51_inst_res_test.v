module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W51TestFile {
	name string
	src  string
}

fn w51_check_files(files []W51TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w51_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_wave51_pair_union_and_intersection_semantics_and_determinism() {
	src := '
interface A { a: string }
interface B { b: number }
interface CtorA { new(x: string): { kind: "a" } }
interface CtorB { new(x: number): { kind: "b" } }

type PairAB = A & B;
const ab: PairAB = { a: "ok", b: 1 };
const badAb: PairAB = { a: "only" };

type BadPrimIsect = string & null;
const neverVal: BadPrimIsect = "nope" as any;
const neverLit: BadPrimIsect = "fail";

type UnionLit = string | "lit";
const ul: UnionLit = "anything";
const ulBad: UnionLit = 42;

type ManyLit = "a" | "b" | "c" | "d" | "e" | "f" | "g" | "h" | "i" | "j" | "k" | "l";
const mlOk: ManyLit = "k";
const mlBad: ManyLit = "z";

declare const ctorAB: CtorA & CtorB;
const cRes = new ctorAB("hi");
const cKind: "a" = cRes.kind;
const mTag: string = mergeFnDts.tag;
'
	mut opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}

	files := [
		W51TestFile{
			name: 'ambient.d.ts'
			src:  '
declare function mergeFnDts(x: number): void;
declare namespace mergeFnDts { export const tag: string; }
'
		},
		W51TestFile{
			name: 'pair_isect.ts'
			src:  src
		},
	]
	res_1t := w51_check_files(files, opts, .single_threaded, 1)
	codes_1t := w51_diag_codes(res_1t)
	// badAb (TS2741), neverVal/neverLit/ulBad/mlBad (TS2322) -> no TS1155 from ambient.d.ts
	assert codes_1t.len >= 4
	assert codes_1t[0] == 2741

	for _ in 0 .. 4 {
		res_fast := w51_check_files(files, opts, .fast, 4)
		assert w51_diag_codes(res_fast) == codes_1t
	}
}

fn test_wave51_parallel_fast_worker_l2_and_ring_init_parity() {
	mut files := [
		W51TestFile{
			name: 'types.d.ts'
			src:  '
export interface Box<T, U = string> {
	value: T;
	label: U;
}
export namespace NS {
	export interface Inner { id: number; }
}
export type RemapNoId<T> = { [K in keyof T as Exclude<K, "secret">]: T[K] } & { [x: string]: unknown };
'
		},
	]
	for i in 0 .. 8 {
		files << W51TestFile{
			name: 'mod_${i}.ts'
			src:  '
import { Box, NS, RemapNoId } from "./types";
export function useBox_${i}(b: Box<number>): number {
	const inner: NS.Inner = { id: b.value };
	const u: number | string | boolean | null = b.value > 0 ? inner.id : b.label;
	const r: RemapNoId<{ ok: number; secret: string; [k: string]: unknown }> = { ok: 1, extra: true };
	return typeof u === "number" ? (r.ok as number) : 0;
}
'
		}
	}
	files << W51TestFile{
		name: 'entry.ts'
		src:  '
import { useBox_0 } from "./mod_0";
import { useBox_7 } from "./mod_7";
const a: number = useBox_0({ value: 1, label: "x" });
const b: string = useBox_7({ value: 2, label: "y" });
'
	}
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}

	res_1t := w51_check_files(files, opts, .single_threaded, 1)
	codes_1t := w51_diag_codes(res_1t)
	assert codes_1t == [2322]

	for _ in 0 .. 4 {
		res_fast := w51_check_files(files, opts, .fast, 4)
		assert w51_diag_codes(res_fast) == codes_1t
	}
}

fn test_wave51_distributive_conditional_simple_mapper_and_infer_parity() {
	src := '
interface Box<V> { v: V }
interface Pair<A, B> { left: A; right: B }
type Dist<T, U> = T extends Box<infer V> ? [V, U] : U;
type FiveInfer<T> = T extends [infer A, infer B, infer C, infer D, infer E] ? [E, D, C, B, A] : never;
type ConcreteIface<T> = Pair<string, number>;

type R1 = Dist<Box<number> | Box<boolean> | string, "tag">;
const r1Ok1: R1 = [1, "tag"];
const r1Ok2: R1 = [true, "tag"];
const r1Ok3: R1 = "tag";
const r1Bad: R1 = [1, "wrong"];

type R2 = FiveInfer<[1, 2, 3, 4, 5]>;
const r2Ok: R2 = [5, 4, 3, 2, 1];
const r2Bad: R2 = [1, 2, 3, 4, 5];

const c1: ConcreteIface<unknown> = { left: "x", right: 2 };
const c2: ConcreteIface<unknown> = { left: 2, right: "x" };
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}

	files := [W51TestFile{
		name: 'cond_infer.ts'
		src:  src
	}]
	res_1t := w51_check_files(files, opts, .single_threaded, 1)
	codes_1t := w51_diag_codes(res_1t)
	// r1Bad (TS2322), r2Bad (4x TS2322 per element), c2 (2x TS2322 per property)
	assert codes_1t == [2322, 2322, 2322, 2322, 2322, 2322, 2322]

	for _ in 0 .. 4 {
		res_fast := w51_check_files(files, opts, .fast, 4)
		assert w51_diag_codes(res_fast) == codes_1t
	}
}
