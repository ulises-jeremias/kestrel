module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W59InstFile {
	name string
	src  string
}

fn w59_inst_check_files(files []W59InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w59_inst_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w59_intersection_heap_and_literal_domain_pruning() {
	src := '
		type A1 = { p1: number } & { p2: string } & { p3: boolean };
		type A2 = { p4: number } & { p5: string } & { p6: boolean };
		type A3 = { p7: number } & { p8: string } & { p9: boolean } & { p10: number };
		type BigIsect = A1 & A2 & A3 & { p11: string };

		declare const b: BigIsect;
		export const ok1: number = b.p1;
		export const ok10: number = b.p10;
		export const ok11: string = b.p11;

		type LitStr = string & "hello" & { tag: 1 };
		export const lsOk: LitStr = "hello" as LitStr;
		export const lsBad: LitStr = "world" as any;

		type Impossible = { x: number } & null & { y: string } & { z: boolean } & { w: number } & { q: string } & { r: boolean } & { s: number } & { t: string };
		export function checkNever(v: Impossible): never {
			return v;
		}
	'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_single := w59_inst_check_files([W59InstFile{'isect.ts', src}], opts, .single_threaded,
		1)
	res_fast := w59_inst_check_files([W59InstFile{'isect.ts', src}], opts, .fast, 2)
	assert w59_inst_diag_codes(res_single) == []
	assert w59_inst_diag_codes(res_fast) == []
}

fn test_w59_property_access_atom_and_single_hash_bloom() {
	ns_file := '
		export namespace Mod {
			export interface Item { id: number; label: string; }
			export const defaultItem: Item = { id: 1, label: "x" };
			export function make(id: number): Item { return { id, label: "y" }; }
		}
	'
	mut lines := []string{}
	lines << 'import { Mod } from "./mod";'
	for i in 0 .. 28 {
		lines << 'export const sym_${i}: number = ${i};'
	}
	lines << '
		export const fromNs: number = Mod.defaultItem.id;
		export const fromCall: string = Mod.make(sym_0).label;

		type BigUnion =
			| { kind: "a"; val: number }
			| { kind: "b"; val: number }
			| { kind: "c"; val: string }
			| { kind: "d"; val: boolean };
		declare const bu: BigUnion | undefined;
		export const optVal: number | string | boolean | undefined = bu?.val;
		export const missingProp: number = Mod.defaultItem.nope;
	'
	main_src := lines.join('\n')
	files := [
		W59InstFile{'mod.ts', ns_file},
		W59InstFile{'main.ts', main_src},
	]
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_single := w59_inst_check_files(files, opts, .single_threaded, 1)
	res_fast := w59_inst_check_files(files, opts, .fast, 2)
	assert w59_inst_diag_codes(res_single) == [2339]
	assert w59_inst_diag_codes(res_fast) == [2339]
}
