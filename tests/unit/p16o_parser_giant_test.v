module main

import src.ast
import src.mem
import src.parser

fn parse_giant_case(src string, file_name string) ast.SourceFileData {
	return parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path:      file_name
	}, src, .ts)
}

fn diag_line_col_len_codes(sf &ast.SourceFileData) []string {
	mut out := []string{cap: sf.parse_diagnostics.len}
	for d in sf.parse_diagnostics {
		line, col := sf.line_map.line_and_utf8_column(int(d.start))
		out << '${line + 1}:${col + 1}:${d.length}:${d.code}'
	}
	return out
}

fn test_p16o_index_signature_ts1096() {
	src := 'interface I {
    []: any;
    readonly []: any;
    [p];
    [p1: string];
    [p2: string, p3: number];
    [a: string, b?: string];
    [c: string, ...d: any[]];
    [e: string, ];
    [f: string, g: number, h: symbol, i: any, j: any]: any;
}
class C {
    [k1: string, k2: number]: any;
}
'
	mut sf := parse_giant_case(src, 'idx1096.ts')
	defer {
		sf.free()
	}
	assert diag_line_col_len_codes(sf) == [
		'2:5:8:1096',
		'3:5:17:1096',
		'6:6:2:1096',
		'7:6:1:1096',
		'8:6:1:1096',
		'10:6:1:1096',
		'13:6:2:1096',
	]
	// Grammar error TS1096 must not poison syntactically valid index signatures with nf_this_node_has_error
	iface := sf.statement_nodes()[0]
	members := sf.tree.list_slice(sf.tree.get_list_field_row(iface, &ast.slot_members))
	assert members.len == 9
	for idx, m in members {
		// `[p];` is a computed property signature, matching TypeScript
		expected_kind := if idx == 2 {
			ast.SyntaxKind.property_signature
		} else {
			ast.SyntaxKind.index_signature
		}
		assert sf.kind(m) == expected_kind
		assert (sf.tree.flags(m) & ast.nf_this_node_has_error) == 0
	}
	// Unclosed index signature emits diagnostics without spurious TS1096
	mut sf_unclosed := parse_giant_case('interface U {\n    [\n', 'unclosed.ts')
	defer {
		sf_unclosed.free()
	}
	assert sf_unclosed.parse_diagnostics.len > 0
	assert sf_unclosed.parse_diagnostics.all(it.code != 1096)
	// Unclosed multi-parameter index signature emits TS1005 without spurious TS1096
	mut sf_unclosed_multi := parse_giant_case('interface U2 {\n    [a: string, b: number\n',
		'unclosed_multi.ts')
	defer {
		sf_unclosed_multi.free()
	}
	assert sf_unclosed_multi.parse_diagnostics.all(it.code != 1096)
	assert sf_unclosed_multi.parse_diagnostics.any(it.code == 1005)
	// Missing closing bracket between parameters emits TS1005 without spurious TS1096
	mut sf_missing_close := parse_giant_case('interface M {\n    [a: string b: number]: any;\n}\n',
		'missing_close.ts')
	defer {
		sf_missing_close.free()
	}
	assert sf_missing_close.parse_diagnostics.all(it.code != 1096)
	assert sf_missing_close.parse_diagnostics.any(it.code == 1005)
}

fn test_p16o_bodyless_accessor_recovery_preserves_all_members() {
	src := 'class C {
    constructor () { }
    public pV;
    private rV;
    public pF() { }
    private rF() { }
    public pgF() { }
    public get pgF()
    public psF(param:any) { }
    public set psF(param:any)
    private rgF() { }
    private get rgF()
    private rsF(param:any) { }
    private set rsF(param:any)
    static tV;
    static tF() { }
    static tsF(param:any) { }
    static set tsF(param:any)
    static tgF() { }
    static get tgF()
}
declare class eaC {
    public pgF() { }
    public get pgF()
    public set psF(param:any)
}
'
	mut sf := parse_giant_case(src, 'giant_acc.ts')
	defer {
		sf.free()
	}
	stmts := sf.statement_nodes()
	assert stmts.len == 2
	cls := stmts[0]
	members := sf.tree.list_slice(sf.tree.get_list_field_row(cls, &ast.slot_members))
	assert members.len == 19
	mut kinds := []ast.SyntaxKind{cap: members.len}
	mut names := []string{cap: members.len}
	for m in members {
		kinds << sf.kind(m)
		nm := sf.tree.name_of(m)
		names << if nm != mem.nil_node_id { sf.tree.identifier_text(nm) } else { '' }
	}
	assert kinds == [
		ast.SyntaxKind.constructor,
		.property_declaration,
		.property_declaration,
		.method_declaration,
		.method_declaration,
		.method_declaration,
		.get_accessor,
		.method_declaration,
		.set_accessor,
		.method_declaration,
		.get_accessor,
		.method_declaration,
		.set_accessor,
		.property_declaration,
		.method_declaration,
		.method_declaration,
		.set_accessor,
		.method_declaration,
		.get_accessor,
	]
	assert names == [
		'',
		'pV',
		'rV',
		'pF',
		'rF',
		'pgF',
		'pgF',
		'psF',
		'psF',
		'rgF',
		'rgF',
		'rsF',
		'rsF',
		'tV',
		'tF',
		'tsF',
		'tsF',
		'tgF',
		'tgF',
	]
	// All 6 bodyless accessors in non-ambient class emit TS1005; declare class eaC emits none
	assert sf.parse_diagnostics.len == 6
	assert sf.parse_diagnostics.all(it.code == 1005)
	// declare class eaC retains all 3 members
	ea_cls := stmts[1]
	ea_members := sf.tree.list_slice(sf.tree.get_list_field_row(ea_cls, &ast.slot_members))
	assert ea_members.len == 3
}

fn test_p16o_type_context_ts1183() {
	src := 'interface I {
    get x() { return 1; }
    set y(v: number) {}
    m() { return 2; }
    (): number { return 3; }
    new () { }
}
type T = {
    get a() { return 1; }
    set b(v: number) {}
};
'
	mut sf := parse_giant_case(src, 'type_1183.ts')
	defer {
		sf.free()
	}
	assert diag_line_col_len_codes(sf) == [
		'2:13:1:1183',
		'3:22:1:1183',
		'4:9:1:1183',
		'5:16:1:1183',
		'6:12:1:1183',
		'9:13:1:1183',
		'10:22:1:1183',
	]
}
