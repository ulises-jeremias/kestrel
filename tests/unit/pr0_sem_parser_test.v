module main

import src.ast
import src.parser

fn parse_with_kind(src string, file_name string, kind ast.ScriptKind) ast.SourceFileData {
	return parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path:      file_name
	}, src, kind)
}

fn diag_codes(sf &ast.SourceFileData) []u32 {
	mut out := []u32{cap: sf.parse_diagnostics.len}
	for d in sf.parse_diagnostics {
		out << d.code
	}
	return out
}

fn diag_line_col_codes(sf &ast.SourceFileData) []string {
	mut out := []string{cap: sf.parse_diagnostics.len}
	for d in sf.parse_diagnostics {
		line, col := sf.line_map.line_and_utf8_column(int(d.start))
		out << '${line + 1}:${col + 1}:${d.code}'
	}
	return out
}

fn test_pr0_jsx_attribute_initializer_multiple_elements_recovery() {
	src := 'const a = <div attr=<span /><span /> />;\n'
	mut sf := parse_with_kind(src, 'attr_multi.tsx', .tsx)
	defer {
		sf.free()
	}
	assert diag_line_col_codes(sf) == [
		'1:29:1003',
		'1:11:2657',
		'1:39:1109',
		'1:40:1109',
	]
}

fn test_pr0_jsx_attribute_missing_initializer_and_spread_error() {
	src1 := 'const x = <div foo= ></div>;\n'
	mut sf1 := parse_with_kind(src1, 'attr_missing.tsx', .tsx)
	defer {
		sf1.free()
	}
	assert diag_line_col_codes(sf1) == ['1:21:1145']

	src2 := 'const x = <X a={...a} />;\n'
	mut sf2 := parse_with_kind(src2, 'attr_spread.tsx', .tsx)
	defer {
		sf2.free()
	}
	assert diag_codes(sf2) == [u32(1109), 1003, 1161]
}

fn test_pr0_jsx_mismatched_and_unclosed_tags_and_fragments() {
	// Nested unclosed <span> inside <div> restructures <span> and attaches </div> to <div>
	src1 := 'let x1 = <div><span></div>;\n'
	mut sf1 := parse_with_kind(src1, 'jsx_restructure.tsx', .tsx)
	defer {
		sf1.free()
	}
	assert diag_line_col_codes(sf1) == ['1:16:17008']

	// Direct mismatch emits TS17002 on closing tag
	src2 := 'let x2 = <div></span>;\n'
	mut sf2 := parse_with_kind(src2, 'jsx_mismatch.tsx', .tsx)
	defer {
		sf2.free()
	}
	assert diag_line_col_codes(sf2) == ['1:17:17002']

	// Unclosed fragment emits TS17014
	src3 := 'const c = <><div></>;\n'
	mut sf3 := parse_with_kind(src3, 'jsx_frag_eof.tsx', .tsx)
	defer {
		sf3.free()
	}
	assert diag_codes(sf3) == [u32(1003), 17014, 1005]

	// Private identifier in JSX tag name emits TS1003
	src4 := 'const d = <a.#b />;\n'
	mut sf4 := parse_with_kind(src4, 'jsx_priv.tsx', .tsx)
	defer {
		sf4.free()
	}
	assert diag_codes(sf4) == [u32(1003)]
}

fn test_pr0_decorator_and_list_recovery() {
	src := 'const o = { @d a: 1 };\n'
	mut sf := parse_with_kind(src, 'dec_rec.ts', .ts)
	defer {
		sf.free()
	}
	assert diag_line_col_codes(sf) == [
		'1:13:1136',
		'1:15:1146',
		'1:21:1128',
	]

	src_await := 'async function f() { @await class C {} }\n'
	mut sf_await := parse_with_kind(src_await, 'dec_await.ts', .ts)
	defer {
		sf_await.free()
	}
	assert diag_codes(sf_await) == [u32(1109)]

	src_tp := 'function f<T(a: number) {}\nfoo(a, ; const y = 1;\n'
	mut sf_tp := parse_with_kind(src_tp, 'list_rec.ts', .ts)
	defer {
		sf_tp.free()
	}
	assert diag_codes(sf_tp) == [u32(1005), 1005]
}

fn test_pr0_non_nullable_jsdoc_type_syntax_parses_cleanly() {
	src := '
function f1(a: string): a is string! { return true; }
function f2(a: string): a is !string { return true; }
function f7(): string! { return ""; }
function f8(): !string { return ""; }
const a = 1 as any!;
const c = 1 as !any;
type T = [string?, number];
'
	mut sf := parse_with_kind(src, 'non_nullable.ts', .ts)
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.len == 0
}

fn test_pr0_ambiguous_arrow_lookahead_in_const_initializers() {
	src := '
const actionViewItemProvider = <IActionViewItemProvider>(action => {});
const byokProxyService: IByokLmProxyService = {
	_serviceBrand: undefined,
	start: async () => ({ baseUrl: "http://127.0.0.1:1", providerBaseUrl: vendor => vendor, dispose: () => {} }),
} as IByokLmProxyService;
const sources = ["first", "second"].map((id): IProvider => ({
	id,
	query: async options => ({ items: [options], total: 1 }),
}));
const condExpr = (cond ? a : b);
const asyncCallWithObj = async({ k: 1, cb: v => v });
'
	mut sf := parse_with_kind(src, 'vscode_arrow_lookahead.ts', .ts)
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.len == 0, 'unexpected parse diagnostics: ${diag_line_col_codes(sf)}'
}
