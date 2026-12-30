module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct Pr2FileSpec {
	name string
	src  string
}

struct Pr2DiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn pr2_check_files(files []Pr2FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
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

fn pr2_strict_jsx_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		jsx:                   .react_jsx
	}
}

fn pr2_diag_sigs(res checker.CheckResult) []Pr2DiagSig {
	mut out := []Pr2DiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << Pr2DiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn pr2_assert_mode_parity(files []Pr2FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := pr2_check_files(files, opts, .single_threaded, 1)
	res_par := pr2_check_files(files, opts, .parallel, 4)
	res_fast := pr2_check_files(files, opts, .fast, 4)
	st_sigs := pr2_diag_sigs(res_st)
	par_sigs := pr2_diag_sigs(res_par)
	fast_sigs := pr2_diag_sigs(res_fast)
	assert st_sigs == par_sigs, 'single_threaded vs parallel mismatch:\nst=${st_sigs}\npar=${par_sigs}'
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn test_pr2_relater_pure_cache_and_error_elaboration_parity() {
	// Exercise pure comparisons excluded by can_share_relation (anonymous object literals,
	// fresh literals, indexed access, type params, template literals, recursive interfaces),
	// followed by failing comparisons with error_node at distinct call/assign sites.
	src := '
interface Box<T> {
	value: T;
	meta: { id: number; tag: "a" | "b" };
}

interface RecNode {
	val: number;
	next?: RecNode;
}

type Keyed<T, K extends keyof T> = T[K];

function checkPure<T extends { a: number; b: string }>(
	x: T,
	k: T["a"],
	rec: RecNode
): number {
	const ok1: { a: number; b: string } = x;
	const ok2: { a: number; b: string } = x;
	const r1: RecNode = rec;
	const r2: RecNode = rec;
	const lit1: "hello_world" = "hello_world";
	const t1: `hello_\${string}` = lit1;
	const t2: `hello_\${string}` = lit1;
	const k1: T["a"] = k;
	const k2: T["a"] = k1;
	return ok1.a + ok2.a + r1.val + r2.val + (t1 === t2 && k1 === k2 ? 1 : 0);
}

const fresh1 = { a: 1, b: "x" };
const fresh2 = { a: 2, b: "y" };

function checkRelCacheErrorSites() {
	const a = { kind: "left", count: "bad" };
	const b = { kind: "left", count: "bad" };
	const p1: { kind: "left"; count: number } = a;
	const p2: { kind: "left"; count: number } = b;
	const p3: { kind: "left"; count: number } = { kind: "left", count: "bad", extra: true };
	const p4: { kind: "left"; count: number } = { kind: "left", count: "bad", extra: true };
	const ok1: { a: number; b: string } = fresh1;
	const ok2: { a: number; b: string } = fresh2;
	return [p1, p2, p3, p4, ok1, ok2];
}

function checkTemplateAndRecursiveFail(rec: RecNode) {
	const badT1: `prefix_\${string}` = "other_abc";
	const badT2: `prefix_\${string}` = "other_abc";
	const badR1: { val: string; next?: RecNode } = rec;
	const badR2: { val: string; next?: RecNode } = rec;
	return [badT1, badT2, badR1, badR2];
}
'
	res := pr2_assert_mode_parity([Pr2FileSpec{
		name: 'rel_pure_err.ts'
		src:  src
	}], pr2_strict_jsx_opts())
	// p1, p2 (2322), p3, p4 (2353), badT1, badT2 (2322), badR1, badR2 (2322) -> 8 errors at 8 distinct positions
	assert res.diagnostics.len == 8, 'expected 8 diagnostics at distinct error nodes, got ${res.diagnostics.len}: ${res.diagnostics.map(it.message)}'
	mut positions := map[i32]bool{}
	for d in res.diagnostics {
		assert !positions[d.start], 'duplicate diagnostic position ${d.start}'
		positions[d.start] = true
	}
}

fn test_pr2_inference_memo_prior_fixed_skip_identical_and_inner_walks() {
	src := '
type EvA = { type: "a"; payload: number; nested: { x: string; y: boolean } };
type EvB = { type: "b"; payload: string; nested: { x: number; y: boolean } };
type EvC = { type: "c"; payload: boolean; nested: { x: string; y: number } };
type EvUnion = EvA | EvB | EvC;

declare function extract<K extends EvUnion["type"]>(
	kind: K,
	item: Extract<EvUnion, { type: K }>,
	cb: (ev: Extract<EvUnion, { type: K }>) => void
): Extract<EvUnion, { type: K }>;

function testRepeatedInference() {
	const r1 = extract("a", { type: "a", payload: 1, nested: { x: "ok", y: true } }, (ev) => {
		const p: number = ev.payload;
		const nx: string = ev.nested.x;
	});
	const r2 = extract("a", { type: "a", payload: 2, nested: { x: "ok2", y: false } }, (ev) => {
		const p: number = ev.payload;
		const nx: string = ev.nested.x;
	});
	const r3 = extract("b", { type: "b", payload: "hi", nested: { x: 10, y: true } }, (ev) => {
		const p: string = ev.payload;
		const nx: number = ev.nested.x;
	});
	const r4 = extract("b", { type: "b", payload: "hi2", nested: { x: 20, y: false } }, (ev) => {
		const p: string = ev.payload;
		const nx: number = ev.nested.x;
	});
	const bad = extract("a", { type: "a", payload: "wrong", nested: { x: "ok", y: true } }, (ev) => {});
	return [r1, r2, r3, r4, bad];
}

// Nested signature & mapped type inference (depth > 0) + prior candidates
interface Pair<A, B> { first: A; second: B; }
declare function combine<A, B, C>(
	p1: Pair<A, B>,
	p2: { transform: (a: A, b: B) => C },
	p3: { check: (c: C) => boolean }
): C;

function testPriorAndInner() {
	const c1: string = combine(
		{ first: 1, second: true },
		{ transform: (a, b) => (b ? "yes" : "no") },
		{ check: (c) => c.length > 0 }
	);
	const c2: string = combine(
		{ first: 2, second: false },
		{ transform: (a, b) => (b ? "yes" : "no") },
		{ check: (c) => c.length > 1 }
	);
	const cBadRaw = combine(
		{ first: 2, second: false },
		{ transform: (a, b) => (b ? "yes" : "no") },
		{ check: (c) => c.length > 1 }
	);
	const cBad: number = cBadRaw;
	return [c1, c2, cBad];
}
'
	res := pr2_assert_mode_parity([Pr2FileSpec{
		name: 'infer_memo.ts'
		src:  src
	}], pr2_strict_jsx_opts())
	assert res.diagnostics.len == 2, 'expected exactly 2 diagnostics (bad payload & cBad return), got ${res.diagnostics.len}: ${res.diagnostics.map(it.message)}'
}

fn test_pr2_jsx_templates_spread_order_skipped_attrs_callbacks_children_refs() {
	tsx_defs := '
declare namespace JSX {
	interface Element { __jsx: true }
	interface IntrinsicAttributes { key?: string | number }
	interface ElementAttributesProperty { props: {} }
	interface ElementChildrenAttribute { children: {} }
	interface IntrinsicElements {
		div: { id?: string; className?: string; title?: string; onClick?: (ev: { x: number }) => void; children?: any };
		span: { text: string; children?: any };
	}
}
'
	tsx_app := '
interface ItemProps<T> {
	items: readonly T[];
	renderItem: (item: T, index: number) => JSX.Element;
	onClick?: () => void;
}
declare function List<T>(props: ItemProps<T>): JSX.Element;

declare function UninferredPair<T, U>(props: {
	produce: () => U;
	consume: (val: U, tag: T) => void;
	tag: T;
}): JSX.Element;

declare function WithChild<T>(props: {
	seed: T;
	children: (v: T) => string;
}): JSX.Element;

declare function ExplicitBox<T>(props: { val: T }): JSX.Element;

declare class ClassComp<P extends { label: string }> {
	props: P;
	constructor(props: P);
}

declare function SimpleCard(props: { title: string; count?: number; ref?: (el: number) => void }): JSX.Element;

declare function GridObj<DataRow extends Record<string, any>>(props: {
	data: DataRow[];
	grid: {
		renderCell: (row: DataRow) => JSX.Element;
		onExtra?: (flag: boolean, row: DataRow) => void;
	};
}): JSX.Element;

function app() {
	const a = { title: "fromA" };
	const b = { title: 123 };
	// 1. Spread order sensitivity: {...b} title="ok" {...a} => ok; {...a} {...b} => TS2322
	const sp1 = <SimpleCard {...b} title="ok" {...a} />;
	const sp2 = <SimpleCard {...a} {...b} />;

	// 2. Repeated generic List + check_jsx_skipped_attributes ctx_props reuse + non-T onClick
	const l1 = <List items={[1, 2, 3]} renderItem={(it, idx) => <span>{String(it + idx)}</span>} onClick={() => {}} />;
	const l2 = <List items={["a", "b"]} renderItem={(it, idx) => <span>{it.toUpperCase()}</span>} onClick={() => {}} />;
	const lBad = <List items={[1, 2]} renderItem={(it) => <span>{it.toUpperCase()}</span>} />;

	// 3. Uninferred U from produce -> consume callback
	const u1 = <UninferredPair tag="k" produce={() => 42} consume={(v, t) => { const n: number = v + 1; const s: string = t; }} />;
	const uBad = <UninferredPair tag="k" produce={() => 42} consume={(v) => { const s: string = v; }} />;

	// 4. Deferred contextual child expression
	const c1 = <WithChild seed={99}>{(v) => v.toFixed(2)}</WithChild>;
	const cBad = <WithChild seed={99}>{(v) => v.toUpperCase()}</WithChild>;

	// 5. Explicit type-arg template reuse & error check
	const eb1 = <ExplicitBox<string> val="ok" />;
	const eb2 = <ExplicitBox<string> val="still_ok" />;
	const ebBad = <ExplicitBox<number> val="wrong" />;

	// 6. Class component + ref callback + intrinsic templates
	const cl1 = <ClassComp label="hi" />;
	const clBad = <ClassComp label={42} />;
	const cardRef = <SimpleCard title="ref" ref={(el) => { const n: number = el + 1; }} />;
	const cardRefBad = <SimpleCard title="ref" ref={(el) => { const s: string = el; }} />;
	const d1 = <div id="root" onClick={(ev) => { const x: number = ev.x; }}><span text="ok" /></div>;
	const dBad = <div id="root" onClick={(ev) => { const s: string = ev.x; }} />;
	const arityBad = <WithChild seed={1}>{1}{2}</WithChild>;

	// 7. Object-valued skipped attribute containing contextual callback must still run Pass 2 infer_types
	const unknownRows: unknown = [];
	const renderSpecificCell = (row: { id: string; count: number }) => <span>{row.id}</span>;
	const gBad = <GridObj data={unknownRows} grid={{ renderCell: renderSpecificCell, onExtra: (_f, r) => { const s: string = r.id; } }} />;

	return [sp1, sp2, l1, l2, lBad, u1, uBad, c1, cBad, eb1, eb2, ebBad, cl1, clBad, cardRef, cardRefBad, d1, dBad, arityBad, gBad];
}
'
	files := [
		Pr2FileSpec{
			name: 'jsx_defs.d.ts'
			src:  tsx_defs
		},
		Pr2FileSpec{
			name: 'app.tsx'
			src:  tsx_app
		},
	]
	res := pr2_assert_mode_parity(files, pr2_strict_jsx_opts())
	// Expected errors: sp2, lBad, uBad, cBad, ebBad, clBad, cardRefBad, dBad, arityBad, gBad (10 errors)
	assert res.diagnostics.len >= 9, 'expected >= 9 JSX diagnostics, got ${res.diagnostics.len}: ${res.diagnostics.map(it.message)}'
	mut saw_2746 := false
	mut saw_grid_inferred := false
	for d in res.diagnostics {
		if d.code == 2746 {
			saw_2746 = true
		}
		if d.message.contains('({ ... } & { ... })[]') || d.message.contains('(Record<string, any> & { ... })[]') {
			saw_grid_inferred = true
		}
		assert !d.message.contains('{ [x: string]: any; }[]'), 'GridObj DataRow fell back to constraint instead of Pass 2 inference: ${d.message}'
	}
	assert saw_2746, 'expected TS2746 children arity mismatch, got ${res.diagnostics.map(it.code)}'
	assert saw_grid_inferred, 'expected GridObj Pass 2 inference to report ({ ... } & { ... })[] or (Record<string, any> & { ... })[], got ${res.diagnostics.map(it.message)}'
}

fn test_pr2_checker_direct_relater_and_infer_shadow_parity() {
	// Direct unit check on Checker: verify repeated pure relations & inference memo replay
	// match uncached results identically.
	src := '
interface Item<T> { id: T; label: string; }
function idFn<T>(x: Item<T>): Item<T> { return x; }
const a = { id: 1, label: "x" };
const b = { id: 2, label: "y" };
const r1 = idFn(a);
const r2 = idFn(b);
'
	opts := pr2_strict_jsx_opts()
	atoms := mem.new_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'shadow.ts'
		path:      'shadow.ts'
	}, src, .ts, atoms, unsafe { nil })
	mut sf_ptr := &ast.SourceFileData{}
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
	store := checker.new_type_store(false, atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	mut c := checker.new_checker(env, store, rels, unsafe { nil }, .single_threaded, true,
		0, unsafe { nil })

	// Create pure anonymous object types & type param to test repeated is_type_assignable_to & is_type_identical_to
	obj1 := c.create_anonymous_object_type([
		checker.new_property_info(atoms.intern('x'), store.number_type),
	], []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{}, checker.of_anonymous)
	obj2 := c.create_anonymous_object_type([
		checker.new_property_info(atoms.intern('x'), store.number_type),
	], []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{}, checker.of_anonymous)
	obj_bad := c.create_anonymous_object_type([
		checker.new_property_info(atoms.intern('x'), store.string_type),
	], []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{}, checker.of_anonymous)

	assert c.is_type_assignable_to(obj1, obj2)
	assert c.is_type_assignable_to(obj1, obj2)
	assert !c.is_type_assignable_to(obj_bad, obj2)
	assert !c.is_type_assignable_to(obj_bad, obj2)
	assert c.is_type_identical_to(obj1, obj2)
	assert c.is_type_identical_to(obj1, obj2)
	assert !c.is_type_identical_to(obj_bad, obj2)
	assert !c.is_type_identical_to(obj_bad, obj2)

	// Test infer_types memo replay across fresh InferenceContexts
	tp := store.alloc_raw_type(checker.TypeData{
		kind:  .type_parameter
		flags: checker.tf_type_parameter
	})
	tgt_obj := c.create_anonymous_object_type([
		checker.new_property_info(atoms.intern('x'), tp),
		checker.new_property_info(atoms.intern('y'), store.string_type),
		checker.new_property_info(atoms.intern('z'), store.boolean_type),
		checker.new_property_info(atoms.intern('w'), store.number_type),
	], []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{}, checker.of_anonymous)
	src_obj := c.create_anonymous_object_type([
		checker.new_property_info(atoms.intern('x'), store.number_type),
		checker.new_property_info(atoms.intern('y'), store.string_type),
		checker.new_property_info(atoms.intern('z'), store.boolean_type),
		checker.new_property_info(atoms.intern('w'), store.number_type),
	], []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{}, checker.of_anonymous)

	for _ in 0 .. 4 {
		mut ictx := c.create_inference_context([tp])
		c.infer_types(mut ictx, src_obj, tgt_obj, false, 0)
		inferred := c.get_inferred_types(mut ictx)
		assert inferred.len == 1
		assert inferred[0] == store.number_type
		unsafe {
			inferred.free()
		}
		ictx.free()
	}

	// Stress WorkerInferMemo delta pool & slot eviction across fresh InferenceContexts
	tp2 := store.alloc_raw_type(checker.TypeData{
		kind:  .type_parameter
		flags: checker.tf_type_parameter
	})
	tp3 := store.alloc_raw_type(checker.TypeData{
		kind:  .type_parameter
		flags: checker.tf_type_parameter
	})
	for iter in 0 .. 1200 {
		p_name := atoms.intern('p_${iter}')
		dyn_tgt := c.create_anonymous_object_type([
			checker.new_property_info(p_name, tp),
			checker.new_property_info(atoms.intern('b'), tp2),
			checker.new_property_info(atoms.intern('c'), tp3),
			checker.new_property_info(atoms.intern('k'), store.string_type),
		], []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{}, checker.of_anonymous)
		dyn_src := c.create_anonymous_object_type([
			checker.new_property_info(p_name, store.number_type),
			checker.new_property_info(atoms.intern('b'), store.string_type),
			checker.new_property_info(atoms.intern('c'), store.boolean_type),
			checker.new_property_info(atoms.intern('k'), store.string_type),
		], []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{}, checker.of_anonymous)
		for _ in 0 .. 2 {
			mut ictx := c.create_inference_context([tp, tp2, tp3])
			c.infer_types(mut ictx, dyn_src, dyn_tgt, false, 0)
			inferred := c.get_inferred_types(mut ictx)
			assert inferred.len == 3
			assert inferred[0] == store.number_type
			assert inferred[1] == store.string_type
			assert inferred[2] == store.boolean_type
			unsafe {
				inferred.free()
			}
			ictx.free()
		}
	}

	c.free()
	unsafe {
		free(c)
	}
	store.free()
	unsafe {
		free(store)
	}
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
}

fn test_pr2b_pipe_distinct_until_changed_contextual_call_inference() {
	src := '
interface Array<T> { push(...items: T[]): number; }
type Partial<T> = { [P in keyof T]?: T[P] };
interface Unsubscribable { unsubscribe(): void; }
interface Observer<TValue, TError> {
	next: (value: TValue) => void;
	error: (err: TError) => void;
	complete: () => void;
}
interface Subscribable<TValue, TError> {
	subscribe(observer: Partial<Observer<TValue, TError>>): Unsubscribable;
}
interface Observable<TValue, TError> extends Subscribable<TValue, TError> {
	pipe<T1, E1>(
		op1: (source: Subscribable<TValue, TError>) => Subscribable<T1, E1>,
	): Observable<T1, E1>;
}
type MonoTypeOperatorFunction<TValue, TError> = (
	source: Subscribable<TValue, TError>,
) => Subscribable<TValue, TError>;

declare function observable<TValue, TError = unknown>(
	sub: (observer: Observer<TValue, TError>) => void,
): Observable<TValue, TError>;

declare function distinctUntilChanged<TValue, TError>(
	compare?: (a: TValue, b: TValue) => boolean,
): MonoTypeOperatorFunction<TValue, TError>;

declare function distinctUntilDeepChanged<TValue, TError>(): MonoTypeOperatorFunction<TValue, TError>;

function runTests() {
	const s1 = observable<number, never>((obs) => { obs.next(1); });
	const results1: number[] = [];
	const d1 = s1.pipe(distinctUntilChanged());
	d1.subscribe({ next: (value) => results1.push(value) });

	const s2 = observable<{ a: number; b: { c: string } }, never>((obs) => {
		obs.next({ a: 1, b: { c: "x" } });
	});
	const results2: { a: number; b: { c: string } }[] = [];
	const d2 = s2.pipe(distinctUntilDeepChanged());
	d2.subscribe({ next: (value) => results2.push(value) });

	const badResults: string[] = [];
	d1.subscribe({ next: (value) => badResults.push(value) });
}
'
	res := pr2_assert_mode_parity([Pr2FileSpec{
		name: 'pipe_ops.ts'
		src:  src
	}], pr2_strict_jsx_opts())
	assert res.diagnostics.len == 1, 'expected exactly 1 TS2345 error on badResults.push(value), got ${res.diagnostics.len}: ${res.diagnostics.map(it.message)}'
	assert res.diagnostics[0].code == 2345, 'expected TS2345, got ${res.diagnostics[0].code}'
}
