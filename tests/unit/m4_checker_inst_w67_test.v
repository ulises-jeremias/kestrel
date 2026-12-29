module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import strings

struct W67InstFile {
	name string
	src  string
}

fn w67_inst_check_files(files []W67InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w67_diag_sig_list(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}'
	}
	out.sort()
	return out
}

fn test_wave67_bodyless_constructor_overload_strict_prop_init() {
	mut pad := strings.new_builder(14000)
	pad.write_string('export class UnpromiseLike {\n')
	pad.write_string('  value: string;\n')
	pad.write_string('  constructor(v: string);\n')
	pad.write_string('  constructor(v: number);\n')
	pad.write_string('  constructor(v: string | number) {\n')
	pad.write_string('    this.value = typeof v === "string" ? v : String(v);\n')
	pad.write_string('  }\n')
	for i in 0 .. 260 {
		pad.write_string('  m${i}(x: number): number { return x + ${i}; }\n')
	}
	pad.write_string('}\n')
	pad.write_string('export class MissingInit {\n')
	pad.write_string('  missingProp: string;\n')
	pad.write_string('  constructor(a: string);\n')
	pad.write_string('  constructor(a: string) {}\n')
	pad.write_string('}\n')
	src := pad.str()
	opts := tsmod.CompilerOptions{
		strict:                         .ts_true
		strict_property_initialization: .ts_true
		strict_null_checks:             .ts_true
	}
	files := [
		W67InstFile{
			name: 'unpromise.ts'
			src:  src
		},
		W67InstFile{
			name: 'consumer.ts'
			src:  'import { UnpromiseLike } from "./unpromise";\nexport const u = new UnpromiseLike(42).value;\n'
		},
	]
	res_single := w67_inst_check_files(files, opts, .single_threaded, 1)
	assert res_single.diagnostics.len == 1
	assert res_single.diagnostics[0].code == 2564
	for _ in 0 .. 4 {
		res_fast := w67_inst_check_files(files, opts, .fast, 4)
		assert w67_diag_sig_list(res_fast.diagnostics) == w67_diag_sig_list(res_single.diagnostics)
	}
}

fn test_wave67_cross_file_budget_isolation_and_ts2589() {
	mut helper := strings.new_builder(4096)
	helper.write_string('export type Wrap<T> = { value: T; nested: { inner: T } };\n')
	helper.write_string('export const makeDeep = <T>(x: T): Wrap<Wrap<Wrap<T>>> => ({\n')
	helper.write_string('  value: { value: { value: x, nested: { inner: x } }, nested: { inner: { value: x, nested: { inner: x } } } },\n')
	helper.write_string('  nested: { inner: { value: { value: x, nested: { inner: x } }, nested: { inner: { value: x, nested: { inner: x } } } } },\n')
	helper.write_string('});\n')
	main_src := [
		'import { makeDeep, Wrap } from "./helper";',
		'type Inf<T> = Inf<[T]>;',
		'type Boom = Inf<string>;',
		'export const boom: Boom = 1 as any;',
		'export const ok = makeDeep("hi").value.value.value;',
		'export type OkAlias = Wrap<string>;',
	].join('\n')
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W67InstFile{
			name: 'helper.ts'
			src:  helper.str()
		},
		W67InstFile{
			name: 'main.ts'
			src:  main_src
		},
	]
	res_single := w67_inst_check_files(files, opts, .single_threaded, 1)
	mut has_ts2589 := false
	for d in res_single.diagnostics {
		if d.code == 2589 || d.code == 2456 {
			has_ts2589 = true
		}
	}
	assert has_ts2589
	for _ in 0 .. 4 {
		res_fast := w67_inst_check_files(files, opts, .fast, 4)
		assert w67_diag_sig_list(res_fast.diagnostics) == w67_diag_sig_list(res_single.diagnostics)
	}
}

fn test_wave67_multi_decl_symbol_merging_and_flow_arena_cleanup() {
	mut big := strings.new_builder(15000)
	big.write_string('export interface MergedBox { a: number }\n')
	big.write_string('export interface MergedBox { b: string }\n')
	big.write_string('export function overloaded(x: number): number;\n')
	big.write_string('export function overloaded(x: string): string;\n')
	big.write_string('export function overloaded(x: number | string): number | string { return x; }\n')
	for i in 0 .. 220 {
		big.write_string('export const v${i} = overloaded(${i});\n')
	}
	consumer := [
		'import { MergedBox, overloaded } from "./merged";',
		'export function useBox(box: MergedBox, val: string | number | null): number {',
		'  if (typeof val === "string") {',
		'    return overloaded(val).length + box.a;',
		'  }',
		'  if (val !== null) {',
		'    return overloaded(val) + box.b.length;',
		'  }',
		'  return box.a;',
		'}',
	].join('\n')
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W67InstFile{
			name: 'merged.ts'
			src:  big.str()
		},
		W67InstFile{
			name: 'consumer.ts'
			src:  consumer
		},
	]
	res_single := w67_inst_check_files(files, opts, .single_threaded, 1)
	assert res_single.diagnostics.len == 0
	for _ in 0 .. 4 {
		res_fast := w67_inst_check_files(files, opts, .fast, 4)
		assert res_fast.diagnostics.len == 0
	}
}
