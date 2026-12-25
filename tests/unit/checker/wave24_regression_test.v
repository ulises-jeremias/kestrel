module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w24_check_strict(name string, src string, mode checker.CheckExecutionMode) checker.CheckResult {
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

fn w24_error_codes(res checker.CheckResult) []u32 {
	mut codes := []u32{}
	for d in res.diagnostics {
		codes << d.code
	}
	return codes
}

fn test_wave24_nullish_assign_narrowing_in_loop() {
	src := '
interface Obj { [key: string]: unknown; }
function walk(parts: string[], root: Obj): Obj | null {
  let cur: Obj | null = root;
  for (const part of parts) {
    if (cur === null) {
      cur ??= {};
    }
    const next = cur[part];
    if (typeof next === "object" && next !== null) {
      cur = next as Obj;
    } else {
      cur = {};
    }
  }
  return cur;
}
function ensureObj(x: Obj | null): Obj {
  x ??= {};
  return x;
}
'
	res := w24_check_strict('w24_nullish_assign.ts', src, .fast)
	assert w24_error_codes(res) == []
}

fn test_wave24_global_function_callable_without_ts2349() {
	src := '
interface Function {
  apply(thisArg: any, argArray?: any): any;
  readonly name: string;
}
function callDynamic(fn: Function, x: number): unknown {
  return fn(x, "ok");
}
'
	res := w24_check_strict('w24_global_fn.ts', src, .fast)
	assert w24_error_codes(res) == []
}

fn test_wave24_mapped_record_object_index_inference() {
	src := '
type MyReadonly<T> = { readonly [P in keyof T]: T[P]; };
type MyRecord<K extends string, T> = { [P in K]: T; };
type V = { readonly a?: string };
function merge<Value>(
  current: MyReadonly<MyRecord<string, Value>>,
  patch: MyReadonly<MyRecord<string, Value | null>>,
): MyRecord<string, Value> {
  return { ...current };
}
declare const cur: MyReadonly<MyRecord<string, V>>;
declare const pat: MyReadonly<MyRecord<string, V | null>>;
export const m: MyRecord<string, V> = merge(cur, pat);
'
	res := w24_check_strict('w24_mapped_record.ts', src, .fast)
	assert w24_error_codes(res) == []
}

fn test_wave24_effect_catchtags_and_catchif_multi_tp_conditional() {
	src := '
type NoInfer<T> = T;
type Exclude<T, U> = T extends U ? never : T;
type Extract<T, U> = T extends U ? T : never;
interface Eff<out A, out E, out R = never> {
  pipe<B>(ab: (a: this) => B): B;
  pipe<B, C>(ab: (a: this) => B, bc: (b: B) => C): C;
}
declare const unassigned: unique symbol;
type unassigned = typeof unassigned;
declare function succeed<A>(a: A): Eff<A, never, never>;
declare function fail<E>(e: E): Eff<never, E, never>;
declare function as_<B>(b: B): <A, E, R>(self: Eff<A, E, R>) => Eff<B, E, R>;
declare const catchTags: {
  <E, Cases extends {
      [K in Extract<E, { _tag: string; }>["_tag"]]+?: ((error: Extract<E, { _tag: K; }>) => Eff<any, any, any>);
  } & (unknown extends E ? {} : {
      [K in Exclude<keyof Cases, Extract<E, { _tag: string; }>["_tag"]>]: never;
  }), A2 = unassigned, E2 = never, R2 = never>(
    cases: Cases,
    orElse?: ((e: Exclude<E, { _tag: keyof Cases; }>) => Eff<A2, E2, R2>) | undefined
  ): <A, R>(self: Eff<A, E, R>) => Eff<
    A | Exclude<A2, unassigned> | { [K in keyof Cases]: Cases[K] extends (...args: Array<any>) => Eff<infer A, any, any> ? A : never }[keyof Cases],
    E2 | (A2 extends unassigned ? Exclude<E, { _tag: keyof Cases }> : never) | { [K in keyof Cases]: Cases[K] extends (...args: Array<any>) => Eff<any, infer E, any> ? E : never }[keyof Cases],
    R | R2 | { [K in keyof Cases]: Cases[K] extends (...args: Array<any>) => Eff<any, any, infer R> ? R : never }[keyof Cases]
  >;
};
declare function catchIf<E, EB extends E, A2, E2, A3 = unassigned, E3 = never>(
  ref: (e: NoInfer<E>) => e is EB,
  f: (e: EB) => Eff<A2, E2>,
): <A>(self: Eff<A, E>) => Eff<A | A2, E2 | E3 | (A3 extends unassigned ? Exclude<E, EB> : never)>;

interface ErrA { readonly _tag: "ErrA"; }
interface ErrB { readonly _tag: "ErrB"; }
declare const eff: Eff<boolean, ErrA | ErrB>;
export const out: Eff<boolean, ErrB> = eff.pipe(
  as_(true),
  catchTags({
    ErrA: (_e) => succeed(false),
  }),
);
declare function isErrA(e: unknown): e is ErrA;
export const outIf: Eff<boolean, ErrB | ErrA> = eff.pipe(
  catchIf(isErrA, (_e) => fail({ _tag: "ErrA" as const })),
);
'
	res_fast := w24_check_strict('w24_catchtags.ts', src, .fast)
	assert w24_error_codes(res_fast) == []
	res_single := w24_check_strict('w24_catchtags.ts', src, .single_threaded)
	assert w24_error_codes(res_single) == []
}

fn test_wave24_type_predicate_inference_and_fast_multi_range() {
	src := '
interface MyArr<T> {
  filter<S extends T>(pred: (x: T) => x is S): MyArr<S>;
}
interface ErrA { readonly _tag: "ErrA"; }
interface ErrB { readonly _tag: "ErrB"; }
function isTagged<const T extends string>(tag: T): (u: unknown) => u is { readonly _tag: T } {
  return ((u: unknown): u is { readonly _tag: T } =>
    typeof u === "object" && u !== null && "_tag" in u && (u as { _tag: unknown })._tag === tag);
}
function matchPred<I, O extends I>(arr: MyArr<I>, pred: (x: I) => x is O): MyArr<O> {
  return arr.filter(pred);
}
declare const items: MyArr<ErrA | ErrB>;
export const onlyA: MyArr<ErrA> = matchPred(items, isTagged("ErrA"));
export const a1 = 1 + 2;
export const a2 = "hello";
export const a3 = true;
export const a4 = { x: 1, y: 2 };
export const a5 = [1, 2, 3];
'
	res := w24_check_strict('w24_pred_fast.ts', src, .fast)
	assert w24_error_codes(res) == []
}
