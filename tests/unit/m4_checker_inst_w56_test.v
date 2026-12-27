module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W56InstFile {
	name string
	src  string
}

fn w56_inst_check_files(files []W56InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w56_inst_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w56_stack_and_large_spill_intersections() {
	mut parts := []string{}
	mut names := []string{}
	for i in 0 .. 70 {
		parts << 'type P${i} = { p${i}: number };'
		names << 'P${i}'
	}
	mid36 := names[..36].join(' & ')
	big70 := names.join(' & ')
	mut u20_items := []string{}
	for i in 0 .. 20 {
		u20_items << '"k${i}"'
	}
	u20 := u20_items.join(' | ')
	src := parts.join('\n') + '
		type Inter36 = ${mid36};
		type Inter70 = ${big70};
		declare const v36: Inter36;
		const ok36: number = v36.p35;
		declare const v70: Inter70;
		const ok70: number = v70.p69;
		const bad70: string = v70.p69;
		type LitRed = string & "hello";
		const lr_ok: LitRed = "hello";
		const lr_bad: LitRed = "world";
		type Disjoint = string & number;
		const dj: Disjoint = "nope" as never;
		type BigDist = (${u20}) & ("k19" | "other");
		const bd_ok: BigDist = "k19";
		const bd_bad: BigDist = "missing";
		type U20B = (${u20}) & { tag?: number };
		declare const u20b: U20B;
		const u20b_ok: string | undefined = u20b.tag ? "x" : undefined;
	'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	r_st := w56_inst_check_files([W56InstFile{'inter.ts', src}], opts, .single_threaded, 1)
	r_fast := w56_inst_check_files([W56InstFile{'inter.ts', src}], opts, .fast, 4)
	assert w56_inst_diag_codes(r_st) == [2322, 2322, 2322]
	assert w56_inst_diag_codes(r_fast) == [2322, 2322, 2322]
}

fn test_w56_conditional_alias_and_mapped_outlining_parity() {
	types_src := '
		export type DeepBox<T> = { value: T };
		export type Unbox<T> = T extends DeepBox<infer U> ? Unbox<U> : T;
		export type MapReq<T> = { [K in keyof T]-?: T[K] };
		export interface Obj { a?: number; b?: string }
	'
	use1_src := '
		import { DeepBox, Unbox, MapReq, Obj } from "./types";
		const u1: Unbox<DeepBox<DeepBox<number>>> = 42;
		const u1_bad: Unbox<DeepBox<DeepBox<number>>> = "x";
		const m1: MapReq<Obj> = { a: 1, b: "ok" };
		const m1_bad: MapReq<Obj> = { a: 1 };
	'
	use2_src := '
		import { DeepBox, Unbox, MapReq, Obj } from "./types";
		const u2: Unbox<DeepBox<string>> = "hi";
		const m2: MapReq<Obj> = { a: 2, b: "yes" };
	'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W56InstFile{'types.ts', types_src},
		W56InstFile{'use1.ts', use1_src},
		W56InstFile{'use2.ts', use2_src},
	]
	r_st := w56_inst_check_files(files, opts, .single_threaded, 1)
	assert w56_inst_diag_codes(r_st) == [2322, 2741]
	for _ in 0 .. 4 {
		r_fast := w56_inst_check_files(files, opts, .fast, 4)
		assert w56_inst_diag_codes(r_fast) == [2322, 2741]
	}
}
