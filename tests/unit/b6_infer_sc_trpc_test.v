module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn b6_check_ts(src string, strict bool, target tsmod.ScriptTarget) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:             if strict { .ts_true } else { .ts_false }
		strict_null_checks: if strict { .ts_true } else { .ts_false }
		no_lib:             .ts_true
		target:             target
	}
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'test.ts'
		path:      'test.ts'
	}, src, .ts, atoms, unsafe { nil })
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
	return checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
}

fn b6_line_col(src string, pos int) (int, int) {
	mut line := 1
	mut col := 1
	limit := if pos < src.len { pos } else { src.len }
	for i in 0 .. limit {
		if src[i] == `\n` {
			line++
			col = 1
		} else {
			col++
		}
	}
	return line, col
}

fn b6_diag_summary(src string, res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		l, c := b6_line_col(src, int(d.start))
		out << '${l}:${c}:TS${d.code}'
	}
	out.sort()
	return out
}

fn test_unpromise_generic_arg_contextual_any() {
	src := '
interface PromiseLike<T> {
  then<TResult1 = T, TResult2 = never>(
    onfulfilled?: ((value: T) => TResult1 | PromiseLike<TResult1>) | undefined | null,
    onrejected?: ((reason: any) => TResult2 | PromiseLike<TResult2>) | undefined | null
  ): PromiseLike<TResult1 | TResult2>;
}
interface Promise<T> extends PromiseLike<T> {}
interface SubscribedPromise<T> extends Promise<T> {
  unsubscribe(): void;
}
type Awaited<T> = T extends null | undefined ? T : T extends object & { then(onfulfilled: infer F, ...args: infer _): any } ? F extends ((value: infer V, ...args: infer _) => any) ? Awaited<V> : never : T;
interface Array<T> {
  map<U>(callbackfn: (value: T, index: number, array: T[]) => U, thisArg?: any): U[];
}
declare function unwrapAny<T>(values: T[]): Promise<Awaited<T>>;
declare class Unpromise {
  static resolve<T>(value: T | PromiseLike<T>): SubscribedPromise<Awaited<T>>;
}
declare function wrapAny(valuesArray: any[]): SubscribedPromise<any>[];
function f<T>(valuesArray: any[], values: T[]): Promise<Awaited<T>> {
  const mapped: SubscribedPromise<any>[] = valuesArray.map(Unpromise.resolve);
  const direct: SubscribedPromise<any>[] = wrapAny(valuesArray);
  const ok: Promise<Awaited<T>> = unwrapAny(mapped);
  void direct;
  void values;
  return ok;
}
declare function id<T>(x: T): T;
function g(xs: any[]): any[] {
  return xs.map(id);
}
'
	res := b6_check_ts(src, true, .es2022)
	assert res.diagnostics.len == 0, 'expected no diagnostics, got ${b6_diag_summary(src, res)}'
}

fn test_ts2554_span_on_callee_and_property_name() {
	src := '
interface Utils {
  fold<T, S>(c: T[], folder?: (s: S, t: T) => T, init?: S): T;
}
declare var utils: Utils;
class A1 {
  static #method(param: string): string { return ""; }
  constructor() {
    A1.#method();
  }
}
utils.fold();
'
	res := b6_check_ts(src, true, .es2015)
	assert b6_diag_summary(src, res) == ['12:7:TS2554', '9:8:TS2554'], 'got ${b6_diag_summary(src, res)}'
}

fn test_generic_optional_params_stops_cascading_ts2345_but_checks_later_args() {
	src := '
interface Utils {
  fold<T, S>(c: T[], folder?: (s: S, t: T) => T, init?: S): T;
}
declare var utils: Utils;
utils.fold(null, null);
utils.fold(null, null, null);
utils.fold(null, missingName);
'
	res := b6_check_ts(src, true, .es2015)
	assert b6_diag_summary(src, res) == ['6:12:TS2345', '7:12:TS2345', '8:12:TS2345', '8:18:TS2304'], 'got ${b6_diag_summary(src, res)}'
}

fn test_spread_non_iterable_rest_vs_non_rest() {
	src := '
interface SymbolConstructor {
  readonly iterator: unique symbol;
}
declare const Symbol: SymbolConstructor;
interface Generator<T = unknown, TReturn = any, TNext = any> {
  next(...args: [] | [TNext]): { value: T; done?: false } | { value: TReturn; done: true };
  [Symbol.iterator](): Generator<T, TReturn, TNext>;
}
declare const iter: { [Symbol.iterator](_: number): Generator<number, void, unknown> };
declare function g(...args: any[]): any;
declare function h(a: any, b: any): any;
g(...iter);
h(...iter);
'
	res := b6_check_ts(src, true, .esnext)
	assert b6_diag_summary(src, res) == ['13:6:TS2488', '14:3:TS2556', '14:6:TS2488'], 'got ${b6_diag_summary(src, res)}'
}

fn test_type_param_fixing_with_context_sensitive_args() {
	src := '
function f<T, U>(t1: T, u1: U, pf1: (u2: U) => T, pf2: (t2: T) => U): [T, U] {
  return [t1, pf2(t1)];
}
interface A { a: A; }
interface B extends A { b: B; }
declare var a: A, b: B;
var d = f(a, b, u2 => u2.b, t2 => t2);
declare function bar<T>(x: T, cb: () => T): T;
const r1 = bar(null, () => "hello");
const r2 = bar(a, () => b);
void d; void r1; void r2;
'
	res := b6_check_ts(src, true, .es2015)
	assert b6_diag_summary(src, res) == ['8:35:TS2741'], 'got ${b6_diag_summary(src, res)}'
}

fn test_common_supertype_inference_and_mapped_union() {
	src := '
interface Animal { x: number }
interface Giraffe extends Animal { y: number }
interface Elephant extends Animal { z: number }
function f<T extends Animal>(x: T, y: T): T { return x; }
declare var g: Giraffe;
declare var e: Elephant;
f(g, e);
type MyRecord<K extends string, V> = { [P in K]: V };
declare function vals<V>(r: MyRecord<string, V>): V[];
const v1: (string | number)[] = vals({ a: 1, b: "hi" });
void v1;
'
	res := b6_check_ts(src, true, .es2015)
	assert b6_diag_summary(src, res) == ['8:6:TS2741'], 'got ${b6_diag_summary(src, res)}'
}

fn test_signature_combining_rest_parameters() {
	src := '
declare const test1:
  | ((...args: [a: string | number, b: number | boolean]) => void)
  | ((...args: [c: number | boolean, d: string | boolean]) => void);
test1(42, true);
test1(42, [true]);
declare function test2<A extends readonly unknown[], B extends readonly unknown[]>(
  c: (...args: A) => void,
  d: (...args: B) => void,
  e: (arg: typeof c | typeof d) => void,
): void;
test2(
  (a: number | boolean, b: string | number) => {},
  (c: string | boolean, d: number | boolean) => {},
  (cb) => {
    cb(true, 42);
    cb(true, [42]);
  },
);
'
	res := b6_check_ts(src, true, .es2015)
	assert b6_diag_summary(src, res) == ['17:14:TS2345', '6:11:TS2345'], 'got ${b6_diag_summary(src, res)}'
}

fn test_object_literal_shorthand_arg_elaboration() {
	src := '
var id: number = 10000;
var name: string = "my name";
function bar(obj: { name: string; id: boolean }) {}
bar({ name, id });
bar({ name, id: 123 });
'
	res := b6_check_ts(src, true, .es2015)
	assert b6_diag_summary(src, res) == ['5:13:TS2322', '6:13:TS2322'], 'got ${b6_diag_summary(src, res)}'
}
