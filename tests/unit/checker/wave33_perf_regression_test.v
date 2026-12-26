module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w33_perf_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
	atoms := mem.new_atom_table()
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      name
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: 1
	})
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
	return res
}

fn w33_perf_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w33_generic_signature_tp_bits_and_mapper_skip() {
	src := '
interface Box<T> {
	value: T;
}
interface Chain<A, B> {
	id<T>(x: T): T;
	withA(a: A): Box<A>;
	withB(b: B): Box<B>;
	guard<U extends A>(x: unknown): x is U;
	setB<NextB>(b: NextB): Chain<A, NextB>;
}
export function drive(c0: Chain<string, number>) {
	const c1 = c0.setB(true).setB({ ok: 1 }).setB(["a", "b"]);
	const x: number = c1.id(42);
	const ba: Box<string> = c1.withA("hi");
	const bb: Box<string[]> = c1.withB(["z"]);
	const u: unknown = "test";
	if (c1.guard<string>(u)) {
		const s: string = u;
		return { x, ba, bb, s };
	}
	return { x, ba, bb, s: "" };
}
export function badConstraint(c0: Chain<string, number>) {
	const u: unknown = 1;
	return c0.guard<number>(u);
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w33_perf_check_opts('w33_sig_skip.ts', src, w33_perf_strict_opts(), mode)
		assert res.diagnostics.len == 1, 'expected 1 TS2344 on badConstraint in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2344, 'expected TS2344, got ${res.diagnostics[0].code}'
		assert res.stats.instantiations < 10000, 'unexpectedly high instantiations: ${res.stats.instantiations}'
	}
}

fn test_w33_lazy_infer_props_and_stack_intersections_and_utilities() {
	src := '
interface LargeShape<T, M> {
	readonly _tag: "large";
	readonly payload: T;
	readonly meta: M;
	m1(x: T): M;
	m2(x: M): T;
	m3(a: T, b: M): [T, M];
	m4(): LargeShape<T, M>;
}
type PayloadOf<S> = S extends { readonly payload: infer P } ? P : never;
export function unwrapPayload<S extends { readonly payload: unknown }>(s: S): PayloadOf<S> {
	return s.payload as PayloadOf<S>;
}
export const s1: LargeShape<number, string> = null as any;
export const p1: number = unwrapPayload(s1);

type A = { a: number };
type B = { b: string };
type C = { c: boolean };
type D = { d: "x" };
export const abcd: A & B & C & D = { a: 1, b: "2", c: true, d: "x" };
declare const neverLit: string & "ok" & "no";
export const checkNever: never = neverLit;

type Mix = "a" | "b" | 1 | undefined;
type OnlyStr = Extract<Mix, string>;
type NoUndef = Exclude<Mix, undefined>;
export const sOk: OnlyStr = "a";
export const nuOk: NoUndef = 1;
export const badStr: OnlyStr = 1;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w33_perf_check_opts('w33_lazy_infer_ix.ts', src, w33_perf_strict_opts(),
			mode)
		assert res.diagnostics.len == 1, 'expected 1 TS2322 on badStr in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2322, 'expected TS2322, got ${res.diagnostics[0].code}'
	}
}
