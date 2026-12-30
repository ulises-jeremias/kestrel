module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct B6FileSpec {
	name string
	text string
}

fn b6_check_files(specs []B6FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	mut resolved_imports := map[u64]mem.FileId{}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path:      '/proj/${sp.name}'
		}, sp.text, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id {
					sf.tree.literal_text(ms)
				} else {
					''
				}
			}
			norm := spec.trim_left('./')
			for j, cand in specs {
				base := cand.name.all_before_last('.')
				if cand.name == spec || cand.name == norm || base == norm || base == spec {
					key := (u64(u32(sf.file_id)) << 32) | u64(u32(imp))
					resolved_imports[key] = sfs[j].file_id
					break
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
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res
}

fn b6_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	return b6_check_files([B6FileSpec{ name: name, text: src }], opts)
}

fn test_b6_decorators_on_computed_properties_ts1166_ts1206() {
	src := '
declare const Symbol: { readonly toStringTag: unique symbol };
function x(o: object, k: any) {}
function foo(): string { return "k"; }
const fieldNameA: string = "a";

class A {
    @x ["property"]: any;
    @x [Symbol.toStringTag]: any;
    [foo()]: any;
    @x [foo()]: any;
    [fieldNameA]: any;
    @x [fieldNameA]: any;
}

void class B {
    @x ["property"]: any;
    [foo()]: any;
    @x [foo()]: any;
    @x ["some" + "method"]() {}
};
'
	mut legacy_opts := tsmod.CompilerOptions{
		experimental_decorators: .ts_true
	}
	res_legacy := b6_check_src('dec.ts', src, legacy_opts)
	c1166 := res_legacy.diagnostics.filter(it.code == 1166)
	c1206 := res_legacy.diagnostics.filter(it.code == 1206)
	assert c1166.len == 3, 'expected 3 TS1166, got ${c1166}'
	assert c1206.len == 3, 'expected 3 TS1206 on class expression members, got ${c1206}'

	mut native_opts := tsmod.CompilerOptions{
		experimental_decorators: .ts_false
	}
	res_native := b6_check_src('dec_native.ts', '
function dec(v: any, ctx: any) {}
void @dec class C {
    @dec prop: number = 1;
    @dec m() {}
};
', native_opts)
	assert res_native.diagnostics.filter(it.code == 1206).len == 0
}

fn test_b6_invalid_non_nullable_types_ts17019_ts17020_ts2355() {
	src := '
function f1(a: string): a is string! { return true; }
function f2(a: string): a is !string { return true; }
function f3(a: string!) {}
function f5(a: !string) {}
function f7(): string! {}
function f8(): !string {}
const a = 1 as any!;
const c = 1 as !any;
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res := b6_check_src('nonnull.ts', src, opts)
	assert res.diagnostics.filter(it.code == 17019).len == 4
	assert res.diagnostics.filter(it.code == 17020).len == 4
	assert res.diagnostics.filter(it.code == 2355).len == 2
}

fn test_b6_semicolons_in_module_declarations_ts1036() {
	src := '
declare namespace ambiModule {
    export interface i1 { };
    export interface i2 { };
}
'
	res := b6_check_src('semi.ts', src, tsmod.CompilerOptions{})
	c1036 := res.diagnostics.filter(it.code == 1036)
	assert c1036.len == 1, 'expected single TS1036 per ambient block, got ${c1036}'
}

fn test_b6_isolated_modules_export_import_uninstantiated_ts1269() {
	opts := tsmod.CompilerOptions{
		isolated_modules: .ts_true
	}
	res := b6_check_files([
		B6FileSpec{
			name: 'jsx.ts'
			text: '
export namespace JSXInternal {
    export type HTMLAttributes = string;
}
'
		},
		B6FileSpec{
			name: 'factory.ts'
			text: '
import { JSXInternal } from "./jsx";
export import JSX = JSXInternal;
'
		},
	], opts)
	assert res.diagnostics.any(it.code == 1269)
}

fn test_b6_overloads_ambient_disagreement_ts2384() {
	src := '
declare namespace M {
    export function f(): void;
}
namespace M {
    export function f() {}
}
declare function EF1(a: number, b: number): number;
function EF1(a: any, b: any) { return a + b; }
'
	res := b6_check_src('ov_amb.ts', src, tsmod.CompilerOptions{})
	c2384 := res.diagnostics.filter(it.code == 2384)
	assert c2384.len == 2, 'expected 2 TS2384, got ${c2384}'
}

fn test_b6_no_implicit_any_ambient_class_and_fn_types() {
	src := '
declare class D_C {
    public pub_f2(x): void;
    public pub_f10: (x) => string;
    private priv_f2(x): void;
    private priv_f10: (x) => string;
    public pub_rest(...r): void;
    private priv_rest(...r): void;
}
'
	opts := tsmod.CompilerOptions{
		no_implicit_any: .ts_true
	}
	res := b6_check_src('amb_any.ts', src, opts)
	assert res.diagnostics.filter(it.code == 7006).len == 3
	assert res.diagnostics.filter(it.code == 7019).len == 1
}

fn test_b6_divergent_accessors_visibility_ts2808() {
	src := '
class Base {
    get PublicProtected() { return 0; }
    protected set PublicProtected(v: number) {}

    protected get ProtectedPublic() { return 0; }
    set ProtectedPublic(v: number) {}

    private get PrivateProtected() { return 0; }
    protected set PrivateProtected(v: number) {}
}
'
	res := b6_check_src('acc.ts', src, tsmod.CompilerOptions{})
	assert res.diagnostics.filter(it.code == 2808).len == 4
}

fn test_b6_missing_return_ts2355_vs_ts2366_and_misc_grammar() {
	res_ret := b6_check_src('ret.ts', '
class Foo {
    emptyRet(): number {}
    partialRet(b: boolean): number {
        if (b) return 1;
    }
}
', tsmod.CompilerOptions{
		strict: .ts_true
	})
	assert res_ret.diagnostics.filter(it.code == 2355).len == 1
	assert res_ret.diagnostics.filter(it.code == 2366).len == 1

	res_mod := b6_check_src('mods.ts', '
module "M" {}
declare module "b:block" {}
declare module "b:/block" {}
', tsmod.CompilerOptions{})
	assert res_mod.diagnostics.filter(it.code == 1035).len == 1
	assert res_mod.diagnostics.filter(it.code == 2436).len == 1

	res_for_with := b6_check_src('for_with.ts', '
declare var ooo: any;
with (ooo) {
    bing = true;
}
var expr: any;
for (var a: number in expr) {}
', tsmod.CompilerOptions{})
	assert res_for_with.diagnostics.any(it.code == 2410)
	assert !res_for_with.diagnostics.any(it.code == 2304)
	assert res_for_with.diagnostics.any(it.code == 2404)
	assert !res_for_with.diagnostics.any(it.code == 2322)
}

fn test_b6_ns_exports_merge_order_extends_null_and_rest_overload() {
	res_ns := b6_check_src('ns_exp.ts', '
export namespace M {
    export var v = 0;
}
const x = 0;
export namespace M {
    export { x };
}
namespace m2a { export var y = 1; }
function m2a() {}
', tsmod.CompilerOptions{})
	assert res_ns.diagnostics.any(it.code == 1194)
	assert res_ns.diagnostics.any(it.code == 2434)

	res_null := b6_check_src('ext_null.ts', '
class D extends null {
    constructor() {}
}
', tsmod.CompilerOptions{})
	assert !res_null.diagnostics.any(it.code == 2415)

	res_rest := b6_check_src('rest_ov.ts', '
function foo1(strs: string[], x: number): string;
function foo1(...stuff: any[]): any { return undefined; }
', tsmod.CompilerOptions{})
	assert !res_rest.diagnostics.any(it.code == 2394)
}
