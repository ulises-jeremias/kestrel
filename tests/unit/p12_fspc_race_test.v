module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync

struct P12FspcFile {
	name string
	src  string
}

fn p12_fspc_check_files(files []P12FspcFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src.clone(), sk, atoms, unsafe { nil })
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
	}
	resolved_imports := map[u64]mem.FileId{}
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

fn test_p12_events_fbounded_tp_concurrent_no_split_ids() {
	events_dts := '
declare module "events" {
	type DefaultEventMap = [never];
	type EventMap<T> = Record<keyof T, any[]> | DefaultEventMap;
	type AnyRest = [...args: any[]];
	type Args<K, T> = T extends DefaultEventMap ? AnyRest : (K extends keyof T ? T[K] : never);
	type Key<K, T> = T extends DefaultEventMap ? string | symbol : K | keyof T;
	type Listener<K, T, F> = T extends DefaultEventMap ? F : (K extends keyof T ? (T[K] extends unknown[] ? (...args: T[K]) => void : never) : never);
	type Listener1<K, T> = Listener<K, T, (...args: any[]) => void>;
	interface EventEmitter<T extends EventMap<T> = DefaultEventMap> extends NodeJS.EventEmitter<T> {}
	class EventEmitter<T extends EventMap<T> = DefaultEventMap> {}
	export { EventEmitter };
}
declare namespace NodeJS {
	interface EventEmitter<T extends EventMap<T> = DefaultEventMap> {
		addListener<K>(eventName: Key<K, T>, listener: Listener1<K, T>): this;
		on<K>(eventName: Key<K, T>, listener: Listener1<K, T>): this;
		once<K>(eventName: Key<K, T>, listener: Listener1<K, T>): this;
		off<K>(eventName: Key<K, T>, listener: Listener1<K, T>): this;
		emit<K>(eventName: Key<K, T>, ...args: Args<K, T>): boolean;
	}
	interface ReadableStream extends EventEmitter {}
	type DefaultEventMap = [never];
	type EventMap<T> = Record<keyof T, any[]> | DefaultEventMap;
	type AnyRest = [...args: any[]];
	type Args<K, T> = T extends DefaultEventMap ? AnyRest : (K extends keyof T ? T[K] : never);
	type Key<K, T> = T extends DefaultEventMap ? string | symbol : K | keyof T;
	type Listener<K, T, F> = T extends DefaultEventMap ? F : (K extends keyof T ? (T[K] extends unknown[] ? (...args: T[K]) => void : never) : never);
	type Listener1<K, T> = Listener<K, T, (...args: any[]) => void>;
}
declare module "stream" {
	import { EventEmitter } from "events";
	class Stream extends EventEmitter {}
	class Readable extends Stream implements NodeJS.ReadableStream {
		read(): any;
	}
	function pipe(src: NodeJS.ReadableStream): void;
	export { Stream, Readable, pipe };
}
'
	mut files := [
		P12FspcFile{
			name: '/proj/types/events.d.ts'
			src:  events_dts
		},
	]
	// Mix files that enter EventEmitter via nested type aliases (rds > 0) and directly (rds == 0)
	// to reproduce the exact cross-worker F-bounded TypeParameter split race.
	for i in 0 .. 24 {
		src := match i % 3 {
			0 {
				'import { EventEmitter } from "events";
type WrapA${i}<X> = WrapB${i}<X>;
type WrapB${i}<X> = WrapC${i}<X>;
type WrapC${i}<X> = X extends EventEmitter<infer M> ? EventEmitter<M> : EventEmitter;
export class Custom${i}<TOut> extends EventEmitter {
	use(cb: () => void) {
		this.on("data", cb);
		this.off("data", cb);
	}
}
export function check${i}(w: WrapA${i}<Custom${i}<number>>) {
	const fn = () => {};
	w.on("end", fn);
	w.off("end", fn);
}'
			}
			1 {
				'import { Readable, pipe } from "stream";
export function run${i}(r: Readable) {
	const fn = () => {};
	r.addListener("close", fn);
	r.off("close", fn);
	pipe(r);
}'
			}
			else {
				'import { EventEmitter } from "events";
export function direct${i}(ee: EventEmitter) {
	const fn = () => {};
	ee.on("data", fn);
	ee.off("data", fn);
	ee.emit("data");
}'
			}
		}
		files << P12FspcFile{
			name: '/proj/src/f${i}.ts'
			src:  src
		}
	}
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	st_res := p12_fspc_check_files(files, opts, .single_threaded, 1)
	assert st_res.diagnostics.len == 0
	for _ in 0 .. 12 {
		mt_res := p12_fspc_check_files(files, opts, .fast, 8)
		assert mt_res.diagnostics.len == 0
	}
}

struct P12FspcStressCtx {
	shared_keys []u64
mut:
	cache &checker.FastSharedPairCache = unsafe { nil }
	ok    u64
}

fn p12_fspc_stress_worker(ctx &P12FspcStressCtx, wid u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut c := unsafe { ctx }
	mut local_ok := true
	for round in 0 .. 4 {
		for idx, k in c.shared_keys {
			h := checker.fast_pair_hash(k)
			proposed := if (idx % 31) == 0 {
				u32(0xFFFF_FFFD + (idx % 3))
			} else {
				(wid << 16) | u32(idx + 1)
			}
			w1 := c.cache.insert_or_get_hashed(k, h, proposed)
			if g1 := c.cache.get_with_hash(k, h) {
				if g1 != w1 {
					local_ok = false
				}
			} else {
				local_ok = false
			}
			if round > 0 {
				w2 := c.cache.insert_or_get(k, u32(0x1234_0000) | wid)
				if w2 != w1 {
					local_ok = false
				}
			}
			c.cache.put_hashed(k, h, proposed ^ u32(0x5555))
			if g2 := c.cache.get(k) {
				if g2 != w1 {
					local_ok = false
				}
			} else {
				local_ok = false
			}
		}
	}
	if local_ok {
		mem.atomic_fetch_add_rlx_u64(&c.ok, 1)
	}
}

fn test_p12_fspc_concurrent_spill_and_overflow_race_free() {
	// Small 8-slot cache (2 buckets * 5 ways = 10 fast slots) with 128 keys guarantees
	// heavy b1 contention, b2 spill, and SharedPairMap overflow under TSan.
	mut cache := checker.new_fast_shared_pair_cache_with_overflow(8)
	defer {
		cache.free()
		unsafe {
			free(cache)
		}
	}
	mut keys := []u64{cap: 128}
	for i in 0 .. 128 {
		keys << u64(i + 1)
	}
	ctx := &P12FspcStressCtx{
		shared_keys: keys
		cache:       cache
	}
	mut wg := sync.new_waitgroup()
	workers := 8
	wg.add(workers)
	for w in 0 .. workers {
		spawn p12_fspc_stress_worker(ctx, u32(w + 1), mut wg)
	}
	wg.wait()
	assert mem.atomic_load_acq_u64(&ctx.ok) == u64(workers)
	assert cache.count() == u64(keys.len)
	for k in keys {
		w := cache.get(k) or { panic('missing key ${k}') }
		assert cache.insert_or_get(k, u32(777)) == w
	}
	unsafe {
		keys.free()
	}
}
