module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W35TestFile {
	name string
	src  string
}

fn w35_perf_check_files(files []W35TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w35_perf_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w35_template_literal_and_literal_pref_stack_buffers() {
	src := r'
type RoutePath = `/api/${string}/v${number}`;
const goodRoute: RoutePath = "/api/users/v2";
const badRoute: RoutePath = "/v2/users";

type Branded<B extends string> = { __brand: B };
declare function makeBranded<B extends string>(cfg: { tag: B & string }): Branded<B>;
const b1 = makeBranded({ tag: "UserId" });
const checkBrand: Branded<"UserId"> = b1;
'
	res := w35_perf_check_files([
		W35TestFile{
			name: 'tmpl_and_lit.ts'
			src:  src
		},
	], w35_perf_strict_opts(), .fast, 2)
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2322
}

fn test_w35_chained_generic_builder_and_top_level_alias_pruning() {
	src := '
type UnsetMarker = { readonly __unset: unique symbol };
type DefaultValue<T, F> = T extends UnsetMarker ? F : T;
type Overwrite<A, B> = { [K in Exclude<keyof A, keyof B>]: A[K] } & B;
type Exclude<T, U> = T extends U ? never : T;

interface Builder<TContext, TInput, TOutput, TCaller extends boolean> {
	input<U extends { id: string }>(schema: U): Builder<TContext, U, TOutput, TCaller>;
	use<O>(fn: (ctx: TContext) => O): Builder<Overwrite<TContext, O>, TInput, TOutput, TCaller>;
	query<R>(resolver: (opts: { ctx: TContext; input: DefaultValue<TInput, undefined> }) => R): TCaller extends true
		? (arg: DefaultValue<TInput, void>) => R
		: { input: DefaultValue<TInput, undefined>; output: DefaultValue<TOutput, R> };
}

declare const base: Builder<{ userId: string }, UnsetMarker, UnsetMarker, false>;

export const proc = base
	.use((ctx) => ({ role: ctx.userId }))
	.input({ id: "abc" } as const)
	.query(({ ctx, input }) => ({ id: input.id, role: ctx.role }));

const okId: "abc" = proc.output.id;
const okRole: string = proc.output.role;
const badRole: number = proc.output.role;
'
	res := w35_perf_check_files([
		W35TestFile{
			name: 'builder_chain.ts'
			src:  src
		},
	], w35_perf_strict_opts(), .fast, 2)
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2322
}

fn test_w35_lazy_infer_this_type_no_recursion_blowup() {
	src := '
interface Chainable<T> {
	readonly value: T;
	clone(): this;
}
declare function inspectChain<T>(target: { readonly value: T; clone(): unknown }): T;
declare const item: Chainable<number>;
export const val = inspectChain(item);
const okNum: number = val;
const badStr: string = val;
'
	res_st := w35_perf_check_files([
		W35TestFile{
			name: 'chain_this.ts'
			src:  src
		},
	], w35_perf_strict_opts(), .single_threaded, 1)
	res_fast := w35_perf_check_files([
		W35TestFile{
			name: 'chain_this.ts'
			src:  src
		},
	], w35_perf_strict_opts(), .fast, 4)
	assert res_st.diagnostics.len == 1
	assert res_st.diagnostics[0].code == 2322
	assert res_fast.diagnostics.len == 1
	assert res_fast.diagnostics[0].code == 2322
}

fn test_w35_resolved_members_raw_props_calls_ctors_indices() {
	src := '
interface Box<T> {
	value: T;
	(x: T): T;
	new (x: T): Box<T>;
	[k: string]: unknown;
}
declare const b: Box<string>;
const v: string = b.value;
const r: string = b("hi");
const n: Box<string> = new b("ok");
const bad: number = b.value;
'
	res := w35_perf_check_files([
		W35TestFile{
			name: 'box_members.ts'
			src:  src
		},
	], w35_perf_strict_opts(), .fast, 2)
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2322
}
