module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w69_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w69_infer_from_signature_mono_and_rest_slots() {
	mut files := map[string]string{}
	files['sig_infer.ts'] = '
		type LazyBox<T> = { v: T };
		declare function mapLazy<A, B>(
			src: LazyBox<A>,
			fn: (a: A, idx: number, meta: LazyBox<string>) => B
		): B;
		declare function withRest<T>(
			cb: (a: number, b: string, ...rest: T[]) => void,
			out: T
		): T;
		interface Tag { readonly kind: "ok"; }
		declare const tagVal: Tag;

		const b: LazyBox<number> = { v: 1 };
		export const rOk: boolean = mapLazy(b, (x, i, m) => x > i && m.v !== "");
		const rInferred = mapLazy(b, (x) => x > 0);
		export const rBad: string = rInferred;

		export const tOk: Tag = withRest((a: number, b: string, c: Tag, d: Tag) => {}, tagVal);
		export const tBad: number = withRest((a: number, b: string, c: Tag) => {}, tagVal);

		function acceptVoid(fn: () => void) {}
		acceptVoid(() => 123);
	'
	res := w69_check_files(files, .fast, 2)
	assert res.diagnostics.len == 2
	for d in res.diagnostics {
		assert d.code == 2322
	}
}

fn test_w69_infer_object_64_prop_mask_and_empty_source() {
	mut props := ''
	mut vals := ''
	for i in 0 .. 44 {
		props += 'p${i}: number;\n'
		vals += 'p${i}: ${i},\n'
	}
	mut files := map[string]string{}
	files['obj64.ts'] = '
		interface BigTarget<T> {
			${props}
			payload: T;
		}
		declare function takeBig<T>(x: BigTarget<T>): T;
		export const ok: string = takeBig({
			${vals}
			payload: "hello"
		});
		export const bad: BigTarget<number> = {};
	'
	res := w69_check_files(files, .single_threaded, 1)
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code in [2322, 2739, 2740, 2741]
}

fn test_w69_large_union_literal_index_and_complex_member() {
	mut lits := []string{}
	for i in 0 .. 40 {
		lits << "'icon_${i}'"
	}
	pure_union := lits.join(' | ')
	hybrid_union := pure_union + ' | (string & {})'
	mut files := map[string]string{}
	files['large_union.ts'] = '
		type PureIcon = ${pure_union};
		type FlexIcon = ${hybrid_union};
		type TagNum = ${pure_union} | 100 | 200 | number;

		export const p1: PureIcon = "icon_0";
		export const p2: PureIcon = "icon_39";
		export const pBad: PureIcon = "icon_missing";

		export const f1: FlexIcon = "icon_12";
		export const f2: FlexIcon = "custom_icon_name";

		export const n1: TagNum = "icon_5";
		export const n2: TagNum = 999;

		function takePure(x: PureIcon) {}
		takePure("icon_17");
	'
	for mode in [checker.CheckExecutionMode.single_threaded, checker.CheckExecutionMode.fast] {
		workers := if mode == .fast { 2 } else { 1 }
		res := w69_check_files(files, mode, workers)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2322
	}
}

fn test_w69_cyclic_relation_maybe_bloom() {
	mut files := map[string]string{}
	files['cycle_rel.ts'] = '
		interface NodeA<T> {
			val: T;
			next: NodeB<T> | null;
		}
		interface NodeB<T> {
			val: T;
			next: NodeA<T> | null;
		}
		interface NodeC<T> {
			val: T;
			next: NodeC<T> | null;
		}
		const a: NodeA<string> = { val: "x", next: null };
		export const cOk: NodeC<string> = a;
		export const cBad: NodeC<string> = { val: 1, next: null };
	'
	res := w69_check_files(files, .fast, 2)
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2322
}
