module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W49TestFile {
	name string
	src  string
}

fn w49_check_files(files []W49TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w49_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_wave49_tp_mask_disjoint_and_non_disjoint_fast_parity() {
	files := [
		W49TestFile{
			name: 'defs.d.ts'
			src:  '
				export interface Box<T> {
					readonly value: T;
					mapValue<U>(fn: (x: T) => U): Box<U>;
				}
				export interface Pair<A, B> {
					first: Box<A>;
					second: { nested: B; fixed: { tag: "k" } };
					apply(cb: (a: A) => B): void;
				}
				export declare function makePair<A, B>(a: A, b: B): Pair<A, B>;
			'
		},
		W49TestFile{
			name: 'use1.ts'
			src:  '
				import { makePair } from "./defs";
				const p = makePair(1, "ok");
				const v1: number = p.first.value;
				const v2: string = p.second.nested;
				const mapped = p.first.mapValue((n) => n > 0);
				const b: boolean = mapped.value;
				const bad: string = p.first.value;
				void v1;
				void v2;
				void b;
				void bad;
			'
		},
		W49TestFile{
			name: 'use2.ts'
			src:  '
				import { makePair } from "./defs";
				const q = makePair("hello", true);
				q.apply((s) => s.length > 0);
				q.apply((s) => s.length);
			'
		},
	]
	mut opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	single := w49_check_files(files, opts, .single_threaded, 1)
	assert w49_diag_codes(single) == [2322, 2345, 2322]
	for _ in 0 .. 4 {
		fast_res := w49_check_files(files, opts, .fast, 4)
		assert w49_diag_codes(fast_res) == [2322, 2345, 2322]
	}
}

fn test_wave49_anon_object_dedup_preserves_freshness_under_fast() {
	files := [
		W49TestFile{
			name: 'types.d.ts'
			src:  '
				export type Config = { host: string; port: number };
				export declare function accept(cfg: Config): void;
			'
		},
		W49TestFile{
			name: 'a.ts'
			src:  '
				import { accept } from "./types";
				accept({ host: "localhost", port: 8080, extraA: 1 });
				const okA: { host: string; port: number } = { host: "127.0.0.1", port: 3000 };
				accept(okA);
			'
		},
		W49TestFile{
			name: 'b.ts'
			src:  '
				import { accept } from "./types";
				accept({ host: "example.com", port: 443, extraB: true });
				const okB: { host: string; port: number } = { host: "0.0.0.0", port: 9000 };
				accept(okB);
			'
		},
	]
	mut opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	single := w49_check_files(files, opts, .single_threaded, 1)
	assert w49_diag_codes(single) == [2353, 2353]
	for _ in 0 .. 4 {
		fast_res := w49_check_files(files, opts, .fast, 4)
		assert w49_diag_codes(fast_res) == [2353, 2353]
	}
}

fn test_wave49_lazy_shell_and_partial_record_multiworker_determinism() {
	files := [
		W49TestFile{
			name: 'util.d.ts'
			src:  '
				export type Partial<T> = { [P in keyof T]?: T[P] };
				export type Record<K extends string | number | symbol, T> = { [P in K]: T };
				export interface Service<K extends string, V> {
					patch(updates: Partial<Record<K, V>>): Record<K, V>;
					transform<R>(fn: (rec: Record<K, V>) => R): Service<K, R>;
				}
				export declare function createService<K extends string, V>(init: Record<K, V>): Service<K, V>;
			'
		},
		W49TestFile{
			name: 'c1.ts'
			src:  '
				import { createService } from "./util";
				const svc = createService({ alpha: 1, beta: 2 });
				const out = svc.patch({ alpha: 10 });
				const n: number = out.beta;
				const mapped = svc.transform((r) => ({ alpha: r.alpha > 0, beta: r.beta > 0 }));
				const p = mapped.patch({});
				void n;
				void p;
			'
		},
		W49TestFile{
			name: 'c2.ts'
			src:  '
				import { createService } from "./util";
				const svc2 = createService({ alpha: 1, beta: 2 });
				svc2.patch({ gamma: 3 });
			'
		},
	]
	mut opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	single := w49_check_files(files, opts, .single_threaded, 1)
	assert w49_diag_codes(single) == [2345]
	for _ in 0 .. 4 {
		fast_res := w49_check_files(files, opts, .fast, 4)
		assert w49_diag_codes(fast_res) == [2345]
	}
}
