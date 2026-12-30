module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P9FileSpec {
	name string
	src  string
}

struct P9DiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn p9_check_files(files []P9FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn p9_diag_sigs(res checker.CheckResult) []P9DiagSig {
	mut out := []P9DiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P9DiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn p9_assert_parity(files []P9FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := p9_check_files(files, opts, .single_threaded, 1)
	res_fast := p9_check_files(files, opts, .fast, 4)
	st_sigs := p9_diag_sigs(res_st)
	fast_sigs := p9_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn p9_strict_jsx_opts(exact_opt bool) tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		strict_null_checks:            .ts_true
		no_implicit_any:               .ts_true
		strict_function_types:         .ts_true
		exact_optional_property_types: if exact_opt { .ts_true } else { .ts_false }
		target:                        .es2022
		module:                        .commonjs
		jsx:                           .react_jsx
	}
}

fn test_p9_jsx_attr_accept_primitive_widening_and_sound_rejects() {
	jsx_global := '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	interface ElementChildrenAttribute { children: {}; }
	interface IntrinsicElements {
		div: {
			id?: string;
			className?: string;
			tabIndex?: number;
			hidden?: boolean;
			variant?: "a" | "b";
			brand?: string & { readonly __brand: "id" };
			children?: any;
		};
		span: {
			label: string;
			count?: number;
			flag?: boolean;
			ratio?: 1 | 2;
			children?: any;
		};
	}
}
'
	defs := '
export enum StrEnum { A = "a", B = "b" }
export enum NumEnum { Zero = 0, One = 1 }
export function GenList<T>(props: { items: readonly T[]; className?: string; tag?: "x" | "y" }): JSX.Element {
	return null as any;
}
'
	mut files := [
		P9FileSpec{
			name: 'jsx_global.d.ts'
			src:  jsx_global
		},
		P9FileSpec{
			name: 'defs.tsx'
			src:  defs
		},
	]
	// Hammer L1 attr_accept and shared L2 (0x14/0x15) concurrently across 8 files with distinct literals.
	for i in 0 .. 8 {
		files << P9FileSpec{
			name: 'page_${i}.tsx'
			src:  '
import { GenList, StrEnum, NumEnum } from "./defs";
export function Page${i}(s: string, n: number, b: boolean) {
	const se: StrEnum = StrEnum.A;
	const ne: NumEnum = NumEnum.Zero;
	return (
		<div id="id-${i}" className="flex items-center gap-${i} p-${i + 1}" tabIndex={${i}} hidden={${if i % 2 == 0 {
				'true'
			} else {
				'false'
			}}}>
			<div className={s} tabIndex={n} hidden={b} variant={"a"} />
			<div variant="bad-${i}" />
			<div brand="unbranded-${i}" />
			<span label="ok-${i}" count={${i + 10}} flag={true} ratio={1} />
			<span label={se} count={ne} />
			<span label="ok" ratio={3} />
			<span count={1} />
			<span label="ok" unknownProp={123} />
			<GenList key="g-${i}" items={[${i}, ${i + 1}]} className="gen-${i}" tag={"x"} />
			<GenList items={["a", "b"]} tag={"z"} />
		</div>
	);
}
'
		}
	}
	res := p9_assert_parity(files, p9_strict_jsx_opts(false))
	// Per page errors:
	// 1. variant="bad-i" -> TS2322
	// 2. brand="unbranded-i" -> TS2322
	// 3. ratio={3} -> TS2322
	// 4. <span count={1} /> missing label -> TS2741
	// 5. unknownProp={123} -> TS2353
	// 6. <GenList tag={"z"} /> -> TS2322
	assert res.diagnostics.len == 48, 'expected 48 diagnostics (6 per page x 8), got ${res.diagnostics.len}: ${res.diagnostics.map(it.code)}'
	mut c2322 := 0
	mut c2741 := 0
	mut c2353 := 0
	for d in res.diagnostics {
		match d.code {
			2322 { c2322++ }
			2741 { c2741++ }
			2353 { c2353++ }
			else { assert false, 'unexpected diagnostic ${d.code}: ${d.message}' }
		}
	}
	assert c2322 == 32 && c2741 == 8 && c2353 == 8, 'unexpected counts 2322=${c2322} 2741=${c2741} 2353=${c2353}'

	// Also verify exactOptionalPropertyTypes keeps string literal passing while rejecting undefined.
	exact_files := [
		P9FileSpec{
			name: 'jsx_global.d.ts'
			src:  jsx_global
		},
		P9FileSpec{
			name: 'exact.tsx'
			src:  '
export function ExactView() {
	const u: undefined = undefined;
	return (
		<div>
			<div className="exact-ok" tabIndex={0} hidden={false} />
			<div className={u} />
		</div>
	);
}
'
		},
	]
	res_exact := p9_assert_parity(exact_files, p9_strict_jsx_opts(true))
	assert res_exact.diagnostics.len == 1, 'expected 1 exactOptionalPropertyTypes error, got ${res_exact.diagnostics}'
	assert res_exact.diagnostics[0].code in [2322, 2375], 'unexpected code ${res_exact.diagnostics[0].code}: ${res_exact.diagnostics[0].message}'
}

fn test_p9_jsx_l2_merged_does_not_clobber_managed_meta_and_isolates_runs() {
	global_a := '
declare namespace JSX {
	interface Element { readonly _el: "a"; }
	interface IntrinsicAttributes { key?: string | number; }
	interface ElementChildrenAttribute { children: {}; }
	interface IntrinsicElements {
		div: { id?: string; className?: string; children?: string | number | Element | Array<string | number | Element> };
	}
}
'
	app_a := '
export function GenFirst<T>(props: { value: T; id?: string }): JSX.Element { return null as any; }
export function DirectAfter(props: { value: number; id?: string }): JSX.Element { return null as any; }
export function Use() {
	return (
		<div>
			<GenFirst key="k1" value={1} id="a" />
			<DirectAfter key="k2" value={2} id="b" />
			<DirectAfter key="k3" value="bad" id="c" />
			<div id="x">{"a"}{"b"}{"c"}</div>
		</div>
	);
}
'
	res_a := p9_assert_parity([
		P9FileSpec{
			name: 'ga.d.ts'
			src:  global_a
		},
		P9FileSpec{
			name: 'app_a.tsx'
			src:  app_a
		},
	], p9_strict_jsx_opts(false))
	assert res_a.diagnostics.len == 1 && res_a.diagnostics[0].code == 2322, 'got ${res_a.diagnostics}'

	// Second run with incompatible IntrinsicElements verifies zero cross-run L2 leakage.
	global_b := '
declare namespace JSX {
	interface Element { readonly _el: "b"; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id: number };
	}
}
export function RunB() {
	return (
		<div>
			<div id={42} />
			<div id="wrong" />
		</div>
	);
}
'
	res_b := p9_assert_parity([
		P9FileSpec{
			name: 'gb.tsx'
			src:  global_b
		},
	], p9_strict_jsx_opts(false))
	assert res_b.diagnostics.len >= 1 && res_b.diagnostics.any(it.code == 2322), 'got ${res_b.diagnostics}'
}

fn test_p9_generic_jsx_inst_sig_elision_and_fallback() {
	// Case 1: JSX.Element defined -> need_inst_sig == false (instantiate_type only).
	with_el := '
declare namespace JSX {
	interface Element { readonly _tag: "react"; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: any };
	}
}
declare function Select<T>(props: {
	items: readonly T[];
	onSelect: (item: T) => void;
	render?: (item: T) => string;
}): JSX.Element;
declare function Pair<T, U>(props: {
	produce: () => U;
	consume: (u: U, t: T) => void;
	tag: T;
}): JSX.Element;
export function App() {
	const a = <Select key="s1" items={[1, 2, 3]} onSelect={(x) => { const n: number = x + 1; }} render={(x) => x.toFixed(0)} />;
	const bad = <Select items={[1, 2]} onSelect={(x) => { const s: string = x; }} />;
	const p = <Pair tag="k" produce={() => 7} consume={(u, t) => { const n: number = u + 1; const s: string = t; }} />;
	const pbad = <Pair tag="k" produce={() => 7} consume={(u) => { const s: string = u; }} />;
	return [a, bad, p, pbad];
}
'
	res_with_el := p9_assert_parity([
		P9FileSpec{
			name: 'with_el.tsx'
			src:  with_el
		},
	], p9_strict_jsx_opts(false))
	// Select bad -> TS2322 ('1 | 2' -> 'string'); Pair currently matches pre-existing
	// Kestrel behavior (u inferred as unknown in both p and pbad -> TS2365, TS2322).
	assert res_with_el.diagnostics.len == 3, 'expected 3 errors, got ${res_with_el.diagnostics}'
	assert res_with_el.diagnostics[0].code == 2322 && res_with_el.diagnostics[0].message.contains('1 | 2'), 'got ${res_with_el.diagnostics[0]}'
	assert res_with_el.diagnostics[1].code == 2365, 'got ${res_with_el.diagnostics[1]}'
	assert res_with_el.diagnostics[2].code == 2322, 'got ${res_with_el.diagnostics[2]}'

	// Case 2: No JSX.Element -> need_inst_sig == true (return type inferred from inst_sig).
	no_el := '
declare function MakeBox<T>(props: { value: T }): { wrapped: T };
export function AppNoEl() {
	const ok: { wrapped: number } = <MakeBox value={42} />;
	const bad: { wrapped: string } = <MakeBox value={42} />;
	return [ok, bad];
}
'
	mut no_el_opts := p9_strict_jsx_opts(false)
	no_el_opts.jsx = .preserve
	res_no_el := p9_assert_parity([
		P9FileSpec{
			name: 'no_el.tsx'
			src:  no_el
		},
	], no_el_opts)
	assert res_no_el.diagnostics.len == 1 && res_no_el.diagnostics[0].code == 2322, 'expected 1 TS2322, got ${res_no_el.diagnostics}'
}
