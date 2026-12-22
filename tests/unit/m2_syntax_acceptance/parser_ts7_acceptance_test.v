module m2_syntax_acceptance

import src.ast
import src.mem
import src.parser

fn parse_clean_ts(src string, file_name string, kind ast.ScriptKind) ast.SourceFileData {
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path: file_name
	}, src, kind)
	if sf.parse_diagnostics.len > 0 {
		for d in sf.parse_diagnostics {
			line, col := sf.line_map.line_and_utf8_column(int(d.start))
			eprintln('${file_name} (${line + 1}:${col + 1}) TS${d.code}: ${d.message}')
		}
	}
	assert sf.parse_diagnostics.len == 0
	assert sf.is_frozen()
	return sf
}

fn test_parser_classes_decorators_accessors_private_abstract_override_static_blocks() {
	src := '
@clsDec("arg")
export abstract class Widget<const out T> {
	@propDec
	accessor count: number = 0;

	#hidden: string;

	abstract render(): T;

	constructor(
		public readonly id: string,
		protected label?: string,
		private code: number = 1,
	) {
		this.#hidden = id;
	}

	override toString(): string {
		return this.#hidden;
	}

	static {
		Widget.init();
	}

	private static init(): void {}
}
'
	mut sf := parse_clean_ts(src, 'widget.ts', .ts)
	defer {
		sf.free()
	}

	stmts := sf.statement_nodes()
	assert stmts.len == 1
	cls_id := stmts[0]
	assert sf.kind(cls_id) == .class_declaration

	cls_mods := sf.tree.modifier_flags_of(cls_id)
	assert (cls_mods & ast.mf_export) != 0
	assert (cls_mods & ast.mf_abstract) != 0
	assert (cls_mods & ast.mf_decorator) != 0

	cls := sf.tree.as_class_decl(cls_id)
	assert sf.as_identifier(cls.name).text == 'Widget'
	assert sf.tree.list_len(cls.type_parameters) == 1
	tp := sf.tree.list_at(cls.type_parameters, 0)
	tp_mods := sf.tree.modifier_flags_of(tp)
	assert (tp_mods & ast.mf_const) != 0
	assert (tp_mods & ast.mf_out) != 0

	members := sf.tree.list_slice(cls.members)
	assert members.len == 7
	// Member 0: @propDec accessor count
	assert sf.kind(members[0]) == .property_declaration
	m0_mods := sf.tree.modifier_flags_of(members[0])
	assert (m0_mods & ast.mf_accessor) != 0
	assert (m0_mods & ast.mf_decorator) != 0
	// Member 1: #hidden
	m1 := sf.tree.as_property_decl(members[1])
	assert sf.kind(m1.name) == .private_identifier
	assert sf.text_of(m1.name) == '#hidden'
	// Member 2: abstract render()
	assert sf.kind(members[2]) == .method_declaration
	assert (sf.tree.modifier_flags_of(members[2]) & ast.mf_abstract) != 0
	// Member 3: constructor with 3 parameter properties
	assert sf.kind(members[3]) == .constructor
	ctor_params := sf.tree.list_slice(sf.tree.parameters_of(members[3]))
	assert ctor_params.len == 3
	assert (sf.tree.modifier_flags_of(ctor_params[0]) & (ast.mf_public | ast.mf_readonly)) == (ast.mf_public | ast.mf_readonly)
	assert (sf.tree.modifier_flags_of(ctor_params[1]) & ast.mf_protected) != 0
	assert (sf.tree.modifier_flags_of(ctor_params[2]) & ast.mf_private) != 0
	// Member 4: override toString()
	assert (sf.tree.modifier_flags_of(members[4]) & ast.mf_override) != 0
	// Member 5: static { ... }
	assert sf.kind(members[5]) == .class_static_block_declaration
	// Member 6: private static init()
	assert (sf.tree.modifier_flags_of(members[6]) & (ast.mf_private | ast.mf_static)) == (ast.mf_private | ast.mf_static)
}

fn test_parser_advanced_types_variance_predicates_and_tuples() {
	src := '
type InferExt<T> = T extends Promise<infer U extends string | number> ? U : never;
type MappedRemap<T> = { +readonly [K in keyof T as `prefix_\${Extract<K, string>}`]-?: T[K] };
type MappedAddOpt<T> = { -readonly [K in keyof T]+?: T[K] };
type Tpl = `v_\${number}_\${"a" | "b"}`;
type Box<in I, out O, in out IO, const C> = (x: I) => [O, IO, C];
type Pair = [first: string, second?: number, ...tail: boolean[]];
function assertNonNull<T>(val: T | null | undefined): asserts val is T {
	if (val == null) throw new Error("null");
}
function isString(x: unknown): x is string {
	return typeof x === "string";
}
'
	mut sf := parse_clean_ts(src, 'adv_types.ts', .ts)
	defer {
		sf.free()
	}

	stmts := sf.statement_nodes()
	assert stmts.len == 8
	assert sf.kind(stmts[0]) == .type_alias_declaration
	assert sf.kind(stmts[1]) == .type_alias_declaration
	assert sf.kind(stmts[2]) == .type_alias_declaration
	assert sf.kind(stmts[3]) == .type_alias_declaration
	assert sf.kind(stmts[4]) == .type_alias_declaration
	assert sf.kind(stmts[5]) == .type_alias_declaration
	assert sf.kind(stmts[6]) == .function_declaration
	assert sf.kind(stmts[7]) == .function_declaration

	// Verify variance modifiers in, out, in out, const on Box<...>
	box := sf.tree.as_type_alias_decl(stmts[4])
	tps := sf.tree.list_slice(box.type_parameters)
	assert tps.len == 4
	assert (sf.tree.modifier_flags_of(tps[0]) & ast.mf_in) != 0
	assert (sf.tree.modifier_flags_of(tps[1]) & ast.mf_out) != 0
	assert (sf.tree.modifier_flags_of(tps[2]) & (ast.mf_in | ast.mf_out)) == (ast.mf_in | ast.mf_out)
	assert (sf.tree.modifier_flags_of(tps[3]) & ast.mf_const) != 0

	// Verify mapped types, conditional type, template literal type, tuple type
	assert sf.kind(sf.tree.as_type_alias_decl(stmts[0]).type_node) == .conditional_type
	assert sf.kind(sf.tree.as_type_alias_decl(stmts[1]).type_node) == .mapped_type
	assert sf.kind(sf.tree.as_type_alias_decl(stmts[2]).type_node) == .mapped_type
	assert sf.kind(sf.tree.as_type_alias_decl(stmts[3]).type_node) == .template_literal_type
	assert sf.kind(sf.tree.as_type_alias_decl(stmts[5]).type_node) == .tuple_type

	// Verify type predicates
	fn6 := sf.as_function_decl(stmts[6])
	assert sf.kind(fn6.return_type) == .type_predicate
	fn7 := sf.as_function_decl(stmts[7])
	assert sf.kind(fn7.return_type) == .type_predicate
}

fn test_parser_modules_using_satisfies_optional_chaining_and_tsx() {
	src := '
import type { A } from "./a";
import defer * as nsDefer from "./defer";
import source modSrc from "./mod.wasm";
import pkg from "./data.json" with { type: "json" };
export type * as TypesNS from "./types";

async function run(obj: { fn?: (x: number) => { arr?: number[] } } | null) {
	using d1 = open();
	await using d2 = openAsync();
	const cfg = { host: "localhost", port: 8080 } satisfies Record<string, string | number>;
	const val = obj?.fn?.(1)?.arr?.[0]!;
	const id = <T,>(x: T): T => x;
	return <Panel title="ok">{id(val)}<Badge count={cfg.port} /></Panel>;
}
'
	mut sf := parse_clean_ts(src, 'app.tsx', .tsx)
	defer {
		sf.free()
	}

	assert sf.imports.len == 5
	stmts := sf.statement_nodes()
	assert stmts.len == 6

	// import type
	c0 := sf.tree.as_import_clause(sf.tree.as_import_decl(stmts[0]).import_clause)
	assert c0.phase_modifier == .type_keyword
	// import defer
	c1 := sf.tree.as_import_clause(sf.tree.as_import_decl(stmts[1]).import_clause)
	assert c1.phase_modifier == .defer_keyword
	// import source
	c2 := sf.tree.as_import_clause(sf.tree.as_import_decl(stmts[2]).import_clause)
	assert c2.phase_modifier == .identifier
	assert sf.as_identifier(c2.name).text == 'modSrc'
	// import ... with { type: "json" }
	imp3 := sf.tree.as_import_decl(stmts[3])
	assert imp3.attributes != mem.nil_node_id
	assert sf.kind(imp3.attributes) == .import_attributes
	// export type * as TypesNS
	exp4 := sf.tree.as_export_decl(stmts[4])
	assert exp4.is_type_only
	assert sf.kind(exp4.export_clause) == .namespace_export

	// Inside run(): using, await using, satisfies, optional chaining + !, TSX generic arrow, JSX element
	fn_run := sf.as_function_decl(stmts[5])
	body_stmts := sf.tree.list_slice(sf.tree.statements_of(fn_run.body))
	assert body_stmts.len == 6
	assert sf.kind(body_stmts[0]) == .variable_statement
	assert sf.kind(body_stmts[1]) == .variable_statement
	// satisfies expression
	v2_decl := sf.tree.list_at(sf.tree.as_variable_decl_list(sf.tree.get_node_field(body_stmts[2],
		ast.slot_declaration_list[..])).declarations, 0)
	assert sf.kind(sf.tree.as_variable_decl(v2_decl).initializer) == .satisfies_expression
	// non-null expression wrapping optional element access
	v3_decl := sf.tree.list_at(sf.tree.as_variable_decl_list(sf.tree.get_node_field(body_stmts[3],
		ast.slot_declaration_list[..])).declarations, 0)
	non_null := sf.tree.as_variable_decl(v3_decl).initializer
	assert sf.kind(non_null) == .non_null_expression
	opt_elem := sf.tree.expression_of(non_null)
	assert sf.kind(opt_elem) == .element_access_expression
	assert (sf.tree.flags(opt_elem) & ast.nf_optional_chain) != 0
	// TSX generic arrow <T,>(x: T): T => x
	v4_decl := sf.tree.list_at(sf.tree.as_variable_decl_list(sf.tree.get_node_field(body_stmts[4],
		ast.slot_declaration_list[..])).declarations, 0)
	arrow := sf.tree.as_variable_decl(v4_decl).initializer
	assert sf.kind(arrow) == .arrow_function
	assert sf.tree.list_len(sf.tree.as_arrow_function(arrow).type_parameters) == 1
	// JSX element return
	ret_expr := sf.tree.expression_of(body_stmts[5])
	assert sf.kind(ret_expr) == .jsx_element
}

fn test_parser_error_recovery() {
	bad_cases := [
		'class Broken { ;;; abstract @@@ get () { return } }',
		'type Broken<T extends > = T extends infer ? : ;',
		'import { a, , b } from ;',
		'const x = a?.?.b satisfies ;',
		'const jsx = <div a={><span></div>;',
	]
	for i, src in bad_cases {
		mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
			file_name: 'err_${i}.tsx'
			path: 'err_${i}.tsx'
		}, src, .tsx)
		assert sf.is_frozen()
		assert sf.parse_diagnostics.len > 0
		assert sf.root != mem.nil_node_id
		sf.free()
	}
}
