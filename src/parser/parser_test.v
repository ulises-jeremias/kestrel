module parser

import ast
import mem

fn test_parse_ts7_declarations_and_expressions() {
	src := '
import type { Foo } from "./foo" with { type: "json" };
import defer * as lazyMod from "./lazy";
import source wasmMod from "./mod.wasm";
export type * as Bar from "./bar";

@sealed
export class Box<const out T extends string = "a"> implements Iterable<T> {
	accessor value: T;
	#secret: number = 42;
	static {
		using res = getResource();
	}
	constructor(v: T) {
		this.value = v;
	}
	override toString(): string {
		return this.value satisfies string;
	}
}

async function process(items: AsyncIterable<number>) {
	await using lock = acquireLock();
	for await (const item of items) {
		const fn1 = <U,>(x: U): U => x;
		void fn1(item);
	}
}
'
	mut atoms := mem.new_atom_table()
	mut sf := parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'test.ts'
		path:      'test.ts'
	}, src, .ts, atoms, unsafe { nil })

	assert sf.is_frozen()
	if sf.parse_diagnostics.len > 0 {
		for d in sf.parse_diagnostics {
			line, col := sf.line_map.line_and_utf8_column(int(d.start))
			eprintln('DIAG (${line + 1}:${col + 1}) TS${d.code}: ${d.message}')
		}
	}
	assert sf.parse_diagnostics.len == 0
	assert sf.imports.len == 4
	assert sf.external_module_indicator != mem.nil_node_id

	stmts := sf.statement_nodes()
	assert stmts.len == 6
	assert sf.kind(stmts[0]) == .import_declaration
	assert sf.kind(stmts[1]) == .import_declaration
	assert sf.kind(stmts[2]) == .import_declaration
	assert sf.kind(stmts[3]) == .export_declaration
	assert sf.kind(stmts[4]) == .class_declaration
	assert sf.kind(stmts[5]) == .function_declaration

	// Verify import defer phase modifier
	imp1 := sf.tree.as_import_decl(stmts[1])
	imp1_clause := sf.tree.as_import_clause(imp1.import_clause)
	assert imp1_clause.phase_modifier == .defer_keyword

	// Verify export type * as Bar
	exp3 := sf.tree.as_export_decl(stmts[3])
	assert exp3.is_type_only
	assert sf.kind(exp3.export_clause) == .namespace_export

	// Verify class Box with decorator, type param const/out, accessor, #secret, static block
	cls4 := sf.tree.as_class_decl(stmts[4])
	assert sf.as_identifier(cls4.name).text == 'Box'
	assert (sf.tree.modifier_flags_of(stmts[4]) & (ast.mf_export | ast.mf_decorator)) == (ast.mf_export | ast.mf_decorator)
	assert sf.tree.list_len(cls4.type_parameters) == 1
	assert sf.tree.list_len(cls4.members) == 5

	sf.free()
	atoms.free()
}

fn test_parse_ts7_advanced_types() {
	src := '
type Unwrap<T> = T extends Promise<infer U extends string> ? U : never;
type Mapped<T> = { -readonly [K in keyof T as `get_\${string & K}`]-?: T[K] };
type Tuple = [head: string, opt?: number, ...rest: boolean[]];
type Imp = import("./mod", { with: { type: "json" } }).Data<number>;
function isStr(x: unknown): asserts x is string {
	if (typeof x !== "string") throw new Error("nope");
}
type Ctor = abstract new <T>(x: T) => T;
'
	mut sf := parse_source_file(ast.SourceFileParseOptions{
		file_name: 'types.ts'
		path:      'types.ts'
	}, src, .ts)

	if sf.parse_diagnostics.len > 0 {
		for d in sf.parse_diagnostics {
			line, col := sf.line_map.line_and_utf8_column(int(d.start))
			eprintln('DIAG (${line + 1}:${col + 1}) TS${d.code}: ${d.message}')
		}
	}
	assert sf.parse_diagnostics.len == 0
	stmts := sf.statement_nodes()
	assert stmts.len == 6
	assert sf.kind(stmts[0]) == .type_alias_declaration
	assert sf.kind(stmts[1]) == .type_alias_declaration
	assert sf.kind(stmts[2]) == .type_alias_declaration
	assert sf.kind(stmts[3]) == .type_alias_declaration
	assert sf.kind(stmts[4]) == .function_declaration
	assert sf.kind(stmts[5]) == .type_alias_declaration

	sf.free()
}

fn test_parse_tsx_and_jsx() {
	src := '
const elem = <App:Button data-id="1" {...props}>Hello {name}<span /></App:Button>;
const frag = <><span>a</span></>;
const arrow = <T,>(x: T) => <div />;
'
	mut sf := parse_source_file(ast.SourceFileParseOptions{
		file_name: 'comp.tsx'
		path:      'comp.tsx'
	}, src, .tsx)

	if sf.parse_diagnostics.len > 0 {
		for d in sf.parse_diagnostics {
			line, col := sf.line_map.line_and_utf8_column(int(d.start))
			eprintln('DIAG (${line + 1}:${col + 1}) TS${d.code}: ${d.message}')
		}
	}
	assert sf.parse_diagnostics.len == 0
	stmts := sf.statement_nodes()
	assert stmts.len == 3

	sf.free()
}

fn test_parse_jsdoc_and_js_reparse() {
	src := '
/**
 * @template T
 * @param {T} x - input value
 * @param {number} [y=1]
 * @returns {Promise<T>}
 * @deprecated use newFn
 */
export async function oldFn(x, y) { return x; }

/** @typedef {{ a: number, b: string }} MyObj */
/** @import { Helper } from "./helper" */
/** @satisfies {Record<string, number>} */
const cfg = { a: 1 };
'
	mut sf := parse_source_file(ast.SourceFileParseOptions{
		file_name: 'mod.js'
		path:      'mod.js'
	}, src, .js)

	if sf.parse_diagnostics.len > 0 {
		for d in sf.parse_diagnostics {
			line, col := sf.line_map.line_and_utf8_column(int(d.start))
			eprintln('DIAG (${line + 1}:${col + 1}) TS${d.code}: ${d.message}')
		}
	}
	assert sf.parse_diagnostics.len == 0
	stmts := sf.statement_nodes()
	assert stmts.len == 2
	assert (sf.tree.flags(stmts[0]) & ast.nf_has_jsdoc) != 0
	assert u32(stmts[0]) in sf.jsdoc_cache
	assert sf.jsdoc_cache[u32(stmts[0])].len == 1

	// Verify reparsed @typedef -> .js_type_alias_declaration and @import -> .js_import_declaration
	mut found_js_typedef := false
	mut found_js_import := false
	for k_u32, _ in sf.jsdoc_cache {
		nid := mem.NodeId(k_u32)
		k := sf.kind(nid)
		if k == .js_type_alias_declaration {
			found_js_typedef = true
			assert (sf.tree.flags(nid) & ast.nf_reparsed) != 0
		} else if k == .js_import_declaration {
			found_js_import = true
			assert (sf.tree.flags(nid) & ast.nf_reparsed) != 0
			imp := sf.tree.as_import_decl(nid)
			assert imp.import_clause != mem.nil_node_id
			assert imp.module_specifier != mem.nil_node_id
			assert sf.tree.literal_text(imp.module_specifier) == './helper'
		}
	}
	assert found_js_typedef
	assert found_js_import
	assert sf.imports.len == 1

	sf.free()
}

fn test_parse_json_and_error_recovery() {
	json_src := '{"name": "kestrel", "version": 1, "tags": ["ts", "v"], "ok": true}'
	mut jsf := parse_json_source_file(ast.SourceFileParseOptions{
		file_name: 'package.json'
		path:      'package.json'
	}, json_src)
	assert jsf.parse_diagnostics.len == 0
	assert jsf.script_kind == .json
	assert jsf.statement_nodes().len == 1
	jsf.free()

	// Error recovery: missing ')' and ';'
	bad_src := 'function broken(a: number { return a + ; }'
	mut bsf := parse_source_file(ast.SourceFileParseOptions{
		file_name: 'bad.ts'
		path:      'bad.ts'
	}, bad_src, .ts)
	assert bsf.parse_diagnostics.len > 0
	assert bsf.statement_nodes().len >= 1
	bsf.free()
}

fn test_incremental_update_and_cancel_token() {
	src1 := 'const a = 1;\nconst b = 2;\n'
	mut sf1 := parse_source_file(ast.SourceFileParseOptions{
		file_name: 'inc.ts'
		path:      'inc.ts'
	}, src1, .ts)
	assert sf1.parse_diagnostics.len == 0
	assert sf1.statement_nodes().len == 2

	src2 := 'const a = 1;\nconst b = 20;\nconst c = 3;\n'
	mut sf2 := update_source_file(&sf1, src2, new_text_change_range(23, 1, 2))
	assert sf2.is_frozen()
	assert sf2.parse_diagnostics.len == 0
	assert sf2.statement_nodes().len == 3

	// Cancel token stops parsing cooperatively
	mut tok := mem.new_cancel_token()
	tok.cancel()
	mut sf3 := parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'cancel.ts'
		path:      'cancel.ts'
	}, src2, .ts, unsafe { nil }, tok)
	assert sf3.is_frozen()

	sf1.free()
	sf2.free()
	sf3.free()
}

fn test_collect_dynamic_import_type_and_cjs_require_imports() {
	ts_src := '
type T1 = import("./type-only").Foo;
type T2 = typeof import("./type-of-mod");
async function load() {
	const a = await import("./dyn-mod");
	const b = await import.defer("./defer-mod");
	const c = await import.source("./source-mod");
	const d = require("./not-cjs-in-ts");
	const x = (z: import("./arrow-arg").Z) => z;
	return [a, b, c, d, x];
}
'
	mut tsf := parse_source_file(ast.SourceFileParseOptions{
		file_name: 'mod.ts'
		path:      'mod.ts'
	}, ts_src, .ts)
	assert tsf.parse_diagnostics.len == 0
	mut ts_specs := []string{}
	for imp in tsf.imports {
		ts_specs << tsf.tree.literal_text(imp)
	}
	assert ts_specs == ['./type-only', './type-of-mod', './dyn-mod', './defer-mod', './source-mod',
		'./arrow-arg']
	tsf.free()

	cjs_src := '
const fs = require("node:fs");
const helper = require("./helper.cjs");
const notCjs = require("./too", "many");
async function dyn() {
	return import("./esm-in-cjs.mjs");
}
'
	mut csf := parse_source_file(ast.SourceFileParseOptions{
		file_name: 'entry.cjs'
		path:      'entry.cjs'
	}, cjs_src, .js)
	assert csf.parse_diagnostics.len == 0
	mut cjs_specs := []string{}
	for imp in csf.imports {
		cjs_specs << csf.tree.literal_text(imp)
	}
	assert cjs_specs == ['node:fs', './helper.cjs', './esm-in-cjs.mjs']
	csf.free()
}

fn test_parse_source_file_into_ts_jsdoc_json() {
	atoms := mem.new_preseeded_atom_table()
	defer {
		mut a := unsafe { atoms }
		a.free()
	}

	mut sf_ts := unsafe { &ast.SourceFileData(malloc(int(sizeof(ast.SourceFileData)))) }
	parse_source_file_into(mut sf_ts, ast.SourceFileParseOptions{
		file_name: 'a.ts'
		path:      '/a.ts'
	}, 'export const x: number = 1;', .ts, atoms, unsafe { nil })
	assert sf_ts.is_frozen()
	assert sf_ts.parse_diagnostics.len == 0
	assert sf_ts.statement_nodes().len == 1
	assert sf_ts.jsdoc_cache.len == 0
	sf_ts.free()

	mut sf_js := unsafe { &ast.SourceFileData(malloc(int(sizeof(ast.SourceFileData)))) }
	parse_source_file_into(mut sf_js, ast.SourceFileParseOptions{
		file_name: 'b.js'
		path:      '/b.js'
	}, '/** @type {number} */\nconst y = 2;', .js, atoms, unsafe { nil })
	assert sf_js.is_frozen()
	assert sf_js.jsdoc_cache.len == 1
	sf_js.free()

	mut sf_json := unsafe { &ast.SourceFileData(malloc(int(sizeof(ast.SourceFileData)))) }
	parse_source_file_into(mut sf_json, ast.SourceFileParseOptions{
		file_name: 'c.json'
		path:      '/c.json'
	}, '{"a": 1}', .json, atoms, unsafe { nil })
	assert sf_json.is_frozen()
	assert sf_json.script_kind == .json
	assert sf_json.parse_diagnostics.len == 0
	sf_json.free()
}
