module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w58_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w58_visited_few_bloom_and_lazy_signature_inference() {
	src := '
interface RecNode<T> {
	readonly head: T;
	readonly tail?: RecNode<T>;
	readonly map: <U>(fn: (x: T) => U) => RecNode<U>;
}

declare function foldNode<T, R = number>(
	node: RecNode<T>,
	cb: (val: T, next?: RecNode<T>) => R
): { readonly out: R; readonly tag: T };

declare function checkPred<T>(
	fn: (x: unknown) => x is T,
	fallback: NoInfer<T>
): T;

export function testInference() {
	const root: RecNode<string> = {
		head: "a",
		map: <U>(fn: (x: string) => U): RecNode<U> => ({ head: fn("a"), map: undefined as any }),
	};
	const folded: { readonly out: boolean; readonly tag: string } = foldNode(root, (v, n) => {
		const lenOk: boolean = v.length > 0 && (n === undefined || n.head.length >= 0);
		return lenOk;
	});
	const guard = (x: unknown): x is number => typeof x === "number";
	const p: number = checkPred(guard, 42);
	const bad: string = checkPred(guard, 42);
	void [folded, p, bad];
}
'
	r1 := w58_check_files({
		'w58_inf.ts': src
	}, .single_threaded, 1)
	assert r1.diagnostics.len == 1, 'expected 1 error (bad), got ${r1.diagnostics.len}: ${r1.diagnostics}'
	r2 := w58_check_files({
		'w58_inf.ts': src
	}, .fast, 2)
	assert r2.diagnostics.len == 1, 'expected 1 error in fast mode, got ${r2.diagnostics.len}: ${r2.diagnostics}'
}

fn test_w58_deep_identities_growth_and_override_cache() {
	src := '
interface DeepBox<T> {
	val: T;
	child?: DeepBox<DeepBox<T>>;
}
interface MutualA<T> {
	a: T;
	b?: MutualB<MutualA<T>>;
}
interface MutualB<T> {
	b: T;
	a?: MutualA<MutualB<T>>;
}

export function testDeepAndMutual(
	d1: DeepBox<string>,
	d2: DeepBox<number>,
	m1: MutualA<string | number>,
	m2: MutualA<string>
) {
	const okD: DeepBox<string | number> = d1;
	const okM: MutualA<string | number> = m2;
	const badD: DeepBox<string> = d2;
	const badM: MutualA<string> = m1;
	void [okD, okM, badD, badM];
}
'
	r1 := w58_check_files({
		'w58_rel.ts': src
	}, .single_threaded, 1)
	assert r1.diagnostics.len == 2, 'expected 2 errors, got ${r1.diagnostics.len}: ${r1.diagnostics}'
	r2 := w58_check_files({
		'w58_rel.ts': src
	}, .fast, 2)
	assert r2.diagnostics.len == 2, 'expected 2 errors in fast mode, got ${r2.diagnostics.len}: ${r2.diagnostics}'
}
