module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W57ExprFile {
	name string
	src  string
}

fn w57_expr_check_files(files []W57ExprFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w57_expr_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w57_sync_cur_nr_and_bf_bloom_cross_file() {
	mut dts_lines := []string{}
	for i in 0 .. 40 {
		dts_lines << 'export declare const extVar${i}: number;'
		dts_lines << 'export interface ExtType${i} { v${i}: number; }'
	}
	mut main_lines := ['import { extVar0, ExtType0 } from "./ext";']
	main_lines << 'declare const globalTok: string;'
	main_lines << 'namespace LocalNs {'
	main_lines << '  export const inside = 1;'
	main_lines << '  export type Inner = { x: number };'
	main_lines << '  export function getInner(): Inner { return { x: inside }; }'
	main_lines << '}'
	for i in 0 .. 32 {
		main_lines << 'const loc${i}: ExtType0 = { v0: ${i} };'
	}
	main_lines << 'const sum: number = extVar0 + LocalNs.getInner().x + loc0.v0;'
	main_lines << 'const gLen: number = globalTok.length;'
	main_lines << 'const bad: number = globalTok;'

	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	files := [
		W57ExprFile{'ext.d.ts', dts_lines.join('\n')},
		W57ExprFile{'main.ts', main_lines.join('\n')},
	]
	res_single := w57_expr_check_files(files, opts, .single_threaded, 1)
	res_fast := w57_expr_check_files(files, opts, .fast, 2)
	assert w57_expr_diag_codes(res_single) == [2322]
	assert w57_expr_diag_codes(res_fast) == [2322]
}

fn test_w57_this_type_and_anon_object_property_lookup() {
	src := '
		interface Fluent {
			set(n: number): this;
			value: number;
		}
		class SubFluent implements Fluent {
			value = 1;
			extra = "ok";
			set(n: number): this {
				this.value = n;
				return this;
			}
		}
		const sf = new SubFluent();
		const s1: string = sf.set(2).extra;
		const anon = { a: 1, b: "two" };
		const a1: number = anon.a;
		const bad: number = sf.set(3).extra;
	'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_single := w57_expr_check_files([W57ExprFile{'a.ts', src}], opts, .single_threaded,
		1)
	res_fast := w57_expr_check_files([W57ExprFile{'a.ts', src}], opts, .fast, 2)
	assert w57_expr_diag_codes(res_single) == [2322]
	assert w57_expr_diag_codes(res_fast) == [2322]
}
