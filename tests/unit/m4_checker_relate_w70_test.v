module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w70_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut src_files := []&ast.SourceFileData{}
	mut bound_files := []&binder.BoundFile{}
	mut fid := u32(1)
	for path, content in files {
		sk := if path.ends_with('.tsx') {
			ast.ScriptKind.tsx
		} else {
			ast.ScriptKind.ts
		}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: path
			path:      path
		}, content, sk, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid)
		fid++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		src_files << sf_ptr
		bound_files << bf_ptr
	}
	mut env := checker.build_program_env(src_files, bound_files, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bound_files {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in src_files {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w70_infer_from_base_types_heritage_cache() {
	mut files := map[string]string{}
	files['base_infer.ts'] = '
		interface Base<A> { readonly a: A; }
		interface Mid<B> extends Base<B[]> { readonly b: B; }
		interface Sub<C> extends Mid<C> { readonly c: number; }
		interface Unrelated<X> { readonly x: X; }

		declare function fromBase<T>(x: Base<T>): T;
		declare function fromMid<T>(x: Mid<T>): T;
		declare function fromUnrel<T>(x: Unrelated<T>): T;

		declare const s1: Sub<string>;
		declare const s2: Sub<number>;
		export const ok1: string[] = fromBase(s1);
		export const ok2: number[] = fromBase(s2);
		export const ok3: string = fromMid(s1);
		export const bad1: number[] = fromBase(s1);
		export const bad2: string = fromUnrel(s1);
	'
	for mode in [checker.CheckExecutionMode.single_threaded, checker.CheckExecutionMode.fast] {
		workers := if mode == .fast { 2 } else { 1 }
		res := w70_check_files(files, mode, workers)
		assert res.diagnostics.len == 2
	}
}

fn test_w70_infer_from_signature_tp_slots_and_rest_scratch() {
	mut files := map[string]string{}
	files['sig_slots.ts'] = '
		interface OuterBox<U> {
			apply<A, B>(
				cb: (a: A, foreign: U, mono: boolean) => B,
				seed: A
			): B;
			applyRest<T>(
				cb: (prefix: number, ...rest: T[]) => void,
				sample: T
			): T;
		}
		declare const box: OuterBox<string>;
		export const okVal: number = box.apply((n: number, f: string, m: boolean) => n + (m ? 1 : 0), 5);
		const badVal = box.apply((n: number, f: string, m: boolean) => n, 5);
		export const badAssign: boolean = badVal;

		export const okRest: string = box.applyRest((p: number, ...args: string[]) => {}, "a");
		export const badRest: number = box.applyRest((p: number, a: string, b: string) => {}, "a");
	'
	res := w70_check_files(files, .fast, 2)
	// badAssign (number -> boolean) and badRest (string -> number + strictFunctionTypes mismatch)
	assert res.diagnostics.len >= 2
	for d in res.diagnostics {
		assert d.code in [2322, 2345]
	}
}

fn test_w70_ctx_has_tp_1step_chain_memo_and_union_16_hash() {
	mut lits18 := []string{}
	for i in 0 .. 18 {
		lits18 << "'k_${i}'"
	}
	u18 := lits18.join(' | ')
	mut files := map[string]string{}
	files['chain_u18.ts'] = '
		type Wrap<T> = { value: T };
		type Pair<A, B> = { first: A; second: B };
		interface Scope<Foreign> {
			pick<Target>(
				a: Wrap<Pair<Foreign, number>>,
				b: Wrap<Pair<Target, string>>
			): Target;
		}
		declare const scope: Scope<boolean>;
		export const pOk: number = scope.pick(
			{ value: { first: true, second: 1 } },
			{ value: { first: 42, second: "s" } }
		);
		const pErr = scope.pick(
			{ value: { first: true, second: 1 } },
			{ value: { first: 42, second: "s" } }
		);
		export const pBad: string = pErr;

		type K18 = ${u18};
		type K18Flex = ${u18} | (string & {});
		export const kOk1: K18 = "k_0";
		export const kOk2: K18 = "k_17";
		export const kBad: K18 = "k_nope";
		export const kfOk: K18Flex = "any_custom_string";
	'
	for mode in [checker.CheckExecutionMode.single_threaded, checker.CheckExecutionMode.fast] {
		workers := if mode == .fast { 2 } else { 1 }
		res := w70_check_files(files, mode, workers)
		assert res.diagnostics.len == 2
		for d in res.diagnostics {
			assert d.code == 2322
		}
	}
}
