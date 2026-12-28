module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W63InstFile {
	name string
	src  string
}

fn w63_inst_check_files(files []W63InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w63_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_name}:${d.start}:TS${d.code}:${d.message}'
	}
	out.sort()
	return out
}

fn test_w63_cross_file_augmented_navigator_cycle_bounded_and_deterministic() {
	files := [
		W63InstFile{
			name: 'nav.d.ts'
			src:  '
export interface RootNavigator {}
export type PrivateBox<T> = { readonly __box?: T };
export type ParamListOf<T> = T extends { readonly Screen: unknown } & PrivateBox<infer V> ? V : {};
export interface RootParamList extends ParamListOf<RootNavigator> {}
export type NavProp<P extends {}, R extends keyof P = keyof P> = {
  navigate(name: R, params?: P[R]): void;
  getState(): { routes: { name: keyof P }[] };
};
export declare function useNav<T = NavProp<RootParamList>>(): T;
export declare function createStack<const S>(cfg: S): { Screen: unknown } & PrivateBox<{ [K in keyof S]: undefined }>;
'
		},
		W63InstFile{
			name: 'a.ts'
			src:  '
import { useNav } from "./nav";
export function useHome(): { routes: { name: string }[] } {
  const n = useNav();
  return n.getState();
}
'
		},
		W63InstFile{
			name: 'b.ts'
			src:  '
import { useNav } from "./nav";
export function useOther(): { routes: { name: string }[] } {
  const n = useNav();
  n.navigate("Home");
  return n.getState();
}
'
		},
		W63InstFile{
			name: 'stack.ts'
			src:  '
import { createStack } from "./nav";
import { useHome } from "./a";
import { useOther } from "./b";
export const RootStack = createStack({
  Home: useHome,
  Other: useOther,
});
export type RootStackType = typeof RootStack;
declare module "./nav" {
  interface RootNavigator extends RootStackType {}
}
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_1t := w63_inst_check_files(files, opts, .single_threaded, 1)
	res_f1 := w63_inst_check_files(files, opts, .fast, 1)
	sig_1t := w63_diag_sig(res_1t)
	assert res_1t.diagnostics.len == 0
	assert w63_diag_sig(res_f1) == sig_1t
	for _ in 0 .. 20 {
		res_fast := w63_inst_check_files(files, opts, .fast, 4)
		assert w63_diag_sig(res_fast) == sig_1t
		assert res_fast.stats.instantiations < 50000
	}
}

fn test_w63_dts_param_tr_and_union_object_sorting_deterministic() {
	files := [
		W63InstFile{
			name: 'lib.d.ts'
			src:  '
export type Box<T> = { readonly value: T };
export type OrEmpty<T> = Box<T> | { readonly a: string } | { readonly b: number };
export declare function id<T>(x: OrEmpty<T>): OrEmpty<T>;
'
		},
		W63InstFile{
			name: 'u1.ts'
			src:  '
import { id, type OrEmpty } from "./lib";
export const x1: OrEmpty<string> = id({ value: "ok" });
'
		},
		W63InstFile{
			name: 'u2.ts'
			src:  '
import { id, type OrEmpty } from "./lib";
export const x2: OrEmpty<string> = id({ a: "ok" });
export const bad: OrEmpty<string> = id({ b: "nope" });
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_1t := w63_inst_check_files(files, opts, .single_threaded, 1)
	sig_1t := w63_diag_sig(res_1t)
	assert res_1t.diagnostics.len > 0
	res_fast := w63_inst_check_files(files, opts, .fast, 4)
	assert w63_diag_sig(res_fast) == sig_1t
}

fn test_w63_file_part_tracker_active_stmt_jobs_fast_skip_and_steal() {
	mut tracker := checker.new_file_part_tracker(4)
	assert tracker.active_stmt_jobs == 0
	assert tracker.try_steal_stmts() == none
	stmts := [mem.NodeId(1), mem.NodeId(2), mem.NodeId(3), mem.NodeId(4)]
	mut slot := tracker.begin_file_stmts(0, 1, stmts) or { panic('expected stmt slot') }
	assert tracker.active_stmt_jobs == 1
	mut job := tracker.try_steal_stmts() or { panic('expected stolen stmt job') }
	assert job.file_idx == 1
	assert job.stmts.len == 4
	tracker.finish_stolen_stmts(mut job.slot, [], false)
	extra, recheck := tracker.end_file_stmts(0)
	assert extra.len == 0
	assert !recheck
	assert tracker.active_stmt_jobs == 0
	assert tracker.try_steal_stmts() == none
	tracker.free()
}

fn test_w63_medium_file_24k_stmt_steal_deterministic() {
	mut lines := []string{cap: 650}
	lines << 'export type Pair<A, B> = { a: A; b: B };'
	for i in 0 .. 450 {
		lines << 'export const item_${i}: Pair<number, string> = { a: ${i}, b: "v${i}" };'
	}
	lines << 'export const bad_item: Pair<number, string> = { a: "wrong", b: "ok" };'
	big_src := lines.join('\n')
	assert big_src.len >= 24576
	files := [
		W63InstFile{
			name: 'big_mod.ts'
			src:  big_src
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_1t := w63_inst_check_files(files, opts, .single_threaded, 1)
	res_fast := w63_inst_check_files(files, opts, .fast, 4)
	assert w63_diag_sig(res_fast) == w63_diag_sig(res_1t)
	assert res_fast.diagnostics.len == 1
}
