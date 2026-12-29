module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import strings

struct W69InstFile {
	name string
	src  string
}

fn w69_check_files(files []W69InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w69_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_w69_jsx_managed_memo_and_deferred_subtree_diagnostics() {
	mut jsx_body := strings.new_builder(4096)
	jsx_body.write_string('declare namespace JSX {\n')
	jsx_body.write_string('  interface Element { __kind: "el" }\n')
	jsx_body.write_string('  interface IntrinsicElements {\n')
	jsx_body.write_string('    div: { id?: string; className?: string; tabIndex?: number; onClick?: (n: number) => void; children?: any };\n')
	jsx_body.write_string('    span: { title?: string; children?: any };\n')
	jsx_body.write_string('  }\n')
	jsx_body.write_string('}\n')
	jsx_body.write_string('interface BoxProps<T> { item: T; render: (v: T) => string; children?: any }\n')
	jsx_body.write_string('function Box<T>(props: BoxProps<T>): JSX.Element { return <div id={props.render(props.item)} />; }\n')
	for i in 0 .. 18 {
		jsx_body.write_string('export const Row${i} = (label: string) => (\n')
		jsx_body.write_string('  <div id={label} className="row" tabIndex={${i}} onClick={(n) => { const x: number = n; }}>\n')
		jsx_body.write_string('    <Box item={${i}} render={(v) => String(v)} />\n')
		jsx_body.write_string('    <span title="extra-long-attribute-value-to-exceed-256-bytes-threshold-for-deferral-${i}">{label}</span>\n')
		jsx_body.write_string('  </div>\n')
		jsx_body.write_string(');\n')
	}
	jsx_body.write_string('export const BadJsx = () => (\n')
	jsx_body.write_string('  <div id="ok" className="bad-holder" tabIndex={1}>\n')
	jsx_body.write_string('    <span title="another-long-attribute-string-to-ensure-deferred-jsx-subtree-runs-cleanly-and-catches-nested-errors">\n')
	jsx_body.write_string('      <div tabIndex={"wrong"} />\n')
	jsx_body.write_string('    </span>\n')
	jsx_body.write_string('  </div>\n')
	jsx_body.write_string(');\n')
	jsx_body.write_string('export const checkRet: JSX.Element = Row0("hi");\n')
	src := jsx_body.str()
	unsafe {
		jsx_body.free()
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		jsx:    .react_jsx
	}
	files := [
		W69InstFile{
			name: 'app.tsx'
			src:  src
		},
	]
	res_single := w69_check_files(files, opts, .single_threaded, 1)
	res_fast := w69_check_files(files, opts, .fast, 4)
	assert res_single.diagnostics.len == res_fast.diagnostics.len
	assert w69_count_code(res_fast.diagnostics, 2322) == 1
}

fn test_w69_shared_sig_ret_and_concise_arrow_diagnostics() {
	mut mod_src := strings.new_builder(2048)
	mod_src.write_string('export function makeItem(id: number, tag: string) {\n')
	mod_src.write_string('  if (id > 0) {\n')
	mod_src.write_string('    return { id, tag, ok: true as const };\n')
	mod_src.write_string('  }\n')
	mod_src.write_string('  return { id, tag, ok: false as const };\n')
	mod_src.write_string('}\n')
	mod_src.write_string('export class Service {\n')
	mod_src.write_string('  build(name: string, count: number) {\n')
	mod_src.write_string('    const label = name + ":" + String(count);\n')
	mod_src.write_string('    const list = [label, name, "extra", "pad-for-512-byte-deferred-method-body"];\n')
	mod_src.write_string('    const extra0 = list.length + 1;\n')
	mod_src.write_string('    const extra1 = list.length + 2;\n')
	mod_src.write_string('    const extra2 = list.length + 3;\n')
	mod_src.write_string('    const extra3 = list.length + 4;\n')
	mod_src.write_string('    const extra4 = list.length + 5;\n')
	mod_src.write_string('    const extra5 = list.length + 6;\n')
	mod_src.write_string('    return { label, total: extra0 + extra1 + extra2 + extra3 + extra4 + extra5 };\n')
	mod_src.write_string('  }\n')
	mod_src.write_string('}\n')
	mod_src.write_string('export const conciseBad = (n: number) => n.toUpperCase();\n')
	msrc := mod_src.str()
	unsafe {
		mod_src.free()
	}

	mut files := []W69InstFile{cap: 7}
	files << W69InstFile{
		name: 'shared.ts'
		src:  msrc
	}
	for i in 0 .. 6 {
		files << W69InstFile{
			name: 'c${i}.ts'
			src:  'import { makeItem, Service, conciseBad } from "./shared";\nconst a${i} = makeItem(${i}, "k");\nconst b${i}: number = a${i}.id;\nconst s${i} = new Service().build("x", ${i});\nconst n${i}: number = s${i}.total;\nconst u${i} = conciseBad(${i});\n'
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_single := w69_check_files(files, opts, .single_threaded, 1)
	res_fast := w69_check_files(files, opts, .fast, 4)
	assert res_single.diagnostics.len == res_fast.diagnostics.len
	assert w69_count_code(res_fast.diagnostics, 2339) == 1
}

fn test_w69_dts_small_module_shared_symbols_and_global_atoms() {
	dts_src := 'export interface Config<T> { value: T; items: T[]; }\nexport declare function wrap<T>(x: T): Config<T>;\nexport type Boxed<T> = { readonly data: T };\n'
	ts_mod := 'export function helper(a: string, b: number) { return a + String(b); }\n'
	mut files := []W69InstFile{cap: 6}
	files << W69InstFile{
		name: 'types.d.ts'
		src:  dts_src
	}
	files << W69InstFile{
		name: 'helper.ts'
		src:  ts_mod
	}
	for i in 0 .. 4 {
		files << W69InstFile{
			name: 'user${i}.ts'
			src:  'import { wrap, Boxed, Config } from "./types";\nimport { helper } from "./helper";\nconst cfg: Config<number> = wrap(${i});\nconst bx: Boxed<string> = { data: helper("v", cfg.value) };\nconst s: string = bx.data;\n'
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_single := w69_check_files(files, opts, .single_threaded, 1)
	res_fast := w69_check_files(files, opts, .fast, 4)
	assert res_single.diagnostics.len == 0
	assert res_fast.diagnostics.len == 0
}

fn test_w69_cross_file_jsx_with_resolving_type_nodes() {
	item_src := 'import type { ListFormApi } from "./list";\nexport interface ItemProps { api: ListFormApi; label: string; }\nexport function Item(props: ItemProps) { return null; }\n'
	list_src := 'declare namespace JSX { interface Element { __el: true } interface IntrinsicElements { div: { children?: any } } }\nimport { Item } from "./item";\nexport interface FormApi { field: (name: string) => string; submit: () => void }\nfunction makeForm<T>(opts: { render: (p: { api: FormApi; extra: T }) => any }) { return opts.render; }\nexport const List = makeForm({ render: ({ api }: { api: FormApi; extra: number }) => {\n  return (<div><Item api={api} label={api.field("a")} /></div>);\n} });\ntype PropsOf<F> = F extends (p: infer P) => any ? P : never;\nexport type ListFormApi = PropsOf<typeof List>["api"];\nexport const okField: string = ((x: ListFormApi) => x.field("b"))({ field: (s) => s, submit: () => {} });\n'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		jsx:    .react_jsx
	}
	files := [
		W69InstFile{
			name: 'item.tsx'
			src:  item_src
		},
		W69InstFile{
			name: 'list.tsx'
			src:  list_src
		},
	]
	res_single := w69_check_files(files, opts, .single_threaded, 1)
	res_fast := w69_check_files(files, opts, .fast, 2)
	assert res_single.diagnostics.len == 0
	assert res_fast.diagnostics.len == 0
}
