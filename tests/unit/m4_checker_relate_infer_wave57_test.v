module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w57_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w57_overflow_inference_contexts_and_primitive_alias_inference() {
	src := '
type MaybeBox<T> = T | undefined;
interface Wrapper<T> { readonly inner: T; }

declare function wrap<T>(x: MaybeBox<T>): Wrapper<T>;
declare function chain<A, B>(w: Wrapper<A>, fn: (a: A) => B): Wrapper<B>;

export function testNested() {
	const w1 = wrap("hello");
	const w2 = chain(chain(chain(chain(chain(chain(chain(w1, (a) => a.length), (b) => b + 1), (c) => c > 0), (d) => d ? 1 : 0), (e) => [e]), (f) => ({ item: f[0] })), (g) => g.item);
	const out: Wrapper<number> = w2;
	const noneCase: Wrapper<unknown> = wrap(undefined);
	void [out, noneCase];
}
'
	r1 := w57_check_files({
		'w57_overflow.ts': src
	}, .single_threaded, 1)
	assert r1.diagnostics.len == 0, 'expected 0 errors in single_threaded, got ${r1.diagnostics.len}: ${r1.diagnostics}'
	r2 := w57_check_files({
		'w57_overflow.ts': src
	}, .fast, 2)
	assert r2.diagnostics.len == 0, 'expected 0 errors in fast, got ${r2.diagnostics.len}: ${r2.diagnostics}'
}

fn test_w57_infer_from_base_types_multidepth_and_miss_cache() {
	src := '
interface GrandBase<T> {
	readonly value: T;
}
interface MidBase<A, B> extends GrandBase<A> {
	readonly extra: B;
}
class Leaf<X> implements MidBase<X, boolean> {
	readonly value: X;
	readonly extra: boolean = true;
	constructor(v: X) {
		this.value = v;
	}
}
class Unrelated {
	readonly tag = 1;
}

declare function extractGrand<T>(b: GrandBase<T>): T;
declare function extractDeep<T>(holder: { readonly box: GrandBase<T> }): T;

export function testHeritage() {
	const leaf = new Leaf("ok");
	const u = new Unrelated();
	const s1: string = extractGrand(leaf);
	const s2: string = extractDeep({ box: leaf });
	const bad1: number = extractGrand(u);
	const bad2: number = extractDeep({ box: u });
	void [s1, s2, bad1, bad2];
}
'
	res := w57_check_files({
		'w57_base.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len == 2, 'expected 2 errors (bad1 + bad2), got ${res.diagnostics.len}: ${res.diagnostics}'
}

fn test_w57_deep_recursion_identity_and_anonymous_relations() {
	src := '
interface NodeA<T> {
	val: T;
	next?: NodeB<NodeA<T>>;
}
interface NodeB<T> {
	item: T;
	prev?: NodeA<NodeB<T>>;
}

export function checkDeepAndAnon(
	a1: NodeA<{ readonly x: number; readonly y: string }>,
	a2: NodeA<{ readonly x: number }>
) {
	const ok1: NodeA<{ readonly x: number }> = a1;
	const ok2: { readonly a: { readonly b: number } } = { a: { b: 1, c: 2 } as { b: number; c: number } };
	const bad: NodeA<{ readonly x: number; readonly y: string }> = a2;
	void [ok1, ok2, bad];
}
'
	r_st := w57_check_files({
		'w57_deep.ts': src
	}, .single_threaded, 1)
	assert r_st.diagnostics.len == 1, 'expected 1 error in single_threaded, got ${r_st.diagnostics.len}: ${r_st.diagnostics}'
	r_fast := w57_check_files({
		'w57_deep.ts': src
	}, .fast, 2)
	assert r_fast.diagnostics.len == 1, 'expected 1 error in fast, got ${r_fast.diagnostics.len}: ${r_fast.diagnostics}'
}
