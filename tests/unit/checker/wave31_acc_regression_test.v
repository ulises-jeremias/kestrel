module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w31_acc_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
	atoms := mem.new_atom_table()
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      name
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
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: 1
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

fn w31_acc_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w31_pick_mapped_set_state_does_not_collapse_to_full_state() {
	src := '
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
interface AppState {
	a: number;
	b: string;
	c: boolean;
}
class Component<S> {
	setState<K extends keyof S>(
		state: ((prev: S) => Pick<S, K> | S | null) | Pick<S, K> | S | null
	): void {}
}
class App extends Component<AppState> {
	update(): void {
		this.setState({ a: 42 });
	}
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w31_acc_check_opts('w31_pick_setstate.ts', src, w31_acc_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_w31_homomorphic_mapped_readonly_partial_required_relations() {
	ok_src := '
type Readonly<T> = { readonly [P in keyof T]: T[P]; };
type Partial<T> = { [P in keyof T]?: T[P]; };
type Required<T> = { [P in keyof T]-?: T[P]; };
interface IConfigValue<T> {
	readonly default?: { readonly value?: T };
	readonly value?: T;
}
interface IConfigService {
	inspect<T>(key: string): IConfigValue<Readonly<T>>;
}
class TestConfigService implements IConfigService {
	inspect<T>(key: string): IConfigValue<T> {
		return {};
	}
}
export const ro_fn: <T>(x: T) => Readonly<T> = <T>(x: T): T => x;
export const part_fn: <T>(x: T) => Partial<T> = <T>(x: T): T => x;
export function ro_to_t<T>(x: Readonly<T>): T { return x; }
export function req_to_t<T>(x: Required<T>): T { return x; }
export function ro_to_part<T>(x: Readonly<T>): Partial<T> { return x; }
export function ro_union<T>(x: T | undefined): Readonly<T> | undefined { return x; }
export { TestConfigService };
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w31_acc_check_opts('w31_homomorphic_ok.ts', ok_src, w31_acc_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}

	err_src := '
type Partial<T> = { [P in keyof T]?: T[P]; };
type Required<T> = { [P in keyof T]-?: T[P]; };
export function part_to_t<T>(x: Partial<T>): T { return x; }
export const req_fn: <T>(x: T) => Required<T> = <T>(x: T): T => x;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w31_acc_check_opts('w31_homomorphic_err.ts', err_src, w31_acc_strict_opts(),
			mode)
		assert res.diagnostics.len == 2, 'expected 2 TS2322 errors in ${mode}, got ${res.diagnostics}'
		for d in res.diagnostics {
			assert d.code == 2322, 'expected TS2322, got ${d.code}'
		}
	}
}

fn test_w31_generic_signature_inference_and_constraint_check() {
	ok_src := '
type K = "a" | "b";
interface MapK { a: { x: number }; b: { y: string }; }
interface Sub<V> { readonly value: V; }
interface Ref<O> { object: O; }
interface IConn {
	getSub<T extends K>(kind: T, owner: string): Ref<Sub<MapK[T]>>;
}
class MockConn implements IConn {
	getSub<T>(_kind: K): Ref<Sub<T>> {
		return {} as any;
	}
}
export const diff_arity: <B>(k: B) => B = <A, R>(k: A): R => null as any;
export { MockConn };
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w31_acc_check_opts('w31_generic_sig_ok.ts', ok_src, w31_acc_strict_opts(),
			mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}

	err_src := '
export const bad_constraint: <B>(k: B) => B = <A extends number>(k: A): A => k;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w31_acc_check_opts('w31_generic_sig_err.ts', err_src, w31_acc_strict_opts(),
			mode)
		assert res.diagnostics.len == 1 && res.diagnostics[0].code == 2322, 'expected TS2322 in ${mode}, got ${res.diagnostics}'
	}
}

fn test_w31_type_to_string_nested_object_truncation() {
	src := '
interface Deep {
	a: { p1: { x1: number; x2: number; x3: number; x4: number; x5: number; }; p2: { y1: number; y2: number; y3: number; }; };
	b: { p3: { z1: string; z2: string; }; p4: { w1: boolean; }; };
	c: { p5: { q1: number; q2: number; }; };
	d: number;
	e: string;
}
export const x: Deep = 123;
'
	res := w31_acc_check_opts('w31_type_str.ts', src, w31_acc_strict_opts(), .single_threaded)
	assert res.diagnostics.len == 1 && res.diagnostics[0].code == 2322
	assert res.diagnostics[0].message.len < 512, 'expected bounded error message, got len=${res.diagnostics[0].message.len}'
}
