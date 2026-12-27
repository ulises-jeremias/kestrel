module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w53_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf_ptrs := []&ast.SourceFileData{}
	mut bf_ptrs := []&binder.BoundFile{}
	mut fid_idx := u32(1)
	for name, src in files {
		kind := if name.ends_with('.tsx') { ast.ScriptKind.tsx } else { ast.ScriptKind.ts }
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, kind, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid_idx)
		fid_idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sf_ptrs << sf_ptr
		bf_ptrs << bf_ptr
	}
	mut env := checker.build_program_env(sf_ptrs, bf_ptrs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bf_ptrs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sf_ptrs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_wave53_relation_cache_unshared_get_l1_only_regression() {
	mut rc := checker.new_relation_cache_sized(false, 64)
	t1 := mem.TypeId(11)
	t2 := mem.TypeId(22)
	t3 := mem.TypeId(33)
	assert rc.get_l1_only(t1, t2) == .unknown
	rc.set_l1_only(t1, t2, .true_)
	assert rc.get_l1_only(t1, t2) == .true_
	rc.set_l1_only(t2, t3, .false_)
	assert rc.get_l1_only(t2, t3) == .false_
	rc.free()
}

fn test_wave53_single_threaded_schema_and_spread_relation_parity() {
	files := {
		'schema.ts': '
export interface RecList<T> {
	readonly length: number;
	readonly [n: number]: T;
	map<U>(fn: (value: T, index: number) => U): RecList<U>;
}
export interface Top {
	readonly Type: unknown;
	readonly Encoded: unknown;
	readonly EncodingServices: unknown;
}
export interface Middleware<S extends Top, R = never> extends Top {
	readonly _S: S;
	readonly _R: R;
	pipe<B>(f: (self: this) => B): B;
}
export interface UndefinedOr<S extends Top> extends Top {
	readonly Type: S["Type"] | undefined;
	readonly Encoded: S["Encoded"] | undefined;
	readonly EncodingServices: S["EncodingServices"];
	pipe<B>(f: (self: this) => B): B;
}
export interface toType<S extends Top> extends Top {
	readonly Type: S["Type"];
	readonly Encoded: S["Type"];
	readonly EncodingServices: never;
	pipe<B>(f: (self: this) => B): B;
}
export declare function makeUndefinedOr<S extends Top>(s: S): UndefinedOr<S>;
export declare function makeToType<S extends Top>(s: S): toType<S>;
export declare function catchEnc<S extends Top, E>(
	fn0: () => E
): <T extends Top>(self: T) => Middleware<T, T["EncodingServices"]>;
export declare function makeArr<S extends Top>(s: S): { pipe<B>(f: (a: S) => B): B };
export declare function decodeTo<To extends Top>(to: To): <From extends Top>(from: From) => To;
'
		'use.ts':    '
import { Top, Middleware, UndefinedOr, RecList, makeUndefinedOr, makeToType, catchEnc, makeArr, decodeTo } from "./schema";

export const forwardCompat = <Element extends Top>(element: Element) =>
	makeArr<Middleware<UndefinedOr<Element>, Element["EncodingServices"]>>(
		makeUndefinedOr(element).pipe(catchEnc(() => 1))
	).pipe(
		decodeTo(makeUndefinedOr(makeToType(element)).pipe(catchEnc(() => 2)))
	);

export interface RecBase {
	readonly kind: "image" | "file";
	readonly attachmentId: string;
}
export interface MsgCtx {
	readonly records: RecList<RecBase>;
	readonly version: 1;
}
export function remapCtx(
	context: MsgCtx | undefined,
	nextIds: RecList<string>
): MsgCtx | undefined {
	if (context === undefined) return undefined;
	return {
		...context,
		records: context.records.map((r, i) =>
			r.kind === "image"
				? { ...r, attachmentId: nextIds[i] ?? r.attachmentId }
				: r
		),
	};
}
'
	}
	res_st := w53_check_files(files, .single_threaded, 1)
	assert res_st.diagnostics.len == 0
	res_fast := w53_check_files(files, .fast, 4)
	assert res_fast.diagnostics.len == 0
}

fn test_wave53_overflow_memo_heritage_and_optional_void_min_args() {
	src := '
interface Pipeable {
	readonly _tag?: string;
}
interface Effect<A, E, R> extends Pipeable {
	readonly _A: A;
	readonly _E: E;
	readonly _R: R;
}
declare function succeed<A>(v: A): Effect<A, never, never>;
declare function wrap<T>(v: T, cb: (x: T) => Effect<T, never, never>): Effect<T, never, never>;
declare function optVoid<R>(v: number, extra: [R] extends [void] ? void : R): Effect<number, never, R>;

export const okVoid: Effect<number, never, void> = optVoid<void>(1);
export const deepWrap: Effect<number, never, never> = wrap(1, (a1) =>
	wrap(a1, (a2) =>
		wrap(a2, (a3) =>
			wrap(a3, (a4) =>
				wrap(a4, (a5) =>
					wrap(a5, (a6) =>
						wrap(a6, (a7) =>
							wrap(a7, (a8) => succeed(a8))
						)
					)
				)
			)
		)
	)
);
export const badVoid = optVoid<string>(1);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w53_check_files({
			'memo_ovf.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2554
	}
}
