module m4_checker_acceptance

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct TreeSnap {
	node_count int
	flags      []ast.NodeFlags
	kinds      []ast.SyntaxKind
	parents    []mem.NodeId
	diag_len   int
}

struct BoundSnap {
	symbol_count u32
	flow_count   u32
	diag_len     int
	sym          mem.SymbolId
	locals       binder.SymbolTableId
}

fn snap_tree(sf &ast.SourceFileData) TreeSnap {
	n := sf.node_count
	mut flags := []ast.NodeFlags{cap: n}
	mut kinds := []ast.SyntaxKind{cap: n}
	mut parents := []mem.NodeId{cap: n}
	for i in 0 .. n {
		nid := mem.NodeId(i)
		flags << sf.tree.flags(nid)
		kinds << sf.kind(nid)
		parents << sf.tree.parent(nid)
	}
	return TreeSnap{
		node_count: n
		flags:      flags
		kinds:      kinds
		parents:    parents
		diag_len:   sf.parse_diagnostics.len
	}
}

fn snap_bound(bf &binder.BoundFile) BoundSnap {
	return BoundSnap{
		symbol_count: bf.symbol_count
		flow_count:   bf.flow_count
		diag_len:     bf.bind_diagnostics.len
		sym:          bf.symbol
		locals:       bf.locals
	}
}

fn assert_frozen_unchanged(sf &ast.SourceFileData, bf &binder.BoundFile, ts &TreeSnap, bs &BoundSnap) {
	assert sf.is_frozen()
	assert sf.node_count == ts.node_count
	assert sf.parse_diagnostics.len == ts.diag_len
	for i in 0 .. ts.node_count {
		nid := mem.NodeId(i)
		assert sf.tree.flags(nid) == ts.flags[i]
		assert sf.kind(nid) == ts.kinds[i]
		assert sf.tree.parent(nid) == ts.parents[i]
	}
	assert bf.symbol_count == bs.symbol_count
	assert bf.flow_count == bs.flow_count
	assert bf.bind_diagnostics.len == bs.diag_len
	assert bf.symbol == bs.sym
	assert bf.locals == bs.locals
}

fn test_parallel_determinism_single_vs_4c_vs_fast_and_immutability() {
	sources := [
		'
export interface Entity { id: number; tag: string }
export type Result<T, E = string> = { ok: true; value: T } | { ok: false; error: E };
export function wrap<T>(value: T): Result<T> {
	return { ok: true, value };
}
',
		'
import { Entity, Result, wrap } from "./f0";
export function unwrap<T>(r: Result<T>): T | undefined {
	if (r.ok) {
		return r.value;
	}
	return undefined;
}
export function makePair<A, B>(a: A, b: B): [A, B] { return [a, b]; }
export const badEntity: Entity = { id: "bad", tag: "x" };
',
		'
import { wrap, Result } from "./f0";
import { unwrap, makePair } from "./f1";
export function parse(x: string): number;
export function parse(x: number): string;
export function parse(x: string | number): string | number { return x; }
const r: Result<number> = wrap(10);
const v: number | undefined = unwrap(r);
const p: [string, number] = makePair("a", 2);
const oBad: boolean = parse("42");
void v;
',
		'
import { Entity } from "./f0";
type Shape = { kind: "circle"; r: number } | { kind: "rect"; w: number; h: number };
export function area(s: Shape): number {
	switch (s.kind) {
		case "circle": return s.r * s.r;
		case "rect": return s.w * s.h;
	}
}
export const e1: Entity = { id: 1, tag: "ok", extra: true };
',
		'
import { Result } from "./f0";
export type UnwrapBox<T> = T extends { value: infer V } ? V : never;
const u1: UnwrapBox<{ value: string }> = "ok";
const uBad: UnwrapBox<{ value: string }> = 123;
void u1;
',
		'
import { area } from "./f3";
function checkCfa(x: string | number | null) {
	if (x === null) return 0;
	if (typeof x === "string") return x.length;
	return x + area({ kind: "circle", r: 2 });
}
const err: string = checkCfa("hi");
',
		'
declare namespace JSX {
	interface Element {}
	interface IntrinsicElements { div: { id?: string } }
}
function Comp(p: { title: string }) { return <div id={p.title} />; }
const j1 = <Comp title="ok" />;
const jBad = <Comp />;
',
		'
import { wrap } from "./f0";
type Box<out T> = { get(): T };
declare const bStr: Box<string>;
const bAny: Box<string | number> = bStr;
const bBad: Box<number> = bStr;
const w = wrap(true);
void bAny;
void w;
',
	]
	names := ['/p/f0.ts', '/p/f1.ts', '/p/f2.ts', '/p/f3.ts', '/p/f4.ts', '/p/f5.ts', '/p/f6.tsx',
		'/p/f7.ts']

	base_opts := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
		jsx:    .react
	}

	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: sources.len}
	mut bfs := []&binder.BoundFile{cap: sources.len}
	mut tree_snaps := []TreeSnap{cap: sources.len}
	mut bound_snaps := []BoundSnap{cap: sources.len}

	for i in 0 .. sources.len {
		sk := ast.script_kind_from_file_name(names[i])
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: names[i]
			path:      names[i]
		}, sources[i], sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		assert sf_ptr.is_frozen()
		bf := binder.bind_source_file(sf_ptr, base_opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		tree_snaps << snap_tree(sf_ptr)
		bound_snaps << snap_bound(bf_ptr)
		sfs << sf_ptr
		bfs << bf_ptr
	}

	// Build resolved_imports map for all relative "./fN" specifiers
	mut resolved := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field(imp, ast.slot_module_specifier[..])
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./f') {
				idx := spec[3..].int()
				if idx >= 0 && idx < sfs.len {
					key := (u64(sf.file_id) << 32) | u64(imp)
					resolved[key] = sfs[idx].file_id
				}
			}
		}
	}

	mut o_single := base_opts
	o_single.single_threaded = .ts_true
	r_single := checker.check_program(sfs, bfs, o_single, resolved, unsafe { nil })

	mut o_4c := base_opts
	o_4c.checkers = 4
	r_4c := checker.check_program(sfs, bfs, o_4c, resolved, unsafe { nil })

	mut o_fast := base_opts
	o_fast.fast = .ts_true
	o_fast.checkers = 4
	r_fast := checker.check_program(sfs, bfs, o_fast, resolved, unsafe { nil })
	r_fast_2 := checker.check_program(sfs, bfs, o_fast, resolved, unsafe { nil })

	// Expected diagnostics across f1..f7: 7 diagnostics
	assert r_single.diagnostics.len == 7
	assert r_4c.diagnostics.len == r_single.diagnostics.len
	assert r_fast.diagnostics.len == r_single.diagnostics.len
	assert r_fast_2.diagnostics.len == r_single.diagnostics.len

	for i in 0 .. r_single.diagnostics.len {
		d1 := r_single.diagnostics[i]
		d4 := r_4c.diagnostics[i]
		df := r_fast.diagnostics[i]
		df2 := r_fast_2.diagnostics[i]

		assert d1.file_id == d4.file_id && d1.file_id == df.file_id && d1.file_id == df2.file_id
		assert d1.file_name == d4.file_name && d1.file_name == df.file_name
		assert d1.start == d4.start && d1.start == df.start && d1.start == df2.start
		assert d1.length == d4.length && d1.length == df.length && d1.length == df2.length
		assert d1.code == d4.code && d1.code == df.code && d1.code == df2.code
		assert d1.message == d4.message && d1.message == df.message && d1.message == df2.message
	}

	// Verify SourceFileData and BoundFile remained frozen and completely unmutated
	for i in 0 .. sfs.len {
		ts := unsafe { &tree_snaps[i] }
		bs := unsafe { &bound_snaps[i] }
		assert_frozen_unchanged(sfs[i], bfs[i], ts, bs)
	}

	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
}
