module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w44_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w44_infer_memo_multi_arg_delta_replay() {
	src := '
interface DeepBox<T> {
	p1: { a: number; b: { c: string; d: { e: boolean; f: number } } };
	p2: { a: string; b: { c: number; d: { e: string; f: boolean } } };
	p3: { nested: { x: number; y: string; val: T } };
}
interface ConcreteA {
	p1: { a: number; b: { c: string; d: { e: boolean; f: number } } };
	p2: { a: string; b: { c: number; d: { e: string; f: boolean } } };
	p3: { nested: { x: number; y: string; val: "alpha" } };
}
interface ConcreteB {
	p1: { a: number; b: { c: string; d: { e: boolean; f: number } } };
	p2: { a: string; b: { c: number; d: { e: string; f: boolean } } };
	p3: { nested: { x: number; y: string; val: 99 } };
}
function combine<A, B, C>(first: A, x: DeepBox<B>, y: DeepBox<C>, z: DeepBox<B>): [A, B, C] {
	return [first, x.p3.nested.val, y.p3.nested.val];
}
declare const ca: ConcreteA;
declare const cb: ConcreteB;
const out1 = combine("init", ca, cb, ca);
const out2: [string, "alpha", 99] = out1;
const bad1: [string, "beta", 99] = out1;
'
	res := w44_check_files({
		'infer_multi.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len == 1, 'expected 1 error, got ${res.diagnostics.map(it.message)}'
	assert res.diagnostics[0].code == 2322
}

fn test_w44_lazy_structured_generic_source_and_target_relations() {
	src := '
interface LazyShape<K, V> {
	key: K;
	val: V;
	meta: { count: number; tag: string };
	render(input: K): V;
}
interface SubLazy<K, V> {
	key: K;
	val: V;
	meta: { count: number; tag: string };
	extra: boolean;
	render(input: K): V;
}
function acceptTarget(t: LazyShape<string, number>): number {
	return t.render(t.key) + t.meta.count;
}
declare const goodSub: SubLazy<string, number>;
declare const goodInst: LazyShape<string, number>;
declare const badInst: LazyShape<string, string>;
const n1: number = acceptTarget(goodSub);
const n2: number = acceptTarget(goodInst);
const n3: number = acceptTarget(badInst);
'
	res := w44_check_files({
		'lazy_rel.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2345
}

fn test_w44_relation_state_cacheable_fast_path_and_cycles() {
	src := '
interface NodeA {
	value: number;
	next?: NodeA;
}
interface NodeB {
	value: number;
	next?: NodeB;
}
interface NodeC {
	value: string;
	next?: NodeC;
}
declare const na: NodeA;
declare const nb: NodeB;
declare const nc: NodeC;
const ok1: NodeB = na;
const ok2: NodeA = nb;
const bad1: NodeA = nc;
'
	res_seq := w44_check_files({
		'rel_cyc.ts': src
	}, .single_threaded, 1)
	res_par := w44_check_files({
		'rel_cyc.ts': src
	}, .fast, 2)
	assert res_seq.diagnostics.len == 1
	assert res_seq.diagnostics[0].code == 2322
	assert res_par.diagnostics.len == 1
	assert res_par.diagnostics[0].code == 2322
}
