module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn st_check_files(files map[string]string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut fid_by_name := map[string]mem.FileId{}
	mut next_fid := u32(1)
	for name, src in files {
		sk := ast.script_kind_from_file_name(name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      '/proj/${name}'
		}, src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(next_fid)
		fid_by_name[name] = mem.FileId(next_fid)
		next_fid++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := sf.tree.literal_text(imp)
			if spec.starts_with('./') {
				cand := spec[2..] + '.ts'
				if tfid := fid_by_name[cand] {
					key := (u64(u32(sf.file_id)) << 32) | u64(u32(imp))
					resolved_imports[key] = tfid
				}
			}
		}
	}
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

fn st_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	return st_check_files({
		name: src
	}, opts)
}

fn st_opts(strict bool) tsmod.CompilerOptions {
	mut opts := tsmod.CompilerOptions{}
	if strict {
		opts.strict = .ts_true
		opts.no_implicit_any = .ts_true
		opts.strict_null_checks = .ts_true
	}
	return opts
}

fn test_partial_deep_alias_conditional_intersection() {
	src := '
interface Router<TCtx> { _ctx: TCtx; }
type InferCtx<TRouter> = TRouter extends Router<infer C> ? C : never;
type PartialIf<TCond extends boolean, TType> = TCond extends true ? Partial<TType> : TType;
type CreateCtxCb<TCtx, TFn extends (...args: any[]) => any> = PartialIf<
	object extends TCtx ? true : false,
	{ createContext: TFn }
>;
interface BaseOpts<TRouter> {
	router: TRouter;
	onError?: (err: string) => void;
}
type Layer1<TRouter> = BaseOpts<TRouter> &
	CreateCtxCb<InferCtx<TRouter>, (it: { req: number }) => string> & {
		middleware?: () => void;
	};
type Layer2<TRouter> = Layer1<TRouter> & { basePath?: string };
type TopOpts<TRouter> = Layer2<TRouter>;

function run<TRouter extends Router<any>>(
	router: TRouter,
	opts?: { server?: Partial<TopOpts<TRouter>> },
) {
	const overrides: Partial<TopOpts<TRouter>> = opts?.server ?? {};
	const fn = opts?.server?.createContext;
	const it_res = fn?.({ req: 1 });
	return [overrides, it_res];
}
'
	res := st_check_src('deep_partial.ts', src, st_opts(true))
	assert !res.diagnostics.any(it.code == 2339 || it.code == 7006), 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_partial_union_and_nested_mapped() {
	src := '
type Nested<T> = Partial<Partial<{ a: T; b: string }>>;
type UnionOpts<T> = Partial<{ kind: "a"; val: T } | { kind: "b"; count: number }>;
function f<T>(n: Nested<T>, u: UnionOpts<T>) {
	const a: T | undefined = n.a;
	const k: "a" | "b" | undefined = u.kind;
	return [a, k];
}
'
	res := st_check_src('partial_union.ts', src, st_opts(true))
	assert !res.diagnostics.any(it.code == 2339 || it.code == 2322), 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_typeof_uninstantiated_namespace_ts2708_and_namespace_as_type_ts2709() {
	src := '
namespace Outer {
	export namespace instantiated {
		export class C {}
	}
	export namespace uninstantiated {
		export interface P {}
	}
}
import importInst = Outer.instantiated;
import importUninst = Outer.uninstantiated;
var x1: typeof importInst.C = importInst.C;
var x2: importInst.C = new x1();
var x3: typeof importUninst.P;
var x4: Outer = Outer;
var x6: typeof importUninst;
'
	res := st_check_src('typeof_ns.ts', src, st_opts(false))
	mut c2708 := 0
	mut c2709 := 0
	for d in res.diagnostics {
		if d.code == 2708 {
			c2708++
		} else if d.code == 2709 {
			c2709++
		}
	}
	assert c2708 == 2, 'expected 2 TS2708 diagnostics, got: ${res.diagnostics}'
	assert c2709 == 1, 'expected 1 TS2709 diagnostic, got: ${res.diagnostics}'
	assert !res.diagnostics.any(it.code == 2304), 'unexpected TS2304: ${res.diagnostics}'
}

fn test_static_member_class_type_parameter_ts2302() {
	src := '
class Foo<T> {
	static P: T;
	static m<T>(x: T): T { return x; }
}
'
	res := st_check_src('static_tp.ts', src, st_opts(false))
	assert res.diagnostics.any(it.code == 2302), 'expected TS2302, got: ${res.diagnostics}'
	assert !res.diagnostics.any(it.code == 2304), 'unexpected TS2304: ${res.diagnostics}'
}

fn test_namespace_merged_with_import_alias_ts2694() {
	files := {
		'file1.ts': 'export namespace Library { export type Bar = { a: number }; }'
		'file2.ts': '
import * as Lib from "./file1";
namespace Lib {
	export const foo: string = "";
}
var y: string = Lib.foo;
var x: Lib.Bar;
'
	}
	mut opts := st_opts(false)
	opts.module = .commonjs
	res := st_check_files(files, opts)
	assert res.diagnostics.any(it.code == 2694), 'expected TS2694, got: ${res.diagnostics}'
	assert !res.diagnostics.any(it.code == 2304), 'unexpected TS2304: ${res.diagnostics}'
}

fn test_unresolved_external_module_alias_suppresses_qualified_type_ts2304() {
	src := '
import M2 = require("missing_mod");
class C1<T> {}
class Test1 extends C1<M2.M2C> {}
'
	mut opts := st_opts(false)
	opts.module = .commonjs
	res := st_check_src('missing_imp.ts', src, opts)
	assert !res.diagnostics.any(it.code == 2304 || it.code == 2503), 'unexpected TS2304/TS2503: ${res.diagnostics}'
}

fn test_missing_namespace_in_qualified_type_ts2503() {
	src := '
declare function tag(): JSX.Element;
const r = tag();
'
	res := st_check_src('missing_ns.ts', src, st_opts(false))
	assert res.diagnostics.any(it.code == 2503 && it.message.contains("'JSX'")), 'expected TS2503 JSX, got: ${res.diagnostics}'
	assert !res.diagnostics.any(it.code == 2304), 'unexpected TS2304: ${res.diagnostics}'
}

fn test_type_literal_implicit_any_ts7008() {
	src := '
var person1: { name, id };
'
	res := st_check_src('tl_any.ts', src, st_opts(true))
	mut c7008 := 0
	for d in res.diagnostics {
		if d.code == 7008 {
			c7008++
		}
	}
	assert c7008 == 2, 'expected 2 TS7008 diagnostics, got: ${res.diagnostics}'
}

fn test_static_private_field_not_inherited_into_subclass_ctor() {
	src := '
class A {
	static #foo: number;
	static #bar: number;
	constructor() {
		A.#foo = 3;
		B.#foo;
		B.#bar;
	}
}
class B extends A {
	static #foo: string;
}
'
	res := st_check_src('priv_static.ts', src, st_opts(true))
	assert res.diagnostics.any(it.code == 18013), 'expected TS18013, got: ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2339), 'expected TS2339, got: ${res.diagnostics}'
}
