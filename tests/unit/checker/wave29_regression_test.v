module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w29_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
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

fn w29_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_wave29_large_overload_set_object_literal_contextual_typing() {
	src := '
interface KeyObject { type: "public" | "private"; }
interface KeyPairSyncResult<Pub extends string, Priv extends string> {
	publicKey: Pub;
	privateKey: Priv;
}
interface KeyPairKeyObjectResult {
	publicKey: KeyObject;
	privateKey: KeyObject;
}
type KeyFormat = "pem" | "der";
interface Ed25519Opts<PubF extends KeyFormat, PrivF extends KeyFormat> {
	publicKeyEncoding: { type: "spki"; format: PubF };
	privateKeyEncoding: { type: "pkcs8"; format: PrivF };
}
declare function gen(t: "a1", o: { x: number }): void;
declare function gen(t: "a2", o: { x: number }): void;
declare function gen(t: "a3", o: { x: number }): void;
declare function gen(t: "a4", o: { x: number }): void;
declare function gen(t: "a5", o: { x: number }): void;
declare function gen(t: "a6", o: { x: number }): void;
declare function gen(t: "a7", o: { x: number }): void;
declare function gen(t: "a8", o: { x: number }): void;
declare function gen(t: "a9", o: { x: number }): void;
declare function gen(t: "a10", o: { x: number }): void;
declare function gen(t: "ed25519", o: Ed25519Opts<"pem", "pem">): KeyPairSyncResult<string, string>;
declare function gen(t: "ed25519", o: Ed25519Opts<"der", "der">): KeyPairSyncResult<string, string>;
declare function gen(t: "ed25519", o: {}): KeyPairKeyObjectResult;

const pair = gen("ed25519", {
	publicKeyEncoding: { type: "spki", format: "pem" },
	privateKeyEncoding: { type: "pkcs8", format: "pem" },
});
export const pub: string = pair.publicKey;
export const priv: string = pair.privateKey;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w29_check_opts('w29_overloads.ts', src, w29_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave29_index_signature_union_key_covering() {
	src := '
type JsonPrimitive = boolean | number | string | null;
type JsonObject = { readonly [k: string | number]: JsonValue; [k: symbol]: never };
type JsonValue = JsonPrimitive | JsonObject | JsonValue[];
type IsJson<T> = T extends JsonValue ? true : false;
type Rec = { [x: string]: { symbol: symbol } };

export const t1: IsJson<{ symbol: symbol }> = false;
export const t2: IsJson<Rec> = false;
export const t3: IsJson<{ [x: string]: string }> = true;
declare const r: Rec;
export const bad: JsonObject = r;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w29_check_opts('w29_idx_union.ts', src, w29_strict_opts(), mode)
		assert res.diagnostics.len == 1, 'expected 1 TS2322 diagnostic in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2322
	}
}

fn test_wave29_deferred_conditional_alias_indexed_access_no_infer_leak() {
	src := '
type UnsetMarker = "unsetMarker" & { __brand: "unsetMarker" };
type P1<A, B> = { a: A; b: B };
type P2<A, B> = { c: A; d: B };
type P3<C> = { e: C };
type P = P1<any, any> | P2<any, any> | P3<any>;
type InferP<T extends P> =
	T extends P1<infer $A, infer $B>
		? { in: $A; out: $B }
		: T extends P2<infer $A, infer $B>
			? { in: $A; out: $B }
			: T extends P3<infer $InOut>
				? { in: $InOut; out: $InOut }
				: never;
type IntersectIfDefined<TType, TWith> = TType extends UnsetMarker
	? TWith
	: TWith extends UnsetMarker
		? TType
		: TType & TWith;
interface Builder<TIn, TOut> {
	input<$Parser extends P>(
		schema: TOut extends UnsetMarker ? $Parser : InferP<$Parser>["out"] extends object ? $Parser : never
	): Builder<IntersectIfDefined<TIn, InferP<$Parser>["in"]>, IntersectIfDefined<TOut, InferP<$Parser>["out"]>>;
}
declare const p: P1<{ x: number }, { y: string }>;
declare const b0: Builder<UnsetMarker, UnsetMarker>;
export const b1 = b0.input(p);
export const check: Builder<{ x: number }, { y: string }> = b1;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w29_check_opts('w29_infer_leak.ts', src, w29_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave29_homomorphic_mapped_and_pick_omit_with_index_signatures() {
	src := '
type Exclude<T, U> = T extends U ? never : T;
type Pick<T, K extends keyof T> = { [P in K]: T[P] };
type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;
type Simplify<T> = { [K in keyof T]: T[K] };
type SObj = {
	[x: string]: number | undefined;
	[x: number]: number | undefined;
	a: number;
	b: number | undefined;
};
type S1 = Simplify<{ organizationId: string } & { [k: string]: unknown }>;
declare const s1: S1;
export const orgId: string = s1.organizationId;
export const extra: unknown = s1["other"];

type P1 = Pick<SObj, string | number>;
declare const p1: P1;
export const chkPick1: { [x: string]: number | undefined; [x: number]: number | undefined } = p1;

type O1 = Omit<SObj, "a">;
declare const o1: O1;
export const chkOmit1: { [x: string]: number | undefined; [x: number]: number | undefined; b: number | undefined } = o1;

type O2 = Omit<SObj, string | number>;
declare const o2: O2;
export const badO2: { a: number } = o2;
'
	mut opts := w29_strict_opts()
	opts.no_property_access_from_index_signature = .ts_true
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w29_check_opts('w29_mapped_idx.ts', src, opts, mode)
		assert res.diagnostics.len == 1, 'expected 1 TS2741 diagnostic in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2741
	}
}

fn test_wave29_variadic_rest_tuple_on_instantiated_interface_property() {
	src := '
interface Router<TRoot, TRecord> {
	_def: { root: TRoot; record: TRecord };
}
type AnyRouter = Router<any, any>;
type BuiltRouter<TRoot, TRecord> = Router<TRoot, TRecord> & TRecord;
type MergeRouters<TRouters extends AnyRouter[], TAcc = {}> =
	TRouters extends [infer Head extends AnyRouter, ...infer Tail extends AnyRouter[]]
		? MergeRouters<Tail, Head["_def"]["record"] & TAcc>
		: BuiltRouter<{ a: 1 }, TAcc>;
interface Inst<TRoot, $Opt = { a: 1 }> {
	mergeRouters: <TRouters extends AnyRouter[]>(
		...routerList: [...TRouters]
	) => MergeRouters<TRouters>;
	router<T extends { [k: string]: any }>(r: T): BuiltRouter<TRoot, T>;
}
declare const t: Inst<{ a: 1 }>;
const r1 = t.router({ foo: () => "foo" });
const r2 = t.router({ bar: () => 42 });
export const merged = t.mergeRouters(r1, r2);
export const f: () => string = merged.foo;
export const b: () => number = merged.bar;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w29_check_opts('w29_var_rest.ts', src, w29_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave29_union_target_constrained_tp_vs_index_object() {
	src := '
interface Router<TRoot, TRecord> {
	_def: { root: TRoot; record: TRecord };
	createCaller: () => TRecord;
}
type AnyRouter = Router<any, any>;
type BuiltRouter<TRoot, TRecord> = Router<TRoot, TRecord> & TRecord;
declare function lazy<TRouter extends AnyRouter>(
	fn: () => TRouter | { [key: string]: TRouter }
): TRouter;
declare function makeRouter<T extends { [k: string]: any }>(r: T): BuiltRouter<{}, T>;

export const p = lazy(() => makeRouter({ list: () => "posts.list" }));
export const s: string = p.list();
export const dictP = lazy(() => ({ a: makeRouter({ x: () => 1 }), b: makeRouter({ x: () => 2 }) }));
export const n: number = dictP.x();
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w29_check_opts('w29_lazy_union.ts', src, w29_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave29_partial_preserves_polymorphic_this_type() {
	src := '
type Partial<T> = { [P in keyof T]?: T[P] };
class BaseStream {
	pause(): this { return this; }
}
class Socket extends BaseStream {
	connect(port: number): this { return this; }
}
declare const sock: Socket;
export const p1: Partial<Socket> = sock;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w29_check_opts('w29_partial_this.ts', src, w29_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave29_jsx_skipped_attr_classification() {
	src := '
declare global {
	namespace JSX {
		interface IntrinsicElements { div: { children?: any }; }
		interface Element {}
	}
}
interface FormState { isSubmitting: boolean; }
declare function Subscribe<TSelected = FormState, TUnused = number>(props: {
	selector?: (state: FormState) => TSelected;
	children: (state: TSelected) => any;
}): JSX.Element;
declare function Btn<T = string>(props: { onClick: () => void; children?: any }): JSX.Element;
export function App() {
	return (
		<div>
			<Subscribe selector={s => s.isSubmitting}>
				{sub => { const ok: boolean = sub; return String(ok); }}
			</Subscribe>
			<Btn onClick={() => {}}>hi</Btn>
		</div>
	);
}
'
	mut opts := w29_strict_opts()
	opts.target = .es2022
	opts.module = .esnext
	opts.jsx = .react
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w29_check_opts('w29_jsx_class.tsx', src, opts, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}
