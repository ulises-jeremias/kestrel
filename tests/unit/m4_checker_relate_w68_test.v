module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w68_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut src_files := []&ast.SourceFileData{}
	mut bound_files := []&binder.BoundFile{}
	mut fid := u32(1)
	for path, content in files {
		sk := if path.ends_with('.tsx') {
			ast.ScriptKind.tsx
		} else {
			ast.ScriptKind.ts
		}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: path
			path:      path
		}, content, sk, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid)
		fid++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		src_files << sf_ptr
		bound_files << bf_ptr
	}
	mut env := checker.build_program_env(src_files, bound_files, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bound_files {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in src_files {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w68_tp_var_bits_propagation_and_small_intersection_infer() {
	mut files := map[string]string{}
	files['tp_bits.ts'] = '
		type Wrap<T> = { inner: T };
		type Eff<A, E, R> = { ok: A; err: E; env: R };
		interface Outer<U> {
			run<T>(
				monoWrap: Wrap<Wrap<number>>,
				monoEff: Eff<string, never, unknown>,
				monoIsect: { a: number } & { b: string },
				foreignIsect: U & { b: string },
				val: T
			): T;
		}
		declare const o: Outer<boolean>;
		export const r1 = o.run({ inner: { inner: 1 } }, { ok: "s", err: null as never, env: 1 }, { a: 1, b: "x" }, { b: "y" } as boolean & { b: string }, 42);
		export const ok1: number = r1;
		export const bad1: string = r1;
		export const badArg = o.run({ inner: { inner: "oops" } }, { ok: "s", err: null as never, env: 1 }, { a: 1, b: "x" }, { b: "y" } as boolean & { b: string }, 42);
	'
	res_st := w68_check_files(files, .single_threaded, 1)
	res_fast := w68_check_files(files, .fast, 4)
	assert res_st.diagnostics.len == 2
	assert res_fast.diagnostics.len == 2
	assert res_st.diagnostics[0].code == 2322
	assert res_st.diagnostics[1].code == 2322
	assert res_fast.diagnostics[0].code == 2322
	assert res_fast.diagnostics[1].code == 2322
}

fn test_w68_large_literal_union_fused_scan_and_unpooled_reentrancy() {
	mut files := map[string]string{}
	files['lit_union.ts'] = '
		type BigIcon = "i0" | "i1" | "i2" | "i3" | "i4" | "i5" | "i6" | "i7" | "i8" | "i9" | "i10" | "i11" | "i12" | "i13" | "i14" | "i15" | "i16" | "i17";
		type MixedUnion = BigIcon | { custom: string };
		declare const sLit: "i12";
		declare const badLit: "missing";
		export const okIcon1: BigIcon = "i5";
		export const okIcon2: BigIcon = sLit;
		export const badIcon1: BigIcon = badLit;
		export const badIcon2: BigIcon = "nope";
		export const okMixed: MixedUnion = { custom: "x" };
		export const badMixed: MixedUnion = "nope";
	'
	// Nested conditional/generic chain that also exercises deep relation & inference pooling
	files['deep_reentry.ts'] = '
		type Unwrap<T> = T extends Promise<infer U> ? Unwrap<U> : T;
		declare function wrap<A>(a: A): Promise<A>;
		declare function chain<A, B, C, D, E, F, G>(
			f1: (x: A) => B,
			f2: (x: B) => C,
			f3: (x: C) => D,
			f4: (x: D) => E,
			f5: (x: E) => F,
			f6: (x: F) => G,
			seed: A
		): Unwrap<Promise<G>>;
		export const out = chain(
			(a: number) => wrap(a),
			(b: Promise<number>) => [b],
			(c: Promise<number>[]) => ({ items: c }),
			(d: { items: Promise<number>[] }) => ({ wrapped: d }),
			(e: { wrapped: { items: Promise<number>[] } }) => ({ ok: e, tag: 1 }),
			(f: { ok: { wrapped: { items: Promise<number>[] } }; tag: number }) => f.tag,
			1
		);
		export const okOut: number = out;
		export const badOut: string = out;
	'

	res_st := w68_check_files(files, .single_threaded, 1)
	res_fast := w68_check_files(files, .fast, 4)
	// 4 TS2322 errors: badIcon1, badIcon2, badMixed, badOut
	assert res_st.diagnostics.len == 4
	assert res_fast.diagnostics.len == 4
	for d in res_st.diagnostics {
		assert d.code == 2322
	}
}
