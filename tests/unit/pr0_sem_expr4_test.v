module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn pr0e4_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
	return res
}

fn pr0e4_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		target:             .es2022
		module:             .commonjs
	}
}

fn test_narrow_assignability_router_vs_record_union() {
	src := '
interface Router { _def: { router: true }; createCaller(): void }
function isRouter(v: unknown): v is Router { return true; }
function resolve<TRouter extends Router>(mod: TRouter | { [key: string]: TRouter }): TRouter {
	if (isRouter(mod)) {
		return mod;
	}
	return Object.values(mod)[0] as TRouter;
}
'
	res := pr0e4_check_src('router_narrow.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_union_generic_intersection_spread() {
	src := '
type ErrResp = { error: string; id?: string | null };
type JsonRpcErrResp = { error: string; id: string | null; jsonrpc: "2.0" };
type OkResp = { result: { data: string }; id?: string | null };
type JsonRpcOkResp = { result: { data: string }; id: string | null; jsonrpc: "2.0" };
type AnyResp = ErrResp | JsonRpcErrResp | OkResp | JsonRpcOkResp;

function transform<T extends AnyResp>(item: T): T {
	if ("error" in item) {
		return {
			...item,
			error: item.error,
		};
	}
	return item;
}
'
	res := pr0e4_check_src('spread_union_inter.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_module_scoping_var_no_false_ts2454() {
	src := '
namespace M {
	var outer: number;
	export function f() {
		var inner = outer;
		return inner;
	}
	namespace X {
		var inner2 = outer;
	}
}
function blockScoped() {
	let uninit: number;
	return uninit + 1;
}
'
	res := pr0e4_check_src('mod_scope.ts', src, pr0e4_strict_opts())
	ts2454 := res.diagnostics.filter(it.code == 2454)
	assert ts2454.len == 1, 'expected 1 TS2454 on let uninit only, got: ${res.diagnostics}'
	assert ts2454[0].message.contains('uninit'), 'got ${ts2454[0]}'
}

fn test_unreachable_flow_returns_declared_type_under_non_strict() {
	src := '
function f() {
	for (let x; false;) {
		x = x + 2;
	}
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
		no_implicit_any:    .ts_false
		target:             .es2015
		module:             .commonjs
	}
	res := pr0e4_check_src('unreach_var.ts', src, opts)
	assert res.diagnostics.len == 0, 'expected 0 diagnostics, got: ${res.diagnostics}'
}

fn test_control_flow_no_implicit_any_closure_ts7034_ts7005() {
	src := '
declare const cond: boolean;
function f_ok() {
	let x;
	if (cond) x = 1;
	if (cond) x = "hello";
	const y = x;
	return y;
}
function f_decl() {
	let x;
	if (cond) x = 1;
	if (cond) x = "hello";
	function inner() {
		return x;
	}
	return inner;
}
function f_arrow() {
	let x;
	if (cond) x = 1;
	const inner = () => x;
	return inner;
}
'
	res := pr0e4_check_src('evolving_closure.ts', src, pr0e4_strict_opts())
	ts7034 := res.diagnostics.filter(it.code == 7034)
	ts7005 := res.diagnostics.filter(it.code == 7005)
	assert ts7034.len == 2, 'expected 2 TS7034, got: ${res.diagnostics}'
	assert ts7005.len == 2, 'expected 2 TS7005, got: ${res.diagnostics}'
}

fn test_constructor_equality_narrowing() {
	src := '
interface Function {}
interface Object { constructor: Function }
interface Number { constructor: Function }
class C1 {
	property1!: string;
}
declare let v: C1 | number;
if (v.constructor === C1) { const s: string = v.property1; }
if (v["constructor"] == C1) { const s: string = v.property1; }
if (C1 === v.constructor) { const s: string = v.property1; }
if (C1 == v["constructor"]) { const s: string = v.property1; }
if (v.constructor !== C1) { v.property1; }
'
	res := pr0e4_check_src('ctor_narrow.ts', src, pr0e4_strict_opts())
	ts2339 := res.diagnostics.filter(it.code == 2339)
	assert res.diagnostics.len == 1 && ts2339.len == 1, 'expected single TS2339 on !== branch, got: ${res.diagnostics}'
}

fn test_unknown_property_access_ts18046_span() {
	src := '
function f(err: unknown) {
	return err.toString();
}
'
	res := pr0e4_check_src('unknown_prop.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.len == 1, 'expected 1 TS18046, got: ${res.diagnostics}'
	assert res.diagnostics[0].code == 18046
	assert res.diagnostics[0].message.contains("'err'"), 'got ${res.diagnostics[0]}'
}

fn test_forward_ref_class_properties_ts2729_ts2448() {
	src := '
class Test {
	_b = this._a;
	_a = 3;
	static _B = Test._A;
	static _A = 3;
	m() {
		let a = b;
		let b = 3;
		return a;
	}
}
'
	res := pr0e4_check_src('fwd_ref.ts', src, pr0e4_strict_opts())
	ts2339 := res.diagnostics.filter(it.code == 2339)
	ts2729 := res.diagnostics.filter(it.code == 2729)
	ts2448 := res.diagnostics.filter(it.code == 2448)
	ts2454 := res.diagnostics.filter(it.code == 2454)
	assert ts2339.len == 0, 'unexpected TS2339: ${ts2339}'
	assert ts2729.len == 2, 'expected 2 TS2729, got: ${res.diagnostics}'
	assert ts2448.len == 1, 'expected 1 TS2448, got: ${res.diagnostics}'
	assert ts2454.len == 1, 'expected 1 TS2454, got: ${res.diagnostics}'
}

fn test_iterator_extra_parameters_ts2488() {
	src := '
const iter = {
	*[Symbol.iterator](_: number) {
		yield 0;
	}
};
function* g() {
	yield* iter;
	return [...iter];
}
'
	res := pr0e4_check_src('iter_extra.ts', src, pr0e4_strict_opts())
	ts2488 := res.diagnostics.filter(it.code == 2488)
	assert ts2488.len == 2, 'expected 2 TS2488, got: ${res.diagnostics}'
}

fn test_union_missing_prop_ts2339_message() {
	src := '
class C1 { property1!: string; }
declare let v: C1 | number;
v.property1;
'
	res := pr0e4_check_src('union_prop_msg.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.len == 1, 'expected 1 TS2339, got: ${res.diagnostics}'
	assert res.diagnostics[0].code == 2339
	assert res.diagnostics[0].message.contains('number | C1')
		|| res.diagnostics[0].message.contains('C1 | number'), 'got ${res.diagnostics[0].message}'
}

fn test_dynamic_import_specifier_and_module_errors() {
	src := '
const p = import(undefined);
'
	res_es2020 := pr0e4_check_src('dyn_imp1.ts', src, tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2020
		module: .es2020
	})
	assert res_es2020.diagnostics.any(it.code == 7036), 'expected TS7036, got: ${res_es2020.diagnostics}'

	res_es2015 := pr0e4_check_src('dyn_imp2.ts', 'import("./a");', tsmod.CompilerOptions{
		strict: .ts_true
		target: .esnext
		module: .es2015
	})
	assert res_es2015.diagnostics.any(it.code == 1323), 'expected TS1323, got: ${res_es2015.diagnostics}'
}

fn test_delete_private_identifier_ts18011_ts2790() {
	src := '
class A {
	#v = 1;
	constructor() {
		delete this.#v;
	}
}
'
	res := pr0e4_check_src('del_priv.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.any(it.code == 18011), 'expected TS18011, got: ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2790), 'expected TS2790, got: ${res.diagnostics}'
}

fn test_class_tdz_ts2449() {
	src := '
var before: C = new C();
class C {}
var after: C = new C();
'
	res := pr0e4_check_src('cls_tdz.ts', src, pr0e4_strict_opts())
	ts2449 := res.diagnostics.filter(it.code == 2449)
	assert res.diagnostics.len == 1 && ts2449.len == 1, 'expected single TS2449 on new C(), got: ${res.diagnostics}'
}

fn test_class_unannotated_prop_ts7008() {
	src := '
class D extends null {
	private _t;
	constructor() {
		this._t;
	}
}
'
	res := pr0e4_check_src('prop_7008.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.any(it.code == 7008), 'expected TS7008, got: ${res.diagnostics}'
}

fn test_computed_error_prop_does_not_create_synthetic_member() {
	src := '
interface SymbolConstructor {}
declare var Symbol: SymbolConstructor;
var obj = { [Symbol.nonsense]: 0 };
obj = {};
'
	res := pr0e4_check_src('sym_err_prop.ts', src, pr0e4_strict_opts())
	assert !res.diagnostics.any(it.code == 2741), 'unexpected TS2741: ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2339), 'expected TS2339 on Symbol.nonsense: ${res.diagnostics}'
}

fn test_object_literal_accessor_ts1049_ts1118() {
	src := '
var x = {
	set [1 + 1]() {},
	get foo() { return 1; },
	get foo() { return 2; }
};
'
	res := pr0e4_check_src('obj_acc.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.any(it.code == 1049), 'expected TS1049, got: ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 1118), 'expected TS1118, got: ${res.diagnostics}'
}

fn test_private_identifier_nested_shadowing_ts18014() {
	src := '
class Base {
	#x() {}
	constructor() {
		class Derived {
			#x() {}
			testBase(x: Base) {
				return x.#x;
			}
		}
	}
}
'
	res := pr0e4_check_src('priv_shadow.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.any(it.code == 18014), 'expected TS18014, got: ${res.diagnostics}'
}

fn test_private_identifier_outside_class_ts18013() {
	src := '
const C = class {
	#field = 1;
	#method() { return 2; }
};
const inst = new C();
inst.#field;
inst.#method();
'
	res := pr0e4_check_src('priv_18013.ts', src, pr0e4_strict_opts())
	ts18013 := res.diagnostics.filter(it.code == 18013)
	assert ts18013.len == 2, 'expected 2 TS18013, got: ${res.diagnostics}'
}

fn test_static_prop_computed_accessor_no_false_ts2729() {
	src := '
class D {
	static C = {
		[D.D]: 1,
		...{ get [D.D]() { return 0; } }
	};
	static D = "";
}
'
	res := pr0e4_check_src('prop_init_acc.ts', src, pr0e4_strict_opts())
	ts2729 := res.diagnostics.filter(it.code == 2729)
	assert ts2729.len == 1, 'expected 1 TS2729 on [D.D]: 1 only, got: ${res.diagnostics}'
}

fn test_static_private_getter_without_setter_ts2540() {
	src := '
class A1 {
	static get #prop() { return ""; }
	static set #prop(param: string) {}
	static get #roProp() { return ""; }
	constructor() {
		A1.#prop = "";
		A1.#roProp = "";
	}
}
'
	res := pr0e4_check_src('priv_static_acc.ts', src, pr0e4_strict_opts())
	ts2540 := res.diagnostics.filter(it.code == 2540)
	assert ts2540.len == 1, 'expected 1 TS2540 on A1.#roProp, got: ${res.diagnostics}'
}

fn test_array_destructuring_assignment_iterable_and_tuple() {
	src := '
class Bar { x = 1; }
class Foo extends Bar { y = 2; }
class FooIterator {
	next() {
		return { value: new Foo(), done: false };
	}
	[Symbol.iterator]() { return this; }
}
var a: Bar, b: Bar;
[a, b] = new FooIterator();
var tup: [] = [];
var c: any;
[c] = tup;
'
	mut opts := pr0e4_strict_opts()
	opts.strict_property_initialization = .ts_false
	res := pr0e4_check_src('arr_destr.ts', src, opts)
	ts2322 := res.diagnostics.filter(it.code == 2322)
	assert ts2322.len == 0, 'expected 0 TS2322, got: ${res.diagnostics}'
	ts2493 := res.diagnostics.filter(it.code == 2493)
	assert ts2493.len == 1, 'expected 1 TS2493 on tuple destructure, got: ${res.diagnostics}'
}

fn test_construct_signature_implicit_any_ts7013_when_resolved() {
	src := '
interface Entry {
	new ();
}
function mk(e: Entry) {
	return new e();
}
'
	res := pr0e4_check_src('ctor_sig_7013.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.any(it.code == 7013), 'expected TS7013, got: ${res.diagnostics}'
}

fn test_computed_prop_super_and_tparam_when_resolved() {
	src := '
function foo<T>() { return ""; }
class Base { bar() { return 0; } }
class C extends Base {
	a = 1;
	[super.bar()]() {}
}
class D<T> {
	a = 1;
	[foo<T>()]() {}
}
function use(c: C, d: D<number>) {
	return [c.a, d.a];
}
'
	res := pr0e4_check_src('comp_decl.ts', src, pr0e4_strict_opts())
	assert res.diagnostics.any(it.code == 2466), 'expected TS2466, got: ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2467), 'expected TS2467, got: ${res.diagnostics}'
}
