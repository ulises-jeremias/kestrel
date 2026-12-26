module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W36TestFile {
	name string
	src  string
}

fn w36_perf_check_files(files []W36TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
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
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	unsafe {
		bfs.free()
		sfs.free()
	}
	atoms.free()
	return res
}

fn w36_perf_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w36_unboxed_lazy_methods_and_cached_sig_parity() {
	src := r'
interface FluentSchema<Out, In> {
	readonly kind: "schema";
	parse(input: In): Out;
	optional(): FluentSchema<Out | undefined, In | undefined>;
	describe(msg: string): this;
	readonly helper?: () => Out;
}
declare const numSchema: FluentSchema<number, unknown>;
declare const anySchema: FluentSchema<number | string, unknown>;
const okSchema: FluentSchema<number | string, unknown> = numSchema;
const parsed: number = numSchema.parse("123");
const parsedOk: number | string = okSchema.parse("123");
const badParsed: boolean = numSchema.parse("123");
const badSchema: FluentSchema<string, unknown> = numSchema;
'
	for mode in [checker.CheckExecutionMode.parallel, checker.CheckExecutionMode.fast] {
		res := w36_perf_check_files([
			W36TestFile{
				name: 'lazy_sigs.ts'
				src:  src
			},
		], w36_perf_strict_opts(), mode, 2)
		assert res.diagnostics.len == 2
		assert res.diagnostics.any(it.code == 2322)
	}
}

fn test_w36_unmaterialized_callable_ctor_index_keyof_checks() {
	src := r'
interface RichObject<T, U> {
	value: T;
	other: U;
	map(fn: (x: T) => U): U;
}
type RichKeys = keyof RichObject<number, string>;
const k1: RichKeys = "value";
const k2: RichKeys = "map";
const kBad: RichKeys = "missing";

declare function acceptCb<T>(x: RichObject<T, string> | ((a: T) => string)): T;
declare const ro: RichObject<number, string>;
const r1: number = acceptCb(ro);
'
	for mode in [checker.CheckExecutionMode.parallel, checker.CheckExecutionMode.fast] {
		res := w36_perf_check_files([
			W36TestFile{
				name: 'unmat_checks.ts'
				src:  src
			},
		], w36_perf_strict_opts(), mode, 2)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2322
	}
}

fn test_w36_identifier_cache_and_shorthand_property_scope() {
	src := r'
interface IArguments {
	readonly length: number;
}
function compute(base: number): number {
	const item = base + 1;
	const a = item + item;
	const b = item + a;
	const obj = { item, a, b };
	const undef = undefined;
	const argLen: number = arguments.length;
	return obj.item + obj.a + obj.b + (undef === undefined ? argLen : 0);
}
function badLookup(): number {
	const item = 1;
	const obj = { item };
	return obj.item + missingName;
}
'
	for mode in [checker.CheckExecutionMode.parallel, checker.CheckExecutionMode.fast] {
		res := w36_perf_check_files([
			W36TestFile{
				name: 'id_cache.ts'
				src:  src
			},
		], w36_perf_strict_opts(), mode, 2)
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2304
	}
}

fn test_w36_variance_probe_mapped_and_indexed_access_precision() {
	src := r'
interface ConfigShape {
	id: string;
}
type MetaMap = Record<string, number>;
interface CovariantBox<T> {
	readonly value: T;
	readonly meta: MetaMap;
	readonly cfgId: ConfigShape["id"];
}
declare const strBox: CovariantBox<"hello">;
const okBox: CovariantBox<string> = strBox;
const badBox: CovariantBox<number> = strBox;

interface IndexedBox<T extends { id: unknown }> {
	readonly idVal: T["id"];
}
declare const subIdx: IndexedBox<{ id: "a" }>;
const okIdx: IndexedBox<{ id: string }> = subIdx;
const badIdx: IndexedBox<{ id: number }> = subIdx;
'
	for mode in [checker.CheckExecutionMode.parallel, checker.CheckExecutionMode.fast] {
		res := w36_perf_check_files([
			W36TestFile{
				name: 'variance_probe.ts'
				src:  src
			},
		], w36_perf_strict_opts(), mode, 2)
		assert res.diagnostics.len == 2
		assert res.diagnostics.all(it.code == 2322)
	}
}
