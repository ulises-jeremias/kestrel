module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import strings

struct P12File {
	name string
	src  string
}

fn p12_build_env(files []P12File, opts tsmod.CompilerOptions) (&checker.ProgramEnv, []&ast.SourceFileData, []&binder.BoundFile, &mem.AtomTable, []int, []int) {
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
				} else if v := name_to_idx[base + '.tsx'] {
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

fn p12_free_env(mut env checker.ProgramEnv, sfs []&ast.SourceFileData, bfs []&binder.BoundFile, mut atoms mem.AtomTable) {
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

fn p12_diag_sigs(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}'
	}
	out.sort()
	return out
}

fn test_p12_by_weight_straggler_first_and_cursor_skip() {
	// 200 files with worker_count=4 -> by_weight.len (200) >= 200 and > threads*2 (8).
	// big1.ts (idx 0) and big2.ts (idx 1) both import dep0.ts (open_imports=1),
	// yet must be scheduled ahead of small open_imports==0 leaves once their weight
	// satisfies w * threads * 3 >= left_weight.
	mut big1 := strings.new_builder(16384)
	big1.write_string('import { d0 } from "./dep0";\n')
	for i in 0 .. 450 {
		big1.write_string('export const b1_${i}: number = d0 + ${i};\n')
	}
	mut big2 := strings.new_builder(16384)
	big2.write_string('import { d0 } from "./dep0";\n')
	for i in 0 .. 380 {
		big2.write_string('export const b2_${i}: number = d0 + ${i};\n')
	}
	mut files := [
		P12File{
			name: 'big1.ts'
			src:  big1.str()
		},
		P12File{
			name: 'big2.ts'
			src:  big2.str()
		},
		P12File{
			name: 'dep0.ts'
			src:  'export const d0: number = 1;\n'
		},
	]
	for i in 0 .. 197 {
		files << P12File{
			name: 'leaf_${i}.ts'
			src:  'export const l_${i}: number = ${i};\n'
		}
	}
	mut env, sfs, bfs, mut atoms, _, _ := p12_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut q := checker.new_file_queue(env, 4)

	// big1.ts and big2.ts both exceed left_weight / (4 * 3), so they pop before any leaf_*.ts.
	first := q.next() or { -1 }
	second := q.next() or { -1 }
	assert first == 0
	assert second == 1
	assert q.remaining_files_estimate() == 198

	// Drain remaining 198 files with no duplicates and no skipped files.
	mut seen := []bool{len: files.len}
	seen[first] = true
	seen[second] = true
	for {
		idx := q.next() or { break }
		assert idx >= 0 && idx < files.len
		assert !seen[idx]
		seen[idx] = true
		q.done(idx)
	}
	for s in seen {
		assert s
	}

	q.free()
	$if !gcboehm ? {
		unsafe {
			free(q)
		}
	}
	p12_free_env(mut env, sfs, bfs, mut atoms)
}

fn test_p12_by_weight_cursor_skips_already_taken_entries() {
	// Ready-first heavy file (idx 0) gets popped via straggler-first, then med.ts (idx 1,
	// open_imports==0, clearly heavier than late_heavy.ts) is taken first before late_heavy.ts;
	// also verify another scenario where an entry in by_weight is taken via ready_pop before
	// straggler-first triggers, ensuring weight_cursor skips already-taken entries cleanly.
	mut big := strings.new_builder(32768)
	for i in 0 .. 800 {
		big.write_string('export const a_${i}: number = ${i};\n')
	}
	mut med := strings.new_builder(24576)
	for i in 0 .. 520 {
		med.write_string('export const m_${i}: number = ${i};\n')
	}
	mut late_heavy := strings.new_builder(16384)
	late_heavy.write_string('import { d0 } from "./dep0";\n')
	for i in 0 .. 320 {
		late_heavy.write_string('export const lh_${i}: number = d0 + ${i};\n')
	}
	mut files := [
		P12File{
			name: 'big.ts'
			src:  big.str()
		},
		P12File{
			name: 'med.ts'
			src:  med.str()
		},
		P12File{
			name: 'late_heavy.ts'
			src:  late_heavy.str()
		},
		P12File{
			name: 'dep0.ts'
			src:  'export const d0: number = 1;\n'
		},
	]
	for i in 0 .. 196 {
		files << P12File{
			name: 's_${i}.ts'
			src:  'export const s_${i}: number = ${i};\n'
		}
	}
	mut env, sfs, bfs, mut atoms, _, _ := p12_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut q := checker.new_file_queue(env, 4)

	first := q.next() or { -1 }
	assert first == 0 // big.ts via straggler-first
	q.done(first)

	// Next heavy item is med.ts (idx 1, already ready, heavier than late_heavy.ts), then late_heavy.ts (idx 2).
	second := q.next() or { -1 }
	assert second == 1
	q.done(second)
	third := q.next() or { -1 }
	assert third == 2
	q.done(third)

	// Ensure every remaining file is yielded exactly once.
	mut count := 3
	mut seen := []bool{len: files.len}
	seen[0] = true
	seen[1] = true
	seen[2] = true
	for {
		idx := q.next() or { break }
		assert !seen[idx]
		seen[idx] = true
		count++
		q.done(idx)
	}
	assert count == files.len
	assert q.remaining_files_estimate() == 0

	q.free()
	$if !gcboehm ? {
		unsafe {
			free(q)
		}
	}
	p12_free_env(mut env, sfs, bfs, mut atoms)

	// Also verify cursor skipping when the heaviest file starts ready and is taken by ready_pop
	// while still below the straggler-first threshold (threads=1, 12 equal-ish files, idx 0 slightly larger).
	mut files2 := []P12File{cap: 12}
	for i in 0 .. 12 {
		extra := if i == 0 {
			'export const e0 = 1; export const e1 = 2;'
		} else if i == 1 {
			'export const f0 = 1;'
		} else {
			''
		}
		files2 << P12File{
			name: 'eq_${i}.ts'
			src:  'export const q_${i}: number = ${i}; ${extra}\n'
		}
	}
	mut env2, sfs2, bfs2, mut atoms2, _, _ := p12_build_env(files2, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut q2 := checker.new_file_queue(env2, 1)
	mut seen2 := []bool{len: files2.len}
	mut cnt2 := 0
	for {
		idx := q2.next() or { break }
		assert !seen2[idx]
		seen2[idx] = true
		cnt2++
		q2.done(idx)
	}
	assert cnt2 == files2.len
	assert q2.remaining_files_estimate() == 0
	q2.free()
	$if !gcboehm ? {
		unsafe {
			free(q2)
		}
	}
	p12_free_env(mut env2, sfs2, bfs2, mut atoms2)
}

fn test_p12_top_down_and_tiny_queue_preserve_order() {
	mut big := strings.new_builder(4096)
	for i in 0 .. 120 {
		big.write_string('export const k_${i}: number = ${i};\n')
	}
	mut files := [
		P12File{
			name: 'shared.ts'
			src:  big.str()
		},
		P12File{
			name: 'entry.ts'
			src:  'import { k_0 } from "./shared";\nexport const e = k_0;\n'
		},
	]
	for i in 0 .. 9 {
		files << P12File{
			name: 'u_${i}.ts'
			src:  'export const u_${i}: number = ${i};\n'
		}
	}
	mut env, sfs, bfs, mut atoms, edge_offs, edge_dsts := p12_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut releasable := []bool{len: files.len, init: true}
	mut emitters := []bool{len: files.len}
	mut plan := checker.build_scc_release_plan(files.len, edge_offs, edge_dsts, releasable, emitters)
	mut q := checker.new_file_queue_with_top_down_for_test(env, 4, plan)
	// Under top_down, shared.ts (idx 0, heaviest, depended on by entry.ts) must NOT bypass entry.ts.
	first := q.next() or { -1 }
	assert first != 0
	q.done(first)
	mut popped := 1
	for {
		idx := q.next() or { break }
		popped++
		q.done(idx)
	}
	assert popped == files.len
	q.free()
	plan.free()
	$if !gcboehm ? {
		unsafe {
			free(q)
			free(plan)
		}
	}
	p12_free_env(mut env, sfs, bfs, mut atoms)
}

fn test_p12_lib_users_boost_capped_at_3_users_within_800() {
	mut big_dts := strings.new_builder(4096)
	for i in 0 .. 120 {
		big_dts.write_string('export declare const L_${i}: number;\n')
	}
	mut files := [
		P12File{
			name: 'heavy_lib.d.ts'
			src:  big_dts.str()
		},
		P12File{
			name: 'user0.ts'
			src:  'import { L_0 } from "./heavy_lib";\nexport const u0 = L_0;\n'
		},
		P12File{
			name: 'user1.ts'
			src:  'import { L_1 } from "./heavy_lib";\nexport const u1 = L_1;\n'
		},
		P12File{
			name: 'plain.ts'
			src:  'export const p = 1;\n'
		},
	]
	for i in 0 .. 8 {
		files << P12File{
			name: 'extra_${i}.ts'
			src:  'export const e_${i} = ${i};\n'
		}
	}
	mut env, sfs, bfs, mut atoms, _, _ := p12_build_env(files, tsmod.CompilerOptions{
		no_lib:         .ts_true
		skip_lib_check: .ts_true
	})
	mut q := checker.new_file_queue(env, 4)
	// user0.ts and user1.ts import heavy_lib.d.ts (cnt == 2 <= 3), so they get boosted
	// ahead of plain.ts and extra_*.ts even though their own ASTs are tiny.
	first := q.next() or { -1 }
	second := q.next() or { -1 }
	assert (first == 1 && second == 2) || (first == 2 && second == 1)
	q.free()
	$if !gcboehm ? {
		unsafe {
			free(q)
		}
	}
	p12_free_env(mut env, sfs, bfs, mut atoms)
}

fn test_p12_straggler_first_fast_vs_single_threaded_parity() {
	mut big := strings.new_builder(8192)
	big.write_string('import { depVal } from "./dep";\n')
	big.write_string('export const badBig: string = depVal;\n')
	for i in 0 .. 180 {
		big.write_string('export function f_${i}(x: number): number { return x + depVal + ${i}; }\n')
	}
	mut files := [
		P12File{
			name: 'straggler.ts'
			src:  big.str()
		},
		P12File{
			name: 'dep.ts'
			src:  'export const depVal: number = 42;\n'
		},
	]
	for i in 0 .. 10 {
		files << P12File{
			name: 'leaf_${i}.ts'
			src:  'import { depVal } from "./dep";\nexport const v_${i}: number = depVal + ${i};\n'
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	st_res := fn [files, opts] () checker.CheckResult {
		mut env, sfs, bfs, mut atoms, _, _ := p12_build_env(files, opts)
		res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
			mode:                  .single_threaded
			checker_count:         1
			has_explicit_checkers: true
		})
		p12_free_env(mut env, sfs, bfs, mut atoms)
		return res
	}()
	fast_res := fn [files, opts] () checker.CheckResult {
		mut env, sfs, bfs, mut atoms, _, _ := p12_build_env(files, opts)
		res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
			mode:                  .fast
			checker_count:         4
			has_explicit_checkers: true
		})
		p12_free_env(mut env, sfs, bfs, mut atoms)
		return res
	}()
	assert p12_diag_sigs(fast_res.diagnostics) == p12_diag_sigs(st_res.diagnostics)
	assert fast_res.diagnostics.len >= 1
}

fn test_p12_small_queue_below_threshold_preserves_dependency_order() {
	// With < 200 active files (e.g. 12 files, like trpc-server's 108-file queue),
	// big_dep_user.ts (open_imports=1) must wait until dep0.ts finishes.
	mut big := strings.new_builder(8192)
	big.write_string('import { d0 } from "./dep0";\n')
	for i in 0 .. 180 {
		big.write_string('export const b_${i}: number = d0 + ${i};\n')
	}
	mut files := [
		P12File{
			name: 'big_dep_user.ts'
			src:  big.str()
		},
		P12File{
			name: 'dep0.ts'
			src:  'export const d0: number = 1;\n'
		},
	]
	for i in 0 .. 10 {
		files << P12File{
			name: 'l_${i}.ts'
			src:  'export const l_${i}: number = ${i};\n'
		}
	}
	mut env, sfs, bfs, mut atoms, _, _ := p12_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut q := checker.new_file_queue(env, 4)
	first := q.next() or { -1 }
	assert first != 0 // must stay bottom-up below straggler_first_min_files (200)
	q.free()
	$if !gcboehm ? {
		unsafe {
			free(q)
		}
	}
	p12_free_env(mut env, sfs, bfs, mut atoms)
}
