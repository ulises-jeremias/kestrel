module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W54ExprFile {
	name string
	src  string
}

fn w54_expr_check_files(files []W54ExprFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w54_expr_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w54_union_property_cache_and_dedup() {
	opts := tsmod.CompilerOptions{
		strict:  .ts_true
		no_emit: .ts_true
	}
	files := [
		W54ExprFile{
			name: 'union_prop.ts'
			src:  '
interface A { tag: "a"; sharedId: string; count: number; opt?: boolean; }
interface B { tag: "b"; sharedId: string; count: number; }
interface C { tag: "c"; sharedId: string; count: string; }
type ABC = A | B | C;
declare const x: ABC;
const id1: string = x.sharedId;
const id2: string = x.sharedId;
const cnt1: number | string = x.count;
const cnt2: number | string = x.count;
const badCnt: number = x.count;
const miss1 = x.nonexistent;
const miss2 = x.nonexistent;
'
		},
	]
	r_st := w54_expr_check_files(files, opts, .single_threaded, 1)
	r_fast := w54_expr_check_files(files, opts, .fast, 2)
	assert w54_expr_diag_codes(r_st) == [2322, 2339, 2339]
	assert w54_expr_diag_codes(r_fast) == [2322, 2339, 2339]
}

fn test_w54_lazy_iface_and_jsx_children_atom_cache() {
	opts := tsmod.CompilerOptions{
		strict:  .ts_true
		no_emit: .ts_true
		jsx:     .react_jsx
	}
	files := [
		W54ExprFile{
			name: 'jsx_children.tsx'
			src:  '
declare namespace JSX {
	interface Element {}
	interface IntrinsicAttributes { key?: string | number; }
	interface IntrinsicElements {
		div: { id?: string; children?: string | number };
	}
}
interface BoxProps<T> {
	item: T;
	renderItem: (v: T) => string;
	children?: string;
}
function Box<T>(props: BoxProps<T>): JSX.Element {
	return <div id={props.renderItem(props.item)}>{props.children}</div>;
}
const okEl = <Box item={42} renderItem={(n) => n.toFixed(0)}>hello</Box>;
const badEl = <Box item={42} renderItem={(n) => n.toFixed(0)}>{true}</Box>;
'
		},
	]
	r_st := w54_expr_check_files(files, opts, .single_threaded, 1)
	r_fast := w54_expr_check_files(files, opts, .fast, 2)
	assert w54_expr_diag_codes(r_st) == [2322]
	assert w54_expr_diag_codes(r_fast) == [2322]
}
