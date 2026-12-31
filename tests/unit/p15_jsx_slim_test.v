module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P15FileSpec {
	name string
	src  string
}

struct P15DiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn p15_strict_jsx_opts() tsmod.CompilerOptions {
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

fn p15_build_program(files []P15FileSpec, opts tsmod.CompilerOptions) (&mem.AtomTable, []&ast.SourceFileData, []&binder.BoundFile, &checker.ProgramEnv) {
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
	env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	return atoms, sfs, bfs, env
}

fn p15_free_program(atoms &mem.AtomTable, sfs []&ast.SourceFileData, bfs []&binder.BoundFile, env &checker.ProgramEnv) {
	mut menv := unsafe { env }
	menv.free()
	for bf_ptr in bfs {
		mut mbf := unsafe { bf_ptr }
		mbf.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		mut msf := unsafe { sf_ptr }
		msf.free()
		unsafe {
			free(sf_ptr)
		}
	}
	mut matoms := unsafe { atoms }
	matoms.free()
}

fn p15_check_files(files []P15FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms, sfs, bfs, env := p15_build_program(files, opts)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	p15_free_program(atoms, sfs, bfs, env)
	return res
}

fn p15_diag_sigs(res checker.CheckResult) []P15DiagSig {
	mut out := []P15DiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P15DiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn p15_assert_parity(files []P15FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := p15_check_files(files, opts, .single_threaded, 1)
	res_fast := p15_check_files(files, opts, .fast, 4)
	st_sigs := p15_diag_sigs(res_st)
	fast_sigs := p15_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn test_p15_jsx_managed_memo_size_budgets() {
	jm_sz := int(sizeof(checker.JsxManagedMemo))
	gm_sz := int(sizeof(checker.JsxGenericInferMemo))
	// Must stay well under old 591,888 B (578 KiB) monolithic JsxManagedMemo:
	// JsxManagedMemo = 413,704 B (404 KiB, -174 KiB / -30.1%), lazy JsxGenericInferMemo = 36,368 B (35.5 KiB, 4.0x smaller).
	assert jm_sz <= 417792, 'JsxManagedMemo grew past 408 KiB budget: ${jm_sz} bytes'
	assert gm_sz <= 40960, 'JsxGenericInferMemo grew past 40 KiB budget: ${gm_sz} bytes'
	assert jm_sz + gm_sz <= 454656, 'combined JsxManagedMemo+JsxGenericInferMemo exceeded 444 KiB: ${jm_sz + gm_sz} bytes'
}

fn test_p15_generic_infer_memo_lazy_allocation_and_free() {
	checker.free_jsx_managed_memo(unsafe { nil })
	files := [
		P15FileSpec{
			name: 'jsx_global.d.ts'
			src:  '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface ElementAttributesProperty { props: {}; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: any };
		span: { title?: string; children?: any };
	}
}
'
		},
		P15FileSpec{
			name: 'nongeneric.tsx'
			src:  '
function Card(props: { heading: string; count?: number; children?: any }): JSX.Element {
	return <div id={props.heading}><span>{props.children}</span></div>;
}
class Box {
	props!: { label: string };
	render(): JSX.Element { return <div id={this.props.label} />; }
}
export function RenderNonGeneric() {
	return <Card heading="ok" count={3}><Box label="b" /></Card>;
}
'
		},
		P15FileSpec{
			name: 'generic.tsx'
			src:  '
declare function Picker<T>(props: { value: T; onPick: (v: T) => void; note?: string }): JSX.Element;
export function RenderGeneric() {
	return <Picker value={42} note="n" onPick={(v) => { const n: number = v + 1; }} />;
}
'
		},
	]
	opts := p15_strict_jsx_opts()
	atoms, sfs, bfs, env := p15_build_program(files, opts)
	mut st := checker.new_type_store(false, atoms)
	mut c := checker.new_checker(env, st, [5]checker.RelationCache{}, unsafe { nil },
		.single_threaded, false, 0, unsafe { nil })

	diags_ng := c.check_source_file(1)
	assert diags_ng.len == 0, 'unexpected non-generic JSX diagnostics: ${diags_ng}'
	assert !isnil(c.jsx_managed_memo), 'expected JsxManagedMemo to be allocated on non-generic JSX'
	assert !c.jsx_managed_memo.has_generic_infer(), 'expected JsxGenericInferMemo to stay nil on non-generic JSX'

	// Verify freeing JsxManagedMemo while generic_infer is nil is clean and safe.
	checker.free_jsx_managed_memo(c.jsx_managed_memo)
	c.jsx_managed_memo = unsafe { nil }

	// Re-check non-generic JSX, then generic JSX to confirm lazy allocation trigger.
	_ = c.check_source_file(1)
	assert !isnil(c.jsx_managed_memo)
	assert !c.jsx_managed_memo.has_generic_infer()

	diags_g := c.check_source_file(2)
	assert diags_g.len == 0, 'unexpected generic JSX diagnostics: ${diags_g}'
	assert c.jsx_managed_memo.has_generic_infer(), 'expected JsxGenericInferMemo to be allocated on generic JSX'

	checker.free_jsx_managed_memo(c.jsx_managed_memo)
	c.jsx_managed_memo = unsafe { nil }
	c.free()
	st.free()
	p15_free_program(atoms, sfs, bfs, env)
}

fn test_p15_wraparound_safety_plans_atoms_direct_and_infer_memo() {
	jsx_global := '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: any };
	}
}
'
	// 80 distinct generic components x 28 unique T-dependent props each:
	// exceeds infer_plans [64], plan_atoms [2048] (80*28=2240), and plan_direct_props [512].
	mut defs := ''
	mut calls := 'import * as D from "./defs";\nexport function Wrap() {\n\tconst out: JSX.Element[] = [];\n'
	mut expected_errs := 0
	for i in 0 .. 80 {
		mut fields := ''
		for j in 0 .. 28 {
			fields += '\tp_${i}_${j}?: T;\n'
		}
		defs += 'export declare function G${i}<T>(props: {\n${fields}\tonV: (v: T) => void;\n}): JSX.Element;\n'
		calls += '\tout.push(<D.G${i} p_${i}_0={${i}} p_${i}_1={${i + 1}} onV={(v) => { const n: number = v + 1; }} />);\n'
		if i % 10 == 0 {
			// Intentional mismatch to ensure diagnostics survive plan/atom/direct resets.
			calls += '\tout.push(<D.G${i} p_${i}_0="bad" onV={(v) => { const n: number = v; }} />);\n'
			expected_errs++
		}
	}
	// 160 distinct call sites on a single generic component with 8 projected T-dependent props each:
	// exceeds infer_memo [128] and infer_memo_props [1024] (160*8=1280).
	defs += 'export declare function Mega<T>(props: { v0: T; v1?: T; v2?: T; v3?: T; v4?: T; v5?: T; v6?: T; v7?: T; onV: (v: T) => void }): JSX.Element;\n'
	for k in 0 .. 160 {
		val_expr := if k % 2 == 0 { '${k}' } else { '"s${k}"' }
		use_expr := if k % 2 == 0 { 'const n: number = v + 1;' } else { 'const s: string = v.trim();' }
		calls += '\tout.push(<D.Mega v0={${val_expr}} v1={${val_expr}} v2={${val_expr}} v3={${val_expr}} v4={${val_expr}} v5={${val_expr}} v6={${val_expr}} v7={${val_expr}} onV={(v) => { ${use_expr} }} />);\n'
		if k == 159 {
			calls += '\tout.push(<D.Mega v0="oops" v1="a" v2="b" v3="c" v4="d" v5="e" v6="f" v7="g" onV={(v) => { const n: number = v; }} />);\n'
			expected_errs++
		}
	}
	// Re-check G0 after resets to exercise cache reuse post-wraparound.
	calls += '\tout.push(<D.G0 p_0_0={7} onV={(v) => { const n: number = v + 1; }} />);\n'
	calls += '\treturn out;\n}\n'

	// Re-entrancy regression: outer generic component holds plan across a nested
	// children callback that resets infer_plans/plan_atoms/plan_direct_props.
	defs += 'export interface FieldBox<TName extends "alpha" | "projects" | "omega"> { name: TName; children: (f: { name: TName }) => JSX.Element; }\n'
	defs += 'export declare function OuterField<TName extends "alpha" | "projects" | "omega">(props: FieldBox<TName>): JSX.Element;\n'
	mut nested := 'import * as D from "./defs";\nexport function NestedReset() {\n\treturn (\n\t\t<D.OuterField name="projects">\n\t\t\t{(f) => {\n\t\t\t\tconst n: "projects" = f.name;\n\t\t\t\tconst els: JSX.Element[] = [];\n'
	for i in 0 .. 80 {
		nested += '\t\t\t\tels.push(<D.G${i} p_${i}_0={${i}} onV={(v) => { const x: number = v + 1; }} />);\n'
	}
	nested += '\t\t\t\treturn <div>{n}{els.length}</div>;\n\t\t\t}}\n\t\t</D.OuterField>\n\t);\n}\n'

	res := p15_assert_parity([
		P15FileSpec{
			name: 'jsx_global.d.ts'
			src:  jsx_global
		},
		P15FileSpec{
			name: 'defs.d.ts'
			src:  defs
		},
		P15FileSpec{
			name: 'wrap.tsx'
			src:  calls
		},
		P15FileSpec{
			name: 'nested.tsx'
			src:  nested
		},
	], p15_strict_jsx_opts())
	assert res.diagnostics.len == expected_errs, 'expected ${expected_errs} TS2322 diagnostics, got ${res.diagnostics.len}: ${res.diagnostics.map('${it.code}:${it.message}')}'
	for d in res.diagnostics {
		assert d.code == 2322, 'unexpected code ${d.code}: ${d.message}'
	}
}
