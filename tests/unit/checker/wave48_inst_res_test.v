module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W48TestFile {
	name string
	src  string
}

fn w48_check_files(files []W48TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w48_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_wave48_indexed_access_flags_isolation_under_no_unchecked() {
	mut files := [
		W48TestFile{
			name: 'rec_defs.d.ts'
			src:  '
				type Record<K extends string | number | symbol, T> = { [P in K]: T };
			'
		},
	]
	for i in 0 .. 6 {
		files << W48TestFile{
			name: 'expr_${i}.ts'
			src:  '
				export function readKey<T extends Record<string, string>, K extends keyof T>(obj: T, key: K): string | undefined {
					const v = obj[key];
					return v;
				}
				export function badRead<T extends Record<string, string>, K extends keyof T>(obj: T, key: K): string {
					return obj[key];
				}
			'
		}
		files << W48TestFile{
			name: 'type_${i}.ts'
			src:  '
				export type ValAt<T extends Record<string, string>, K extends keyof T> = T[K];
				export function useVal<T extends Record<string, string>, K extends keyof T>(v: ValAt<T, K>): T[K] {
					return v;
				}
				export function acceptRecord(r: Record<string, string>): Record<string, string> {
					const x: ValAt<Record<string, string>, string> = r["a"] ?? "";
					const y: ValAt<Record<string, string>, string> = "ok";
					return { k: x + y };
				}
			'
		}
	}
	opts := tsmod.CompilerOptions{
		strict:                      .ts_true
		strict_null_checks:          .ts_true
		no_unchecked_indexed_access: .ts_true
	}
	r_st := w48_check_files(files, opts, .single_threaded, 1)
	expected := w48_diag_codes(r_st)
	// Each badRead triggers TS2322 because expression-position obj[key] includes undefined
	assert expected.len == 6
	for code in expected {
		assert code == 2322
	}
	// Run 6 fast multi-worker passes to verify no acc_expression_position leaks into type-level T[K]
	for _ in 0 .. 6 {
		r_fast := w48_check_files(files, opts, .fast, 8)
		assert w48_diag_codes(r_fast) == expected
	}
}

fn test_wave48_worker_count_small_repo_cap() {
	// Small non-lib repos (<= 64 files, or <= 128 files & <= 80k nodes like trpc-server) cap at 4 workers
	assert checker.compute_fast_worker_count(944, 50, 52_000, 16) == 4
	assert checker.compute_fast_worker_count(944, 108, 52_000, 12) == 4
	// Medium <= 128 files with 120k nodes caps at 6 workers
	assert checker.compute_fast_worker_count(400, 120, 120_000, 16) == 6
	// Larger > 128 non-lib repos scale up to 16 workers
	assert checker.compute_fast_worker_count(1500, 300, 200_000, 16) == 16
}

fn test_wave48_cross_file_name_resolution_and_many_workers_parity() {
	mut files := [
		W48TestFile{
			name: 'ns_defs.d.ts'
			src:  '
				export declare namespace Outer {
					export interface Item<T> { value: T; tag: string; }
					export function make<T>(v: T): Item<T>;
				}
			'
		},
	]
	for i in 0 .. 12 {
		files << W48TestFile{
			name: 'mod_${i}.ts'
			src:  '
				import { Outer } from "./ns_defs";
				export function run_${i}<T>(x: T): Outer.Item<T> {
					return Outer.make(x);
				}
				export const bad_${i}: Outer.Item<number> = Outer.make("oops");
			'
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	r_st := w48_check_files(files, opts, .single_threaded, 1)
	r_fast10 := w48_check_files(files, opts, .fast, 10)
	assert w48_diag_codes(r_st).len == 12
	for code in w48_diag_codes(r_st) {
		assert code == 2322
	}
	assert w48_diag_codes(r_fast10) == w48_diag_codes(r_st)
}

fn test_wave48_partial_record_does_not_mutate_shared_index_slab() {
	mut files := [
		W48TestFile{
			name: 'util_defs.d.ts'
			src:  '
				type Record<K extends string | number | symbol, T> = { [P in K]: T };
				type Partial<T> = { [P in keyof T]?: T[P] };
				type Readonly<T> = { readonly [P in keyof T]: T[P] };
			'
		},
	]
	for i in 0 .. 12 {
		files << W48TestFile{
			name: 'partial_rec_${i}.ts'
			src:  '
				export type OptMap_${i} = Partial<Record<string, string>>;
				export function acceptOpt_${i}(m: OptMap_${i}, k: string): string | undefined {
					return m[k];
				}
			'
		}
		files << W48TestFile{
			name: 'strict_rec_${i}.ts'
			src:  '
				export interface Env_${i} {
					readonly attrs: Readonly<Record<string, string>>;
				}
				export function takeStrict_${i}(attrs: Readonly<Record<string, string>>): string {
					return attrs["k"] ?? "";
				}
				export function forward_${i}(env: Env_${i}): string {
					const copy: Record<string, string> = {};
					return takeStrict_${i}(env.attrs) + takeStrict_${i}(copy);
				}
			'
		}
	}
	opts := tsmod.CompilerOptions{
		strict:                        .ts_true
		strict_null_checks:            .ts_true
		no_unchecked_indexed_access:   .ts_true
		exact_optional_property_types: .ts_true
	}
	r_st := w48_check_files(files, opts, .single_threaded, 1)
	assert r_st.diagnostics.len == 0
	for _ in 0 .. 8 {
		r_fast12 := w48_check_files(files, opts, .fast, 12)
		assert r_fast12.diagnostics.len == 0
	}
}
