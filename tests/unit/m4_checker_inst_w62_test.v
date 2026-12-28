module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W62InstFile {
	name string
	src  string
}

fn w62_inst_check_files(files []W62InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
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

fn w62_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_name}:${d.start}:TS${d.code}:${d.message}'
	}
	out.sort()
	return out
}

fn test_w62_deterministic_union_type_ref_and_intersection_order_across_modes() {
	files := [
		W62InstFile{
			name: 'types.d.ts'
			src:  '
export interface EffectBox<A, E> {
  readonly _A: A;
  readonly _E: E;
}
export type RpcResult<K extends string> = K extends "a" ? { readonly alpha: number } : { readonly beta: string };
export declare function makeFirst<A, E>(fn: () => EffectBox<A, E>): { readonly run: () => A };
export declare const wrapFn: <Args extends readonly unknown[], R>(
  body: (...args: Args) => R
) => (...args: Args) => EffectBox<RpcResult<Args>, never>;
'
		},
		W62InstFile{
			name: 'rpc.ts'
			src:  '
import { type EffectBox, type RpcResult, wrapFn } from "./types";
export const callGuarded = wrapFn(<T extends "a" | "b">(tag: T): RpcResult<T> => ({} as RpcResult<T>));
export const callForward = <T extends "a" | "b">(tag: T) => callGuarded(tag);
'
		},
		W62InstFile{
			name: 'wrapper.ts'
			src:  '
import { type EffectBox, type RpcResult, makeFirst } from "./types";
import { callForward } from "./rpc";
export function makeRpcWrapper<TTag extends "a" | "b">(opts: {
  readonly tag: TTag;
  readonly execute?: (tag: TTag) => EffectBox<RpcResult<TTag>, never>;
}) {
  return makeFirst(() => opts.execute?.(opts.tag) ?? callForward(opts.tag));
}
'
		},
		W62InstFile{
			name: 'consumer1.ts'
			src:  '
import { makeRpcWrapper } from "./wrapper";
const w = makeRpcWrapper({ tag: "a" });
const r = w.run();
export const bad: number = r.missingProp;
'
		},
		W62InstFile{
			name: 'consumer2.ts'
			src:  '
import { callForward } from "./rpc";
import { makeRpcWrapper } from "./wrapper";
const c = callForward("a");
const w = makeRpcWrapper({ tag: "a" });
const r = w.run();
export const okCheck: boolean = typeof r === "object" && typeof c === "object";
'
		},
		W62InstFile{
			name: 'consumer3.ts'
			src:  '
import { makeRpcWrapper } from "./wrapper";
export function runIt() {
  const w = makeRpcWrapper({ tag: "a" });
  return w.run().missingOther;
}
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		no_emit:            .ts_true
	}
	res_single := w62_inst_check_files(files, opts, .single_threaded, 1)
	sig_single := w62_diag_sig(res_single)
	assert sig_single.len >= 2
	for _ in 0 .. 8 {
		res_fast := w62_inst_check_files(files, opts, .fast, 4)
		sig_fast := w62_diag_sig(res_fast)
		assert sig_fast == sig_single
	}
}

fn test_w62_dts_global_ident_and_trivial_nodes_and_disjoint_instantiation() {
	files := [
		W62InstFile{
			name: 'defs.d.ts'
			src:  '
export interface Box<T> {
  readonly value: T;
  readonly tag: "lit";
  readonly opt?: (string | number);
  readonly selfRef?: Box<string>;
}
export declare function idBox<T>(b: Box<T>): Box<T>;
'
		},
		W62InstFile{
			name: 'app.ts'
			src:  '
import { type Box, idBox } from "./defs";
declare const b1: Box<number>;
const out = idBox(b1);
export const n: number = out.value;
export const bad: number = out.tag;
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		no_emit:            .ts_true
	}
	res_1t := w62_inst_check_files(files, opts, .single_threaded, 1)
	res_4t := w62_inst_check_files(files, opts, .fast, 4)
	assert w62_diag_sig(res_1t) == w62_diag_sig(res_4t)
	assert res_4t.diagnostics.len == 1
	assert res_4t.diagnostics[0].code == 2322
}
