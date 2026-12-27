module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w61_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w61_deep_nested_unpooled_ctx_and_ret_ctx_early_release() {
	src := '
interface Box<A, B> {
	readonly first: A;
	readonly second: B;
}

declare function wrap<A, B>(a: A, fn: (x: A) => B): Box<A, B>;
declare function combine<X, Y>(x: X, y: Y): [X, Y];
declare function pair<T>(x: T): { readonly item: T };

export function runDeepNested(): void {
	const deep: Box<number, Box<number, Box<number, Box<number, Box<number, Box<number, Box<number, string>>>>>>> =
		wrap(1, (a1) =>
			wrap(a1, (a2) =>
				wrap(a2, (a3) =>
					wrap(a3, (a4) =>
						wrap(a4, (a5) =>
							wrap(a5, (a6) =>
								wrap(a6, (_a7) => "done")
							)
						)
					)
				)
			)
		);
	const emptyRetCtx: unknown = pair(combine(10, "hi"));
	const badDeep: Box<number, string> = wrap(1, (_x) => 42);
	void [deep, emptyRetCtx, badDeep];
}
'
	r_st := w61_check_files({
		'w61_deep.ts': src
	}, .single_threaded, 1)
	assert r_st.diagnostics.len == 2, 'expected 2 errors (badDeep + 42->string), got ${r_st.diagnostics.len}: ${r_st.diagnostics}'
	r_fast := w61_check_files({
		'w61_deep.ts': src
	}, .fast, 4)
	assert r_fast.diagnostics.len == 2, 'expected 2 errors in fast mode, got ${r_fast.diagnostics.len}: ${r_fast.diagnostics}'
}

fn test_w61_reset_for_call_unpooled_and_deep_recursion() {
	src := '
interface RecNode<T> {
	readonly value: T;
	readonly child?: RecNode<RecNode<T>>;
}

interface FnWrap<T> {
	readonly apply: (cb: (val: RecNode<T>) => void) => RecNode<T>;
}

export function testRel(
	a: RecNode<number>,
	b: RecNode<string>,
	w1: FnWrap<number>,
	w2: FnWrap<string>
) {
	const ok1: RecNode<number | string> = a;
	const ok2: FnWrap<number | string> = w1;
	const bad1: RecNode<number> = b;
	const bad2: FnWrap<number> = w2;
	void [ok1, ok2, bad1, bad2];
}
'
	r_st := w61_check_files({
		'w61_rec.ts': src
	}, .single_threaded, 1)
	assert r_st.diagnostics.len == 2, 'expected 2 errors (bad1, bad2), got ${r_st.diagnostics.len}: ${r_st.diagnostics}'
	r_fast := w61_check_files({
		'w61_rec.ts': src
	}, .fast, 4)
	assert r_fast.diagnostics.len == 2, 'expected 2 errors in fast mode, got ${r_fast.diagnostics.len}: ${r_fast.diagnostics}'
}
