module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct W66InstFile {
	name string
	src  string
}

fn w66_inst_check_files(files []W66InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w66_diag_sig_list(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}'
	}
	out.sort()
	return out
}

fn test_w66_file_part_tracker_class_and_block_lockfree_fast_exit() {
	mut tracker := checker.new_file_part_tracker(2)
	members := [mem.NodeId(101), mem.NodeId(102), mem.NodeId(103), mem.NodeId(104)]
	_ := tracker.begin_class_members(0, 1, mem.NodeId(100), mem.nil_type_id, mem.nil_type_id,
		false, members) or {
		assert false, 'expected begin_class_members to succeed'
		return
	}
	mut cjob := tracker.try_steal_class_members() or {
		assert false, 'expected try_steal_class_members to succeed'
		return
	}
	assert cjob.file_idx == 1
	assert cjob.members.len == 4
	d_cls := diag.Diagnostic{
		file_name: 'cls.ts'
		start:     12
		length:    2
		code:      2322
		message:   'cls helper diag'
	}
	tracker.finish_stolen_class_members(mut cjob.slot, [d_cls], true)
	cextra, crecheck := tracker.end_class_members(0)
	assert crecheck
	assert cextra.len == 1
	assert cextra[0].code == 2322

	// Unhelped fast-exit on class members
	_ := tracker.begin_class_members(0, 2, mem.NodeId(200), mem.nil_type_id, mem.nil_type_id,
		false, [mem.NodeId(201)]) or {
		assert false
		return
	}
	cextra2, crecheck2 := tracker.end_class_members(0)
	assert !crecheck2
	assert cextra2.len == 0

	// Block stmts steal + fast-exit
	_ := tracker.begin_block_stmts(0, 3, mem.NodeId(300), mem.nil_type_id, [
		mem.NodeId(301),
		mem.NodeId(302),
	]) or {
		assert false
		return
	}
	mut bjob := tracker.try_steal_block_stmts() or {
		assert false, 'expected try_steal_block_stmts to succeed'
		return
	}
	assert bjob.file_idx == 3
	tracker.finish_stolen_block_stmts(mut bjob.slot, []diag.Diagnostic{}, false)
	bextra, brecheck := tracker.end_block_stmts(0)
	assert !brecheck
	assert bextra.len == 0

	_ := tracker.begin_block_stmts(0, 4, mem.NodeId(400), mem.nil_type_id, [
		mem.NodeId(401),
	]) or {
		assert false
		return
	}
	bextra2, brecheck2 := tracker.end_block_stmts(0)
	assert !brecheck2
	assert bextra2.len == 0
	tracker.free()
}

fn test_w66_recursive_alias_and_cross_module_iface_sharing_deterministic() {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		no_lib:                .ts_true
		no_emit:               .ts_true
		skip_lib_check:        .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
	}
	mut large_props := []string{cap: 30}
	for i in 0 .. 30 {
		large_props << '  p${i}: number;'
	}
	iface_src := '
export function makeTag<T>(v: T): { tag: T } { return { tag: v }; }
export const sharedVal = makeTag("ok");
export interface BigService {
${large_props.join('\n')}
  readonly meta: typeof sharedVal;
}
'
	files := [
		W66InstFile{
			name: 'service.ts'
			src:  iface_src
		},
		W66InstFile{
			name: 'a.ts'
			src:  '
import { BigService, sharedVal } from "./service";
export function readA(s: BigService): string {
  const t: string = sharedVal.tag;
  return s.meta.tag + t;
}
export function badA(s: BigService): number {
  return s.p0 + s.meta.tag;
}
'
		},
		W66InstFile{
			name: 'b.ts'
			src:  '
import { BigService } from "./service";
export type Inf<T> = Inf<[T]>;
export const boom: Inf<string> = 1 as any;
export function readB(s: BigService): number {
  return s.p1 + s.p29;
}
'
		},
	]
	res_st := w66_inst_check_files(files, opts, .single_threaded, 1)
	res_fast := w66_inst_check_files(files, opts, .fast, 4)

	sig_st := w66_diag_sig_list(res_st.diagnostics)
	sig_fast := w66_diag_sig_list(res_fast.diagnostics)
	assert sig_fast == sig_st

	mut has_2589 := false
	mut has_2322 := false
	for d in res_st.diagnostics {
		if d.code == 2589 || d.code == 2456 {
			has_2589 = true
		}
		if d.code == 2322 {
			has_2322 = true
		}
	}
	assert has_2589
	assert has_2322
}
