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
		path:      '/workspace/src/config.ts'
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
			path:      fpath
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
			path:      'fuzz_${i}.tsx'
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
	units := [u16(`a`), u16(`=`), u16(`'`), u16(0x00E9), u16(0xD83D), u16(0xDE80), u16(`'`), u16(`;`)]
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
		path:      'nul.ts'
	}, src, .ts)
	assert sf.parse_diagnostics.len == 1
	assert sf.parse_diagnostics[0].code == 1127
	assert sf.statement_nodes().len == 1
	sf.free()
}

struct EmptyIdentFlag {
mut:
	found bool
}

fn test_wave4_error_recovery_and_syntax_parity() {
	// 1. Missing primary expressions produce omitted_expression (TS1109) without empty identifier ''
	for src in [
		'function* f() { <number> yield 0; }',
		'(((',
		'var test2 = new <any>Test2();',
	] {
		mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
			file_name: 'err.ts'
			path:      'err.ts'
		}, src, .ts)
		assert sf.parse_diagnostics.any(it.code == 1109)
		assert sf.identifiers.len == 0 || sf.identifiers.all(it != mem.empty_atom_id)
		mut flag := &EmptyIdentFlag{}
		ast.walk_preorder(&sf.tree, sf.root, fn [sf, mut flag] (nid mem.NodeId) bool {
			if sf.kind(nid) == .identifier && sf.tree.identifier_text(nid) == '' {
				flag.found = true
				return true
			}
			return false
		})
		assert !flag.found
		sf.free()
	}

	// 2. Unclosed template expression emits TS1005 '}' expected
	mut sf_tpl := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'tpl.ts'
		path:      'tpl.ts'
	}, 'var v = `foo \${ a ', .ts)
	assert sf_tpl.parse_diagnostics.any(it.code == 1005)
	sf_tpl.free()

	// 3. Enum supports numeric and computed property names in parser
	mut sf_enum := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'en.ts'
		path:      'en.ts'
	}, 'enum X { 1 = 1, [2] = 2, "3" = 3, ["4"] = 4 }', .ts)
	assert sf_enum.parse_diagnostics.len == 0
	sf_enum.free()

	// 4. Async arrow default parameter uses await context for TS1109 at ')'
	mut sf_async := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'aa.ts'
		path:      'aa.ts'
	}, 'var foo = async (a = await): Promise<void> => {};', .ts)
	assert sf_async.parse_diagnostics.len == 1
	assert sf_async.parse_diagnostics[0].code == 1109
	sf_async.free()

	// 5. Non-abstract/non-ambient accessors require '{' without cascading into next member
	mut sf_acc := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'acc.ts'
		path:      'acc.ts'
	}, 'class C { public get pgF()\npublic psF(p: any) {} }', .ts)
	assert sf_acc.parse_diagnostics.any(it.code == 1005)
	sf_acc.free()

	// 6. import.defer / import.source with unicode escape emits TS1260
	mut sf_src := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'dyn.ts'
		path:      'dyn.ts'
	}, 'import.d\\u0065fer("./m");\nimport.s\\u006furce("./m");', .ts)
	assert sf_src.parse_diagnostics.filter(it.code == 1260).len == 2
	sf_src.free()
}

fn test_wave5_ts1110_json_validation_and_context_errors() {
	// 1. Missing type emits TS1110 without creating empty-name type reference
	for src in ['const x: = 1;', 'function f(a: ) {}'] {
		mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
			file_name: 't.ts'
			path:      't.ts'
		}, src, .ts)
		assert sf.parse_diagnostics.len == 1
		assert sf.parse_diagnostics[0].code == 1110
		mut flag := &EmptyIdentFlag{}
		ast.walk_preorder(&sf.tree, sf.root, fn [sf, mut flag] (nid mem.NodeId) bool {
			if sf.kind(nid) == .identifier && sf.tree.identifier_text(nid) == '' {
				flag.found = true
				return true
			}
			return false
		})
		assert !flag.found
		sf.free()
	}

	// 2. JSON AST validation (TS1327, TS1328, TS1136)
	mut j_ok := parser.parse_json_source_file(ast.SourceFileParseOptions{
		file_name: 'ok.json'
		path:      'ok.json'
	}, '{"a": 1, "b": -2, "c": [true, false, null, "x"]}')
	assert j_ok.parse_diagnostics.len == 0
	j_ok.free()

	mut j_comp := parser.parse_json_source_file(ast.SourceFileParseOptions{
		file_name: 'b.json'
		path:      'b.json'
	}, '{\n    [a]: 10\n}')
	assert j_comp.parse_diagnostics.any(it.code == 1327)
	j_comp.free()

	mut j_val := parser.parse_json_source_file(ast.SourceFileParseOptions{
		file_name: 'v.json'
		path:      'v.json'
	}, '{"a": foo}')
	assert j_val.parse_diagnostics.any(it.code == 1328)
	j_val.free()

	mut j_short := parser.parse_json_source_file(ast.SourceFileParseOptions{
		file_name: 's.json'
		path:      's.json'
	}, '{ a }')
	assert j_short.parse_diagnostics.any(it.code == 1136)
	j_short.free()

	// 3. TS1436: decorator after property name/modifiers
	mut sf_dec := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'dec.ts'
		path:      'dec.ts'
	}, 'class Foo {\n  private prop @decorator\n  foo() {}\n}', .ts)
	assert sf_dec.parse_diagnostics.any(it.code == 1436)
	sf_dec.free()

	// 4. TS1011: empty element access
	mut sf_elem := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'elem.ts'
		path:      'elem.ts'
	}, 'const a = arr[];\nconst b = obj?.[];', .ts)
	assert sf_elem.parse_diagnostics.filter(it.code == 1011).len == 2
	sf_elem.free()

	// 5. ParsingContext-specific errors (TS1135, TS1068, TS1128)
	mut sf_ctx := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ctx.ts'
		path:      'ctx.ts'
	}, 'f(,);\nclass C { % }\n}', .ts)
	assert sf_ctx.parse_diagnostics.any(it.code == 1135)
	assert sf_ctx.parse_diagnostics.any(it.code == 1068)
	assert sf_ctx.parse_diagnostics.any(it.code == 1128)
	sf_ctx.free()

	// 6. JS files parse with JSX language variant
	mut sf_js := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'a.js'
		path:      'a.js'
	}, '!< {:>', .js)
	assert sf_js.language_variant == .jsx
	assert sf_js.parse_diagnostics.any(it.code == 1003)
	sf_js.free()
}

fn test_deep_nesting_2000_and_paren_arrow_cache() {
	depth := 2000
	cases := [
		'['.repeat(depth) + '0' + ']'.repeat(depth) + ';',
		'{'.repeat(depth) + 'const x = 1;' + '}'.repeat(depth),
		'('.repeat(depth) + '1' + ')'.repeat(depth) + ';',
		'f' + '()'.repeat(depth) + ';',
		'type T = ' + '1 extends 2 ? 3 : '.repeat(depth) + '4;',
		'() => '.repeat(800) + '0;',
	]
	for i, src in cases {
		mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
			file_name: 'deep_${i}.ts'
			path:      'deep_${i}.ts'
		}, src, .ts)
		assert sf.parse_diagnostics.len == 0
		sf.free()
	}

	// Empty if body emits TS1313 at depth 2000 without TS2859
	mut sf_if := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'deep_if.ts'
		path:      'deep_if.ts'
	}, 'if (true) '.repeat(depth) + ';', .ts)
	assert sf_if.parse_diagnostics.len == 1
	assert sf_if.parse_diagnostics[0].code == 1313
	sf_if.free()

	// Unclosed type arguments (deep/open-types) parses in linear time without hang
	mut sf_open := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'open_types.ts'
		path:      'open_types.ts'
	}, 'type A = ' + 'A<'.repeat(depth), .ts)
	assert sf_open.parse_diagnostics.len > 0
	sf_open.free()
}

fn test_parser_p1_corpus_fixes() {
	// 1. Accessor body in type context -> TS1183 (no TS1005/TS1012)
	mut sf1 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'acc.ts'
		path:      'acc.ts'
	}, 'type A = { get foo() { return 0 } };\ninterface X { set bar(v: any) {} }', .ts)
	assert sf1.parse_diagnostics.len == 2
	for d in sf1.parse_diagnostics {
		assert d.code == 1183
	}
	sf1.free()

	// 2. BigInt property names + invalid float bigint TS1353
	mut sf2 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'bigint_prop.ts'
		path:      'bigint_prop.ts'
	}, 'const a = { 1n: 123 };\ninterface G { 2n: string; }\nclass K { 4n = 0; }\nconst { 0n: f } = x;\n1.5n;', .ts)
	assert sf2.parse_diagnostics.len == 1
	assert sf2.parse_diagnostics[0].code == 1353
	sf2.free()

	// 3. Cast of yield -> TS1109 (no TS1003/TS1005)
	mut sf3 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'cast_yield.ts'
		path:      'cast_yield.ts'
	}, 'function* f() { <number> (yield 0); <number> yield 0; }', .ts)
	assert sf3.parse_diagnostics.len == 1
	assert sf3.parse_diagnostics[0].code == 1109
	sf3.free()

	// 4. const in class member -> TS1248, while const as property name succeeds
	mut sf4 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'const_cls.ts'
		path:      'const_cls.ts'
	}, 'let C = class { const a = 4; };\nclass D { const = 4; }', .ts)
	assert sf4.parse_diagnostics.len == 1
	assert sf4.parse_diagnostics[0].code == 1248
	sf4.free()

	// 5. Keyword destructuring in object binding patterns
	mut sf5 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'kw_destr.ts'
		path:      'kw_destr.ts'
	}, 'function f({ enum: _enum, class: _class }: any) {}', .ts)
	assert sf5.parse_diagnostics.len == 0
	sf5.free()

	// 6. Instantiation expressions (TS) vs binary comparison (JS)
	mut sf6 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'inst.ts'
		path:      'inst.ts'
	}, 'function inner<T>(): typeof inner<T> { return inner<T>; }\nconst x = inner<number>;', .ts)
	assert sf6.parse_diagnostics.len == 0
	sf6.free()
	mut sf6_js := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'inst.js'
		path:      'inst.js'
	}, 'const ok = a < b > c;', .js)
	assert sf6_js.parse_diagnostics.len == 0
	sf6_js.free()

	// 7. Decorators followed by computed property names
	mut sf7 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'dec_comp.ts'
		path:      'dec_comp.ts'
	}, 'class C { @x ["prop"]: any; @y(arr[0]) ["other"]: number; }', .ts)
	assert sf7.parse_diagnostics.len == 0
	sf7.free()

	// 8. Empty optional binding patterns in function type & declaration signatures
	mut sf8 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'opt_pat.ts'
		path:      'opt_pat.ts'
	}, 'declare function fn1({}?: { x: string }): void;\ntype T1 = ({}?: { x: string }) => void;\ntype T2 = ([]?: [string]) => void;', .ts)
	assert sf8.parse_diagnostics.len == 0
	sf8.free()
}

fn test_parser_wave2_11_repo_fixes() {
	// 1. Contextual `type` / `module` inside expressions & statements
	mut sf1 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ctx_kw.tsx'
		path:      'ctx_kw.tsx'
	}, 'type = "video";\nmodule.hot.accept(() => {});\nmodule.exports = { ok: true };\nlet of = 1;', .tsx)
	assert sf1.parse_diagnostics.len == 0
	sf1.free()

	// 2. Reserved keywords as object property keys, class/interface methods, and ambient namespace vars
	mut sf2 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'kw_members.d.ts'
		path:      'kw_members.d.ts'
	}, 'declare namespace e {\n  var static: number;\n}\ninterface C {\n  export(options: string): void;\n}\nexport as namespace MyLib;', .ts)
	assert sf2.parse_diagnostics.len == 0
	sf2.free()

	mut sf2b := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'kw_obj.ts'
		path:      'kw_obj.ts'
	}, 'const o = { url: "x", export: 1, static: 2 };\nclass R { async export(m: string) {} }', .ts)
	assert sf2b.parse_diagnostics.len == 0
	sf2b.free()

	// 3. `readonly [key: string | number]` index signature vs mapped type
	mut sf3 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'idx_sig.ts'
		path:      'idx_sig.ts'
	}, 'type JsonObject = { readonly [key: string | number]: unknown; [key: symbol]: never; };\ntype M<T> = { readonly [K in keyof T]: T[K] };', .ts)
	assert sf3.parse_diagnostics.len == 0
	sf3.free()

	// 4. Parenthesized generic arrow types inside conditional `extends`
	mut sf4 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'cond_arrow.ts'
		path:      'cond_arrow.ts'
	}, 'type Eq<X, Y> = (<T>() => T extends X ? 1 : 2) extends <T>() => T extends Y ? 1 : 2 ? true : false;', .ts)
	assert sf4.parse_diagnostics.len == 0
	sf4.free()

	// 5. Optional class methods & optional generic computed methods
	mut sf5 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'opt_methods.ts'
		path:      'opt_methods.ts'
	}, 'class W {\n  getDragLabel?(a: string[]): string | undefined { return a[0]; }\n  [Symbol.iterator]?<K>(x: K): void {}\n}', .ts)
	assert sf5.parse_diagnostics.len == 0
	sf5.free()

	// 6. Nested `global { ... }` inside ambient modules
	mut sf6 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'buf.d.ts'
		path:      'buf.d.ts'
	}, 'declare module "buffer" {\n  global {\n    interface BufferConstructor { ok: true; }\n  }\n}', .ts)
	assert sf6.parse_diagnostics.len == 0
	sf6.free()

	// 7. Tagged template raw escapes (`String.raw`) vs untagged invalid escape (TS1125)
	mut sf7 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'raw_tpl.ts'
		path:      'raw_tpl.ts'
	}, 'const p = String.raw`C:\\Users\\a\\.t3\\x\\prompt.md`;\nconst bad = `C:\\Users\\x`;', .ts)
	assert sf7.parse_diagnostics.len == 1
	assert sf7.parse_diagnostics[0].code == 1125
	sf7.free()

	// 8. Multi-line comma-separated variable declarations & TS1385 / TS1434
	mut sf8 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'vars_union.ts'
		path:      'vars_union.ts'
	}, 'const a: string[] = [],\n  b: string[] = [];\ntype U = number | () => void;\ng.2n;', .ts)
	assert sf8.parse_diagnostics.len == 3
	assert sf8.parse_diagnostics[0].code == 1385
	assert sf8.parse_diagnostics[1].code == 1353
	assert sf8.parse_diagnostics[2].code == 1434
	sf8.free()

	// 9. Nested `<<` in type arguments & `export default (): T => ...`
	mut sf9 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'nested_targs.ts'
		path:      'nested_targs.ts'
	}, 'export declare const mk: <R>() => Effect<<XE>(e: XE) => R>;\nexport default (): number => 1;', .ts)
	assert sf9.parse_diagnostics.len == 0
	sf9.free()

	// 10. Shorthand ambient module without `{ ... }` & `override` as parameter name
	mut sf10 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'shorthand_override.ts'
		path:      'shorthand_override.ts'
	}, 'declare module "next/devtools"\ndeclare module "next/webpack" {}\nconst f = (override) => override;\nfunction g(a: number, override: string) { return override; }', .ts)
	assert sf10.parse_diagnostics.len == 0
	sf10.free()

	// 11. JSX `>=` child text rescan & function-type angle-bracket type assertion
	mut sf11_jsx := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'jsx_eq.tsx'
		path:      'jsx_eq.tsx'
	}, 'const x = <Text monospace>=</Text>;', .tsx)
	assert sf11_jsx.parse_diagnostics.len == 0
	sf11_jsx.free()

	mut sf11_cast := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'fn_cast.ts'
		path:      'fn_cast.ts'
	}, 'const s = JSON.stringify(obj, <(key: string, value: any) => any>replacer);', .ts)
	assert sf11_cast.parse_diagnostics.len == 0
	sf11_cast.free()
}

fn test_wave7_speed_and_corpus_parity_fixes() {
	// 1. Source phase import static forms parse cleanly without TS1005
	src_phase := '
import source "./mod";
import source * as namespaceImport from "./mod";
import source { value } from "./mod";
import source defaultImport, { value as renamedValue } from "./mod";
import source sourceImport from "./mod";
import source from from "./mod";
import source from "./mod2";
'
	mut sf_sp := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'source_phase.ts'
		path:      'source_phase.ts'
	}, src_phase, .ts)
	assert sf_sp.parse_diagnostics.len == 0
	sf_sp.free()

	// 2. Private identifier as parameter emits TS18009 without cascading syntax errors
	mut sf_priv := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'priv_param.ts'
		path:      'priv_param.ts'
	}, 'class A { setFoo(#foo: string) {} }', .ts)
	assert sf_priv.parse_diagnostics.len == 1
	assert sf_priv.parse_diagnostics[0].code == 18009
	sf_priv.free()

	// 3. JSX unary element recovery emits TS17008 without bogus col-6 TS1003
	mut sf_jsx := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'unary_jsx.jsx'
		path:      'unary_jsx.jsx'
	}, '!< {:>\n\n', .jsx)
	codes := sf_jsx.parse_diagnostics.map(it.code)
	assert codes == [u32(1003), 1005, 17008, 1005]
	sf_jsx.free()

	// 4. Non-LHS expression does not consume `^=` as assignment inside if-condition
	mut sf_lhs := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'non_lhs_assign.ts'
		path:      'non_lhs_assign.ts'
	}, 'try { if (retValue != 0 ^= { return 1; } } catch (e) {}', .ts)
	assert !sf_lhs.parse_diagnostics.any(it.code == 1128)
	sf_lhs.free()

	// 5. `import_attributes` populates `slot_attributes` (aligning with printer.v)
	mut sf_attrs := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'attrs.ts'
		path:      'attrs.ts'
	}, 'import data from "./data.json" with { type: "json" };', .ts)
	assert sf_attrs.parse_diagnostics.len == 0
	imp := sf_attrs.statement_nodes()[0]
	attrs_node := sf_attrs.tree.get_node_field_row(imp, &ast.slot_attributes)
	assert attrs_node != 0
	attrs_list := mem.NodeListId(sf_attrs.tree.get_field_row(attrs_node, &ast.slot_attributes))
	assert sf_attrs.tree.list_len(attrs_list) == 1
	sf_attrs.free()

	// 6. `declare = ...` inside static block parses as assignment expression
	mut sf_decl := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'declare_assign.ts'
		path:      'declare_assign.ts'
	}, 'class C { static { declare = (x) => x; } }', .ts)
	assert sf_decl.parse_diagnostics.len == 0
	sf_decl.free()
}

fn test_wave8_syntax_unmanaged_and_jsx_recovery() {
	// 1. JSX missing attribute name before `={` recovers with TS1003 + TS1005 (`...` expected)
	mut sf1 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ns1.tsx'
		path:      'ns1.tsx'
	}, 'var endOfIdent1 = <a: attr={"value"} />;', .tsx)
	assert sf1.parse_diagnostics.map(it.code) == [u32(1003), 1005]
	assert sf1.identifiers.len == 0
	assert sf1.identifier_count > 0
	sf1.free()

	mut sf2 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ns2.tsx'
		path:      'ns2.tsx'
	}, 'var beginOfIdent2 = <a :attr={"value"} />;', .tsx)
	assert sf2.parse_diagnostics.map(it.code) == [u32(1003), 1005]
	sf2.free()

	// 2. Large list + string literal + number literal values preserve exact content after lazy token/list paths
	mut src := 'export const arr = ['
	for i in 0 .. 20 {
		if i > 0 {
			src += ', '
		}
		src += '"item_${i}"'
	}
	src += '];\nexport const nums = [0, 42, 3.14159, 1_000, "escaped\\nstr"];\n'
	mut sf3 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'lists.ts'
		path:      'lists.ts'
	}, src, .ts)
	assert sf3.parse_diagnostics.len == 0
	assert sf3.statement_nodes().len == 2
	sf3.free()

	// 3. Parenthesized arrow with explicit return type / type predicate + zero-arg arrow
	mut sf4 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'arrows_ret.ts'
		path:      'arrows_ret.ts'
	}, 'const a = arr.filter((x): x is string => typeof x === "string");\nconst b = [1].map((v): number => v + 1);\nconst c = (): void => {};\n', .ts)
	assert sf4.parse_diagnostics.len == 0
	sf4.free()
}

fn test_wave9_parser_recovery_and_directives() {
	// 1. `<:` in non-unary JSX expression falls back to TS1109 instead of JSX TS1003
	mut sf1 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'begin_colon.tsx'
		path:      'begin_colon.tsx'
	}, 'var beginOfIdent1 = <:a attr={"value"} />;', .tsx)
	assert sf1.parse_diagnostics.any(it.code == 1109)
	assert !sf1.parse_diagnostics.any(it.code == 1003)
	sf1.free()

	// 2. Non-member keyword followed by identifier inside class emits TS1068
	mut sf2 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'cls_case.ts'
		path:      'cls_case.ts'
	}, 'class C { case d = () => 1; }', .ts)
	assert sf2.parse_diagnostics.any(it.code == 1068)
	sf2.free()

	// 3. Orphan catch/finally emits TS1005 ('try' expected) and modifier at block level emits TS1128
	mut sf3 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'orphan_catch.ts'
		path:      'orphan_catch.ts'
	}, 'catch (e) {} namespace N { public Overloads(x: string); }', .ts)
	assert sf3.parse_diagnostics.any(it.code == 1005)
	assert sf3.parse_diagnostics.any(it.code == 1128)
	assert !sf3.parse_diagnostics.any(it.code == 1434)
	sf3.free()

	// 4. Triple-slash directives and @ts-check pragma without allocs
	src_dir := '/// <reference path="./a.d.ts" />\n/// <reference types="node" resolution-mode="import" />\n/// <reference lib="esnext" />\n/// <amd-dependency path="dep" />\n// @ts-check\nexport const x = 1;\n'
	mut sf4 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'dirs.js'
		path:      'dirs.js'
	}, src_dir, .js)
	assert sf4.referenced_files.len == 1
	assert sf4.referenced_files[0].file_name == './a.d.ts'
	assert sf4.type_reference_directives.len == 1
	assert sf4.type_reference_directives[0].resolution_mode == .esm
	assert sf4.lib_directives.len == 1
	assert sf4.amd_dependencies == ['dep']
	if cj := sf4.check_js_directive {
		assert cj.enabled
	} else {
		assert false
	}
	sf4.free()
}

fn test_wave11_jsdoc_ts_skip_and_scratch_buffers() {
	// 1. In .ts files, JSDoc AST cache allocation is skipped while scanner still detects @deprecated
	ts_src := '/** @deprecated use bar instead */\nexport function foo(x: number): number { return x; }\n'
	mut sf_ts := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'dep.ts'
		path:      'dep.ts'
	}, ts_src, .ts)
	assert sf_ts.parse_diagnostics.len == 0
	assert sf_ts.jsdoc_cache.len == 0
	stmts := sf_ts.tree.list_slice(sf_ts.as_source_file().statements)
	assert stmts.len == 1
	assert (sf_ts.tree.flags(stmts[0]) & ast.nf_has_jsdoc) == 0
	sf_ts.free()

	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut sc := scanner.new_scanner(ts_src, .standard, .es_next, atoms)
	sc.scan()
	assert (sc.token_flags() & ast.tok_preceding_jsdoc_with_deprecated) != 0
	sc.free()

	// 2. In .js files, multi-line JSDoc + @template + @param + @returns + @typedef parse cleanly via scratch buffers
	js_src := '
/**
 * Summary line
 * Second line
 * @template T, U
 * @param {T} a first arg
 * @param {U} b second arg
 * @returns {T}
 */
export function pair(a, b) {
	return a;
}
/** @typedef {{ id: number }} User */
export const ok = 1;
'
	mut sf_js := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'pair.js'
		path:      'pair.js'
	}, js_src, .js)
	assert sf_js.parse_diagnostics.len == 0
	assert sf_js.jsdoc_cache.len == 3
	js_stmts := sf_js.tree.list_slice(sf_js.as_source_file().statements)
	assert js_stmts.len == 2
	assert (sf_js.tree.flags(js_stmts[0]) & ast.nf_has_jsdoc) != 0
	js_docs_0 := sf_js.jsdoc_cache[u32(js_stmts[0])]
	assert js_docs_0.len == 1
	assert sf_js.kind(js_docs_0[0]) == .jsdoc
	comment_nodes := sf_js.tree.list_slice(mem.NodeListId(sf_js.tree.get_field_row(js_docs_0[0],
		&ast.slot_comment)))
	assert comment_nodes.len == 1
	comment_tidx := sf_js.tree.get_field_row(comment_nodes[0], &ast.slot_comment_texts)
	assert sf_js.tree.texts[comment_tidx].contains('Summary line Second line')
	js_docs_1 := sf_js.jsdoc_cache[u32(js_stmts[1])]
	assert js_docs_1.len == 1
	assert sf_js.kind(js_docs_1[0]) == .jsdoc
	sf_js.free()

	// 3. Single-digit numeric literal fast-return + escaped string/template + comment range scratch
	lit_src := r'const a = 0 + 1 + 9; const s = "hi\n\u0021"; const t = `ok\t${a}`;'
	mut sf_lit := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'lit.ts'
		path:      'lit.ts'
	}, lit_src, .ts)
	assert sf_lit.parse_diagnostics.len == 0
	sf_lit.free()

	mut ranges := []scanner.CommentRange{}
	scanner.collect_leading_comment_ranges('/* one */\n// two\nconst x = 1;', 0, mut ranges)
	assert ranges.len == 2
	assert ranges[0].kind == .multi_line_comment_trivia
	assert ranges[1].kind == .single_line_comment_trivia
}

fn test_wave13_swar_ident_dts_sizing_and_source_file_free() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// 1. SWAR identifier scanning across 8-byte boundaries, borrow edge cases (_^, $_, $%), spaces & Unicode
	swar_src := '        _ ^ $ _a1234567_Z9 $% longIdentifierOverSixteenChars_0123456789 foo_αβ ab\\u0063'
	mut sc := scanner.new_scanner(swar_src, .standard, .es_next, atoms)
	mut toks := []ast.SyntaxKind{}
	mut vals := []string{}
	for {
		tk := sc.scan()
		if tk == .end_of_file {
			break
		}
		toks << tk
		if tk == .identifier {
			vals << sc.token_value()
		}
	}
	sc.free()
	assert toks == [
		ast.SyntaxKind.identifier,
		ast.SyntaxKind.caret_token,
		ast.SyntaxKind.identifier,
		ast.SyntaxKind.identifier,
		ast.SyntaxKind.identifier,
		ast.SyntaxKind.percent_token,
		ast.SyntaxKind.identifier,
		ast.SyntaxKind.identifier,
		ast.SyntaxKind.identifier,
	]
	assert vals == [
		'_',
		'$',
		'_a1234567_Z9',
		'$',
		'longIdentifierOverSixteenChars_0123456789',
		'foo_αβ',
		'abc',
	]

	// 2. .d.ts declaration pre-sizing + tight freeze() trim + zero jsdoc_cache
	mut decl_lines := []string{cap: 64}
	for i in 0 .. 64 {
		decl_lines << '/** @param x${i} doc */\nexport declare function fn_${i}(x${i}: number): string;'
	}
	dts_src := decl_lines.join('\n')
	mut sf_dts := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'sample.d.ts'
		path:      '/sample.d.ts'
	}, dts_src, .ts, atoms, unsafe { nil })
	assert sf_dts.parse_diagnostics.len == 0
	assert sf_dts.is_declaration_file
	assert sf_dts.jsdoc_cache.len == 0
	assert sf_dts.tree.pool.words.cap <= dts_src.len
	sf_dts.free()
	// Idempotent free() check
	sf_dts.free()

	// 3. .js @typedef/@import reparse jsdoc_cache + SourceFileData.free() cleanup
	js_src := '/** @typedef {{ id: number }} User */\n/** @import { Dep } from "./dep" */\n// @ts-check\nexport const x = 1;\n'
	mut sf_js := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'reparse.js'
		path:      '/reparse.js'
	}, js_src, .js, atoms, unsafe { nil })
	assert sf_js.parse_diagnostics.len == 0
	assert sf_js.jsdoc_cache.len >= 3
	assert sf_js.comment_directives.len == 0
	sf_js.free()
	assert sf_js.jsdoc_cache.len == 0
	assert sf_js.line_starts.cap == 0
	assert sf_js.imports.cap == 0
	sf_js.free()
}

fn test_wave13b_optional_question_flag_and_text_len_cached() {
	src := '
interface OptIface {
	optProp?: number;
	reqProp: number;
	optMethod?(x?: boolean, y: string): void;
	reqMethod(z: number): void;
}
class OptClass {
	optField?: string;
	defField!: string;
	optClassMethod?(a?: number, b: number): void {}
	reqClassMethod(c: number): void {}
}
type OptTuple = [first?: string, second: number];
type OptMapped<T> = { [K in keyof T]?: T[K] };
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'opt.ts'
		path:      '/opt.ts'
	}, src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert sf.text_len_cached == u32(src.len)

	stmts := sf.statement_nodes()
	assert stmts.len == 4

	// Interface members
	iface_members := sf.tree.list_slice(sf.tree.get_list_field_row(stmts[0], &ast.slot_members))
	assert iface_members.len == 4
	assert sf.kind(iface_members[0]) == .property_signature
	assert (sf.tree.flags(iface_members[0]) & ast.nf_optional_question) != 0
	assert sf.kind(iface_members[1]) == .property_signature
	assert (sf.tree.flags(iface_members[1]) & ast.nf_optional_question) == 0
	assert sf.kind(iface_members[2]) == .method_signature
	assert (sf.tree.flags(iface_members[2]) & ast.nf_optional_question) != 0
	iface_m_params := sf.tree.list_slice(sf.tree.get_list_field_row(iface_members[2],
		&ast.slot_parameters))
	assert (sf.tree.flags(iface_m_params[0]) & ast.nf_optional_question) != 0
	assert (sf.tree.flags(iface_m_params[1]) & ast.nf_optional_question) == 0
	assert sf.kind(iface_members[3]) == .method_signature
	assert (sf.tree.flags(iface_members[3]) & ast.nf_optional_question) == 0

	// Class members
	cls_members := sf.tree.list_slice(sf.tree.get_list_field_row(stmts[1], &ast.slot_members))
	assert cls_members.len == 4
	assert sf.kind(cls_members[0]) == .property_declaration
	assert (sf.tree.flags(cls_members[0]) & ast.nf_optional_question) != 0
	assert sf.kind(cls_members[1]) == .property_declaration
	assert (sf.tree.flags(cls_members[1]) & ast.nf_optional_question) == 0 // `!` is not `?`
	assert sf.kind(cls_members[2]) == .method_declaration
	assert (sf.tree.flags(cls_members[2]) & ast.nf_optional_question) != 0
	cls_m_params := sf.tree.list_slice(sf.tree.get_list_field_row(cls_members[2],
		&ast.slot_parameters))
	assert (sf.tree.flags(cls_m_params[0]) & ast.nf_optional_question) != 0
	assert (sf.tree.flags(cls_m_params[1]) & ast.nf_optional_question) == 0
	assert sf.kind(cls_members[3]) == .method_declaration
	assert (sf.tree.flags(cls_members[3]) & ast.nf_optional_question) == 0

	// Named tuple members
	tuple_node := sf.tree.get_node_field_row(stmts[2], &ast.slot_type)
	tuple_elems := sf.tree.list_slice(sf.tree.get_list_field_row(tuple_node, &ast.slot_elements))
	assert tuple_elems.len == 2
	assert sf.kind(tuple_elems[0]) == .named_tuple_member
	assert (sf.tree.flags(tuple_elems[0]) & ast.nf_optional_question) != 0
	assert sf.kind(tuple_elems[1]) == .named_tuple_member
	assert (sf.tree.flags(tuple_elems[1]) & ast.nf_optional_question) == 0

	// Mapped type
	mapped_node := sf.tree.get_node_field_row(stmts[3], &ast.slot_type)
	assert sf.kind(mapped_node) == .mapped_type
	assert (sf.tree.flags(mapped_node) & ast.nf_optional_question) != 0
	sf.free()

	// JSON text_len_cached + fast integer scan
	json_src := '{"a": 0, "b": 42, "c": 123456}'
	mut sf_json := parser.parse_json_source_file(ast.SourceFileParseOptions{
		file_name: 'tsconfig.json'
		path:      '/tsconfig.json'
	}, json_src)
	assert sf_json.parse_diagnostics.len == 0
	assert sf_json.text_len_cached == u32(json_src.len)
	sf_json.free()
}

fn test_wave17_ambient_module_and_literal_free_no_double_free() {
	src := '
/// <amd-dependency path="dep" />
declare module "foo" {
	export const x: number;
}
declare module \'bar/baz\' {}
type T = "a\\nb" extends string ? 1 : 2;
const s = ("x\\ny");
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ambient.d.ts'
		path:      '/ambient.d.ts'
	}, src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert sf.ambient_module_names == ['foo', 'bar/baz']
	assert sf.amd_dependencies == ['dep']
	sf.free()
	sf.free()
}

fn test_wave39_parser_syntax_and_js_parity() {
	// 1. TS2657 for adjacent JSX elements / fragments in expression context
	mut sf_jsx_adj := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'adj.tsx'
		path:      'adj.tsx'
	}, 'const a = <div /><span />;\nconst b = <></><span />;\nconst c = <div attr=<span /><span /> />;\nconst d = +<div /><span />;\nconst e = <div><span /><span /></div>;\n',
		.tsx)
	adj_2657 := sf_jsx_adj.parse_diagnostics.filter(it.code == 2657)
	assert adj_2657.len == 3
	assert adj_2657[0].start == 10 // <div />...
	assert adj_2657[1].start == 37 // <></>...
	assert adj_2657[2].start == 62 // <div attr=<span /><span />... (tsc 7.1.2 mustBeUnary=true)
	sf_jsx_adj.free()

	// 2. JSX closing tag colon recovery emits TS1109 after TS1005 ',' at '>'
	mut sf_ns := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ns_close.tsx'
		path:      'ns_close.tsx'
	}, 'var tooManySeparators2 = <a:ele:ment></a:ele:ment>;', .tsx)
	assert sf_ns.parse_diagnostics.map(it.code) == [u32(1003), 1005, 1005, 1109]
	sf_ns.free()

	// 3. check_js_syntax populates js_diagnostics for TypeScript-only constructs in JS/JSX
	js_src := '
import type { Foo } from "./foo";
import { type Bar } from "./foo";
import x = require("./x");
export type { Foo };
export { type Bar };
export = 1;
type A = number;
interface I {}
enum E { X }
namespace N {}
class C implements I { private p?: number; m<T>(public z: T) {} }
function f(): void;
const v: number = 1;
const a = (v as any)! satisfies any;
class D extends Base<number> {}
/** @typedef {{ x: number }} ReparsedOk */
'
	mut sf_js := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'check.js'
		path:      'check.js'
	}, js_src, .js)
	js_codes := sf_js.js_diagnostics.map(it.code)
	assert 8002 in js_codes
	assert 8003 in js_codes
	assert 8004 in js_codes
	assert 8005 in js_codes
	assert 8006 in js_codes
	assert 8008 in js_codes
	assert 8009 in js_codes
	assert 8010 in js_codes
	assert 8011 in js_codes
	assert 8012 in js_codes
	assert 8013 in js_codes
	assert 8016 in js_codes
	assert 8017 in js_codes
	assert 8037 in js_codes
	sf_js.free()

	// Reparsed JSDoc in clean JS produces 0 js_diagnostics
	mut sf_js_ok := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'jsdoc_ok.js'
		path:      'jsdoc_ok.js'
	}, '/** @typedef {{ a: number }} T */\n/** @param {T} x */\nfunction f(x) { return x.a; }\n',
		.js)
	assert sf_js_ok.parse_diagnostics.len == 0
	assert sf_js_ok.js_diagnostics.len == 0
	sf_js_ok.free()

	// 4. Class missing '{' does not swallow following statements into class_members, and yield <lit> recovers cleanly
	mut sf_cls := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'cls_recover.ts'
		path:      'cls_recover.ts'
	}, 'class A .\npublic method1(val: number) {}\nconst f = () => { yield 0; };\n', .ts)
	assert sf_cls.parse_diagnostics.any(it.code == 1005)
	assert !sf_cls.parse_diagnostics.any(it.code == 1434)
	sf_cls.free()
}

fn test_wave40_parser_grammar_and_recovery() {
	// 1. Expression grammar checks: super, optional chain, new?., instantiation., exponentiation
	expr_src := '
class C extends B {
	m() {
		super<number>();
		super;
	}
}
const p1 = a?.#priv;
const p2 = a?.b.#priv;
const n1 = new Foo?.bar();
const i1 = fn<number>.toString;
const e1 = -x ** 2;
const e2 = (<number>x) ** 2;
const e3 = <number>x ** 2;
async function af(x: any) { return await x ** 2; }
const #bad = 1;
'
	mut sf_expr := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'expr_grammar.ts'
		path:      'expr_grammar.ts'
	}, expr_src, .ts)
	expr_codes := sf_expr.parse_diagnostics.map(it.code)
	assert 2754 in expr_codes
	assert 1034 in expr_codes
	assert 18030 in expr_codes
	assert 1209 in expr_codes
	assert 1477 in expr_codes
	assert 17006 in expr_codes
	assert 17007 in expr_codes
	assert 18029 in expr_codes
	sf_expr.free()

	// 2. Declaration keyword error reporting
	decl_src := '
let 1;
interface {}
interface class {}
namespace {}
namespace function {}
type if = number;
is string;
'
	mut sf_decl := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'decl_errs.ts'
		path:      'decl_errs.ts'
	}, decl_src, .ts)
	decl_codes := sf_decl.parse_diagnostics.map(it.code)
	assert 1440 in decl_codes
	assert 1438 in decl_codes
	assert 2427 in decl_codes
	assert 1437 in decl_codes
	assert 2819 in decl_codes
	assert 2457 in decl_codes
	assert 1228 in decl_codes
	sf_decl.free()

	// 3. Index signature vs computed property disambiguation
	idx_src := '
interface I {
	[]: any;
	[readonly k: string]: any;
	[k?: string]: any;
	[k?]: any;
	[cond ? a : b]: number;
}
'
	mut sf_idx := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'idx_sig.ts'
		path:      'idx_sig.ts'
	}, idx_src, .ts)
	idx_stmt := sf_idx.statement_nodes()[0]
	idx_members := sf_idx.tree.list_slice(sf_idx.tree.get_list_field_row(idx_stmt, &ast.slot_members))
	assert idx_members.len == 5
	assert sf_idx.kind(idx_members[0]) == .index_signature
	assert sf_idx.kind(idx_members[1]) == .index_signature
	assert sf_idx.kind(idx_members[2]) == .index_signature
	assert sf_idx.kind(idx_members[3]) == .index_signature
	assert sf_idx.kind(idx_members[4]) == .property_signature
	sf_idx.free()

	// 4. JSDoc bracketed hyphenated names & JS decorator placement checks
	js_src := '
/**
 * @typedef {Object} Props
 * @property {string} [data-test-name] attr
 * @param {Props} [props-like] param
 */
@dec function badFn() {}
export @dec default class D {}
@dec export @dec2 class E {}
'
	mut sf_js := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'js_dec.js'
		path:      'js_dec.js'
	}, js_src, .js)
	assert sf_js.parse_diagnostics.len == 0
	assert 1206 in sf_js.js_diagnostics.map(it.code)
	assert 8038 in sf_js.js_diagnostics.map(it.code)
	sf_js.free()

	// 5. Interface / enum missing '{' does not consume following top-level declarations
	mut sf_iface := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'iface_enum_rec.ts'
		path:      'iface_enum_rec.ts'
	}, 'interface A .\nconst x = 1;\nenum E .\nconst y = 2;\n', .ts)
	assert sf_iface.statement_nodes().len >= 4
	sf_iface.free()
}
