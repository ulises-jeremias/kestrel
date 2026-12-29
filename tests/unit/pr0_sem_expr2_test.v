module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct Pr0SemExpr2File {
	name string
	src  string
}

fn pr0_expr2_check_files(files []Pr0SemExpr2File, opts tsmod.CompilerOptions) checker.CheckResult {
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
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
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

fn pr0_expr2_count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_nullish_coalesce_always_or_never_nullish_ts2869_ts2871() {
	src := '
declare function fn(): boolean;
declare const obj: { tag?: string };
declare const cond: boolean;

const a = true ?? false;
const b = ((false)) ?? true;
const c = null ?? 1;
const d = ((undefined)) ?? 2;

const ok1 = fn() ?? true;
const ok2 = obj.tag ?? "fallback";
const ok3 = obj.tag! ?? "fallback";
const ok4 = (cond || 0) ?? 1;
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res := pr0_expr2_check_files([Pr0SemExpr2File{
		name: 'nullish_op.ts'
		src:  src
	}], opts)
	assert pr0_expr2_count_code(res.diagnostics, 2869) == 2
	assert pr0_expr2_count_code(res.diagnostics, 2871) == 2
}

fn test_syntactic_truthiness_ts2872_ts2873() {
	src := '
declare const x: number;
const t1 = "str" || true;
const t2 = 42 && x;
const f1 = "" && x;
const f2 = null && x;
const f3 = void 0 || x;
const ok0 = 0 || x;
const ok1 = 1 && x;
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res := pr0_expr2_check_files([Pr0SemExpr2File{
		name: 'truthy.ts'
		src:  src
	}], opts)
	assert pr0_expr2_count_code(res.diagnostics, 2872) == 2
	assert pr0_expr2_count_code(res.diagnostics, 2873) == 3
}

fn test_comma_side_effect_free_ts2695_and_indirect_call() {
	src := '
declare function fn(x: number): number;
declare const holder: { m(this: void, x: number): number };
declare function eval(s: string): unknown;
let a = 1;
const bad1 = (a, 2);
const bad2 = (1 + 2, 3);
const okInc = (a++, 2);
const okCall = (fn(1), 2);
const okIndirect1 = (0, holder.m)(1);
const okIndirect2 = (0, eval)("1");
'
	opts_strict := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_strict := pr0_expr2_check_files([Pr0SemExpr2File{
		name: 'comma.ts'
		src:  src
	}], opts_strict)
	assert pr0_expr2_count_code(res_strict.diagnostics, 2695) == 2

	opts_allow := tsmod.CompilerOptions{
		strict:                 .ts_true
		allow_unreachable_code: .ts_true
	}
	res_allow := pr0_expr2_check_files([Pr0SemExpr2File{
		name: 'comma.ts'
		src:  src
	}], opts_allow)
	assert pr0_expr2_count_code(res_allow.diagnostics, 2695) == 0
}

fn test_computed_property_contextual_index_signature_no_ts7006() {
	src := '
interface String {
	readonly length: number;
}
interface I {
	[s: string]: (x: string) => number;
}
const o: I = {
	[+"foo"](y) {
		return y.length;
	},
	[+"bar"]: (y) => y.length,
};
'
	opts := tsmod.CompilerOptions{
		target:          .es2015
		strict:          .ts_true
		no_implicit_any: .ts_true
	}
	res := pr0_expr2_check_files([Pr0SemExpr2File{
		name: 'comp.ts'
		src:  src
	}], opts)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_element_access_indexability_ts7053_and_valid_cases() {
	src := '
interface Array<T> {
	readonly length: number;
	[n: number]: T;
}
interface Record<K extends string, V> {
	[P in K]: V;
}
declare const unionArrOrRec: any[] | Record<string, any>;
declare const key: string;
const badUnion = unionArrOrRec[key];

const litObj = { 19230: "ok", a: 1 };
const badLit = litObj["0o45436"];
const okLit1 = litObj["19230"];
const okLit2 = litObj[19230];
const okLit3 = litObj["a"];

declare const arr: number[];
const okArr1 = arr[0];
const okArr2 = arr["0"];
const okArr3 = arr["length"];
const okLargeNumProp = { [5.462437423415177e+244]: true };
const okLargeNumRead = okLargeNumProp[5.462437423415177e+244];
declare const flag: boolean;
const badIdx = arr[flag];
'
	opts := tsmod.CompilerOptions{
		strict:          .ts_true
		no_implicit_any: .ts_true
	}
	res := pr0_expr2_check_files([Pr0SemExpr2File{
		name: 'elem.ts'
		src:  src
	}], opts)
	assert pr0_expr2_count_code(res.diagnostics, 7053) == 2
	assert pr0_expr2_count_code(res.diagnostics, 7015) == 1
	mut has_7054 := false
	mut has_2339 := false
	for d in res.diagnostics {
		if d.code == 7053 {
			if d.message_chain.any(it.code == 7054) {
				has_7054 = true
			}
			if d.message_chain.any(it.code == 2339) {
				has_2339 = true
			}
		}
	}
	assert has_7054
	assert has_2339
}

fn test_element_access_strips_null_before_indexability() {
	src := '
interface RegExpExecArray { [n: number]: string; }
declare const maybeArr: RegExpExecArray | null;
const badElem: string = maybeArr[0];
declare const optChain: { items: string[] } | undefined;
const okOpt = optChain?.items[0];
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	res := pr0_expr2_check_files([Pr0SemExpr2File{
		name: 'nullable_elem.ts'
		src:  src
	}], opts)
	assert pr0_expr2_count_code(res.diagnostics, 18047) == 1
	assert pr0_expr2_count_code(res.diagnostics, 7053) == 0
}
