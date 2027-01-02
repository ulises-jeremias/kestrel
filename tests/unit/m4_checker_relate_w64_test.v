module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w64_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int, jsx tsmod.JsxEmit) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		jsx:                   jsx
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

fn test_w64_has_tp_fast_gen_reuse_and_invalidation() {
	src := '
interface Box<A, B, C> {
	readonly a: A;
	readonly b: B;
	readonly c: C;
}
declare function mapBox1<A, B, C>(x: Box<A, B, C>, f: (v: A) => B): Box<A, B, C>;
declare function mapBox2<P, Q, R>(x: Box<P, Q, R>, f: (v: P) => R): Box<P, Q, R>;
declare function String(v: any): string;

declare const b1: Box<number, string, boolean>;
declare const b2: Box<string, number, boolean>;

export function run<Outer>(outerVal: Box<Outer, string, number>) {
	const r1 = mapBox1(b1, (n) => String(n));
	const r2 = mapBox1(b2, (s) => s.length);
	const r3 = mapBox2(outerVal, (o) => 42);
	const bad: Box<number, number, boolean> = r1;
	return { r1, r2, r3, bad };
}
'
	mut files := map[string]string{}
	files['has_tp.ts'] = src
	res_st := w64_check_files(files, .single_threaded, 1, .none_)
	res_fast := w64_check_files(files, .fast, 2, .none_)
	assert res_st.diagnostics.len == 1
	assert res_fast.diagnostics.len == 1
	assert res_fast.diagnostics[0].code == 2322
}

fn test_w64_large_union_literal_l1_cache_hit_and_miss() {
	src := '
type Tw =
	| "a01" | "a02" | "a03" | "a04" | "a05" | "a06" | "a07" | "a08"
	| "a09" | "a10" | "a11" | "a12" | "a13" | "a14" | "a15" | "a16"
	| "a17" | "a18" | "a19" | "a20";

declare function take(cls: Tw): void;
export function testCalls() {
	take("a01");
	take("a01");
	take("a20");
	take("a20");
	take("bad-1");
	take("bad-1");
}
'
	mut files := map[string]string{}
	files['tw1.ts'] = src
	files['tw2.ts'] = src.replace('testCalls', 'testCalls2')
	res_st := w64_check_files(files, .single_threaded, 1, .none_)
	res_fast := w64_check_files(files, .fast, 4, .none_)
	assert res_st.diagnostics.len == 4
	assert res_fast.diagnostics.len == 4
	for d in res_fast.diagnostics {
		assert d.code == 2345
	}
}

fn test_w64_jsx_generic_component_ptr_ctx_and_skipped_attrs() {
	src := '
declare namespace JSX {
	interface Element {}
}
interface SelectProps<T> {
	items: T[];
	renderLabel: (item: T) => string;
	onPick: (item: T) => void;
}
declare function Select<T>(props: SelectProps<T>): JSX.Element;

export const ok1 = (
	<Select
		items={[1, 2, 3]}
		renderLabel={(x) => x.toFixed(1)}
		onPick={(x) => { const n: number = x; return; }}
	/>
);

export const bad1 = (
	<Select
		items={["a", "b"]}
		renderLabel={(x) => x.toUpperCase()}
		onPick={(x) => { const n: number = x; return; }}
	/>
);
'
	mut files := map[string]string{}
	files['sel.tsx'] = src
	res_st := w64_check_files(files, .single_threaded, 1, .react)
	res_fast := w64_check_files(files, .fast, 2, .react)
	assert res_st.diagnostics.len == 1
	assert res_fast.diagnostics.len == 1
	assert res_fast.diagnostics[0].code == 2322
}
