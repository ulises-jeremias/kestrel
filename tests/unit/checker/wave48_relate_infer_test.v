module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w48_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w48_obj_literal_complex_and_calls() {
	src := '
interface CtxObj {
	handle(x: number, y?: string): boolean;
	count: number;
}
declare const cond: boolean;
declare const extra: { opt?: string } | { b: boolean };
const built: CtxObj = {
	handle(x, y = "ok") {
		return x > y.length;
	},
	get count() {
		return 1;
	},
	...(cond ? { opt: "yes" } : {}),
	...(extra),
};
const ctxFnRes = ((a: number, b: number) => a + b)(10, 20);
const sumOk: number = ctxFnRes;

class Base<T> {
	val: T;
	constructor(v: T) { this.val = v; }
}
class Derived extends Base<string> {
	constructor(s: string) {
		super(s);
	}
}
declare const maybeFn: ((n: number) => string) | undefined;
const optCall = maybeFn?.(42);
const optOk: string | undefined = optCall;
const optBad: string = optCall;
'
	res_s := w48_check_files({
		'obj_calls.ts': src
	}, .single_threaded, 1)
	res_f := w48_check_files({
		'obj_calls.ts': src
	}, .fast, 2)
	assert res_s.diagnostics.len == 1, 'expected 1 error, got ${res_s.diagnostics.map(it.message)}'
	assert res_f.diagnostics.len == 1, 'expected 1 error in fast mode, got ${res_f.diagnostics.map(it.message)}'
}

fn test_w48_tr_members_relater_l1_and_sig_inference() {
	src := '
interface SmallRec<T> { a: T; b: number; }
interface BigRec<T> {
	k01: T; k02: number; k03: string; k04: boolean; k05: number;
	k06: string; k07: boolean; k08: number; k09: string; k10: boolean;
	k11: number; k12: string; k13: boolean; k14: number; k15: string;
	k16: boolean; k17: number;
	(x: T): T;
}
declare const sr: SmallRec<string>;
const srOk: string = sr.a;
declare const br: BigRec<boolean>;
const brOk: boolean = br(true);
const brK17: number = br.k17;

function mapOne<A, B>(fn: (a: A) => B, val: A): B { return fn(val); }
const m1 = mapOne((x: number) => x > 0, 5);
const m1Ok: boolean = m1;

type Tup = [number, number];
declare const tup: Tup;
const arrOk: readonly number[] = tup;
const arrBad: string[] = tup;
'
	res_s := w48_check_files({
		'tr_rel.ts': src
	}, .single_threaded, 1)
	res_f := w48_check_files({
		'tr_rel.ts': src
	}, .fast, 2)
	assert res_s.diagnostics.len == 1, 'expected 1 error, got ${res_s.diagnostics.map(it.message)}'
	assert res_f.diagnostics.len == 1, 'expected 1 error in fast mode, got ${res_f.diagnostics.map(it.message)}'
}
