module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P9TFile {
	name string
	src  string
}

fn p9t_check_files(files []P9TFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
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
		mode:                  mode
		checker_count:         if mode == .fast { 2 } else { 1 }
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

fn p9t_all_messages(diags []diag.Diagnostic) []string {
	mut msgs := []string{}
	for d in diags {
		msgs << d.message
		for mc in d.message_chain {
			msgs << mc.message
			for mc2 in mc.message_chain {
				msgs << mc2.message
				for mc3 in mc2.message_chain {
					msgs << mc3.message
				}
			}
		}
	}
	return msgs
}

fn test_p9t_optional_param_signature_display() {
	src := '
export {};
interface D3SvgPath {
	x(): (data: any, index?: number) => number;
}
interface D3SvgArea extends D3SvgPath {
	x(x: (data: any, index?: number) => number): D3SvgArea;
}
declare const f: { (a?: number, b?: any, c?: unknown, d?: number | undefined, e?: undefined): void };
const bad: number = f;
'
	strict_opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_strict := p9t_check_files([P9TFile{
		name: '/opt_strict.ts'
		src:  src
	}], strict_opts, .single_threaded)
	s_msgs := p9t_all_messages(res_strict.diagnostics)
	assert s_msgs.any(it.contains('index?: number | undefined')), 'got: ${s_msgs}'
	assert s_msgs.any(it.contains('(a?: number | undefined, b?: any, c?: unknown, d?: number | undefined, e?: undefined) => void')), 'got: ${s_msgs}'

	nonstrict_opts := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
	}
	res_ns := p9t_check_files([P9TFile{
		name: '/opt_nonstrict.ts'
		src:  src
	}], nonstrict_opts, .single_threaded)
	ns_msgs := p9t_all_messages(res_ns.diagnostics)
	assert ns_msgs.any(it.contains('(a?: number, b?: any, c?: unknown, d?: number | undefined, e?: undefined) => void')), 'got: ${ns_msgs}'
}

fn test_p9t_await_type_param_wrapping() {
	src := '
type Awaited<T> = T extends null | undefined ? T :
	T extends object & { then(onfulfilled: infer F, ...args: infer _): any } ?
		F extends ((value: infer V, ...args: infer _) => any) ? Awaited<V> : never :
	T;
interface Promise<T> { then<U>(onfulfilled?: (v: T) => U): Promise<U>; }
interface Yadda { stuff: string; things: string; }
declare function getXOrYadda<T>(x: T): T | Yadda;

async function foo<T>(x: T): Promise<T> {
	let yaddable = await getXOrYadda(x);
	return yaddable;
}
async function fStr<T extends string>(x: T): Promise<number> {
	const y = await x;
	return y;
}
async function fObj<T extends { a: number }>(x: T): Promise<number> {
	const y = await x;
	return y;
}
async function fEmpty<T extends {}>(x: T): Promise<number> {
	const y = await x;
	return y;
}
async function fProm<T extends Promise<number>>(x: T): Promise<string> {
	const y = await x;
	return y;
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		target:             .es2015
	}
	res := p9t_check_files([P9TFile{
		name: '/await_tp.ts'
		src:  src
	}], opts, .single_threaded)
	msgs := res.diagnostics.filter(it.code == 2322).map(it.message)
	assert msgs.any(it.contains("Type 'Yadda | Awaited<T>' is not assignable to type 'T'")), 'got: ${msgs}'
	assert msgs.any(it.contains("Type 'T' is not assignable to type 'number'")), 'expected non-thenable T unwrapped, got: ${msgs}'
	assert msgs.filter(it.contains("Type 'T' is not assignable to type 'number'")).len == 2, 'got: ${msgs}'
	assert msgs.any(it.contains("Type 'Awaited<T>' is not assignable to type 'number'")), 'expected {} T wrapped, got: ${msgs}'
	assert msgs.any(it.contains("Type 'number' is not assignable to type 'string'") || it.contains("Type 'Awaited<T>' is not assignable to type 'string'")), 'expected Promise<number> T wrapped/unwrapped, got: ${msgs}'
}

fn test_p9t_private_static_overloads_and_generic_class_diag() {
	src := '
class C {
	private foo(x: number);
	private foo(x: number, y: string);
	private foo(x: any, y?: any) {}
	private static foo(x: number);
	private static foo(x: number, y: string);
	private static foo(x: any, y?: any) {}
}
class D<T> {
	private foo(x: number);
	private foo(x: T, y: T);
	private foo(x: any, y?: any) {}
	private static bar(x: "hi");
	private static bar(x: string);
	private static bar(x: number, y: number);
	private static bar(x: any, y?: any) {}
}
class E<T extends string, U = number> {
	protected baz() {}
}
declare var c: C;
var r = c.foo(1);
declare var d: D<number>;
var r2 = d.foo(2);
var r3 = C.foo(1);
var r4 = D.bar("");
declare var e: E<"a">;
var r5 = e.baz();
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
	}
	res := p9t_check_files([P9TFile{
		name: '/priv_ovl.ts'
		src:  src
	}], opts, .single_threaded)
	codes := res.diagnostics.map(it.code)
	assert !codes.contains(2345), 'unexpected TS2345 on D.bar(""): ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2341 && it.message.contains("within class 'D<T>'")), 'got: ${res.diagnostics}'
	assert res.diagnostics.filter(it.code == 2341 && it.message.contains("within class 'D<T>'")).len == 2, 'got: ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2445 && it.message.contains("within class 'E<T, U>'")), 'got: ${res.diagnostics}'
}

fn test_p9t_union_ts2339_message_chain() {
	src := '
class C1 { property1!: string; }
declare let x: number | C1;
x.property1;
class A { private foo!: number; }
class B { private foo!: number; }
declare let y: A | B;
y.foo;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res := p9t_check_files([P9TFile{
		name: '/u2339.ts'
		src:  src
	}], opts, .single_threaded)
	d_prop := res.diagnostics.filter(it.code == 2339 && it.message.contains("'property1'"))
	assert d_prop.len == 1, 'got: ${res.diagnostics}'
	assert d_prop[0].message_chain.len == 1, 'expected chain on union TS2339, got: ${d_prop[0]}'
	assert d_prop[0].message_chain[0].code == 2339
	assert d_prop[0].message_chain[0].message.contains("Property 'property1' does not exist on type 'number'"), 'got: ${d_prop[0].message_chain[0].message}'

	d_priv := res.diagnostics.filter(it.code == 2339 && it.message.contains("'foo'"))
	assert d_priv.len == 1, 'got: ${res.diagnostics}'
	assert d_priv[0].message_chain.len == 0, 'unexpected chain on private union TS2339: ${d_priv[0]}'
}

fn test_p9t_tag_memo_fresh_regular_and_variance_guard() {
	src := '
interface Rpc<Tag extends string, P> { readonly _tag: Tag; readonly payload: P; }
type AllRpc =
	| Rpc<"t0", 0> | Rpc<"t1", 1> | Rpc<"t2", 2> | Rpc<"t3", 3>
	| Rpc<"t4", 4> | Rpc<"t5", 5> | Rpc<"t6", 6> | Rpc<"t7", 7>
	| Rpc<"t8", 8> | Rpc<"t9", 9>;
type PayloadOf<R, Tag extends string> = R extends Rpc<Tag, infer P> ? P : never;
const p0: PayloadOf<AllRpc, "t0"> = 0;
const p5: PayloadOf<AllRpc, "t5"> = 5;
const p9: PayloadOf<AllRpc, "t9"> = 9;
const badP5: PayloadOf<AllRpc, "t5"> = 6;

interface Phantom<Tag extends string, P> { readonly payload: P; }
type AllPhantom =
	| Phantom<"t0", 0> | Phantom<"t1", 1> | Phantom<"t2", 2> | Phantom<"t3", 3>
	| Phantom<"t4", 4> | Phantom<"t5", 5> | Phantom<"t6", 6> | Phantom<"t7", 7>
	| Phantom<"t8", 8>;
type PhantomOf<R, Tag extends string> = R extends Phantom<Tag, infer P> ? P : never;
const ph0: PhantomOf<AllPhantom, "t0"> = 0;
const ph5: PhantomOf<AllPhantom, "t5"> = 5;
const phMatchOther: PhantomOf<AllPhantom, "t0"> = 7;

interface EmptyTag<Tag extends string, P> {}
type AllEmpty =
	| EmptyTag<"t0", 0> | EmptyTag<"t1", 1> | EmptyTag<"t2", 2> | EmptyTag<"t3", 3>
	| EmptyTag<"t4", 4> | EmptyTag<"t5", 5> | EmptyTag<"t6", 6> | EmptyTag<"t7", 7>
	| EmptyTag<"t8", 8>;
type EmptyOf<R, Tag extends string> = R extends EmptyTag<Tag, infer P> ? P : never;
const emMatchOther: EmptyOf<AllEmpty, "t0"> = 7;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	for mode in [checker.CheckExecutionMode.single_threaded, checker.CheckExecutionMode.fast] {
		res := p9t_check_files([P9TFile{
			name: '/tag_memo.ts'
			src:  src
		}], opts, mode)
		ts2322 := res.diagnostics.filter(it.code == 2322)
		assert ts2322.len == 1, 'mode=${mode} expected only badP5 TS2322, got: ${res.diagnostics}'
		assert ts2322[0].message.contains("Type '6' is not assignable to type '5'"), 'mode=${mode} got: ${ts2322[0].message}'
	}
}
