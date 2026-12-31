module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P14FileSpec {
	name string
	src  string
}

struct P14DiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn p14_check_files(files []P14FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn p14_diag_sigs(res checker.CheckResult) []P14DiagSig {
	mut out := []P14DiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P14DiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn p14_assert_parity(files []P14FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := p14_check_files(files, opts, .single_threaded, 1)
	res_fast := p14_check_files(files, opts, .fast, 4)
	st_sigs := p14_diag_sigs(res_st)
	fast_sigs := p14_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn p14_strict_jsx_opts() tsmod.CompilerOptions {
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

fn test_p14_union_polymorphic_zero_cand_and_memo() {
	jsx_global := '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: any };
		span: { id?: string; children?: any };
	}
}
'
	defs := '
export interface FlexProps<T extends "div" | "a" | "button" = "div"> {
	as?: T;
	gap?: string;
	direction?: "row" | "column";
	href?: T extends "a" ? string : never;
	children?: any;
}
export interface FlexRenderProps<T extends "div" | "a" | "button" = "div"> {
	as?: T;
	gap?: string;
	direction?: "row" | "column";
	render?: (tag: T) => JSX.Element;
}
export declare function Flex<T extends "div" | "a" | "button" = "div">(
	props: FlexProps<T> | FlexRenderProps<T>
): JSX.Element;
'
	mut files := [
		P14FileSpec{
			name: 'jsx_global.d.ts'
			src:  jsx_global
		},
		P14FileSpec{
			name: 'flex_defs.d.ts'
			src:  defs
		},
	]
	for i in 0 .. 8 {
		files << P14FileSpec{
			name: 'page_${i}.tsx'
			src:  '
import { Flex } from "./flex_defs";
export function Page${i}() {
	const ok1 = <Flex gap="g-${i}" direction="row" />;
	const ok2 = <Flex gap="h-${i}" direction="column"><span>hi</span></Flex>;
	const ok3 = <Flex as="a" gap="g-${i}" href="https://example.com/${i}" />;
	const ok4 = <Flex as="button" render={(tag) => { const b: "button" = tag; return <div />; }} />;
	const bad1 = <Flex gap={${i}} direction="row" />;
	const bad2 = <Flex as="a" render={(tag) => { const d: "div" = tag; return <div />; }} />;
	const bad3 = <Flex unknownProp="x-${i}" />;
	return [ok1, ok2, ok3, ok4, bad1, bad2, bad3];
}
'
		}
	}
	res := p14_assert_parity(files, p14_strict_jsx_opts())
	assert res.diagnostics.len == 24, 'expected 24 diagnostics (3 per page x 8), got ${res.diagnostics.len}: ${res.diagnostics.map('${it.code}:${it.message}')}'
	for d in res.diagnostics {
		assert d.code == 2322, 'unexpected code ${d.code}: ${d.message}'
	}
}

fn test_p14_direct_projection_intersection_and_deferred() {
	jsx_global := '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: any };
	}
}
'
	defs := '
export interface Handle<T> { readonly _payload: T; }
export declare function Tooltip<Payload = unknown>(props: {
	open?: boolean;
	label?: string;
	handle?: Handle<Payload>;
	onOpen?: (p: Payload) => void;
	children?: any;
}): JSX.Element;
export declare function DualIsect<T>(
	props: { value: T; label: string } & { check: (v: T) => void; extra?: string }
): JSX.Element;
export declare function Producer<T>(props: {
	id: string;
	make: () => T;
	use: (v: T) => void;
}): JSX.Element;
export declare function ChildRender<T>(props: {
	item: T;
	label?: string;
	children: (v: T) => JSX.Element;
}): JSX.Element;
export declare function ReqBox<T>(props: {
	title: string;
	data: T;
	onPick: (v: T) => void;
}): JSX.Element;
'
	app := '
import { Handle, Tooltip, DualIsect, Producer, ChildRender, ReqBox } from "./defs";
declare const numHandle: Handle<number>;
declare const strHandle: Handle<string>;
export function View() {
	// Zero-candidate repeated calls with distinct literals
	const z1 = <Tooltip open={true} label="a" />;
	const z2 = <Tooltip open={false} label="b" />;
	// Projected memo hits across calls with differing non-tp props
	const p1 = <Tooltip open={true} label="one" handle={numHandle} onOpen={(x) => { const n: number = x + 1; }} />;
	const p2 = <Tooltip open={false} label="two" handle={numHandle} onOpen={(x) => { const n: number = x + 2; }} />;
	const pbad = <Tooltip handle={strHandle} onOpen={(x) => { const n: number = x + 1; }} />;
	// Intersection direct projection
	const iok = <DualIsect value={42} label="ok" extra="a" check={(v) => { const n: number = v + 1; }} />;
	const ibad = <DualIsect value="str" label="bad" extra="b" check={(v) => { const n: number = v; }} />;
	// Deferred producer + consumer starting from zero candidates in pass 1
	const pr_ok = <Producer id="1" make={() => 7} use={(v) => { const n: number = v + 1; }} />;
	const pr_bad = <Producer id="2" make={() => "oops"} use={(v) => { const n: number = v; }} />;
	// Deferred child render function
	const ch_ok = <ChildRender item={10} label="a">{(v) => { const n: number = v + 1; return <div />; }}</ChildRender>;
	const ch_bad = <ChildRender item="no" label="b">{(v) => { const n: number = v; return <div />; }}</ChildRender>;
	// Missing required prop falls back cleanly to assignability error
	const req_bad = <ReqBox data={1} onPick={(v) => {}} />;
	// Excess property caught via check_jsx_attrs_direct
	const exc_bad = <Tooltip open={true} bogus={1} />;
	return [z1, z2, p1, p2, pbad, iok, ibad, pr_ok, pr_bad, ch_ok, ch_bad, req_bad, exc_bad];
}
'
	res := p14_assert_parity([
		P14FileSpec{
			name: 'jsx_global.d.ts'
			src:  jsx_global
		},
		P14FileSpec{
			name: 'defs.d.ts'
			src:  defs
		},
		P14FileSpec{
			name: 'app.tsx'
			src:  app
		},
	], p14_strict_jsx_opts())
	// pbad (TS2365/TS2322), ibad (TS2322), pr_bad (TS2322), ch_bad (TS2322), req_bad (TS2741), exc_bad (TS2353)
	assert res.diagnostics.len >= 6, 'expected at least 6 diagnostics, got ${res.diagnostics.len}: ${res.diagnostics.map('${it.code}:${it.message}')}'
	assert res.diagnostics.any(it.code == 2741 && it.message.contains('title')), 'expected TS2741 title, got ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2353 && it.message.contains('bogus')), 'expected TS2353 bogus, got ${res.diagnostics}'
}

fn test_p14_discriminated_union_unit_prop_and_duplicate_attrs() {
	src := '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
}
declare function Discrim<T>(
	props: ({ kind: "num"; value: T; onVal: (v: T) => void } | { kind: "str"; value: T; onVal: (v: T) => void })
): JSX.Element;
declare function Pair<T>(props: { a: T; b: (x: T) => void; note?: string }): JSX.Element;
export function App() {
	const ok1 = <Discrim kind="num" value={1} onVal={(v) => { const n: number = v + 1; }} />;
	const ok2 = <Discrim kind="str" value="x" onVal={(v) => { const s: string = v.toUpperCase(); }} />;
	const bad1 = <Discrim kind="str" value="x" onVal={(v) => { const n: number = v; }} />;
	// Same component with non-tp note variations
	const ok3 = <Pair a={10} note="n1" b={(x) => { const n: number = x + 1; }} />;
	const ok4 = <Pair a={20} note="n2" b={(x) => { const n: number = x + 2; }} />;
	const bad2 = <Pair a="bad" note="n3" b={(x) => { const n: number = x; }} />;
	return [ok1, ok2, bad1, ok3, ok4, bad2];
}
'
	res := p14_assert_parity([
		P14FileSpec{
			name: 'discrim.tsx'
			src:  src
		},
	], p14_strict_jsx_opts())
	assert res.diagnostics.len == 2, 'expected 2 diagnostics, got ${res.diagnostics.len}: ${res.diagnostics.map('${it.code}:${it.message}')}'
	assert res.diagnostics[0].code == 2322 && res.diagnostics[1].code == 2322
}
