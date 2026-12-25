module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W19FileSpec {
	name string
	text string
}

fn w19_check_files(specs []W19FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path:      sp.name
		}, sp.text, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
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
		mode:          mode
		checker_count: workers
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
	}
	for i in 0 .. sfs.len {
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res
}

fn w19_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		strict_null_checks:            .ts_true
		no_implicit_any:               .ts_true
		strict_function_types:         .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}
}

fn w19_check(text string) checker.CheckResult {
	return w19_check_files([
		W19FileSpec{
			name: 'w19.ts'
			text: text
		},
	], w19_strict_opts(), .single_threaded, 1)
}

fn test_wave19_generic_sig_min_arg_count_void_alias_param() {
	res := w19_check("
type ResponseMode = 'decoded-only' | 'decoded-and-response' | 'response-only';
type Simplify<T> = { [K in keyof T]: T[K] } extends infer B ? B : never;
type Resp<Success, Mode extends ResponseMode> =
	[Mode] extends ['decoded-and-response'] ? [Success, { status: number }]
	: [Mode] extends ['response-only'] ? { status: number }
	: Success;
interface Effect<A> { readonly _A: A; }
type ClientReq<Params, Mode extends ResponseMode> = [Params] extends [never]
	? (void | { readonly responseMode?: Mode })
	: { readonly params: Params; readonly responseMode?: Mode };
type Method<S, Params> = <Mode extends ResponseMode = ResponseMode>(
	request: Simplify<ClientReq<Params, Mode>>
) => Effect<Resp<S, Mode>>;

declare const api: {
	readonly descriptor: Method<{ readonly environmentId: string }, never>;
	readonly getUser: Method<{ readonly name: string }, { readonly id: string }>;
};
declare function runEffect<A>(eff: Effect<A>): A;

const desc = runEffect(api.descriptor());
const envId: string = desc.environmentId;
const user = runEffect(api.getUser({ params: { id: 'u1' } }));
const uname: string = user.name;
void envId;
void uname;
")
	assert res.diagnostics.len == 0
}

fn test_wave19_stack_inferred_types_and_array_literals() {
	res := w19_check("
interface Array<T> {
	readonly length: number;
	[n: number]: T;
}
declare function pair<A, B>(a: A, b: B): [A, B];
const p = pair(1, 'ok');
const p0: number = p[0];
const p1: string = p[1];

declare function pickFirst<T>(x: T | undefined, fallback: T): T;
const f1: number = pickFirst(undefined, 42);
const f2: string = pickFirst('hi', 'lo');

const smallArr: (number | string)[] = [1, 'a', 2];
const bigArr: number[] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
const bigFn = (a: number, b: number, c: number, d: number, e: number, f: number, g: number, h: number, i: number, j: number): number =>
	a + b + c + d + e + f + g + h + i + j;
const sum: number = bigFn(1, 2, 3, 4, 5, 6, 7, 8, 9, 10);
void p0;
void p1;
void f1;
void f2;
void smallArr;
void bigArr;
void sum;
")
	assert res.diagnostics.len == 0
}
