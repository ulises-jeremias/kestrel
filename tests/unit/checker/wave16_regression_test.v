module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W16FileSpec {
	name string
	text string
}

fn w16_check_files(specs []W16FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w16_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		strict_null_checks:            .ts_true
		no_implicit_any:               .ts_true
		strict_function_types:         .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}
}

fn w16_check(text string) checker.CheckResult {
	return w16_check_files([
		W16FileSpec{
			name: 'w16.ts'
			text: text
		},
	], w16_strict_opts(), .single_threaded, 1)
}

fn test_wave16_discriminated_intersection_assignability_narrowing() {
	code := "
interface BaseEl { id: string; isDeleted: boolean; x: number; y: number; }
interface RectEl extends BaseEl { type: 'rect'; w: number; }
interface TextEl extends BaseEl { type: 'text'; text: string; }
interface LineEl extends BaseEl { type: 'line'; points: number[]; }
interface ArrowEl extends BaseEl { type: 'arrow'; points: number[]; endArrow: boolean; }
interface ImageEl extends BaseEl { type: 'image'; fileId: string; }
interface FrameEl extends BaseEl { type: 'frame'; name: string; }
interface FreedrawEl extends BaseEl { type: 'freedraw'; pressures: number[]; }
interface DiamondEl extends BaseEl { type: 'diamond'; corner: number; }
type AnyEl = RectEl | TextEl | LineEl | ArrowEl | ImageEl | FrameEl | FreedrawEl | DiamondEl;
type NonDeleted<T> = T & { readonly isDeleted: false };
type ActiveEl = NonDeleted<AnyEl>;

declare function isTextEl(el: AnyEl): el is TextEl;
declare function isPathEl(el: AnyEl): el is LineEl | ArrowEl;

function inspectEl(el: ActiveEl): number {
	if (isTextEl(el)) {
		const txt: string = el.text;
		const del: false = el.isDeleted;
		return txt.length + (del ? 0 : 1);
	}
	if (isPathEl(el)) {
		const pts: number[] = el.points;
		return pts.length;
	}
	if (el.type === 'diamond') {
		return el.corner;
	}
	return el.x + el.y;
}

function onlyTextBad(el: NonDeleted<TextEl>) {
	if (isTextEl(el)) {
		return el.text.length;
	} else {
		const imposs: never = el;
		return imposs;
	}
}
"
	res_1t := w16_check_files([W16FileSpec{
		name: 'w16_disc.ts'
		text: code
	}], w16_strict_opts(), .single_threaded, 1)
	assert res_1t.diagnostics.len == 0
	assert res_1t.stats.types < 2500

	res_mt := w16_check_files([W16FileSpec{
		name: 'w16_disc.ts'
		text: code
	}], w16_strict_opts(), .parallel, 4)
	assert res_mt.diagnostics.len == 0
}

fn test_wave16_assert_property_access_discriminant_narrowing() {
	res := w16_check("
declare function assert(val: unknown): asserts val;
type Reason = { _tag: 'Unique'; constraint: string } | { _tag: 'Other'; code: number };
function handleDup(dup: { reason: Reason }): string {
	assert(dup.reason._tag === 'Unique');
	return dup.reason.constraint;
}

type ConnState = { status: 'ready'; token: string } | { status: 'closed'; err: number };
function handleConn(box: { conn: ConnState | undefined }): string {
	assert(box.conn !== undefined);
	assert(box.conn.status === 'ready');
	return box.conn.token;
}
")
	assert res.diagnostics.len == 0

	res_err := w16_check("
declare function assert(val: unknown): asserts val;
type Reason = { _tag: 'Unique'; constraint: string } | { _tag: 'Other'; code: number };
function handleDupErr(dup: { reason: Reason }): number {
	assert(dup.reason._tag === 'Unique');
	return dup.reason.code;
}
")
	assert res_err.diagnostics.len == 1
	assert res_err.diagnostics[0].code == 2339
}

fn test_wave16_overload_callback_arity_rejection_and_single_check() {
	res := w16_check('
declare function dispatch(fn: () => number): number;
declare function dispatch(tag: string): number;
declare function dispatch<A, B>(fn: (a: { len: number }, b: { ok: boolean }) => A, map?: (v: A) => B): B;
const out = dispatch((a, b) => a.len + (b.ok ? 1 : 0));

interface Box<T> {
	run<U>(fn: (x: T) => U): U;
}
declare const numBox: Box<number>;
const mapped: number = numBox.run((x) => x + 1);
')
	assert res.diagnostics.len == 0

	// Inner diagnostic inside single generic callback must emit exactly once (not duplicated across Pass 2 + Final Check).
	res_once := w16_check('
interface Box<T> {
	run<U>(fn: (x: T) => U): U;
}
declare const numBox: Box<number>;
const bad = numBox.run((x) => {
	const s: string = x + 1;
	return s;
});
')
	assert res_once.diagnostics.len == 1
	assert res_once.diagnostics[0].code == 2322
}

fn test_wave16_call_arg_cache_nested_combinator_reuse() {
	specs := [
		W16FileSpec{
			name: '/w16/comb.ts'
			text: '
interface Wrap<A> { readonly val: A; }
declare function map<A, B>(f: (a: A) => B): (w: Wrap<A>) => Wrap<B>;
declare function pipe<A, B>(a: A, ab: (a: A) => B): B;
declare function pipe<A, B, C>(a: A, ab: (a: A) => B, bc: (b: B) => C): C;
declare function pipe<A, B, C, D>(a: A, ab: (a: A) => B, bc: (b: B) => C, cd: (c: C) => D): D;
declare const start: Wrap<number>;
const res: Wrap<number> = pipe(
	start,
	map((n) => n + 2),
	map((n) => n * 3),
	map((n) => n - 1),
);
'
		},
	]
	r_st := w16_check_files(specs, w16_strict_opts(), .single_threaded, 1)
	assert r_st.diagnostics.len == 0
	r_mt := w16_check_files(specs, w16_strict_opts(), .parallel, 4)
	assert r_mt.diagnostics.len == 0
	r_fast := w16_check_files(specs, w16_strict_opts(), .fast, 4)
	assert r_fast.diagnostics.len == 0
}
