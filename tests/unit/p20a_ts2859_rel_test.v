module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn p20a_check_files(files map[string]string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut idx := u32(1)
	for name, src in files {
		sk := ast.script_kind_from_file_name(name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      '/proj/${name}'
		}, src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx)
		idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	return res
}

fn p20a_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn test_p20a_shared_rules_file_gen_and_saw_rel_limit_reset() {
	mut sr := checker.new_shared_rules(.fast, false)
	assert sr.file_gen == 1
	assert !sr.saw_rel_limit
	sr.saw_rel_limit = true
	sr.saw_limit = true
	sr.reset_for_file()
	assert !sr.saw_rel_limit
	assert !sr.saw_limit
	assert sr.file_gen == 2

	// Wrap-around skips 0 so fresh zeroed RelLimitSlot entries never match.
	sr.file_gen = u32(0xffff_ffff)
	sr.reset_for_file()
	assert sr.file_gen == 1
}

fn test_p20a_shared_rules_single_threaded_tracks_file_gen() {
	mut sr := checker.new_shared_rules(.single_threaded, true)
	assert !sr.enabled
	assert sr.file_gen == 1
	sr.saw_rel_limit = true
	sr.reset_for_file()
	assert !sr.saw_rel_limit
	assert sr.file_gen == 2
}

fn test_p20a_error_elaboration_nested_fail_slots_parity() {
	// Nested incompatible objects checked repeatedly during error elaboration
	// must report identical diagnostics in both --singleThreaded and --fast.
	src := '
interface LeafA { k1: string; k2: number; k3: boolean; }
interface LeafB { k1: number; k2: string; k3: number; }
interface MidA { a: LeafA; b: LeafA; c: LeafA; d: LeafA; }
interface MidB { a: LeafB; b: LeafB; c: LeafB; d: LeafB; }
interface RootA { m1: MidA; m2: MidA; m3: MidA; m4: MidA; }
interface RootB { m1: MidB; m2: MidB; m3: MidB; m4: MidB; }
function needA(r: RootA): void {}
function check(b: RootB): void {
	const x: RootA = b;
	needA(b);
	needA(b);
}
'
	st := p20a_check_files({
		'nested.ts': src
	}, p20a_strict_opts(), .single_threaded, 1)
	fa := p20a_check_files({
		'nested.ts': src
	}, p20a_strict_opts(), .fast, 2)
	mut st_2322 := 0
	mut st_2345 := 0
	mut fa_2322 := 0
	mut fa_2345 := 0
	for d in st.diagnostics {
		assert d.code != 2859
		if d.code == 2322 {
			st_2322++
		} else if d.code == 2345 {
			st_2345++
		}
	}
	for d in fa.diagnostics {
		assert d.code != 2859
		if d.code == 2322 {
			fa_2322++
		} else if d.code == 2345 {
			fa_2345++
		}
	}
	assert st_2322 == 1
	assert st_2345 == 2
	assert fa_2322 == st_2322
	assert fa_2345 == st_2345
}

fn test_p20a_parallel_deep_recursive_relation_no_ts2859() {
	// Multiple parallel files sharing mutually recursive generic containers
	// must agree between --singleThreaded and --fast without spurious TS2859.
	files := {
		'types.ts': '
export interface Node<Parent, Child, Meta = {}> {
	parent: Parent;
	child: Child;
	meta: Meta;
	children?: ReadonlyArray<Node<any, any, any>> | Record<string, Node<any, any, any>>;
}
export function consume(tree: Node<unknown, unknown, {}>): void {}
export type Leaf<T> = Node<Node<T, T>, { v: T }, { ok: true }>;
'
		'u1.ts':    '
import { Leaf, Node, consume } from "./types";
declare const a: Leaf<{ x: number; y: string }>;
declare const b: Leaf<{ x: string; y: number }>;
consume(a);
const bad1: Node<string, number> = b;
'
		'u2.ts':    '
import { Leaf, Node, consume } from "./types";
declare const c: Leaf<{ p: boolean; q: number }>;
declare const d: Leaf<{ p: number; q: boolean }>;
consume(c);
const bad2: Node<number, boolean> = d;
'
		'u3.ts':    '
import { Leaf, Node, consume } from "./types";
declare const e: Leaf<{ m: string; n: string }>;
declare const f: Leaf<{ m: number; n: number }>;
consume(e);
const bad3: Node<boolean, string> = f;
'
	}
	st := p20a_check_files(files, p20a_strict_opts(), .single_threaded, 1)
	fa := p20a_check_files(files, p20a_strict_opts(), .fast, 3)
	mut st_2859 := 0
	mut fa_2859 := 0
	for d in st.diagnostics {
		if d.code == 2859 {
			st_2859++
		}
	}
	for d in fa.diagnostics {
		if d.code == 2859 {
			fa_2859++
		}
	}
	assert st_2859 == 0
	assert fa_2859 == 0
	assert fa.diagnostics.len == st.diagnostics.len
}
