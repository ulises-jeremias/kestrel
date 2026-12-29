module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import strings

struct W68InstFile {
	name string
	src  string
}

fn w68_inst_check_files(files []W68InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w68_diag_sig_list(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}'
	}
	out.sort()
	return out
}

fn test_wave68_context_free_and_context_sensitive_signature_sharing() {
	mut lib_src := strings.new_builder(2048)
	lib_src.write_string('export function makeRecord(id: number, tag: string) {\n')
	for i in 0 .. 12 {
		lib_src.write_string('  const pad${i} = id + ${i};\n')
	}
	lib_src.write_string('  return { id, tag, ok: true, sum: pad0 + pad11 };\n}\n')
	lib_src.write_string('export class ServiceBox {\n')
	lib_src.write_string('  compute(x: string) {\n')
	for i in 0 .. 10 {
		lib_src.write_string('    const s${i} = x.length + ${i};\n')
	}
	lib_src.write_string('    return { text: x, len: s0 + s9 };\n  }\n}\n')
	lib_src.write_string('export const topArrow = (n: number) => {\n')
	for i in 0 .. 10 {
		lib_src.write_string('  const a${i} = n * ${i + 1};\n')
	}
	lib_src.write_string('  return { n, total: a0 + a9 };\n};\n')
	lib_src.write_string('export function applyCb(fn: (v: number) => string): string { return fn(1); }\n')

	mut files := [
		W68InstFile{
			name: 'lib.ts'
			src:  lib_src.str()
		},
	]
	for u in 0 .. 4 {
		files << W68InstFile{
			name: 'user${u}.ts'
			src:  [
				'import { makeRecord, ServiceBox, topArrow, applyCb } from "./lib";',
				'export const r${u} = makeRecord(${u}, "ok");',
				'export const b${u} = new ServiceBox().compute("hi");',
				'export const t${u} = topArrow(${u});',
				'export const c${u} = applyCb((x) => (x + ${u}) > 0 ? "ok" : "no");',
				'export const bad${u} = applyCb((x) => x + ${u});',
			].join('\n')
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_single := w68_inst_check_files(files, opts, .single_threaded, 1)
	assert res_single.diagnostics.len == 8
	for d in res_single.diagnostics {
		assert d.code in [2322, 2345]
	}
	for _ in 0 .. 6 {
		res_fast := w68_inst_check_files(files, opts, .fast, 4)
		assert w68_diag_sig_list(res_fast.diagnostics) == w68_diag_sig_list(res_single.diagnostics)
	}
}

fn test_wave68_deferred_nodes_function_method_and_jsx_children() {
	mut tsx := strings.new_builder(16384)
	tsx.write_string('declare namespace JSX { interface Element {} interface IntrinsicElements { div: { children?: any; id?: string }; span: { children?: any; title?: string }; } }\n')
	tsx.write_string('export function bigDecl(base: number): number {\n')
	for i in 0 .. 40 {
		tsx.write_string('  const d${i}: number = base + ${i};\n')
	}
	tsx.write_string('  const wrongDecl: string = 123;\n')
	tsx.write_string('  return d0 + d39;\n}\n')
	tsx.write_string('export class BigClass {\n')
	tsx.write_string('  bigMethod(v: string): number {\n')
	for i in 0 .. 40 {
		tsx.write_string('    const m${i}: number = v.length + ${i};\n')
	}
	tsx.write_string('    return m0 + m39;\n  }\n}\n')
	tsx.write_string('export const bigArrow = (k: number): number => {\n')
	for i in 0 .. 40 {
		tsx.write_string('  const x${i}: number = k + ${i};\n')
	}
	tsx.write_string('  return x0 + x39;\n};\n')
	tsx.write_string('export const bigView = (): JSX.Element => {\n  return (\n    <div id="root">\n')
	for ci in 0 .. 8 {
		tsx.write_string('      <div id="panel_${ci}">\n')
		for sj in 0 .. 12 {
			tsx.write_string('        <span title="item_${ci}_${sj}">item_${ci}_${sj}</span>\n')
		}
		if ci == 5 {
			tsx.write_string('        <span title={42}>bad</span>\n')
		}
		tsx.write_string('      </div>\n')
	}
	tsx.write_string('    </div>\n  );\n};\n')

	files := [
		W68InstFile{
			name: 'view.tsx'
			src:  tsx.str()
		},
		W68InstFile{
			name: 'entry.ts'
			src:  'import { bigDecl, BigClass, bigArrow, bigView } from "./view";\nexport const out = bigDecl(1) + new BigClass().bigMethod("a") + bigArrow(2);\nexport const el = bigView();\n'
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		jsx:    .preserve
	}
	res_single := w68_inst_check_files(files, opts, .single_threaded, 1)
	assert res_single.diagnostics.len == 2
	for _ in 0 .. 6 {
		res_fast := w68_inst_check_files(files, opts, .fast, 4)
		assert w68_diag_sig_list(res_fast.diagnostics) == w68_diag_sig_list(res_single.diagnostics)
	}
}

fn test_wave68_may_contain_atom_and_sym_class_publication_guard() {
	mut big := strings.new_builder(4096)
	for i in 0 .. 35 {
		big.write_string('export const symItem${i}: number = ${i};\n')
	}
	big.write_string('export class BaseModel {\n')
	big.write_string('  id: number = 1;\n')
	big.write_string('  static build(): BaseModel { return new BaseModel(); }\n')
	big.write_string('}\n')
	big.write_string('export class SubModel extends BaseModel {\n')
	big.write_string('  label: string = "sub";\n')
	big.write_string('  refBase: typeof BaseModel = BaseModel;\n')
	big.write_string('}\n')
	big.write_string('export const missingCheck = symItem0 + symItem34 + notDeclaredGlobalName;\n')

	files := [
		W68InstFile{
			name: 'models.ts'
			src:  big.str()
		},
		W68InstFile{
			name: 'use_models.ts'
			src:  'import { SubModel, BaseModel } from "./models";\nexport const sm = new SubModel();\nexport const bm = BaseModel.build();\nexport const n: number = sm.id + bm.id;\nexport const s: string = sm.label;\n'
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_single := w68_inst_check_files(files, opts, .single_threaded, 1)
	assert res_single.diagnostics.len == 1
	assert res_single.diagnostics[0].code == 2304
	for _ in 0 .. 6 {
		res_fast := w68_inst_check_files(files, opts, .fast, 4)
		assert w68_diag_sig_list(res_fast.diagnostics) == w68_diag_sig_list(res_single.diagnostics)
	}
}
