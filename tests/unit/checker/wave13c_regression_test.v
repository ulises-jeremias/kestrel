module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W13cFileSpec {
	name string
	text string
}

fn w13c_check_files(specs []W13cFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path:      sp.name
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
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn w13c_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}
}

fn test_wave13c_param_prop_in_method_default_init() {
	res := w13c_check_files([
		W13cFileSpec{
			name: 'delayer.ts'
			text: '
export class Delayer<T> {
	constructor(public defaultDelay: number) {}
	trigger(delay = this.defaultDelay): number {
		return delay;
	}
	triggerFirst(delay = this.defaultDelay): number {
		return this.otherField + delay;
	}
	public otherField: number = 1;
}
'
		},
	], w13c_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0
}

fn test_wave13c_this_type_inference_and_callback_iterable() {
	res := w13c_check_files([
		W13cFileSpec{
			name: 'obs_cb.ts'
			text: '
interface IObserver {
	handleChange<T, TChange>(observable: IObservableWithChange<T, TChange>, change: TChange): void;
}
interface IObservableWithChange<T, TChange = unknown> {
	get(): T;
}
abstract class ConvenientObservable<T, TChange> implements IObservableWithChange<T, TChange> {
	abstract get(): T;
}
abstract class BaseObservable<T, TChange = void> extends ConvenientObservable<T, TChange> {}
class FromEventObservable<TArgs, T> extends BaseObservable<T> {
	get(): T { return undefined as any; }
	fire(o: IObserver) {
		o.handleChange(this, undefined);
	}
}

export class CallbackIterable<T> {
	constructor(public readonly iterate: (callback: (item: T) => boolean) => void) {}
	filter(predicate: (item: T) => boolean): CallbackIterable<T> {
		return new CallbackIterable(cb => this.iterate(item => predicate(item) ? cb(item) : true));
	}
}
'
		},
	], w13c_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0
}

fn test_wave13c_derived_index_signature_shadows_base() {
	res := w13c_check_files([
		W13cFileSpec{
			name: 'nodelist.ts'
			text: '
interface BaseNode { nodeType: number; }
interface SubElement extends BaseNode { tabIndex: number; }
interface BaseList {
	length: number;
	[index: number]: BaseNode;
}
interface SubList<T extends BaseNode> extends BaseList {
	[index: number]: T;
}
interface ArrayLike<T> {
	readonly length: number;
	readonly [n: number]: T;
}
declare function toArr<T>(a: ArrayLike<T>): T[];
declare const list: SubList<SubElement>;
const arr = toArr(list);
const ti: number = arr[0].tabIndex;
'
		},
	], w13c_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0
}

fn test_wave13c_flow_switch_typeof_any_in_and_opt_chain_discriminant() {
	res := w13c_check_files([
		W13cFileSpec{
			name: 'flow13c.ts'
			text: '
interface String { trim(): string; }
interface Number { toFixed(): string; }
interface BigInt { toString(): string; }
type Cleanup = { readonly mode: "off" } | { readonly mode: "custom"; readonly rules: { a: number } };
function testOptChain(patch: Cleanup | undefined) {
	return patch?.mode === "custom" ? patch.rules.a : 0;
}
function testSwitchTypeof(arg: unknown): string {
	switch (typeof arg) {
		case "string":
			return arg.trim();
		case "number":
			return arg.toFixed();
		case "bigint":
			return arg.toString();
		default:
			return "";
	}
}
function testAnyTypeofAndIn(s: any) {
	if (typeof s === "object" && s && ("simples" in s) && s.simples.length) {
		return s.simples.length;
	}
	return 0;
}
'
		},
	], w13c_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0
}

fn test_wave13c_inferred_type_predicate_and_generic_sig_isolation() {
	res := w13c_check_files([
		W13cFileSpec{
			name: 'pred_set.ts'
			text: '
interface MyArr<T> {
	filter<S extends T>(pred: (v: T) => v is S): MyArr<S>;
	filter(pred: (v: T) => unknown): MyArr<T>;
	map<U>(fn: (v: T) => U): MyArr<U>;
}
declare const xs: MyArr<string | null>;
const clean: MyArr<string> = xs.filter(x => x !== null);

interface RSet<T> {
	has(v: T): boolean;
	union<U>(other: RSet<U>): MSet<T | U>;
}
interface MSet<T> extends RSet<T> {
	add(v: T): this;
}
declare function mkSet<T>(): MSet<T>;
function acceptRSet(s: RSet<string>) {}
acceptRSet(mkSet());
'
		},
	], w13c_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0
}

fn test_wave13c_forward_ref_conditional_and_object_freeze_ctx() {
	res := w13c_check_files([
		W13cFileSpec{
			name: 'fwd_freeze.ts'
			text: '
type Exclude<T, U> = T extends U ? never : T;
type Pick<T, K extends keyof T> = { [P in K]: T[P] };
type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;
type Readonly<T> = { readonly [P in keyof T]: T[P] };
interface ReadonlyArray<T> { readonly length: number; }
type PropsWithoutRef<P> = P extends any ? ("ref" extends keyof P ? Omit<P, "ref"> : P) : P;
interface RenderFn<T, P = {}> {
	(props: P, ref: T | null): any;
}
interface Exotic<P = {}> {
	(props: P): any;
}
declare function forwardRef<T, P = {}>(render: RenderFn<T, PropsWithoutRef<P>>): Exotic<PropsWithoutRef<P> & { ref?: T }>;
interface MyProps { kind: "btn"; label: string; }
const Btn = forwardRef(({ kind, ...rest }: MyProps, _ref) => null);
Btn({ kind: "btn", label: "ok" });

interface Doc {
	readonly schemaVersion: 1;
	readonly items: ReadonlyArray<string>;
}
declare function freeze<T>(o: T): Readonly<T>;
const d: Doc = freeze({ schemaVersion: 1, items: [] });
'
		},
	], w13c_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0
}

fn test_wave13c_cross_file_readonly_merge_weak_assertion_and_fast_parity() {
	specs := [
		W13cFileSpec{
			name: 'a_url.d.ts'
			text: '
interface MyUrl {
	pathname: string;
}
'
		},
		W13cFileSpec{
			name: 'b_url.d.ts'
			text: '
interface MyUrl {
	readonly pathname: string;
}
'
		},
		W13cFileSpec{
			name: 'main.ts'
			text: '
declare const u: MyUrl;
u.pathname = "/next";

function checkErr(cause: Error) {
	const t = (cause as { readonly _tag?: unknown })._tag;
	return t;
}
'
		},
	]
	r_1t := w13c_check_files(specs, w13c_strict_opts(), .single_threaded, 1)
	r_fast := w13c_check_files(specs, w13c_strict_opts(), .fast, 4)
	assert r_1t.diagnostics.len == 0
	assert r_fast.diagnostics.len == 0
}
