module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W13FileSpec {
	name string
	text string
}

fn w13_check_files(specs []W13FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path:      sp.name
		}, sp.text, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn w13_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}
}

fn w13_check(src string) checker.CheckResult {
	return w13_check_files([W13FileSpec{
		name: 'w13_test.ts'
		text: src
	}], w13_strict_opts(), .single_threaded, 1)
}

fn test_w13_recursive_generic_self_call_and_generic_callback_no_echo() {
	src := '
declare global {
  interface Array<T> {
    slice(start?: number): T[];
    readonly length: number;
    [n: number]: T;
  }
}
function quickSelect<T>(nth: number, data: T[], compare: (a: T, b: T) => number): T {
  if (data.length <= 1) return data[0];
  return quickSelect(nth, data.slice(1), compare);
}
interface Subscribable<TValue, TError> { value: TValue; err: TError; }
type MonoOp<TValue, TError> = (source: Subscribable<TValue, TError>) => Subscribable<TValue, TError>;
declare function distinctUntilChanged<TValue, TError>(
  compare: (a: TValue, b: TValue) => boolean
): MonoOp<TValue, TError>;
const isDeepEqual = <T>(a: T, b: T): boolean => a === b;
export function distinctUntilDeepChanged<TValue, TError>(): MonoOp<TValue, TError> {
  return distinctUntilChanged(isDeepEqual);
}
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w13_conditional_spread_exact_optional_and_nullish_empty_object() {
	src := '
interface AwarenessTarget {
  readonly id: string;
  readonly detail?: string;
}
export function makeTarget(id: string, detail?: string): AwarenessTarget {
  return {
    id,
    ...(detail === undefined ? {} : { detail }),
  };
}
interface ProbeOpts {
  shellPath?: string;
}
export function probe(opts?: ProbeOpts): string | undefined {
  const effective = opts ?? {};
  return effective.shellPath;
}
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w13_expando_local_and_top_level_functions() {
	src := '
export function debounce<T extends any[]>(fn: (...args: T) => void) {
  const ret = (...args: T): void => {
    fn(...args);
  };
  ret.flush = (): void => {};
  ret.cancel = (): void => {};
  return ret;
}
const d = debounce((x: number) => {});
d(1);
d.flush();
d.cancel();
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w13_correlated_tuple_destructuring_narrowing() {
	src := '
type ResultTuple<T> = [Error, undefined] | [undefined, T];
export function useResult(infoTuple: ResultTuple<{ name: string }>): string {
  const [infoError, info] = infoTuple;
  if (infoError) {
    throw infoError;
  }
  return info.name;
}
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w13_variadic_rest_tuple_indexing_and_element_type() {
	src := '
declare global {
  interface Array<T> {
    every(predicate: (value: T) => boolean): boolean;
    [n: number]: T;
  }
}
interface AnyRouter {
  _def: { isDev: boolean };
}
export function mergeRouters<TRouters extends AnyRouter[]>(...routerList: [...TRouters]): boolean {
  const allDev = routerList.every((r) => r._def.isDev);
  const firstDef = routerList[0]?._def.isDev ?? false;
  return allDev || firstDef;
}
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w13_value_only_namespace_import_does_not_shadow_global_type() {
	lib_src := '
interface SymbolConstructor { readonly iterator: unique symbol; }
declare var Symbol: SymbolConstructor;
interface Iterable<T> {
  [Symbol.iterator](): { next(): { value: T; done: boolean } };
}
'
	iter_src := '
export namespace Iterable {
  export function is<T = unknown>(thing: unknown): thing is Iterable<T> {
    return !!thing;
  }
}
'
	use_src := '
import { Iterable } from "./iter";
interface IDisposable { dispose(): void; }
export function disposeAll<T extends IDisposable>(arg: T | Iterable<T>): void {
  if (Iterable.is(arg)) {
    for (const d of arg) {
      d.dispose();
    }
  } else {
    arg.dispose();
  }
}
'
	mut opts := w13_strict_opts()
	opts.module = .esnext
	res := w13_check_files([
		W13FileSpec{
			name: 'lib_iter.d.ts'
			text: lib_src
		},
		W13FileSpec{
			name: 'iter.ts'
			text: iter_src
		},
		W13FileSpec{
			name: 'use.ts'
			text: use_src
		},
	], opts, .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w13_static_generic_this_and_overloaded_subclass() {
	src := '
declare global {
  interface Function {}
  interface Object { constructor: Function; }
  interface Promise<T> {}
  interface Array<T> {}
}
type DeepPartial<T> = { [P in keyof T]?: T[P] };
class Repo<T> { hasId(e: T): boolean { return true; } }
class BaseEntity {
  private static dataSource: Repo<any> | null = null;
  static getRepository<T extends BaseEntity>(this: { new (): T } & typeof BaseEntity): Repo<T> {
    return new Repo<T>();
  }
  static save<T extends BaseEntity>(this: { new (): T } & typeof BaseEntity, e: DeepPartial<T>[]): Promise<T[]>;
  static save<T extends BaseEntity>(this: { new (): T } & typeof BaseEntity, e: DeepPartial<T>): Promise<T>;
  static save<T extends BaseEntity>(this: { new (): T } & typeof BaseEntity, e: DeepPartial<T> | DeepPartial<T>[]): Promise<T | T[]> {
    return null as any;
  }
  hasId(): boolean {
    const baseEntity = this.constructor as typeof BaseEntity;
    return baseEntity.getRepository().hasId(this);
  }
}
class User extends BaseEntity { name: string = ""; }
export function saveUsers(users: DeepPartial<User>[]): Promise<User[]> {
  return User.save(users);
}
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w13_fresh_object_literal_union_reduction() {
	src := '
export function readModel(raw: unknown): unknown {
  const record =
    typeof raw === "string"
      ? { slug: raw }
      : raw !== null && typeof raw === "object"
        ? (raw as { slug?: unknown; name?: unknown })
        : null;
  if (!record) return null;
  return typeof record.name === "string" ? record.name : record.slug;
}
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w13_fast_cyclic_type_param_determinism() {
	el_src := '
export interface BaseElement {
  id: string;
  isDeleted: boolean;
  groupIds: readonly string[];
}
export interface LinearElement extends BaseElement {
  points: readonly number[];
  boundTo: NonDeleted<BaseElement> | null;
}
export type NonDeleted<TElement extends BaseElement> = TElement & { isDeleted: false };
export type NonDeletedExcalidrawElement = NonDeleted<LinearElement>;
'
	user_a := '
import type { NonDeletedExcalidrawElement } from "./elements";
export function getId(el: NonDeletedExcalidrawElement): string {
  return el.id;
}
'
	user_b := '
import type { NonDeleted, LinearElement } from "./elements";
export function isBound(el: NonDeleted<LinearElement>): boolean {
  return el.boundTo !== null && !el.isDeleted;
}
'
	mut opts := w13_strict_opts()
	opts.module = .esnext
	specs := [
		W13FileSpec{
			name: 'elements.ts'
			text: el_src
		},
		W13FileSpec{
			name: 'user_a.ts'
			text: user_a
		},
		W13FileSpec{
			name: 'user_b.ts'
			text: user_b
		},
	]
	r1 := w13_check_files(specs, opts, .single_threaded, 1)
	assert r1.diagnostics.len == 0, 'single mode errors: ${r1.diagnostics}'
	for _ in 0 .. 4 {
		rf := w13_check_files(specs, opts, .fast, 4)
		assert rf.diagnostics.len == 0, 'fast mode errors: ${rf.diagnostics}'
	}
}

fn test_w13b_lazy_members_plain_and_generic_props() {
	src := '
interface PlainAndGeneric<T> {
  readonly fixedCount: number;
  readonly fixedTag: string;
  value: T;
  mapValue<U>(fn: (x: T) => U): PlainAndGeneric<U>;
}
interface AllPlain<T> {
  readonly a: number;
  readonly b: string;
}
declare const box: PlainAndGeneric<number>;
declare const plainBox: AllPlain<{ deep: string }>;
const c: number = box.fixedCount;
const t: string = box.fixedTag;
const v: number = box.value;
const mapped: PlainAndGeneric<boolean> = box.mapValue((n) => n > 0);
const pa: number = plainBox.a;
const pb: string = plainBox.b;
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected lazy members diags: ${res.diagnostics}'
}

fn test_w13b_lazy_sig_shell_nested_and_void_param() {
	src := '
type MaybeVoid<T> = T extends "empty" ? void : { readonly val: T };
interface Factory<T> {
  make<U>(arg: MaybeVoid<T>, extra: U): { readonly t: T; readonly u: U };
  makeOpt(arg: MaybeVoid<T>): T;
}
declare const fEmpty: Factory<"empty">;
declare const fStr: Factory<"hello">;
const r1: { readonly t: "empty"; readonly u: number } = fEmpty.make(undefined, 42);
const r2: "empty" = fEmpty.makeOpt();
const r3: { readonly t: "hello"; readonly u: boolean } = fStr.make({ val: "hello" }, true);
const r4: "hello" = fStr.makeOpt({ val: "hello" });
'
	res := w13_check(src)
	assert res.diagnostics.len == 0, 'unexpected S3 shell diags: ${res.diagnostics}'
}

fn test_w13b_fast_expando_props_determinism() {
	comp_src := '
const Sub = (props: { label: string }) => props.label;
export const Comp = (props: { count: number }) => props.count;
Comp.Sub = Sub;
export type CompType = typeof Comp;
'
	user_a := '
import { Comp } from "./comp";
export const x: number = Comp({ count: 1 });
export const y: string = Comp.Sub({ label: "ok" });
'
	user_b := '
import { Comp } from "./comp";
export const a: string = Comp.Sub({ label: "b" });
export const b: number = Comp({ count: 2 });
'
	mut opts := w13_strict_opts()
	opts.module = .esnext
	specs := [
		W13FileSpec{
			name: 'comp.ts'
			text: comp_src
		},
		W13FileSpec{
			name: 'user_a.ts'
			text: user_a
		},
		W13FileSpec{
			name: 'user_b.ts'
			text: user_b
		},
	]
	rs := w13_check_files(specs, opts, .single_threaded, 1)
	assert rs.diagnostics.len == 0, 'single expando errors: ${rs.diagnostics}'
	for _ in 0 .. 4 {
		rf := w13_check_files(specs, opts, .fast, 4)
		assert rf.diagnostics.len == 0, 'fast expando errors: ${rf.diagnostics}'
	}
}

fn test_w13b_relative_side_effect_import_ts2882() {
	src := '
import "./missing-side-effect";
export const ok = 1;
'
	mut opts := w13_strict_opts()
	opts.module = .esnext
	res := w13_check_files([
		W13FileSpec{
			name: 'entry.ts'
			text: src
		},
	], opts, .single_threaded, 1)
	assert res.diagnostics.len == 1, 'expected 1 TS2882 diag, got: ${res.diagnostics}'
	assert res.diagnostics[0].code == 2882, 'expected code 2882, got: ${res.diagnostics[0].code}'
}
