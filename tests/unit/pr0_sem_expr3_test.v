module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct Pr0SemExpr3File {
	name string
	src  string
}

fn pr0e3_check_files(files []Pr0SemExpr3File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut resolved_imports := map[u64]mem.FileId{}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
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

fn pr0e3_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn pr0e3_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		no_implicit_this:   .ts_true
		target:             .es2022
		module:             .commonjs
	}
}

fn pr0e3_non_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
		no_implicit_any:    .ts_false
		no_implicit_this:   .ts_false
		target:             .es2015
		module:             .commonjs
	}
}

fn pr0e3_check_all_modes(files []Pr0SemExpr3File, opts tsmod.CompilerOptions, expected_codes []int) {
	r_single := pr0e3_check_files(files, opts, .single_threaded, 1)
	r_par := pr0e3_check_files(files, opts, .parallel, 4)
	r_fast := pr0e3_check_files(files, opts, .fast, 4)
	assert pr0e3_diag_codes(r_single) == expected_codes, 'single_threaded mismatch: ${r_single.diagnostics}'
	assert pr0e3_diag_codes(r_par) == expected_codes, 'parallel mismatch: ${r_par.diagnostics}'
	assert pr0e3_diag_codes(r_fast) == expected_codes, 'fast mismatch: ${r_fast.diagnostics}'
}

fn test_pr0_sem_expr3_merged_export_alias_conflict_2484() {
	files := [
		Pr0SemExpr3File{'a.ts', 'export class Route<T> { schema!: T; }'},
		Pr0SemExpr3File{'b.ts', 'export { Route } from "./a";\nexport declare namespace Route { export type Schema = { value: number }; }'},
		Pr0SemExpr3File{'c.ts', 'export { Route as Factory } from "./b";\nexport declare namespace Factory { export type Options = { enabled: boolean }; }'},
	]
	r := pr0e3_check_files(files, pr0e3_strict_opts(), .single_threaded, 1)
	assert r.diagnostics.len == 1, 'expected only c.ts TS2484, got ${r.diagnostics}'
	assert r.diagnostics[0].code == 2484
	assert r.diagnostics[0].file_name == 'c.ts'
}

fn test_pr0_sem_expr3_merged_import_namespace_conflict_2440() {
	files := [
		Pr0SemExpr3File{'file1.ts', 'export namespace Library { export type Bar = { a: number }; }'},
		Pr0SemExpr3File{'file2.ts', 'import * as Lib from "./file1";\nnamespace Lib { export const foo: string = ""; }\nconst ok: string = Lib.foo;\nexport { Lib };'},
	]
	r := pr0e3_check_files(files, pr0e3_strict_opts(), .single_threaded, 1)
	assert r.diagnostics.len == 1, 'expected TS2440 only, got ${r.diagnostics}'
	assert r.diagnostics[0].code == 2440
	assert r.diagnostics[0].file_name == 'file2.ts'
}

fn test_pr0_sem_expr3_static_super_and_this_in_static_members() {
	src := '
class C {
	static a = 1;
	static b = this.a + 1;
}
class D extends C {
	static c = 2;
	static d = this.c + 1;
	static e = super.a + this.c + 1;
	static {
		const f: number = super.a + this.c;
	}
}
'
	pr0e3_check_all_modes([Pr0SemExpr3File{'a.ts', src}], pr0e3_strict_opts(), [])
}

fn test_pr0_sem_expr3_shorthand_and_static_missing_prefix() {
	src := '
const obj = { missingShorthand };
class Box {
	static count = 0;
	inc() {
		count = count + 1;
	}
}
'
	pr0e3_check_all_modes([Pr0SemExpr3File{'a.ts', src}], pr0e3_non_strict_opts(), [
		18004,
		2662,
		2662,
	])
}

fn test_pr0_sem_expr3_new_non_constructable_call_sig_2350_vs_2351() {
	src := '
interface CallableOnly { (): number; }
declare const f: CallableOnly;
new f();
'
	pr0e3_check_all_modes([Pr0SemExpr3File{'a.ts', src}], pr0e3_non_strict_opts(), [2350])
	pr0e3_check_all_modes([Pr0SemExpr3File{'a.ts', src}], pr0e3_strict_opts(), [2351])
}

fn test_pr0_sem_expr3_const_enum_no_object_prototype_access() {
	src := '
const enum Bebra { A = 1 }
const ok: Bebra = Bebra.A;
const bad1 = Bebra.constructor;
const bad2 = Bebra.toString;
const bad3 = Bebra.hasOwnProperty;
'
	pr0e3_check_all_modes([Pr0SemExpr3File{'a.ts', src}], pr0e3_strict_opts(), [2339, 2339, 2339])
}

fn test_pr0_sem_expr3_default_arg_in_fn_expr() {
	src := '
var f = function (a = 3) { return a; };
var x: number = f();
var y: number = f("");
'
	pr0e3_check_all_modes([Pr0SemExpr3File{'a.ts', src}], pr0e3_non_strict_opts(), [2345])
}

fn test_pr0_sem_expr3_generic_conditional_intersection_spread() {
	src := '
type CreateCtx<TCtx, TFn> = undefined extends TCtx ? { createContext?: TFn } : { createContext: TFn };
type Base<T> = { router: T };
type Opts<T> = Base<T> & CreateCtx<T, () => void> & { basePath?: string };
type ReqOpts<T> = Base<T> & CreateCtx<T, () => void> & { req: string };
declare function handle<T>(opts: ReqOpts<T>): void;
function f<T>(opts: Opts<T>) {
	handle({ req: "", ...opts });
}
'
	pr0e3_check_all_modes([Pr0SemExpr3File{'a.ts', src}], pr0e3_strict_opts(), [])
}

fn test_pr0_sem_expr3_super_call_void_computed_prop_and_this_before_super() {
	src := '
class Base {
	bar() { return 0; }
	constructor(arg?: any) {}
}
class Derived extends Base {
	foo() {
		return { [super.bar()]() {} };
	}
	constructor() {
		var x = super(this);
		x = 5;
	}
}
class DerivedArrow extends Base {
	constructor() {
		super(() => this);
		this.bar();
	}
}
'
	pr0e3_check_all_modes([Pr0SemExpr3File{'a.ts', src}], pr0e3_non_strict_opts(), [
		2466,
		17009,
		2322,
	])
}
