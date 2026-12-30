module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

struct HwmFile {
	name string
	src  string
}

fn hwm_build_env(files []HwmFile, opts tsmod.CompilerOptions) (&checker.ProgramEnv, []&ast.SourceFileData, []&binder.BoundFile, &mem.AtomTable, []int, []int) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_idx := map[string]int{}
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_idx[f.name] = idx
	}
	mut resolved_imports := map[u64]mem.FileId{}
	mut edge_offs := []int{len: files.len + 1}
	mut edge_dsts := []int{}
	for i, sf in sfs {
		edge_offs[i] = edge_dsts.len
		mut seen := map[int]bool{}
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tidx := -1
				if v := name_to_idx[base + '.ts'] {
					tidx = v
				} else if v := name_to_idx[base + '.d.ts'] {
					tidx = v
				}
				if tidx >= 0 && tidx != i {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = sfs[tidx].file_id
					if tidx !in seen {
						seen[tidx] = true
						edge_dsts << tidx
					}
				}
			}
		}
		unsafe {
			seen.free()
		}
	}
	edge_offs[files.len] = edge_dsts.len
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return env, sfs, bfs, atoms, edge_offs, edge_dsts
}

fn hwm_free_env(mut env checker.ProgramEnv, sfs []&ast.SourceFileData, bfs []&binder.BoundFile, mut atoms mem.AtomTable) {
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

fn hwm_free_plan(mut plan checker.SccReleasePlan) {
	plan.free()
	$if !gcboehm ? {
		unsafe {
			free(plan)
		}
	}
}

fn hwm_free_queue(mut q checker.FileQueue) {
	q.free()
	$if !gcboehm ? {
		unsafe {
			free(q)
		}
	}
}

fn hwm_make_vfs(files map[string]string) fs.VFS {
	disk := fs.new_os_fs_with_case(true)
	mut ofs := fs.new_overlay_fs(disk, '/proj')
	for path, content in files {
		ofs.set_overlay(path, content, 1)
	}
	return fs.VFS(ofs)
}

fn hwm_diag_summary(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.code}'
	}
	out.sort()
	return out
}

fn test_atomic_sub_acq_rel_u64_full_width_delta() {
	high_bit := u64(1) << 32
	mut packed := (u64(3) << 32) | u64(7)
	assert mem.atomic_sub_acq_rel_u64(&packed, high_bit) == ((u64(2) << 32) | u64(7))
	assert mem.atomic_sub_acq_rel_u64(&packed, (u64(2) << 32) | u64(7)) == 0
	assert mem.atomic_load_acq_u64(&packed) == 0

	mut msb := u64(1) << 63
	assert mem.atomic_sub_acq_rel_u64(&msb, u64(1) << 63) == 0

	mut wrap := u64(5)
	assert mem.atomic_sub_acq_rel_u64(&wrap, u64(10)) == u64(0xfffffffffffffffb)
}

fn test_tarjan_hwm_top_down_linear_chain() {
	files := [
		HwmFile{
			name: 'c.ts'
			src:  'export const c = 1;\nexport const c2 = 2;\nexport const c3 = 3;\n'
		},
		HwmFile{
			name: 'b.ts'
			src:  'import { c } from "./c";\nexport const b = c + 1;\n'
		},
		HwmFile{
			name: 'a.ts'
			src:  'import { b } from "./b";\nexport const a = b + 1;\n'
		},
	]
	mut env, sfs, bfs, mut atoms, edge_offs, edge_dsts := hwm_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut plan := checker.build_scc_release_plan(3, edge_offs, edge_dsts, [true, true, true], [
		false,
		false,
		false,
	])
	mut q := checker.new_file_queue_with_top_down_for_test(env, 4, plan)

	first := q.next() or { -1 }
	assert first == 2 // a.ts (root importer) runs first to release immediately
	q.done(first)
	second := q.next() or { -1 }
	assert second == 1 // b.ts unlocks once a.ts completes
	q.done(second)
	third := q.next() or { -1 }
	assert third == 0 // c.ts unlocks last
	q.done(third)
	assert q.next() == none

	hwm_free_queue(mut q)
	hwm_free_plan(mut plan)
	hwm_free_env(mut env, sfs, bfs, mut atoms)
}

fn test_tarjan_hwm_top_down_skips_dts_bridge_and_condenses_cycle() {
	files := [
		HwmFile{
			name: 'd.ts'
			src:  'export const d = 1;\n'
		},
		HwmFile{
			name: 'c.ts'
			src:  'import { b } from "./b";\nexport const c = b;\n'
		},
		HwmFile{
			name: 'b.ts'
			src:  'import { c } from "./c";\nimport { d } from "./d";\nexport const b = c + d;\n'
		},
		HwmFile{
			name: 'bridge.d.ts'
			src:  'import { b } from "./b";\nexport declare const br: typeof b;\n'
		},
		HwmFile{
			name: 'a.ts'
			src:  'import { br } from "./bridge";\nexport const a = br;\n'
		},
	]
	mut env, sfs, bfs, mut atoms, edge_offs, edge_dsts := hwm_build_env(files, tsmod.CompilerOptions{
		no_lib:         .ts_true
		skip_lib_check: .ts_true
	})
	mut plan := checker.build_scc_release_plan(5, edge_offs, edge_dsts, [true, true, true, false,
		true], [false, false, false, false, false])
	mut q := checker.new_file_queue_with_top_down_for_test(env, 4, plan)

	first := q.next() or { -1 }
	assert first == 4 // a.ts runs first
	q.done(first)

	// bridge.d.ts is skipped; completing a.ts cascades straight into cycle {b.ts, c.ts}.
	second := q.next() or { -1 }
	third := q.next() or { -1 }
	assert (second == 1 && third == 2) || (second == 2 && third == 1)
	q.done(second)
	q.done(third)

	// d.ts unlocks only after both members of cycle {b.ts, c.ts} finish.
	fourth := q.next() or { -1 }
	assert fourth == 0
	q.done(fourth)
	assert q.next() == none

	hwm_free_queue(mut q)
	hwm_free_plan(mut plan)
	hwm_free_env(mut env, sfs, bfs, mut atoms)
}

fn test_tarjan_hwm_top_down_defers_transitively_pinned_sccs() {
	mut big := 'export const s0 = 0;\n'
	for i in 1 .. 40 {
		big += 'export const s${i} = ${i};\n'
	}
	files := [
		HwmFile{
			name: 'shared.ts'
			src:  big
		},
		HwmFile{
			name: 'g.ts'
			src:  'import { s0 } from "./shared";\nexport const g = s0;\n'
		},
		HwmFile{
			name: 'app.ts'
			src:  'export const app = 1;\n'
		},
	]
	mut env, sfs, bfs, mut atoms, edge_offs, edge_dsts := hwm_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut plan := checker.build_scc_release_plan(3, edge_offs, edge_dsts, [false, false, true], [
		false,
		true,
		false,
	])
	mut q := checker.new_file_queue_with_top_down_for_test(env, 4, plan)

	first := q.next() or { -1 }
	assert first == 2 // unpinned app.ts runs ahead of heavier pinned g.ts and shared.ts
	q.done(first)
	second := q.next() or { -1 }
	assert second == 1
	q.done(second)
	third := q.next() or { -1 }
	assert third == 0
	q.done(third)
	assert q.next() == none

	hwm_free_queue(mut q)
	hwm_free_plan(mut plan)
	hwm_free_env(mut env, sfs, bfs, mut atoms)
}

fn test_tarjan_hwm_heavy_generic_uses_bottom_up_postorder_and_rel_heap() {
	// All files import "zod" (100% heavy-generic >= 25%), so scheduler keeps strict
	// bottom-up dependency order and prioritizes newly ready unpinned roots via rel_ready_heap.
	files := [
		HwmFile{
			name: 'dep.ts'
			src:  'import { z } from "zod";\nexport const dep = z;\n'
		},
		HwmFile{
			name: 'mid.ts'
			src:  'import { z } from "zod";\nimport { dep } from "./dep";\nexport const mid = [z, dep];\n'
		},
		HwmFile{
			name: 'app.ts'
			src:  'import { z } from "zod";\nimport { mid } from "./mid";\nexport const app = [z, mid];\n'
		},
		HwmFile{
			name: 'other.ts'
			src:  'import { z } from "zod";\nexport const other = z;\n'
		},
	]
	mut env, sfs, bfs, mut atoms, edge_offs, edge_dsts := hwm_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut plan := checker.build_scc_release_plan(4, edge_offs, edge_dsts, [true, true, true, true], [
		false,
		false,
		false,
		false,
	])
	mut q := checker.new_file_queue_with_plan(env, 4, plan)

	// First popped must be a dependency-ready file (dep.ts or other.ts), never app.ts or mid.ts.
	first := q.next() or { -1 }
	assert first == 0 || first == 3
	if first == 0 {
		q.done(0)
		// mid.ts becomes ready ahead of unrelated other.ts under post-order DFS rank.
		second := q.next() or { -1 }
		assert second == 1
		q.done(1)
		// app.ts is now an unpinned in_deg==0 root so it pops immediately via rel_ready_heap.
		third := q.next() or { -1 }
		assert third == 2
		q.done(2)
		fourth := q.next() or { -1 }
		assert fourth == 3
		q.done(3)
	} else {
		q.done(3)
		second := q.next() or { -1 }
		assert second == 0
		q.done(0)
		third := q.next() or { -1 }
		assert third == 1
		q.done(1)
		fourth := q.next() or { -1 }
		assert fourth == 2
		q.done(2)
	}
	assert q.next() == none

	hwm_free_queue(mut q)
	hwm_free_plan(mut plan)
	hwm_free_env(mut env, sfs, bfs, mut atoms)
}

fn test_tarjan_hwm_end_to_end_fast_parity_and_release() {
	mfs := hwm_make_vfs({
		'/proj/d.ts':    'export interface D { v: number; }\nexport function makeD(): D { return { v: 1 }; }\n'
		'/proj/c.ts':    'import { D, makeD } from "./d";\nimport { ping } from "./b";\nexport type { D };\nexport function pong(x: number): D { return x > 0 ? ping(x - 1) : makeD(); }\n'
		'/proj/b.ts':    'import { D, pong } from "./c";\nexport type { D };\nexport function ping(x: number): D { return pong(x); }\n'
		'/proj/br.d.ts': 'import { D } from "./b";\nexport declare function wrapped(): D;\n'
		'/proj/a.ts':    'import { wrapped } from "./br";\nexport const bad: string = wrapped().v;\n'
	})
	roots := ['/proj/a.ts']

	mut p_st := program.create_program(program.ProgramOptions{
		root_names:  roots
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
	st_summary := hwm_diag_summary(p_st.check_and_emit(false))
	p_st.free()

	mut p_fast := program.create_program(program.ProgramOptions{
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
	fast_summary := hwm_diag_summary(p_fast.check_and_emit(false))
	assert fast_summary == st_summary
	assert fast_summary.len >= 1
	for i, sf in p_fast.files {
		if !sf.is_declaration_file {
			assert sf.tree_freed
			assert p_fast.bound_files[i].flows.nodes.len == 0
		}
	}
	p_fast.free()
}
