module m4_checker_acceptance

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct CfaFileInput {
	name string
	text string
}

fn check_cfa_files(inputs []CfaFileInput, opts tsmod.CompilerOptions, resolved map[u64]mem.FileId) checker.CheckResult {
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
	res := checker.check_program(sfs, bfs, opts, resolved, unsafe { nil })
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn cfa_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
	}
}

fn cfa_has_code(res &checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn cfa_count_code(res &checker.CheckResult, code u32) int {
	mut n := 0
	for d in res.diagnostics {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_cfa_narrowing_typeof_instanceof_in_equality_switch_predicates_asserts() {
	res := check_cfa_files([
		CfaFileInput{
			name: 'narrow.ts'
			text: '
class Dog { bark() {} }
class Cat { meow() {} }

function handleVal(v: string | number | boolean | null | undefined) {
	if (v == null) {
		return 0;
	}
	if (typeof v === "string") {
		return v.length;
	}
	if (typeof v === "boolean") {
		return v ? 1 : 0;
	}
	return v + 1;
}

function handlePet(p: Dog | Cat | { fly: () => void }) {
	if (p instanceof Dog) {
		p.bark();
		return;
	}
	if ("fly" in p) {
		p.fly();
		return;
	}
	p.meow();
}

type Event =
	| { kind: "click"; x: number; y: number }
	| { kind: "key"; code: string };

function handleEvent(e: Event): number {
	switch (e.kind) {
		case "click":
			return e.x + e.y;
		case "key":
			return e.code.length;
	}
}

function isString(x: unknown): x is string {
	return typeof x === "string";
}

function assertNumber(x: unknown): asserts x is number {
	if (typeof x !== "number") {
		throw new Error("not number");
	}
}

function useGuards(a: unknown, b: unknown) {
	if (isString(a)) {
		const len: number = a.length;
		void len;
	}
	assertNumber(b);
	const doubled: number = b * 2;
	return doubled;
}
'
		},
	], cfa_strict_opts(), map[u64]mem.FileId{})

	assert res.diagnostics.len == 0
}

fn test_strict_property_initialization_ts2564_and_definite_assignment_ts2454() {
	res := check_cfa_files([
		CfaFileInput{
			name: 'defassign.ts'
			text: '
class Account {
	uninit: string;
	initDecl: number = 1;
	initCtor: boolean;
	definite!: string;
	opt?: number;
	constructor(public paramProp: string) {
		this.initCtor = true;
	}
}

function checkLocals(flag: boolean): number {
	let a: number;
	const badUse = a + 1;

	let b: number;
	if (flag) {
		b = 10;
	} else {
		b = 20;
	}
	return b + badUse;
}
'
		},
	], cfa_strict_opts(), map[u64]mem.FileId{})

	assert cfa_count_code(&res, 2564) == 1
	assert cfa_count_code(&res, 2454) == 1
	assert res.diagnostics.len == 2
}

fn test_no_unchecked_indexed_access_and_use_unknown_in_catch() {
	src := '
function idxAndCatch(arr: string[], dict: Record<string, number>) {
	const first: string = arr[0];
	const entry: number = dict["k"];
	try {
		throw new Error("boom");
	} catch (err) {
		const msg: string = err.message;
		return first + entry + msg;
	}
}
'
	mut opts_on := cfa_strict_opts()
	opts_on.no_unchecked_indexed_access = .ts_true
	opts_on.use_unknown_in_catch_variables = .ts_true
	res_on := check_cfa_files([CfaFileInput{ name: 'strict_flags.ts', text: src }],
		opts_on, map[u64]mem.FileId{})
	// arr[0] is string|undefined (TS2322), dict["k"] is number|undefined (TS2322), err is unknown (TS18046 or TS2339)
	assert cfa_count_code(&res_on, 2322) == 2
	assert cfa_has_code(&res_on, 18046) || cfa_has_code(&res_on, 2339)

	mut opts_off := cfa_strict_opts()
	opts_off.no_unchecked_indexed_access = .ts_false
	opts_off.use_unknown_in_catch_variables = .ts_false
	res_off := check_cfa_files([CfaFileInput{ name: 'loose_flags.ts', text: src }],
		opts_off, map[u64]mem.FileId{})
	assert res_off.diagnostics.len == 0
}

fn test_isolated_declarations_and_erasable_syntax_only() {
	// isolatedDeclarations: TS9007 (missing return type on exported fn), TS9010 (missing type on exported var)
	mut iso_opts := cfa_strict_opts()
	iso_opts.isolated_declarations = .ts_true
	res_iso := check_cfa_files([
		CfaFileInput{
			name: 'iso.ts'
			text: '
export function missingRet(x: number) { return x + 1; }
export function okRet(x: number): number { return x + 1; }
export const okLit = 42;
export const badExpr = okRet(1);
export const okAnnot: number = okRet(1);
'
		},
	], iso_opts, map[u64]mem.FileId{})
	assert cfa_count_code(&res_iso, 9007) == 1
	assert cfa_count_code(&res_iso, 9010) == 1

	// erasableSyntaxOnly: TS1294 on enum, instantiated namespace, parameter properties, non-type import=
	mut erase_opts := cfa_strict_opts()
	erase_opts.erasable_syntax_only = .ts_true
	res_erase := check_cfa_files([
		CfaFileInput{
			name: 'erase.ts'
			text: '
enum E { A = 1 }
declare enum AmbientE { B = 2 }
namespace NS { export const v = 1; }
namespace TypeOnlyNS { export interface I { a: number } }
class C { constructor(public x: number) {} }
import type { Foo } from "./foo";
interface Bar { ok: boolean }
'
		},
	], erase_opts, map[u64]mem.FileId{})
	// enum E, namespace NS, parameter property public x -> 3 TS1294 errors; AmbientE, TypeOnlyNS, import type, interface allowed
	assert cfa_count_code(&res_erase, 1294) == 3
}

fn test_verbatim_module_syntax() {
	mut vms_opts := cfa_strict_opts()
	vms_opts.verbatim_module_syntax = .ts_true

	atoms := mem.new_atom_table()
	mut sf_types := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/proj/types.ts'
		path:      '/proj/types.ts'
	}, '
export interface User { id: number }
export type Role = "admin" | "user";
export const defaultId = 1;
', .ts, atoms, unsafe { nil })
	sf_types.file_id = 1

	mut sf_main := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/proj/main.ts'
		path:      '/proj/main.ts'
	}, '
import { User, type Role, defaultId } from "./types";
interface LocalOnly { v: number }
export { LocalOnly };
export type { Role };
const u: User = { id: defaultId };
const r: Role = "admin";
const l: LocalOnly = { v: 1 };
void (u, r, l);
', .ts, atoms, unsafe { nil })
	sf_main.file_id = 2

	mut bf_types := binder.bind_source_file(&sf_types, vms_opts)
	mut bf_main := binder.bind_source_file(&sf_main, vms_opts)

	mut resolved := map[u64]mem.FileId{}
	for imp in sf_main.imports {
		key := (u64(sf_main.file_id) << 32) | u64(imp)
		resolved[key] = sf_types.file_id
	}

	res := checker.check_program([&sf_types, &sf_main], [&bf_types, &bf_main], vms_opts,
		resolved, unsafe { nil })

	// `import { User }` and `export { User }` both lack `type` modifier -> 2 TS1484 diagnostics
	assert cfa_count_code(&res, 1484) == 2

	bf_types.free()
	bf_main.free()
	sf_types.free()
	sf_main.free()
	atoms.free()
}
