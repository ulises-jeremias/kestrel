module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W18FileSpec {
	name string
	text string
}

fn w18_check_files(specs []W18FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w18_strict_opts() tsmod.CompilerOptions {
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

fn w18_check(text string) checker.CheckResult {
	return w18_check_files([
		W18FileSpec{
			name: 'w18.ts'
			text: text
		},
	], w18_strict_opts(), .single_threaded, 1)
}

fn test_wave18_contextual_rest_param_preserves_array_type() {
	res := w18_check("
interface Array<T> {
	readonly length: number;
	[n: number]: T;
	join(sep?: string): string;
}
interface Opts {
	joinPath: (...segments: string[]) => string;
}
declare function run(opts: Opts): string;
const out = run({
	joinPath: (...segments) => segments.join('/'),
});
const checkOut: string = out;

declare function takeTwo(fn: (a: number, b: string) => number): number;
const out2 = takeTwo((...args) => args[0] + args[1].length);
const checkOut2: number = out2;
")
	assert res.diagnostics.len == 0
}

fn test_wave18_union_of_tuples_rest_param_contextual_typing() {
	res := w18_check("
type CaseA = readonly ['ok', number];
type CaseB = readonly ['err', boolean];
declare function runCases(fn: (...args: CaseA | CaseB) => void): void;
runCases((tag, val) => {
	const t: 'ok' | 'err' = tag;
	const v: number | boolean = val;
	void t;
	void v;
});
")
	assert res.diagnostics.len == 0
}

fn test_wave18_in_operator_known_property_filters_union() {
	res := w18_check("
interface Thenable<T> {
	then<R>(onfulfilled?: (value: T) => R): Thenable<R>;
}
type UnwrapThenable<T> = T extends Thenable<infer U> ? U : T;
declare function wrapThenable<T>(p: Thenable<T>): Thenable<T>;
declare function makeFallback<T>(v: T): Thenable<UnwrapThenable<T>>;

function toThenable<T>(value: T | Thenable<T>): Thenable<T> {
	if (typeof value === 'object' && value !== null && 'then' in value && typeof value.then === 'function') {
		const p: Thenable<T> = value;
		return wrapThenable(p);
	}
	return makeFallback(value) as unknown as Thenable<T>;
}
")
	assert res.diagnostics.len == 0
}

fn test_wave18_spread_big_object_and_class_in_progress_props() {
	res := w18_check('
interface BigObj {
	a: number; b: number; c: number; d: number; e: number;
	f: number; g: number; h: number; i: number; j: number;
	k: number; l: number; m: number; n: number; o: number;
	p: number; q: number; r: number; readonly s: string;
}
declare const base: BigObj;
const updated: { s: number; a: number; r: number } = {
	...base,
	s: 42,
};

class Service {
	private count = 1;
	inc(): number {
		return this.count + this.helper();
	}
	helper(): number {
		return 2;
	}
}
const sv: number = new Service().inc();
void updated;
void sv;
')
	assert res.diagnostics.len == 0
}
