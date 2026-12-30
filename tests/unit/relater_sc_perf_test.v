module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn rsc_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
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
	return res
}

fn rsc_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn rsc_chain_codes(d &diag.Diagnostic) []u32 {
	mut out := []u32{}
	mut cur := unsafe { d.message_chain }
	for cur.len > 0 {
		out << cur[0].code
		cur = unsafe { cur[0].message_chain }
	}
	return out
}

fn test_ts2352_never_array_and_missing_required_props_comparability() {
	src := '
interface Array<T> { length: number; }
interface IFoo { a: string[]; b: number; }
interface IOnlyArr { a: string[]; }
interface INum { a: number; }

const bad1 = <IFoo>({ a: [] });
const bad2 = { a: [] as never[] } as IFoo;
const bad3 = { a: [] as never[] } as INum;
const bad4 = { a: [1], b: 2 } as { a: never[] };

const ok1 = { a: [] as never[] } as IOnlyArr;
const ok2 = { a: [1] } as { a: number[]; b: string };
const ok3 = 1 as never;
const ok4 = (null as any as never) as number;
const ok5 = [1] as never[];
const ok6 = ([] as never[]) as number[];
'
	res := rsc_check_src('ts2352_comp.ts', src, rsc_strict_opts())
	codes := res.diagnostics.map(it.code)
	assert codes == [u32(2352), 2352, 2352, 2352], 'expected 4 TS2352 diagnostics, got ${res.diagnostics}'
}

fn test_exact_optional_property_types_ts2375_and_ts2379_with_chain() {
	src := '
type A = { value?: number };
const a: A = { value: undefined };
function f(x: A) {}
f({ value: undefined });
type B = { value?: number | undefined };
const ok: B = { value: undefined };
'
	mut opts := rsc_strict_opts()
	opts.exact_optional_property_types = .ts_true
	res := rsc_check_src('eopt_2375.ts', src, opts)
	assert res.diagnostics.len == 2, 'expected 2 diagnostics, got ${res.diagnostics}'
	assert res.diagnostics[0].code == 2375, 'expected TS2375, got ${res.diagnostics[0]}'
	assert rsc_chain_codes(&res.diagnostics[0]) == [u32(2326), 2322], 'got chain ${rsc_chain_codes(&res.diagnostics[0])}'
	assert res.diagnostics[1].code == 2379, 'expected TS2379, got ${res.diagnostics[1]}'
	assert rsc_chain_codes(&res.diagnostics[1]) == [u32(2326), 2322], 'got chain ${rsc_chain_codes(&res.diagnostics[1])}'
}

fn test_elaboration_chains_prop_ctor_generic_abstract_private() {
	src_prop := '
interface IProp<T> { one: T; }
declare let s: IProp<number>;
declare let t: { one: number[] };
t = s;
'
	r_prop := rsc_check_src('elab_prop.ts', src_prop, rsc_strict_opts())
	assert r_prop.diagnostics.len == 1 && r_prop.diagnostics[0].code == 2322
	assert rsc_chain_codes(&r_prop.diagnostics[0]) == [u32(2326), 2322], 'prop chain: ${rsc_chain_codes(&r_prop.diagnostics[0])}'

	src_ctor := '
declare let s: { one: number };
declare let t: new <T>(param: T) => any;
t = s;
'
	r_ctor := rsc_check_src('elab_ctor.ts', src_ctor, rsc_strict_opts())
	assert r_ctor.diagnostics.len == 1 && r_ctor.diagnostics[0].code == 2322
	assert rsc_chain_codes(&r_ctor.diagnostics[0]) == [u32(2658)], 'ctor chain: ${rsc_chain_codes(&r_ctor.diagnostics[0])}'
	assert r_ctor.diagnostics[0].message_chain[0].message.contains('new <T>(param: T): any'), 'got: ${r_ctor.diagnostics[0].message_chain[0].message}'

	src_gen := '
class C<T> { private x!: T; }
interface X { f(): string; }
interface Y { f(): boolean; }
declare let a: C<X>;
declare let b: C<Y>;
a = b;
'
	r_gen := rsc_check_src('elab_gen.ts', src_gen, rsc_strict_opts())
	assert r_gen.diagnostics.len == 1 && r_gen.diagnostics[0].code == 2322
	assert rsc_chain_codes(&r_gen.diagnostics[0]) == [u32(2322), 2201, 2322], 'gen chain: ${rsc_chain_codes(&r_gen.diagnostics[0])}'

	src_abs := '
interface I { x: number; }
interface IConstructor { new (): I; y: number; prototype: I; }
abstract class A { x: number = 0; static y: number = 0; }
declare let target: IConstructor;
target = A;
'
	r_abs := rsc_check_src('elab_abs.ts', src_abs, rsc_strict_opts())
	assert r_abs.diagnostics.len == 1 && r_abs.diagnostics[0].code == 2322
	assert rsc_chain_codes(&r_abs.diagnostics[0]) == [u32(2517)], 'abs chain: ${rsc_chain_codes(&r_abs.diagnostics[0])}'

	src_priv := '
class C { private x = 0; }
class D { private x = 0; }
let c = new C();
let d = new D();
c = d;
'
	r_priv := rsc_check_src('elab_priv.ts', src_priv, rsc_strict_opts())
	assert r_priv.diagnostics.len == 1 && r_priv.diagnostics[0].code == 2322
	assert rsc_chain_codes(&r_priv.diagnostics[0]) == [u32(2442)], 'priv chain: ${rsc_chain_codes(&r_priv.diagnostics[0])}'
}

fn test_keyof_indexed_access_variance_stability() {
	src := '
type MyPick<T, K extends keyof T> = { [P in K]: T[P] };
class A { x: string = "A"; y: number = 0; }
class B { x: string = "B"; z: boolean = true; }
type PickA = MyPick<A, "x">;
type PickB = MyPick<B, "x">;
const pa: PickA = { x: "a" };
const pb: PickB = pa;

type Box<T> = { value: T };
type WrapBox<T> = Box<T>;
declare let bx: WrapBox<A>;
declare let by: WrapBox<B>;
by = bx;
'
	res := rsc_check_src('keyof_var.ts', src, rsc_strict_opts())
	assert res.diagnostics.len == 1, 'expected 1 diagnostic on by = bx, got ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322, 'expected TS2322, got ${res.diagnostics[0]}'
}

fn test_ts2589_instantiation_depth_preserved() {
	src := '
type Loop<T> = Loop<{ next: T }>;
const x: Loop<number> = null as any;
'
	res := rsc_check_src('depth_2589.ts', src, rsc_strict_opts())
	assert res.diagnostics.any(it.code == 2589), 'expected TS2589, got ${res.diagnostics}'
}

fn test_ts2859_relation_complexity_limit() {
	src := '
type N<T> = { a: N<{ x: T }>; b: N<{ y: T }>; c: T };
declare let a: N<string>;
declare let b: N<number>;
a = b;
'
	res := rsc_check_src('rel_2859.ts', src, rsc_strict_opts())
	// Should either cleanly emit TS2859 (complexity) or TS2322 without ever emitting TS2589 from relater
	for d in res.diagnostics {
		assert d.code != 2589, 'relater complexity must emit TS2859, not TS2589: ${d}'
	}
	assert res.diagnostics.len >= 1
}

fn test_subtype_any_is_not_subtype_of_non_any() {
	src := '
interface Array<T> { [n: number]: T; length: number; }
function f(x: any[] | { a: string }[]) {
	const y = x;
	return y;
}
'
	res := rsc_check_src('sub_any.ts', src, rsc_strict_opts())
	assert res.diagnostics.len == 0, 'got ${res.diagnostics}'
}
