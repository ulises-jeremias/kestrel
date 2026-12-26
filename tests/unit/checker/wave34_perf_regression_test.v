module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W34TestFile {
	name string
	src  string
}

fn w34_perf_check_files(files []W34TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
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
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	unsafe {
		bfs.free()
		sfs.free()
	}
	atoms.free()
	return res
}

fn w34_perf_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w34_navigator_bag_multithread_no_recursion_blowup() {
	shared_src := '
export type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;
export type Pick<T, K extends keyof T> = { [P in K]: T[P] };
export type Exclude<T, U> = T extends U ? never : T;

export interface NavigatorBagBase {
	ParamList: Record<string, object | undefined>;
	NavigatorID: string | undefined;
	State: { routes: Array<{ name: string }> };
	ScreenOptions: Record<string, unknown>;
	EventMap: Record<string, unknown>;
	NavigationList: Record<string, unknown>;
	Navigator: (props: DefaultNavigatorOptions<any, any, any, any, any, any> & { extra?: string }) => unknown;
}

export interface DefaultNavigatorOptions<
	ParamList extends Record<string, object | undefined>,
	NavigatorID extends string | undefined,
	State extends { routes: Array<{ name: string }> },
	ScreenOptions extends Record<string, unknown>,
	EventMap extends Record<string, unknown>,
	NavigationList,
> {
	id?: NavigatorID;
	initialRouteName?: keyof ParamList;
	screenOptions?: ScreenOptions | ((props: { route: NavigationList }) => ScreenOptions);
	listeners?: EventMap;
	stateRef?: State;
}

export interface TypedNavigator<Bag extends NavigatorBagBase> {
	Navigator: (
		props: DefaultNavigatorOptions<
			Bag["ParamList"],
			Bag["NavigatorID"],
			Bag["State"],
			Bag["ScreenOptions"],
			Bag["EventMap"],
			Bag["NavigationList"][keyof Bag["ParamList"]]
		> & Omit<
			{ children?: unknown; id?: Bag["NavigatorID"] },
			keyof DefaultNavigatorOptions<
				Bag["ParamList"],
				Bag["NavigatorID"],
				Bag["State"],
				Bag["ScreenOptions"],
				Bag["EventMap"],
				Bag["NavigationList"][keyof Bag["ParamList"]]
			>
		>
	) => unknown;
	Screen: (props: { name: keyof Bag["ParamList"] }) => unknown;
}

export declare function createNavigator<
	ParamList extends Record<string, object | undefined>,
	NavigatorID extends string | undefined = undefined,
>(): TypedNavigator<{
	ParamList: ParamList;
	NavigatorID: NavigatorID;
	State: { routes: Array<{ name: string }> };
	ScreenOptions: { title?: string };
	EventMap: { focus?: () => void };
	NavigationList: { [K in keyof ParamList]: { route: K } };
	Navigator: (props: DefaultNavigatorOptions<ParamList, NavigatorID, { routes: Array<{ name: string }> }, { title?: string }, { focus?: () => void }, { route: keyof ParamList }>) => unknown;
}>;

export declare function useBag<Bag extends NavigatorBagBase>(nav: TypedNavigator<Bag>): Bag["ParamList"];
'
	mut files := []W34TestFile{}
	files << W34TestFile{
		name: 'nav_defs.ts'
		src:  shared_src
	}
	for i in 0 .. 4 {
		files << W34TestFile{
			name: 'screen_${i}.ts'
			src:  '
import { createNavigator, useBag } from "./nav_defs";
const Stack${i} = createNavigator<{ Home: undefined; Detail: { id: string } }>();
export const params${i} = useBag(Stack${i});
export const ok${i}: { Home: undefined; Detail: { id: string } } = params${i};
'
		}
	}
	for mode in [checker.CheckExecutionMode.single_threaded, .parallel, .fast] {
		res := w34_perf_check_files(files, w34_perf_strict_opts(), mode, 4)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
		assert res.stats.instantiations < 50000, 'unexpectedly high instantiations in ${mode}: ${res.stats.instantiations}'
	}
}

fn test_w34_lazy_builder_relation_and_instantiated_obj_props() {
	src := '
interface UnsetMarker { readonly __unset: unique symbol }
type Simplify<T> = { [K in keyof T]: T[K] } & {};
export interface Builder<TIn, TOut, TMeta> {
	readonly _def: { readonly input: TIn; readonly output: TOut; readonly meta: TMeta };
	input<NextIn>(schema: TOut extends UnsetMarker ? NextIn : { wrap: NextIn }): Builder<NextIn, TOut, TMeta>;
	output<NextOut>(schema: NextOut): Builder<TIn, NextOut, TMeta>;
	meta(meta: Simplify<TMeta>): Builder<TIn, TOut, TMeta>;
	m1(a: TIn): TOut;
	m2(a: TOut): TIn;
	m3(a: TMeta): TOut;
	m4(a: TIn, b: TOut): Builder<TIn, TOut, TMeta>;
	m5(a: TMeta): Builder<TIn, TOut, TMeta>;
	m6(): TIn;
	m7(): TOut;
	m8(): TMeta;
}
declare const bA: Builder<{ a: number }, { ok: true }, { role: "admin" }>;
declare const bB: Builder<{ a: string }, { ok: true }, { role: "admin" }>;
declare const bA2: Builder<{ a: number }, { ok: true }, { role: "admin" }>;

export const okBuilder: Builder<{ a: number }, { ok: true }, { role: "admin" }> = bA2;
export const badBuilder: Builder<{ a: string }, { ok: true }, { role: "admin" }> = bA;
export const badBuilderRev: Builder<{ a: number }, { ok: true }, { role: "admin" }> = bB;

declare function makeInstObj<T>(x: T): {
	readonly a: T;
	readonly b: number;
	readonly c: string;
	readonly d: boolean;
	getA(): T;
};
const instObj = makeInstObj({ k: "v" });
export const gotA: { k: string } = instObj.getA();
export const gotC: string = instObj.c;
export const badInstObj: { readonly a: { k: number }; readonly b: number; readonly c: string; readonly d: boolean; getA(): { k: number } } = instObj;

const raw = { kind: "a", val: 1 };
export const rawWide: { kind: string; val: number } | { kind: string; val: string } = raw;
export const rawLitBad: { kind: "a"; val: number } | { kind: "b"; val: string } = raw;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w34_perf_check_files([
			W34TestFile{
				name: 'w34_lazy_builder.ts'
				src:  src
			},
		], w34_perf_strict_opts(), mode, 2)
		assert res.diagnostics.len == 4, 'expected 4 TS2322 diagnostics in ${mode}, got ${res.diagnostics}'
		for d in res.diagnostics {
			assert d.code == 2322, 'expected TS2322, got ${d.code}'
		}
		assert res.stats.instantiations < 15000, 'unexpectedly high instantiations in ${mode}: ${res.stats.instantiations}'
	}
}
