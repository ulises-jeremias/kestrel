module m5_emit_acceptance

import src.ast
import src.emit
import src.module as tsmod
import src.parser

fn parse_frozen_dts(file_name string, src string, sk ast.ScriptKind) ast.SourceFileData {
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path: file_name
	}, src, sk)
	sf.freeze()
	return sf
}

fn test_dts_isolated_declarations_strip_internal_and_export_empty_marker() {
	src := '
/** Public API */
export function add(a: number, b = 1): number {
	return a + b;
}

/** @internal */
export function internalHelper(): string {
	return "secret";
}

export const TAG = "v1" as const;
export const TUP = [1, "two", true] as const;

export interface Options {
	readonly debug?: boolean;
}

export class Client {
	constructor(public readonly endpoint: string, private token: string) {}
	get url(): string { return this.endpoint; }
}
'
	mut sf := parse_frozen_dts('/pkg/src/api.ts', src, .ts)
	defer {
		sf.free()
	}

	opts := tsmod.CompilerOptions{
		declaration: .ts_true
		isolated_declarations: .ts_true
		strip_internal: .ts_true
		emit_declaration_only: .ts_true
		declaration_dir: '/pkg/types'
		root_dir: '/pkg/src'
	}
	res := emit.emit_file(&sf, &opts, none, .all, '/pkg/src')
	assert !res.emit_skipped
	assert res.paths.declaration_file_path == '/pkg/types/api.d.ts'
	assert res.emitted_files.len == 1

	dts := res.emitted_files[0].text
	assert dts.contains('export declare function add(a: number, b?: number): number;')
	assert !dts.contains('internalHelper')
	assert dts.contains('export declare const TAG: "v1";')
	assert dts.contains('readonly [1, "two", true]')
	assert dts.contains('export interface Options')
	assert dts.contains('export declare class Client')
	assert dts.contains('readonly endpoint: string;')
	assert dts.contains('private token;')
	assert dts.contains('get url(): string;')

	// External module whose exports are all stripped (@internal) preserves `export {};`
	only_internal_src := '
import { x } from "./dep";
/** @internal */
export const hidden = x;
'
	mut sf_int := parse_frozen_dts('/pkg/src/internal_only.ts', only_internal_src, .ts)
	defer {
		sf_int.free()
	}
	res_int := emit.emit_file(&sf_int, &opts, none, .all, '/pkg/src')
	assert res_int.emitted_files.len == 1
	assert res_int.emitted_files[0].text.contains('export { };')
	assert !res_int.emitted_files[0].text.contains('hidden')
}

fn test_dts_dmts_dcts_no_emit_and_dts_input_skipped() {
	opts := tsmod.CompilerOptions{
		declaration: .ts_true
		out_dir: '/proj/dist'
		root_dir: '/proj/src'
	}

	mut sf_mts := parse_frozen_dts('/proj/src/mod.mts', 'export const m: number = 1;', .ts)
	defer {
		sf_mts.free()
	}
	res_mts := emit.emit_file(&sf_mts, &opts, none, .all, '/proj/src')
	assert res_mts.paths.declaration_file_path == '/proj/dist/mod.d.mts'
	assert res_mts.emitted_files.any(it.file_name == '/proj/dist/mod.d.mts'
		&& it.text.contains('export declare const m: number;'))

	mut sf_cts := parse_frozen_dts('/proj/src/mod.cts', 'export const c: string = "a";', .ts)
	defer {
		sf_cts.free()
	}
	res_cts := emit.emit_file(&sf_cts, &opts, none, .all, '/proj/src')
	assert res_cts.paths.declaration_file_path == '/proj/dist/mod.d.cts'
	assert res_cts.emitted_files.any(it.file_name == '/proj/dist/mod.d.cts'
		&& it.text.contains('export declare const c: string;'))

	// .d.ts input file must be skipped by emit
	mut sf_dts := parse_frozen_dts('/proj/src/ambient.d.ts', 'export declare const z: number;',
		.ts)
	defer {
		sf_dts.free()
	}
	assert sf_dts.is_declaration_file
	res_dts := emit.emit_file(&sf_dts, &opts, none, .all, '/proj/src')
	assert res_dts.emit_skipped
	assert res_dts.emitted_files.len == 0

	// noEmit skips emit
	no_emit_opts := tsmod.CompilerOptions{
		no_emit: .ts_true
		declaration: .ts_true
	}
	assert emit.emit_source_file_syntax_only(&sf_mts, &no_emit_opts).emit_skipped
}
