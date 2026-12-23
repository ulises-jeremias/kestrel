module syntax

import os
import src.ast
import src.diag
import src.fs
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

fn test_os_fs_bom_and_utf16_decoding() {
	tmp_dir := os.join_path(os.temp_dir(), 'kestrel_syntax_bom_${os.getpid()}')
	os.mkdir_all(tmp_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp_dir) or {}
	}
	os_fs := fs.new_os_fs()

	// UTF-8 BOM stripped
	utf8_path := os.join_path(tmp_dir, 'utf8_bom.ts')
	utf8_payload := "export const a: number = 'é';\n"
	mut utf8_raw := [u8(0xEF), 0xBB, 0xBF]
	utf8_raw << utf8_payload.bytes()
	os.write_file_array(utf8_path, utf8_raw) or { panic(err) }
	got_utf8 := os_fs.read_file(utf8_path) or { panic('utf8 read failed') }
	assert got_utf8 == utf8_payload

	// UTF-16 LE BOM + BMP ('é'=0x00E9) + surrogate pair ('🚀'=0xD83D 0xDE80)
	le_path := os.join_path(tmp_dir, 'utf16le.ts')
	units := [u16(`a`), u16(`=`), u16(`'`), u16(0x00E9), u16(0xD83D), u16(0xDE80), u16(`'`),
		u16(`;`)]
	mut le_bytes := [u8(0xFF), 0xFE]
	for u in units {
		le_bytes << u8(u & 0xFF)
		le_bytes << u8(u >> 8)
	}
	os.write_file_array(le_path, le_bytes) or { panic(err) }
	got_le := os_fs.read_file(le_path) or { panic('utf16le read failed') }
	assert got_le == "a='é🚀';"

	// UTF-16 BE BOM + BMP + surrogate pair
	be_path := os.join_path(tmp_dir, 'utf16be.ts')
	mut be_bytes := [u8(0xFE), 0xFF]
	for u in units {
		be_bytes << u8(u >> 8)
		be_bytes << u8(u & 0xFF)
	}
	os.write_file_array(be_path, be_bytes) or { panic(err) }
	got_be := os_fs.read_file(be_path) or { panic('utf16be read failed') }
	assert got_be == "a='é🚀';"
}

fn test_nul_bytes_diagnostic_ts1127() {
	src := "export const a = 1;\x00export const b: number = 'x';\n"
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'nul.ts'
		path: 'nul.ts'
	}, src, .ts)
	assert sf.parse_diagnostics.len == 1
	assert sf.parse_diagnostics[0].code == 1127
	assert sf.statement_nodes().len == 2
	sf.free()
}

fn test_deep_nesting_2000_and_paren_arrow_cache() {
	depth := 2000
	cases := [
		'['.repeat(depth) + '0' + ']'.repeat(depth) + ';',
		'{'.repeat(depth) + 'const x = 1;' + '}'.repeat(depth),
		'if (true) '.repeat(depth) + ';',
		'('.repeat(depth) + '1' + ')'.repeat(depth) + ';',
		'f' + '()'.repeat(depth) + ';',
		'type T = ' + '1 extends 2 ? 3 : '.repeat(depth) + '4;',
		'() => '.repeat(800) + '0;',
	]
	for i, src in cases {
		mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
			file_name: 'deep_${i}.ts'
			path: 'deep_${i}.ts'
		}, src, .ts)
		assert sf.parse_diagnostics.len == 0
		sf.free()
	}
}

fn test_parser_p1_corpus_fixes() {
	// 1. Accessor body in type context -> TS1183 (no TS1005/TS1012)
	mut sf1 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'acc.ts'
		path: 'acc.ts'
	}, 'type A = { get foo() { return 0 } };\ninterface X { set bar(v: any) {} }', .ts)
	assert sf1.parse_diagnostics.len == 2
	for d in sf1.parse_diagnostics {
		assert d.code == 1183
	}
	sf1.free()

	// 2. BigInt property names + invalid float bigint TS1353
	mut sf2 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'bigint_prop.ts'
		path: 'bigint_prop.ts'
	}, 'const a = { 1n: 123 };\ninterface G { 2n: string; }\nclass K { 4n = 0; }\nconst { 0n: f } = x;\n1.5n;', .ts)
	assert sf2.parse_diagnostics.len == 1
	assert sf2.parse_diagnostics[0].code == 1353
	sf2.free()

	// 3. Cast of yield -> TS1109 (no TS1003/TS1005)
	mut sf3 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'cast_yield.ts'
		path: 'cast_yield.ts'
	}, 'function* f() { <number> (yield 0); <number> yield 0; }', .ts)
	assert sf3.parse_diagnostics.len == 1
	assert sf3.parse_diagnostics[0].code == 1109
	sf3.free()

	// 4. const in class member -> TS1248, while const as property name succeeds
	mut sf4 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'const_cls.ts'
		path: 'const_cls.ts'
	}, 'let C = class { const a = 4; };\nclass D { const = 4; }', .ts)
	assert sf4.parse_diagnostics.len == 1
	assert sf4.parse_diagnostics[0].code == 1248
	sf4.free()

	// 5. Keyword destructuring in object binding patterns
	mut sf5 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'kw_destr.ts'
		path: 'kw_destr.ts'
	}, 'function f({ enum: _enum, class: _class }: any) {}', .ts)
	assert sf5.parse_diagnostics.len == 0
	sf5.free()

	// 6. Instantiation expressions (TS) vs binary comparison (JS)
	mut sf6 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'inst.ts'
		path: 'inst.ts'
	}, 'function inner<T>(): typeof inner<T> { return inner<T>; }\nconst x = inner<number>;', .ts)
	assert sf6.parse_diagnostics.len == 0
	sf6.free()
	mut sf6_js := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'inst.js'
		path: 'inst.js'
	}, 'const ok = a < b > c;', .js)
	assert sf6_js.parse_diagnostics.len == 0
	sf6_js.free()

	// 7. Decorators followed by computed property names
	mut sf7 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'dec_comp.ts'
		path: 'dec_comp.ts'
	}, 'class C { @x ["prop"]: any; @y(arr[0]) ["other"]: number; }', .ts)
	assert sf7.parse_diagnostics.len == 0
	sf7.free()

	// 8. Empty optional binding patterns in function type & declaration signatures
	mut sf8 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'opt_pat.ts'
		path: 'opt_pat.ts'
	}, 'declare function fn1({}?: { x: string }): void;\ntype T1 = ({}?: { x: string }) => void;\ntype T2 = ([]?: [string]) => void;', .ts)
	assert sf8.parse_diagnostics.len == 0
	sf8.free()
}
