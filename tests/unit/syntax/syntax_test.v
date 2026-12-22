module syntax

import os
import src.ast
import src.diag
import src.mem
import src.parser
import src.scanner

fn test_syntax_cross_module_pipeline_and_immutability() {
	src := '
/// <reference path="./env.d.ts" />
// @ts-check
import { readFile } from "fs";
export interface Config<T = string> {
	readonly name: string;
	items: T[];
	[key: string]: unknown;
}
export function makeConfig<const T>(name: string, items: T[]): Config<T> {
	return { name, items };
}
'
	mut atoms := mem.new_atom_table()
	mut cancel := mem.new_cancel_token()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'src/config.ts'
		path: '/workspace/src/config.ts'
	}, src, .ts, atoms, cancel)

	assert sf.is_frozen()
	assert sf.parse_diagnostics.len == 0
	assert sf.referenced_files.len == 1
	assert sf.referenced_files[0].file_name == './env.d.ts'
	if cj := sf.check_js_directive {
		assert cj.enabled
	} else {
		assert false
	}
	assert sf.imports.len == 1
	assert sf.external_module_indicator != mem.nil_node_id

	// Verify AST visitor traversal and node counts
	stmts := sf.statement_nodes()
	assert stmts.len == 3
	assert sf.kind(stmts[0]) == .import_declaration
	assert sf.kind(stmts[1]) == .interface_declaration
	assert sf.kind(stmts[2]) == .function_declaration

	fn_view := sf.as_function_decl(stmts[2])
	assert sf.as_identifier(fn_view.name).text == 'makeConfig'
	assert sf.tree.list_len(fn_view.type_parameters) == 1
	assert sf.tree.list_len(fn_view.parameters) == 2

	total := ast.count_subtree_nodes(&sf.tree, sf.root)
	assert total > 15

	// Diagnostic formatting integration check
	t1005 := diag.diagnostic_by_code(1005) or { panic('TS1005 missing') }
	d := diag.new_diagnostic(mem.FileId(1), sf.file_name, sf.pos(fn_view.name), 10, t1005, ';')
	formatted := diag.format_diagnostic(d, sf.text, &sf.line_map, diag.FormatOptions{})
	assert formatted.contains('src/config.ts')
	assert formatted.contains('TS1005')

	sf.free()
	atoms.free()
}

fn test_parse_real_ts7_lib_files() {
	lib_dir := os.join_path(os.getwd(), 'lib')
	if !os.is_dir(lib_dir) {
		return
	}
	mut files := os.ls(lib_dir) or { return }
	files.sort()
	mut atoms := mem.new_atom_table()
	mut parsed_count := 0
	for fname in files {
		if !fname.ends_with('.d.ts') {
			continue
		}
		fpath := os.join_path(lib_dir, fname)
		if !os.is_file(fpath) {
			continue
		}
		text := os.read_file(fpath) or { panic(err) }
		mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fpath
			path: fpath
		}, text, .ts, atoms, unsafe { nil })
		if sf.parse_diagnostics.len > 0 {
			for i, d in sf.parse_diagnostics {
				if i >= 10 {
					break
				}
				line, col := sf.line_map.line_and_utf8_column(int(d.start))
				eprintln('${fname} (${line + 1}:${col + 1}) TS${d.code}: ${d.message}')
			}
		}
		assert sf.parse_diagnostics.len == 0
		assert sf.is_declaration_file
		assert sf.statement_nodes().len >= 0
		parsed_count++
		sf.free()
	}
	assert parsed_count > 10
	atoms.free()
}

fn test_scanner_and_parser_fuzz_resilience() {
	// Malformed inputs must never panic or hang
	weird_inputs := [
		'',
		'   \n\t\r\n  ',
		'<<<<<<\n======\n>>>>>>\n',
		'"unterminated string\nconst x = 1;',
		'`unterminated template \${a + ',
		'/unterminated[regex/',
		'function f(a, , b = ) { return (((; }',
		'class C { ;;; @@@ # ??? }',
		'type T = A | & | ;',
		'const x = <div a={1} b="unterminated>',
		'/** @param { * } [x=] @typedef {{a:}} */ const y = 1;',
		'{{{{{{{{{{{{{{{{{{{{}}}}}}}}}}}}}}}}}}}}',
	]
	for i, src in weird_inputs {
		mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
			file_name: 'fuzz_${i}.tsx'
			path: 'fuzz_${i}.tsx'
		}, src, .tsx)
		assert sf.is_frozen()
		sf.free()
	}
	// Verify scanner SWAR skip_trivia
	s := '  /* comment */ // line\n  const x = 1;'
	pos := scanner.skip_trivia(s, 0)
	assert s[pos..].starts_with('const')
}
