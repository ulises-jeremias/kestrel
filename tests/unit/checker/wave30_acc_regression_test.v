module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w30_acc_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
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

fn w30_acc_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w30_deferred_alias_indexed_access_t3_mobile() {
	src := '
interface RpcImpl<M extends { tag: string }> {
	tag: M["tag"];
	call: () => M;
}
type RpcClient<M extends { tag: string }> = RpcImpl<M> & {
	extra: M["tag"] extends string ? M : never;
};
type ConcreteTag = RpcClient<{ tag: "ok" }>["tag"];
export const okTag: ConcreteTag = "ok";
export function genericTag<T extends { tag: string }>(c: RpcClient<T>): RpcClient<T>["tag"] {
	return c.tag;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w30_acc_check_opts('w30_rpc_indexed.ts', src, w30_acc_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_w30_procedure_builder_tf_any_unmeasurable_variance() {
	src := '
type Exclude<T, U> = T extends U ? never : T;
type Pick<T, K extends keyof T> = { [P in K]: T[P] };
type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;
type Overwrite<T, U> = Omit<T, keyof U> & U;
type AnyRec = { ctx: any; input: any };
interface Builder<TParams extends AnyRec> {
	_def: TParams;
	meta(m: TParams): Builder<Overwrite<TParams, { input: string }>>;
	use<TOut>(fn: (opts: TParams["ctx"]) => TOut): Builder<Overwrite<TParams, { ctx: TOut }>>;
}
declare function acceptAny(b: Builder<AnyRec>): void;
declare const concrete: Builder<{ ctx: { userId: string }; input: number }>;
acceptAny(concrete);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w30_acc_check_opts('w30_pb_variance.ts', src, w30_acc_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_w30_mock_tuple_spread_rest_unpacking() {
	src := '
type MyParams<T extends (...args: any[]) => any> = T extends (...args: infer P) => any ? P : never;
type MyReturn<T extends (...args: any[]) => any> = T extends (...args: any[]) => infer R ? R : any;
interface Mock<T extends (...args: any[]) => any> {
	(...args: MyParams<T>): MyReturn<T>;
}
declare function makeSpy<T extends (...args: any[]) => void>(): Mock<T>;
const spy = makeSpy<(a: string, b: number) => void>();
spy("hello", 42);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w30_acc_check_opts('w30_mock_rest.ts', src, w30_acc_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_w30_partial_partialif_trpc_server_options() {
	src := '
type Partial<T> = { [P in keyof T]?: T[P] };
type NonNullable<T> = T & {};
type PartialIf<TCond extends boolean, TType> = TCond extends true ? Partial<TType> : TType;
type CreateContextCallback<TCtx, TFn extends (...args: any[]) => any> =
	PartialIf<object extends TCtx ? true : false, { createContext: TFn }>;
type HandlerOpts<TRouter extends { _ctx: any }> =
	{ router: TRouter } & CreateContextCallback<TRouter["_ctx"], (opts: { req: string }) => { val: TRouter["_ctx"] }>;
type MyParams<T extends (...args: any[]) => any> = T extends (...args: infer P) => any ? P : never;
type MyReturn<T extends (...args: any[]) => any> = T extends (...args: any[]) => infer R ? R : any;
interface Mock<T extends (...args: any[]) => any> {
	(...args: MyParams<T>): MyReturn<T>;
}
declare function getSpy<T extends (...args: any[]) => void>(): Mock<T>;
export function res<TRouter extends { _ctx: any }>(
	_router: TRouter,
	opts?: { server?: Partial<HandlerOpts<TRouter>> },
) {
	type CreateContext = NonNullable<HandlerOpts<TRouter>["createContext"]>;
	const spy = getSpy<CreateContext>();
	spy({ req: "hi" });
	return opts?.server?.createContext;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w30_acc_check_opts('w30_partial_partialif.ts', src, w30_acc_strict_opts(),
			mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_w30_record_keyof_index_sig_and_intersection_json() {
	src := '
type Record<K extends keyof any, T> = { [P in K]: T };
type EqSig<X, Y> = (<T>() => T extends X ? 1 : 2) extends (<T>() => T extends Y ? 1 : 2) ? true : false;
export const kRecIsString: true = true as unknown as EqSig<keyof Record<string, number>, string>;
export const arrNotRecord: false = false as unknown as ([any[]] extends [{ [x: string]: unknown }] ? true : false);
interface IGen<T> { a: T }
export const igenNotRecord: false = false as unknown as ([IGen<number>] extends [{ [x: string]: unknown }] ? true : false);
export const tupNotRecord: false = false as unknown as ([[string, number]] extends [{ [x: string]: unknown }] ? true : false);

type JsonPrim = boolean | number | string | null;
type JsonArray = JsonVal[] | readonly JsonVal[];
type JsonObj = { readonly [key: string | number]: JsonVal; [key: symbol]: never };
type JsonVal = JsonPrim | JsonObj | JsonArray;
type S176 = { a: number; b: number } & Record<string, number | undefined>;
export const s176NotJson: false = false as unknown as (S176 extends JsonVal ? true : false);
type Mapped176 = { [K in keyof S176]: S176[K] };
export const mappedKeepsProps: true = true as unknown as EqSig<Mapped176, { [x: string]: number | undefined; a: number; b: number }>;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w30_acc_check_opts('w30_record_json.ts', src, w30_acc_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_w30_tuple_trailing_element_inference() {
	src := '
type EqSig<X, Y> = (<T>() => T extends X ? 1 : 2) extends (<T>() => T extends Y ? 1 : 2) ? true : false;
type SplitTail<T extends readonly unknown[]> = T extends readonly [...infer Prefix extends unknown[], infer Tail]
	? { prefix: Prefix; tail: Tail }
	: never;
type R = SplitTail<[string, number, boolean]>;
export const chkPrefix: true = true as unknown as EqSig<R["prefix"], [string, number]>;
export const chkTail: true = true as unknown as EqSig<R["tail"], boolean>;
type R1 = SplitTail<[string]>;
export const chkPrefix1: true = true as unknown as EqSig<R1["prefix"], []>;
export const chkTail1: true = true as unknown as EqSig<R1["tail"], string>;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w30_acc_check_opts('w30_tuple_tail.ts', src, w30_acc_strict_opts(), mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}
