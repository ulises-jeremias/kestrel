module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w28_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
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

fn w28_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_wave28_parameters_indexed_access_brand_literal_inference() {
	src := '
type UnionToIntersection<T> = (T extends any ? (x: T) => void : never) extends (x: infer R) => void ? R : never;
type IsUnion<T> = [T] extends [UnionToIntersection<T>] ? false : true;
type EnsureSingleBrandKey<K extends string | symbol> = IsUnion<K> extends false ? {} extends Record<K, unknown> ? never : unknown : never;
type MyParameters<T extends (...args: any) => any> = T extends (...args: infer P) => any ? P : never;
declare function brand<B extends string>(identifier: B & EnsureSingleBrandKey<B>): (s: string) => B;
const makeEntityId = <Brand extends string>(b: MyParameters<typeof brand<Brand>>[0]) => {
	return brand<Brand>(b);
};
export const ThreadId = makeEntityId("ThreadId");
export const ProjectId = makeEntityId("ProjectId");
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w28_check_opts('w28_brand_params.ts', src, w28_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave28_jsx_generic_skipped_attrs_before_deferred_children() {
	src := '
declare const React: any;
declare global {
	namespace JSX {
		interface IntrinsicElements { div: { children?: any }; }
		interface Element {}
	}
}
interface FormState { isSubmitting: boolean; }
interface SubProps<TSelected> {
	selector?: (state: FormState) => TSelected;
	children: ((state: TSelected) => any) | string | null;
}
declare function Subscribe<TSelected = FormState>(props: SubProps<TSelected>): JSX.Element;
declare function Radio<C extends string = string>(props: { value: any; onChange: (v: C) => void }): JSX.Element;
declare function consumeStr(s: string): void;
export function C(x: any) {
	return (
		<div>
			<Subscribe selector={state => state.isSubmitting}>
				{isSubmitting => { const b: boolean = isSubmitting; return String(b); }}
			</Subscribe>
			<Radio value={x} onChange={v => consumeStr(v)} />
		</div>
	);
}
'
	mut opts := w28_strict_opts()
	opts.target = .es2022
	opts.module = .esnext
	opts.jsx = .react
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w28_check_opts('w28_subscribe.tsx', src, opts, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave28_optional_chain_this_parameter_narrowing() {
	src := '
interface FnLike {
	call(this: FnLike, thisArg: any): void;
}
export function run(it: any, existing: undefined | FnLike) {
	existing?.call(it);
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w28_check_opts('w28_opt_this.ts', src, w28_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave28_type_predicate_anyfn_union_indexed_access_narrowing() {
	src := '
type AnyFn = ((...args: any[]) => unknown) & { [k: string]: unknown };
declare function isFunction(fn: unknown): fn is AnyFn;
export function test<TRoot extends { ctx: any }>(
	x: (() => Promise<TRoot["ctx"]> | TRoot["ctx"]) | TRoot["ctx"]
) {
	const v: TRoot["ctx"] | Promise<TRoot["ctx"]> | undefined = isFunction(x) ? x() : x;
	return v;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w28_check_opts('w28_anyfn_narrow.ts', src, w28_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave28_definite_assignment_without_type_annotation_ts1264() {
	src := '
let a!;
class C {
	b!;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w28_check_opts('w28_ts1264.ts', src, w28_strict_opts(), mode)
		assert res.diagnostics.len == 2, 'expected 2 TS1264 diagnostics in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 1264 && res.diagnostics[1].code == 1264
	}
}

fn test_wave28_no_implicit_returns_ctor_void_callback_and_default_switch() {
	src := '
declare function fail(): never;
export class A {
	constructor(flag: boolean) {
		if (flag) {
			return {};
		}
	}
}
export function sw(x: "a" | "b"): number {
	switch (x) {
		case "a": return 1;
		default: fail();
	}
}
export const cb: () => void = () => {
	if (Math.random() > 0.5) {
		return 1;
	}
};
'
	mut opts := w28_strict_opts()
	opts.no_implicit_returns = .ts_true
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w28_check_opts('w28_ts7030.ts', src, opts, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}
