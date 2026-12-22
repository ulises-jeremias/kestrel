module m3_binder_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

struct TreeSnapshot {
	node_count int
	flags      []ast.NodeFlags
	kinds      []ast.SyntaxKind
	parents    []mem.NodeId
	diag_count int
	text_len   int
}

fn take_tree_snapshot(sf &ast.SourceFileData) TreeSnapshot {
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
	return TreeSnapshot{
		node_count: n
		flags:      flags
		kinds:      kinds
		parents:    parents
		diag_count: sf.parse_diagnostics.len
		text_len:   sf.text.len
	}
}

fn assert_tree_unchanged(sf &ast.SourceFileData, snap &TreeSnapshot) {
	assert sf.is_frozen()
	assert sf.node_count == snap.node_count
	assert sf.parse_diagnostics.len == snap.diag_count
	assert sf.text.len == snap.text_len
	for i in 0 .. snap.node_count {
		nid := mem.NodeId(i)
		assert sf.tree.flags(nid) == snap.flags[i]
		assert sf.kind(nid) == snap.kinds[i]
		assert sf.tree.parent(nid) == snap.parents[i]
	}
}

fn test_ast_tree_immutability_and_frozen_invariant() {
	mut atoms := mem.new_atom_table()
	cases := [
		'export function f(x: number) { if (x > 0) return x; return 0; const dead = 1; }',
		'export class C { #p = 1; m() { return this.#p; } }',
		'const m = require("./m"); /** @typedef {string} S */ exports.v = m;',
		'declare global { interface Window { ok: boolean; } } export {};',
		'{"name": "kestrel", "version": 1}',
	]
	kinds := [ast.ScriptKind.ts, .tsx, .js, .ts, .json]
	names := ['a.ts', 'b.tsx', 'c.js', 'd.d.ts', 'pkg.json']

	for i in 0 .. cases.len {
		mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: names[i]
			path:      '/imm/${names[i]}'
		}, cases[i], kinds[i], atoms, unsafe { nil })
		assert sf.is_frozen()
		snap := take_tree_snapshot(&sf)

		mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
		assert_tree_unchanged(&sf, &snap)

		// Verify binder-only flags (e.g. nf_unreachable / nf_contains_this) are stored in BoundFile, not AstTree
		if i == 0 {
			stmts := sf.statement_nodes()
			fn_node := stmts[0]
			fn_body := sf.tree.body_of(fn_node)
			body_stmts := sf.tree.list_slice(sf.tree.statements_of(fn_body))
			dead_stmt := body_stmts[body_stmts.len - 1]
			assert (bf.node_flags_of(dead_stmt) & ast.nf_unreachable) != 0
			assert (sf.tree.flags(dead_stmt) & ast.nf_unreachable) == 0
		}
		if i == 1 {
			stmts := sf.statement_nodes()
			cls_node := stmts[0]
			cls_members := sf.tree.list_slice(sf.tree.members_of(cls_node))
			method_node := cls_members[1]
			assert (bf.node_flags_of(method_node) & ast.nf_contains_this) != 0
			assert (sf.tree.flags(method_node) & ast.nf_contains_this) == 0
		}

		bf.free()
		sf.free()
	}
	atoms.free()
}

fn test_parallel_binding_56_files_race_and_determinism() {
	mut atoms := mem.new_atom_table()
	templates := [
		'export const v_IDX = IDX; export function fn_IDX(x: number) { if (x > 0) return x; return 0; }',
		'export class Cls_IDX { #p = IDX; constructor(public id: number) {} getP() { return this.#p; } } export namespace Cls_IDX { export const tag = "t"; }',
		'interface Merge_IDX { a: number; } interface Merge_IDX { b: string; } let dup_IDX = 1; let dup_IDX = 2;',
		'const dep = require("./dep_IDX"); /** @typedef {{ id: number }} T_IDX */ /** @throws {Error} */ function run_IDX(x) { this.x = x; return dep; } exports.run = run_IDX;',
		'export function cfa_IDX(v: string | number | null) { for (let i = 0; i < 2; i++) { if (i === 1) break; } try { v = "ok"; } catch (e) { v = null; } finally { void v; } switch (v) { case "ok": return 1; default: return 0; } }',
		'declare module "pkg_IDX/*" { export const ok: boolean; }',
		'export enum E_IDX { A = 1, B = 2 } namespace E_IDX { export const extra = 3; }',
		'export type Mapped_IDX<T> = { [K in keyof T]: T[K] }; export const iife_IDX = (() => 1 + 2)();',
	]
	t_kinds := [ast.ScriptKind.ts, .ts, .ts, .js, .ts, .ts, .ts, .ts]
	t_exts := ['ts', 'ts', 'ts', 'js', 'ts', 'd.ts', 'ts', 'ts']

	file_count := 64
	mut parsed := []ast.SourceFileData{cap: file_count}
	mut snaps := []TreeSnapshot{cap: file_count}
	for idx in 0 .. file_count {
		k := idx % templates.len
		src := templates[k].replace('IDX', '${idx}')
		fname := 'f_${idx}.${t_exts[k]}'
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      '/batch/${fname}'
		}, src, t_kinds[k], atoms, unsafe { nil })
		assert sf.is_frozen()
		snaps << take_tree_snapshot(&sf)
		parsed << sf
	}

	mut ptrs := []&ast.SourceFileData{cap: parsed.len}
	for i in 0 .. parsed.len {
		ptrs << unsafe { &parsed[i] }
	}

	opts := mod.CompilerOptions{}
	mut serial := binder.bind_source_files_parallel(ptrs, opts, 1)
	mut par4 := binder.bind_source_files_parallel(ptrs, opts, 4)
	mut par16 := binder.bind_source_files_parallel(ptrs, opts, 16)

	assert serial.len == file_count
	assert par4.len == file_count
	assert par16.len == file_count

	for i in 0 .. file_count {
		sf_ref := unsafe { &parsed[i] }
		snap_ref := unsafe { &snaps[i] }
		assert_tree_unchanged(sf_ref, snap_ref)
		assert serial[i].symbol_count == par4[i].symbol_count
		assert serial[i].symbol_count == par16[i].symbol_count
		assert serial[i].flow_count == par4[i].flow_count
		assert serial[i].flow_count == par16[i].flow_count
		assert serial[i].bind_diagnostics.len == par4[i].bind_diagnostics.len
		assert serial[i].bind_diagnostics.len == par16[i].bind_diagnostics.len
		for j in 0 .. serial[i].bind_diagnostics.len {
			assert serial[i].bind_diagnostics[j].code == par4[i].bind_diagnostics[j].code
			assert serial[i].bind_diagnostics[j].code == par16[i].bind_diagnostics[j].code
			assert serial[i].bind_diagnostics[j].start == par16[i].bind_diagnostics[j].start
		}
		if i % templates.len == 2 {
			assert par16[i].bind_diagnostics.len == 2
			assert par16[i].bind_diagnostics[0].code == 2451
		}
	}

	for i in 0 .. file_count {
		serial[i].free()
		par4[i].free()
		par16[i].free()
		parsed[i].free()
	}
	atoms.free()
}
