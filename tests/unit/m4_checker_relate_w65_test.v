module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w65_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int, jsx_mode tsmod.JsxEmit) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		jsx:                   jsx_mode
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

fn test_w65_effective_fast_cpus_smt_cap_and_explicit_override() {
	cpus := checker.effective_fast_cpus()
	assert cpus >= 1 && cpus <= 16

	fast_opts := tsmod.CompilerOptions{
		fast: .ts_true
	}
	resolved := checker.resolve_pool_options(fast_opts, unsafe { nil })
	assert resolved.mode == .fast
	assert !resolved.has_explicit_checkers
	assert resolved.checker_count == cpus

	override_opts := tsmod.CompilerOptions{
		fast:     .ts_true
		checkers: 16
	}
	overridden := checker.resolve_pool_options(override_opts, unsafe { nil })
	assert overridden.has_explicit_checkers
	assert overridden.checker_count == 16
}

fn test_w65_relation_cache_sizing_and_variances_in_work_coord() {
	mut rc_big := checker.new_relation_cache_sized(true, 262144)
	assert rc_big.shared_map.alloc_bytes() == u64(524288) * 16
	rc_big.free()

	mut rc_sub := checker.new_relation_cache_sized(true, 512)
	assert isnil(rc_sub.shared_map)
	assert rc_sub.overflow_map.alloc_bytes() == u64(65536) * 16
	rc_sub.init_l1(512)
	rc_sub.set(mem.TypeId(101), mem.TypeId(202), .true_)
	assert rc_sub.get(mem.TypeId(101), mem.TypeId(202)) == .true_
	rc_sub.free_l1()
	rc_sub.free()

	shared_defs := '
		interface NodeA<T> { value: T; b?: NodeB<T>; }
		interface NodeB<T> { a?: NodeA<T>; items: ReadonlyArray<T>; }
		interface Sink<T> { put: (x: T) => void; }
		interface CovariantBox<T> { get: () => T; next?: CovariantBox<T>; }
	'
	mut files := map[string]string{}
	files['defs.d.ts'] = shared_defs
	for i in 0 .. 4 {
		files['use_${i}.ts'] = '
			declare const ca_${i}: CovariantBox<string>;
			export const ok_${i}: CovariantBox<string | number> = ca_${i};
			declare const na_${i}: NodeA<"x">;
			export const ok_na_${i}: NodeA<string> = na_${i};
			declare const sn_${i}: Sink<string>;
			export const bad_sink_${i}: Sink<string | number> = sn_${i};
		'
	}
	res_st := w65_check_files(files, .single_threaded, 1, .none_)
	res_fast := w65_check_files(files, .fast, 4, .none_)
	assert res_st.diagnostics.len == 4
	assert res_fast.diagnostics.len == 4
	for d in res_fast.diagnostics {
		assert d.code == 2322
	}
}

fn test_w65_order_test_required_prop_fast_reject_and_jsx_managed_memo() {
	src_obj := '
		interface TargetBig {
			opt1?: string;
			opt2?: number;
			opt3?: boolean;
			opt4?: { nested: string };
			requiredId: string;
		}
		declare const srcMissing: { opt1: string; opt2: number; opt3: boolean };
		export const badObj: TargetBig = srcMissing;
		declare const srcOk: { opt1: string; requiredId: string };
		export const goodObj: TargetBig = srcOk;
	'
	mut obj_files := map[string]string{}
	obj_files['obj.ts'] = src_obj
	obj_st := w65_check_files(obj_files, .single_threaded, 1, .none_)
	obj_fast := w65_check_files(obj_files, .fast, 2, .none_)
	assert obj_st.diagnostics.len == 1
	assert obj_fast.diagnostics.len == 1
	assert obj_st.diagnostics[0].code == 2741
	assert obj_fast.diagnostics[0].code == 2741

	jsx_defs := '
		declare namespace JSX {
			type Element = { tag: string };
			interface IntrinsicElements {
				div: {
					id?: string;
					title?: string;
					role?: string;
					tabIndex?: number;
					hidden?: boolean;
					className?: string;
					style?: string;
					dir?: string;
					lang?: string;
					children?: string | number | Element | Array<string | number | Element>;
				};
				br: { id?: string; className?: string };
			}
			interface IntrinsicAttributes { key?: string | number; }
		}
	'
	mut jsx_files := map[string]string{}
	jsx_files['jsx.d.ts'] = jsx_defs
	jsx_files['comp.tsx'] = '
		export const a = <br />;
		export const b = <br />;
		export const c = <div id="1"><span>{1}</span></div>;
		export const d = <div id="2" title="t" role="main" tabIndex={0} hidden={false} className="c" style="s" dir="ltr" lang="en">{"hi"}</div>;
		export const e = <div id="3">{"a"}{"b"}</div>;
		export const bad = <div id={123} />;
	'
	jsx_st := w65_check_files(jsx_files, .single_threaded, 1, .react)
	jsx_fast := w65_check_files(jsx_files, .fast, 2, .react)
	assert jsx_st.diagnostics.len == jsx_fast.diagnostics.len
	assert jsx_fast.diagnostics.any(it.code == 2322)
}

fn test_w65_inference_ctx_inferences_hi_shrink_regrow_and_free() {
	src := '
		function f5<A, B, C, D, E>(a: A, b: B, c: C, d: D, e: E): [A, B, C, D, E] {
			return [a, b, c, d, e];
		}
		function f1<T>(x: T): T { return x; }
		export const r1 = f5(1, "a", true, 2, "b");
		export const r2 = f1("only");
		export const r3 = f5("x", 10, false, "y", 20);
		export const r4 = f1(42);
	'
	mut files := map[string]string{}
	files['inf.ts'] = src
	res_st := w65_check_files(files, .single_threaded, 1, .none_)
	res_fast := w65_check_files(files, .fast, 2, .none_)
	assert res_st.diagnostics.len == 0
	assert res_fast.diagnostics.len == 0
}
