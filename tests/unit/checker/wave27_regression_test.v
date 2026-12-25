module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w27_check_strict(name string, src string, mode checker.CheckExecutionMode) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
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

fn test_wave27_enum_literal_union_not_widened() {
	src := '
enum A { one = "one", two = "two" }
enum B { foo = "foo", bar = "bar" }
type C = A | B.foo;
class List<T> { private items: T[] = []; }
function asList<T>(arg: T): List<T> { return new List(); }
export function fn1(x: C): List<C> { return asList(x); }
export function fn2(): List<B.foo> { return asList(B.foo); }
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w27_check_strict('w27_enum_lit.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave27_contextual_default_parameter_initializer() {
	src := '
export const f1: (a: number) => void = function (a = "") {};
export const f2: (a: (s: string) => number) => void = function (a = (s) => s.length) {};
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w27_check_strict('w27_default_param.ts', src, mode)
		assert res.diagnostics.len == 1, 'expected 1 diagnostic (TS2322 on f1) in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2322, 'expected TS2322, got TS${res.diagnostics[0].code}'
	}
}

fn test_wave27_intersection_param_prefers_literal_inference() {
	src := '
declare function pickTuple<const T extends string, U>(arg: [T, T] & U): T;
declare function pickTupleNonConst<T extends string>(arg: [T] & { length: 1 }): T;
export const a: "x" = pickTuple(["x", "x"]);
export const b: "y" = pickTupleNonConst(["y"]);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w27_check_strict('w27_inter_lit.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave27_brand_intersection_preserves_literal_with_ret_ctx() {
	src := '
type UnionToIntersection<T> = (T extends any ? (x: T) => void : never) extends (x: infer R) => void ? R : never;
type IsUnion<T> = [T] extends [UnionToIntersection<T>] ? false : true;
type EnsureSingleBrandKey<K extends string | symbol> = IsUnion<K> extends false ? {} extends Record<K, unknown> ? never : unknown : never;
interface Branded<B extends string> { readonly brand: B; }
declare function brand<B extends string>(id: B & EnsureSingleBrandKey<B>): Branded<B>;
export const a = brand("ThreadId");
export const b: Branded<string> = brand("ThreadId");
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w27_check_strict('w27_brand_lit.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave27_single_signature_callable_context_and_arity() {
	src := '
declare function applyFn<A, R>(fn: ((a: A) => R) & { tag?: string }, a: A): R;
declare function pick(fn: (a: number) => void, n: number): number;
declare function pick(fn: (a: number, b: number) => void, n: string): string;
const unary: (x: number) => string = (x) => String(x);
export const r1: string = applyFn(unary, 1);
export const r2: number = pick((a) => {}, 1);
export const r3: string = pick((a, b) => {}, "x");
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w27_check_strict('w27_single_sig.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}
