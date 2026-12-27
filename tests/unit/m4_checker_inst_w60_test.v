module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import strings

struct W60InstFile {
	name string
	src  string
}

fn w60_inst_check_files(files []W60InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w60_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_name}:${d.start}:TS${d.code}'
	}
	out.sort()
	return out
}

fn test_w60_pool_options_and_worker_count() {
	opts := checker.CheckerPoolOptions{}
	assert opts.skip_teardown == false
	w_big := checker.compute_fast_worker_count(80, 40, 200_000, 16)
	assert w_big > 4
	w_small := checker.compute_fast_worker_count(40, 40, 40_000, 16)
	assert w_small == 4
}

fn test_w60_file_parts_large_class_and_monolithic_fn_parity() {
	mut sb_cls := strings.new_builder(40_000)
	sb_cls.writeln('export class BigApp {')
	sb_cls.writeln('  private count: number = 0;')
	sb_cls.writeln('  private missingInit: string;')
	for i in 0 .. 240 {
		sb_cls.writeln('  public method${i}(x: number): number {')
		sb_cls.writeln('    const a = x + ${i};')
		sb_cls.writeln('    const b = this.count + a;')
		sb_cls.writeln('    return b * 2;')
		sb_cls.writeln('  }')
	}
	sb_cls.writeln('  public broken(): number { const s: number = "bad"; return s; }')
	sb_cls.writeln('}')
	cls_src := sb_cls.str()
	assert cls_src.len > 24576

	mut sb_fn := strings.new_builder(40_000)
	sb_fn.writeln('export function bigView(items: readonly { id: number }[]): number {')
	sb_fn.writeln('  let acc = 0;')
	for i in 0 .. 360 {
		sb_fn.writeln('  const fn${i} = (v: number): number => v + ${i};')
		sb_fn.writeln('  acc += fn${i}(items.length);')
	}
	sb_fn.writeln('  const wrong: string = 123;')
	sb_fn.writeln('  return acc;')
	sb_fn.writeln('}')
	fn_src := sb_fn.str()
	assert fn_src.len > 24576

	files := [
		W60InstFile{
			name: 'lib_min.d.ts'
			src:  '
interface Array<T> {
  readonly length: number;
  map<U>(cb: (value: T, index: number) => U): U[];
  findIndex(pred: (value: T, index: number) => boolean): number;
}
interface ReadonlyArray<T> {
  readonly length: number;
  map<U>(cb: (value: T, index: number) => U): U[];
  findIndex(pred: (value: T, index: number) => boolean): number;
}
type ReturnType<T extends (...args: any) => any> = T extends (...args: any) => infer R ? R : any;
'
		},
		W60InstFile{
			name: 'big_app.ts'
			src:  cls_src
		},
		W60InstFile{
			name: 'big_view.ts'
			src:  fn_src
		},
	]
	co := tsmod.CompilerOptions{
		strict:                         .ts_true
		strict_null_checks:             .ts_true
		strict_property_initialization: .ts_true
		no_implicit_any:                .ts_true
	}
	r_st := w60_inst_check_files(files, co, .single_threaded, 1)
	r_fast := w60_inst_check_files(files, co, .fast, 4)
	assert w60_diag_sig(r_st) == w60_diag_sig(r_fast)
	assert r_st.diagnostics.len >= 3
}

fn test_w60_cyclic_param_type_node_does_not_poison_symbol_links() {
	files := [
		W60InstFile{
			name: 'lib_min.d.ts'
			src:  '
interface ReadonlyArray<T> {
  readonly length: number;
  findIndex(pred: (value: T, index: number) => boolean): number;
}
type ReturnType<T extends (...args: any) => any> = T extends (...args: any) => infer R ? R : any;
'
		},
		W60InstFile{
			name: 'global_types.d.ts'
			src:  '
export interface RootParamList {
  Thread: { id: string; parent: ReturnType<typeof import("./nav").resolveOverlay> };
}
'
		},
		W60InstFile{
			name: 'nav.ts'
			src:  '
import type { RootParamList } from "./global_types";

export interface RouteItem {
  readonly key: string;
}

export interface NavState {
  readonly routes: ReadonlyArray<RouteItem>;
}

export function resolveOverlay(input: {
  readonly state: NavState | undefined;
  readonly key: string;
  readonly params: RootParamList["Thread"];
}) {
  if (input.state === undefined) return null;
  const idx = input.state.routes.findIndex((route) => route.key === input.key);
  if (idx < 0) return null;
  return { idx, routes: input.state.routes };
}
'
		},
		W60InstFile{
			name: 'consumer.ts'
			src:  '
import { resolveOverlay } from "./nav";
export const sample = resolveOverlay;
'
		},
	]
	co := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	r_st := w60_inst_check_files(files, co, .single_threaded, 1)
	r_fast := w60_inst_check_files(files, co, .fast, 4)
	assert r_st.diagnostics.len == 0
	assert r_fast.diagnostics.len == 0
}

fn test_w60_recursive_callee_does_not_emit_ts7024_on_caller_arrow() {
	files := [
		W60InstFile{
			name: 'lib_min.d.ts'
			src:  '
interface ReadonlyArray<T> {
  readonly length: number;
  map<U>(cb: (value: T, index: number) => U): U[];
}
'
		},
		W60InstFile{
			name: 'leaf.ts'
			src:  '
export function renderLeaf(depth: number) {
  if (depth <= 0) return "";
  return renderLeaf(depth - 1);
}
'
		},
		W60InstFile{
			name: 'parent.ts'
			src:  '
import { renderLeaf } from "./leaf";

export function renderList(items: ReadonlyArray<number>) {
  return items.map((item) => {
    const out = renderLeaf(item);
    return out;
  });
}
'
		},
	]
	co := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	r_st := w60_inst_check_files(files, co, .single_threaded, 1)
	r_fast := w60_inst_check_files(files, co, .fast, 4)
	for d in r_fast.diagnostics {
		assert d.file_name != 'parent.ts'
	}
	assert w60_diag_sig(r_st) == w60_diag_sig(r_fast)
}

fn test_w60_destructured_parameter_binding_element_parity() {
	files := [
		W60InstFile{
			name: 'lib_min.d.ts'
			src:  '
interface ReadonlyArray<T> {
  readonly length: number;
  map<U>(cb: (value: T, index: number) => U): U[];
}
'
		},
		W60InstFile{
			name: 'screen.ts'
			src:  '
interface EnvItem {
  readonly id: string;
}

function innerList({
  environments,
}: {
  readonly environments: readonly EnvItem[];
}) {
  return environments.map((env) => env.id);
}

export function mainScreen() {
  return innerList({ environments: [{ id: "a" }] });
}
'
		},
		W60InstFile{
			name: 'app.ts'
			src:  '
import { mainScreen } from "./screen";
export const ids: string[] = mainScreen();
'
		},
	]
	co := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	r_st := w60_inst_check_files(files, co, .single_threaded, 1)
	r_fast := w60_inst_check_files(files, co, .fast, 4)
	assert r_st.diagnostics.len == 0
	assert r_fast.diagnostics.len == 0
}

fn test_w60_large_symbol_bloom_and_prop_ident_fast_path() {
	mut sb := strings.new_builder(24_000)
	sb.writeln('namespace NS { export function helper(n: number): number { return n + 1; } }')
	for i in 0 .. 450 {
		sb.writeln('const v_${i} = ${i};')
	}
	sb.writeln('export function run(x: { nested: { val: number } }): number {')
	sb.writeln('  const a = x.nested.val + v_449;')
	sb.writeln('  return NS.helper(a);')
	sb.writeln('}')
	files := [
		W60InstFile{
			name: 'many_syms.ts'
			src:  sb.str()
		},
	]
	co := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	r_st := w60_inst_check_files(files, co, .single_threaded, 1)
	r_fast := w60_inst_check_files(files, co, .fast, 4)
	assert r_st.diagnostics.len == 0
	assert r_fast.diagnostics.len == 0
}

fn test_w60_shared_dts_sig_with_outer_type_param_no_poisoning() {
	files := [
		W60InstFile{
			name: 'api.d.ts'
			src:  '
export interface Box<T> {
  readonly value: T;
  map<U>(fn: (item: T) => U): Box<U>;
}
export declare function wrap<A>(v: A): Box<A>;
'
		},
		W60InstFile{
			name: 'a.ts'
			src:  '
import { wrap } from "./api";
export const x: number = wrap("hi").map((s) => s.length).value;
'
		},
		W60InstFile{
			name: 'b.ts'
			src:  '
import { wrap } from "./api";
export const y: boolean = wrap(42).map((n) => n > 10).value;
'
		},
		W60InstFile{
			name: 'c.ts'
			src:  '
import { wrap } from "./api";
export const bad: string = wrap(42).map((n) => n + 1).value;
'
		},
	]
	co := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	r_st := w60_inst_check_files(files, co, .single_threaded, 1)
	r_fast := w60_inst_check_files(files, co, .fast, 4)
	assert w60_diag_sig(r_st) == w60_diag_sig(r_fast)
	assert r_st.diagnostics.len == 1
	assert r_st.diagnostics[0].code == 2322
}
