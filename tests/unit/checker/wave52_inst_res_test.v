module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W52TestFile {
	name string
	src  string
}

fn w52_check_files(files []W52TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w52_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_wave52_infer_params_buf_stack_and_heap_spill_parity() {
	// Exercises InferParamsBuf stack path (<=8 infer params), heap spill (>8 infer params),
	// and acquire_inference_context_ptr / release_inference_context_ptr across conditional types.
	src := '
interface Wrap<A, B> { left: A; right: B }
type Flip2<T> = T extends Wrap<infer A, infer B> ? [B, A] : never;
type Reverse10<T> = T extends [
	infer T0, infer T1, infer T2, infer T3, infer T4,
	infer T5, infer T6, infer T7, infer T8, infer T9
] ? [T9, T8, T7, T6, T5, T4, T3, T2, T1, T0] : never;

type F1 = Flip2<Wrap<string, number>>;
const f1Ok: F1 = [42, "ok"];
const f1Bad: F1 = ["wrong", 42];

type R10 = Reverse10<[0, 1, 2, 3, 4, 5, 6, 7, 8, 9]>;
const r10Ok: R10 = [9, 8, 7, 6, 5, 4, 3, 2, 1, 0];
const r10Bad: R10 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9];

// any-distributive and recursive conditional base constraint paths
type AnyDist<T> = T extends Wrap<infer X, infer Y> ? X | Y : never;
const ad: AnyDist<any> = "ok";
const adNum: AnyDist<any> = 123;

interface TopLevelConcrete { id: string }
class TopClass { count = 0 }
type KeepConcrete<T> = T extends TopLevelConcrete ? TopClass : never;
const kcOk: KeepConcrete<TopLevelConcrete> = new TopClass();
const kcBad: KeepConcrete<TopLevelConcrete> = "bad";
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	files := [W52TestFile{
		name: 'infer_buf.ts'
		src:  src
	}]
	res_1t := w52_check_files(files, opts, .single_threaded, 1)
	codes_1t := w52_diag_codes(res_1t)
	assert codes_1t == []int{len: 13, init: 2322}

	for _ in 0 .. 4 {
		res_fast := w52_check_files(files, opts, .fast, 4)
		assert w52_diag_codes(res_fast) == codes_1t
	}
}

fn test_wave52_calloc_ring_and_tp_mask_cache_determinism() {
	// Exercises calloc-backed UnionCallRing (expanded tp_mask_cache_slots / sig_tp_mask_cache_slots)
	// and ResSymL2Slot across repeated multi-worker --fast runs without upfront memset.
	mut files := [
		W52TestFile{
			name: 'shared.d.ts'
			src:  '
export interface Node<T> { value: T; next?: Node<T>; }
export interface Pair<A, B> { a: A; b: B; }
export declare function mapPair<A, B, C>(p: Pair<A, B>, fn: (a: A, b: B) => C): Pair<C, B>;
export declare function unwrapNode<T>(n: Node<T>): T;
'
		},
	]
	for i in 0 .. 12 {
		files << W52TestFile{
			name: 'w_${i}.ts'
			src:  '
import { Node, Pair, mapPair, unwrapNode } from "./shared";
export function run_${i}(n: Node<number>, p: Pair<string, boolean>): number {
	const mapped = mapPair(p, (s, flag) => (flag ? s.length : 0));
	const val: number = unwrapNode(n);
	return val + mapped.a;
}
'
		}
	}
	files << W52TestFile{
		name: 'main.ts'
		src:  '
import { run_0 } from "./w_0";
import { run_11 } from "./w_11";
const ok: number = run_0({ value: 1 }, { a: "hi", b: true }) + run_11({ value: 2 }, { a: "yo", b: false });
const bad: string = run_11({ value: 3 }, { a: "no", b: true });
'
	}
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_1t := w52_check_files(files, opts, .single_threaded, 1)
	codes_1t := w52_diag_codes(res_1t)
	assert codes_1t == [2322]

	for _ in 0 .. 6 {
		res_fast := w52_check_files(files, opts, .fast, 4)
		assert w52_diag_codes(res_fast) == codes_1t
	}
}
