module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct Pr0SemFlowFile {
	name string
	src  string
}

fn pr0_flow_check_files(files []Pr0SemFlowFile, opts tsmod.CompilerOptions, resolved map[u64]mem.FileId) checker.CheckResult {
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
	mut env := checker.build_program_env(sfs, bfs, opts, resolved)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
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
	atoms.free()
	return res
}

fn pr0_flow_has_code(diags []diag.Diagnostic, code u32) bool {
	return diags.any(it.code == code)
}

fn pr0_flow_count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_boolean_comparison_type_predicate_narrowing() {
	src := '
interface PlainObj {
	tag: string;
}
function isObj(v: unknown): v is PlainObj {
	return typeof v === "object" && v !== null;
}
export function check1(o: unknown): string {
	if (isObj(o) === false) return "";
	return o.tag;
}
export function check2(o: unknown): string {
	if (false === isObj(o)) return "";
	return o.tag;
}
export function check3(o: unknown): string {
	if (isObj(o) !== true) return "";
	return o.tag;
}
export function check4(o: unknown): string {
	if (true === isObj(o)) return o.tag;
	return "";
}
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res := pr0_flow_check_files([Pr0SemFlowFile{
		name: 'pred.ts'
		src:  src
	}], opts, map[u64]mem.FileId{})
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_destructured_sibling_parameter_narrowing() {
	src := '
type ResultTuple<T> = [undefined, T] | [Error, undefined];
interface Payload {
	data: number;
}
interface Error {
	message: string;
}
interface Array<T> {
	map<U>(fn: (value: T, index: number) => U): U[];
}
declare const results: ResultTuple<Payload>[];
export const mapped = results.map(([err, val]): number => {
	if (err) {
		return 0;
	}
	return val.data;
});
export function direct([err, val]: ResultTuple<Payload>): number {
	if (err !== undefined) {
		return 0;
	}
	return val.data;
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res := pr0_flow_check_files([Pr0SemFlowFile{
		name: 'tuple.ts'
		src:  src
	}], opts, map[u64]mem.FileId{})
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_dependent_destructuring_deferred_callback() {
	src := '
interface Number {
	toFixed(fractionDigits?: number): string;
}
type U =
	| { kind: "a"; payload: number; callback: () => void }
	| { kind: "b"; payload: string; callback: () => void };

const { kind, payload, callback }: U = {
	kind: "a",
	payload: 1,
	callback: () => {
		if (kind === "a") {
			payload.toFixed();
		}
	},
};
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res := pr0_flow_check_files([Pr0SemFlowFile{
		name: 'deferred.ts'
		src:  src
	}], opts, map[u64]mem.FileId{})
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_nullish_coalescing_left_optionality_and_non_nullish_falsy() {
	src := '
declare function takeUndefined(x: undefined): boolean;
export function testRightNullish(a: "" | undefined, b: "" | undefined) {
	if (a ?? b ?? takeUndefined(a)) {
		return 1;
	}
	return 0;
}
export function testNonNullishFalsy(u: { tag: ""; empty: number } | { tag: "ok" }): number {
	if ((u.tag) ?? (false || true)) {
		return 0;
	} else {
		return u.empty;
	}
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res := pr0_flow_check_files([Pr0SemFlowFile{
		name: 'nullish.ts'
		src:  src
	}], opts, map[u64]mem.FileId{})
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_merged_reexport_alias_and_import_namespace_conflict() {
	a_src := '
export class Route<T> {
	readonly schema: T;
	constructor(schema: T) {
		this.schema = schema;
	}
}
'
	b_src := '
export { Route } from "./a";
export declare namespace Route {
	export type Schema = { value: number };
}
'
	c_src := '
export { Route as Factory } from "./b";
export declare namespace Factory {
	export type Options = { enabled: boolean };
}
'
	idx_src := '
import { Factory } from "./c";
export const route = new Factory<Factory.Schema & Factory.Options>({ value: 0, enabled: true });
export type Config = Factory.Schema & Factory.Options;
'
	mut resolved := map[u64]mem.FileId{}
	// Map specifier atom/file keys? Actually relative `./a`, `./b`, `./c` resolve by path if we name files cleanly,
	// or we can populate resolved_imports? Wait: ProgramEnv resolves `./a` by file_name automatically!
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		module: .commonjs
	}
	res_merged := pr0_flow_check_files([
		Pr0SemFlowFile{
			name: '/proj/a.ts'
			src:  a_src
		},
		Pr0SemFlowFile{
			name: '/proj/b.ts'
			src:  b_src
		},
		Pr0SemFlowFile{
			name: '/proj/c.ts'
			src:  c_src
		},
		Pr0SemFlowFile{
			name: '/proj/index.ts'
			src:  idx_src
		},
	], opts, resolved)
	assert !pr0_flow_has_code(res_merged.diagnostics, 2304), 'unexpected TS2304: ${res_merged.diagnostics}'

	f1_src := '
export namespace Library {
	export type Bar = { a: number };
}
'
	f2_src := '
import * as Lib from "./file1";
namespace Lib {
	export const foo: string = "";
}
const ok: string = Lib.foo;
var x: Lib.Bar;
export { Lib };
'
	res_ns := pr0_flow_check_files([
		Pr0SemFlowFile{
			name: '/ns/file1.ts'
			src:  f1_src
		},
		Pr0SemFlowFile{
			name: '/ns/file2.ts'
			src:  f2_src
		},
	], opts, resolved)
	assert !pr0_flow_has_code(res_ns.diagnostics, 2339), 'unexpected TS2339: ${res_ns.diagnostics}'
}

fn test_assignment_in_equality_and_condition_narrowing() {
	src := '
interface RegExpExecArray { [n: number]: string; }
interface RegExp { exec(string: string): RegExpExecArray | null; }
function loopLet(re: RegExp, s: string) {
	let m;
	while ((m = re.exec(s)) !== null) {
		const first: string = m[0];
		if (!first) break;
	}
}
function truthyAssign(re: RegExp, s: string): string {
	let m: RegExpExecArray | null = null;
	if ((m = re.exec(s))) {
		return m[0];
	}
	return "";
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	res := pr0_flow_check_files([Pr0SemFlowFile{
		name: 'assign_narrow.ts'
		src:  src
	}], opts, map[u64]mem.FileId{})
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
