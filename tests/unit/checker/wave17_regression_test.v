module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W17FileSpec {
	name string
	text string
}

fn w17_check_files(specs []W17FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w17_strict_opts() tsmod.CompilerOptions {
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

fn w17_check(text string) checker.CheckResult {
	return w17_check_files([
		W17FileSpec{
			name: 'w17.ts'
			text: text
		},
	], w17_strict_opts(), .single_threaded, 1)
}

fn test_wave17_spread_readonly_override_and_conditional_fallback() {
	res := w17_check("
interface Codec<T, E> {
	readonly Type: T;
	readonly Encoded: E;
	pipe<B>(ab: (a: this) => B): B;
}
interface NullOr<S extends Codec<any, any>> extends Codec<S['Type'] | null, S['Encoded'] | null> {
	pipe<B>(ab: (a: this) => B): B;
}
declare function makeNullOr<S extends Codec<any, any>>(s: S): NullOr<S>;
interface DateTimeUtc extends Codec<string, string> {}
interface DateTimeUtcFromString extends Codec<DateTimeUtc, string> {}
declare const DateTimeUtcFromString: DateTimeUtcFromString;
interface WithDefault<S extends Codec<any, any>, R = never> extends Codec<S['Type'], S['Encoded'] | undefined> {
	_s: S;
	_r: R;
}
declare function withDefault<S extends Codec<any, any>, R = never>(
	def: S['Encoded']
): (self: S) => WithDefault<S, R>;

interface Struct<Fields> {
	mapFields<To>(f: (fields: { readonly [K in keyof Fields]: Fields[K] }) => To): Struct<To>;
}
declare const appThread: Struct<{
	settledAt: WithDefault<NullOr<DateTimeUtc>, never>;
	id: string;
}>;
const appThreadJson = appThread.mapFields((fields) => ({
	...fields,
	settledAt: makeNullOr(DateTimeUtcFromString).pipe(
		withDefault(null)
	),
}));
const checkJson: Struct<{
	settledAt: WithDefault<NullOr<DateTimeUtcFromString>, never>;
	id: string;
}> = appThreadJson;

// Many conditional spreads exceeding Cartesian cap must not downgrade required fields to optional
type MyPartial<T> = { [P in keyof T]?: T[P] };
interface Config {
	readonly a: number;
	readonly b: string;
	readonly c: boolean;
}
function mergeConfig(cur: Config, cond: boolean, p?: MyPartial<Config>): Config {
	return {
		...cur,
		...(cond ? { a: 1 } : {}),
		...(cond ? { b: 'x' } : {}),
		...(cond ? { c: false } : {}),
		...(p?.a !== undefined ? { a: p.a } : {}),
		...(p?.b !== undefined ? { b: p.b } : {}),
		...(p?.c !== undefined ? { c: p.c } : {}),
	};
}
")
	assert res.diagnostics.len == 0
}

fn test_wave17_switch_destructured_tuple_and_object_siblings() {
	res := w17_check("
type PromiseChunk =
	| [id: number, status: 0, value: { ok: string }]
	| [id: number, status: 1, error: unknown];

function handleChunk(chunk: PromiseChunk): string {
	const [_id, status, data] = chunk;
	switch (status) {
		case 0:
			return data.ok;
		case 1:
			return data === null ? 'nil' : 'ok';
	}
}

type EventMsg =
	| { kind: 'text'; body: string }
	| { kind: 'num'; count: number };

function handleEvent(ev: EventMsg): number {
	const { kind, body, count } = ev;
	switch (kind) {
		case 'text':
			return body.length;
		case 'num':
			return count;
	}
}

function handleTupleDefault(chunk: PromiseChunk): string {
	const [_id, status, data] = chunk;
	switch (status) {
		case 1:
			return 'err';
		default:
			return data.ok;
	}
}
")
	assert res.diagnostics.len == 0
}

fn test_wave17_union_type_param_predicate_narrowing_directly_related() {
	res := w17_check("
interface Box<T> { readonly kind: 'box'; value: T; }
declare function isBox<U = unknown>(x: unknown): x is Box<U>;
declare function makeBox<T>(v: T): Box<T>;

function wrapBox<T>(val: Box<T> | T): Box<T> {
	if (isBox(val)) {
		return val;
	} else {
		return makeBox(val);
	}
}

declare function isStr(x: unknown): x is string;
declare function fail(msg: string): never;
function narrowUndefinedTp<T>(val: T | undefined): T & string {
	if (isStr(val)) {
		return val;
	}
	return fail('not str');
}
")
	assert res.diagnostics.len == 0
}

fn test_wave17_call_arg_cache_suppressed_hit_isolation() {
	specs := [
		W17FileSpec{
			name: '/w17/cache.ts'
			text: '
interface Box<T> {
	run<U>(fn: (x: T) => U): U;
}
declare const numBox: Box<number>;
const okVal: number = numBox.run((x) => x + 1);
const badVal = numBox.run((x) => {
	const bad: string = x + 1;
	return bad;
});
'
		},
	]
	r_st := w17_check_files(specs, w17_strict_opts(), .single_threaded, 1)
	assert r_st.diagnostics.len == 1
	assert r_st.diagnostics[0].code == 2322
	r_mt := w17_check_files(specs, w17_strict_opts(), .parallel, 4)
	assert r_mt.diagnostics.len == 1
	assert r_mt.diagnostics[0].code == 2322
	r_fast := w17_check_files(specs, w17_strict_opts(), .fast, 4)
	assert r_fast.diagnostics.len == 1
	assert r_fast.diagnostics[0].code == 2322
}

fn test_wave17_call_arg_cache_fixed_generic_arg_diagnostics() {
	res := w17_check('
declare function map<T, U>(f: (x: T) => U, xs: T[]): U[];
map((a) => a.length, [1]);

declare function bar<T, U>(f: (x: T) => void, xs: T[]): U;
bar((a) => a.length, [1]);
')
	assert res.diagnostics.len == 2
	assert res.diagnostics[0].code == 2339
	assert res.diagnostics[1].code == 2339
}
