module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w37_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w37_check(name string, src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w37_strict_opts()
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      name
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .single_threaded
		checker_count: 1
	})
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
	return res
}

fn test_w37_program_env_atom_table_ownership_and_free() {
	opts := w37_strict_opts()

	// Case 1: Empty file list -> ProgramEnv creates and owns its AtomTable, freed by env.free().
	mut empty_env := checker.build_program_env([]&ast.SourceFileData{}, []&binder.BoundFile{},
		opts, map[u64]mem.FileId{})
	assert !isnil(empty_env.atoms)
	empty_env.free()
	assert isnil(empty_env.atoms)

	// Case 2: SourceFile with shared AtomTable -> ProgramEnv borrows it and does not free it.
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'shared_atoms.ts'
		path:      'shared_atoms.ts'
	}, 'export const x = 1;\n', .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	assert voidptr(env.atoms) == voidptr(atoms)
	env.free()
	// Shared AtomTable remains intact for caller to use/free.
	assert atoms.intern('shared_atoms_marker') != mem.empty_atom_id
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
}

fn test_w37_merge_edges_small_and_large_counts() {
	src := '
export interface EmptyI {}
export interface OneI { a: number; }
export interface ThreeI { a: number; b: string; c: boolean; }
export interface NineI {
	m0: number; m1: number; m2: number; m3: number; m4: number;
	m5: number; m6: number; m7: number; m8: number;
}
export namespace NS {
	export const e0 = 0;
	export const e1 = 1;
	export const e2 = 2;
	export const e3 = 3;
	export const e4 = 4;
	export const e5 = 5;
	export const e6 = 6;
	export const e7 = 7;
}
export function ov(x: number): number;
export function ov(x: string): string;
export function ov(x: number | string): number | string { return x; }

const e: EmptyI = {};
const o: OneI = { a: 1 };
const t: ThreeI = { a: 1, b: "s", c: true };
const n: NineI = { m0: 0, m1: 1, m2: 2, m3: 3, m4: 4, m5: 5, m6: 6, m7: 7, m8: 8 };
const nsSum = NS.e0 + NS.e7;
const ovN: number = ov(42);
const ovS: string = ov("hi");
'
	res := w37_check('merge_edges.ts', src)
	assert res.diagnostics.len == 0
}

fn test_w37_flow_closure_and_large_union_narrowing() {
	src := '
type BigUnion = "k0" | "k1" | "k2" | "k3" | "k4" | "k5" | "k6" | "k7" | "k8" | "k9" | number;
type SubUnion = "k1" | "k3" | "k5" | "k7" | "k9" | "k10" | "k11" | "k12" | "k13";

function takeSub(s: SubUnion): string { return s; }
function takeNum(n: number): number { return n; }

function testNarrow(x: BigUnion, y: string | number): string {
	if (typeof y === "string") {
		const readInClosure = () => y.toUpperCase();
		if (readInClosure().length === 0) return "";
	}
	if (
		x === "k1" || x === "k3" || x === "k5" || x === "k7" || x === "k9"
	) {
		return takeSub(x);
	}
	if (typeof x === "number") {
		return String(takeNum(x));
	}
	return x;
}

function testReassignedClosure(y: string | number): number {
	let z = y;
	if (typeof z === "string") {
		const fnBad = () => takeNum(z);
		z = 123;
		return fnBad();
	}
	return 0;
}
'
	res := w37_check('flow_union.ts', src)
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2345
}
