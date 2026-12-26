module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w32_perf_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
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

fn w32_perf_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w32_single_signature_type_relations_inference_and_keyof() {
	src := '
interface Callable {
	(x: number): string;
}
interface Overloaded {
	(x: number): string;
	(x: string): number;
}
interface Empty {}
type FnKeys = keyof ((x: number) => string);
export function takesEmpty(e: Empty): void {}
export function takesCallable(c: Callable): void {}
export function takesFn(f: (x: number) => string): void {}
export function inferReturn<T, R>(fn: (x: T) => R, arg: T): R {
	return fn(arg);
}
export function inferFromIface<T>(c: { (x: T): string }, arg: T): T {
	return arg;
}
const f1 = (x: number): string => String(x);
takesEmpty(f1);
takesCallable(f1);
takesFn(f1);
export const r1: string = inferReturn(f1, 42);
export const r2: number = inferFromIface(f1, 7);
export function testKey(k: FnKeys): never {
	return k;
}
export const sameFn: (x: number) => string = f1;
export const checkOverloaded: Overloaded = (x: number | string): any => x;
takesFn(checkOverloaded);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w32_perf_check_opts('w32_single_sig.ts', src, w32_perf_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_w32_recursive_generic_builder_variance_bounded_instantiations() {
	src := '
type Unset = { readonly __unset: unique symbol };
type IntersectIfDefined<A, B> = A extends Unset ? B : B extends Unset ? A : A & B;
interface Builder<Ctx, Meta, In, Out, Caller extends boolean> {
	input<P>(v: P): Builder<Ctx, Meta, IntersectIfDefined<In, P>, Out, Caller>;
	output<O>(v: O): Builder<Ctx, Meta, In, IntersectIfDefined<Out, O>, Caller>;
	meta(m: Meta): Builder<Ctx, Meta, In, Out, Caller>;
	concat<C2, M2, I2, O2>(b: Builder<C2, M2, I2, O2, Caller>): Builder<Ctx & C2, Meta, IntersectIfDefined<In, I2>, IntersectIfDefined<Out, O2>, Caller>;
	caller(): Builder<Ctx, Meta, In, Out, true>;
	query<R>(fn: (opts: { ctx: Ctx; input: In }) => R): (arg: In) => R;
}
type AnyBuilder = Builder<any, any, any, any, any>;
export function acceptAny(b: AnyBuilder): AnyBuilder {
	return b;
}
export function useBuilder(b: Builder<{ id: string }, { tag: string }, Unset, Unset, false>) {
	const b2 = b.input({ name: "a" }).output({ ok: true }).meta({ tag: "x" });
	return acceptAny(b2);
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w32_perf_check_opts('w32_recursive_builder.ts', src, w32_perf_strict_opts(),
			mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
		assert res.stats.instantiations < 20000, 'instantiation explosion: ${res.stats.instantiations}'
	}
}

fn test_w32_noinfer_and_union_any_tp_bits_preservation() {
	src := '
declare function createPair<T>(a: T, b: NoInfer<T>): [T, T];
export const p = createPair("ok", "ok");
export const bad = createPair("ok", 123);
type MaybeFn<T> = ((x: T) => void) | undefined;
export function applyMaybe<T>(fn: MaybeFn<T>, val: T): void {
	if (fn) fn(val);
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w32_perf_check_opts('w32_noinfer.ts', src, w32_perf_strict_opts(), mode)
		assert res.diagnostics.len == 1, 'expected 1 TS2345 on bad in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2345, 'expected TS2345, got ${res.diagnostics[0].code}'
	}
}
