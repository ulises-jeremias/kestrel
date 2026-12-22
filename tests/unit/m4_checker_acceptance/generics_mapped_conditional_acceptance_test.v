module m4_checker_acceptance

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct GenFileInput {
	name string
	text string
}

fn check_gen_files(inputs []GenFileInput, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: inputs.len}
	mut bfs := []&binder.BoundFile{cap: inputs.len}
	for i, inp in inputs {
		sk := ast.script_kind_from_file_name(inp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: inp.name
			path:      inp.name
		}, inp.text, sk, atoms, unsafe { nil })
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
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn gen_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
	}
}

fn test_two_pass_inference_noinfer_and_const_type_params() {
	res := check_gen_files([
		GenFileInput{
			name: 'inf.ts'
			text: '
// Two-pass inference: first pass infers T=number from items, second pass types callback param `n`
function mapList<T, U>(items: T[], fn: (item: T) => U): U[] {
	return [];
}
const mapped: number[] = mapList([1, 2, 3], n => n + 1);
const badMapped: string[] = mapList([1, 2, 3], n => n + 1);

// NoInfer<T>: initial value does NOT widen S
function createMachine<S extends string>(states: S[], initial: NoInfer<S>): S {
	return initial;
}
const okState = createMachine(["idle" as const, "loading" as const, "done" as const], "idle");
const badState = createMachine(["idle" as const, "loading" as const], "invalid");

// const type parameter preserves literal & readonly tuple types
function keepExact<const T>(val: T): T {
	return val;
}
const exactStr: "hello" = keepExact("hello");
const badExactStr: "world" = keepExact("hello");
const exactTuple: readonly [1, "a"] = keepExact([1, "a"]);
'
		},
	], gen_strict_opts())

	// badMapped (TS2322 contextual return + TS2322 var assign), badState (TS2345), badExactStr (TS2322)
	assert res.diagnostics.len == 4
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[1].code == 2322
	assert res.diagnostics[2].code == 2345
	assert res.diagnostics[3].code == 2322
}

fn test_overload_resolution_and_impl_compatibility() {
	res := check_gen_files([
		GenFileInput{
			name: 'overloads.ts'
			text: '
function format(v: number): string;
function format(v: boolean): number;
function format(v: number | boolean): string | number {
	return typeof v === "number" ? "num" : 1;
}

const s: string = format(10);
const n: number = format(true);
const badRet: boolean = format(10);
const noMatch = format("oops");

// Incompatible overload signature vs implementation -> TS2394
function broken(x: string): string;
function broken(x: number): number {
	return x;
}
'
		},
	], gen_strict_opts())

	mut codes := []u32{}
	for d in res.diagnostics {
		codes << d.code
	}
	assert 2322 in codes
	assert 2769 in codes || 2345 in codes
	assert 2394 in codes
}

fn test_distributive_conditional_infer_extends_and_mapped_types() {
	res := check_gen_files([
		GenFileInput{
			name: 'cond_mapped.ts'
			text: '
// Distributive conditional type
type Boxed<T> = T extends any ? { value: T } : never;
type BoxedSN = Boxed<string | number>;
const b1: BoxedSN = { value: "hi" };
const b2: BoxedSN = { value: 123 };
const bBad: BoxedSN = { value: true };

// Conditional with infer & infer extends
type UnwrapArray<T> = T extends Array<infer E> ? E : T;
const u1: UnwrapArray<string[]> = "ok";
const uBad: UnwrapArray<string[]> = 99;

type FirstString<T> = T extends [infer S extends string, ...any[]] ? S : never;
const fs1: FirstString<["alpha", 42]> = "alpha";
const fsBad: FirstString<[number, string]> = "nope";

// Homomorphic mapped type & `as` key remapping
interface User {
	id: number;
	name: string;
}
type ReadonlyOptionalUser = { readonly [K in keyof User]?: User[K] };
const rou: ReadonlyOptionalUser = { id: 1 };

type Getters<T> = {
	[K in keyof T as `get\${Capitalize<string & K>}`]: () => T[K];
};
declare const userGetters: Getters<User>;
const gotId: number = userGetters.getId();
const gotName: string = userGetters.getName();
const badGetter: boolean = userGetters.getName();
'
		},
	], gen_strict_opts())

	// bBad, uBad, fsBad, badGetter -> 4 TS2322 errors
	assert res.diagnostics.len == 4
	for d in res.diagnostics {
		assert d.code == 2322
	}
}

fn test_template_literal_string_mapping_keyof_and_indexed_access() {
	res := check_gen_files([
		GenFileInput{
			name: 'tmpl_keyof.ts'
			text: '
type HttpMethod = "get" | "post";
type UpperMethod = Uppercase<HttpMethod>;
type LowerMethod = Lowercase<"GET" | "POST">;
type CapMethod = Capitalize<HttpMethod>;
type UncapMethod = Uncapitalize<"Get" | "Post">;

const um: UpperMethod = "GET";
const lm: LowerMethod = "post";
const cm: CapMethod = "Post";
const ucm: UncapMethod = "get";
const badUm: UpperMethod = "get";

type Route<M extends string, P extends string> = `\${Uppercase<M>} /\${P}`;
const r1: Route<"get", "users" | "posts"> = "GET /users";
const rBad: Route<"get", "users"> = "POST /users";

interface Schema {
	title: string;
	count: number;
	active: boolean;
}
type SchemaKeys = keyof Schema;
const k1: SchemaKeys = "title";
const kBad: SchemaKeys = "missing";

type TitleOrCount = Schema["title" | "count"];
const tc1: TitleOrCount = "hello";
const tc2: TitleOrCount = 10;
const tcBad: TitleOrCount = false;

type Pair = [string, number];
const p0: Pair[0] = "ok";
const p1Bad: Pair[1] = "wrong";
'
		},
	], gen_strict_opts())

	// badUm, rBad, kBad, tcBad, p1Bad -> 5 TS2322 errors
	assert res.diagnostics.len == 5
	for d in res.diagnostics {
		assert d.code == 2322
	}
}
