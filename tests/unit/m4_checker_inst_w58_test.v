module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W58InstFile {
	name string
	src  string
}

fn w58_inst_check_files(files []W58InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w58_inst_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w58_cross_file_dts_symbol_resolution_and_deferred_bloom_parity() {
	dts := '
		export interface Alpha<T> { value: T; length: number; }
		export interface Beta { tag: string; count: number; }
		export namespace NS {
			export interface Inner { flag: boolean; }
		}
		export type Pair<A, B = string> = Alpha<A> | { extra: B };
	'
	mut lines := []string{}
	lines << 'import { Alpha, Beta, NS, Pair } from "./defs";'
	for i in 0 .. 52 {
		lines << 'export const local_${i}: number = ${i};'
	}
	lines << '
		declare const arr: Alpha<number>;
		export const lenOk: number = arr.length;
		export const pOk: Pair<number> = { value: local_0, length: lenOk };
		export const pObj: Pair<number, boolean> = { extra: true };
		export const nsOk: NS.Inner = { flag: true };
		export const bOk: Beta = { tag: "ok", count: local_1 };
		export const badProp: number = bOk.missingProp;
	'
	consumer_a := lines.join('\n')
	consumer_b := '
		import { Alpha, Beta, NS } from "./defs";
		export const aRef: Alpha<string> = { value: "x", length: 1 };
		export const innerRef: NS.Inner = { flag: false };
		export const badAssign: Beta = { tag: 123, count: 1 };
	'
	files := [
		W58InstFile{'defs.d.ts', dts},
		W58InstFile{'a.ts', consumer_a},
		W58InstFile{'b.ts', consumer_b},
	]
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_single := w58_inst_check_files(files, opts, .single_threaded, 1)
	res_fast := w58_inst_check_files(files, opts, .fast, 4)
	mut c_single := w58_inst_diag_codes(res_single)
	mut c_fast := w58_inst_diag_codes(res_fast)
	c_single.sort()
	c_fast.sort()
	assert c_single == [2322, 2339]
	assert c_fast == [2322, 2339]
}

fn test_w58_union_sort_key_and_property_fast_path() {
	src := '
		interface Box<T> { val: T; }
		type U1 = Box<number> | Box<string> | { a: 1 } | { b: 2 } | "k1" | "k2" | "k3" | "k4";
		type U2 = { c: 3 } | { d: 4 } | "k5" | "k6" | "k7" | "k8" | Box<boolean>;
		type BigU = U1 | U2;

		declare const u: BigU;
		export const checkStr: BigU = "k1";
		export const checkObj: BigU = { a: 1 };
		export const checkBad: BigU = "missing";

		interface WithThis { x: number; getSelf(): this; }
		interface SubThis extends WithThis { y: string; }
		declare const s: SubThis;
		export const sx: number = s.x;
		export const sy: string = s.getSelf().y;
		export const sMissing: number = s.nope;

		declare const tup: [number, string];
		export const tLen: number = tup.length;
		declare const uProp: { k: number } | { k: string };
		export const uk: number | string = uProp.k;
	'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_single := w58_inst_check_files([W58InstFile{'u.ts', src}], opts, .single_threaded,
		1)
	res_fast := w58_inst_check_files([W58InstFile{'u.ts', src}], opts, .fast, 2)
	assert w58_inst_diag_codes(res_single) == [2322, 2339]
	assert w58_inst_diag_codes(res_fast) == [2322, 2339]
}
