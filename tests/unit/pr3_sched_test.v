module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import strings
import sync.stdatomic

struct Pr3File {
	name string
	src  string
}

fn pr3_check_files(files []Pr3File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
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

fn pr3_diag_sigs(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}:${d.message}'
	}
	return out
}

fn test_pr3_cost_aware_unified_work_ranking_and_long_part() {
	mut tracker := checker.new_file_part_tracker(4)
	defer {
		tracker.free()
	}
	// Publish small stmt job on worker 0 (2 items, default cost 256 each = 512)
	mut sslot := tracker.begin_file_stmts(0, 1, [mem.NodeId(1), mem.NodeId(2)]) or {
		assert false, 'expected begin_file_stmts'
		return
	}
	// Publish heavier deferred job on worker 1 (10 items, default cost 512 each = 5120)
	d_items := [
		checker.DeferredCheckItem{
			node: mem.NodeId(10)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(11)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(12)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(13)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(14)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(15)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(16)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(17)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(18)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(19)
			kind: 1
		},
	]
	mut dslot := tracker.begin_deferred_nodes(1, 2, d_items) or {
		assert false, 'expected begin_deferred_nodes'
		return
	}
	// Unified steal picks the higher-cost deferred job over the smaller stmt job
	mut stolen := tracker.try_steal_best() or {
		assert false, 'expected try_steal_best'
		return
	}
	assert stolen.kind == .deferred_items
	assert stolen.deferred_job.file_idx == 2
	// Proactive long_part returns none when queue has larger work, and steals when queue tail is small
	assert tracker.try_steal_long_part(100_000, 5000, 4) == none
	mut long_w := tracker.try_steal_long_part(512, 50, 4) or {
		assert false, 'expected proactive long_part steal'
		return
	}
	assert long_w.kind == .deferred_items

	// Clean up both claimed helpers via condvar finish
	tracker.finish_stolen_deferred_nodes(mut stolen.deferred_job.slot, [], false)
	tracker.finish_stolen_deferred_nodes(mut long_w.deferred_job.slot, [], false)
	_ = stdatomic.add_u64(&dslot.next_idx, 10)
	_ = stdatomic.add_u64(&sslot.next_stmt, 2)
	_, _ = tracker.end_deferred_nodes(1)
	_, _ = tracker.end_file_stmts(0)
}

fn test_pr3_lone_remaining_expensive_item_steal_preserves_single_item_guard() {
	mut tracker := checker.new_file_part_tracker(2)
	defer {
		tracker.free()
	}
	// 1-item slot (cur == 0) must never be stolen
	_ := tracker.begin_file_stmts(0, 1, [mem.NodeId(10)]) or {
		assert false
		return
	}
	assert tracker.try_steal_best() == none
	_, _ = tracker.end_file_stmts(0)

	// 2-item expensive deferred slot: once owner claims item 0 (cur == 1), helper can steal item 1
	items := [
		checker.DeferredCheckItem{
			node: mem.NodeId(20)
			kind: 1
		},
		checker.DeferredCheckItem{
			node: mem.NodeId(21)
			kind: 1
		},
	]
	mut dslot := tracker.begin_deferred_nodes(0, 2, items) or {
		assert false
		return
	}
	// Simulate owner claiming item 0
	claimed := stdatomic.add_u64(&dslot.next_idx, 1) - 1
	assert claimed == 0
	mut w := tracker.try_steal_best() or {
		assert false, 'expected helper to steal remaining expensive item 1'
		return
	}
	assert w.kind == .deferred_items
	di := stdatomic.add_u64(&w.deferred_job.slot.next_idx, 1) - 1
	assert di == 1
	tracker.finish_stolen_deferred_nodes(mut w.deferred_job.slot, [], false)
	_, _ = tracker.end_deferred_nodes(0)
}

struct SharedCounter {
mut:
	val u64
}

fn park_helper_worker(mut tracker checker.FilePartTracker, mut stolen_count SharedCounter) {
	mut seq := u64(0)
	for {
		if mut w := tracker.try_steal_best() {
			if w.kind == .deferred_items {
				for {
					di := int(stdatomic.add_u64(&w.deferred_job.slot.next_idx, 1) - 1)
					if di >= w.deferred_job.items.len {
						break
					}
					stdatomic.add_u64(&stolen_count.val, 1)
				}
				tracker.finish_stolen_deferred_nodes(mut w.deferred_job.slot, [
					diag.Diagnostic{
						file_name: 'wake.ts'
						start:     1
						length:    1
						code:      2322
						message:   'ok'
					},
				], false)
			}
			continue
		}
		cont, next_seq := tracker.park_or_exit(seq, unsafe { nil })
		seq = next_seq
		if !cont {
			break
		}
	}
}

fn test_pr3_wake_on_publication_parked_helper_and_condvar_drain() {
	mut tracker := checker.new_file_part_tracker(2)
	defer {
		tracker.free()
	}
	mut stolen_count := &SharedCounter{}
	th := spawn park_helper_worker(mut tracker, mut stolen_count)

	// Producer publishes deferred work; parked helper wakes immediately on publication
	mut items := []checker.DeferredCheckItem{cap: 16}
	for i in 0 .. 16 {
		items << checker.DeferredCheckItem{
			node: mem.NodeId(100 + i)
			kind: 0
		}
	}
	mut dslot := tracker.begin_deferred_nodes(0, 7, items) or {
		assert false
		return
	}
	mut owner_count := 0
	for {
		di := int(stdatomic.add_u64(&dslot.next_idx, 1) - 1)
		if di >= items.len {
			break
		}
		owner_count++
	}
	extra, recheck := tracker.end_deferred_nodes(0)
	assert !recheck
	// Producer finishes and enters park_or_exit, bringing awake_workers to 0 -> wakes all to exit
	mut seq := u64(0)
	for {
		cont, next_seq := tracker.park_or_exit(seq, unsafe { nil })
		seq = next_seq
		if !cont {
			break
		}
	}
	th.wait()
	assert owner_count + int(stdatomic.load_u64(&stolen_count.val)) == 16
	assert extra.len == 0 || extra[0].code == 2322
}

fn test_pr3_sub_body_splitting_preserves_flow_narrowing_and_scaling_determinism() {
	mut sb := strings.new_builder(16384)
	sb.write_string('declare function describe(name: string, fn: () => void): void;\n')
	sb.write_string('declare function it(name: string, fn: () => void): void;\n')
	sb.write_string('declare function expect<T>(v: T): { toBe(x: T): void };\n')
	// Unannotated setup constants that trailing suites depend on
	sb.write_string('const baseConfig = { prefix: "item", factor: 2 };\n')
	sb.write_string('const makeValue = (n: number) => `\${baseConfig.prefix}-\${n * baseConfig.factor}`;\n')
	// Function with mutable let + flow narrowing (must stay sequential on owner)
	sb.write_string('export function flowNarrowed(flag: boolean): number {\n')
	sb.write_string('  let x: number | undefined = flag ? 10 : undefined;\n')
	sb.write_string('  if (x === undefined) {\n')
	sb.write_string('    x = 20;\n')
	sb.write_string('  }\n')
	for i in 0 .. 8 {
		sb.write_string('  const pad${i}: number = x + ${i}; expect(pad${i}).toBe(x + ${i});\n')
	}
	sb.write_string('  return x;\n')
	sb.write_string('}\n')
	// Independent trailing test suites (safe to split after setup freezes)
	for s in 0 .. 6 {
		sb.write_string('describe("suite-${s}", () => {\n')
		for j in 0 .. 6 {
			sb.write_string('  it("case-${s}-${j}", () => {\n')
			sb.write_string('    const label: string = makeValue(${j});\n')
			sb.write_string('    const pad = "padding-to-exceed-sub-body-threshold-${s}-${j}-abcdefghijklmnopqrstuvwxyz";\n')
			sb.write_string('    expect(label + pad).toBe(label + pad);\n')
			sb.write_string('  });\n')
		}
		if s == 5 {
			sb.write_string('  it("bad-case", () => {\n')
			sb.write_string('    const wrong: number = makeValue(1);\n')
			sb.write_string('    expect(wrong).toBe(0);\n')
			sb.write_string('  });\n')
		}
		sb.write_string('});\n')
	}
	src := sb.str()
	unsafe {
		sb.free()
	}
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		no_lib:                .ts_true
		no_emit:               .ts_true
		skip_lib_check:        .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
	}
	files := [
		Pr3File{
			name: 'suite.test.ts'
			src:  src
		},
	]
	ref := pr3_check_files(files, opts, .single_threaded, 1)
	ref_sigs := pr3_diag_sigs(ref.diagnostics)
	assert ref_sigs.len == 1
	assert ref.diagnostics[0].code == 2322
	for w in [1, 4, 10] {
		for _ in 0 .. 4 {
			res := pr3_check_files(files, opts, .fast, w)
			assert pr3_diag_sigs(res.diagnostics) == ref_sigs
		}
	}
}
