module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import strings

struct W70InstFile {
	name string
	src  string
}

fn w70_check_files(files []W70InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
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

fn w70_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_w70_return_jsx_deferral_and_recursive_components() {
	mut sb := strings.new_builder(4096)
	sb.write_string('declare namespace JSX {\n')
	sb.write_string('  interface Element { __brand: "jsx" }\n')
	sb.write_string('  interface IntrinsicElements {\n')
	sb.write_string('    div: { id?: string; className?: string; tabIndex?: number; children?: any };\n')
	sb.write_string('    span: { title?: string; children?: any };\n')
	sb.write_string('  }\n')
	sb.write_string('}\n')
	sb.write_string('export function MarkdownList(props: { items: string[]; depth: number }) {\n')
	sb.write_string('  return (\n')
	sb.write_string('    <div id="markdown-list-wrapper-with-padding-over-256-bytes" className="list" tabIndex={props.depth}>\n')
	sb.write_string('      <span title="nested-deferrable-markdown-list-item-padding-string-for-threshold-check">\n')
	sb.write_string('        <MarkdownBlock blocks={props.items} depth={props.depth + 1} />\n')
	sb.write_string('      </span>\n')
	sb.write_string('    </div>\n')
	sb.write_string('  );\n')
	sb.write_string('}\n')
	sb.write_string('export function MarkdownBlock(props: { blocks: string[]; depth: number }) {\n')
	sb.write_string('  return (\n')
	sb.write_string('    <div id="markdown-block-wrapper-with-padding-over-256-bytes" className="block" tabIndex={props.depth}>\n')
	sb.write_string('      <span title="nested-deferrable-markdown-block-item-padding-string-for-threshold-check">\n')
	sb.write_string('        <MarkdownList items={props.blocks} depth={props.depth + 1} />\n')
	sb.write_string('      </span>\n')
	sb.write_string('    </div>\n')
	sb.write_string('  );\n')
	sb.write_string('}\n')
	for i in 0 .. 16 {
		sb.write_string('export function DeferredPanel${i}(label: string) {\n')
		sb.write_string('  return (\n')
		sb.write_string('    <div id={label} className="panel-container-long-class-for-deferral-${i}" tabIndex={${i}}>\n')
		sb.write_string('      <span title="long-panel-title-attribute-to-cross-deferral-byte-threshold-easily-${i}">\n')
		sb.write_string('        <MarkdownBlock blocks={[label]} depth={${i}} />\n')
		sb.write_string('      </span>\n')
		sb.write_string('    </div>\n')
		sb.write_string('  );\n')
		sb.write_string('}\n')
	}
	sb.write_string('export function BrokenDeferredPanel() {\n')
	sb.write_string('  return (\n')
	sb.write_string('    <div id="broken" className="panel-container-with-nested-error-over-256-bytes" tabIndex={1}>\n')
	sb.write_string('      <span title="long-title-string-so-outer-return-jsx-subtree-is-deferred-across-workers">\n')
	sb.write_string('        <div tabIndex={"bad-number"} />\n')
	sb.write_string('      </span>\n')
	sb.write_string('    </div>\n')
	sb.write_string('  );\n')
	sb.write_string('}\n')
	sb.write_string('export const outEl: JSX.Element = MarkdownBlock({ blocks: ["a"], depth: 0 });\n')
	src := sb.str()
	unsafe {
		sb.free()
	}
	opts := tsmod.CompilerOptions{
		strict:          .ts_true
		no_implicit_any: .ts_true
		jsx:             .react_jsx
	}
	files := [
		W70InstFile{
			name: 'markdown.tsx'
			src:  src
		},
	]
	res_single := w70_check_files(files, opts, .single_threaded, 1)
	res_fast := w70_check_files(files, opts, .fast, 4)
	assert w70_count_code(res_single.diagnostics, 7023) == 0
	assert w70_count_code(res_single.diagnostics, 7024) == 0
	assert w70_count_code(res_fast.diagnostics, 7023) == 0
	assert w70_count_code(res_fast.diagnostics, 7024) == 0
	assert w70_count_code(res_single.diagnostics, 2322) == 1
	assert w70_count_code(res_fast.diagnostics, 2322) == 1
	assert res_single.diagnostics.len == res_fast.diagnostics.len
}

fn test_w70_jsx_comp_props_ts2604_not_swallowed() {
	src := '
declare namespace JSX {
  interface Element { __brand: "jsx" }
  interface IntrinsicElements {
    div: { id?: string };
  }
}
declare const NotAComp: { x: number };
export function renderBad() {
  return (
    <div>
      <NotAComp />
      <NotAComp />
      <NotAComp />
    </div>
  );
}
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		jsx:    .react_jsx
	}
	files := [
		W70InstFile{
			name: 'bad_comp.tsx'
			src:  src
		},
	]
	res_single := w70_check_files(files, opts, .single_threaded, 1)
	res_fast := w70_check_files(files, opts, .fast, 2)
	assert w70_count_code(res_single.diagnostics, 2604) == 3
	assert w70_count_code(res_fast.diagnostics, 2604) == 3
}

fn test_w70_collect_return_types_with_generic_and_typeof_inference() {
	src := '
declare namespace JSX {
  interface Element { __brand: "jsx" }
  interface IntrinsicElements {
    div: { id?: string; children?: any };
  }
}
interface GenericProps<T> { value: T; render: (x: T) => string }
export function GenericView<T>(props: GenericProps<T>) {
  return <div id={props.render(props.value)} />;
}
export type ViewRet = ReturnType<typeof GenericView<number>>;
export const checkRet: JSX.Element = ({} as any as ViewRet);
export const badRet: number = GenericView({ value: 42, render: (n) => String(n) });
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		jsx:    .react_jsx
	}
	files := [
		W70InstFile{
			name: 'generic_view.tsx'
			src:  src
		},
	]
	res_single := w70_check_files(files, opts, .single_threaded, 1)
	res_fast := w70_check_files(files, opts, .fast, 2)
	assert w70_count_code(res_single.diagnostics, 2322) == 1
	assert w70_count_code(res_fast.diagnostics, 2322) == 1
	assert res_single.diagnostics.len == res_fast.diagnostics.len
}

fn test_w70_dag_tp_has_unbound_and_actual_tp() {
	src := '
type Leaf<A> = { v: A };
type D1<A> = Leaf<A> | { left: Leaf<A>; right: Record<string, A> };
type D2<A> = D1<A> | [D1<A>, D1<A>];
type D3<A> = D2<A> | { a: D2<A>; b: D2<A> };
type D4<A> = D3<A> | (D3<A> & { tag: A });
type D5<A> = D4<A> | { x: D4<A>; y: D4<A> };
type D6<A> = D5<A> | { p: D5<A>; q: D5<A> };
type Unwrap<T> = T extends D6<infer U> ? U : never;
export function lift<T>(x: D6<T>): Record<string, D6<T>> {
  return { item: x };
}
declare const concreteDag: D6<number>;
export const okNum: Unwrap<typeof concreteDag> = 123;
export const badNum: Unwrap<typeof concreteDag> = "not-a-number";
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W70InstFile{
			name: 'dag_tp.ts'
			src:  src
		},
	]
	res_single := w70_check_files(files, opts, .single_threaded, 1)
	res_fast := w70_check_files(files, opts, .fast, 2)
	assert w70_count_code(res_single.diagnostics, 2322) == 1
	assert w70_count_code(res_fast.diagnostics, 2322) == 1
	assert res_single.diagnostics.len == res_fast.diagnostics.len
}

fn test_w70_context_free_property_assignment_sig_ret_cache() {
	lib_src := '
export const apiHandlers = {
  build: (id: number, label: string) => ({ id, label, active: true as const }),
  parse: (raw: string) => raw.length,
};
'
	consumer_a := '
import { apiHandlers } from "./lib";
export const itemA = apiHandlers.build(1, "alpha");
export const okId: number = itemA.id;
export const badActive: false = itemA.active;
'
	consumer_b := '
import { apiHandlers } from "./lib";
export const itemB = apiHandlers.build(2, "beta");
export const lenB: number = apiHandlers.parse(itemB.label);
export const badLabel: number = itemB.label;
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W70InstFile{
			name: 'lib.ts'
			src:  lib_src
		},
		W70InstFile{
			name: 'a.ts'
			src:  consumer_a
		},
		W70InstFile{
			name: 'b.ts'
			src:  consumer_b
		},
	]
	res_single := w70_check_files(files, opts, .single_threaded, 1)
	res_fast := w70_check_files(files, opts, .fast, 4)
	assert w70_count_code(res_single.diagnostics, 2322) == 2
	assert w70_count_code(res_fast.diagnostics, 2322) == 2
	assert res_single.diagnostics.len == res_fast.diagnostics.len
}
