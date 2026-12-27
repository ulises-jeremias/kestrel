module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W56ExprFile {
	name string
	src  string
}

fn w56_expr_check_files(files []W56ExprFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w56_expr_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w56_bf_atom_bloom_global_and_shadow_parity() {
	global_dts := '
		declare interface CustomGlobal<T> { val: T; }
		declare const GlobalToken: unique symbol;
	'
	use_global_ts := '
		export const ok1: CustomGlobal<number> = { val: 1 };
		export const bad1: CustomGlobal<number> = { val: "x" };
		export const sym1 = GlobalToken;
		export const arr1 = [1, 2] as const;
	'
	shadow_ts := '
		interface CustomGlobal<T> { shadowed: T; }
		const GlobalToken = 42;
		export const ok2: CustomGlobal<string> = { shadowed: "hi" };
		export const bad2: CustomGlobal<string> = { val: "no" };
		export const sym2: number = GlobalToken;
	'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W56ExprFile{'global.d.ts', global_dts},
		W56ExprFile{'use_global.ts', use_global_ts},
		W56ExprFile{'shadow.ts', shadow_ts},
	]
	r_st := w56_expr_check_files(files, opts, .single_threaded, 1)
	assert w56_expr_diag_codes(r_st) == [2322, 2353]
	for _ in 0 .. 4 {
		r_fast := w56_expr_check_files(files, opts, .fast, 4)
		assert w56_expr_diag_codes(r_fast) == [2322, 2353]
	}
}

fn test_w56_jsx_required_props_direct_check_parity() {
	jsx_dts := '
		declare namespace JSX {
			interface Element { kind: string }
			interface IntrinsicElements {
				div: { id?: string; title?: string };
			}
			interface IntrinsicAttributes { key?: string | number }
		}
	'
	app_tsx := '
		interface BtnProps {
			label: string;
			disabled?: boolean;
		}
		function Btn(props: BtnProps): JSX.Element {
			return <div id={props.label} />;
		}
		export const ok1 = <Btn label="Save" />;
		export const ok2 = <Btn label="Save" disabled={true} key={1} />;
		export const bad_missing = <Btn disabled={false} />;
		export const bad_type = <Btn label={123} />;
		export const bad_excess = <Btn label="Save" extra={1} />;
	'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		jsx:    .react
	}
	files := [
		W56ExprFile{'jsx.d.ts', jsx_dts},
		W56ExprFile{'app.tsx', app_tsx},
	]
	r_st := w56_expr_check_files(files, opts, .single_threaded, 1)
	assert w56_expr_diag_codes(r_st) == [2741, 2322, 2353]
	for _ in 0 .. 4 {
		r_fast := w56_expr_check_files(files, opts, .fast, 4)
		assert w56_expr_diag_codes(r_fast) == [2741, 2322, 2353]
	}
}
