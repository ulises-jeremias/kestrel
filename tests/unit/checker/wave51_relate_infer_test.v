module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import strings

fn w51_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_wave51_shared_resolved_sym_filter_and_l2_identifiers() {
	mut dts_sb := strings.new_builder(2048)
	dts_sb.writeln('declare function libId<T>(x: T): T;')
	for i in 0 .. 40 {
		dts_sb.writeln('declare const libVal_${i}: number;')
	}
	mut ts_a := strings.new_builder(8192)
	ts_a.writeln('const localBase = 1;')
	for i in 0 .. 600 {
		k := i % 40
		ts_a.writeln('export const v_${i}: number = libId(libVal_${k} + localBase);')
	}
	mut ts_b := strings.new_builder(8192)
	ts_b.writeln('const localOther = "ok";')
	for i in 0 .. 600 {
		k := i % 40
		ts_b.writeln('export const w_${i}: string = libId(localOther) + (libVal_${k} > 0 ? "1" : "0");')
	}
	files := {
		'lib.d.ts': dts_sb.str()
		'a.ts':     ts_a.str()
		'b.ts':     ts_b.str()
	}
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w51_check_files(files, mode, workers)
		assert res.diagnostics.len == 0
	}
	// Small program (n < 1500) where fast_check allocates 4096 L2 slots per worker via tags[4]
	small_files := {
		's1.ts': 'export const a = 1; export const b = a + 2;'
		's2.ts': 'export const c = 3; export const d = c + 4;'
		's3.ts': 'export const e = 5; export const f = e + 6;'
		's4.ts': 'export const g = 7; export const h = g + 8;'
	}
	res_small := w51_check_files(small_files, .fast, 4)
	assert res_small.diagnostics.len == 0
}

fn test_wave51_tp_bloom_mask_disjoint_and_wide_param_pool_reuse() {
	src := '
interface Effect<A, E, R> {
	readonly _A: A;
	readonly _E: E;
	readonly _R: R;
}
declare function succeed<A>(value: A): Effect<A, never, never>;
declare function toStr(n: number): string;
declare function flatMap<A, E, R, B, E2, R2>(
	self: Effect<A, E, R>,
	f: (a: A) => Effect<B, E2, R2>
): Effect<B, E | E2, R | R2>;
declare function mapInner<U, V>(pair: readonly [U, V], fn0: <Z>(z: Z) => Z): readonly [V, U];
declare function wideMany<T0, T1, T2, T3, T4, T5, T6, T7, T8, T9, T10, T11>(
	a: [T0, T1, T2, T3, T4, T5],
	b: [T6, T7, T8, T9, T10, T11],
	cb: <K>(k: K, fixed: T0) => readonly [K, T11]
): [T0, T5, T6, T11];
declare const tupleA: [number, number, number, number, number, string];
declare const tupleB: [boolean, number, number, number, number, bigint];

export const r1: Effect<string, never, never> = flatMap(
	succeed(123),
	(n) => succeed(toStr(n))
);
export const r2: readonly [boolean, number] = mapInner([1, true] as const, <Z>(z: Z) => z);
export const r3: [number, string, boolean, bigint] = wideMany(
	tupleA,
	tupleB,
	<K>(k: K, fixed: number): readonly [K, bigint] => [k, 11n]
);
// Negative check: mismatched inferred return type must still error soundly
export const bad: Effect<number, never, never> = flatMap(succeed("hi"), (s) => succeed(s));
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w51_check_files({
			'bloom.ts': src
		}, mode, workers)
		assert res.diagnostics.len >= 1
		for d in res.diagnostics {
			assert d.code == 2322
		}
	}
}

fn test_wave51_discriminated_union_boolean_flag_before_late_disc() {
	src := '
interface BaseFlag {
	disabled: false;
	p1: number;
	p2: number;
	p3: number;
	p4: number;
	p5: number;
}
interface U0 extends BaseFlag { kind: "k0"; v0: number; }
interface U1 extends BaseFlag { kind: "k1"; v1: string; }
interface U2 extends BaseFlag { kind: "k2"; v2: boolean; }
interface U3 extends BaseFlag { kind: "k3"; v3: number; }
interface U4 extends BaseFlag { kind: "k4"; v4: string; }
interface U5 extends BaseFlag { kind: "k5"; v5: boolean; }
interface U6 extends BaseFlag { kind: "k6"; v6: number; }
interface U7 extends BaseFlag { kind: "k7"; v7: string; }
interface U8 extends BaseFlag { kind: "k8"; v8: boolean; }
interface U9 extends BaseFlag { kind: "k9"; v9: number; }
type BigUnion = U0 | U1 | U2 | U3 | U4 | U5 | U6 | U7 | U8 | U9;

declare function takeBig(u: BigUnion): void;
const okObj = {
	disabled: false as const,
	p1: 1,
	p2: 2,
	p3: 3,
	p4: 4,
	p5: 5,
	kind: "k7" as const,
	v7: "seven",
};
const badObj = {
	disabled: false as const,
	p1: 1,
	p2: 2,
	p3: 3,
	p4: 4,
	p5: 5,
	kind: "k7" as const,
	v7: 777,
};
takeBig(okObj);
takeBig(badObj);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w51_check_files({
			'disc_union.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2345
	}
}
