module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync.stdatomic
import time

struct W42TestFile {
	name string
	src  string
}

fn w42_build_env(files []W42TestFile, opts tsmod.CompilerOptions) (&checker.ProgramEnv, []&ast.SourceFileData, []&binder.BoundFile) {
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
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return env, sfs, bfs
}

fn w42_free_env(mut env checker.ProgramEnv, sfs []&ast.SourceFileData, bfs []&binder.BoundFile) {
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
}

fn w42_check_files(files []W42TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	mut env, sfs, bfs := w42_build_env(files, opts)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	w42_free_env(mut env, sfs, bfs)
	return res
}

fn test_wave42_file_queue_heaviest_first_and_lib_weight() {
	mut opts := tsmod.CompilerOptions{}
	opts.skip_lib_check = .ts_true

	// Generate a heavy .d.ts (~300 declarations -> ~2400 AST nodes) so nodes_of/3 (~800) > mid.ts (~250 nodes).
	mut dts_lines := []string{cap: 320}
	dts_lines << 'export interface Big { a: number; }'
	for i in 0 .. 260 {
		dts_lines << 'export interface HeavyPart${i} { v${i}: string; n${i}: number; }'
	}
	dts_src := dts_lines.join('\n')

	mut mid_lines := []string{cap: 60}
	for i in 0 .. 50 {
		mid_lines << 'export const m${i}: number = ${i};'
	}
	mid_src := mid_lines.join('\n')

	// Put tiny.ts BEFORE mid.ts and app.ts so broken append-order heap would pop tiny.ts first.
	files := [
		W42TestFile{
			name: 'tiny.ts'
			src:  'export const t = 1;'
		},
		W42TestFile{
			name: 'mid.ts'
			src:  mid_src
		},
		W42TestFile{
			name: 'heavy_lib.d.ts'
			src:  dts_src
		},
		W42TestFile{
			name: 'app.ts'
			src:  'import { Big } from "./heavy_lib"; export const x: Big = { a: 1 };'
		},
	]

	mut env, sfs, bfs := w42_build_env(files, opts)
	mut q := checker.new_file_queue(env, 4)
	mut batch := [4]int{}
	// First batch must pick app.ts (idx 3) alone because its weight includes heavy_lib nodes/3 (>= 200).
	c1 := q.next_batch(mut batch)
	assert c1 == 1
	assert batch[0] == 3

	// Next must pick mid.ts (idx 1) alone because its AST weight >= 200 (not batched with tiny.ts).
	c2 := q.next_batch(mut batch)
	assert c2 == 1
	assert batch[0] == 1

	// Remaining is tiny.ts (idx 0).
	c3 := q.next_batch(mut batch)
	assert c3 == 1
	assert batch[0] == 0

	assert q.next() == none
	q.free()
	w42_free_env(mut env, sfs, bfs)
}

fn test_wave42_file_queue_heavy_tail_override() {
	mut opts := tsmod.CompilerOptions{}
	opts.skip_lib_check = .ts_true

	mut tail_lines := []string{cap: 120}
	tail_lines << 'import { depVal } from "./dep";'
	for i in 0 .. 110 {
		tail_lines << 'export const tailField${i} = depVal + ${i};'
	}

	files := [
		W42TestFile{
			name: 'dep.ts'
			src:  'export const depVal = 1;'
		},
		W42TestFile{
			name: 'other.ts'
			src:  'export const o = 2;'
		},
		W42TestFile{
			name: 'tail.ts'
			src:  tail_lines.join('\n')
		},
	]

	mut env, sfs, bfs := w42_build_env(files, opts)
	mut q := checker.new_file_queue(env, 4)
	// tail.ts imports dep.ts (not yet ready), yet weights[tail] * 4 * 3 >= left_weight triggers heavy-tail override!
	first := q.next() or { -1 }
	assert first == 2
	second := q.next() or { -1 }
	assert second >= 0 && second != 2
	third := q.next() or { -1 }
	assert third >= 0 && third != first && third != second
	assert q.next() == none
	q.free()
	w42_free_env(mut env, sfs, bfs)
}

fn test_wave42_facts_in_work_circle_and_leave() {
	mut facts := checker.new_facts_in_work()
	cancel := unsafe { &mem.CancelToken(nil) }
	t1 := u64(1) << 40
	t2 := u64(2) << 40
	t3 := u64(3) << 40

	// Self re-entry does not deadlock and returns false.
	assert facts.begin(101, t1, 5, cancel) == true
	assert facts.begin(101, t1, 5, cancel) == false
	facts.end(101, false)

	// Private bit blocks waiting by other threads.
	assert facts.begin(102, t1, 5, cancel) == true
	facts.end(102, true)
	assert facts.begin(102, t2, 5, cancel) == false

	// 3-thread mutual wait cycle must break promptly via is_circle without hanging 5s.
	mut stage := u64(0)
	start_ms := time.ticks()

	th1 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(201, t, 50, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 3 {
			time.sleep(1 * time.millisecond)
		}
		_ = f.begin(202, t, 50, c)
		f.end(201, false)
	}(mut facts, cancel, t1, mut &stage)

	th2 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(202, t, 50, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 3 {
			time.sleep(1 * time.millisecond)
		}
		_ = f.begin(203, t, 50, c)
		f.end(202, false)
	}(mut facts, cancel, t2, mut &stage)

	th3 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(203, t, 50, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 3 {
			time.sleep(1 * time.millisecond)
		}
		_ = f.begin(201, t, 50, c)
		f.end(203, false)
	}(mut facts, cancel, t3, mut &stage)

	th1.wait()
	th2.wait()
	th3.wait()
	elapsed_ms := time.ticks() - start_ms
	assert elapsed_ms < 2500

	// leave() wakes a thread waiting on an unfinished fact immediately.
	assert facts.begin(301, t1, 5, cancel) == true
	mut got_301 := u64(0)
	waiter := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut res &u64) {
		if f.begin(301, t, 200, c) {
			stdatomic.store_u64(res, 1)
			f.end(301, false)
		}
	}(mut facts, cancel, t2, mut &got_301)
	time.sleep(5 * time.millisecond)
	facts.leave(t1)
	waiter.wait()
	assert stdatomic.load_u64(&got_301) == 1

	facts.free()
}

fn test_wave42_mode_parity_unannotated_union_and_conditionals() {
	mut opts := tsmod.CompilerOptions{}
	opts.strict = .ts_true
	opts.no_emit = .ts_true

	shared_src := '
export type Box<T> = { readonly tag: "box"; value: T };
export type Wrap<T> = T extends [Box<infer U>] ? U : never;
export type Dist<T> = T extends string | number ? { kind: T } : never;
export function makeBox<T>(v: T): Box<T> {
	return { tag: "box", value: v };
}
export function combine3<A, B, C>(a: A, b: B, c: C): A | B | C {
	return a;
}
export function combine4<A, B, C, D>(a: A, b: B, c: C, d: D): A | B | C | D {
	return a;
}
'
	mut files := [
		W42TestFile{
			name: 'shared.ts'
			src:  shared_src
		},
	]
	for idx in 0 .. 4 {
		files << W42TestFile{
			name: 'consumer_${idx}.ts'
			src:  '
import { Box, Wrap, Dist, makeBox, combine3, combine4 } from "./shared";
export const b${idx} = makeBox(${idx});
export type W${idx} = Wrap<[Box<"a" | "b">]>;
export type D${idx} = Dist<"x" | ${idx} | boolean>;
export const u3_${idx} = combine3(1 as const, "k", true);
export const u4_${idx} = combine4(1 as const, "k", true, null);
export const checkW${idx}: W${idx} = "a";
export const checkD${idx}: D${idx} = { kind: "x" };
export const bad${idx}: W${idx} = 42;
'
		}
	}

	res_1t := w42_check_files(files, opts, .single_threaded, 1)
	res_def := w42_check_files(files, opts, .parallel, 4)
	res_fast := w42_check_files(files, opts, .fast, 4)

	assert res_1t.diagnostics.len == 4
	assert res_def.diagnostics.len == res_1t.diagnostics.len
	assert res_fast.diagnostics.len == res_1t.diagnostics.len
	for i in 0 .. res_1t.diagnostics.len {
		assert res_1t.diagnostics[i].code == 2322
		assert res_def.diagnostics[i].code == 2322
		assert res_fast.diagnostics[i].code == 2322
		assert res_def.diagnostics[i].file_id == res_1t.diagnostics[i].file_id
		assert res_fast.diagnostics[i].file_id == res_1t.diagnostics[i].file_id
	}
}
