module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p8c_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	return res
}

fn p8c_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn p8c_chain_codes(d &diag.Diagnostic) []u32 {
	mut out := []u32{}
	mut cur := unsafe { d.message_chain }
	for cur.len > 0 {
		out << cur[0].code
		cur = unsafe { cur[0].message_chain }
	}
	return out
}

fn test_p8c_array_binding_pattern_ts2493() {
	src := '
var [c2] = [];
var [[[c3]], [[[[c4]]]]] = [[[]], [[[[]]]]];
var [[a0], [[a1]]] = [];
var [a, b] = [1] as [number];
var [d = 1] = [] as [];
var [...e] = [] as [];
var [f] = [] as [number?];
var [g, h] = [1] as [number, ...string[]];
var [i] = [] as ([] | [number]);
var [, j] = [1, 2] as [number, number];
var [k, l] = [1, 2] as number[];
'
	res := p8c_check_src('arr_bp_2493.ts', src, p8c_strict_opts())
	ts2493 := res.diagnostics.filter(it.code == 2493)
	assert ts2493.len == 6, 'expected 6 TS2493 diagnostics, got ${ts2493.len}: ${res.diagnostics}'
	assert ts2493[0].message == "Tuple type '[]' of length '0' has no element at index '0'."
	assert ts2493[1].message == "Tuple type '[]' of length '0' has no element at index '0'."
	assert ts2493[2].message == "Tuple type '[]' of length '0' has no element at index '0'."
	assert ts2493[3].message == "Tuple type '[]' of length '0' has no element at index '0'."
	assert ts2493[4].message == "Tuple type '[]' of length '0' has no element at index '1'."
	assert ts2493[5].message == "Tuple type '[number]' of length '1' has no element at index '1'."
}

fn test_p8c_object_binding_numeric_index_and_ts2339() {
	src := '
const { 0: a, ...b } = [0, 1, 2];
const { 0: c } = [0, 1, 2] as readonly number[];
const { 0: d } = {} as { [n: number]: string };
const { missing: e } = { ok: 1 };
const { 0: f } = { ok: 1 };
'
	res := p8c_check_src('obj_bp_num.ts', src, p8c_strict_opts())
	ts2339 := res.diagnostics.filter(it.code == 2339)
	assert ts2339.len == 2, 'expected 2 TS2339 diagnostics, got ${ts2339.len}: ${res.diagnostics}'
	assert ts2339[0].message.contains("'missing'")
	assert ts2339[1].message.contains("'0'")
}

fn test_p8c_object_binding_computed_property_diagnostics() {
	src := '
let foo = "bar";
let { [foo]: a } = { bar: "bar" };
let { ["bar"]: b } = { bar: "bar" };
let foo2 = () => "bar";
let { [foo2()]: c } = { bar: "bar" };
function f2({ [foo]: x }: { bar: number }) {}
let [{ [foo()]: d }] = [{ bar: "bar" }];
let [{ [foo.toExponential()]: e }] = [{ bar: "bar" }];
let { [foo]: g } = {} as { [k: string]: number };
let k: "a" | "b" = "a";
let { [k]: h } = { a: 1, b: "x" };
'
	res := p8c_check_src('obj_bp_comp.ts', src, p8c_strict_opts())
	assert res.diagnostics.filter(it.code == 2537).len == 3, 'got ${res.diagnostics}'
	assert res.diagnostics.filter(it.code == 2349).len == 1, 'got ${res.diagnostics}'
	assert res.diagnostics.filter(it.code == 2538).len == 2, 'got ${res.diagnostics}'
	assert res.diagnostics.filter(it.code == 2339).len == 1, 'got ${res.diagnostics}'
}

fn test_p8c_computed_property_ts2411_numeric_and_string() {
	src := '
var s: string;
var n: number;
var a: any;
declare const sym: unique symbol;
class C1 {
	[s]: number;
	[n] = n;
	[+s]: typeof s;
}
class C2 {
	[s]: number;
	[n]: number;
	[sym]: string;
}
class C3 {
	[s]: number;
	[n]: number;
	[a]: string;
}
'
	mut opts := p8c_strict_opts()
	opts.strict_property_initialization = .ts_false
	res := p8c_check_src('comp_2411.ts', src, opts)
	ts2411 := res.diagnostics.filter(it.code == 2411)
	assert ts2411.len == 3, 'expected 3 TS2411 diagnostics, got ${ts2411.len}: ${res.diagnostics}'
	assert ts2411[0].message == "Property '[+s]' of type 'string' is not assignable to 'number' index type 'number'."
	assert ts2411[1].message == "Property '[+s]' of type 'string' is not assignable to 'string' index type 'number'."
	assert ts2411[2].message == "Property '[a]' of type 'string' is not assignable to 'string' index type 'number'."
}

fn test_p8c_heritage_ts2430_ts2849_chain() {
	src := '
interface D3SvgPath {
	x(): (data: any, index?: number) => number;
}
interface D3SvgArea extends D3SvgPath {
	x(x: (data: any, index?: number) => number): D3SvgArea;
}
'
	res := p8c_check_src('heritage_2849.ts', src, p8c_strict_opts())
	ts2430 := res.diagnostics.filter(it.code == 2430)
	assert ts2430.len == 1, 'expected 1 TS2430 diagnostic, got ${res.diagnostics}'
	assert p8c_chain_codes(&ts2430[0]) == [u32(2326), 2322, 2849], 'got ${p8c_chain_codes(&ts2430[0])}'
}
