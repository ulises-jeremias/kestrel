module m4_checker_acceptance

import src.ast
import src.binder
import src.checker
import src.emit
import src.mem
import src.module as tsmod
import src.parser

fn jsx_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
		jsx:    .react
	}
}

fn test_jsx_intrinsic_sfc_class_components_and_fragments() {
	opts := jsx_strict_opts()
	atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'components.tsx'
		path:      'components.tsx'
	}, '
declare namespace JSX {
	interface Element {}
	interface IntrinsicElements {
		div: { id?: string; className?: string; children?: any };
		span: { title: string; children?: any };
	}
}

interface CardProps { title: string; count: number }
function Card(p: CardProps) {
	return <div id={p.title}>{p.count}</div>;
}

function Box<T>(p: { value: T }) {
	return <div>{p.value}</div>;
}

class Panel {
	props: { heading: string };
	constructor(props: { heading: string }) {
		this.props = props;
	}
	render() {
		return <span title={this.props.heading} />;
	}
}

const okDiv = <div id="main">hello</div>;
const okSfc = <Card title="Hi" count={2} />;
const okGenericSfc = <Box<number> value={42} />;
const okClass = <Panel heading="Dashboard" />;
const okFrag = <><div /><span title="t" /></>;

// Errors:
const missingIntrinsicProp = <span />;
const unknownIntrinsic = <nope />;
const missingSfcProp = <Card title="OnlyTitle" />;
const missingClassProp = <Panel />;
const NotAComponent = 123;
const badTag = <NotAComponent />;
', .tsx, atoms, unsafe { nil })
	sf.file_id = 1
	mut bf := binder.bind_source_file(&sf, opts)
	res := checker.check_program([&sf], [&bf], opts, map[u64]mem.FileId{}, unsafe { nil })

	mut codes := []u32{}
	for d in res.diagnostics {
		codes << d.code
	}
	// missingIntrinsicProp (2741), unknownIntrinsic (2339), missingSfcProp (2741), missingClassProp (2741), badTag (2604)
	assert res.diagnostics.len == 5
	assert 2741 in codes
	assert 2339 in codes
	assert 2604 in codes

	bf.free()
	sf.free()
	atoms.free()
}

fn test_checker_emit_resolver_drives_dts_and_const_enum_inlining() {
	mut opts := tsmod.CompilerOptions{
		strict:      .ts_true
		target:      .es2022
		module:      .esnext
		declaration: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/pkg/api.ts'
		path:      '/pkg/api.ts'
	}, '
const enum Direction {
	Up = 1,
	Down = 2,
}
const enum Tag {
	Alpha = "alpha",
}

export interface Point { x: number; y: number }
export const origin = { x: 0, y: 0 };
export const count = 42;
export const move = Direction.Up;
export const tag = Tag.Alpha;

export function sum(a: number, b?: number): number;
export function sum(a: number, b = 0): number {
	return a + b + Direction.Down;
}
', .ts, atoms, unsafe { nil })
	sf.file_id = 1
	mut bf := binder.bind_source_file(&sf, opts)
	env := checker.build_program_env([&sf], [&bf], opts, map[u64]mem.FileId{})
	mut rels := [5]checker.RelationCache{}
	mut c := checker.new_checker(env, unsafe { nil }, rels, unsafe { nil }, .single_threaded,
		false, 0, unsafe { nil })
	// Verify full check passes cleanly (including Direction.Up / Tag.Alpha / Direction.Down)
	check_diags := c.check_source_file(0)
	assert check_diags.len == 0
	er := checker.new_checker_emit_resolver(c, 1)

	emit_res := emit.emit_file(&sf, &opts, emit.EmitResolver(er), .all, '')
	assert !emit_res.emit_skipped
	mut js_text := ''
	mut dts_text := ''
	for ef in emit_res.emitted_files {
		if ef.file_name.ends_with('.d.ts') {
			dts_text = ef.text
		} else if ef.file_name.ends_with('.js') {
			js_text = ef.text
		}
	}
	assert js_text.len > 0
	assert dts_text.len > 0

	// Const enums are erased and their usages are inlined to literal constants in JS output
	assert !js_text.contains('const enum Direction')
	assert js_text.contains('export const count = 42;')
	assert js_text.contains('export const move = 1;')
	assert js_text.contains('export const tag = "alpha";')
	assert js_text.contains('a + b + 2')
	assert dts_text.contains('export interface Point')
	assert dts_text.contains('export declare const origin:')
	assert dts_text.contains('export declare const count: 42;')
	assert dts_text.contains('export declare function sum(')

	// Direct CheckerEmitResolver checks including const enum value & member resolution
	stmts := sf.statement_nodes()
	// stmts: [0]=Direction, [1]=Tag, [2]=Point, [3]=origin, [4]=count, [5]=move, [6]=tag, [7]=sum overload, [8]=sum impl
	assert er.is_declaration_visible(stmts[2])
	assert !er.is_declaration_visible(stmts[0])
	assert er.is_implementation_of_overload(stmts[8])
	assert !er.is_implementation_of_overload(stmts[7])
	origin_decl_list := sf.tree.get_node_field(stmts[3], ast.slot_declaration_list[..])
	origin_decl := sf.tree.list_at(sf.tree.get_list_field(origin_decl_list, ast.slot_declarations[..]),
		0)
	count_decl_list := sf.tree.get_node_field(stmts[4], ast.slot_declaration_list[..])
	count_decl := sf.tree.list_at(sf.tree.get_list_field(count_decl_list, ast.slot_declarations[..]),
		0)
	move_decl_list := sf.tree.get_node_field(stmts[5], ast.slot_declaration_list[..])
	move_decl := sf.tree.list_at(sf.tree.get_list_field(move_decl_list, ast.slot_declarations[..]),
		0)
	tag_decl_list := sf.tree.get_node_field(stmts[6], ast.slot_declaration_list[..])
	tag_decl := sf.tree.list_at(sf.tree.get_list_field(tag_decl_list, ast.slot_declarations[..]),
		0)
	assert er.is_literal_const_declaration(count_decl)
	assert !er.is_literal_const_declaration(origin_decl)
	assert er.get_type_text_of_declaration(origin_decl).contains('number')
	assert er.get_return_type_text_of_signature(stmts[8]) == 'number'

	move_cv := er.get_constant_value(sf.tree.initializer_of(move_decl))
	assert move_cv.kind == .number_val
	assert move_cv.num_val == 1.0
	tag_cv := er.get_constant_value(sf.tree.initializer_of(tag_decl))
	assert tag_cv.kind == .string_val
	assert tag_cv.str_val == 'alpha'

	dir_members := sf.tree.list_slice(sf.tree.members_of(stmts[0]))
	up_cv := er.get_enum_member_value(dir_members[0])
	assert up_cv.kind == .number_val
	assert up_cv.num_val == 1.0
	tag_members := sf.tree.list_slice(sf.tree.members_of(stmts[1]))
	alpha_cv := er.get_enum_member_value(tag_members[0])
	assert alpha_cv.kind == .string_val
	assert alpha_cv.str_val == 'alpha'

	c.store.free()
	c.free()
	env.free()
	bf.free()
	sf.free()
	atoms.free()
}
