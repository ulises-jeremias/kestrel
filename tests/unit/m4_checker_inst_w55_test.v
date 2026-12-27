module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W55InstFile {
	name string
	src  string
}

fn w55_inst_check_files(files []W55InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w55_inst_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w55_merge_sorted_union_runs_and_widening_parity() {
	src := '
		type U1 = "a01" | "a02" | "a03" | "a04" | "a05" | "a06" | "a07" | "a08" | "a09" | "a10" | "a11" | "a12";
		type U2 = "b01" | "b02" | "b03" | "b04" | "b05" | "b06" | "b07" | "b08" | "b09" | "b10" | "a05" | "a06";
		type U3 = "c01" | "c02" | "c03" | "c04" | "c05" | "c06" | "c07" | "c08" | "c09" | "c10" | "b03" | "b04";
		type Merged = U1 | U2 | U3;
		const ok1: Merged = "b05";
		const bad1: Merged = "missing";
		type Widened = U1 | U2 | string;
		const ok2: Widened = "anything";
		type NumMerged = 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | number;
		const ok3: NumMerged = 999;
	'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	r_st := w55_inst_check_files([W55InstFile{'u.ts', src}], opts, .single_threaded, 1)
	r_fast := w55_inst_check_files([W55InstFile{'u.ts', src}], opts, .fast, 4)
	assert w55_inst_diag_codes(r_st) == [2322]
	assert w55_inst_diag_codes(r_fast) == [2322]
}

fn test_w55_inst_l1_and_tp_mask_parity_across_workers() {
	types_src := '
		export interface Box<T> { value: T; }
		export interface Pair<A, B> { left: Box<A>; right: [B, A]; }
		export type Wrap<K, V> = Pair<K, V> | { tag: K; extra: V[] };
		export declare function combine<A, B, C>(p: Pair<A, B>, f: (b: B) => C): Wrap<A, C>;
	'
	use1_src := '
		import { Box, Pair, Wrap, combine } from "./types";
		const p1: Pair<number, string> = { left: { value: 1 }, right: ["ok", 2] };
		const w1: Wrap<number, boolean> = combine(p1, (s) => s.length > 0);
		const bad1: Box<number> = { value: "nope" };
	'
	use2_src := '
		import { Box, Pair, Wrap, combine } from "./types";
		const p2: Pair<string, number> = { left: { value: "x" }, right: [42, "y"] };
		const w2: Wrap<string, string> = combine(p2, (n) => n.toFixed(1));
		const bad2: Pair<string, number> = { left: { value: "x" }, right: ["wrong", "y"] };
	'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W55InstFile{'types.ts', types_src},
		W55InstFile{'use1.ts', use1_src},
		W55InstFile{'use2.ts', use2_src},
	]
	r_st := w55_inst_check_files(files, opts, .single_threaded, 1)
	assert w55_inst_diag_codes(r_st) == [2322, 2322]
	for _ in 0 .. 4 {
		r_fast := w55_inst_check_files(files, opts, .fast, 4)
		assert w55_inst_diag_codes(r_fast) == [2322, 2322]
	}
}
