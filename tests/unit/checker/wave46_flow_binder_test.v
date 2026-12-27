module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w46_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w46_check_multi(files map[string]string) (checker.CheckResult, &checker.ProgramEnv) {
	atoms := mem.new_atom_table()
	opts := w46_strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut fid := u32(1)
	for name, src in files {
		sk := ast.script_kind_from_file_name(name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid)
		fid++
		mut bf_ptr := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf_ptr, sf_ptr, opts, atoms, binder.init_binder_atoms(atoms))
		bf_ptr.freeze()
		sfs << sf_ptr
		bfs << bf_ptr
	}
	env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .fast
		checker_count: 2
	})
	return res, env
}

fn w46_cleanup(env_in &checker.ProgramEnv) {
	mut env := unsafe { env_in }
	mut atoms := unsafe { env.files[0].tree.atoms }
	sfs := env.files.clone()
	bfs := env.bound_files.clone()
	env.free()
	for bf in bfs {
		mut bfm := unsafe { bf }
		bfm.free()
		unsafe { free(bfm) }
	}
	for sf in sfs {
		mut sfm := unsafe { sf }
		sfm.free()
		unsafe { free(sfm) }
	}
	atoms.free()
}

fn test_unmanaged_map_shrink_to_fit_readonly_preserves_entries_and_bounds() {
	// 1. Small <= 16-slot map stays untouched (avoids churn) while retaining all keys including 0.
	mut small := binder.new_unmanaged_map_u32(8)
	bytes_before := small.alloc_bytes()
	assert bytes_before == u64(16 * 8)
	small.set(0, 999)
	for i in u32(1) .. u32(6) {
		small.set(i * 7, i * 100)
	}
	small.shrink_to_fit_readonly()
	assert small.alloc_bytes() == bytes_before
	assert small.get_or_zero(0) == 999
	for i in u32(1) .. u32(6) {
		assert small.get_or_zero(i * 7) == i * 100
	}
	small.free()

	// 2. Large sparse map (> 32 slots, <= 34% full) shrinks cleanly down to the 32-slot floor while keeping load <= ~68.75%.
	mut sparse := binder.new_unmanaged_map_u32(128)
	assert sparse.alloc_bytes() >= u64(256 * 8)
	for i in u32(1) .. u32(12) {
		sparse.set(i * 13, i * 17)
	}
	sparse.shrink_to_fit_readonly()
	assert sparse.alloc_bytes() == u64(32 * 8)
	for i in u32(1) .. u32(12) {
		assert sparse.get_or_zero(i * 13) == i * 17
	}
	sparse.free()

	// 3. Empty or zero-key-only map frees its backing slab while keeping key-0 value intact.
	mut zero_only := binder.new_unmanaged_map_u32(32)
	zero_only.set(0, 42)
	zero_only.shrink_to_fit_readonly()
	assert zero_only.alloc_bytes() == 0
	assert zero_only.get_or_zero(0) == 42
	zero_only.free()
}

fn test_large_file_bound_hints_and_parallel_merge_edge_buckets() {
	mut src := 'export interface LeafOnly { a: number }\n'
	src += 'export interface TinyObj { p1: number; p2: string; p3: boolean; p4: bigint }\n'
	src += 'export interface MidObj { m1: number; m2: number; m3: number; m4: number; m5: number; m6: number; m7: number; m8: number }\n'
	src += 'export interface BigObj {\n'
	for i in 0 .. 18 {
		src += '  f${i}: number;\n'
	}
	src += '}\n'
	src += 'export namespace ExpNs {\n'
	for i in 0 .. 10 {
		src += '  export const k${i}: number = ${i};\n'
	}
	src += '}\n'
	for i in 0 .. 120 {
		src += 'export function fn${i}(x: number | string): number { if (typeof x === "number") { return x + ${i}; } return ${i}; }\n'
	}
	src += 'export const v: number = ExpNs.k9 + fn119("ok");\n'
	mut files := map[string]string{}
	files['big.ts'] = src
	files['use.ts'] = 'import { BigObj, TinyObj, MidObj, ExpNs } from "./big";\nexport const check = (t: TinyObj, m: MidObj, b: BigObj): number => t.p1 + m.m8 + b.f17 + ExpNs.k8;\n'
	res, env := w46_check_multi(files)
	defer {
		w46_cleanup(env)
	}
	assert res.diagnostics.len == 0
}

fn test_flow_worker_outlined_narrowing_paths_stay_exact() {
	src := '
interface A { kind: "a"; aVal: number }
interface B { kind: "b"; bVal: string }
type AB = A | B;

export function testAssignAndCond(x: string | number | undefined, flag: boolean): number {
	let cur = x;
	if (cur === undefined) {
		cur = flag ? 10 : "hi";
	}
	if (typeof cur === "string") {
		return cur.length;
	}
	const inner = (): number => cur + 1;
	return inner();
}

export function testSwitchAndLoop(item: AB, items: AB[]): number {
	let total = 0;
	for (const el of items) {
		switch (el.kind) {
			case "a":
				total += el.aVal;
				break;
			case "b":
				total += el.bVal.length;
				break;
		}
	}
	switch (true) {
		case item.kind === "a":
			return total + item.aVal;
		default:
			return total + item.bVal.length;
	}
}

export function testDefAssign(cond: boolean): number {
	let n: number;
	if (cond) {
		n = 1;
	}
	return n;
}
'
	mut files := map[string]string{}
	files['flow.ts'] = src
	res, env := w46_check_multi(files)
	defer {
		w46_cleanup(env)
	}
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2454
}
