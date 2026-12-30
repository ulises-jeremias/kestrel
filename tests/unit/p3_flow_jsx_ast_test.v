module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P3FileSpec {
	name string
	src  string
}

struct P3DiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn p3_check_files(files []P3FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn p3_diag_sigs(res checker.CheckResult) []P3DiagSig {
	mut out := []P3DiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P3DiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn p3_assert_parity(files []P3FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := p3_check_files(files, opts, .single_threaded, 1)
	res_fast := p3_check_files(files, opts, .fast, 4)
	st_sigs := p3_diag_sigs(res_st)
	fast_sigs := p3_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn p3_strict_opts(jsx_mode tsmod.JsxEmit) tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		target:                .es2022
		module:                .commonjs
		jsx:                   jsx_mode
	}
}

fn test_p3_flow_nested_labels_loops_and_jump_memo_parity() {
	mut b := []string{}
	b << 'export function nestedFlow(kind: number, x: string | number | null, y: string | null, flag: boolean): string {'
	b << '  if (x === null) return "";'
	b << '  let other = 0;'
	b << '  let acc = "";'
	b << '  switch (kind) {'
	for i in 0 .. 40 {
		b << '    case ${i}:'
		for j in 0 .. 6 {
			b << '      other += ${j};'
		}
		if i == 10 {
			b << '      if (typeof x === "string") {'
			b << '        acc += x.toUpperCase();'
			b << '      } else {'
			b << '        acc += x.toFixed(1);'
			b << '      }'
		} else if i == 25 {
			b << '      if (y !== null) {'
			b << '        acc += y.trim();'
			b << '      }'
			b << '      acc += typeof x === "number" ? x.toFixed(0) : x;'
		} else {
			b << '      if (flag) { other += 1; } else { other += 2; }'
		}
		b << '      break;'
	}
	b << '    default:'
	b << '      break;'
	b << '  }'
	// Loop back-edge with narrowing must NOT leak pre-loop or back-edge state via flow_state_entries
	b << '  let cur: string | number = "init";'
	b << '  for (let i = 0; i < 4; i++) {'
	b << '    if (typeof cur === "string") {'
	b << '      acc += cur.toUpperCase();'
	b << '      cur = i;'
	b << '    } else {'
	b << '      acc += cur.toFixed(0);'
	b << '      cur = "back";'
	b << '    }'
	b << '  }'
	// Repeated queries through the same narrowed branch after loop
	b << '  const r1: string | number = typeof x === "string" ? x.toLowerCase() : x.toFixed(2);'
	b << '  const r2: string | number = typeof x === "string" ? x.slice(1) : x + 1;'
	b << '  const bad: number = cur;'
	b << '  return acc + String(r1) + String(r2) + String(bad);'
	b << '}'
	src := b.join('\n')
	res := p3_assert_parity([P3FileSpec{
		name: 'flow_nested.ts'
		src:  src
	}], p3_strict_opts(.none_))
	assert res.diagnostics.len >= 1, 'expected TS2322 on bad = cur, got ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2322), 'expected code 2322, got ${res.diagnostics}'
}

fn test_p3_flow_closure_and_opaque_calls_sound() {
	src := '
declare function sideEffect(v: unknown): void;
declare function isStr(v: unknown): v is string;
export function closureAndCalls(x: string | number, y: boolean): string {
	let a = 0;
	sideEffect(y);
	a += 1;
	sideEffect(a);
	if (isStr(x)) {
		sideEffect(a);
		const f1 = () => x.toUpperCase();
		const f2 = () => x.toLowerCase();
		return f1() + f2();
	}
	sideEffect(x);
	const bad: string = x;
	return bad;
}
'
	res := p3_assert_parity([P3FileSpec{
		name: 'flow_closure_calls.ts'
		src:  src
	}], p3_strict_opts(.none_))
	assert res.diagnostics.len == 1 && res.diagnostics[0].code == 2322, 'got ${res.diagnostics}'
}

fn test_p3_jsx_shared_l2_memo_mt_parity_and_isolation() {
	global_jsx := '
declare namespace JSX {
	interface Element { readonly _tag: "el"; }
	interface IntrinsicAttributes { key?: string | number; }
	interface ElementChildrenAttribute { children: {}; }
	interface IntrinsicElements {
		div: { id?: string; title?: string; children?: unknown };
		span: { className?: string; count: number; children?: unknown };
	}
}
'
	defs := '
export interface CardProps {
	label: string;
	disabled?: boolean;
	onClick?: (id: number) => void;
}
export function Card(props: CardProps): JSX.Element {
	return null as any;
}
export function Badge(props: { text?: string }): JSX.Element {
	return null as any;
}
'
	mut files := [P3FileSpec{
		name: 'jsx_global.d.ts'
		src:  global_jsx
	}, P3FileSpec{
		name: 'jsx_defs.tsx'
		src:  defs
	}]
	for i in 0 .. 8 {
		files << P3FileSpec{
			name: 'jsx_use_${i}.tsx'
			src:  '
import { Card, Badge } from "./jsx_defs";
export function Page${i}() {
	return (
		<div id="p${i}" title="ok">
			<Card key="k${i}" label="hi" onClick={(n) => n.toFixed(0)} />
			<Badge />
			<span count={${i}} className="c" />
			<span count="bad" />
			<Card label={123} />
		</div>
	);
}
'
		}
	}
	res := p3_assert_parity(files, p3_strict_opts(.react_jsx))
	// Each of the 8 pages has 2 intentional TS2322 errors (span count="bad", Card label={123})
	assert res.diagnostics.len == 16, 'expected 16 diagnostics, got ${res.diagnostics.len}: ${res.diagnostics}'
	for d in res.diagnostics {
		assert d.code == 2322, 'unexpected code ${d.code}: ${d}'
	}

	// Sequential second run with different prop types verifies no cross-run L2 leakage
	defs2 := '
declare namespace JSX {
	interface Element { readonly _tag: "el"; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id: number };
	}
}
export function View() {
	return <div id={1} />;
}
export function BadView() {
	return <div id="nope" />;
}
'
	res2 := p3_assert_parity([P3FileSpec{
		name: 'jsx_iso.tsx'
		src:  defs2
	}], p3_strict_opts(.react_jsx))
	assert res2.diagnostics.len == 1 && res2.diagnostics[0].code == 2322, 'got ${res2.diagnostics}'
}

fn test_p3_ast_tree_init_and_freeze_integrity() {
	atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	for sz in [16, 64, 256, 768, 2048, 4800, 12000] {
		mut t := ast.AstTree{}
		lists := if sz >= 4800 { sz / 48 } else { 32 }
		ast.init_ast_tree_sized_into(mut t, sz, lists, lists * 2, 16, atoms)
		assert t.list_len(mem.nil_node_list_id) == 0
		assert t.list_len(mem.empty_node_list_id) == 0
		assert t.pool.words.len == mem.node_header_words
		assert t.next_id == 1
		mut f := ast.new_node_factory(&t, true)
		id := f.new_identifier_str('p3_ident_${sz}', 0, 10, ast.nf_none)
		assert t.identifier_text_view(id) == 'p3_ident_${sz}'
		t.freeze()
		assert t.is_frozen()
		assert t.identifier_text_view(id) == 'p3_ident_${sz}'
		t.free()
	}
}
