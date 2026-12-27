module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w54_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf_ptrs := []&ast.SourceFileData{}
	mut bf_ptrs := []&binder.BoundFile{}
	mut fid_idx := u32(1)
	for name, src in files {
		kind := if name.ends_with('.tsx') { ast.ScriptKind.tsx } else { ast.ScriptKind.ts }
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, kind, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid_idx)
		fid_idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sf_ptrs << sf_ptr
		bf_ptrs << bf_ptr
	}
	mut env := checker.build_program_env(sf_ptrs, bf_ptrs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bf_ptrs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sf_ptrs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_wave54_deeply_nested_bloom_stack_acyclic_and_cyclic() {
	src := '
interface L1 { a: L2; ok: number; }
interface L2 { b: L3; }
interface L3 { c: L4; }
interface L4 { d: L5; }
interface L5 { e: L6; }
interface L6 { f: L7; }
interface L7 { g: string; }

interface R1 { a: R2; ok: number; }
interface R2 { b: R3; }
interface R3 { c: R4; }
interface R4 { d: R5; }
interface R5 { e: R6; }
interface R6 { f: R7; }
interface R7 { g: string; }

declare const l1: L1;
export const acyclicOk: R1 = l1;

interface RecA<T> { val: T; next?: RecA<RecA<T>>; }
interface RecB<U> { val: U; next?: RecB<RecB<U>>; }
declare const ra: RecA<number>;
declare const rb: RecB<number>;
export const cyclicOk: RecB<number> = ra;
export const cyclicRev: RecA<number> = rb;

interface R7Bad { g: number; }
interface R6Bad { f: R7Bad; }
interface R5Bad { e: R6Bad; }
interface R4Bad { d: R5Bad; }
interface R3Bad { c: R4Bad; }
interface R2Bad { b: R3Bad; }
interface R1Bad { a: R2Bad; ok: number; }
export const acyclicBad: R1Bad = l1;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w54_check_files({
			'deep_bloom.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2322
	}
}

fn test_wave54_visited_small_buffer_spill_and_object_tp_inference() {
	src := '
interface BigBag<A, B, C> {
	p0: number;
	p1: string;
	p2: boolean;
	p3: { x: A; y: { z: B } };
	p4: (c: C, fn0: (a: A) => B) => { out: C; back: (b: B) => A };
	p5: { k1: A; k2: B; k3: C };
	p6: { k4: A; k5: B };
	p7: { k6: B; k7: C };
	p8: { k8: A; k9: C };
	p9: { k10: [A, B, C] };
	p10: { k11: (x: A, y: B, z: C) => void };
	p11: { k12: { nested: { deep: C } } };
	p12: A;
}
declare function extractBag<A, B, C>(bag: BigBag<A, B, C>): [A, B, C];
declare const sampleBag: BigBag<number, string, boolean>;
export const tupleOut: [number, string, boolean] = extractBag(sampleBag);
export const tupleBad: [string, string, boolean] = extractBag(sampleBag);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w54_check_files({
			'visited_spill.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2322
	}
}
