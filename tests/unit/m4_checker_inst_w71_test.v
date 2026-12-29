module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import strings

struct W71InstFile {
	name string
	src  string
}

fn w71_check_files(files []W71InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w71_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_w71_parallel_deferral_large_literals_and_class_methods() {
	mut sb := strings.new_builder(8192)
	sb.write_string('declare namespace JSX {\n')
	sb.write_string('  interface Element { __brand: "jsx" }\n')
	sb.write_string('  interface IntrinsicElements {\n')
	sb.write_string('    div: { id?: string; tabIndex?: number; children?: any };\n')
	sb.write_string('    span: { title?: string; children?: any };\n')
	sb.write_string('  }\n')
	sb.write_string('}\n')
	sb.write_string('export interface BigConfig {\n')
	for i in 0 .. 18 {
		sb.write_string('  field_${i}: number;\n')
	}
	sb.write_string('  nested_tag: string;\n')
	sb.write_string('}\n')
	sb.write_string('export const badBigConfig: BigConfig = {\n')
	for i in 0 .. 18 {
		sb.write_string('  field_${i}: ${i} + 1000000000000000 + ${i},\n')
	}
	sb.write_string('  nested_tag: 12345,\n')
	sb.write_string('};\n')
	sb.write_string('export const badBigArray: number[] = [\n')
	for i in 0 .. 34 {
		sb.write_string('  1000000000000000 + ${i},\n')
	}
	sb.write_string('  "wrong-element",\n')
	sb.write_string('];\n')
	sb.write_string('export class BigWidget {\n')
	for m in 0 .. 6 {
		sb.write_string('  renderSection${m}(label: string): JSX.Element {\n')
		sb.write_string('    const msg = "padding-for-class-method-deferral-and-stolen-worker-${m}-" + label;\n')
		sb.write_string('    return (\n')
		sb.write_string('      <div id={msg} tabIndex={${m}}>\n')
		sb.write_string('        <span title="nested-deferred-jsx-subtree-inside-stolen-class-method-${m}">{msg}</span>\n')
		sb.write_string('      </div>\n')
		sb.write_string('    );\n')
		sb.write_string('  }\n')
	}
	sb.write_string('  renderBroken(): JSX.Element {\n')
	sb.write_string('    const pad = "padding-for-broken-method-to-exceed-512-byte-deferral-threshold-cleanly";\n')
	sb.write_string('    return (\n')
	sb.write_string('      <div id={pad} tabIndex={0}>\n')
	sb.write_string('        <span title="nested-deferred-jsx-subtree-with-type-error-over-256-bytes-threshold">\n')
	sb.write_string('          <div tabIndex={"bad"} />\n')
	sb.write_string('        </span>\n')
	sb.write_string('      </div>\n')
	sb.write_string('    );\n')
	sb.write_string('  }\n')
	sb.write_string('}\n')
	src := sb.str()
	unsafe {
		sb.free()
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		jsx:    .react_jsx
	}
	files := [
		W71InstFile{
			name: 'widget.tsx'
			src:  src
		},
	]
	res_single := w71_check_files(files, opts, .single_threaded, 1)
	res_fast := w71_check_files(files, opts, .fast, 4)
	assert w71_count_code(res_single.diagnostics, 2322) == 3
	assert w71_count_code(res_fast.diagnostics, 2322) == 3
	assert res_single.diagnostics.len == res_fast.diagnostics.len
}

fn test_w71_plain_mapper_fast_path_and_cond_eval_l1() {
	src := '
type Box<T> = { value: T; tag: string };
type Unbox<T> = T extends Box<infer U> ? U : never;
type PairMap<A, B> = { first: Unbox<Box<A>>; second: Box<B>; unionVal: A | undefined };

export function makePair<A, B>(a: A, b: B): PairMap<A, B> {
  return {
    first: a,
    second: { value: b, tag: "ok" },
    unionVal: a,
  };
}

const p1 = makePair<number, string>(10, "hi");
const p2 = makePair<number, string>(20, "yo");
export const okNum: number = p1.first + p2.first;
export const okStr: string = p1.second.value;
export const badStr: number = p2.second.value;
export const badCond: string = p1.first;
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W71InstFile{
			name: 'mapper.ts'
			src:  src
		},
	]
	res_single := w71_check_files(files, opts, .single_threaded, 1)
	res_fast := w71_check_files(files, opts, .fast, 4)
	assert w71_count_code(res_single.diagnostics, 2322) == 2
	assert w71_count_code(res_fast.diagnostics, 2322) == 2
	assert res_single.diagnostics.len == res_fast.diagnostics.len
}

fn test_w71_worker_local_union_tr_l1_and_facts_annotated_exports() {
	mut model_sb := strings.new_builder(2048)
	model_sb.write_string('export interface Wrapper<T> { inner: T }\n')
	model_sb.write_string('export interface Pair<A, B> { left: A; right: B }\n')
	model_sb.write_string('export interface ServiceApi {\n')
	for i in 0 .. 20 {
		model_sb.write_string('  op${i}(v: Wrapper<number | undefined>): Pair<string, number>;\n')
	}
	model_sb.write_string('}\n')
	model_sb.write_string('export const sharedService: ServiceApi = {\n')
	for i in 0 .. 20 {
		model_sb.write_string('  op${i}(v) { return { left: String(v.inner ?? 0), right: ${i} }; },\n')
	}
	model_sb.write_string('};\n')
	model_sb.write_string('export function getWrapped(n: number): Wrapper<Pair<string, number>> {\n')
	model_sb.write_string('  return { inner: { left: String(n), right: n } };\n')
	model_sb.write_string('}\n')
	model_src := model_sb.str()
	unsafe {
		model_sb.free()
	}
	consumer_a := '
import { sharedService, getWrapped, Wrapper, Pair } from "./model";
const w: Wrapper<number | undefined> = { inner: 1 };
const r1: Pair<string, number> = sharedService.op0(w);
const r2 = getWrapped(r1.right);
export const okLeft: string = r2.inner.left;
export const badRight: string = r2.inner.right;
'
	consumer_b := '
import { sharedService, getWrapped, Wrapper, Pair } from "./model";
const w: Wrapper<number | undefined> = { inner: undefined };
const r1: Pair<string, number> = sharedService.op1(w);
const r2 = getWrapped(r1.right);
export const okRight: number = r2.inner.right;
export const badLeft: number = r2.inner.left;
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [
		W71InstFile{
			name: 'model.ts'
			src:  model_src
		},
		W71InstFile{
			name: 'consumer_a.ts'
			src:  consumer_a
		},
		W71InstFile{
			name: 'consumer_b.ts'
			src:  consumer_b
		},
	]
	res_single := w71_check_files(files, opts, .single_threaded, 1)
	res_fast := w71_check_files(files, opts, .fast, 4)
	assert w71_count_code(res_single.diagnostics, 2322) == 2
	assert w71_count_code(res_fast.diagnostics, 2322) == 2
	assert res_single.diagnostics.len == res_fast.diagnostics.len
}
