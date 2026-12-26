module binder_test

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn test_symbol_table_get_or_insert_new_decl_small_and_overflow() {
	mut atoms := mem.new_atom_table()
	mut pool := binder.new_symbol_table_pool_ex(8, 16, true)
	mut slab := binder.new_symbol_slab(16)
	tbl := pool.alloc(2)

	// Small-table linear insert + hit path (0..7) and overflow promotion (8..15).
	mut syms := []mem.SymbolId{cap: 16}
	for i in 0 .. 16 {
		atom := atoms.intern('sym_${i}')
		decl_node := mem.NodeId(100 + i)
		val_node := if i % 2 == 0 { decl_node } else { mem.nil_node_id }
		id, is_new := pool.get_or_insert_new_decl(tbl, atom, mut slab, binder.sym_block_scoped_variable,
			decl_node, mem.nil_symbol_id, val_node)
		assert is_new
		assert id != mem.nil_symbol_id
		syms << id

		// Re-lookup via get_or_insert_new_decl must return the existing symbol without modifying it.
		existing, is_new_again := pool.get_or_insert_new_decl(tbl, atom, mut slab,
			binder.sym_function, mem.NodeId(900 + i), mem.SymbolId(1), mem.NodeId(900 + i))
		assert !is_new_again
		assert existing == id
		sd := slab.get(id)
		assert sd.flags == binder.sym_block_scoped_variable
		assert sd.decl_len == 1
		assert sd.decl_start == u32(decl_node)
		assert sd.value_decl == val_node
		assert pool.get(tbl, atom) == id
	}
	assert pool.len(tbl) == 16

	slab.free()
	pool.free()
	atoms.free()
}

fn test_declare_symbol_ex_conflicts_value_decl_and_special_names() {
	mut atoms := mem.new_atom_table()
	src := '
let dup = 1;
let dup = 2;
var v = 1;
var v = 2;
export default function defFn() { return 1; }
class Box {
	#secret = 1;
	"strKey": number = 2;
	["compLit"] = 3;
	[Symbol.iterator]() {}
	method() { return this.#secret; }
}
const obj = { m() { return 1; } };
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'decl.ts'
		path:      '/proj/decl.ts'
	}, src, .ts, atoms, unsafe { nil })
	assert sf.parse_diagnostics.len == 0

	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	mut saw_2451 := false
	for d in bf.bind_diagnostics {
		if d.code == 2451 {
			saw_2451 = true
		}
	}
	assert saw_2451

	v_sym := bf.lookup_local(sf.root, 'v')
	assert v_sym != mem.nil_symbol_id
	assert bf.decl_count(v_sym) == 2
	assert bf.get_symbol(v_sym).value_decl != mem.nil_node_id

	def_sym := bf.lookup_export(bf.symbol, 'default')
	assert def_sym != mem.nil_symbol_id
	assert (bf.get_symbol(def_sym).flags & binder.sym_function) != 0

	box_sym := bf.lookup_local(sf.root, 'Box')
	assert box_sym != mem.nil_symbol_id
	sec_name := binder.get_symbol_name_for_private_identifier(box_sym, '#secret')
	sec_sym := bf.lookup_member(box_sym, sec_name)
	assert sec_sym != mem.nil_symbol_id
	assert bf.symbol_display_name(sec_sym) == '#secret'
	assert bf.lookup_member(box_sym, 'strKey') != mem.nil_symbol_id
	assert bf.lookup_member(box_sym, 'compLit') != mem.nil_symbol_id
	assert bf.lookup_member(box_sym, 'method') != mem.nil_symbol_id
	mut found_computed := false
	for sid in 1 .. bf.symbols.items.len {
		sd := bf.get_symbol(mem.SymbolId(sid))
		if sd.name_atom == atoms.intern(binder.internal_symbol_name_computed) {
			found_computed = true
			assert bf.symbol_of(sd.value_decl) == mem.SymbolId(sid)
			break
		}
	}
	assert found_computed

	bf.free()
	sf.free()
	atoms.free()
}

fn test_bind_child_and_rare_control_flow_and_cjs_paths() {
	mut atoms := mem.new_atom_table()
	src := '
export enum Color { Red, Green }
export namespace Ns { export const x = 1; }
export interface Pair { a: number; b?: string; }
export function walk(n: number, xs: number[]) {
	let acc = 0;
	outer: for (let i = 0; i < xs.length; i++) {
		if (xs[i] === 0) continue outer;
		if (xs[i] < 0) break;
		acc += xs[i];
	}
	while (n > 0) { n--; }
	do { n++; } while (false);
	switch (n) {
		case 0: break;
		default: acc++;
	}
	try {
		if (acc > 10) throw new Error("hi");
	} catch (err) {
		return err;
	} finally {
		acc = 0;
	}
	return acc;
	const dead = 42;
}
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'flow.ts'
		path:      '/proj/flow.ts'
	}, src, .ts, atoms, unsafe { nil })
	assert sf.parse_diagnostics.len == 0

	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	assert bf.lookup_export(bf.symbol, 'Color') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'Ns') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'Pair') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'walk') != mem.nil_symbol_id
	assert bf.flow_count > 10

	bf.free()
	sf.free()

	js_src := '
const dep = require("./dep");
function svc(x) { return x; }
svc.tag = "v1";
exports.svc = svc;
Object.defineProperty(exports, "extra", { value: 7 });
for (const k in { a: 1 }) { delete svc[k]; }
'
	mut jsf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'flow.js'
		path:      '/proj/flow.js'
	}, js_src, .js, atoms, unsafe { nil })
	assert jsf.parse_diagnostics.len == 0
	mut jbf := binder.bind_source_file(&jsf, mod.CompilerOptions{})
	assert jbf.has_expando_assignments
	assert jbf.lookup_local(jsf.root, 'dep') != mem.nil_symbol_id
	assert jbf.lookup_export(jbf.symbol, 'svc') != mem.nil_symbol_id
	jbf.free()
	jsf.free()

	atoms.free()
}

fn test_parser_unary_identifier_fast_path_and_cold_arms() {
	mut atoms := mem.new_atom_table()
	ts_src := '
async function run(a: any, b: number, c: (x: number) => number[]) {
	const x1 = a;
	const x2 = a.b?.c(1, 2)![0];
	const x3 = b++;
	const x4 = ++b;
	const x5 = c<number>`hi\${b}`;
	const x6 = typeof x1;
	const x7 = void x2;
	const x8 = delete a.tmp;
	const x9 = await Promise.resolve(<number>x3);
	const x10 = /abc+/gi;
	return x4 + x5.length + (x6 ? 1 : 0) + (x7 === undefined ? 1 : 0) + (x8 ? 1 : 0) + x9 + (x10 ? 1 : 0);
}
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'unary.ts'
		path:      '/proj/unary.ts'
	}, ts_src, .ts, atoms, unsafe { nil })
	assert sf.parse_diagnostics.len == 0

	tsx_src := '
export function View(props: { name: string }) {
	const elem = <div className="box">{props.name}</div>;
	const nested = a ? <span /> : <></>;
	return elem || nested;
}
'
	mut tsf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'view.tsx'
		path:      '/proj/view.tsx'
	}, tsx_src, .tsx, atoms, unsafe { nil })
	assert tsf.parse_diagnostics.len == 0

	tsf.free()
	sf.free()
	atoms.free()
}
