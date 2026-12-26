module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w45_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w45_lazy_target_and_source_debloated_relations() {
	src := '
interface BoxedPair<A, B> {
	first: A;
	second: B;
	label: string;
	mapFirst<R>(fn: (a: A) => R): BoxedPair<R, B>;
}
interface SubBox<A, B> {
	first: A;
	second: B;
	label: string;
	extra: number;
	mapFirst<R>(fn: (a: A) => R): BoxedPair<R, B>;
}
function takePair(p: BoxedPair<string, number>): number {
	return p.second + p.label.length;
}
declare const okSub: SubBox<string, number>;
declare const badSub: SubBox<number, number>;
const v1: number = takePair(okSub);
const v2: number = takePair(badSub);
'
	res := w45_check_files({
		'lazy_debloat.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len == 1, 'expected 1 error, got ${res.diagnostics.map(it.message)}'
	assert res.diagnostics[0].code == 2345
}

fn test_w45_relate_worker_intersections_boxed_and_infer_obj() {
	src := '
interface BranchA { kind: "a"; payload: number; }
interface BranchB<T> { kind: "b"; payload: T; }
function extractB<T>(x: BranchB<T>): T { return x.payload; }
declare const bStr: BranchB<string>;
const gotStr: string = extractB(bStr);

declare const primStr: string;
const objVal: object = { a: 1 };
const boxedOk: String = primStr;
const interTarget: { a: number } & { b: string } = { a: 1, b: "ok" };
const interBad: { a: number } & { b: string } = { a: 1, b: 2 };
const compOk: boolean = (primStr as string | number) === "hi";
const badExtract: number = extractB(bStr);
'
	res := w45_check_files({
		'rel_inf_debloat.ts': src
	}, .single_threaded, 1)
	assert res.diagnostics.len == 2, 'expected 2 errors, got ${res.diagnostics.map(it.message)}'
}

fn test_w45_check_expression_worker_outlined_paths() {
	src := '
let counter = 1;
const inc = counter++;
const tpl = `count=\${counter}`;
const arr = [1, 2, 3];
const obj = { x: inc, y: tpl, z: arr };
const cond = counter > 0 ? obj.x : 0;
const sat = ({ a: 1 } satisfies { a: number });
const badPost = tpl++;
'
	res_s := w45_check_files({
		'expr_debloat.ts': src
	}, .single_threaded, 1)
	res_f := w45_check_files({
		'expr_debloat.ts': src
	}, .fast, 2)
	assert res_s.diagnostics.len == 1, 'expected 1 error, got ${res_s.diagnostics.map(it.message)}'
	assert res_s.diagnostics[0].code == 2356
	assert res_f.diagnostics.len == 1
}
