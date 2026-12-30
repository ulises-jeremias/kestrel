module main

import src.checker
import src.diag
import src.fs
import src.module as tsmod
import src.program
import strings

fn make_mem_fs_tarjan(files map[string]string) fs.VFS {
	disk := fs.new_os_fs_with_case(true)
	mut ofs := fs.new_overlay_fs(disk, '/proj')
	for path, content in files {
		ofs.set_overlay(path, content, 1)
	}
	return fs.VFS(ofs)
}

fn find_file_idx(prog &program.Program, path string) int {
	for i, sf in prog.files {
		if sf.file_name == path {
			return i
		}
	}
	return -1
}

fn format_diag_with_prog(d diag.Diagnostic, prog &program.Program) string {
	mut sb := strings.new_builder(128)
	sf_idx := find_file_idx(prog, d.file_name)
	lm := if sf_idx >= 0 { prog.files[sf_idx].line_map } else { diag.empty_line_map }
	txt := if sf_idx >= 0 { prog.files[sf_idx].text } else { '' }
	diag.append_formatted_diagnostic(mut sb, d, txt, &lm, diag.FormatOptions{
		pretty: false
	})
	return sb.str()
}

fn collect_code_summary(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.code}'
	}
	out.sort()
	return out
}

fn test_tarjan_scc_linear_chain_transitive_reexport() {
	mfs := make_mem_fs_tarjan({
		'/proj/c.ts': 'export interface DeepVal { id: number; tag: string; }\nexport function rawDeep(): DeepVal { return { id: 7, tag: "ok" }; }\n'
		'/proj/b.ts': 'import { DeepVal, rawDeep } from "./c";\nexport type { DeepVal };\nexport function makeDeep(): DeepVal { return rawDeep(); }\n'
		'/proj/a.ts': 'import { makeDeep, DeepVal } from "./b";\nconst v: DeepVal = makeDeep();\nexport const bad: string = v.id;\n'
	})
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  ['/proj/a.ts']
		current_dir: '/proj'
		fsys:        mfs
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			strict:         .ts_true
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			pretty:         .ts_false
			fast:           .ts_true
		}
	})
	idx_a := find_file_idx(prog, '/proj/a.ts')
	idx_b := find_file_idx(prog, '/proj/b.ts')
	idx_c := find_file_idx(prog, '/proj/c.ts')
	assert idx_a >= 0 && idx_b >= 0 && idx_c >= 0

	assert prog.leaf_release_allowed[idx_a]
	assert !prog.leaf_release_allowed[idx_b]
	assert !prog.leaf_release_allowed[idx_c]

	plan := prog.scc_release_plan
	assert !isnil(plan)
	assert plan.scc_count == 3
	assert plan.eligible_file_count == 3
	assert plan.pinned_scc_count == 0
	scc_a := plan.scc_of_file[idx_a]
	scc_b := plan.scc_of_file[idx_b]
	scc_c := plan.scc_of_file[idx_c]
	assert scc_a != scc_b && scc_b != scc_c && scc_a != scc_c
	assert plan.scc_in_deg[scc_a] == 0
	assert plan.scc_in_deg[scc_b] == 1
	assert plan.scc_in_deg[scc_c] == 1

	diags := prog.check_and_emit(false)
	mut saw_2322 := false
	for d in diags {
		if d.code == 2322 && d.file_name == '/proj/a.ts' {
			saw_2322 = true
			formatted := format_diag_with_prog(d, prog)
			assert formatted.contains('TS2322')
			assert formatted.contains('/proj/a.ts(3,')
		}
	}
	assert saw_2322
	assert prog.files[idx_a].tree_freed
	assert prog.files[idx_b].tree_freed
	assert prog.files[idx_c].tree_freed
	assert prog.bound_files[idx_a].flows.nodes.len == 0
	assert prog.bound_files[idx_b].flows.nodes.len == 0
	assert prog.bound_files[idx_c].flows.nodes.len == 0
	assert prog.files[idx_a].line_map.line_starts.len > 0
	prog.free()
}

fn test_tarjan_scc_cycle_imported_by_root() {
	mfs := make_mem_fs_tarjan({
		'/proj/b.ts': 'import { pong } from "./c";\nexport interface BVal { n: number; }\nexport function ping(x: number): string { return x > 0 ? pong(x - 1) : "done"; }\nexport function makeB(): BVal { return { n: 1 }; }\n'
		'/proj/c.ts': 'import { ping, BVal } from "./b";\nexport function pong(x: number): string { return ping(x); }\nexport function readB(b: BVal): number { return b.n; }\n'
		'/proj/a.ts': 'import { ping, makeB } from "./b";\nexport const s: string = ping(2);\nexport const bad: string = makeB().n;\n'
	})
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  ['/proj/a.ts']
		current_dir: '/proj'
		fsys:        mfs
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			strict:         .ts_true
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			pretty:         .ts_false
			fast:           .ts_true
		}
	})
	idx_a := find_file_idx(prog, '/proj/a.ts')
	idx_b := find_file_idx(prog, '/proj/b.ts')
	idx_c := find_file_idx(prog, '/proj/c.ts')
	assert idx_a >= 0 && idx_b >= 0 && idx_c >= 0

	plan := prog.scc_release_plan
	assert !isnil(plan)
	assert plan.scc_count == 2
	scc_a := plan.scc_of_file[idx_a]
	scc_b := plan.scc_of_file[idx_b]
	scc_c := plan.scc_of_file[idx_c]
	assert scc_b == scc_c
	assert scc_a != scc_b
	assert plan.scc_in_deg[scc_a] == 0
	assert plan.scc_in_deg[scc_b] == 1
	assert (plan.scc_edge_offs[scc_a + 1] - plan.scc_edge_offs[scc_a]) == 1

	diags := prog.check_and_emit(false)
	mut saw_2322 := false
	for d in diags {
		if d.code == 2322 && d.file_name == '/proj/a.ts' {
			saw_2322 = true
		}
	}
	assert saw_2322
	assert prog.files[idx_a].tree_freed
	assert prog.files[idx_b].tree_freed
	assert prog.files[idx_c].tree_freed
	prog.free()
}

fn test_tarjan_scc_dts_bridge_and_global_pin() {
	mfs := make_mem_fs_tarjan({
		'/proj/t.ts':      'export interface TPayload { count: number; }\nexport function getT(): TPayload { return { count: 42 }; }\n'
		'/proj/d.d.ts':    'import { TPayload } from "./t";\nexport interface DWrap { p: TPayload; }\nexport declare function getWrap(): DWrap;\n'
		'/proj/a.ts':      'import { getWrap } from "./d";\nexport const bad: string = getWrap().p.count;\n'
		'/proj/helper.ts': 'export interface GlobalHelper { flag: boolean; }\n'
		'/proj/g.ts':      'import { GlobalHelper } from "./helper";\ndeclare global { interface CustomWin { h: GlobalHelper; } }\nexport const gOk = 1;\n'
	})
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  ['/proj/a.ts', '/proj/g.ts']
		current_dir: '/proj'
		fsys:        mfs
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			strict:         .ts_true
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			pretty:         .ts_false
			fast:           .ts_true
		}
	})
	idx_t := find_file_idx(prog, '/proj/t.ts')
	idx_d := find_file_idx(prog, '/proj/d.d.ts')
	idx_a := find_file_idx(prog, '/proj/a.ts')
	idx_h := find_file_idx(prog, '/proj/helper.ts')
	idx_g := find_file_idx(prog, '/proj/g.ts')
	assert idx_t >= 0 && idx_d >= 0 && idx_a >= 0 && idx_h >= 0 && idx_g >= 0

	plan := prog.scc_release_plan
	assert !isnil(plan)
	// Clean external .d.ts bridge is not releasable and not pinned, yet pins T until A settles.
	assert !plan.releasable_file[idx_d]
	assert !plan.scc_pinned[plan.scc_of_file[idx_d]]
	assert plan.scc_in_deg[plan.scc_of_file[idx_d]] == 1
	assert plan.scc_in_deg[plan.scc_of_file[idx_t]] == 1
	// Global augmentation emitter pins its SCC and transitively imported helper.ts.
	assert plan.scc_pinned[plan.scc_of_file[idx_g]]
	assert !plan.releasable_file[idx_g]

	diags := prog.check_and_emit(false)
	mut saw_2322 := false
	for d in diags {
		if d.code == 2322 && d.file_name == '/proj/a.ts' {
			saw_2322 = true
			formatted := format_diag_with_prog(d, prog)
			assert formatted.contains('TS2322')
		}
	}
	assert saw_2322
	assert prog.files[idx_a].tree_freed
	assert prog.files[idx_t].tree_freed
	assert !prog.files[idx_d].tree_freed
	assert !prog.files[idx_g].tree_freed
	assert !prog.files[idx_h].tree_freed
	prog.free()
}

fn test_tarjan_scc_duplicate_imports_deduplicated() {
	mfs := make_mem_fs_tarjan({
		'/proj/b.ts': 'export interface BType { n: number; }\nexport const bVal = 1;\nexport const bOther = 2;\n'
		'/proj/a.ts': 'import { bVal } from "./b";\nimport type { BType } from "./b";\nexport { bOther } from "./b";\nexport const out: BType = { n: bVal };\n'
	})
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  ['/proj/a.ts']
		current_dir: '/proj'
		fsys:        mfs
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			strict:         .ts_true
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			pretty:         .ts_false
			fast:           .ts_true
		}
	})
	idx_a := find_file_idx(prog, '/proj/a.ts')
	idx_b := find_file_idx(prog, '/proj/b.ts')
	assert idx_a >= 0 && idx_b >= 0
	assert prog.leaf_release_allowed[idx_a]
	assert !prog.leaf_release_allowed[idx_b]

	plan := prog.scc_release_plan
	assert !isnil(plan)
	scc_a := plan.scc_of_file[idx_a]
	scc_b := plan.scc_of_file[idx_b]
	assert plan.scc_in_deg[scc_b] == 1
	assert (plan.scc_edge_offs[scc_a + 1] - plan.scc_edge_offs[scc_a]) == 1

	diags := prog.check_and_emit(false)
	assert diags.len == 0
	assert prog.files[idx_a].tree_freed
	assert prog.files[idx_b].tree_freed
	prog.free()
}

fn test_tarjan_scc_deep_chain_iterative_no_overflow() {
	n := 2500
	mut edge_offs := []int{len: n + 1}
	mut edge_dsts := []int{cap: n}
	mut releasable := []bool{len: n, init: true}
	mut globals := []bool{len: n}
	for i in 0 .. n {
		edge_offs[i] = edge_dsts.len
		if i + 1 < n {
			edge_dsts << (i + 1)
		}
	}
	edge_offs[n] = edge_dsts.len

	mut plan := checker.build_scc_release_plan(n, edge_offs, edge_dsts, releasable, globals)
	assert !isnil(plan)
	assert plan.scc_count == n
	assert plan.eligible_file_count == n
	assert plan.pinned_scc_count == 0
	assert plan.scc_in_deg[plan.scc_of_file[0]] == 0
	for i in 1 .. n {
		assert plan.scc_in_deg[plan.scc_of_file[i]] == 1
	}
	plan.free()
	$if !gcboehm ? {
		unsafe {
			free(plan)
		}
	}
}

fn test_tarjan_scc_multithreaded_fast_matches_single_threaded() {
	files := {
		'/proj/d.ts':  'export interface D { v: number; }\nexport function makeD(): D { return { v: 1 }; }\n'
		'/proj/c.ts':  'import { D, makeD } from "./d";\nexport type { D };\nexport function makeC(): D { return makeD(); }\n'
		'/proj/b.ts':  'import { D, makeC } from "./c";\nexport type { D };\nexport function makeB(): D { return makeC(); }\n'
		'/proj/a.ts':  'import { makeB } from "./b";\nexport const badA: string = makeB().v;\n'
		'/proj/m1.ts': 'import { makeC } from "./c";\nexport const okM1: number = makeC().v;\n'
		'/proj/m2.ts': 'import { makeC } from "./c";\nexport const badM2: string = makeC().v;\n'
		'/proj/m3.ts': 'import { makeD } from "./d";\nexport const okM3: number = makeD().v;\n'
	}
	mfs := make_mem_fs_tarjan(files)
	roots := ['/proj/a.ts', '/proj/m1.ts', '/proj/m2.ts', '/proj/m3.ts']

	mut prog_single := program.create_program(program.ProgramOptions{
		root_names:  roots
		current_dir: '/proj'
		fsys:        mfs
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			strict:         .ts_true
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			pretty:         .ts_false
			single_threaded: .ts_true
		}
	})
	single_diags := prog_single.check_and_emit(false)
	single_summary := collect_code_summary(single_diags)
	prog_single.free()

	mut prog_fast := program.create_program(program.ProgramOptions{
		root_names:  roots
		current_dir: '/proj'
		fsys:        mfs
		options:     tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			strict:         .ts_true
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			pretty:         .ts_false
			fast:           .ts_true
			checkers:       4
		}
	})
	fast_diags := prog_fast.check_and_emit(false)
	fast_summary := collect_code_summary(fast_diags)
	assert fast_summary == single_summary
	assert fast_summary.len >= 2

	for d in fast_diags {
		formatted := format_diag_with_prog(d, prog_fast)
		assert formatted.contains('TS2322')
		assert formatted.contains(d.file_name)
	}
	for path in ['/proj/a.ts', '/proj/b.ts', '/proj/c.ts', '/proj/d.ts', '/proj/m1.ts',
		'/proj/m2.ts', '/proj/m3.ts'] {
		idx := find_file_idx(prog_fast, path)
		assert idx >= 0
		assert prog_fast.files[idx].tree_freed
		assert prog_fast.bound_files[idx].flows.nodes.len == 0
	}
	prog_fast.free()
}

fn test_tarjan_scc_single_threaded_keeps_plan_owned_and_frees_cleanly() {
	mfs := make_mem_fs_tarjan({
		'/proj/b.ts': 'export const b = 1;\n'
		'/proj/a.ts': 'import { b } from "./b";\nexport const a: number = b;\n'
	})
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  ['/proj/a.ts']
		current_dir: '/proj'
		fsys:        mfs
		options:     tsmod.CompilerOptions{
			target:          .es2022
			module:          .commonjs
			strict:          .ts_true
			no_lib:          .ts_true
			no_emit:         .ts_true
			skip_lib_check:  .ts_true
			pretty:          .ts_false
			single_threaded: .ts_true
		}
	})
	assert !isnil(prog.scc_release_plan)
	diags := prog.check_and_emit(false)
	assert diags.len == 0
	// Non-fast mode does not consume the plan; Program retains ownership until free().
	assert !isnil(prog.scc_release_plan)
	idx_a := find_file_idx(prog, '/proj/a.ts')
	idx_b := find_file_idx(prog, '/proj/b.ts')
	assert idx_a >= 0 && idx_b >= 0
	assert prog.files[idx_a].tree_freed
	assert !prog.files[idx_b].tree_freed
	prog.free()
}
