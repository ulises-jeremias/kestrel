module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W15FileSpec {
	name string
	text string
}

fn w15_check_files(specs []W15FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		unsafe {
			free(bfs[i])
		}
	}
	for i in 0 .. sfs.len {
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res
}

fn w15_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		no_emit:               .ts_true
		skip_lib_check:        .ts_true
		target:                .esnext
	}
}

fn test_wave15_evolving_undefined_variable_narrowing() {
	src := '
interface Tracker<TChange> {
	createChangeSummary(previous: TChange | undefined): TChange;
	beforeUpdate(node: null, summary: TChange): void;
}
function run<TChange>(tracker?: Tracker<TChange>): TChange | undefined {
	let changeSummary = undefined;
	if (tracker) {
		changeSummary = tracker.createChangeSummary(undefined);
		tracker.beforeUpdate(null, changeSummary);
	}
	return changeSummary;
}
function explicitUndefinedFail() {
	let fixed: undefined = undefined;
	fixed = 1;
}
'
	res := w15_check_files([W15FileSpec{
		name: 'evolving.ts'
		text: src
	}], w15_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 1, 'expected only explicitUndefinedFail TS2322, got ${res.diagnostics.map('${it.code}:${it.message}')}'
	assert res.diagnostics[0].code == 2322
}

fn test_wave15_this_type_predicate_narrowing() {
	src := '
interface ReadonlyArray<T> {
	every<S extends T>(predicate: (value: T) => value is S): this is readonly S[];
	every(predicate: (value: T) => unknown): boolean;
}
function narrowEvery<S extends string>(
	arr: ReadonlyArray<string> | null,
	pred: (x: string) => x is S,
): ReadonlyArray<S> | null {
	if (arr === null || !arr.every(pred)) {
		return null;
	}
	return arr;
}
function narrowCustomThis(x: { isFoo(): this is { foo: number } } | { bar: string }): number {
	if ("isFoo" in x && x.isFoo()) {
		return x.foo;
	}
	return 0;
}
'
	res := w15_check_files([W15FileSpec{
		name: 'this_pred.ts'
		text: src
	}], w15_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics.map('${it.code}:${it.message}')}'
}

fn test_wave15_symbol_element_access_and_deferred_exclude_switch() {
	src := '
interface SymbolConstructor {
	readonly asyncIterator: unique symbol;
	readonly asyncDispose: unique symbol;
}
declare const Symbol: SymbolConstructor;
interface IteratorYieldResult<TYield> { done?: false; value: TYield; }
interface IteratorReturnResult<TReturn> { done: true; value: TReturn; }
type IteratorResult<T, TReturn = any> = IteratorYieldResult<T> | IteratorReturnResult<TReturn>;
interface Promise<T> {
	then<TResult1 = T>(onfulfilled?: ((value: T) => TResult1) | null): Promise<TResult1>;
	catch(onrejected?: ((reason: unknown) => void) | null): Promise<T>;
}
interface AsyncIterator<T, TReturn = any> {
	next(): Promise<IteratorResult<T, TReturn>>;
}
interface AsyncIterable<T, TReturn = any> {
	[Symbol.asyncIterator](): AsyncIterator<T, TReturn>;
}
type Exclude<T, U> = T extends U ? never : T;

function testIter<Y, R>(iterable: AsyncIterable<Y, R>) {
	const iterator = iterable[Symbol.asyncIterator]();
	iterator.next().then((result) => {
		if (result.done) {
			return result.value;
		}
		return result.value;
	}).catch((cause) => {
		return cause;
	});
	// Missing Symbol.asyncDispose should produce TS7053 under noImplicitAny
	if (iterator[Symbol.asyncDispose]) {
		return;
	}
}

declare const mySym: unique symbol;
interface WithSym {
	[mySym]: number;
}
function readSym(w: WithSym): number {
	return w[mySym];
}

type MRes<Y, R> =
	| { status: "yield"; value: Y }
	| { status: "return"; value: R }
	| { status: "error"; error: unknown };

function readSwitch<TYield>(res: Exclude<MRes<TYield, void>, { status: "return" }>): TYield | unknown {
	switch (res.status) {
		case "yield":
			return res.value;
		case "error":
			return res.error;
	}
}
'
	res := w15_check_files([W15FileSpec{
		name: 'sym_switch.ts'
		text: src
	}], w15_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 1, 'expected only TS7053 for missing Symbol.asyncDispose, got ${res.diagnostics.map('${it.code}:${it.message}')}'
	assert res.diagnostics[0].code == 7053
}

fn test_wave15_union_callable_promise_then_in_narrowing() {
	src := '
interface PromiseLike<T> {
	then<TResult1 = T>(onfulfilled?: ((value: T) => TResult1) | null): PromiseLike<TResult1>;
}
interface Promise<T> {
	then<TResult1 = T>(onfulfilled?: ((value: T) => TResult1) | null): Promise<TResult1>;
	catch(onrejected?: ((reason: unknown) => void) | null): Promise<T>;
}
function subscribe(p: Promise<number> | PromiseLike<number>) {
	const thenReturn = p.then((v) => {
		const _n: number = v;
	});
	if ("catch" in thenReturn) {
		thenReturn.catch((reason) => {
			const _r: unknown = reason;
		});
	}
}
'
	res := w15_check_files([W15FileSpec{
		name: 'union_then.ts'
		text: src
	}], w15_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics.map('${it.code}:${it.message}')}'
}

fn test_wave15_overload_early_reject_and_parenthesized_callback_cache() {
	src := '
function over(kind: "a", cb: (x: number) => void): number;
function over(kind: "b", cb: (x: string) => void): string;
function over(kind: string, cb: (x: any) => void): number | string {
	return kind === "a" ? 1 : "b";
}
const r1: number = over("a", ((x) => { const n: number = x + 1; }));
const r2: string = over("b", ((x) => { const s: string = x.toUpperCase(); }));
'
	res := w15_check_files([W15FileSpec{
		name: 'over_cache.ts'
		text: src
	}], w15_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics.map('${it.code}:${it.message}')}'
}
