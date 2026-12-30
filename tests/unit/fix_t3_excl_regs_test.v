module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn t3ex_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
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
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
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
	return res
}

fn t3ex_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn test_effect_service_key_and_unify_variance() {
	src := '
declare const unifySymbol: unique symbol;
declare const typeSymbol: unique symbol;
declare const ignoreSymbol: unique symbol;
declare const TypeId: unique symbol;
declare const ServiceTypeId: unique symbol;
type unifySymbol = typeof unifySymbol;
type typeSymbol = typeof typeSymbol;
type ignoreSymbol = typeof ignoreSymbol;
type TypeId = typeof TypeId;
type ServiceTypeId = typeof ServiceTypeId;
type Covariant<A> = (_: never) => A;
interface Variance<A, E, R> { _A: Covariant<A>; _E: Covariant<E>; _R: Covariant<R>; }
interface EffectUnify<A extends { [typeSymbol]?: any }> {
  Effect?: () => A[typeSymbol] extends Effect<infer A0, infer E0, infer R0> | infer _ ? Effect<A0, E0, R0> : never;
}
interface Effect<out A, out E = never, out R = never> {
  readonly [TypeId]: Variance<A, E, R>;
  [typeSymbol]?: unknown;
  [unifySymbol]?: EffectUnify<this>;
  [ignoreSymbol]?: {};
}
interface Key<out Identifier, out Shape> extends Effect<Shape, never, Identifier> {
  readonly [ServiceTypeId]: "~effect/Context/Service";
  readonly Service: Shape;
  readonly Identifier: Identifier;
  readonly key: string;
}
interface Service<in out Identifier, in out Shape> extends Key<Identifier, Shape> {
  of(this: void, self: Shape): Shape;
}
interface ServiceClass<in out Self, in out Identifier extends string, in out Shape> extends Service<Self, Shape> {
  new (_: never): { readonly key: Identifier; readonly Service: Shape };
  readonly key: Identifier;
}
declare const makeService: <Self, Shape>() => <const Identifier extends string>(id: Identifier) => ServiceClass<Self, Identifier, Shape>;
interface NetServiceShape { readonly ok: boolean; }
class NetService extends makeService<NetService, NetServiceShape>()("@t3tools/shared/Net/NetService") {}
declare function sync<I, S>(service: Key<I, S>): (f: () => S) => void;
declare function sync2<I, S>(service: Key<I, S>, f: () => S): void;
sync(NetService);
sync2(NetService, () => ({ ok: true }));

declare let a: EffectUnify<{ [typeSymbol]?: unknown; x: "foo" }>;
declare let b: EffectUnify<{ [typeSymbol]?: unknown; x: string }>;
b = a;
a = b;

interface CovBox<A> {
  readonly get: () => A;
}
declare let cs: CovBox<string>;
declare let ds: CovBox<number>;
ds = cs;
'
	res := t3ex_check_src('effect_key.ts', src, t3ex_strict_opts())
	codes := res.diagnostics.map(it.code)
	assert codes == [u32(2322)], 'expected single TS2322 on ds = cs, got ${res.diagnostics}'
}

fn test_circular_base_constraint_comparable_without_breaking_ts2352() {
	src := '
interface Array<T> { length: number; }
interface IFoo { a: string[]; b: number; }
type A<T> = T;
type B<T> = T extends any[]
  ? never
  : A<T> extends infer key
    ? key extends keyof T
      ? B<T[key]>
      : never
    : never;

function foo<T>(s: string) {
  const ok = s as B<T>;
  const bad = { a: [] as never[] } as IFoo;
  void ok;
  void bad;
}
'
	res := t3ex_check_src('circ_base.ts', src, t3ex_strict_opts())
	codes := res.diagnostics.map(it.code)
	assert codes == [u32(2352)], 'expected only TS2352 on bad cast, got ${res.diagnostics}'
}

fn test_reduce_annotated_acc_and_union_spread_and_tuple_union_infer() {
	src := '
interface Array<T> {
  length: number;
  push(...items: T[]): number;
  reduce(callbackfn: (previousValue: T, currentValue: T, currentIndex: number, array: T[]) => T): T;
  reduce(callbackfn: (previousValue: T, currentValue: T, currentIndex: number, array: T[]) => T, initialValue: T): T;
  reduce<U>(callbackfn: (previousValue: U, currentValue: T, currentIndex: number, array: T[]) => U, initialValue: U): U;
  [n: number]: T;
}
interface ReadonlyArray<T> {
  readonly length: number;
  readonly [n: number]: T;
}
declare const lines: string[];
const out = lines.reduce((acc: string[], line, idx) => {
  if (idx >= 0) {
    acc.push(line);
  }
  return acc;
}, []);
void out;

declare function addClasses(...tokens: string[]): void;
declare const maybeClasses: string[] | undefined;
addClasses("base", ...(maybeClasses || []));

interface Note { readonly kind: "note"; }
interface Label { readonly kind: "label"; }
declare const pair: [Note, Label];
declare function acceptAll<T>(items: readonly T[]): T[];
const both = acceptAll(pair);
void both;
'
	res := t3ex_check_src('excal_infer.ts', src, t3ex_strict_opts())
	assert res.diagnostics.len == 0, 'expected 0 diagnostics, got ${res.diagnostics}'
}

fn test_union_source_candidate_collapsing_preserves_multi_arg_supertype() {
	src := '
interface Base { id: string; }
type Rect = { type: "rectangle" } & Base;
type Txt = { type: "text" } & Base;
type NonDeleted<T extends Base> = T & { readonly isDeleted: false };
interface None<out A> { readonly _tag: "None"; }
interface Some<out A> { readonly _tag: "Some"; readonly value: A; }
type Option<A> = None<A> | Some<A>;
declare function id<T>(x: T): T;
declare const opt: None<string> | Some<string>;
const opt2: Option<string> = id(opt);
void opt2;

interface Effect<out A, out E = never, out R = never> { _a: A; _e: E; _r: R; }
declare const eb: Effect<boolean>;
declare const ev: Effect<void>;
declare function wrap<B, E, R>(f: (b: boolean) => Effect<B, E, R>): Effect<B, E, R>;
const w = wrap((b: boolean) => (b ? eb : ev));
void w;

interface Animal { x: number; }
interface Giraffe extends Animal { y: number; }
interface Elephant extends Animal { z: number; }
declare function pick<T extends Animal>(x: T, y: T): T;
declare const g: Giraffe;
declare const e: Elephant;
pick(g, e);
'
	res := t3ex_check_src('union_collapse.ts', src, t3ex_strict_opts())
	codes := res.diagnostics.map(it.code)
	assert codes == [u32(2345)], 'expected single TS2345 on pick(g, e), got ${res.diagnostics}'
}
