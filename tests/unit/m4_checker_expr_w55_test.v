module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W55ExprFile {
	name string
	src  string
}

fn w55_expr_check_files(files []W55ExprFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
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
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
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

fn w55_expr_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w55_union_prop_store_cross_worker_hit_and_miss() {
	defs_src := '
		export interface A { kind: "a"; shared: number; onlyA: string; }
		export interface B { kind: "b"; shared: string; onlyB: number; }
		export interface C { kind: "c"; shared: boolean; }
		export type BigUnion = A | B | C;
	'
	u1_src := '
		import { BigUnion } from "./defs";
		export function read1(u: BigUnion): number | string | boolean {
			return u.shared;
		}
		export function miss1(u: BigUnion) {
			return u.nonExistentProp;
		}
	'
	u2_src := '
		import { BigUnion } from "./defs";
		export function read2(u: BigUnion): number | string | boolean {
			return u.shared;
		}
		export function miss2(u: BigUnion) {
			return u.nonExistentProp;
		}
	'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W55ExprFile{'defs.ts', defs_src},
		W55ExprFile{'u1.ts', u1_src},
		W55ExprFile{'u2.ts', u2_src},
	]
	r_st := w55_expr_check_files(files, opts, .single_threaded, 1)
	assert w55_expr_diag_codes(r_st) == [2339, 2339]
	for _ in 0 .. 4 {
		r_fast := w55_expr_check_files(files, opts, .fast, 4)
		assert w55_expr_diag_codes(r_fast) == [2339, 2339]
	}
}

fn test_w55_jsx_cached_atoms_children_and_comp_props() {
	jsx_dts := '
		declare namespace JSX {
			interface Element {}
			interface IntrinsicAttributes { key?: string; }
			interface ElementChildrenAttribute { children: {}; }
			interface IntrinsicElements {
				div: { id?: string; children?: string | string[] };
			}
		}
	'
	app_tsx := '
		interface CardProps { title: string; children?: string; }
		function Card(props: CardProps) { return <div />; }
		const a = <Card title="hi">hello</Card>;
		const b = <Card title="hi2">one</Card>;
		const c = <div><span>bad</span></div>;
		const d = <Card title="hi3">{"a"}{"b"}</Card>;
		const e = <div>{"x"}{"y"}{"z"}</div>;
	'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		jsx:    .preserve
	}
	files := [
		W55ExprFile{'jsx.d.ts', jsx_dts},
		W55ExprFile{'app.tsx', app_tsx},
	]
	r_st := w55_expr_check_files(files, opts, .single_threaded, 1)
	r_fast := w55_expr_check_files(files, opts, .fast, 4)
	assert w55_expr_diag_codes(r_st) == w55_expr_diag_codes(r_fast)
	assert w55_expr_diag_codes(r_st).contains(2746)
}
