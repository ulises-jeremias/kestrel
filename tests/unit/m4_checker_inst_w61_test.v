module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import strings

struct W61InstFile {
	name string
	src  string
}

fn w61_inst_check_files(files []W61InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w61_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_name}:${d.start}:TS${d.code}'
	}
	out.sort()
	return out
}

fn test_w61_giant_block_stealing_function_and_nested_block_parity() {
	mut sb := strings.new_builder(120_000)
	sb.writeln('export function hugeView(flag: boolean): number {')
	sb.writeln('  let total = 0;')
	for i in 0 .. 450 {
		sb.writeln('  const item${i}_long_local_identifier = (v: number): number => v + ${i};')
		sb.writeln('  total += item${i}_long_local_identifier(${i});')
	}
	sb.writeln('  if (flag) {')
	for j in 0 .. 450 {
		sb.writeln('    const inner${j}_long_local_identifier = (w: number): number => w + ${j};')
		sb.writeln('    total += inner${j}_long_local_identifier(${j});')
	}
	sb.writeln('    const innerBad: number = "bad_inner";')
	sb.writeln('    total += innerBad;')
	sb.writeln('  }')
	sb.writeln('  const outerBad: string = 42;')
	sb.writeln('  if (outerBad === "never") { return 0; }')
	sb.writeln('  return total;')
	sb.writeln('}')
	src := sb.str()
	assert src.len > 98304

	files := [
		W61InstFile{
			name: 'huge_view.ts'
			src:  src
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	res_single := w61_inst_check_files(files, opts, .single_threaded, 1)
	res_fast4 := w61_inst_check_files(files, opts, .fast, 4)
	res_fast8 := w61_inst_check_files(files, opts, .fast, 8)
	sig_s := w61_diag_sig(res_single)
	sig_4 := w61_diag_sig(res_fast4)
	sig_8 := w61_diag_sig(res_fast8)
	assert sig_s.len == 2
	assert sig_s == sig_4
	assert sig_s == sig_8
}

fn test_w61_giant_block_with_contextual_return_type_parity() {
	mut sb := strings.new_builder(70_000)
	sb.writeln('declare function runCallback(fn: (x: number) => { ok: boolean }): void;')
	sb.writeln('runCallback(function(x: number): { ok: boolean } {')
	sb.writeln('  let acc = x;')
	for i in 0 .. 520 {
		sb.writeln('  const step_${i}_contextual_work_item = (n: number): number => n + ${i};')
		sb.writeln('  acc += step_${i}_contextual_work_item(1);')
	}
	sb.writeln('  if (acc < 0) { return { ok: true }; }')
	sb.writeln('  return { ok: 123 };')
	sb.writeln('});')
	src := sb.str()
	assert src.len > 49152

	files := [
		W61InstFile{
			name: 'ctx_cb.ts'
			src:  src
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	res_single := w61_inst_check_files(files, opts, .single_threaded, 1)
	res_fast4 := w61_inst_check_files(files, opts, .fast, 4)
	sig_s := w61_diag_sig(res_single)
	sig_4 := w61_diag_sig(res_fast4)
	assert sig_s.len == 1
	assert sig_s == sig_4
}

fn test_w61_resolve_name_single_sym_module_and_const_parity() {
	files := [
		W61InstFile{
			name: 'globals_only.d.ts'
			src:  'declare const GlobalSeed: number; declare function globalFn(x: number): string;'
		},
		W61InstFile{
			name: 'ns_scope.ts'
			src:  '
export namespace OuterNs {
  export const factor = 7;
  export function calc(n: number): number {
    return n * factor;
  }
}
export const tupleConst = [GlobalSeed, globalFn(GlobalSeed)] as const;
export const badNum: string = GlobalSeed;
'
		},
		W61InstFile{
			name: 'consumer.ts'
			src:  '
import { OuterNs, tupleConst } from "./ns_scope";
export const resA: number = OuterNs.calc(tupleConst[0]);
export const resB: string = tupleConst[1];
export const resErr: number = tupleConst[1];
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	res_single := w61_inst_check_files(files, opts, .single_threaded, 1)
	res_fast4 := w61_inst_check_files(files, opts, .fast, 4)
	sig_s := w61_diag_sig(res_single)
	sig_4 := w61_diag_sig(res_fast4)
	assert sig_s.len == 2
	assert sig_s == sig_4
}

fn test_w61_call_construct_sigs_and_1to3_type_ref_view_ptr_parity() {
	files := [
		W61InstFile{
			name: 'sigs_and_refs.ts'
			src:  '
interface Box1<A> { val: A; }
interface Box2<A, B> { first: A; second: B; }
interface Box3<A, B, C> { a: A; b: B; c: C; }

interface CallableNoThis {
  (x: number): string;
}
interface ConstructableNoThis {
  new (x: string): { ok: number };
}

export function wrapBoxes<T, U, V>(x: T, y: U, z: V): {
  b1: Box1<T>;
  b2: Box2<T, U>;
  b3: Box3<T, U, V>;
  lit: Box3<number, string, boolean>;
} {
  return {
    b1: { val: x },
    b2: { first: x, second: y },
    b3: { a: x, b: y, c: z },
    lit: { a: 1, b: "ok", c: true },
  };
}

export function useSigs(fnObj: CallableNoThis, ctorObj: ConstructableNoThis, anonFn: { (a: number): boolean }): void {
  const s: string = fnObj(1);
  const inst: { ok: number } = new ctorObj(s);
  const flag: boolean = anonFn(inst.ok);
  const badCall: number = fnObj(flag ? 1 : 2);
  const badAnon: string = anonFn(3);
  void badCall;
  void badAnon;
}

export const wrapped = wrapBoxes("hi", 42, true);
export const badWrapped: string = wrapped.b3.b;
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	res_single := w61_inst_check_files(files, opts, .single_threaded, 1)
	res_fast4 := w61_inst_check_files(files, opts, .fast, 4)
	sig_s := w61_diag_sig(res_single)
	sig_4 := w61_diag_sig(res_fast4)
	assert sig_s.len == 3
	assert sig_s == sig_4
}
