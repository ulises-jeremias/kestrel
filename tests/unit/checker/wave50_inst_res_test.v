module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W50TestFile {
	name string
	src  string
}

fn w50_check_files(files []W50TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w50_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_wave50_second_hit_promotion_and_cross_file_sym_cache_parity() {
	mut files := [
		W50TestFile{
			name: 'core.d.ts'
			src:  '
				export interface Box<T> {
					readonly value: T;
					map<U>(fn: (x: T) => U): Box<U>;
				}
				export declare function wrap<T>(v: T): Box<T>;
				export declare function unwrap<T>(b: Box<T>): T;
			'
		},
	]
	for i in 0 .. 8 {
		files << W50TestFile{
			name: 'f_${i}.ts'
			src:  '
				import { wrap, unwrap } from "./core";
				const b1 = wrap(${i});
				const b2 = wrap(${i + 1});
				const m1 = b1.map((x) => x + 1);
				const m2 = b2.map((x) => x > 0);
				const ok: number = unwrap(m1);
				const bad: string = unwrap(m2);
				void ok;
				void bad;
			'
		}
	}
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	single := w50_check_files(files, opts, .single_threaded, 1)
	expected := w50_diag_codes(single)
	assert expected == [2322, 2322, 2322, 2322, 2322, 2322, 2322, 2322]
	for _ in 0 .. 6 {
		fast_res := w50_check_files(files, opts, .fast, 4)
		assert w50_diag_codes(fast_res) == expected
	}
}

fn test_wave50_bf_has_mod_cache_and_enclosing_namespaces() {
	files := [
		W50TestFile{
			name: 'ns.d.ts'
			src:  '
				export namespace Outer {
					export interface Entry<T> {
						item: T;
					}
					export type Key = "a" | "b";
				}
			'
		},
		W50TestFile{
			name: 'local_ns.ts'
			src:  '
				import { Outer } from "./ns";
				namespace Local {
					export interface Info { count: number }
					export function read(e: Outer.Entry<Info>): number {
						return e.item.count;
					}
					export function bad(e: Outer.Entry<Info>): string {
						return e.item.count;
					}
				}
				const k: Outer.Key = "a";
				void Local.read;
				void Local.bad;
				void k;
			'
		},
		W50TestFile{
			name: 'plain.ts'
			src:  '
				import { Outer } from "./ns";
				const e: Outer.Entry<number> = { item: 42 };
				const bad: Outer.Entry<string> = { item: 42 };
				void e;
				void bad;
			'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	single := w50_check_files(files, opts, .single_threaded, 1)
	expected := w50_diag_codes(single)
	assert expected == [2322, 2322]
	for _ in 0 .. 4 {
		fast_res := w50_check_files(files, opts, .fast, 4)
		assert w50_diag_codes(fast_res) == expected
	}
}

fn test_wave50_outlined_type_nodes_and_free_var_tp_mask_parity() {
	files := [
		W50TestFile{
			name: 'types.d.ts'
			src:  '
				export type Mapped<T> = { readonly [K in keyof T]?: T[K] };
				export type Pair<A, B> = [A, B];
				export type Tag<S extends string> = `pre_\${S}`;
			'
		},
		W50TestFile{
			name: 'check.ts'
			src:  '
				import { Mapped, Pair, Tag } from "./types";
				const p: Pair<number, { a: string; b: boolean }> = [1, { a: "x", b: true }];
				const m: Mapped<{ x: number; y: string }> = { x: 1 };
				const t: Tag<"ok"> = "pre_ok";
				const badT: Tag<"ok"> = "wrong";
				void p;
				void m;
				void t;
				void badT;
			'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	single := w50_check_files(files, opts, .single_threaded, 1)
	expected := w50_diag_codes(single)
	assert expected == [2322]
	for _ in 0 .. 4 {
		fast_res := w50_check_files(files, opts, .fast, 4)
		assert w50_diag_codes(fast_res) == expected
	}
}
