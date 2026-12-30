module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W3FileSpec {
	name string
	src  string
}

struct W3DiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn w3_check_files(files []W3FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w3_diag_sigs(res checker.CheckResult) []W3DiagSig {
	mut out := []W3DiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << W3DiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn w3_assert_parity(files []W3FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := w3_check_files(files, opts, .single_threaded, 1)
	res_fast := w3_check_files(files, opts, .fast, 4)
	st_sigs := w3_diag_sigs(res_st)
	fast_sigs := w3_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn w3_strict_jsx_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		target:                .es2022
		module:                .commonjs
		jsx:                   .react_jsx
	}
}

fn test_w3_pair_producer_consumer_generic_jsx() {
	src := '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: any };
	}
}
declare function Pair<T, U>(props: {
	produce: () => U;
	consume: (u: U, t: T) => void;
	tag: T;
}): JSX.Element;
declare function ObjPair<T, U>(props: {
	produce: () => { val: U };
	consume: (u: { val: U }, t: T) => void;
	tag: T;
}): JSX.Element;
declare function FnPair<T, U>(props: {
	produce: () => () => U;
	consume: (fn: () => U, t: T) => void;
	tag: T;
}): JSX.Element;
declare function SeededPair<T, U>(props: {
	seed: U;
	produce: () => U;
	consume: (u: U, t: T) => void;
	tag: T;
}): JSX.Element;
export function App() {
	// Zero-param arrow producer infers U = number before consume is checked
	const p = <Pair tag="k" produce={() => 7} consume={(u, t) => { const n: number = u + 1; const s: string = t; }} />;
	// Wrong consumer usage reports TS2322 with inferred number
	const pbad = <Pair tag="k" produce={() => 7} consume={(u) => { const s: string = u; }} />;
	// Function-expression zero-param producer
	const pf = <Pair tag="k" produce={function() { return 9; }} consume={(u, t) => { const n: number = u + 1; const s: string = t; }} />;
	// Producer returning object wrapping uninferred U
	const po = <ObjPair tag="x" produce={() => ({ val: 42 })} consume={(o, t) => { const n: number = o.val + 1; const s: string = t; }} />;
	// Producer returning single-signature callable wrapping uninferred U
	const pfn = <FnPair tag="y" produce={() => () => 5} consume={(f, t) => { const n: number = f() + 1; const s: string = t; }} />;
	// Internal diagnostic inside producer must NOT be swallowed
	const perr = <Pair tag="k" produce={() => { const bad: string = 1; return 7; }} consume={(u) => { const n: number = u + 1; }} />;
	// U already inferred from seed: producer error not suppressed and mismatch caught
	const ps = <SeededPair seed={10} tag="z" produce={() => 20} consume={(u, t) => { const n: number = u + 1; const s: string = t; }} />;
	const psbad = <SeededPair seed={10} tag="z" produce={() => "wrong"} consume={(u) => { const n: number = u + 1; }} />;
	return [p, pbad, pf, po, pfn, perr, ps, psbad];
}
'
	res := w3_assert_parity([
		W3FileSpec{
			name: 'pair.tsx'
			src:  src
		},
	], w3_strict_jsx_opts())
	// Expected 4 diagnostics: pbad ('7' -> 'string'), perr ('number' -> 'string'), psbad (both arrow return & prop assignability)
	assert res.diagnostics.len == 4, 'expected 4 diagnostics, got ${res.diagnostics.len}: ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322 && res.diagnostics[0].message.contains('7'), 'got ${res.diagnostics[0]}'
	assert res.diagnostics[1].code == 2322 && res.diagnostics[1].message.contains('number'), 'got ${res.diagnostics[1]}'
	assert res.diagnostics[2].code == 2322 && res.diagnostics[2].message.contains('wrong'), 'got ${res.diagnostics[2]}'
	assert res.diagnostics[3].code == 2322 && res.diagnostics[3].message.contains('wrong'), 'got ${res.diagnostics[3]}'
}

fn test_w3_jsx_library_managed_attributes_default_props() {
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

declare namespace JSX {
	interface Element { readonly _el: true; }
	interface ElementAttributesProperty { props: {}; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string };
	}
	type LibraryManagedAttributes<C, P> = C extends { defaultProps: infer D }
		? Defaultize<P, D>
		: P;
}
'
	app := '
interface SharedProps {
	label: string;
}
interface BtnProps {
	label: string;
	color: string;
	count: number;
}
class Btn {
	static defaultProps = { color: "red", count: 0 };
	props: BtnProps;
	constructor(props: BtnProps) { this.props = props; }
	render(): JSX.Element { return <div />; }
}
class CompWithDefault {
	static defaultProps = { label: "fallback" };
	props: SharedProps;
	constructor(props: SharedProps) { this.props = props; }
	render(): JSX.Element { return <div />; }
}
class CompWithoutDefault {
	props: SharedProps;
	constructor(props: SharedProps) { this.props = props; }
	render(): JSX.Element { return <div />; }
}
interface FCWithDefault<P> {
	(props: P): JSX.Element;
	defaultProps?: Partial<P>;
}
declare const DefaultedFC: ((props: BtnProps) => JSX.Element) & { defaultProps: { color: string; count: number } };
declare const PlainFC: (props: SharedProps) => JSX.Element;

export function App() {
	const ok1 = <Btn label="hi" />;
	const ok2 = <Btn label="hi" color="blue" count={2} />;
	const ok3 = <CompWithDefault />;
	const ok4 = <CompWithDefault />;
	const ok5 = <DefaultedFC label="fc" />;
	const bad1 = <Btn />;
	const bad2 = <Btn label="hi" color={42} />;
	const bad3 = <CompWithoutDefault />;
	const bad4 = <PlainFC />;
	return [ok1, ok2, ok3, ok4, ok5, bad1, bad2, bad3, bad4];
}
'
	res := w3_assert_parity([
		W3FileSpec{
			name: 'lma_defs.d.ts'
			src:  defs
		},
		W3FileSpec{
			name: 'lma_app.tsx'
			src:  app
		},
	], w3_strict_jsx_opts())
	// Expected 4 errors: bad1 (missing label), bad2 (color: 42), bad3 (missing label on CompWithoutDefault), bad4 (missing label on PlainFC)
	assert res.diagnostics.len == 4, 'expected 4 diagnostics, got ${res.diagnostics.len}: ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2322 && (it.message.contains('42') || it.message.contains('number')) && it.message.contains('string')), 'expected color=42 TS2322, got ${res.diagnostics}'
	missing_label := res.diagnostics.filter(it.message.contains('label') && it.code in [2741, 2322, 2739])
	assert missing_label.len == 3, 'expected 3 missing-label diagnostics (bad1, bad3, bad4), got ${res.diagnostics}'
}

fn test_w3_generic_jsx_single_pass_and_inst_sig_elision() {
	with_el := '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		span: { text?: string };
	}
}
declare function Select<T>(props: {
	items: readonly T[];
	onSelect: (item: T) => void;
	onBlur?: () => void;
	children?: (item: T) => string;
}): JSX.Element;
export function App() {
	const ok1 = <Select items={[1, 2, 3]} onSelect={(x) => { const n: number = x + 1; }} onBlur={() => {}}>{(v) => v.toFixed(0)}</Select>;
	const ok2 = <Select items={["a", "b"]} onSelect={(x) => { const s: string = x.toUpperCase(); }} onBlur={() => {}} />;
	const bad1 = <Select items={[1, 2]} onSelect={(x) => { const s: string = x; }} onBlur={() => {}} />;
	return [ok1, ok2, bad1];
}
'
	res1 := w3_assert_parity([
		W3FileSpec{
			name: 'sel.tsx'
			src:  with_el
		},
	], w3_strict_jsx_opts())
	assert res1.diagnostics.len == 1 && res1.diagnostics[0].code == 2322 && res1.diagnostics[0].message.contains('1 | 2'), 'got ${res1.diagnostics}'

	// Without JSX.Element: need_inst_sig == true, return type still inferred after producer mid pass
	no_el := '
declare function Pipe<T, U>(props: {
	tag: T;
	produce: () => U;
	consume: (u: U, t: T) => void;
}): { tag: T; out: U };
export function AppNoEl() {
	const ok: { tag: string; out: number } = <Pipe tag="k" produce={() => 7} consume={(u, t) => { const n: number = u + 1; const s: string = t; }} />;
	const bad: { tag: string; out: string } = <Pipe tag="k" produce={() => 7} consume={(u) => { const n: number = u + 1; }} />;
	return [ok, bad];
}
'
	mut no_el_opts := w3_strict_jsx_opts()
	no_el_opts.jsx = .preserve
	res2 := w3_assert_parity([
		W3FileSpec{
			name: 'pipe.tsx'
			src:  no_el
		},
	], no_el_opts)
	assert res2.diagnostics.len == 1 && res2.diagnostics[0].code == 2322, 'expected 1 TS2322, got ${res2.diagnostics}'
}

fn test_w3_custom_library_managed_attributes_preserved() {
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
declare const InjectedComp: ((props: { secret: string; label: string }) => JSX.Element) & { injected: true };
declare const NormalComp: (props: { secret: string; label: string }) => JSX.Element;
export function App() {
	const ok = <InjectedComp label="ok" />;
	const bad = <NormalComp label="missing-secret" />;
	return [ok, bad];
}
'
	res := w3_assert_parity([
		W3FileSpec{
			name: 'custom_lma.tsx'
			src:  custom
		},
	], w3_strict_jsx_opts())
	assert res.diagnostics.len == 1 && res.diagnostics[0].code == 2741 && res.diagnostics[0].message.contains('secret'), 'expected 1 TS2741 for NormalComp missing secret, got ${res.diagnostics}'
}
