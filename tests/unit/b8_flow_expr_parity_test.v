module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn b8_check_with_atoms(name string, src string, opts tsmod.CompilerOptions, atoms &mem.AtomTable) checker.CheckResult {
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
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
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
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
	return res
}

fn b8_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	res := b8_check_with_atoms(name, src, opts, atoms)
	atoms.free()
	return res
}

fn b8_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		target:             .es2022
		module:             .commonjs
	}
}

fn test_b8_flow_walk_once_and_label_memoization() {
	src := '
function f(x: string | number | boolean | null, cond1: boolean, cond2: boolean): number {
	if (x === null || typeof x === "boolean") {
		return 0;
	}
	if (cond1) {
		if (typeof x === "string") {
			return x.length;
		}
	} else if (cond2) {
		if (typeof x === "number") {
			return x + 1;
		}
	} else {
		x = "fallback";
	}
	const s: string | number = x;
	const again: string | number = x;
	if (typeof s === "string" && typeof again === "string") {
		return s.length + again.length;
	}
	return typeof x === "number" ? x : x.length;
}

function defAssign(flag: boolean): number {
	let val: string;
	if (flag) {
		val = "ok";
	}
	return val.length;
}
'
	res := b8_check_src('b8_flow_memo.ts', src, b8_strict_opts())
	assert res.diagnostics.len == 1, 'expected only TS2454, got: ${res.diagnostics}'
	assert res.diagnostics[0].code == 2454, 'expected TS2454, got: ${res.diagnostics[0]}'
}

fn test_b8_nested_closure_and_assign_isolation() {
	src := '
function testNested(v: string | number) {
	if (typeof v !== "string") return;
	const take = (fn: () => number) => fn();
	const n = take(() => {
		let v2: string | number = v;
		v2 = 123;
		return v2;
	});
	const s: string = v;
	return s.length + n;
}
'
	res := b8_check_src('b8_nested_iso.ts', src, b8_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_b13_fast_workers_shared_infer_return_and_getter() {
	atoms := mem.new_atom_table()
	opts := b8_strict_opts()
	helper_src := '
export function buildSummaryPayload(flag: boolean, label: string, count: number) {
	const normalizedLabel = label.trim().toLowerCase();
	if (flag) {
		return { ok: true as const, label: normalizedLabel, total: count + 1 };
	}
	return { ok: false as const, label: normalizedLabel, total: count };
}
export class BoxSummary {
	private raw: string = "init";
	get computedTag() {
		const trimmed = this.raw.trim();
		if (trimmed.length > 0) {
			return { tag: trimmed, valid: true as const };
		}
		return { tag: "empty", valid: false as const };
	}
}
'
	sk := ast.script_kind_from_file_name('helper.ts')
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for idx in 0 .. 4 {
		fname := if idx == 0 { 'helper.ts' } else { 'consumer_${idx}.ts' }
		src := if idx == 0 {
			helper_src
		} else {
			'
import { buildSummaryPayload, BoxSummary } from "./helper";
export const out_${idx} = buildSummaryPayload(true, "abc", ${idx});
export const tag_${idx} = new BoxSummary().computedTag.tag;
'
		}
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      '/proj/${fname}'
		}, src, sk, atoms, unsafe { nil })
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
	mut resolved_imports := map[u64]mem.FileId{}
	mut mkey_atom := atoms.intern('./helper')
	for fi in 2 .. 5 {
		resolved_imports[(u64(fi) << 32) | u64(mkey_atom)] = mem.FileId(1)
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res_fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         4
		has_explicit_checkers: true
	})
	assert res_fast.diagnostics.len == 0, 'unexpected fast worker diagnostics: ${res_fast.diagnostics}'
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe { free(bfs[i]) }
		sfs[i].free()
		unsafe { free(sfs[i]) }
	}
	atoms.free()
}

fn test_b10_find_atom_no_atom_table_bloat() {
	mut atoms := mem.new_atom_table()
	src := '
const obj = { a: 1 };
declare const neg: -987;
const bad1 = obj[neg];
declare const sym: unique symbol;
const bad3 = obj[sym];
'
	res := b8_check_with_atoms('b10_atoms.ts', src, b8_strict_opts(), atoms)
	assert res.diagnostics.len == 1, 'expected one TS7053 diagnostic, got: ${res.diagnostics}'
	assert res.diagnostics[0].code == 7053
	assert atoms.get('-987') == none, 'negative numeric literal probe -987 should not be interned'
	for i in 0 .. 128 {
		assert atoms.get('__usym_${i}') == none, 'unique symbol probe should not intern __usym_${i}'
	}
	atoms.free()
}

fn test_sp1_generic_intersection_object_spread() {
	src := '
function extendIntersection<T extends { a: number }>(item: T & { b: string }): T & { b: string; c: boolean } {
	return {
		...item,
		c: true,
	};
}
'
	res := b8_check_src('sp1_spread.ts', src, b8_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_sp3_return_literal_union_not_widened_prematurely() {
	src := '
function connect(ok: boolean) {
	if (!ok) {
		return "error:notconnected";
	}
	return true;
}
const c1: boolean | "error:notconnected" = connect(false);

function hitTarget(done: boolean) {
	if (done) {
		return "done";
	}
	return { hitTargetDescription: "button" };
}
const h = hitTarget(false);
if (h !== "done") {
	const d: string = h.hitTargetDescription;
}

const arrowMix = (b: boolean) => b ? "alpha" : { x: 1 };
const am: "alpha" | { x: number } = arrowMix(true);

function singleUnit() {
	return "hello";
}
const badSingle: "hello" = singleUnit();
'
	res := b8_check_src('sp3_ret_union.ts', src, b8_strict_opts())
	assert res.diagnostics.len == 1, 'expected only singleUnit TS2322, got: ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322, 'expected TS2322, got: ${res.diagnostics[0]}'
}
