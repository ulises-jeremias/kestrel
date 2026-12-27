module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W54InstFile {
	name string
	src  string
}

fn w54_inst_check_files(files []W54InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w54_inst_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w54_facts_in_work_class_member_exported_value_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		no_emit:            .ts_true
		strict_null_checks: .ts_true
	}
	files := [
		W54InstFile{
			name: 'schema.ts'
			src:  '
export interface Box<T> { value: T; tag: "box"; }
export const makeBox = <T>(value: T): Box<T> => ({ value, tag: "box" });
export const sharedConfig: Box<{ a: number; b: string }> = makeBox({ a: 1, b: "ok" });
'
		},
		W54InstFile{
			name: 'svc1.ts'
			src:  '
import { sharedConfig } from "./schema";
export class SvcA {
	cfg = sharedConfig;
	num(): number { return this.cfg.value.a; }
	bad(): number { return this.cfg.value.b; }
}
'
		},
		W54InstFile{
			name: 'svc2.ts'
			src:  '
import { sharedConfig } from "./schema";
export class SvcB {
	cfg = sharedConfig;
	str(): string { return this.cfg.value.b; }
}
'
		},
	]
	r_st := w54_inst_check_files(files, opts, .single_threaded, 1)
	r_fast := w54_inst_check_files(files, opts, .fast, 2)
	assert w54_inst_diag_codes(r_st) == [2322]
	assert w54_inst_diag_codes(r_fast) == [2322]
}

fn test_w54_union_runs_sorted_merge_24_members() {
	opts := tsmod.CompilerOptions{
		strict:  .ts_true
		no_emit: .ts_true
	}
	files := [
		W54InstFile{
			name: 'union_runs.ts'
			src:  '
type U1 = "z9" | "m4" | "a1" | "k7" | "c2" | "x8" | "b3" | "p5";
type U2 = "w1" | "d6" | "q2" | "e9" | "r4" | "f3" | "t8" | "g7";
type U3 = "u2" | "h5" | "v6" | "i1" | "y3" | "j4" | "a1" | "m4" | 10 | 2 | 30;
type All = U1 | U2 | U3;
const ok1: All = "a1";
const ok2: All = 30;
const bad: All = "missing";
'
		},
	]
	r_st := w54_inst_check_files(files, opts, .single_threaded, 1)
	r_fast := w54_inst_check_files(files, opts, .fast, 2)
	assert w54_inst_diag_codes(r_st) == [2322]
	assert w54_inst_diag_codes(r_fast) == [2322]
}

fn test_w54_tr_1to3_and_lazy_sig_prune_parity() {
	opts := tsmod.CompilerOptions{
		strict:  .ts_true
		no_emit: .ts_true
	}
	files := [
		W54InstFile{
			name: 'lazy_prune.ts'
			src:  '
interface Pipeable<A, E, R> {
	map<B>(f: (a: A) => B): Pipeable<B, E, R>;
	peek(f: (a: A) => void): A;
}
function run<A, E, R>(p: Pipeable<A, E, R>, fn: (a: A) => number) {
	return p.map(fn);
}
declare const eff: Pipeable<string, Error, { id: number }>;
const out1: Pipeable<number, Error, { id: number }> = run(eff, (s) => s.length);
const bad1: Pipeable<boolean, Error, { id: number }> = run(eff, (s) => s.length);
'
		},
	]
	r_st := w54_inst_check_files(files, opts, .single_threaded, 1)
	r_fast := w54_inst_check_files(files, opts, .fast, 2)
	assert w54_inst_diag_codes(r_st) == [2322]
	assert w54_inst_diag_codes(r_fast) == [2322]
}

fn test_w54_fresh_object_literal_dedup_excess_check_preserved() {
	opts := tsmod.CompilerOptions{
		strict:  .ts_true
		no_emit: .ts_true
	}
	files := [
		W54InstFile{
			name: 'fresh_obj.ts'
			src:  '
interface TargetA { kind: "a"; x: number; }
interface TargetB { kind: "b"; y: string; }
function accept(v: TargetA): number;
function accept(v: TargetB): string;
function accept(v: TargetA | TargetB): number | string {
	return v.kind === "a" ? v.x : v.y;
}
const r1: number = accept({ kind: "a", x: 1 });
const r2 = accept({ kind: "a", x: 1, extra: true });
'
		},
	]
	r_st := w54_inst_check_files(files, opts, .single_threaded, 1)
	r_fast := w54_inst_check_files(files, opts, .fast, 2)
	assert r_st.diagnostics.len > 0
	assert w54_inst_diag_codes(r_st) == w54_inst_diag_codes(r_fast)
}

fn test_w54_add_libraries_generic_dts_weight() {
	opts := tsmod.CompilerOptions{
		strict:         .ts_true
		no_emit:        .ts_true
		skip_lib_check: .ts_true
	}
	mut dts_lines := []string{cap: 60}
	for i in 0 .. 55 {
		dts_lines << 'export interface HeavyLibType${i}<T> { val${i}: T; tag${i}: number; }'
	}
	files := [
		W54InstFile{
			name: 'leaf.ts'
			src:  'export const leafVal = 1;'
		},
		W54InstFile{
			name: 'heavy_lib.d.ts'
			src:  dts_lines.join('\n')
		},
		W54InstFile{
			name: 'user.ts'
			src:  'import { HeavyLibType0 } from "./heavy_lib"; export const u: HeavyLibType0<number> = { val0: 1, tag0: 2 };'
		},
	]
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
			if spec == './heavy_lib' {
				resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = name_to_fid['heavy_lib.d.ts']
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	mut q := checker.new_file_queue(env, 2)
	mut batch := [4]int{}
	cnt := q.next_batch(mut batch)
	assert cnt >= 1
	// user.ts (idx 2) imports heavy_lib.d.ts exclusively, so add_libraries weights it above leaf.ts (idx 0)
	assert batch[0] == 2
	q.free()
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
}
