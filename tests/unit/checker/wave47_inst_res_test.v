module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W47TestFile {
	name string
	src  string
}

fn w47_check_files(files []W47TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int, explicit_checkers bool) checker.CheckResult {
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
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: explicit_checkers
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

fn w47_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_wave47_effective_fast_cpus_and_pool_options() {
	cpus := checker.effective_fast_cpus()
	assert cpus >= 1 && cpus <= 16

	fast_opts := tsmod.CompilerOptions{
		fast: .ts_true
	}
	resolved := checker.resolve_pool_options(fast_opts, unsafe { nil })
	assert resolved.mode == .fast
	assert !resolved.has_explicit_checkers
	assert resolved.checker_count == cpus

	explicit_opts := tsmod.CompilerOptions{
		fast:     .ts_true
		checkers: 12
	}
	resolved_explicit := checker.resolve_pool_options(explicit_opts, unsafe { nil })
	assert resolved_explicit.mode == .fast
	assert resolved_explicit.has_explicit_checkers
	assert resolved_explicit.checker_count == 12

	// Cgroup v2 and v1 CPU quota parsing
	cg2_path, cg2_v1 := checker.parse_cpu_cgroup_text('0::/user.slice/user-1000.slice\n') or {
		assert false
		return
	}
	assert cg2_path == '/user.slice/user-1000.slice'
	assert !cg2_v1

	cg1_path, cg1_v1 := checker.parse_cpu_cgroup_text('2:memory:/\n4:cpu,cpuacct:/kubepods/pod1\n0::/\n') or {
		assert false
		return
	}
	assert cg1_path == '/kubepods/pod1'
	assert cg1_v1

	mount_v1 := checker.parse_cpu_mount_text('31 24 0:26 /kubepods /sys/fs/cgroup/cpu\\040set/cpu rw,nosuid - cgroup cgroup rw,cpu,cpuacct\n',
		'/kubepods/pod1', true) or {
		assert false
		return
	}
	assert mount_v1 == '/sys/fs/cgroup/cpu set/cpu/pod1'

	assert checker.parse_cgroup_v2_cpu_max('max 100000\n') == none
	if c_v2 := checker.parse_cgroup_v2_cpu_max('250000 100000\n') {
		assert c_v2 == 2
	} else {
		assert false
	}
	assert checker.parse_cgroup_v1_quota('-1\n', '100000\n') == none
	if c_v1 := checker.parse_cgroup_v1_quota('800000\n', '100000\n') {
		assert c_v1 == 8
	} else {
		assert false
	}

	// Worker auto-scaling up to 16 (removing the <=128 file 4-worker clamp)
	assert checker.compute_fast_worker_count(10, 10, 4000, 16) == 2
	assert checker.compute_fast_worker_count(100, 100, 100_000, 16) == 16
	assert checker.compute_fast_worker_count(1000, 800, 200_000, 32) == 16
	assert checker.compute_fast_worker_count(200, 100, 60_000, 1) == 1
}

fn test_wave47_chained_lazy_object_instantiation_and_mapper_pruning() {
	src := '
		interface Box<T> { value: T; list: T[]; tag: string; extra: T | undefined; }
		type Outer<A, B, C> = {
			a1: A;
			a2: A[];
			a3: Box<A>;
			a4: string;
		};
		declare function makeOuter<A, B, C>(a: A, b: B, c: C): Outer<A, B, C>;
		declare function rewrap<X, Y>(fn: <Z>(z: Z) => Outer<X, Y, Z>): Outer<X, Y, boolean>;

		const o1 = makeOuter<string, number, boolean>("ok", 1, true);
		const o2 = makeOuter<string, symbol, object>("ok", Symbol("x"), {});
		const ok1: string = o1.a1;
		const ok2: string = o2.a3.value;
		const bad: number = o1.a1;

		type Nested<T> = {
			p1: T;
			p2: T[];
			p3: { inner: T; flag: boolean; kind: string; count: number; };
		};
		declare function nest<T>(): <U>(u: U) => Nested<T>;
		const n1 = nest<number>()("unused");
		const n_ok: number = n1.p3.inner;
		const n_bad: string = n1.p1;
	'
	files := [W47TestFile{
		name: 'chained_obj.ts'
		src:  src
	}]
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	r_st := w47_check_files(files, opts, .single_threaded, 1, true)
	r_mt := w47_check_files(files, opts, .parallel, 4, true)
	r_fast := w47_check_files(files, opts, .fast, 4, true)
	assert w47_diag_codes(r_st) == [2322, 2322]
	assert w47_diag_codes(r_mt) == w47_diag_codes(r_st)
	assert w47_diag_codes(r_fast) == w47_diag_codes(r_st)
}

fn test_wave47_lazy_shell_signature_chaining_parity() {
	src := '
		interface Chain<T> {
			map<U>(fn: (v: T) => U): Chain<U>;
			pair<K, V>(k: K, v: V): Chain<[T, K, V]>;
			get(): T;
		}
		declare const c0: Chain<number>;
		const c1 = c0.map((x) => x.toFixed(1));
		const c2 = c1.pair("id", true);
		const val: [string, string, boolean] = c2.get();
		const bad_val: [number, string, boolean] = c2.get();
	'
	files := [W47TestFile{
		name: 'lazy_sig.ts'
		src:  src
	}]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	r_st := w47_check_files(files, opts, .single_threaded, 1, true)
	r_mt := w47_check_files(files, opts, .parallel, 4, true)
	r_fast := w47_check_files(files, opts, .fast, 4, true)
	assert w47_diag_codes(r_st) == [2322]
	assert w47_diag_codes(r_mt) == w47_diag_codes(r_st)
	assert w47_diag_codes(r_fast) == w47_diag_codes(r_st)
}

fn test_wave47_fast_file_parts_over_4kb_parity() {
	mut big_src := 'export interface Item { id: number; name: string; }\n'
	for i in 0 .. 180 {
		big_src += 'export function fn_${i}(x: Item): number { return x.id + ${i}; }\n'
	}
	big_src += 'export const bad_item: string = fn_10({ id: 1, name: "a" });\n'
	assert big_src.len > 4096
	files := [
		W47TestFile{
			name: 'big_parts.ts'
			src:  big_src
		},
		W47TestFile{
			name: 'consumer.ts'
			src:  'import { fn_0 } from "./big_parts"; export const ok: number = fn_0({ id: 2, name: "b" });'
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	r_st := w47_check_files(files, opts, .single_threaded, 1, true)
	r_fast_auto := w47_check_files(files, opts, .fast, 8, false)
	r_fast_4w := w47_check_files(files, opts, .fast, 4, true)
	assert w47_diag_codes(r_st) == [2322]
	assert w47_diag_codes(r_fast_auto) == w47_diag_codes(r_st)
	assert w47_diag_codes(r_fast_4w) == w47_diag_codes(r_st)
}
