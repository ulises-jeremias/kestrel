module main

import src.ast
import src.mem
import src.parser

fn parse_with_atoms(src string, name string, kind ast.ScriptKind, atoms &mem.AtomTable) ast.SourceFileData {
	return parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      name
	}, src, kind, atoms, unsafe { nil })
}

fn stmt_var_init(sf &ast.SourceFileData, stmt_idx int) mem.NodeId {
	stmts := sf.statement_nodes()
	st := stmts[stmt_idx]
	assert sf.kind(st) == .variable_statement
	decl_list := sf.tree.get_node_field_row(st, &ast.slot_declaration_list)
	decls := sf.tree.get_list_field_row(decl_list, &ast.slot_declarations)
	d0 := sf.tree.list_at(decls, 0)
	return sf.tree.get_node_field_row(d0, &ast.slot_initializer)
}

fn test_p20g_arguments_atom_preseeded_and_unpreseeded() {
	src_with := 'function f() { return arguments[0]; }'
	src_without := 'function g(x: number) { return x + 1; }'

	mut unpre := mem.new_atom_table()
	defer {
		unpre.free()
	}
	mut sf1 := parse_with_atoms(src_with, 'a.ts', .ts, unpre)
	assert sf1.parse_diagnostics.len == 0
	assert sf1.has_arguments_identifier
	sf1.free()

	mut sf2 := parse_with_atoms(src_without, 'b.ts', .ts, unpre)
	assert sf2.parse_diagnostics.len == 0
	assert !sf2.has_arguments_identifier
	sf2.free()

	// Fresh unpreseeded table where 'arguments' appears as the very first token
	mut unpre2 := mem.new_atom_table()
	defer {
		unpre2.free()
	}
	mut sf3 := parse_with_atoms('arguments;', 'c.ts', .ts, unpre2)
	assert sf3.parse_diagnostics.len == 0
	assert sf3.has_arguments_identifier
	sf3.free()

	// Preseeded AtomTable path
	mut pre := mem.new_preseeded_atom_table()
	defer {
		pre.free()
	}
	mut sf4 := parse_with_atoms(src_with, 'd.ts', .ts, pre)
	assert sf4.parse_diagnostics.len == 0
	assert sf4.has_arguments_identifier
	sf4.free()

	mut sf5 := parse_with_atoms(src_without, 'e.ts', .ts, pre)
	assert sf5.parse_diagnostics.len == 0
	assert !sf5.has_arguments_identifier
	sf5.free()
}

fn test_p20g_literal_token_value_take_no_uaf_no_double_free() {
	src := '
const s_esc = "a\\nb\\t\\"\\u0041";
const s_uni = \'x\\u{1F600}y\';
const s_plain = "hello";
const s_empty = "";
const n_int = 42;
const n_zero = 0;
const n_sep = 1_000_000;
const n_hex = 0x1_a;
const n_bin = 0b10_10;
const n_oct = 0o7_7;
const n_sci = 1.5e-2;
const b_dec = 42n;
const b_hex = 0xffn;
const t_plain = `plain`;
const t_esc = `line1\\nline2`;
const t_expr = `h\\n\${s_esc}m\\t\${n_hex}z\\n`;
const r_plain = /abc/gi;
const r_eq = /=foo/i;
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'lits.ts'
		path:      '/lits.ts'
	}, src, .ts)
	assert sf.parse_diagnostics.len == 0

	assert sf.tree.literal_text(stmt_var_init(&sf, 0)) == 'a\nb\t"A'
	assert sf.tree.literal_text(stmt_var_init(&sf, 1)) == 'x\xf0\x9f\x98\x80y'
	assert sf.tree.literal_text(stmt_var_init(&sf, 2)) == 'hello'
	assert sf.tree.literal_text(stmt_var_init(&sf, 3)) == ''
	assert sf.tree.literal_text(stmt_var_init(&sf, 4)) == '42'
	assert sf.tree.literal_text(stmt_var_init(&sf, 5)) == '0'
	assert sf.tree.literal_text(stmt_var_init(&sf, 6)) == '1000000'
	assert sf.tree.literal_text(stmt_var_init(&sf, 7)) == '26'
	assert sf.tree.literal_text(stmt_var_init(&sf, 8)) == '10'
	assert sf.tree.literal_text(stmt_var_init(&sf, 9)) == '63'
	assert sf.tree.literal_text(stmt_var_init(&sf, 10)) == '1.5e-2'
	assert sf.tree.literal_text(stmt_var_init(&sf, 11)) == '42n'
	assert sf.tree.literal_text(stmt_var_init(&sf, 12)) == '0xffn'
	assert sf.tree.literal_text(stmt_var_init(&sf, 13)) == 'plain'
	assert sf.tree.literal_text(stmt_var_init(&sf, 14)) == 'line1\nline2'

	texpr := stmt_var_init(&sf, 15)
	assert sf.kind(texpr) == .template_expression
	head := sf.tree.get_node_field_row(texpr, &ast.slot_head)
	assert sf.tree.literal_text(head) == 'h\n'
	spans := sf.tree.get_list_field_row(texpr, &ast.slot_template_spans)
	assert sf.tree.list_len(spans) == 2
	sp0 := sf.tree.list_at(spans, 0)
	sp1 := sf.tree.list_at(spans, 1)
	assert sf.tree.literal_text(sf.tree.get_node_field_row(sp0, &ast.slot_literal)) == 'm\t'
	assert sf.tree.literal_text(sf.tree.get_node_field_row(sp1, &ast.slot_literal)) == 'z\n'

	r1 := stmt_var_init(&sf, 16)
	r2 := stmt_var_init(&sf, 17)
	assert sf.kind(r1) == .regular_expression_literal
	assert sf.tree.literal_text(r1) == '/abc/gi'
	assert sf.kind(r2) == .regular_expression_literal
	assert sf.tree.literal_text(r2) == '/=foo/i'

	// Re-verify earlier escaped literals remain intact after subsequent token_value writes.
	assert sf.tree.literal_text(stmt_var_init(&sf, 0)) == 'a\nb\t"A'
	assert sf.tree.literal_text(stmt_var_init(&sf, 1)) == 'x\xf0\x9f\x98\x80y'

	// Double free safety
	sf.free()
	sf.free()
}

fn test_p20g_primary_expression_cold_and_hot_arms() {
	src := '
const id = foo;
const ctx = from + as + of + type + get + set;
const kws = [this, null, true, false];
const paren = ("a\\nb");
const arr = [1, , ...kws];
const obj = { a: 1, id, ...{ b: 2 } };
const fnExpr = function() { return 1; };
const asyncFn = async function() { return 2; };
const asyncId = async;
async
function declAfterAsync() { return 3; }
const clsExpr = class Foo { x = 1; };
const decCls = @dec class Bar {};
const decClsCall = @dec(1, "x\\ny") class Baz {};
class Priv { #x = 1; m() { return #x in this; } }
const re1 = /foo[/]bar/gim;
const re2 = /=bar/u;
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'arms.ts'
		path:      '/arms.ts'
	}, src, .ts)
	assert sf.parse_diagnostics.len == 0

	assert sf.kind(stmt_var_init(&sf, 0)) == .identifier
	assert sf.kind(stmt_var_init(&sf, 3)) == .parenthesized_expression
	assert sf.kind(stmt_var_init(&sf, 4)) == .array_literal_expression
	assert sf.kind(stmt_var_init(&sf, 5)) == .object_literal_expression
	assert sf.kind(stmt_var_init(&sf, 6)) == .function_expression
	assert sf.kind(stmt_var_init(&sf, 7)) == .function_expression
	assert sf.kind(stmt_var_init(&sf, 8)) == .identifier
	stmts := sf.statement_nodes()
	assert sf.kind(stmts[9]) == .expression_statement
	assert sf.kind(stmts[10]) == .function_declaration
	assert sf.kind(stmt_var_init(&sf, 11)) == .class_expression
	assert sf.kind(stmt_var_init(&sf, 12)) == .class_expression
	assert sf.kind(stmt_var_init(&sf, 13)) == .class_expression
	assert sf.kind(stmts[14]) == .class_declaration
	assert sf.kind(stmt_var_init(&sf, 15)) == .regular_expression_literal
	assert sf.kind(stmt_var_init(&sf, 16)) == .regular_expression_literal

	// Speculative lookahead over escaped literals + missing expression fallback
	mut sf_err := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'err.ts'
		path:      '/err.ts'
	}, 'const a = ("x\\ny" as const); const b = ; const c = (1_000) => 1_000;', .ts)
	mut saw_1109 := false
	for d in sf_err.parse_diagnostics {
		if d.code == 1109 {
			saw_1109 = true
		}
	}
	assert saw_1109
	sf_err.free()

	sf.free()
}

fn test_p20g_speculative_lookahead_and_stress_loop() {
	src := '
const f1 = (x = "esc\\nval", y = 0x1_f, z = 1_234n) => [x, y, z];
const f2 = ("a\\tb", 0b10_01);
const f3 = `\\u{notvalid}`;
const f4 = /unterminated
'
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	for _ in 0 .. 128 {
		mut sf := parse_with_atoms(src, 'stress.ts', .ts, atoms)
		// f2 is a parenthesized comma expression; verify escaped string survived lookahead.
		f2 := stmt_var_init(&sf, 1)
		assert sf.kind(f2) == .parenthesized_expression
		bin := sf.tree.get_node_field_row(f2, &ast.slot_expression)
		lhs := sf.tree.get_node_field_row(bin, &ast.slot_left)
		rhs := sf.tree.get_node_field_row(bin, &ast.slot_right)
		assert sf.tree.literal_text(lhs) == 'a\tb'
		assert sf.tree.literal_text(rhs) == '9'
		sf.free()
	}
}
