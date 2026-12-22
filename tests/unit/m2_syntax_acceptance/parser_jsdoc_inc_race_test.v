module m2_syntax_acceptance

import src.ast
import src.mem
import src.parser
import src.scanner
import sync

fn test_parser_jsdoc_tags_and_js_reparse_in_js_and_jsx() {
	js_src := '
/** @import { User, Role } from "./types" */
/** @typedef {{ name: string, age: number }} Person */

/**
 * @template T
 * @param {T} item
 * @returns {T}
 */
export function identity(item) { return item; }

/**
 * @overload
 * @param {string} x
 * @returns {string}
 */
/**
 * @overload
 * @param {number} x
 * @returns {number}
 */
export function overloaded(x) { return x; }

/** @type {Person} */
const p = { name: "Ada", age: 36 };

/** @satisfies {Record<string, number>} */
const counts = { a: 1 };
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'mod.js'
		path: 'mod.js'
	}, js_src, .js)
	assert sf.parse_diagnostics.len == 0
	assert sf.is_frozen()
	assert sf.is_js()

	stmts := sf.statement_nodes()
	assert stmts.len == 4
	for st in stmts {
		assert (sf.tree.flags(st) & ast.nf_has_jsdoc) != 0
		assert u32(st) in sf.jsdoc_cache
	}

	// Verify reparsed JSDoc nodes (@typedef -> .js_type_alias_declaration, @import -> .js_import_declaration)
	mut found_js_typedef := false
	mut found_js_import := false
	for idx_u32, _ in sf.jsdoc_cache {
		nid := mem.NodeId(idx_u32)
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
			assert sf.tree.literal_text(imp.module_specifier) == './types'
		}
	}
	assert found_js_typedef
	assert found_js_import

	// Verify @overload count on overloaded()
	assert sf.jsdoc_cache[u32(stmts[1])].len == 2

	// Verify JSDoc tag kinds across jsdoc_cache
	mut tag_kinds := []ast.SyntaxKind{}
	for _, jds in sf.jsdoc_cache {
		for jd in jds {
			tags := sf.tree.get_list_field(jd, ast.slot_tags[..])
			for t in sf.tree.list_slice(tags) {
				tag_kinds << sf.kind(t)
			}
		}
	}
	assert .jsdoc_import_tag in tag_kinds
	assert .jsdoc_typedef_tag in tag_kinds
	assert .jsdoc_template_tag in tag_kinds
	assert .jsdoc_parameter_tag in tag_kinds
	assert .jsdoc_return_tag in tag_kinds
	assert .jsdoc_overload_tag in tag_kinds
	assert .jsdoc_type_tag in tag_kinds
	assert .jsdoc_satisfies_tag in tag_kinds
	sf.free()

	// Also verify JSX file mode parses JSDoc + JSX cleanly
	jsx_src := '
/**
 * @param {{ title: string }} props
 * @returns {JSX.Element}
 */
export function Card(props) {
	return <section>{props.title}</section>;
}
'
	mut sf_jsx := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'card.jsx'
		path: 'card.jsx'
	}, jsx_src, .jsx)
	assert sf_jsx.parse_diagnostics.len == 0
	assert sf_jsx.is_js()
	assert sf_jsx.language_variant == .jsx
	assert sf_jsx.statement_nodes().len == 1
	assert (sf_jsx.tree.flags(sf_jsx.statement_nodes()[0]) & ast.nf_has_jsdoc) != 0
	sf_jsx.free()
}

fn test_parser_json_incremental_depth_guard_and_cancel_token() {
	// 1. parse_json_source_file: valid + malformed
	mut jsf := parser.parse_json_source_file(ast.SourceFileParseOptions{
		file_name: 'tsconfig.json'
		path: 'tsconfig.json'
	}, '{"a": 1, "b": [true, false, null, "ok"]}')
	assert jsf.parse_diagnostics.len == 0
	assert jsf.script_kind == .json
	assert (jsf.tree.flags(jsf.root) & ast.nf_json_file) != 0
	assert jsf.is_frozen()
	jsf.free()

	mut bad_jsf := parser.parse_json_source_file(ast.SourceFileParseOptions{
		file_name: 'bad.json'
		path: 'bad.json'
	}, '{"a": }')
	assert bad_jsf.parse_diagnostics.len > 0
	assert bad_jsf.is_frozen()
	bad_jsf.free()

	// 2. Incremental update_source_file edits (insert, modify, delete, unchanged)
	s0 := 'export const a = 1;\nexport const b = 2;\n'
	mut sf0 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'inc.ts'
		path: 'inc.ts'
	}, s0, .ts)
	sf0.file_id = mem.FileId(77)

	// Unchanged
	mut sf_same := parser.update_source_file(&sf0, s0, parser.new_text_change_range(0, 0, 0))
	assert sf_same.file_id == mem.FileId(77)
	assert sf_same.is_frozen()
	assert sf_same.statement_nodes().len == 2

	// Edit + append
	s1 := 'export const a = 1;\nexport const b = 200;\nexport const c = 3;\n'
	mut sf1 := parser.update_source_file(&sf0, s1, parser.new_text_change_range(37, 1, 23))
	assert sf1.file_id == mem.FileId(77)
	assert sf1.is_frozen()
	assert sf1.parse_diagnostics.len == 0
	assert sf1.statement_nodes().len == 3

	// Delete last statement
	s2 := 'export const a = 1;\n'
	mut sf2 := parser.update_source_file(&sf1, s2, parser.new_text_change_range(20, 42, 0))
	assert sf2.file_id == mem.FileId(77)
	assert sf2.statement_nodes().len == 1

	sf0.free()
	sf_same.free()
	sf1.free()
	sf2.free()

	// 3. max_parse_depth recursion guard (deeply nested parentheses > max_parse_depth)
	depth := parser.max_parse_depth + 64
	deep_src := 'const x = ' + '('.repeat(depth) + '1' + ')'.repeat(depth) + ';'
	mut dsf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'deep.ts'
		path: 'deep.ts'
	}, deep_src, .ts)
	assert dsf.is_frozen()
	assert dsf.parse_diagnostics.any(it.code == 2859)
	dsf.free()

	// 4. CancelToken cancellation
	mut tok := mem.new_cancel_token()
	tok.cancel()
	mut csf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'cancelled.ts'
		path: 'cancelled.ts'
	}, 'export class A { m() { return 1; } }\nexport const b = 2;', .ts, unsafe { nil },
		tok)
	assert csf.is_frozen()
	csf.free()
}

struct VisitCounter {
mut:
	n int
}

fn frozen_reader_worker(sf &ast.SourceFileData, expected_nodes int, mut w sync.WaitGroup) {
	defer {
		w.done()
	}
	for _ in 0 .. 25 {
		assert sf.is_frozen()
		assert ast.count_subtree_nodes(&sf.tree, sf.root) == expected_nodes
		stmts := sf.statement_nodes()
		assert stmts.len == 3
		cls := sf.tree.as_class_decl(stmts[1])
		assert sf.as_identifier(cls.name).text == 'Store'
		mut counter := &VisitCounter{}
		ast.walk_preorder(&sf.tree, sf.root, fn [mut counter] (_ mem.NodeId) bool {
			counter.n++
			return false
		})
		assert counter.n == expected_nodes
		tok_pos := scanner.skip_trivia(sf.text, int(sf.pos(stmts[2])))
		line, col := sf.line_map.line_and_utf16_column(sf.text, tok_pos)
		assert line >= 5 && col == 0
	}
}

fn test_frozen_source_file_concurrent_read_under_race() {
	src := '
export interface Item<T> { id: string; value: T; }
export class Store<T> {
	private items: Item<T>[] = [];
	add(item: Item<T>): void { this.items.push(item); }
	get(id: string): Item<T> | undefined { return this.items.find((x) => x.id === id); }
}
export const defaultStore = new Store<number>();
'
	mut atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'store.ts'
		path: 'store.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
		atoms.free()
	}

	assert sf.is_frozen()
	assert sf.parse_diagnostics.len == 0
	expected_nodes := ast.count_subtree_nodes(&sf.tree, sf.root)
	assert expected_nodes > 20

	// Share immutable frozen SourceFileData across 8 worker threads under v -race
	mut wg := sync.new_waitgroup()
	for _ in 0 .. 8 {
		wg.add(1)
		spawn frozen_reader_worker(&sf, expected_nodes, mut wg)
	}
	wg.wait()
}
