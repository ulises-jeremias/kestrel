module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P17dFile {
	name string
	src  string
}

struct P17dEnv {
mut:
	atoms &mem.AtomTable      = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
	store &checker.TypeStore  = unsafe { nil }
	c     &checker.Checker    = unsafe { nil }
}

fn p17d_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2020
		module:                .esnext
	}
}

fn new_p17d_env(files []P17dFile) P17dEnv {
	atoms := mem.new_atom_table()
	opts := p17d_opts()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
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
	env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	store := checker.new_type_store(false, atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	c := checker.new_checker(env, store, rels, unsafe { nil }, .single_threaded, true,
		0, unsafe { nil })
	return P17dEnv{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
		store: store
		c:     c
	}
}

fn (mut e P17dEnv) free() {
	e.c.free()
	e.store.free()
	e.env.free()
	for i in 0 .. e.bfs.len {
		mut mbf := unsafe { e.bfs[i] }
		mbf.free()
		unsafe {
			free(e.bfs[i])
		}
		mut msf := unsafe { e.sfs[i] }
		msf.free()
		unsafe {
			free(e.sfs[i])
		}
	}
	e.atoms.free()
}

fn p17d_check(files []P17dFile) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	opts := p17d_opts()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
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
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	mut res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	for di in 0 .. res.diagnostics.len {
		res.diagnostics[di].message = res.diagnostics[di].message.clone()
		for ai in 0 .. res.diagnostics[di].message_args.len {
			res.diagnostics[di].message_args[ai] = res.diagnostics[di].message_args[ai].clone()
		}
	}
	env.free()
	for i in 0 .. bfs.len {
		mut mbf := unsafe { bfs[i] }
		mbf.free()
		unsafe {
			free(bfs[i])
		}
		mut msf := unsafe { sfs[i] }
		msf.free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res.diagnostics
}

fn p17d_lib_dts() string {
	return '
interface Symbol {
	readonly description: string | undefined;
}
interface SymbolConstructor {
	readonly iterator: unique symbol;
	readonly asyncIterator: unique symbol;
}
declare var Symbol: SymbolConstructor;
interface Array<T> {
	length: number;
	[Symbol.iterator](): IterableIterator<T>;
}
interface ReadonlyArray<T> {
	readonly length: number;
	[Symbol.iterator](): IterableIterator<T>;
}
interface String {
	readonly length: number;
	[Symbol.iterator](): IterableIterator<string>;
}
interface Function {}
interface Object {}
interface Boolean {}
interface Number {}
interface Promise<T> {
	then<R>(onfulfilled?: (v: T) => R | Promise<R>): Promise<R>;
}
interface IteratorYieldResult<TYield> {
	done?: false;
	value: TYield;
}
interface IteratorReturnResult<TReturn> {
	done: true;
	value: TReturn;
}
type IteratorResult<T, TReturn = any> = IteratorYieldResult<T> | IteratorReturnResult<TReturn>;
interface Iterator<T, TReturn = any, TNext = any> {
	next(...args: [] | [TNext]): IteratorResult<T, TReturn>;
}
interface Iterable<T> {
	[Symbol.iterator](): Iterator<T>;
}
interface IterableIterator<T> extends Iterator<T> {
	[Symbol.iterator](): IterableIterator<T>;
}
interface Generator<T = unknown, TReturn = any, TNext = any> extends Iterator<T, TReturn, TNext> {
	[Symbol.iterator](): Generator<T, TReturn, TNext>;
}
interface AsyncIterator<T, TReturn = any, TNext = any> {
	next(...args: [] | [TNext]): Promise<IteratorResult<T, TReturn>>;
}
interface AsyncIterable<T> {
	[Symbol.asyncIterator](): AsyncIterator<T>;
}
interface AsyncGenerator<T = unknown, TReturn = any, TNext = any> extends AsyncIterator<T, TReturn, TNext> {
	[Symbol.asyncIterator](): AsyncGenerator<T, TReturn, TNext>;
}
interface EffectIterator<A> {
	next(...args: ReadonlyArray<any>): IteratorResult<Effect<A>, A>;
}
interface Effect<A> {
	[Symbol.iterator](): EffectIterator<A>;
}
interface CustomAsyncOnly {
	[Symbol.asyncIterator](): AsyncGenerator<boolean, number, unknown>;
}
interface DualIter {
	[Symbol.iterator](): Generator<string, number, unknown>;
	[Symbol.asyncIterator](): AsyncGenerator<boolean, string, unknown>;
}
interface OverloadedBadIter {
	[Symbol.iterator](required: number): Generator<number, void, unknown>;
}
'
}

fn p17d_count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_p17d_sync_and_async_yield_star_iterability_and_memo() {
	src := '
declare const effNum: Effect<number>;
declare const asyncOnly: CustomAsyncOnly;
declare const dual: DualIter;
declare const badOverload: OverloadedBadIter;
declare const maybeEff: Effect<number> | number;
declare const arr: number[];
declare const tup: [string, number];

function* syncOk(): Generator<any, void, any> {
	const a: number = yield* effNum;
	const b: number = yield* effNum;
	const d: number = yield* dual;
	const arrR = yield* arr;
	const strR = yield* "abc";
	const tupR = yield* tup;
	void a; void b; void d; void arrR; void strR; void tupR;
}

function* syncBad(): Generator<any, void, any> {
	yield* asyncOnly;
	yield* asyncOnly;
	yield* 123;
	yield* 123;
	yield* badOverload;
	yield* maybeEff;
}

function* syncReturnMismatch(): Generator<any, void, any> {
	const wrongEff: string = yield* effNum;
	const wrongDual: string = yield* dual;
	void wrongEff; void wrongDual;
}

function* syncCollect() {
	const a: number = yield* effNum;
	const b: number = yield* effNum;
	return a + b;
}

async function* asyncOk(): AsyncGenerator<any, void, any> {
	const a: number = yield* asyncOnly;
	const b: number = yield* asyncOnly;
	const d: string = yield* dual;
	const e: number = yield* effNum;
	void a; void b; void d; void e;
}

async function* asyncBad(): AsyncGenerator<any, void, any> {
	yield* 123;
	yield* 123;
}

async function* asyncReturnMismatch(): AsyncGenerator<any, void, any> {
	const wrongDual: number = yield* dual;
	void wrongDual;
}

async function* asyncCollect() {
	const a: number = yield* asyncOnly;
	const b: string = yield* dual;
	return [a, b] as const;
}

const syncGenCheck: Generator<Effect<number>, number, unknown> = syncCollect();
const asyncGenCheck: AsyncGenerator<boolean, readonly [number, string], unknown> = asyncCollect();
void syncGenCheck;
void asyncGenCheck;
'
	diags := p17d_check([
		P17dFile{ name: 'lib.d.ts', src: p17d_lib_dts() },
		P17dFile{ name: 'main.ts', src: src },
	])
	// syncBad: asyncOnly x2, 123 x2, badOverload x1, maybeEff x1 => 6 TS2488
	assert p17d_count_code(diags, 2488) == 6, 'expected 6 TS2488, got ${p17d_count_code(diags, 2488)}: ${diags}'
	// asyncBad: 123 x2 => 2 TS2504
	assert p17d_count_code(diags, 2504) == 2, 'expected 2 TS2504, got ${p17d_count_code(diags, 2504)}: ${diags}'
	// syncReturnMismatch (2) + asyncReturnMismatch (1) => 3 TS2322
	assert p17d_count_code(diags, 2322) == 3, 'expected 3 TS2322, got ${p17d_count_code(diags, 2322)}: ${diags}'
}

fn test_p17d_yield_star_memo_disjoint_from_index_type() {
	mut e := new_p17d_env([
		P17dFile{ name: 'lib.d.ts', src: p17d_lib_dts() },
		P17dFile{
			name: 'a.d.ts'
			src:  '
type Obj = { a: number; b: string };
type UnionObj = { a: number } | { b: string };
'
		},
	])
	defer {
		e.free()
	}
	dual_sym := e.env.lookup_global('DualIter')
	dual_ty := e.c.get_declared_type_of_symbol(dual_sym)
	// Repeated public (async-capable) calls stay consistent
	y1, r1 := e.c.get_yield_star_types(dual_ty)
	y2, r2 := e.c.get_yield_star_types(dual_ty)
	assert y1 == y2 && r1 == r2
	assert e.c.is_type_identical_to(y1, e.store.boolean_type)
	assert e.c.is_type_identical_to(r1, e.store.string_type)
	assert e.c.get_yield_star_yielded_type(dual_ty) == y1
	assert e.c.get_yield_star_return_type(dual_ty) == r1
	// Ensure index_type_l1 keyof query on same type / union does not collide
	k_ty := e.c.get_index_type(dual_ty, checker.idx_none)
	assert k_ty != y1 && k_ty != r1
	// Re-read yield* memo after keyof query
	y3, r3 := e.c.get_yield_star_types(dual_ty)
	assert y3 == y1 && r3 == r1
}

fn test_p17d_st_has_this_type_and_instantiation() {
	src := '
interface WithThis {
	clone(): this;
	val: number;
}
interface WithThisSub extends WithThis {
	extra: string;
}
interface PlainBase {
	x: number;
	label: string;
}
interface PlainSub extends PlainBase {
	flag: boolean;
}
type Inter = WithThis & PlainBase;

class Builder {
	self(): this {
		return this;
	}
}
class DerivedBuilder extends Builder {
	tag: string = "";
}
class PlainClass {
	count: number = 0;
	getCount(): number {
		return this.count;
	}
}

declare const ws: WithThisSub;
declare const ps: PlainSub;
declare const ix: Inter;

const okBuilder: DerivedBuilder = new DerivedBuilder().self();
const badBuilder: number = new DerivedBuilder().self();
const okPlain: number = new PlainClass().getCount();
const okWs: WithThisSub = ws.clone();
const badWs: number = ws.clone();
const okPs: number = ps.x;
const okIx: Inter = ix.clone();
const badIx: number = ix.clone();
void okBuilder; void badBuilder; void okPlain; void okWs; void badWs; void okPs; void okIx; void badIx;
'
	diags := p17d_check([
		P17dFile{ name: 'lib.d.ts', src: p17d_lib_dts() },
		P17dFile{ name: 'main.ts', src: src },
	])
	assert p17d_count_code(diags, 2322) == 3, 'expected 3 TS2322, got ${p17d_count_code(diags, 2322)}: ${diags}'

	// Directly verify ST TypeStore.has_this_type distinguishes WithThis/Builder vs PlainClass/PlainBase
	mut e := new_p17d_env([
		P17dFile{ name: 'lib.d.ts', src: p17d_lib_dts() },
		P17dFile{
			name: 'st.ts'
			src:  '
class HasThis {
	me(): this { return this; }
}
class NoThis {
	n: number = 1;
	getN(): number { return 1; }
}
interface NoThisIface {
	n: number;
	label: string;
}
'
		},
	])
	defer {
		e.free()
	}
	assert !e.store.shared
	has_sym := e.env.lookup_global('HasThis')
	no_sym := e.env.lookup_global('NoThis')
	no_if_sym := e.env.lookup_global('NoThisIface')
	has_ty := e.c.get_declared_type_of_symbol(has_sym)
	no_ty := e.c.get_declared_type_of_symbol(no_sym)
	no_if_ty := e.c.get_declared_type_of_symbol(no_if_sym)
	e.c.check_source_file(1)
	assert e.store.has_this_type(has_ty), 'HasThis should have has_this_type set in ST'
	assert !e.store.has_this_type(no_ty), 'NoThis must not have has_this_type set in ST'
	assert !e.store.has_this_type(no_if_ty), 'NoThisIface must not have has_this_type set in ST'
	// Property lookup on NoThis and NoThisIface still works cleanly after HasThis populated this_types
	p_n := e.c.get_property_of_type(no_ty, e.atoms.intern('n')) or {
		panic('missing NoThis.n')
	}
	assert p_n.prop_type == e.store.number_type
	p_if := e.c.get_property_of_type(no_if_ty, e.atoms.intern('label')) or {
		panic('missing NoThisIface.label')
	}
	assert p_if.prop_type == e.store.string_type
}
