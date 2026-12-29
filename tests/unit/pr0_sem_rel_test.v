module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct Pr0SemRelFileSpec {
	name string
	src  string
}

fn pr0_sem_rel_check(src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	return pr0_sem_rel_check_files([Pr0SemRelFileSpec{
		name: 'pr0_sem_rel.ts'
		src:  src
	}], opts, mode, workers)
}

fn pr0_sem_rel_check_files(files []Pr0SemRelFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn pr0_sem_rel_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn pr0_sem_rel_nonstrict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_false
		strict_null_checks:    .ts_false
		no_implicit_any:       .ts_false
		strict_function_types: .ts_false
	}
}

fn test_pr0_sem_rel_tuple_spread_call_arity_and_elem_types() {
	src := '
interface Req { url: string; }
interface Res { status: number; }
declare function handler(req: Req, res: Res): void;
declare const okArgs: [Req, Res];
declare const brandedArgs: [Req, Res] & { _brand: "pair" };
declare const badElemArgs: [{ url: number }, Res];
declare const shortArgs: [Req];
declare const extraArgs: [Req, Res, boolean];

handler(...okArgs);
handler(...brandedArgs);
handler(...badElemArgs);
handler(...shortArgs);
handler(...extraArgs);
'
	res := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 3, 'expected 3 diagnostics, got ${res.diagnostics}'
	assert res.diagnostics[0].code == 2345
	assert res.diagnostics[1].code == 2554
	assert res.diagnostics[2].code == 2554
}

fn test_pr0_sem_rel_unbounded_type_param_empty_object_strict() {
	src := '
function f<T>(x: T) {
	const o: {} = x;
	return o;
}
'
	strict_res := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert strict_res.diagnostics.any(it.code == 2322), 'expected TS2322 in strict mode, got ${strict_res.diagnostics}'

	nonstrict_res := pr0_sem_rel_check(src, pr0_sem_rel_nonstrict_opts(), .single_threaded,
		1)
	assert nonstrict_res.diagnostics.len == 0, 'unexpected nonstrict diags: ${nonstrict_res.diagnostics}'
}

fn test_pr0_sem_rel_function_assignability_with_array_like() {
	src := '
interface ArrayLike<T> {
	readonly length: number;
	readonly [n: number]: T;
}
interface FnWithLen {
	(): void;
	readonly length: number;
}
declare const fnWithLen: FnWithLen;
const fn = (): void => {};
const a: ArrayLike<any> = fnWithLen;
const r: { [k: string]: unknown; [n: number]: unknown } = fn;
void a;
void r;
'
	res := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 2, 'expected 2 diagnostics, got ${res.diagnostics}'
	for d in res.diagnostics {
		assert d.code == 2322
		assert d.message_chain.any(it.code == 2329), 'expected TS2329 chain, got ${d}'
	}
}

fn test_pr0_sem_rel_unknown_assignable_to_indexed_access_union() {
	src := '
interface AnyRoot { ctx: any; }
export function g<TRoot extends AnyRoot>(u: unknown) {
	let ctx: TRoot["ctx"] | undefined = u;
	return ctx;
}
'
	res := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics}'
}

fn test_pr0_sem_rel_optional_union_prop_target_split() {
	src := '
const x: { foo?: number | undefined } = {};
const y: { foo?: undefined } | { foo: number } = x;
const bad: { foo?: string | undefined } = {};
const y2: { foo?: undefined } | { foo: number } = bad;
void y;
void y2;
'
	res := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 1, 'expected 1 diagnostic on bad, got ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322
}

fn test_pr0_sem_rel_simplifying_conditional_with_interior_conditional() {
	src := '
function f<T>(
	a: T extends number ? (T extends string ? string : string) : never
): T extends string ? string : string {
	return a;
}
void f;
'
	res := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics}'
}

fn test_pr0_sem_rel_type_param_chains_and_object_literal_widening() {
	src := '
function foo<T extends { a: string }>(x: T) {
	x = { a: "abc", b: 20, c: 30 };
	return x;
}
function baz<T extends { a: string }>(x: T) {
	x = { a: "not ok" };
	return x;
}
void foo;
void baz;
'
	res := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 2, 'expected 2 diagnostics, got ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[0].message.contains('{ a: string; b: number; c: number; }')
	assert res.diagnostics[0].message_chain.any(it.code == 5082)
	assert res.diagnostics[1].code == 2322
	assert res.diagnostics[1].message.contains('{ a: string; }')
	assert res.diagnostics[1].message_chain.any(it.code == 5075)
}

fn test_pr0_sem_rel_tuple_min_length_2618_and_optional_range_2554() {
	src := '
function f<T extends [string]>(args: [...string[], ...T]) {
	void args;
}
f([]);

function g<T>(a: T, b?: T, c?: T) {
	return a;
}
g();
'
	res := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 2, 'expected 2 diagnostics, got ${res.diagnostics}'
	assert res.diagnostics[0].code == 2345
	assert res.diagnostics[0].message_chain.any(it.code == 2618)
	assert res.diagnostics[1].code == 2554
	assert res.diagnostics[1].message.contains('1-3')
}

fn test_pr0_sem_rel_union_source_inference_preserves_union() {
	src := '
interface Box<A> { readonly val: A; }
declare function mapBox<A, B>(items: Box<A>[], fn: (a: A) => Box<B>): Box<B>;
declare function mkBool(): Box<boolean>;
declare function mkVoid(): Box<void>;
declare const xs: Box<string>[];
const out = mapBox(xs, (s) => (s.length > 0 ? mkBool() : mkVoid()));
const chk: Box<boolean | void> = out;
void chk;
'
	st := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .single_threaded, 1)
	assert st.diagnostics.len == 0, 'unexpected st diags: ${st.diagnostics}'

	ws := pr0_sem_rel_check(src, pr0_sem_rel_strict_opts(), .fast, 4)
	assert ws.diagnostics.len == 0, 'unexpected fast diags: ${ws.diagnostics}'
}
