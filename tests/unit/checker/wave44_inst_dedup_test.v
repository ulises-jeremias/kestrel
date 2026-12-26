module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync.stdatomic
import time

struct W44TestFile {
	name string
	src  string
}

fn w44_check_files(files []W44TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		mode:          mode
		checker_count: workers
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

fn test_wave44_sharded_facts_in_work_cross_shard_cycle_and_leave() {
	mut facts := checker.new_facts_in_work()
	cancel := unsafe { &mem.CancelToken(nil) }
	t1 := u64(1) << 40
	t2 := u64(2) << 40
	t3 := u64(3) << 40
	t4 := u64(4) << 40

	// Self re-entry & private bit
	assert facts.begin(11, t1, cancel) == true
	assert facts.begin(11, t1, cancel) == false
	facts.end(11, false)

	assert facts.begin(12, t1, cancel) == true
	facts.end(12, true)
	assert facts.begin(12, t2, cancel) == false

	// 4-thread cycle spanning distinct fact shards breaks promptly via lock-free worker_wait.
	mut stage := u64(0)
	start_ms := time.ticks()

	th1 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(1001, t, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 4 {
			time.sleep(100 * time.microsecond)
		}
		_ = f.begin(1002, t, c)
		f.end(1001, false)
	}(mut facts, cancel, t1, mut &stage)

	th2 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(1002, t, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 4 {
			time.sleep(100 * time.microsecond)
		}
		_ = f.begin(1003, t, c)
		f.end(1002, false)
	}(mut facts, cancel, t2, mut &stage)

	th3 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(1003, t, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 4 {
			time.sleep(100 * time.microsecond)
		}
		_ = f.begin(1004, t, c)
		f.end(1003, false)
	}(mut facts, cancel, t3, mut &stage)

	th4 := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut stg &u64) {
		assert f.begin(1004, t, c) == true
		stdatomic.add_u64(stg, 1)
		for stdatomic.load_u64(stg) < 4 {
			time.sleep(100 * time.microsecond)
		}
		_ = f.begin(1001, t, c)
		f.end(1004, false)
	}(mut facts, cancel, t4, mut &stage)

	th1.wait()
	th2.wait()
	th3.wait()
	th4.wait()
	elapsed_ms := time.ticks() - start_ms
	assert elapsed_ms < 500

	// leave() wakes waiting thread immediately via shard broadcast.
	assert facts.begin(2001, t1, cancel) == true
	mut got_2001 := u64(0)
	waiter := spawn fn (mut f checker.FactsInWork, c &mem.CancelToken, t u64, mut res &u64) {
		if f.begin(2001, t, c) {
			stdatomic.store_u64(res, 1)
			f.end(2001, false)
		}
	}(mut facts, cancel, t2, mut &got_2001)
	time.sleep(2 * time.millisecond)
	facts.leave(t1)
	waiter.wait()
	assert stdatomic.load_u64(&got_2001) == 1

	facts.free()
}

fn test_wave44_selective_export_dedup_and_tr1to3_parity() {
	mut opts := tsmod.CompilerOptions{}
	opts.strict = .ts_true
	opts.no_emit = .ts_true

	// Heavy >=80-node module with unannotated call/object/arrow exports + 1..3-arg interfaces + aliases.
	mut heavy_lines := []string{cap: 60}
	heavy_lines << '
export interface Tag<A, B, C> { a: A; b: B; c: C; }
export type WrapTag<A, B> = Tag<A, B, boolean>;
export type UnwrapA<T> = T extends Tag<infer X, unknown, unknown> ? X : never;
export function buildRouter<T extends Record<string, (arg: any) => any>>(routes: T) {
	return {
		routes,
		call<K extends keyof T>(k: K, arg: Parameters<T[K]>[0]): ReturnType<T[K]> {
			return routes[k](arg);
		},
	};
}
'
	for i in 0 .. 25 {
		heavy_lines << 'const helperPad${i} = (v: number): number => v + ${i};'
	}
	heavy_lines << '
export const appRouter = buildRouter({
	ping: (id: number) => ({ ok: true as const, id }),
	echo: (msg: string) => ({ msg, count: helperPad0(1) }),
});
export function unannotatedExport(flag: boolean) {
	return flag ? appRouter.call("ping", 7) : appRouter.call("echo", "hi");
}
'

	mut files := [
		W44TestFile{
			name: 'heavy_mod.ts'
			src:  heavy_lines.join('\n')
		},
	]
	for idx in 0 .. 6 {
		files << W44TestFile{
			name: 'worker_${idx}.ts'
			src:  '
import { Tag, WrapTag, appRouter, unannotatedExport } from "./heavy_mod";
export const p${idx} = appRouter.call("ping", ${idx});
export const u${idx} = unannotatedExport(${idx % 2 == 0});
export const checkOk${idx}: boolean = p${idx}.ok;
export const tOk${idx}: Tag<number, string, boolean> = { a: ${idx}, b: "ok", c: true };
export const tBad${idx}: WrapTag<number, string> = { a: "wrong", b: "ok", c: true };
'
		}
	}

	r1 := w44_check_files(files, opts, .single_threaded, 1)
	rd := w44_check_files(files, opts, .parallel, 4)
	rf := w44_check_files(files, opts, .fast, 6)

	assert r1.diagnostics.len == 6
	assert rd.diagnostics.len == r1.diagnostics.len
	assert rf.diagnostics.len == r1.diagnostics.len
	for i in 0 .. r1.diagnostics.len {
		assert r1.diagnostics[i].code == 2322
		assert rd.diagnostics[i].code == 2322
		assert rf.diagnostics[i].code == 2322
		assert rd.diagnostics[i].file_id == r1.diagnostics[i].file_id
		assert rf.diagnostics[i].file_id == r1.diagnostics[i].file_id
	}
}
