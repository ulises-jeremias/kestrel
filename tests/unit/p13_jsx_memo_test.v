module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P13FileSpec {
	name string
	src  string
}

struct P13DiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn p13_check_files(files []P13FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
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
	atoms.free()
	return res
}

fn p13_diag_sigs(res checker.CheckResult) []P13DiagSig {
	mut out := []P13DiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P13DiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn p13_assert_parity(files []P13FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := p13_check_files(files, opts, .single_threaded, 1)
	res_fast := p13_check_files(files, opts, .fast, 4)
	st_sigs := p13_diag_sigs(res_st)
	fast_sigs := p13_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn p13_strict_jsx_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		check_js:              .ts_true
		target:                .es2022
		module:                .commonjs
		jsx:                   .react_jsx
	}
}

fn test_p13_react18_wrapper_lma_and_default_props_memo() {
	defs := '
type Exclude<T, U> = T extends U ? never : T;
type Extract<T, U> = T extends U ? T : never;
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
type Partial<T> = { [P in keyof T]?: T[P]; };
type Defaultize<P, D> = P extends any
	? string extends keyof P
		? P
		: Pick<P, Exclude<keyof P, keyof D>>
			& Partial<Pick<P, Extract<keyof P, keyof D>>>
			& Partial<Pick<D, Exclude<keyof D, keyof P>>>
	: never;
type ReactManagedAttributes<C, P> = C extends { defaultProps: infer D }
	? Defaultize<P, D>
	: P;
type GlobalJSXLibraryManagedAttributes<C, P> = ReactManagedAttributes<C, P>;

declare namespace JSX {
	interface Element { readonly _el: true; }
	interface ElementAttributesProperty { props: {}; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: any };
	}
	type LibraryManagedAttributes<C, P> = GlobalJSXLibraryManagedAttributes<C, P>;
}
'
	app := '
interface CardProps {
	title: string;
	tone: string;
	elevation: number;
}
class Card {
	static defaultProps = { tone: "neutral", elevation: 1 };
	props: CardProps;
	constructor(props: CardProps) { this.props = props; }
	render(): JSX.Element { return <div />; }
}
declare const PlainCard: (props: CardProps) => JSX.Element;
declare function GenCard<T>(props: { value: T; label: string }): JSX.Element;
export function App() {
	// Exercise repeated evaluations so ManagedMemo settles and serves hits.
	const a1 = <Card title="one" />;
	const a2 = <Card title="two" />;
	const a3 = <Card title="three" tone="accent" elevation={2} />;
	const g1 = <GenCard value={1} label="a" />;
	const g2 = <GenCard value="x" label="b" />;
	const bad1 = <Card />;
	const bad2 = <Card title="x" elevation="high" />;
	const bad3 = <PlainCard title="missing-tone-elevation" />;
	const bad4 = <GenCard value={1} />;
	return [a1, a2, a3, g1, g2, bad1, bad2, bad3, bad4];
}
'
	res := p13_assert_parity([
		P13FileSpec{
			name: 'r18_defs.d.ts'
			src:  defs
		},
		P13FileSpec{
			name: 'r18_app.tsx'
			src:  app
		},
	], p13_strict_jsx_opts())
	assert res.diagnostics.len == 4, 'expected 4 errors, got ${res.diagnostics.len}: ${res.diagnostics.map(it.message)}'
	assert res.diagnostics.any(it.code == 2741 && it.message.contains('title')), 'got ${res.diagnostics.map(it.message)}'
	assert res.diagnostics.any(it.code == 2322 && it.message.contains('string') && it.message.contains('number')), 'got ${res.diagnostics.map(it.message)}'
	assert res.diagnostics.any(it.code in [2739, 2741] && it.message.contains('tone')), 'got ${res.diagnostics.map(it.message)}'
	assert res.diagnostics.any(it.code == 2741 && it.message.contains('label')), 'got ${res.diagnostics.map(it.message)}'
}

fn test_p13_react19_exotic_lma_wrapper() {
	defs := '
type Exclude<T, U> = T extends U ? never : T;
type Extract<T, U> = T extends U ? T : never;
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
type Partial<T> = { [P in keyof T]?: T[P]; };
type Defaultize<P, D> = P extends any
	? Pick<P, Exclude<keyof P, keyof D>>
		& Partial<Pick<P, Extract<keyof P, keyof D>>>
		& Partial<Pick<D, Exclude<keyof D, keyof P>>>
	: never;
type ReactManagedAttributes<C, P> = C extends { defaultProps: infer D }
	? Defaultize<P, D>
	: P;
declare namespace React {
	interface ReactElement { readonly _el: true; }
	interface ExoticComponent<P = {}> {
		(props: P): ReactElement;
		readonly $$typeof: symbol;
	}
	interface MemoExoticComponent<T extends (props: any) => ReactElement> extends ExoticComponent<T extends (props: infer P) => any ? P : any> {
		readonly type: T;
	}
	interface LazyExoticComponent<T extends (props: any) => ReactElement> extends ExoticComponent<T extends (props: infer P) => any ? P : any> {
		readonly _result: T;
	}
	namespace JSX {
		type Element = ReactElement;
		type LibraryManagedAttributes<C, P> = C extends
			MemoExoticComponent<infer T> | LazyExoticComponent<infer T>
			? ReactManagedAttributes<T, P>
			: ReactManagedAttributes<C, P>;
	}
}
declare namespace JSX {
	interface Element extends React.ReactElement {}
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		span: { text?: string };
	}
	type LibraryManagedAttributes<C, P> = React.JSX.LibraryManagedAttributes<C, P>;
}
'
	app := '
interface BadgeProps {
	text: string;
	color: string;
}
declare const InnerBadge: ((props: BadgeProps) => JSX.Element) & { defaultProps: { color: string } };
declare const MemoBadge: React.MemoExoticComponent<typeof InnerBadge>;
declare const PlainFn: (props: BadgeProps) => JSX.Element;
export function View() {
	const ok1 = <MemoBadge text="a" />;
	const ok2 = <MemoBadge text="b" />;
	const ok3 = <MemoBadge text="c" color="green" />;
	const bad1 = <MemoBadge />;
	const bad2 = <PlainFn text="missing-color" />;
	return [ok1, ok2, ok3, bad1, bad2];
}
'
	res := p13_assert_parity([
		P13FileSpec{
			name: 'r19_defs.d.ts'
			src:  defs
		},
		P13FileSpec{
			name: 'r19_app.tsx'
			src:  app
		},
	], p13_strict_jsx_opts())
	assert res.diagnostics.len == 2, 'expected 2 errors, got ${res.diagnostics.len}: ${res.diagnostics.map(it.message)}'
	assert res.diagnostics.any(it.code == 2741 && it.message.contains('text')), 'got ${res.diagnostics.map(it.message)}'
	assert res.diagnostics.any(it.code == 2741 && it.message.contains('color')), 'got ${res.diagnostics.map(it.message)}'
}

fn test_p13_custom_lma_generic_and_optional_guard() {
	custom := '
type Exclude<T, U> = T extends U ? never : T;
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	type LibraryManagedAttributes<C, P> = C extends { injected: true }
		? Pick<P, Exclude<keyof P, "secret">>
		: P;
}
declare const InjectedGen: (<T>(props: { secret: string; value: T }) => JSX.Element) & { injected: true };
declare function NormalGen<T>(props: { secret: string; value: T }): JSX.Element;
export function App() {
	const ok1 = <InjectedGen value={1} />;
	const ok2 = <InjectedGen value={2} />;
	const ok3 = <InjectedGen value="str" />;
	const bad1 = <NormalGen value={1} />;
	return [ok1, ok2, ok3, bad1];
}
'
	res_custom := p13_assert_parity([
		P13FileSpec{
			name: 'custom_gen.tsx'
			src:  custom
		},
	], p13_strict_jsx_opts())
	assert res_custom.diagnostics.len == 1 && res_custom.diagnostics[0].code == 2741
		&& res_custom.diagnostics[0].message.contains('secret'), 'got ${res_custom.diagnostics}'

	// Optional defaultProps? must NOT be misclassified as standard React identity.
	opt_custom := '
type Exclude<T, U> = T extends U ? never : T;
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	type LibraryManagedAttributes<C, P> = C extends { defaultProps?: any }
		? Pick<P, Exclude<keyof P, "auto">>
		: P;
}
declare function Widget(props: { auto: string; label: string }): JSX.Element;
export function AppOpt() {
	const ok1 = <Widget label="a" />;
	const ok2 = <Widget label="b" />;
	return [ok1, ok2];
}
'
	res_opt := p13_assert_parity([
		P13FileSpec{
			name: 'opt_custom.tsx'
			src:  opt_custom
		},
	], p13_strict_jsx_opts())
	assert res_opt.diagnostics.len == 0, 'expected 0 errors for optional-guard custom LMA, got ${res_opt.diagnostics}'
}

fn test_p13_managed_memo_namespace_and_is_js_isolation_parallel() {
	jsx_global := '
type Exclude<T, U> = T extends U ? never : T;
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: any };
	}
	type LibraryManagedAttributes<C, P> = C extends { injectA: true }
		? Pick<P, Exclude<keyof P, "token">>
		: P;
}
'
	defs := '
export interface SharedCompProps {
	token: string;
	label: string;
}
export declare const SharedComp: ((props: SharedCompProps) => JSX.Element) & { injectA: true };
export declare const PlainSharedComp: (props: SharedCompProps) => JSX.Element;
'
	mut files := [
		P13FileSpec{
			name: 'jsx_global.d.ts'
			src:  jsx_global
		},
		P13FileSpec{
			name: 'shared_defs.d.ts'
			src:  defs
		},
	]
	// Mix .tsx (is_js = false) and .jsx (is_js = true) files using the same components concurrently.
	for i in 0 .. 4 {
		files << P13FileSpec{
			name: 'ts_page_${i}.tsx'
			src:  '
import { SharedComp, PlainSharedComp } from "./shared_defs";
export function TsPage${i}() {
	return (
		<div>
			<SharedComp label="ok-${i}" />
			<SharedComp label="ok2-${i}" />
			<PlainSharedComp label="missing-token-${i}" />
		</div>
	);
}
'
		}
		files << P13FileSpec{
			name: 'js_page_${i}.jsx'
			src:  '
import { SharedComp, PlainSharedComp } from "./shared_defs";
export function JsPage${i}() {
	return (
		<div>
			<SharedComp label="ok-${i}" />
			<SharedComp label="ok2-${i}" />
			<PlainSharedComp label="missing-token-${i}" />
		</div>
	);
}
'
		}
	}
	res := p13_assert_parity(files, p13_strict_jsx_opts())
	assert res.diagnostics.len == 8, 'expected 8 missing-token errors (4 tsx + 4 jsx), got ${res.diagnostics.len}: ${res.diagnostics.map(it.message)}'
	for d in res.diagnostics {
		assert d.code == 2741 && d.message.contains('token'), 'unexpected diag: ${d.code} ${d.message}'
	}

	// Verify two separate JSX namespaces (factory A vs factory B) do not collide in L2 0x15.
	ns_file := '
type Exclude<T, U> = T extends U ? never : T;
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
export declare namespace FactoryA {
	namespace JSX {
		interface Element { readonly _a: true; }
		type LibraryManagedAttributes<C, P> = Pick<P, Exclude<keyof P, "hiddenA">>;
	}
}
export declare namespace FactoryB {
	namespace JSX {
		interface Element { readonly _b: true; }
		type LibraryManagedAttributes<C, P> = Pick<P, Exclude<keyof P, "hiddenB">>;
	}
}
export declare function BothComp(props: { hiddenA: string; hiddenB: string; label: string }): any;
'
	mut opts_a := p13_strict_jsx_opts()
	opts_a.jsx = .react
	opts_a.jsx_factory = 'FactoryA.h'
	res_a := p13_assert_parity([
		P13FileSpec{
			name: 'ns_defs.ts'
			src:  ns_file
		},
		P13FileSpec{
			name: 'use_a.tsx'
			src:  '
import { FactoryA, BothComp } from "./ns_defs";
export const elA1 = <BothComp hiddenB="b" label="ok" />;
export const elA2 = <BothComp hiddenB="b" label="ok" />;
export const badA = <BothComp hiddenA="a" label="missing-b" />;
'
		},
	], opts_a)
	assert res_a.diagnostics.len == 1 && res_a.diagnostics[0].message.contains('hiddenB'), 'got ${res_a.diagnostics}'

	mut opts_b := p13_strict_jsx_opts()
	opts_b.jsx = .react
	opts_b.jsx_factory = 'FactoryB.h'
	res_b := p13_assert_parity([
		P13FileSpec{
			name: 'ns_defs.ts'
			src:  ns_file
		},
		P13FileSpec{
			name: 'use_b.tsx'
			src:  '
import { FactoryB, BothComp } from "./ns_defs";
export const elB1 = <BothComp hiddenA="a" label="ok" />;
export const elB2 = <BothComp hiddenA="a" label="ok" />;
export const badB = <BothComp hiddenB="b" label="missing-a" />;
'
		},
	], opts_b)
	assert res_b.diagnostics.len == 1 && res_b.diagnostics[0].message.contains('hiddenA'), 'got ${res_b.diagnostics}'
}
