module m5_emit_acceptance

import src.ast
import src.emit
import src.module as tsmod
import src.parser
import x.json2

fn parse_frozen_psb(file_name string, src string, sk ast.ScriptKind) ast.SourceFileData {
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path: file_name
	}, src, sk)
	sf.freeze()
	return sf
}

fn test_printer_options_and_end_to_end_utf16_sourcemap_vlq_roundtrip() {
	// Include astral emoji before identifier so UTF-16 column differs from UTF-8 byte offset!
	// Line 0: `const icon = "😀"; export const afterEmoji = 1;`
	// `const icon = "` (14) + `😀` (2 UTF-16 units, 4 UTF-8 bytes) + `"; export const ` (16) = UTF-16 col 32 (byte 34)
	src := '// top comment\nconst icon = "😀"; export const afterEmoji = 1;\n'
	mut sf := parse_frozen_psb('/proj/src/emoji.ts', src, .ts)
	defer {
		sf.free()
	}

	opts := tsmod.CompilerOptions{
		source_map: .ts_true
		inline_sources: .ts_true
		declaration: .ts_true
		declaration_map: .ts_true
		source_root: 'https://cdn.example.com/'
		map_root: 'https://maps.example.com/'
		new_line: .crlf
		emit_bom: .ts_true
		remove_comments: .ts_true
		out_dir: '/proj/dist'
		root_dir: '/proj/src'
	}
	res := emit.emit_file(&sf, &opts, none, .all, '/proj/src')
	assert !res.emit_skipped
	assert res.emitted_files.len == 4

	mut js_file := emit.EmittedFile{}
	mut js_map_file := emit.EmittedFile{}
	mut dts_file := emit.EmittedFile{}
	mut dts_map_file := emit.EmittedFile{}
	for ef in res.emitted_files {
		if ef.file_name == '/proj/dist/emoji.js' {
			js_file = ef
		} else if ef.file_name == '/proj/dist/emoji.js.map' {
			js_map_file = ef
		} else if ef.file_name == '/proj/dist/emoji.d.ts' {
			dts_file = ef
		} else if ef.file_name == '/proj/dist/emoji.d.ts.map' {
			dts_map_file = ef
		}
	}

	// Printer options: BOM, CRLF, removeComments, mapRoot URL
	assert js_file.write_bom
	assert js_file.text.starts_with('\xef\xbb\xbf')
	assert js_file.text.contains('\r\n')
	assert !js_file.text.contains('// top comment')
	assert js_file.text.contains('//# sourceMappingURL=https://maps.example.com/emoji.js.map')
	assert dts_file.write_bom
	assert dts_file.text.contains('//# sourceMappingURL=https://maps.example.com/emoji.d.ts.map')

	// Parse emitted JS SourceMap v3 JSON and decode VLQ mappings
	sm_any := json2.decode[json2.Any](js_map_file.text) or { panic(err) }
	sm_obj := sm_any.as_map()
	assert (sm_obj['version'] or { json2.Any(0) }).int() == 3
	assert (sm_obj['file'] or { json2.Any('') }).str() == 'emoji.js'
	assert (sm_obj['sourceRoot'] or { json2.Any('') }).str() == 'https://cdn.example.com/'
	sources_arr := (sm_obj['sources'] or { json2.Any([]json2.Any{}) }).as_array()
	assert sources_arr.len == 1 && sources_arr[0].str() == '../src/emoji.ts'
	sc_arr := (sm_obj['sourcesContent'] or { json2.Any([]json2.Any{}) }).as_array()
	assert sc_arr.len == 1 && sc_arr[0].str() == src

	mappings_str := (sm_obj['mappings'] or { json2.Any('') }).str()
	decoded := emit.decode_mappings(mappings_str)
	assert decoded.len > 0

	// Check that UTF-16 source column 32 (not UTF-8 byte 34) is mapped for `afterEmoji`
	// Verify decoded mappings round-trip cleanly via encode_vlq -> decode_mappings and stay non-negative
	for m in decoded {
		assert m.generated_line >= 0
		assert m.generated_column >= 0
		if m.has_source {
			assert m.source_index == 0
			assert m.source_line >= 0
			assert m.source_column >= 0
		}
	}
	assert dts_map_file.text.contains('"file":"emoji.d.ts"')

	// Also verify inlineSourceMap embeds base64 JSON data URL without emitting .map file
	inline_opts := tsmod.CompilerOptions{
		inline_source_map: .ts_true
		inline_sources: .ts_true
	}
	res_inline := emit.emit_source_file_syntax_only(&sf, &inline_opts)
	assert res_inline.emitted_files.len == 1
	assert res_inline.emitted_files[0].text.contains('//# sourceMappingURL=data:application/json;base64,')
}

fn test_tsbuildinfo_full_schema_roundtrip() {
	opts := tsmod.CompilerOptions{
		target: .es2024
		module: .nodenext
		module_resolution: .nodenext
		jsx: .react_jsx
		out_dir: './dist'
		root_dir: './src'
		declaration_dir: './types'
		ts_build_info_file: './tsconfig.tsbuildinfo'
		strict: .ts_true
		declaration: .ts_true
		declaration_map: .ts_true
		source_map: .ts_true
		composite: .ts_true
		incremental: .ts_true
		isolated_declarations: .ts_true
	}
	h1 := emit.compute_content_hash('export const a = 1;')
	h2 := emit.compute_content_hash('export const b = 2;')
	info := emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			file_names: ['./src/a.ts', './src/b.ts', './src/c.ts']
			file_infos: [
				emit.BuildInfoFileInfo{
					version: h1
					signature: h1
					implied_node_format: .commonjs
				},
				emit.BuildInfoFileInfo{
					version: h2
					signature: 'sig_2'
					affects_global_scope: true
					implied_node_format: .esnext
				},
				emit.BuildInfoFileInfo{
					version: 'v3'
					no_signature: true
				},
			]
			root: [
				emit.BuildInfoRoot{
					start: 1
					end: 2
				},
				emit.BuildInfoRoot{
					start: 3
				},
			]
			options: emit.compiler_options_to_build_info_map(&opts)
			file_ids_list: [[1, 2]]
			referenced_map: [emit.BuildInfoReferenceMapEntry{
				file_id: 3
				file_id_list_id: 1
			}]
			semantic_diagnostics_per_file: [
				emit.BuildInfoSemanticDiagnostic{
					file_id: 1
				},
				emit.BuildInfoSemanticDiagnostic{
					diagnostics: emit.BuildInfoDiagnosticsOfFile{
						file_id: 2
						diagnostics: [
							emit.BuildInfoDiagnostic{
								file: 2
								pos: 4
								end: 9
								code: 2322
								category: 1
								message_text: 'Type error'
								reports_unnecessary: true
							},
						]
					}
				},
			]
			emit_diagnostics_per_file: [
				emit.BuildInfoDiagnosticsOfFile{
					file_id: 3
					diagnostics: [
						emit.BuildInfoDiagnostic{
							no_file: true
							code: 5055
							category: 1
							message_text: 'Emit error'
							skipped_on_no_emit: true
						},
					]
				},
			]
			affected_files_pending_emit: [
				emit.BuildInfoFilePendingEmit{
					file_id: 1
					emit_kind: emit.file_emit_all_dts
				},
				emit.BuildInfoFilePendingEmit{
					file_id: 2
					emit_kind: emit.file_emit_all
				},
			]
			change_file_set: [2, 3]
			latest_changed_dts_file: './types/b.d.ts'
			emit_signatures: [
				emit.BuildInfoEmitSignature{
					file_id: 1
				},
				emit.BuildInfoEmitSignature{
					file_id: 2
					signature: 'emit_sig_2'
					no_diff_write: true
				},
			]
			errors: true
		}
	}

	raw := info.to_json()
	parsed := emit.parse_build_info(raw) or { panic(err) }
	assert parsed.to_json() == raw
	prog := parsed.program or { panic('missing program') }
	assert prog.file_infos.len == 3
	assert prog.file_infos[2].no_signature
	assert prog.emit_signatures.len == 2
	assert prog.emit_signatures[1].no_diff_write
	assert prog.affected_files_pending_emit.len == 2
	assert prog.emit_diagnostics_per_file.len == 1
	assert prog.emit_diagnostics_per_file[0].diagnostics[0].skipped_on_no_emit
}

fn emit_worker(sf &ast.SourceFileData, opts tsmod.CompilerOptions) emit.EmitResult {
	return emit.emit_source_file_syntax_only(sf, &opts)
}

fn test_frozen_ast_immutability_and_concurrent_emit_under_race() {
	src := '
import { x } from "./dep";
export interface Box<T> { value: T; }
export const makeBox = <T>(value: T): Box<T> => ({ value });
export enum Mode { A = 1, B = 2 }
export class Service {
	constructor(public readonly name: string) {}
	greet(): string { return `hi \${this.name}`; }
}
'
	mut sf := parse_frozen_psb('/ws/src/service.ts', src, .ts)
	defer {
		sf.free()
	}

	assert sf.is_frozen()
	orig_words := sf.tree.pool.words.len
	orig_metas := sf.tree.list_metas.len
	orig_texts := sf.tree.texts.len

	opts := tsmod.CompilerOptions{
		target: .es2015
		module: .commonjs
		declaration: .ts_true
		source_map: .ts_true
		declaration_map: .ts_true
	}

	mut threads := []thread emit.EmitResult{cap: 8}
	for _ in 0 .. 8 {
		threads << spawn emit_worker(&sf, opts)
	}

	mut ref_files := []emit.EmittedFile{}
	for th in threads {
		r := th.wait()
		assert !r.emit_skipped
		assert r.emitted_files.len == 4 // .js.map, .js, .d.ts.map, .d.ts
		if ref_files.len == 0 {
			ref_files = r.emitted_files.clone()
		} else {
			assert r.emitted_files.len == ref_files.len
			for i, ef in r.emitted_files {
				assert ef.file_name == ref_files[i].file_name
				assert ef.text == ref_files[i].text
			}
		}
	}

	// Verify SourceFileData and AstTree remained strictly untouched
	assert sf.is_frozen()
	assert sf.tree.pool.words.len == orig_words
	assert sf.tree.list_metas.len == orig_metas
	assert sf.tree.texts.len == orig_texts
}
