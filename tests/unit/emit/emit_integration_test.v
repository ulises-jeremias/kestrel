module emit_unit_test

import os
import src.ast
import src.emit
import src.mem
import src.module as tsmod
import src.parser

fn parse_and_freeze(file_name string, src string, sk ast.ScriptKind) ast.SourceFileData {
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path:      file_name
	}, src, sk)
	sf.freeze()
	return sf
}

struct MockConstEnumResolver {
	inner emit.NoCheckerEmitResolver
}

fn (r &MockConstEnumResolver) is_referenced_alias_declaration(node mem.NodeId) bool {
	return r.inner.is_referenced_alias_declaration(node)
}

fn (r &MockConstEnumResolver) is_value_alias_declaration(node mem.NodeId) bool {
	return r.inner.is_value_alias_declaration(node)
}

fn (r &MockConstEnumResolver) is_top_level_value_import_equals_with_entity_name(node mem.NodeId) bool {
	return r.inner.is_top_level_value_import_equals_with_entity_name(node)
}

fn (r &MockConstEnumResolver) get_referenced_export_container(node mem.NodeId, prefix_locals bool) string {
	return r.inner.get_referenced_export_container(node, prefix_locals)
}

fn (r &MockConstEnumResolver) get_referenced_import_declaration(node mem.NodeId) mem.NodeId {
	return r.inner.get_referenced_import_declaration(node)
}

fn (r &MockConstEnumResolver) get_external_module_file_name(node mem.NodeId) string {
	return r.inner.get_external_module_file_name(node)
}

fn (r &MockConstEnumResolver) get_effective_declaration_flags(node mem.NodeId, flags ast.ModifierFlags) ast.ModifierFlags {
	return r.inner.get_effective_declaration_flags(node, flags)
}

fn (r &MockConstEnumResolver) get_resolution_mode_override(node mem.NodeId) tsmod.ResolutionMode {
	return r.inner.get_resolution_mode_override(node)
}

fn (r &MockConstEnumResolver) get_type_reference_serialization_kind(name mem.NodeId, serial_scope mem.NodeId) emit.TypeReferenceSerializationKind {
	return r.inner.get_type_reference_serialization_kind(name, serial_scope)
}

fn (r &MockConstEnumResolver) get_constant_value(node mem.NodeId) emit.ConstantValue {
	if !isnil(r.inner.ctx) && r.inner.ctx.kind(node) == .property_access_expression {
		base := r.inner.ctx.expression_of(node)
		prop := r.inner.ctx.name_of(node)
		if r.inner.ctx.text_of(base) == 'Flags' && r.inner.ctx.text_of(prop) == 'Read' {
			return emit.ConstantValue{
				kind:    .number_val
				num_val: 1
				raw:     '1'
			}
		}
	}
	return emit.ConstantValue{}
}

fn (r &MockConstEnumResolver) get_enum_member_value(node mem.NodeId) emit.ConstantValue {
	return r.inner.get_enum_member_value(node)
}

fn (r &MockConstEnumResolver) get_jsx_factory_entity(location mem.NodeId) string {
	return r.inner.get_jsx_factory_entity(location)
}

fn (r &MockConstEnumResolver) get_jsx_fragment_factory_entity(location mem.NodeId) string {
	return r.inner.get_jsx_fragment_factory_entity(location)
}

fn (r &MockConstEnumResolver) is_symbol_accessible(symbol mem.SymbolId, enclosing_decl mem.NodeId, meaning u32, compute_aliases bool) emit.SymbolAccessibilityResult {
	return r.inner.is_symbol_accessible(symbol, enclosing_decl, meaning, compute_aliases)
}

fn (r &MockConstEnumResolver) is_entity_name_visible(entity_name mem.NodeId, enclosing_decl mem.NodeId) emit.SymbolAccessibilityResult {
	return r.inner.is_entity_name_visible(entity_name, enclosing_decl)
}

fn (r &MockConstEnumResolver) is_declaration_visible(node mem.NodeId) bool {
	return r.inner.is_declaration_visible(node)
}

fn (r &MockConstEnumResolver) is_implementation_of_overload(node mem.NodeId) bool {
	return r.inner.is_implementation_of_overload(node)
}

fn (r &MockConstEnumResolver) is_expando_function_declaration(node mem.NodeId) bool {
	return r.inner.is_expando_function_declaration(node)
}

fn (r &MockConstEnumResolver) is_literal_const_declaration(node mem.NodeId) bool {
	return r.inner.is_literal_const_declaration(node)
}

fn (r &MockConstEnumResolver) is_late_bound(node mem.NodeId) bool {
	return r.inner.is_late_bound(node)
}

fn (r &MockConstEnumResolver) is_optional_parameter(node mem.NodeId) bool {
	return r.inner.is_optional_parameter(node)
}

fn (r &MockConstEnumResolver) is_import_required_by_augmentation(decl mem.NodeId) bool {
	return r.inner.is_import_required_by_augmentation(decl)
}

fn (r &MockConstEnumResolver) create_type_of_declaration(mut ctx emit.EmitContext, decl mem.NodeId, enclosing mem.NodeId, flags emit.NodeBuilderFlags) mem.NodeId {
	return r.inner.create_type_of_declaration(mut ctx, decl, enclosing, flags)
}

fn (r &MockConstEnumResolver) create_return_type_of_signature(mut ctx emit.EmitContext, sig_decl mem.NodeId, enclosing mem.NodeId, flags emit.NodeBuilderFlags) mem.NodeId {
	return r.inner.create_return_type_of_signature(mut ctx, sig_decl, enclosing, flags)
}

fn (r &MockConstEnumResolver) create_type_parameters_of_signature(mut ctx emit.EmitContext, sig_decl mem.NodeId, enclosing mem.NodeId, flags emit.NodeBuilderFlags) []mem.NodeId {
	return r.inner.create_type_parameters_of_signature(mut ctx, sig_decl, enclosing, flags)
}

fn (r &MockConstEnumResolver) create_literal_const_value(mut ctx emit.EmitContext, node mem.NodeId) mem.NodeId {
	return r.inner.create_literal_const_value(mut ctx, node)
}

fn (r &MockConstEnumResolver) create_type_of_expression(mut ctx emit.EmitContext, expr mem.NodeId, enclosing mem.NodeId, flags emit.NodeBuilderFlags) mem.NodeId {
	return r.inner.create_type_of_expression(mut ctx, expr, enclosing, flags)
}

fn test_typescript_erasure_enums_namespaces_param_props() {
	src := '
import type { Foo } from "./foo";
import { type Bar, baz } from "./bar";
export type { Foo };

interface IPoint { x: number; y: number; }
type ID = string | number;
declare function extFn(a: string): void;

abstract class Base {
    abstract run(): void;
}

class Point extends Base implements IPoint {
    constructor(public x: number, private readonly y: number = 0) {
        super();
    }
    run(): void {}
}

export enum Color {
    Red,
    Green = 3,
    Blue,
    Name = "blue"
}

const enum Flags {
    Read = 1
}

export namespace Utils.Math {
    export const pi: number = 3.14;
    export function double(n: number): number {
        return n * 2;
    }
}

const val = (<number>baz)! as number satisfies number;
const flag = Flags.Read;
'
	mut sf := parse_and_freeze('erasure.ts', src, .ts)
	defer {
		sf.free()
	}

	mut ctx := emit.new_emit_context(&sf)
	defer {
		ctx.free()
	}
	mock := MockConstEnumResolver{
		inner: emit.new_no_checker_emit_resolver(ctx)
	}
	opts := tsmod.CompilerOptions{
		target: .es2022
		module: .esnext
	}
	res := emit.emit_file(&sf, &opts, emit.EmitResolver(mock), .js, '')
	js := res.emitted_files[0].text

	// Erased constructs
	assert !js.contains('import type')
	assert !js.contains('export type')
	assert !js.contains('type Bar')
	assert !js.contains('interface IPoint')
	assert !js.contains('type ID')
	assert !js.contains('declare function')
	assert !js.contains('implements IPoint')
	assert !js.contains('abstract ')
	assert !js.contains('satisfies ')
	assert !js.contains(' as number')
	assert !js.contains('<number>')
	assert !js.contains('const enum Flags')

	// Preserved/lowered constructs
	assert js.contains('import { baz } from "./bar";')
	assert js.contains('constructor(x, y = 0)')
	assert js.contains('this.x = x;')
	assert js.contains('this.y = y;')
	assert js.contains('export var Color;')
	assert js.contains('Color[Color["Red"] = 0] = "Red";')
	assert js.contains('Color[Color["Green"] = 3] = "Green";')
	assert js.contains('Color[Color["Blue"] = 4] = "Blue";')
	assert js.contains('Color["Name"] = "blue";')
	assert js.contains('export var Utils;')
	assert js.contains('Utils.Math')
	assert js.contains('const flag = 1;')
}

fn test_jsx_react_and_react_jsx_and_preserve() {
	src := '
interface Props { title: string; active?: boolean; }
export function App(props: Props) {
    return (
        <div className="box" active key="k1">
            <span>{props.title}</span>
            <>Hello</>
        </div>
    );
}
'
	mut sf := parse_and_freeze('App.tsx', src, .tsx)
	defer {
		sf.free()
	}

	// 1. react (classic)
	opts_classic := tsmod.CompilerOptions{
		jsx:    .react
		target: .es2022
		module: .esnext
	}
	js_classic := emit.emit_source_file_syntax_only(&sf, &opts_classic).emitted_files[0].text
	assert js_classic.contains('React.createElement("div"')
	assert js_classic.contains('className: "box"')
	assert js_classic.contains('active: true')
	assert js_classic.contains('React.createElement("span"')
	assert js_classic.contains('React.createElement(React.Fragment')

	// 2. react-jsx (automatic runtime)
	opts_auto := tsmod.CompilerOptions{
		jsx:               .react_jsx
		jsx_import_source: 'preact'
		target:            .es2022
		module:            .esnext
	}
	js_auto := emit.emit_source_file_syntax_only(&sf, &opts_auto).emitted_files[0].text
	assert js_auto.contains('from "preact/jsx-runtime";')
	assert js_auto.contains('_jsxs("div"')
	assert js_auto.contains('_jsx("span"')
	assert js_auto.contains('_jsx(_Fragment')
	assert js_auto.contains('"k1"')

	// 3. preserve -> .jsx extension
	opts_pres := tsmod.CompilerOptions{
		jsx:    .preserve
		target: .esnext
		module: .esnext
	}
	res_pres := emit.emit_source_file_syntax_only(&sf, &opts_pres)
	assert res_pres.paths.js_file_path == 'App.jsx'
	assert res_pres.emitted_files[0].text.contains('<div className="box" active key="k1">')
	assert !res_pres.emitted_files[0].text.contains('interface Props')
}

fn test_commonjs_vs_esm_and_rewrite_relative_extensions() {
	src := '
import def, { foo as f } from "./dep.ts";
import * as ns from "./ns.mts";
import req = require("./legacy");
export const val = def + f + ns.x + req.y;
export function greet() { return "hi"; }
export default 123;
'
	mut sf := parse_and_freeze('mod.ts', src, .ts)
	defer {
		sf.free()
	}

	// CommonJS
	opts_cjs := tsmod.CompilerOptions{
		module:                             .commonjs
		target:                             .es2022
		es_module_interop:                  .ts_true
		rewrite_relative_import_extensions: .ts_true
	}
	cjs := emit.emit_source_file_syntax_only(&sf, &opts_cjs).emitted_files[0].text
	assert cjs.contains('"use strict";')
	assert cjs.contains('Object.defineProperty(exports, "__esModule", { value: true });')
	assert cjs.contains('__importStar(require("./dep.js"))')
	assert cjs.contains('__importStar(require("./ns.mjs"))')
	assert cjs.contains('var req = require("./legacy");')
	assert cjs.contains('exports.val = void 0;')
	assert cjs.contains('exports.val = ')
	assert cjs.contains('exports.greet = greet;')
	assert cjs.contains('exports.default = 123;')

	// ESM with rewriteRelativeImportExtensions
	opts_esm := tsmod.CompilerOptions{
		module:                             .esnext
		target:                             .es2022
		rewrite_relative_import_extensions: .ts_true
	}
	esm := emit.emit_source_file_syntax_only(&sf, &opts_esm).emitted_files[0].text
	assert esm.contains('from "./dep.js";')
	assert esm.contains('from "./ns.mjs";')
	assert esm.contains('createRequire')
	assert esm.contains('export const val =')
	assert esm.contains('export default 123;')

	// Under nodenext without package.json "type": "module", .ts defaults to CommonJS
	opts_nodenext_ts := tsmod.CompilerOptions{
		module: .nodenext
		target: .es2015
	}
	nn_ts := emit.emit_source_file_syntax_only(&sf, &opts_nodenext_ts).emitted_files[0].text
	assert nn_ts.contains('"use strict";')
	assert nn_ts.contains('Object.defineProperty(exports, "__esModule", { value: true });')
	assert nn_ts.contains('require("./dep.ts")')
}

fn test_es_downleveling_using_decorators_optional_chain_es5() {
	src := '
function sealed(ctor: any) { return ctor; }

@sealed
class Widget {
    count: number = 1;
    static { console.log("init"); }
}

async function load(obj: any) {
    using res = getRes();
    const v = obj?.nested ?? 42;
    return await fetch(v);
}
'
	mut sf := parse_and_freeze('downlevel.ts', src, .ts)
	defer {
		sf.free()
	}

	opts_es5 := tsmod.CompilerOptions{
		target:                  .es5
		module:                  .es2015
		experimental_decorators: .ts_true
	}
	js := emit.emit_source_file_syntax_only(&sf, &opts_es5).emitted_files[0].text
	assert js.contains('var __decorate')
	assert js.contains('var __awaiter')
	assert js.contains('var __addDisposableResource')
	assert js.contains('var __disposeResources')
	assert js.contains('__decorate([sealed], Widget)')
	assert js.contains('console.log("init");')
	assert js.contains('obj === null || obj === void 0 ? void 0 : obj.nested')
	assert js.contains('!== null &&')
	assert js.contains('__awaiter(this, void 0, void 0')
}

fn test_declaration_emit_and_declaration_map_and_strip_internal() {
	src := '
/** Public greeting */
export function greet(name: string, age = 10): string {
    return name + age;
}
/** @internal */
export function secret(): void {}
export const version = "1.0.0" as const;
export class Box {
    constructor(public value: number, private hidden: string) {}
    get item(): number { return this.value; }
}
'
	mut sf := parse_and_freeze('/proj/src/api.ts', src, .ts)
	defer {
		sf.free()
	}

	opts := tsmod.CompilerOptions{
		declaration:           .ts_true
		declaration_map:       .ts_true
		source_map:            .ts_true
		inline_sources:        .ts_true
		strip_internal:        .ts_true
		isolated_declarations: .ts_true
		out_dir:               '/proj/dist'
		root_dir:              '/proj/src'
	}
	res := emit.emit_file(&sf, &opts, none, .all, '/proj/src')
	assert !res.emit_skipped
	assert res.paths.js_file_path == '/proj/dist/api.js'
	assert res.paths.source_map_file_path == '/proj/dist/api.js.map'
	assert res.paths.declaration_file_path == '/proj/dist/api.d.ts'
	assert res.paths.declaration_map_file_path == '/proj/dist/api.d.ts.map'
	assert res.emitted_files.len == 4

	mut dts := ''
	mut dmap := ''
	for ef in res.emitted_files {
		if ef.file_name == '/proj/dist/api.d.ts' {
			dts = ef.text
		} else if ef.file_name == '/proj/dist/api.d.ts.map' {
			dmap = ef.text
		}
	}
	assert dts.contains('export declare function greet(name: string, age?: number): string;')
	assert !dts.contains('secret')
	assert dts.contains('export declare const version: "1.0.0";')
	assert dts.contains('export declare class Box')
	assert dts.contains('public value: number;')
	assert dts.contains('private hidden;')
	assert dts.contains('get item(): number;')
	assert dts.contains('//# sourceMappingURL=api.d.ts.map')
	assert dmap.contains('"version":3')
	assert dmap.contains('"file":"api.d.ts"')
	assert dmap.contains('"sourcesContent":[')
}

fn test_concurrent_frozen_ast_emit_race_safe() {
	src := '
export interface Item { id: number; }
export const fn1 = (x: number): number => x * 2;
export enum Kind { A = 1, B = 2 }
export class Holder { constructor(public item: Item) {} }
'
	mut sf := parse_and_freeze('concurrent.ts', src, .ts)
	defer {
		sf.free()
	}

	opts := tsmod.CompilerOptions{
		target:      .es2020
		module:      .commonjs
		declaration: .ts_true
		source_map:  .ts_true
	}

	mut threads := []thread emit.EmitResult{cap: 8}
	for _ in 0 .. 8 {
		threads << spawn fn (sf_ptr &ast.SourceFileData, o tsmod.CompilerOptions) emit.EmitResult {
			return emit.emit_source_file_syntax_only(sf_ptr, &o)
		}(&sf, opts)
	}
	mut first_js := ''
	mut first_dts := ''
	for th in threads {
		r := th.wait()
		assert r.emitted_files.len == 3
		if first_js.len == 0 {
			first_js = r.emitted_files[1].text
			first_dts = r.emitted_files[2].text
		} else {
			assert r.emitted_files[1].text == first_js
			assert r.emitted_files[2].text == first_dts
		}
	}
}

fn test_inline_sourcemap_map_root_dmts_dcts_and_es5_for_of_spread() {
	// 1. .mts -> .mjs + .d.mts + inlineSourceMap
	src_mts := 'export const hello = (x: string): string => `hi \${x}`;'
	mut sf_mts := parse_and_freeze('/proj/src/mod.mts', src_mts, .ts)
	defer {
		sf_mts.free()
	}
	opts_mts := tsmod.CompilerOptions{
		target:            .es5
		module:            .nodenext
		declaration:       .ts_true
		inline_source_map: .ts_true
		inline_sources:    .ts_true
		source_root:       'src://'
		out_dir:           '/proj/dist'
		root_dir:          '/proj/src'
	}
	res_mts := emit.emit_file(&sf_mts, &opts_mts, none, .all, '/proj/src')
	assert res_mts.paths.js_file_path == '/proj/dist/mod.mjs'
	assert res_mts.paths.declaration_file_path == '/proj/dist/mod.d.mts'
	mut js_mts := ''
	for ef in res_mts.emitted_files {
		if ef.file_name == '/proj/dist/mod.mjs' {
			js_mts = ef.text
		}
	}
	assert js_mts.contains('//# sourceMappingURL=data:application/json;base64,')
	assert js_mts.contains('"hi ".concat(x)')
	assert js_mts.contains('function (x)')

	// 2. .cts -> .cjs + .d.cts + export = + preserveConstEnums
	src_cts := 'const enum Mode { Fast = 1 }\nexport = Mode;\n'
	mut sf_cts := parse_and_freeze('/proj/src/cfg.cts', src_cts, .ts)
	defer {
		sf_cts.free()
	}
	opts_cts := tsmod.CompilerOptions{
		module:               .nodenext
		declaration:          .ts_true
		preserve_const_enums: .ts_true
		source_map:           .ts_true
		map_root:             'https://maps.example.com'
		out_dir:              '/proj/dist'
		root_dir:             '/proj/src'
	}
	res_cts := emit.emit_file(&sf_cts, &opts_cts, none, .all, '/proj/src')
	assert res_cts.paths.js_file_path == '/proj/dist/cfg.cjs'
	assert res_cts.paths.declaration_file_path == '/proj/dist/cfg.d.cts'
	mut js_cts := ''
	for ef in res_cts.emitted_files {
		if ef.file_name == '/proj/dist/cfg.cjs' {
			js_cts = ef.text
		}
	}
	assert js_cts.contains('Mode[Mode["Fast"] = 1] = "Fast";')
	assert js_cts.contains('module.exports = Mode;')
	assert js_cts.contains('//# sourceMappingURL=https://maps.example.com/cfg.cjs.map')

	// 3. ES5 for..of, array/object spread, and logical assignments
	src_es5 := '
let a: any = null;
a ??= 10;
const arr = [1, ...[2, 3]];
const obj = { ...{ x: 1 }, y: 2 };
for (const item of arr) { console.log(item); }
'
	mut sf_es5 := parse_and_freeze('es5.ts', src_es5, .ts)
	defer {
		sf_es5.free()
	}
	opts_es5 := tsmod.CompilerOptions{
		target: .es5
		module: .es2015
	}
	js_es5 := emit.emit_source_file_syntax_only(&sf_es5, &opts_es5).emitted_files[0].text
	assert js_es5.contains('__spreadArray')
	assert js_es5.contains('__assign')
	assert js_es5.contains('!== null &&')
	assert js_es5.contains('.length;')
}

fn test_buildinfo_and_no_emit_and_emit_declaration_only() {
	mut sf := parse_and_freeze('only.ts', 'export const k: number = 1;', .ts)
	defer {
		sf.free()
	}
	no_emit_opts := tsmod.CompilerOptions{
		no_emit: .ts_true
	}
	assert emit.emit_source_file_syntax_only(&sf, &no_emit_opts).emit_skipped

	dts_only_opts := tsmod.CompilerOptions{
		declaration:           .ts_true
		emit_declaration_only: .ts_true
	}
	res_dts := emit.emit_source_file_syntax_only(&sf, &dts_only_opts)
	assert !res_dts.emit_skipped
	assert res_dts.emitted_files.len == 1
	assert res_dts.emitted_files[0].file_name == 'only.d.ts'
	assert res_dts.emitted_files[0].text.contains('export declare const k: number;')

	bi := emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			file_names:              ['only.ts']
			file_infos:              [
				emit.BuildInfoFileInfo{
					version:   emit.compute_content_hash('export const k: number = 1;')
					signature: emit.compute_content_hash('export declare const k: number;')
				},
			]
			root:                    [emit.BuildInfoRoot{
				start: 1
			}]
			latest_changed_dts_file: 'only.d.ts'
		}
	}
	raw := bi.to_json()
	dec := emit.parse_build_info(raw) or { panic(err) }
	assert dec.to_json() == raw
}

fn test_p2_sourcemap_trailer_nodenext_and_dts_import_elision() {
	src_a := 'export interface Box<T> { value: T }\nexport function wrap<T>(x: T): Box<T> { return { value: x }; }\n'
	mut sf_a := parse_and_freeze('/proj_p2/a.ts', src_a, .ts)
	defer {
		sf_a.free()
	}

	// 1. With sourceMap + declarationMap: NO trailing newline after //# sourceMappingURL=
	//    and SourceMap JSON omits empty sourceRoot and has empty names array.
	opts_map := tsmod.CompilerOptions{
		target:          .es2015
		module:          .nodenext
		out_dir:         '/proj_p2/out'
		root_dir:        '/proj_p2'
		source_map:      .ts_true
		declaration:     .ts_true
		declaration_map: .ts_true
	}
	res_a := emit.emit_file(&sf_a, &opts_map, none, .all, '/proj_p2')
	mut js_a := ''
	mut js_map_a := ''
	mut dts_a := ''
	mut dts_map_a := ''
	for ef in res_a.emitted_files {
		if ef.file_name == '/proj_p2/out/a.js' {
			js_a = ef.text
		} else if ef.file_name == '/proj_p2/out/a.js.map' {
			js_map_a = ef.text
		} else if ef.file_name == '/proj_p2/out/a.d.ts' {
			dts_a = ef.text
		} else if ef.file_name == '/proj_p2/out/a.d.ts.map' {
			dts_map_a = ef.text
		}
	}
	assert js_a.ends_with('//# sourceMappingURL=a.js.map')
	assert !js_a.ends_with('\n')
	assert dts_a.ends_with('//# sourceMappingURL=a.d.ts.map')
	assert !dts_a.ends_with('\n')
	assert !js_map_a.contains('"sourceRoot"')
	assert js_map_a.contains('"names":[]')
	assert js_map_a.contains('"mappings":";;;')
	assert !dts_map_a.contains('"sourceRoot"')
	assert dts_map_a.contains('"names":[]')

	// 2. Without sourceMap: output ends with trailing newline
	opts_nomap := tsmod.CompilerOptions{
		target:   .es2015
		module:   .nodenext
		out_dir:  '/proj_p2/out'
		root_dir: '/proj_p2'
	}
	res_nomap := emit.emit_file(&sf_a, &opts_nomap, none, .all, '/proj_p2')
	assert res_nomap.emitted_files[0].text.ends_with('\n')

	// 3. .d.ts elides unused value import (`wrap`) while preserving used type import (`Box`)
	src_b := "import { wrap, Box } from './a';\nexport const n: number = wrap(42).value;\n"
	mut sf_b := parse_and_freeze('/proj_p2/b.ts', src_b, .ts)
	defer {
		sf_b.free()
	}
	res_b := emit.emit_file(&sf_b, &opts_map, none, .all, '/proj_p2')
	mut js_b := ''
	mut dts_b := ''
	for ef in res_b.emitted_files {
		if ef.file_name == '/proj_p2/out/b.js' {
			js_b = ef.text
		} else if ef.file_name == '/proj_p2/out/b.d.ts' {
			dts_b = ef.text
		}
	}
	assert js_b.contains('require("./a")')
	assert !dts_b.contains('import ')
	assert dts_b == 'export declare const n: number;\n//# sourceMappingURL=b.d.ts.map'

	// When Box is referenced in an exported signature, keep Box and drop unused wrap
	src_c := "import { wrap, Box } from './a';\nexport const boxed: Box<number> = wrap(42);\n"
	mut sf_c := parse_and_freeze('/proj_p2/c.ts', src_c, .ts)
	defer {
		sf_c.free()
	}
	res_c := emit.emit_file(&sf_c, &opts_map, none, .dts, '/proj_p2')
	assert res_c.emitted_files.any(it.file_name == '/proj_p2/out/c.d.ts'
		&& it.text.contains("import { Box } from './a';") && !it.text.contains('wrap'))

	// 4. Nearest package.json with "type": "module" switches .ts under nodenext to ESM
	tmp_dir := os.join_path(os.temp_dir(), 'kestrel_p2_esm_pkg_${os.getpid()}')
	sub_dir := os.join_path(tmp_dir, 'src')
	os.mkdir_all(sub_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp_dir) or {}
	}
	os.write_file(os.join_path(tmp_dir, 'package.json'), '{"type":"module"}') or { panic(err) }
	mod_file := os.join_path(sub_dir, 'index.ts')
	mut sf_esm := parse_and_freeze(mod_file, "import { wrap } from './a.js';\nexport const x = wrap(1);\n",
		.ts)
	defer {
		sf_esm.free()
	}
	res_esm := emit.emit_file(&sf_esm, &opts_nomap, none, .js, tmp_dir)
	assert res_esm.emitted_files[0].text.contains("import { wrap } from './a.js';")
	assert !res_esm.emitted_files[0].text.contains('Object.defineProperty(exports')
}

fn test_wave2_sourcemap_vlq_and_buildinfo_ts7_parity() {
	// 1. ESM function body VLQ mapping parity (`own/emit-dts-and-sourcemap`)
	src_add := 'export function add(a: number, b: number): number { return a + b; }\n'
	mut sf_add := parse_and_freeze('/proj_w2/src/a.ts', src_add, .ts)
	defer {
		sf_add.free()
	}
	opts_esm := tsmod.CompilerOptions{
		target:      .es2022
		module:      .esnext
		declaration: .ts_true
		source_map:  .ts_true
		out_dir:     '/proj_w2/dist'
		root_dir:    '/proj_w2'
	}
	res_add := emit.emit_file(&sf_add, &opts_esm, none, .all, '/proj_w2')
	mut add_map := ''
	for ef in res_add.emitted_files {
		if ef.file_name == '/proj_w2/dist/src/a.js.map' {
			add_map = ef.text
		}
	}
	assert add_map == '{"version":3,"file":"a.js","sources":["../../src/a.ts"],"names":[],"mappings":"AAAA,MAAM,UAAU,GAAG,CAAC,CAAS,EAAE,CAAS,IAAY,OAAO,CAAC,GAAG,CAAC,CAAC,CAAC,CAAC"}'

	// 2. CJS exported function + .d.ts variable declaration VLQ mapping parity (`matrix-0-*`)
	src_a := 'export interface Box<T> { value: T }\nexport function wrap<T>(x: T): Box<T> { return { value: x }; }\n'
	mut sf_a := parse_and_freeze('/proj_w2/a.ts', src_a, .ts)
	defer {
		sf_a.free()
	}
	src_b := "import { wrap } from './a';\nexport const n: number = wrap(42).value;\n"
	mut sf_b := parse_and_freeze('/proj_w2/b.ts', src_b, .ts)
	defer {
		sf_b.free()
	}
	opts_cjs := tsmod.CompilerOptions{
		target:          .es2015
		module:          .nodenext
		declaration:     .ts_true
		declaration_map: .ts_true
		source_map:      .ts_true
		out_dir:         '/proj_w2/out'
		root_dir:        '/proj_w2'
	}
	res_a := emit.emit_file(&sf_a, &opts_cjs, none, .all, '/proj_w2')
	mut a_js_map := ''
	for ef in res_a.emitted_files {
		if ef.file_name == '/proj_w2/out/a.js.map' {
			a_js_map = ef.text
		}
	}
	assert a_js_map == '{"version":3,"file":"a.js","sources":["../a.ts"],"names":[],"mappings":";;;AACA,cAAwB,CAAI,IAAY,OAAO,EAAE,KAAK,EAAE,CAAC,EAAE,CAAC,CAAC,CAAC"}'

	res_b := emit.emit_file(&sf_b, &opts_cjs, none, .all, '/proj_w2')
	mut b_js := ''
	mut b_js_map := ''
	mut b_dts_map := ''
	for ef in res_b.emitted_files {
		if ef.file_name == '/proj_w2/out/b.js' {
			b_js = ef.text
		} else if ef.file_name == '/proj_w2/out/b.js.map' {
			b_js_map = ef.text
		} else if ef.file_name == '/proj_w2/out/b.d.ts.map' {
			b_dts_map = ef.text
		}
	}
	assert b_js == '"use strict";\nObject.defineProperty(exports, "__esModule", { value: true });\nexports.n = void 0;\nconst a_1 = require("./a");\nexports.n = (0, a_1.wrap)(42).value;\n//# sourceMappingURL=b.js.map'
	assert b_js_map == '{"version":3,"file":"b.js","sources":["../b.ts"],"names":[],"mappings":";;;AAAA,2BAA2B;AACd,QAAA,CAAC,GAAW,IAAA,QAAI,EAAC,EAAE,CAAC,CAAC,KAAK,CAAC"}'
	assert b_dts_map == '{"version":3,"file":"b.d.ts","sources":["../b.ts"],"names":[],"mappings":"AACA,eAAO,MAAM,CAAC,EAAE,MAAuB,CAAC"}'

	// 3. BuildInfo flat TS7 JSON format + 32-hex-char hash + AffectsBuildInfo options
	h := emit.compute_content_hash('export const x = 1;')
	assert h.len == 32
	opts_bi := tsmod.CompilerOptions{
		target:             .es2015
		module:             .nodenext
		strict:             .ts_true
		declaration:        .ts_true
		declaration_map:    .ts_true
		incremental:        .ts_true
		no_emit:            .ts_true
		out_dir:            './out'
		ts_build_info_file: './out/b.tsbuildinfo'
	}
	opt_map := emit.compiler_options_to_build_info_map(&opts_bi)
	assert 'incremental' !in opt_map
	assert 'noEmit' !in opt_map
	assert 'declaration' in opt_map

	bi := emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			file_names: ['../a.ts']
			file_infos: [emit.BuildInfoFileInfo{
				version:   h
				signature: h
			}]
			options:    opt_map
		}
	}
	flat_json := bi.to_json()
	assert !flat_json.contains('"program":')
	assert flat_json.starts_with('{"version":"${emit.kestrel_compiler_version}","fileNames":')
	parsed_flat := emit.parse_build_info(flat_json) or { panic(err) }
	assert parsed_flat.to_json() == flat_json
	// Backward compatibility with legacy {"program":{...}} JSON
	legacy_json := '{"program":{"fileNames":["../a.ts"],"fileInfos":["${h}"]},"version":"${emit.kestrel_compiler_version}"}'
	parsed_legacy := emit.parse_build_info(legacy_json) or { panic(err) }
	assert parsed_legacy.program or { panic('missing program') }.file_names == ['../a.ts']
}

fn test_empty_and_script_use_strict_emit_parity() {
	// Empty file emits `"use strict";\n` (14B) under default/strict/esnext
	mut sf_empty := parse_and_freeze('/proj_us/index.ts', '', .ts)
	defer {
		sf_empty.free()
	}
	res_def := emit.emit_source_file_syntax_only(&sf_empty, &tsmod.CompilerOptions{})
	assert res_def.emitted_files[0].text == '"use strict";\n'

	res_esm_empty := emit.emit_source_file_syntax_only(&sf_empty, &tsmod.CompilerOptions{
		module: .esnext
		strict: .ts_true
	})
	assert res_esm_empty.emitted_files[0].text == '"use strict";\n'

	// ESM module with `export` does NOT duplicate `"use strict";`
	mut sf_esm := parse_and_freeze('/proj_us/mod.ts', 'export const x = 1;\n', .ts)
	defer {
		sf_esm.free()
	}
	res_esm_mod := emit.emit_source_file_syntax_only(&sf_esm, &tsmod.CompilerOptions{
		module: .esnext
		strict: .ts_true
	})
	assert res_esm_mod.emitted_files[0].text == 'export const x = 1;\n'

	// Explicit "use strict"; already present is not duplicated
	mut sf_dup := parse_and_freeze('/proj_us/dup.ts', '"use strict";\nconst a = 1;\n', .ts)
	defer {
		sf_dup.free()
	}
	res_dup := emit.emit_source_file_syntax_only(&sf_dup, &tsmod.CompilerOptions{
		strict: .ts_true
	})
	assert res_dup.emitted_files[0].text == '"use strict";\nconst a = 1;\n'
}

fn test_wave5_buildinfo_module_detection_and_decorator_metadata() {
	// 1. BuildInfoFileInfo emits impliedNodeFormat on object entries (matching TS7 buildInfo.go)
	h := emit.compute_content_hash('declare var a: number;')
	bi := emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			file_names: ['lib.es5.d.ts', 'a.ts']
			file_infos: [
				emit.BuildInfoFileInfo{
					version:              h
					signature:            h
					affects_global_scope: true
					implied_node_format:  .commonjs
				},
				emit.BuildInfoFileInfo{
					version:             h
					signature:           h
					implied_node_format: .commonjs
				},
			]
			options:    emit.compiler_options_to_build_info_map(&tsmod.CompilerOptions{
				target:                  .es2020
				module:                  .commonjs
				experimental_decorators: .ts_true
				emit_decorator_metadata: .ts_true
				always_strict:           .ts_true
			})
		}
	}
	raw := bi.to_json()
	assert raw.contains('{"version":"${h}","affectsGlobalScope":true,"impliedNodeFormat":1},"${h}"')
	assert raw.contains('"experimentalDecorators":true')
	assert raw.contains('"emitDecoratorMetadata":true')
	parsed := emit.parse_build_info(raw) or { panic(err) }
	assert parsed.to_json() == raw

	// 2. moduleDetection: .force emits module markers in .d.ts, ESM, and CJS
	mut sf_script := parse_and_freeze('/proj_w5/script.ts', 'const localOnly = 1;\n', .ts)
	defer {
		sf_script.free()
	}
	res_force_esm := emit.emit_source_file_syntax_only(&sf_script, &tsmod.CompilerOptions{
		module:           .esnext
		declaration:      .ts_true
		module_detection: .force
	})
	mut js_force := ''
	mut dts_force := ''
	for ef in res_force_esm.emitted_files {
		if ef.file_name.ends_with('.js') {
			js_force = ef.text
		} else if ef.file_name.ends_with('.d.ts') {
			dts_force = ef.text
		}
	}
	assert js_force.contains('export { };')
	assert dts_force.contains('export { };')

	res_force_cjs := emit.emit_source_file_syntax_only(&sf_script, &tsmod.CompilerOptions{
		module:           .commonjs
		module_detection: .force
	})
	assert res_force_cjs.emitted_files[0].text.contains('Object.defineProperty(exports, "__esModule", { value: true });')

	// 3. emitDecoratorMetadata emits __metadata("design:*", ...)
	dec_src := '
@clsDec
class Service {
	@propDec
	port: number = 80;
	constructor(name: string, count: number) {}
	@methodDec
	run(flag: boolean): void {}
}
'
	mut sf_dec := parse_and_freeze('/proj_w5/dec.ts', dec_src, .ts)
	defer {
		sf_dec.free()
	}
	res_dec := emit.emit_source_file_syntax_only(&sf_dec, &tsmod.CompilerOptions{
		target:                  .es2015
		experimental_decorators: .ts_true
		emit_decorator_metadata: .ts_true
	})
	dec_js := res_dec.emitted_files[0].text
	assert dec_js.contains('var __metadata =')
	assert dec_js.contains('__metadata("design:type", Number)')
	assert dec_js.contains('__metadata("design:type", Function)')
	assert dec_js.contains('__metadata("design:paramtypes", [Boolean])')
	assert dec_js.contains('__metadata("design:returntype", void 0)')
	assert dec_js.contains('__metadata("design:paramtypes", [String, Number])')
}

fn test_wave5b_import_type_multiline_literal_and_buildinfo_conditions() {
	// 1. customConditions & allowArbitraryExtensions in BuildInfo options
	bi := emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			options: emit.compiler_options_to_build_info_map(&tsmod.CompilerOptions{
				allow_arbitrary_extensions: .ts_true
				custom_conditions:          []string{}
			})
		}
	}
	raw := bi.to_json()
	assert raw.contains('"allowArbitraryExtensions":true')
	assert raw.contains('"customConditions":[]')
	parsed := emit.parse_build_info(raw) or { panic(err) }
	assert parsed.to_json() == raw

	// 2. new_import_type_node prints import("./thing.js").Thing & import("fixture/fallback").Thing
	mut sf := parse_and_freeze('/proj_w5b/index.ts', 'export const a = 1;\n', .ts)
	defer {
		sf.free()
	}
	mut ctx := emit.new_emit_context(&sf)
	defer {
		ctx.free()
	}
	mut f := emit.new_emit_node_factory(ctx)
	imp_thing := f.new_import_type_node(false, f.new_literal_type_node(f.new_string_literal('./thing.js',
		false)), mem.nil_node_id, f.new_identifier('Thing'), mem.empty_node_list_id)
	imp_pkg := f.new_import_type_node(false, f.new_literal_type_node(f.new_string_literal('fixture/fallback',
		false)), mem.nil_node_id, f.new_identifier('Thing'), mem.empty_node_list_id)
	imp_typeof := f.new_import_type_node(true, f.new_literal_type_node(f.new_string_literal('./m',
		false)), mem.nil_node_id, f.new_identifier('Foo'), f.new_node_list([
		f.new_keyword_type_node(.string_keyword),
	]))
	mut pr := emit.new_printer(ctx, emit.PrinterOptions{}, 'index.d.ts', '/proj_w5b', true)
	pr.emit_node(imp_thing)
	assert pr.writer.text() == 'import("./thing.js").Thing'

	mut pr2 := emit.new_printer(ctx, emit.PrinterOptions{}, 'index.d.ts', '/proj_w5b', true)
	pr2.emit_node(imp_pkg)
	assert pr2.writer.text() == 'import("fixture/fallback").Thing'

	mut pr3 := emit.new_printer(ctx, emit.PrinterOptions{}, 'index.d.ts', '/proj_w5b', true)
	pr3.emit_node(imp_typeof)
	assert pr3.writer.text() == 'typeof import("./m").Foo<string>'

	// 3. Synthesized type_literal in .d.ts prints multiline matching tsc 7.1.2
	prop_sig := f.new_property_signature(mem.empty_node_list_id, f.new_identifier('value'),
		mem.nil_node_id, f.new_keyword_type_node(.string_keyword))
	tl := f.new_type_literal_node(f.new_node_list([prop_sig]))
	vdecl := f.new_variable_declaration(f.new_identifier('result'), mem.nil_node_id, tl,
		mem.nil_node_id)
	vlist := f.new_variable_declaration_list(f.new_node_list([vdecl]), ast.nf_const)
	vstmt := f.new_variable_statement(f.new_modifier_list([
		f.new_token(.export_keyword),
		f.new_token(.declare_keyword),
	]), vlist)
	mut pr4 := emit.new_printer(ctx, emit.PrinterOptions{}, 'index.d.ts', '/proj_w5b', true)
	pr4.emit_node(vstmt)
	assert pr4.writer.text() == 'export declare const result: {\n    value: string;\n};'
}

fn test_xxh3_128_content_hash_vectors() {
	assert emit.compute_content_hash('') == '99aa06d3014798d86001c324468d497f'
	assert emit.compute_content_hash('a') == 'a96faf705af16834e6c632b61e964e1f'
	assert emit.compute_content_hash('abcd') == '8d6b60383dfa90c21be79eecd1b1353d'
	assert emit.compute_content_hash('123456789') == '33119477ede5dcd5e9716427681d5860'
	assert emit.compute_content_hash('x'.repeat(100)) == 'add9998d55ed3962e18dc405a95cc094'
	assert emit.compute_content_hash('y'.repeat(200)) == '833cf59a501ae2a8661514be62296c9c'
	assert emit.compute_content_hash('z'.repeat(1200)) == 'b2672fff371b89846752691c58b33110'
	assert emit.compute_content_hash('export interface Box<T> { value: T }\nexport function wrap<T>(x: T): Box<T> { return { value: x }; }\n') == 'decd5644e0b0d417d05774640772a18c'
}

fn test_buildinfo_message_key_options_and_signatures_parity() {
	opts := tsmod.CompilerOptions{
		allow_js:                       .ts_true
		composite:                      .ts_true
		declaration:                    .ts_true
		emit_declaration_only:          .ts_true
		deduplicate_packages:           .ts_false
		isolated_modules:               .ts_false
		preserve_const_enums:           .ts_true
		jsx:                            .react
		jsx_factory:                    'A.create'
		jsx_fragment_factory:           'A.Fragment'
		module:                         .esnext
		module_resolution:              .bundler
		module_detection:               .legacy
		out_dir:                        './'
		root_dir:                       '..'
		strict:                         .ts_true
		strict_property_initialization: .ts_false
		target:                         .es2020
	}
	info := emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			file_names:                    ['../a.ts']
			file_infos:                    [emit.BuildInfoFileInfo{
				version:             emit.compute_content_hash('export const n: string = 1;')
				signature:           emit.compute_content_hash('export declare const n: string;')
				implied_node_format: .esnext
			}]
			root:                          [emit.BuildInfoRoot{
				start: 1
			}]
			options:                       emit.compiler_options_to_build_info_map(&opts)
			semantic_diagnostics_per_file: [
				emit.BuildInfoSemanticDiagnostic{
					diagnostics: emit.BuildInfoDiagnosticsOfFile{
						file_id:     1
						diagnostics: [
							emit.BuildInfoDiagnostic{
								pos:          13
								end:          14
								code:         2322
								category:     1
								message_text: "Type 'number' is not assignable to type 'string'."
							},
						]
					}
				},
			]
			emit_signatures:               [
				emit.BuildInfoEmitSignature{
					file_id:                 1
					differs_only_in_dts_map: true
				},
				emit.BuildInfoEmitSignature{
					file_id:            2
					signature:          'sig_opt'
					differs_in_options: true
				},
			]
		}
	}

	raw := info.to_json()
	assert raw.starts_with('{"version":"${emit.kestrel_compiler_version}","root":[1],"fileNames":["../a.ts"]')
	assert raw.contains('"messageKey":"Type_0_is_not_assignable_to_type_1_2322","messageArgs":["number","string"]')
	assert !raw.contains('"messageText"')
	assert raw.contains('"moduleDetection":2')
	assert raw.contains('"isolatedModules":false')
	assert raw.contains('"preserveConstEnums":true')
	assert raw.contains('"deduplicatePackages":false')
	assert raw.contains('"strictPropertyInitialization":false')
	assert raw.contains('"jsxFactory":"A.create"')
	assert raw.contains('"jsxFragmentFactory":"A.Fragment"')
	assert raw.contains('"allowJs":true')
	assert raw.contains('[1,[]]')
	assert raw.contains('[2,["sig_opt"]]')

	parsed := emit.parse_build_info(raw) or { panic(err) }
	assert parsed.to_json() == raw
	prog := parsed.program or { panic('expected program') }
	d := prog.semantic_diagnostics_per_file[0].diagnostics or { panic('expected diags') }
	assert d.diagnostics[0].message_key == 'Type_0_is_not_assignable_to_type_1_2322'
	assert d.diagnostics[0].message_args == ['number', 'string']
	assert d.diagnostics[0].message_text == "Type 'number' is not assignable to type 'string'."
	assert prog.emit_signatures[0].differs_only_in_dts_map
	assert prog.emit_signatures[1].differs_in_options
	assert prog.emit_signatures[1].signature == 'sig_opt'
}

fn test_printer_and_es_decorator_wave7_parity() {
	// 1. ExportDeclaration must not emit duplicate `export export`
	mut sf_exp := parse_and_freeze('/proj/src/reexp.ts', 'export { value };', .ts)
	defer {
		sf_exp.free()
	}
	opts_dts := tsmod.CompilerOptions{
		declaration:           .ts_true
		emit_declaration_only: .ts_true
		module:                .esnext
	}
	res_exp := emit.emit_source_file_syntax_only(&sf_exp, &opts_dts)
	assert res_exp.emitted_files.len == 1
	assert res_exp.emitted_files[0].text == 'export { value };\n'

	// 2. Detached comment-only file emits empty .d.ts
	mut sf_cmt := parse_and_freeze('/proj/src/cmt.ts', '// A file with no statements.\n', .ts)
	defer {
		sf_cmt.free()
	}
	res_cmt := emit.emit_source_file_syntax_only(&sf_cmt, &opts_dts)
	assert res_cmt.emitted_files.len == 1
	assert res_cmt.emitted_files[0].text == ''

	// 3. Exported decorated class with nullable metadata unwraps union to String
	dec_src := '@decorate\nexport class Result { constructor(value: string | null) {} }\n'
	mut sf_dec := parse_and_freeze('/proj/src/dec_null.ts', dec_src, .ts)
	defer {
		sf_dec.free()
	}
	opts_dec := tsmod.CompilerOptions{
		target:                  .es2020
		module:                  .esnext
		experimental_decorators: .ts_true
		emit_decorator_metadata: .ts_true
	}
	res_dec := emit.emit_source_file_syntax_only(&sf_dec, &opts_dec)
	assert res_dec.emitted_files.len == 1
	js := res_dec.emitted_files[0].text
	assert js.contains('let Result = class Result {')
	assert js.contains('__metadata("design:paramtypes", [String])')
	assert js.contains('export { Result };')
}

fn test_emit_context_list_slice_survives_list_nodes_realloc() {
	mut sf := parse_and_freeze('/proj/src/uaf_slice.ts', 'export const a = 1;', .ts)
	defer {
		sf.free()
	}
	mut ctx := emit.new_emit_context(&sf)
	defer {
		ctx.free()
	}
	mut f := emit.new_emit_node_factory(ctx)

	mut initial := []mem.NodeId{cap: 16}
	for i in 0 .. 16 {
		initial << f.new_identifier('id_${i}')
	}
	list_id := f.new_node_list(initial)
	items := ctx.list_slice(list_id)
	assert items.len == 16

	// Force emit_tree.list_nodes to reallocate repeatedly while `items` is still live.
	for idx, id in items {
		assert id == initial[idx]
		mut extra := []mem.NodeId{cap: 16}
		for j in 0 .. 16 {
			extra << f.new_identifier('grow_${idx}_${j}')
		}
		_ = f.new_node_list(extra)
		assert items[idx] == initial[idx]
		assert ctx.text_of(id) == 'id_${idx}'
	}
}

fn test_commonjs_and_es_emit_many_synthetic_exports_no_uaf() {
	mut src := ''
	for i in 0 .. 60 {
		src += 'export enum E${i} { A = ${i}, B }\n'
		src += 'export class C${i} { v: number = ${i}; }\n'
		src += 'export const v${i}: number = ${i};\n'
	}
	mut sf := parse_and_freeze('/proj/src/many_cjs.ts', src, .ts)
	defer {
		sf.free()
	}
	opts := tsmod.CompilerOptions{
		target:      .es2015
		module:      .commonjs
		declaration: .ts_true
		source_map:  .ts_true
		strict:      .ts_true
	}
	res := emit.emit_source_file_syntax_only(&sf, &opts)
	assert !res.emit_skipped
	assert res.emitted_files.len == 3
	mut js := ''
	mut dts := ''
	for ef in res.emitted_files {
		if ef.file_name.ends_with('.js') {
			js = ef.text
		} else if ef.file_name.ends_with('.d.ts') {
			dts = ef.text
		}
	}
	assert js.contains('exports.E59')
	assert js.contains('void 0;')
	assert js.contains('exports.C59 = C59;')
	assert js.contains('exports.v59 = 59;')
	assert dts.contains('export declare class C59')
}
