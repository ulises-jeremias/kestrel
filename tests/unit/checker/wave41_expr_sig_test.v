module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w41_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf_ptrs := []&ast.SourceFileData{}
	mut bf_ptrs := []&binder.BoundFile{}
	mut fid_idx := u32(1)
	for name, src in files {
		kind := if name.ends_with('.tsx') { ast.ScriptKind.tsx } else { ast.ScriptKind.ts }
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, kind, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid_idx)
		fid_idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sf_ptrs << sf_ptr
		bf_ptrs << bf_ptr
	}
	mut env := checker.build_program_env(sf_ptrs, bf_ptrs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bf_ptrs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sf_ptrs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w41_shared_dts_signature_cache_parallel_parity() {
	dts_src := '
interface Box<T> {
	value: T;
	map<U>(fn: (v: T) => U): Box<U>;
	filter(pred: (v: T) => boolean): Box<T>;
	isString(x: unknown): x is string;
}
declare function makeBox<T>(v: T): Box<T>;
declare function overloadMany(x: "a"): 1;
declare function overloadMany(x: "b"): 2;
declare function overloadMany(x: "c"): 3;
declare function overloadMany(x: "d"): 4;
declare function overloadMany(x: "e"): 5;
declare function overloadMany(x: "f"): 6;
declare function overloadMany(x: "g"): 7;
declare function overloadMany(x: "h"): 8;
declare function overloadMany(x: "i"): 9;
declare function overloadMany(x: string): number;
interface OverloadedIface {
	callMe(x: "a"): 1;
	callMe(x: "b"): 2;
	callMe(x: "c"): 3;
	callMe(x: "d"): 4;
	callMe(x: "e"): 5;
	callMe(x: "f"): 6;
	callMe(x: "g"): 7;
	callMe(x: "h"): 8;
	callMe(x: "i"): 9;
	callMe(x: string): number;
}
declare const ovObj: OverloadedIface;
type CycBox<T> = {
	item: T;
	wrap<U>(fn: (v: T) => U): CycBox<U>;
};
declare function makeCyc<T>(v: T): CycBox<T>;
'
	mut files := {
		'shared_api.d.ts': dts_src
	}
	for wi in 0 .. 4 {
		files['worker_${wi}.ts'] = '
const b${wi} = makeBox(${wi}).map((x) => x + 1).filter((x) => x > 0);
const v${wi}: number = b${wi}.value;
const o1_${wi}: 1 = overloadMany("a");
const o9_${wi}: 9 = ovObj.callMe("i");
const dyn${wi}: unknown = v${wi};
const s${wi}: string = b${wi}.isString(dyn${wi}) ? dyn${wi} : "";
const c${wi} = makeCyc(${wi}).wrap((x) => String(x));
const cv${wi}: string = c${wi}.item;
export { v${wi}, o1_${wi}, o9_${wi}, s${wi}, cv${wi} };
'
	}
	res_single := w41_check_files(files, .single_threaded, 1)
	assert res_single.diagnostics.len == 0, 'expected 0 single diags, got ${res_single.diagnostics.map(it.message)}'
	res_par := w41_check_files(files, .parallel, 4)
	assert res_par.diagnostics.len == 0, 'expected 0 parallel diags, got ${res_par.diagnostics.map(it.message)}'
	res_fast := w41_check_files(files, .fast, 4)
	assert res_fast.diagnostics.len == 0, 'expected 0 fast diags, got ${res_fast.diagnostics.map(it.message)}'
}

fn test_w41_dts_signature_error_parity_and_infer_object_many_props() {
	dts_src := '
interface BigTarget<T> {
	p01: number; p02: number; p03: number; p04: number; p05: number;
	p06: number; p07: number; p08: number; p09: number; p10: number;
	p11: number; p12: number; p13: number; p14: number; p15: number;
	p16: number; p17: number; p18: number; p19: number; p20: number;
	payload: T;
	transform<R>(cb: (x: T) => R): BigTarget<R>;
}
declare function pickPayload<T>(obj: BigTarget<T>): T;
'
	ts_src := '
declare const srcObj: BigTarget<"ok">;
export const okVal: "ok" = pickPayload(srcObj);
export const badVal: number = pickPayload(srcObj);
'
	files := {
		'big_target.d.ts': dts_src
		'consumer.ts':     ts_src
	}
	r_single := w41_check_files(files, .single_threaded, 1)
	r_fast := w41_check_files(files, .fast, 4)
	assert r_single.diagnostics.len == 1, 'expected 1 single diag, got ${r_single.diagnostics.map(it.message)}'
	assert r_fast.diagnostics.len == 1, 'expected 1 fast diag, got ${r_fast.diagnostics.map(it.message)}'
	assert r_single.diagnostics[0].code == 2322
	assert r_fast.diagnostics[0].code == 2322
}
