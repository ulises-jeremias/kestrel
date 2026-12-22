module m5_emit_acceptance

import src.ast
import src.emit
import src.mem
import src.module as tsmod
import src.parser

fn parse_frozen(file_name string, src string, sk ast.ScriptKind) ast.SourceFileData {
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path: file_name
	}, src, sk)
	sf.freeze()
	return sf
}

struct TestConstEnumResolver {
	inner emit.NoCheckerEmitResolver
}

fn (r &TestConstEnumResolver) is_referenced_alias_declaration(node mem.NodeId) bool {
	return r.inner.is_referenced_alias_declaration(node)
}

fn (r &TestConstEnumResolver) is_value_alias_declaration(node mem.NodeId) bool {
	return r.inner.is_value_alias_declaration(node)
}

fn (r &TestConstEnumResolver) is_top_level_value_import_equals_with_entity_name(node mem.NodeId) bool {
	return r.inner.is_top_level_value_import_equals_with_entity_name(node)
}

fn (r &TestConstEnumResolver) get_referenced_export_container(node mem.NodeId, prefix_locals bool) string {
	return r.inner.get_referenced_export_container(node, prefix_locals)
}

fn (r &TestConstEnumResolver) get_referenced_import_declaration(node mem.NodeId) mem.NodeId {
	return r.inner.get_referenced_import_declaration(node)
}

fn (r &TestConstEnumResolver) get_external_module_file_name(node mem.NodeId) string {
	return r.inner.get_external_module_file_name(node)
}

fn (r &TestConstEnumResolver) get_effective_declaration_flags(node mem.NodeId, flags ast.ModifierFlags) ast.ModifierFlags {
	return r.inner.get_effective_declaration_flags(node, flags)
}

fn (r &TestConstEnumResolver) get_resolution_mode_override(node mem.NodeId) tsmod.ResolutionMode {
	return r.inner.get_resolution_mode_override(node)
}

fn (r &TestConstEnumResolver) get_type_reference_serialization_kind(name mem.NodeId, serial_scope mem.NodeId) emit.TypeReferenceSerializationKind {
	return r.inner.get_type_reference_serialization_kind(name, serial_scope)
}

fn (r &TestConstEnumResolver) get_constant_value(node mem.NodeId) emit.ConstantValue {
	if !isnil(r.inner.ctx) && r.inner.ctx.kind(node) == .property_access_expression {
		base := r.inner.ctx.expression_of(node)
		prop := r.inner.ctx.name_of(node)
		if r.inner.ctx.text_of(base) == 'ConstDir' && r.inner.ctx.text_of(prop) == 'Up' {
			return emit.ConstantValue{
				kind: .string_val
				str_val: 'UP'
				raw: 'UP'
			}
		}
		if r.inner.ctx.text_of(base) == 'ConstDir' && r.inner.ctx.text_of(prop) == 'Code' {
			return emit.ConstantValue{
				kind: .number_val
				num_val: 7
				raw: '7'
			}
		}
	}
	return emit.ConstantValue{}
}

fn (r &TestConstEnumResolver) get_enum_member_value(node mem.NodeId) emit.ConstantValue {
	return r.inner.get_enum_member_value(node)
}

fn (r &TestConstEnumResolver) get_jsx_factory_entity(location mem.NodeId) string {
	return r.inner.get_jsx_factory_entity(location)
}

fn (r &TestConstEnumResolver) get_jsx_fragment_factory_entity(location mem.NodeId) string {
	return r.inner.get_jsx_fragment_factory_entity(location)
}

fn (r &TestConstEnumResolver) is_symbol_accessible(symbol mem.SymbolId, enclosing_decl mem.NodeId, meaning u32, compute_aliases bool) emit.SymbolAccessibilityResult {
	return r.inner.is_symbol_accessible(symbol, enclosing_decl, meaning, compute_aliases)
}

fn (r &TestConstEnumResolver) is_entity_name_visible(entity_name mem.NodeId, enclosing_decl mem.NodeId) emit.SymbolAccessibilityResult {
	return r.inner.is_entity_name_visible(entity_name, enclosing_decl)
}

fn (r &TestConstEnumResolver) is_declaration_visible(node mem.NodeId) bool {
	return r.inner.is_declaration_visible(node)
}

fn (r &TestConstEnumResolver) is_implementation_of_overload(node mem.NodeId) bool {
	return r.inner.is_implementation_of_overload(node)
}

fn (r &TestConstEnumResolver) is_expando_function_declaration(node mem.NodeId) bool {
	return r.inner.is_expando_function_declaration(node)
}

fn (r &TestConstEnumResolver) is_literal_const_declaration(node mem.NodeId) bool {
	return r.inner.is_literal_const_declaration(node)
}

fn (r &TestConstEnumResolver) is_late_bound(node mem.NodeId) bool {
	return r.inner.is_late_bound(node)
}

fn (r &TestConstEnumResolver) is_optional_parameter(node mem.NodeId) bool {
	return r.inner.is_optional_parameter(node)
}

fn (r &TestConstEnumResolver) is_import_required_by_augmentation(decl mem.NodeId) bool {
	return r.inner.is_import_required_by_augmentation(decl)
}

fn (r &TestConstEnumResolver) create_type_of_declaration(mut ctx emit.EmitContext, decl mem.NodeId, enclosing mem.NodeId, flags emit.NodeBuilderFlags) mem.NodeId {
	return r.inner.create_type_of_declaration(mut ctx, decl, enclosing, flags)
}

fn (r &TestConstEnumResolver) create_return_type_of_signature(mut ctx emit.EmitContext, sig_decl mem.NodeId, enclosing mem.NodeId, flags emit.NodeBuilderFlags) mem.NodeId {
	return r.inner.create_return_type_of_signature(mut ctx, sig_decl, enclosing, flags)
}

fn (r &TestConstEnumResolver) create_type_parameters_of_signature(mut ctx emit.EmitContext, sig_decl mem.NodeId, enclosing mem.NodeId, flags emit.NodeBuilderFlags) []mem.NodeId {
	return r.inner.create_type_parameters_of_signature(mut ctx, sig_decl, enclosing, flags)
}

fn (r &TestConstEnumResolver) create_literal_const_value(mut ctx emit.EmitContext, node mem.NodeId) mem.NodeId {
	return r.inner.create_literal_const_value(mut ctx, node)
}

fn (r &TestConstEnumResolver) create_type_of_expression(mut ctx emit.EmitContext, expr mem.NodeId, enclosing mem.NodeId, flags emit.NodeBuilderFlags) mem.NodeId {
	return r.inner.create_type_of_expression(mut ctx, expr, enclosing, flags)
}

fn test_ts_erasure_overloads_const_enum_and_namespace_merging() {
	src := '
import type { OnlyType } from "./types";
import { type InlineType, runtimeFn } from "./rt";
export type { OnlyType };

interface Shape { area(): number; }
type StrOrNum = string | number;
declare const ENV: string;
declare module "ambient-mod" { export const z: number; }

function combine(a: number, b: number): number;
function combine(a: string, b: string): string;
function combine(a: StrOrNum, b: StrOrNum): StrOrNum {
	return (a as any) + (b as any);
}

abstract class Base {
	abstract id: string;
	abstract compute(x: number): number;
}

class Impl extends Base implements Shape {
	id: string = "1";
	constructor(public readonly x: number, protected y: number = 2) {
		super();
	}
	compute(v: number): number { return v + this.x; }
	area(): number { return this.x * this.y; }
}

export enum Status {
	Idle,
	Active = 10,
	Done,
	Label = "done"
}

const enum ConstDir {
	Up = "UP",
	Code = 7
}

export namespace Merged.Sub {
	export const a: number = 1;
}
export namespace Merged.Sub {
	export const b: number = 2;
	export function sum(): number { return a + b; }
}

const r1 = (<number>runtimeFn())! satisfies number;
const d1 = ConstDir.Up;
const d2 = ConstDir.Code;
'
	mut sf := parse_frozen('erasure_full.ts', src, .ts)
	defer {
		sf.free()
	}

	mut ctx := emit.new_emit_context(&sf)
	defer {
		ctx.free()
	}
	resolver := TestConstEnumResolver{
		inner: emit.new_no_checker_emit_resolver(ctx)
	}
	opts := tsmod.CompilerOptions{
		target: .es2022
		module: .esnext
	}
	res := emit.emit_file(&sf, &opts, emit.EmitResolver(resolver), .js, '')
	js := res.emitted_files[0].text

	// Complete erasure of TS-only syntax
	assert !js.contains('import type')
	assert !js.contains('export type')
	assert !js.contains('InlineType')
	assert !js.contains('interface Shape')
	assert !js.contains('type StrOrNum')
	assert !js.contains('declare const')
	assert !js.contains('declare module')
	assert !js.contains('function combine(a: number')
	assert !js.contains('abstract ')
	assert !js.contains('implements Shape')
	assert !js.contains('satisfies ')
	assert !js.contains('<number>')
	assert !js.contains('const enum ConstDir')

	// Runtime emissions preserved
	assert js.contains('import { runtimeFn } from "./rt";')
	assert js.contains('function combine(a, b)')
	assert js.contains('this.x = x;')
	assert js.contains('this.y = y;')
	assert js.contains('Status[Status["Idle"] = 0] = "Idle";')
	assert js.contains('Status[Status["Active"] = 10] = "Active";')
	assert js.contains('Status[Status["Done"] = 11] = "Done";')
	assert js.contains('Status["Label"] = "done";')
	assert js.contains('const d1 = "UP";')
	assert js.contains('const d2 = 7;')
	assert js.contains('export var Merged;')
	assert js.contains('Merged.Sub')
	assert js.contains('Sub.a = a;')
	assert js.contains('Sub.b = b;')
	assert js.contains('Sub.sum = sum;')
}

fn test_decorators_using_await_using_and_es2020_es2015_es5_downleveling() {
	// 1. Legacy decorators + await using + ES2015 downlevel
	src := '
function dec(t: any, k?: any) {}

@dec
class Service {
	@dec
	run(@dec x: number) { return x; }
}

async function work(obj: any) {
	await using conn = getConn();
	const v = obj?.a?.b ?? "fallback";
	let c: any = null;
	c ??= v;
	return await Promise.resolve(c);
}
'
	mut sf := parse_frozen('dec_using.ts', src, .ts)
	defer {
		sf.free()
	}

	// ES2020 keeps ?. and ?? natively, while lowering `await using` and decorators
	opts_2020 := tsmod.CompilerOptions{
		target: .es2020
		module: .esnext
		experimental_decorators: .ts_true
	}
	js_2020 := emit.emit_source_file_syntax_only(&sf, &opts_2020).emitted_files[0].text
	assert js_2020.contains('__decorate')
	assert js_2020.contains('__decorate([dec], Service.prototype, "run"')
	assert js_2020.contains('__decorate([dec], Service)')
	assert (emit.get_emit_helper('__param') or { panic('missing __param helper') }).text.contains('var __param =')
	assert js_2020.contains('__addDisposableResource')
	assert js_2020.contains('__disposeResources')
	assert js_2020.contains('true)') // await using async=true
	assert js_2020.contains('obj?.a?.b ?? "fallback"')

	// ES2015 lowers ?. and ?? and async/await (__awaiter)
	opts_2015 := tsmod.CompilerOptions{
		target: .es2015
		module: .es2015
		experimental_decorators: .ts_true
	}
	js_2015 := emit.emit_source_file_syntax_only(&sf, &opts_2015).emitted_files[0].text
	assert js_2015.contains('__awaiter')
	assert !js_2015.contains('obj?.a')
	assert !js_2015.contains('??=')

	// ES5 lowers classes, arrows, for-of, spread, templates
	es5_src := '
const nums = [1, ...[2, 3]];
const obj = { ...{ a: 1 }, b: 2 };
const fn1 = (n: number) => `val=\${n}`;
for (const n of nums) { fn1(n); }
'
	mut sf_es5 := parse_frozen('es5_only.ts', es5_src, .ts)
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
	assert js_es5.contains('function (n)')
	assert js_es5.contains('"val=".concat(n)')
	assert js_es5.contains('.length;')

	// 2. ES decorators (experimentalDecorators: false)
	es_dec_src := '
function trace(v: any, ctx: any) { return v; }
@trace
class Repo {
	@trace
	accessor count = 1;
}
'
	mut sf_esdec := parse_frozen('es_dec.ts', es_dec_src, .ts)
	defer {
		sf_esdec.free()
	}
	opts_esdec := tsmod.CompilerOptions{
		target: .es2022
		module: .esnext
		experimental_decorators: .ts_false
	}
	js_esdec := emit.emit_source_file_syntax_only(&sf_esdec, &opts_esdec).emitted_files[0].text
	assert js_esdec.contains('__esDecorate')
	assert js_esdec.contains('__runInitializers')
}
