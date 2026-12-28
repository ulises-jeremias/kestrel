module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct W65InstFile {
	name string
	src  string
}

fn w65_inst_check_files(files []W65InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int, skip_teardown bool) checker.CheckResult {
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
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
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
		skip_teardown:         skip_teardown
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

fn w65_diag_sig_list(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}'
	}
	out.sort()
	return out
}

fn test_w65_file_part_tracker_lockfree_steal_and_fast_exit() {
	mut tracker := checker.new_file_part_tracker(2)
	stmts := [mem.NodeId(10), mem.NodeId(20), mem.NodeId(30), mem.NodeId(40), mem.NodeId(50),
		mem.NodeId(60)]
	mut slot := tracker.begin_file_stmts(0, 1, stmts) or {
		assert false, 'expected slot 0 to begin file stmts'
		return
	}
	assert slot.has_work == u64(6)

	mut stolen := tracker.try_steal_stmts() or {
		assert false, 'expected worker 1 to steal stmts from slot 0'
		return
	}
	assert stolen.file_idx == 1
	assert stolen.stmts.len == 6
	assert slot.active_helpers_atomic == u64(1)

	d := diag.Diagnostic{
		file_name: 'a.ts'
		start:     3
		length:    1
		code:      2322
		message:   'stolen diag'
	}
	tracker.finish_stolen_stmts(mut stolen.slot, [d], true)
	assert slot.active_helpers_atomic == u64(0)

	extra, recheck := tracker.end_file_stmts(0)
	assert recheck
	assert extra.len == 1
	assert extra[0].code == 2322

	// Unhelped fast-exit path (1 stmt cannot be stolen since best_rem >= 2)
	small_stmts := [mem.NodeId(1)]
	mut slot2 := tracker.begin_file_stmts(0, 2, small_stmts) or {
		assert false
		return
	}
	assert slot2.has_work == u64(1)
	assert tracker.try_steal_stmts() == none
	extra2, recheck2 := tracker.end_file_stmts(0)
	assert !recheck2
	assert extra2.len == 0
	tracker.free()
}

fn test_w65_outlined_property_access_and_type_ref_paths() {
	opts := tsmod.CompilerOptions{
		strict:                                  .ts_true
		no_lib:                                  .ts_true
		no_emit:                                 .ts_true
		skip_lib_check:                          .ts_true
		strict_null_checks:                      .ts_true
		strict_function_types:                   .ts_true
		no_property_access_from_index_signature: .ts_true
	}
	files := [
		W65InstFile{
			name: 'ns.ts'
			src:  '
export namespace Helpers {
  export const version: number = 1;
  export function make<T, U = string>(v: T): { first: T; second: U } {
    return { first: v, second: "" as unknown as U };
  }
}
export type Pair<A, B = number> = { left: A; right: B };
export class Secret {
  private token: string = "x";
}
'
		},
		W65InstFile{
			name: 'app.ts'
			src:  '
import { Helpers, Pair, Secret } from "./ns";

declare const onlyNull: { a: number } | null;
declare const maybeObj: { a: number } | undefined;
declare const dict: { [k: string]: number };
declare function retNull(): { a: number } | null;

const ok1: number = Helpers.version;
const ok2: Pair<string> = { left: "hi", right: 42 };
const ok3 = Helpers.make(10);

const badNull = onlyNull.a;
const badUndef = maybeObj.a;
const badAnonNull = retNull().a;
const badMissing = ok2.missingProp;
const badPriv = new Secret().token;
const badIdx = dict.foo;
const badUnresolved: NoSuchType = 1 as any;
const badLibMissing: WeakRef<object> = 1 as any;
'
		},
	]
	res_st := w65_inst_check_files(files, opts, .single_threaded, 1, false)
	res_fast := w65_inst_check_files(files, opts, .fast, 4, false)
	res_skip := w65_inst_check_files(files, opts, .fast, 4, true)

	sig_st := w65_diag_sig_list(res_st.diagnostics)
	sig_fast := w65_diag_sig_list(res_fast.diagnostics)
	sig_skip := w65_diag_sig_list(res_skip.diagnostics)

	assert sig_fast == sig_st
	assert sig_skip == sig_st

	mut codes := []u32{cap: res_st.diagnostics.len}
	for d in res_st.diagnostics {
		codes << d.code
	}
	assert 18047 in codes
	assert 18048 in codes
	assert 2531 in codes
	assert 2339 in codes
	assert 2341 in codes
	assert 4111 in codes
	assert 2304 in codes
	assert 2583 in codes
}
