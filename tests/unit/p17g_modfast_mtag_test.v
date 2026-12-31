module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P17gFile {
	name string
	src  string
}

fn p17g_opts(es_module_interop bool) tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		es_module_interop:     if es_module_interop { .ts_true } else { .ts_false }
		target:                .es2020
		module:                .esnext
	}
}

fn p17g_check(files []P17gFile, es_module_interop bool, mode checker.CheckExecutionMode) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	opts := p17g_opts(es_module_interop)
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	mut res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         if mode == .single_threaded { 1 } else { 2 }
		has_explicit_checkers: true
	})
	for di in 0 .. res.diagnostics.len {
		res.diagnostics[di].message = res.diagnostics[di].message.clone()
		for ai in 0 .. res.diagnostics[di].message_args.len {
			res.diagnostics[di].message_args[ai] = res.diagnostics[di].message_args[ai].clone()
		}
	}
	env.free()
	for i in 0 .. bfs.len {
		mut mbf := unsafe { bfs[i] }
		mbf.free()
		unsafe {
			free(bfs[i])
		}
		mut msf := unsafe { sfs[i] }
		msf.free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res.diagnostics
}

fn p17g_count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn p17g_lib_dts() string {
	return '
interface Object {}
interface Function {}
interface String { length: number; }
interface Number {}
interface Boolean {}
interface Array<T> { length: number; }
declare namespace GlobalNS {
	export const count: number;
	export namespace Inner {
		export function make(x: string): { ok: boolean };
	}
}
declare namespace TypeOnlyNS {
	export type Flag = boolean;
	export interface Shape { id: string; }
}
declare const Merged: { val: number };
declare namespace Merged {
	export const extra: string;
	export type OnlyType = number;
}
declare const GlobalVal: { ok: number };
'
}

fn test_p17g_namespaces_modules_aliases_and_export_eq() {
	files := [
		P17gFile{
			name: 'lib.d.ts'
			src:  p17g_lib_dts()
		},
		P17gFile{
			name: 'ns_mod.ts'
			src:  '
export const num = 42;
export const obj = { nested: { label: "ok" } };
export function greet(s: string): number { return s.length; }
export namespace Sub {
	export const flag = true;
}
'
		},
		P17gFile{
			name: 'cjs_mod.d.ts'
			src:  '
declare function cjsFn(x: number): string;
declare namespace cjsFn {
	export const version: number;
}
export = cjsFn;
'
		},
		P17gFile{
			name: 'alias_val.ts'
			src:  '
export const req = {
	headers: {
		get(name: string): string { return name; }
	}
};
'
		},
		P17gFile{
			name: 'type_mod.ts'
			src:  'export interface GlobalVal { onlyType: string; }'
		},
		P17gFile{
			name: 'type_shadow.ts'
			src:  '
import type { GlobalVal } from "./type_mod";
const t: GlobalVal = { onlyType: "x" };
const v: number = GlobalVal.ok;
void t; void v;
'
		},
		P17gFile{
			name: 'main.ts'
			src:  '
import * as NS from "./ns_mod";
import * as CJS from "./cjs_mod";
import type * as TypeNS from "./ns_mod";
import { req } from "./alias_val";

// Namespace & module fast paths
const n1: number = NS.num;
const n2: number = NS.greet("hi");
const n3: boolean = NS.Sub.flag;
const n4: string = NS.obj.nested.label;
const badNS: string = NS.num;

// Merged ambient const + namespace
const m1: number = Merged.val;
const m2: string = Merged.extra;
const m3 = Merged.OnlyType;

// Global namespace and globalThis chained access
const g1: number = GlobalNS.count;
const g2: boolean = GlobalNS.Inner.make("a").ok;
const g3: number = globalThis.GlobalNS.count;

// Type-only namespace used as value
const t1 = TypeOnlyNS.Flag;
const t2 = TypeNS.num;

// export = with esModuleInterop (must preserve original alias sym_id!)
const c1: string = CJS(1);
const c2: number = CJS.version;
const badCjs: string = CJS.version;

// Imported non-module alias chained property access
const h1: string = req.headers.get("accept");
const badH1: number = req.headers.get("accept");

// Enum and merged enum+namespace
enum Color { Red = 1, Blue = 2 }
const e1: Color = Color.Red;
enum MergedEnum { A = 1 }
namespace MergedEnum {
	export const tag = "merged";
}
const e2: MergedEnum = MergedEnum.A;
const e3: string = MergedEnum.tag;

// Undefined root access
const u1 = undefined.foo;

void n1; void n2; void n3; void n4; void badNS;
void m1; void m2; void m3;
void g1; void g2; void g3;
void t1; void t2;
void c1; void c2; void badCjs;
void h1; void badH1;
void e1; void e2; void e3; void u1;
'
		},
	]
	for mode in [checker.CheckExecutionMode.single_threaded, checker.CheckExecutionMode.parallel,
		checker.CheckExecutionMode.fast] {
		diags := p17g_check(files, true, mode)
		assert p17g_count_code(diags, 2322) == 3, 'mode=${mode} expected 3 TS2322, got ${p17g_count_code(diags, 2322)}: ${diags.map(it.code)}'
		assert p17g_count_code(diags, 2339) >= 1, 'mode=${mode} expected TS2339 for Merged.OnlyType, got ${diags.map(it.code)}'
		assert p17g_count_code(diags, 2708) >= 1, 'mode=${mode} expected TS2708 for TypeOnlyNS.Flag, got ${diags.map(it.code)}'
		assert p17g_count_code(diags, 18048) >= 1, 'mode=${mode} expected TS18048 for undefined.foo, got ${diags.map(it.code)}'
	}
}

fn test_p17g_chained_non_ident_roots_tdz_and_flow() {
	files := [
		P17gFile{
			name: 'lib.d.ts'
			src:  p17g_lib_dts()
		},
		P17gFile{
			name: 'chains.ts'
			src:  '
class Holder {
	a: { b: { c: number } } = { b: { c: 1 } };
	read(): number {
		return this.a.b.c;
	}
	readBad(): string {
		return this.a.b.c;
	}
}

class Child extends Holder {
	readSuper(): number {
		return super.read();
	}
}

function make() {
	return { a: { b: { c: { d: { e: 7 } } } } };
}
const callChainOk: number = make().a.b.c.d.e;
const callChainBad: string = make().a.b.c.d.e;

// Long identifier-rooted chain (>4 depth)
const deep = { a: { b: { c: { d: { e: { f: 9 } } } } } };
const deepOk: number = deep.a.b.c.d.e.f;
const deepBad: string = deep.a.b.c.d.e.f;

// Flow narrowing on direct identifier base
function checkNarrow(x: { kind: string } | null): string {
	if (x !== null) {
		return x.kind;
	}
	return x.kind;
}

// TDZ detection when reusing sym_id directly
const tdzUse = later.val;
const later = { val: 1 };

// Local variable shadows outer namespace of same name
namespace Shadowed {
	export const fromNs: string = "ns";
}
function withShadow(Shadowed: { fromLocal: number }): number {
	return Shadowed.fromLocal;
}
function withShadowBad(Shadowed: { fromLocal: number }): number {
	return Shadowed.fromNs;
}

// Unknown root identifier
const missing = noSuchObj.prop;

// Inner type-only symbol must not shadow outer value operand in mtag=1 reuse
const TypeShadow = { ok: 123 };
function useTypeShadow(): number {
	interface TypeShadow { bad: string; }
	const x: TypeShadow = { bad: "s" };
	void x;
	return TypeShadow.ok;
}

// Element access root
const arr: Array<{ a: { b: number } }> = [];
const elemOk: number = arr[0].a.b;

void callChainOk; void callChainBad;
void deepOk; void deepBad;
void checkNarrow;
void tdzUse; void later;
void Shadowed.fromNs; void withShadow; void withShadowBad;
void missing; void useTypeShadow; void elemOk;
'
		},
	]
	for mode in [checker.CheckExecutionMode.single_threaded, checker.CheckExecutionMode.parallel,
		checker.CheckExecutionMode.fast] {
		diags := p17g_check(files, true, mode)
		assert p17g_count_code(diags, 2322) == 3, 'mode=${mode} expected 3 TS2322, got ${p17g_count_code(diags, 2322)}: ${diags.map(it.code)}'
		assert p17g_count_code(diags, 18047) == 1, 'mode=${mode} expected 1 TS18047 for x.kind after null check, got ${diags.map(it.code)}'
		assert p17g_count_code(diags, 2448) == 1, 'mode=${mode} expected 1 TS2448 for TDZ later.val, got ${diags.map(it.code)}'
		assert p17g_count_code(diags, 2339) == 1, 'mode=${mode} expected 1 TS2339 for shadowed Shadowed.fromNs, got ${diags.map(it.code)}'
		assert p17g_count_code(diags, 2304) == 1, 'mode=${mode} expected 1 TS2304 for noSuchObj.prop, got ${diags.map(it.code)}'
	}
}
