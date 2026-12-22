module m3_binder_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn parse_and_bind_js(file_name string, src string) (ast.SourceFileData, binder.BoundFile, &mem.AtomTable) {
	mut atoms := mem.new_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: file_name
		path:      '/proj/${file_name}'
	}, src, .js, atoms, unsafe { nil })
	bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	return sf, bf, atoms
}

fn test_commonjs_module_exports_and_exports_properties() {
	src1 := '
const util = require("./util");

function greet(name) {
	return "hi " + name;
}
greet.tag = "v1";

exports.greet = greet;
void (module.exports.util = util);
Object.defineProperty(exports, "version", { value: 2 });
'
	mut sf1, mut bf1, mut atoms1 := parse_and_bind_js('cjs_exports.js', src1)
	assert sf1.parse_diagnostics.len == 0
	assert bf1.bind_diagnostics.len == 0
	assert bf1.is_external_or_commonjs_module()
	assert bf1.common_js_module_indicator != mem.nil_node_id
	assert bf1.has_expando_assignments

	// require() creates alias
	util_sym := bf1.lookup_local(sf1.root, 'util')
	assert util_sym != mem.nil_symbol_id
	assert (bf1.get_symbol(util_sym).flags & binder.sym_alias) != 0

	// CommonJS `module` and `exports` synthetic variables
	mod_sym := bf1.lookup_local(sf1.root, 'module')
	assert mod_sym != mem.nil_symbol_id
	assert (bf1.get_symbol(mod_sym).flags & binder.sym_module_exports) != 0
	assert bf1.lookup_member(mod_sym, 'exports') != mem.nil_symbol_id
	assert bf1.lookup_local(sf1.root, 'exports') != mem.nil_symbol_id

	// Expando on function
	greet_sym := bf1.lookup_local(sf1.root, 'greet')
	assert greet_sym != mem.nil_symbol_id
	assert bf1.lookup_export(greet_sym, 'tag') != mem.nil_symbol_id

	// Exports on module symbol
	assert bf1.lookup_export(bf1.symbol, 'greet') != mem.nil_symbol_id
	assert bf1.lookup_export(bf1.symbol, 'util') != mem.nil_symbol_id
	assert bf1.lookup_export(bf1.symbol, 'version') != mem.nil_symbol_id

	// Effective external module under CommonJS compiler options
	cjs_opts := mod.CompilerOptions{
		module: .commonjs
	}
	assert bf1.is_effective_external_module(&cjs_opts)

	bf1.free()
	sf1.free()
	atoms1.free()

	// `module.exports = ...` assignment
	src2 := '
class Widget {
	constructor() {
		this.id = 1;
	}
}
void (module.exports = Widget);
'
	mut sf2, mut bf2, mut atoms2 := parse_and_bind_js('cjs_mod_eq.js', src2)
	assert sf2.parse_diagnostics.len == 0
	assert bf2.bind_diagnostics.len == 0
	assert bf2.is_external_or_commonjs_module()
	exp_eq := bf2.lookup_export(bf2.symbol, binder.internal_symbol_name_export_equals)
	assert exp_eq != mem.nil_symbol_id
	assert (bf2.get_symbol(exp_eq).flags & binder.sym_alias) != 0

	bf2.free()
	sf2.free()
	atoms2.free()
}

fn test_js_this_property_assignments_in_classes() {
	src := '
class Person {
	constructor(name) {
		this.name = name;
		this.age = 0;
		this.compute = 1;
	}
	init() {
		this.initialized = true;
	}
	compute() {
		return this.name;
	}
	static setup() {
		this.defaultRole = "guest";
	}
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_js('this_props.js', src)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0

	stmts := sf.statement_nodes()
	cls_node := stmts[0]
	cls_sym := bf.symbol_of(cls_node)
	assert cls_sym != mem.nil_symbol_id

	// `this.name`, `this.age`, `this.initialized` bound on class members
	for prop in ['name', 'age', 'initialized'] {
		psym := bf.lookup_member(cls_sym, prop)
		assert psym != mem.nil_symbol_id
		assert (bf.get_symbol(psym).flags & binder.sym_property) != 0
		assert (bf.get_symbol(psym).flags & binder.sym_assignment) != 0
	}

	// `this.compute = 1` is replaceable by method `compute()`
	comp_sym := bf.lookup_member(cls_sym, 'compute')
	assert comp_sym != mem.nil_symbol_id
	assert (bf.get_symbol(comp_sym).flags & binder.sym_method) != 0
	assert (bf.get_symbol(comp_sym).flags & binder.sym_replaceable_by_method) == 0

	// `static setup() { this.defaultRole = "guest"; }` binds on class exports
	role_sym := bf.lookup_export(cls_sym, 'defaultRole')
	assert role_sym != mem.nil_symbol_id
	assert (bf.get_symbol(role_sym).flags & binder.sym_assignment) != 0

	bf.free()
	sf.free()
	atoms.free()
}

fn test_jsdoc_typedef_callback_type_import_and_throws() {
	src := '
/**
 * @import { Config } from "./shared"
 */
/**
 * @import { AppLogger } from "./logger"
 */

/**
 * @typedef {{ host: string, port: number }} ServerOpts
 * @callback OnStart
 * @param {ServerOpts} opts
 * @returns {void}
 */

/**
 * @type {ServerOpts}
 */
const defaults = { host: "localhost", port: 8080 };

/**
 * @param {string} input
 * @throws {TypeError}
 * @throws {RangeError}
 */
function parseInput(input) {
	/** @type {number} */
	const n = Number(input);
	return n;
}

exports.defaults = defaults;
exports.parseInput = parseInput;
'
	mut sf, mut bf, mut atoms := parse_and_bind_js('jsdoc_all.js', src)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0

	// @import creates alias symbols
	cfg_sym := bf.lookup_local(sf.root, 'Config')
	assert cfg_sym != mem.nil_symbol_id
	assert (bf.get_symbol(cfg_sym).flags & binder.sym_alias) != 0

	logger_sym := bf.lookup_local(sf.root, 'AppLogger')
	assert logger_sym != mem.nil_symbol_id
	assert (bf.get_symbol(logger_sym).flags & binder.sym_alias) != 0

	// @typedef and @callback create type aliases and are exported on CJS module
	opts_local := bf.lookup_local(sf.root, 'ServerOpts')
	assert opts_local != mem.nil_symbol_id
	opts_exp := bf.get_symbol(opts_local).export_symbol
	assert opts_exp != mem.nil_symbol_id
	assert (bf.get_symbol(opts_exp).flags & binder.sym_type_alias) != 0
	assert bf.lookup_export(bf.symbol, 'ServerOpts') == opts_exp

	cb_exp := bf.lookup_export(bf.symbol, 'OnStart')
	assert cb_exp != mem.nil_symbol_id
	assert (bf.get_symbol(cb_exp).flags & binder.sym_type_alias) != 0

	// @type variables bound cleanly
	assert bf.lookup_local(sf.root, 'defaults') != mem.nil_symbol_id

	// @throws metadata captured for `parseInput`
	assert bf.js_doc_throws.len == 2
	stmts := sf.statement_nodes()
	mut parse_fn := mem.nil_node_id
	for s in stmts {
		if sf.kind(s) == .function_declaration {
			parse_fn = s
			break
		}
	}
	assert parse_fn != mem.nil_node_id
	assert bf.js_doc_throws[0].host_node == parse_fn
	assert bf.js_doc_throws[1].host_node == parse_fn
	assert bf.js_doc_throws[0].type_node != mem.nil_node_id
	assert bf.js_doc_throws[1].type_node != mem.nil_node_id
	first_idx := bf.node_to_jsdoc_throws.get(u32(parse_fn)) or { u32(0) }
	assert first_idx == 1

	bf.free()
	sf.free()
	atoms.free()
}
