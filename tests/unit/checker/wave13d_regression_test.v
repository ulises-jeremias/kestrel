module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W13dFileSpec {
	name string
	text string
}

fn w13d_check_files(specs []W13dFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn w13d_check(text string) checker.CheckResult {
	return w13d_check_files([
		W13dFileSpec{
			name: 'w13d.ts'
			text: text
		},
	], tsmod.CompilerOptions{
		strict:                        .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}, .single_threaded, 1)
}

fn test_wave13d_construct_signature_s3_materialize() {
	res := w13d_check('
interface BoxCtor<T> {
	new (val: T): { value: T };
}
interface BoxCtor<T> {
	create?(val: T): { value: T };
}
type StringBox = BoxCtor<string>;
declare const Ctor: StringBox;
const b = new Ctor("hello");
const s: string = b.value;
const bad: number = b.value;
')
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2322
}

fn test_wave13d_lazy_shell_ctx_has_tp_generic_inference() {
	res := w13d_check('
interface Mapper<T> {
	run<U>(fn: (x: T) => U): U;
}
declare function makeMapper<T>(val: T, mapper: Mapper<T>): T;
declare const m: Mapper<number>;
const res = m.run((x) => x + 1);
const check: number = res;
const err: string = res;
')
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2322
}

fn test_wave13d_computed_property_contextual_typing() {
	res := w13d_check('
const METHODS = {
	alpha: "rpc.alpha",
	beta: "rpc.beta",
} as const;
interface Handlers {
	"rpc.alpha": (input: { count: number }) => number;
	"rpc.beta"?: (input: { label: string }) => string;
}
declare function register(h: Handlers): void;
register({
	[METHODS.alpha]: (input) => input.count + 1,
	[METHODS.beta](input) {
		return input.label.toUpperCase();
	},
});
')
	assert res.diagnostics.len == 0
}

fn test_wave13d_yieldable_error_intersection_this_substitution() {
	res := w13d_check('
interface MyIter<T> {
	next(): T;
}
declare class YieldableBase {
	[Symbol.iterator](): MyIter<this>;
}
type TaggedConstructor<Self, Tag extends string> = {
	new (msg: string): YieldableBase & { readonly _tag: Tag } & Self;
};
declare function makeTagged<Self>(tag: string): TaggedConstructor<Self, "MyErr">;
class MyErr extends makeTagged<{ readonly code: number }>("MyErr") {}
function run(e: MyErr): MyIter<MyErr> {
	return e[Symbol.iterator]();
}
function runDirect(e: YieldableBase & { readonly _tag: "Direct" }): MyIter<YieldableBase & { readonly _tag: "Direct" }> {
	return e[Symbol.iterator]();
}
')
	assert res.diagnostics.len == 0
}

fn test_wave13d_interface_extends_generic_with_defaults_and_this() {
	res := w13d_check('
interface BaseEmitter<T = { kind: "default" }> {
	clone?: this;
	payload?: T;
	tag: number;
}
interface SubStream extends BaseEmitter {
	read(): string;
}
declare const sub: SubStream;
const p: { kind: "default" } | undefined = sub.payload;
const c: SubStream | undefined = sub.clone;
const s: string = sub.read();
')
	assert res.diagnostics.map('${it.code}: ${it.message}') == []
}

fn test_wave13d_rest_tuple_materialization_and_pass2_constraint_ctx() {
	res := w13d_check('
type MockTuple<T extends any[]> = {
	new (...args: T): void;
	(...args: T): number;
};
declare const fn1: MockTuple<[a: string[], b?: { ok: boolean }]>;
declare function accept(cb: (a: string[], b?: { ok: boolean }) => number): void;
accept(fn1);

interface HandlerSpec<C> {
	(flags: C): string;
}
declare function withHandler<C, H extends HandlerSpec<C>>(cfg: C, h: H): H;
const h = withHandler({ verbose: true }, (flags) => (flags.verbose ? "yes" : "no"));
')
	assert res.diagnostics.len == 0
}
