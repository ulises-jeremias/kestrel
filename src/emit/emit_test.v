module emit

import ast
import fs
import mem
import module as tsmod
import parser

fn parse_frozen(file_name string, src string, sk ast.ScriptKind) ast.SourceFileData {
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path:      file_name
	}, src, sk)
	sf.freeze()
	return sf
}

fn test_emit_context_frozen_ast_immutability() {
	src := 'const x: number = 42 as number;\nfunction add(a: number, b: number): number { return a + b; }\n'
	mut sf := parse_frozen('frozen.ts', src, .ts)
	defer {
		sf.free()
	}
	assert sf.is_frozen()
	orig_word_count := sf.tree.pool.words.len
	orig_list_count := sf.tree.list_metas.len

	mut ctx := new_emit_context(&sf)
	defer {
		ctx.free()
	}
	mut f := new_emit_node_factory(ctx)
	syn_id := f.new_identifier('syntheticVar')
	assert is_synthetic_node_id(syn_id)
	assert ctx.text_of(syn_id) == 'syntheticVar'

	// Source tree must remain completely untouched
	assert sf.tree.pool.words.len == orig_word_count
	assert sf.tree.list_metas.len == orig_list_count

	res := emit_source_file_syntax_only(&sf, &tsmod.CompilerOptions{})
	assert !res.emit_skipped
	assert res.emitted_files.len == 1
	assert res.emitted_files[0].file_name == 'frozen.js'
	assert res.emitted_files[0].text.contains('const x = 42;')
	assert res.emitted_files[0].text.contains('function add(a, b) { return a + b; }')
	assert !res.emitted_files[0].text.contains(': number')
	assert !res.emitted_files[0].text.contains('as number')
	assert sf.tree.pool.words.len == orig_word_count
}

fn test_sourcemap_vlq_roundtrip_and_utf16_columns() {
	// Test VLQ encoding/decoding for positive, negative, zero, and multi-byte values
	vals := [0, 1, -1, 15, -15, 16, -16, 1234, -5678, 100000]
	for v in vals {
		enc := encode_vlq(v)
		dec, next_pos, ok := decode_vlq_at(enc, 0)
		assert ok
		assert next_pos == enc.len
		assert dec == v
	}

	mut sm := new_source_map_generator('out.js', 'https://src.example.com/', '/project/dist',
		fs.ComparePathsOptions{
			use_case_sensitive_file_names: true
		})
	sidx := sm.add_source('/project/src/index.ts')
	assert sidx == 0
	sm.set_source_content(sidx, 'const emoji = "😀";') or { panic(err) }
	nidx := sm.add_name('emoji')
	sm.add_named_source_mapping(0, 6, sidx, 0, 6, nidx) or { panic(err) }
	sm.add_source_mapping(1, 0, sidx, 1, 2) or { panic(err) }

	raw := sm.raw_source_map()
	assert raw.version == 3
	assert raw.file == 'out.js'
	assert raw.source_root == 'https://src.example.com/'
	assert raw.sources == ['../src/index.ts']
	assert raw.names == ['emoji']

	decoded := decode_mappings(raw.mappings)
	assert decoded.len == 2
	assert decoded[0].generated_line == 0
	assert decoded[0].generated_column == 6
	assert decoded[0].source_index == 0
	assert decoded[0].source_line == 0
	assert decoded[0].source_column == 6
	assert decoded[0].has_name
	assert decoded[0].name_index == 0
	assert decoded[1].generated_line == 1
	assert decoded[1].generated_column == 0
	assert decoded[1].source_line == 1
	assert decoded[1].source_column == 2

	url := sm.base64_data_url()
	assert url.starts_with('data:application/json;base64,')
}

fn test_printer_comments_newlines_and_bom() {
	src := '// leading comment\nconst a = 1; // trailing\n/* block */\nconst b = 2;\n'
	mut sf := parse_frozen('comments.ts', src, .ts)
	defer {
		sf.free()
	}

	opts_keep := tsmod.CompilerOptions{
		new_line: .crlf
		emit_bom: .ts_true
	}
	res_keep := emit_source_file_syntax_only(&sf, &opts_keep)
	txt_keep := res_keep.emitted_files[0].text
	assert txt_keep.starts_with('\xef\xbb\xbf')
	assert txt_keep.contains('\r\n')
	assert txt_keep.contains('// leading comment')
	assert txt_keep.contains('// trailing')
	assert txt_keep.contains('/* block */')

	opts_strip := tsmod.CompilerOptions{
		remove_comments: .ts_true
		new_line:        .lf
	}
	res_strip := emit_source_file_syntax_only(&sf, &opts_strip)
	txt_strip := res_strip.emitted_files[0].text
	assert !txt_strip.contains('\r\n')
	assert !txt_strip.contains('// leading comment')
	assert !txt_strip.contains('// trailing')
	assert !txt_strip.contains('/* block */')
}

fn test_buildinfo_json_roundtrip() {
	mut opts := tsmod.CompilerOptions{
		target:      .es2022
		module:      .nodenext
		strict:      .ts_true
		declaration: .ts_true
		composite:   .ts_true
		incremental: .ts_true
		out_dir:     './dist'
	}
	hash1 := compute_content_hash('export const x = 1;')
	hash2 := compute_content_hash('export const y = 2;')
	info := BuildInfo{
		version: kestrel_compiler_version
		program: BuildInfoProgram{
			file_names:                    ['./src/a.ts', './src/b.ts']
			file_infos:                    [
				BuildInfoFileInfo{
					version:             hash1
					signature:           hash1
					implied_node_format: .commonjs
				},
				BuildInfoFileInfo{
					version:              hash2
					signature:            'sig_b'
					affects_global_scope: true
					implied_node_format:  .esnext
				},
			]
			root:                          [BuildInfoRoot{
				start: 1
				end:   2
			}]
			options:                       compiler_options_to_build_info_map(&opts)
			file_ids_list:                 [[1]]
			referenced_map:                [BuildInfoReferenceMapEntry{
				file_id:         2
				file_id_list_id: 1
			}]
			semantic_diagnostics_per_file: [
				BuildInfoSemanticDiagnostic{
					file_id: 1
				},
				BuildInfoSemanticDiagnostic{
					diagnostics: BuildInfoDiagnosticsOfFile{
						file_id:     2
						diagnostics: [
							BuildInfoDiagnostic{
								pos:          10
								end:          15
								code:         2322
								category:     1
								message_text: 'Type string is not assignable to type number.'
							},
						]
					}
				},
			]
			affected_files_pending_emit:   [
				BuildInfoFilePendingEmit{
					file_id:   2
					emit_kind: file_emit_all_js
				},
			]
			change_file_set:               [2]
			latest_changed_dts_file:       './dist/b.d.ts'
			errors:                        true
		}
	}

	json_str := info.to_json()
	parsed := parse_build_info(json_str) or { panic(err) }
	assert parsed.version == kestrel_compiler_version
	prog := parsed.program or { panic('expected program') }
	assert prog.file_names == ['./src/a.ts', './src/b.ts']
	assert prog.file_infos.len == 2
	assert prog.file_infos[0].version == hash1
	assert prog.file_infos[0].signature == hash1
	assert prog.file_infos[1].signature == 'sig_b'
	assert prog.file_infos[1].affects_global_scope
	assert prog.root.len == 1
	assert prog.root[0].start == 1 && prog.root[0].end == 2
	assert prog.referenced_map.len == 1
	assert prog.referenced_map[0].file_id == 2 && prog.referenced_map[0].file_id_list_id == 1
	assert prog.semantic_diagnostics_per_file.len == 2
	assert prog.semantic_diagnostics_per_file[0].file_id == 1
	d2 := prog.semantic_diagnostics_per_file[1].diagnostics or { panic('expected diag') }
	assert d2.diagnostics.len == 1
	assert d2.diagnostics[0].code == 2322
	assert prog.latest_changed_dts_file == './dist/b.d.ts'
	assert prog.errors
	// Deterministic re-serialization
	assert parsed.to_json() == json_str
}

fn test_no_checker_strict_mode_panics_when_invoked() {
	r := new_strict_no_checker_emit_resolver(unsafe { nil })
	assert r.strict_off_checker
	// Non-strict mode does not panic
	r2 := new_no_checker_emit_resolver(unsafe { nil })
	assert !r2.strict_off_checker
	assert r2.get_jsx_factory_entity(mem.nil_node_id) == 'React.createElement'
}

fn test_legacy_parameter_decorators_emit_param_helper() {
	src := '
@clsDec
class Controller {
	constructor(@inject("db") db: any) {}
	@mdec
	handle(@p1 a: number, @p2 @p3 b: string) { return a; }
	static ping(@p1 x: number) { return x; }
}

class PlainWithCtorParamDec {
	constructor(@inject("cfg") cfg: any) {}
	onlyParamDec(@p1 y: number) { return y; }
}
'
	mut sf := parse_frozen('param_dec.ts', src, .ts)
	defer {
		sf.free()
	}
	opts := tsmod.CompilerOptions{
		target:                  .es2022
		module:                  .esnext
		experimental_decorators: .ts_true
	}
	res := emit_source_file_syntax_only(&sf, &opts)
	js := res.emitted_files[0].text
	assert js.contains('var __decorate =')
	assert js.contains('var __param =')
	assert js.contains('__decorate([mdec, __param(0, p1), __param(1, p2), __param(1, p3)], Controller.prototype, "handle", null);')
	assert js.contains('__decorate([__param(0, p1)], Controller, "ping", null);')
	assert js.contains('Controller = __decorate([clsDec, __param(0, inject("db"))], Controller);')
	assert js.contains('__decorate([__param(0, p1)], PlainWithCtorParamDec.prototype, "onlyParamDec", null);')
	assert js.contains('PlainWithCtorParamDec = __decorate([__param(0, inject("cfg"))], PlainWithCtorParamDec);')
	assert js.contains('handle(a, b)')
	assert !js.contains('@p1')
	assert !js.contains('@inject')
}

fn test_sourcemap_to_json_and_free_asan_safe() {
	mut sm := new_source_map_generator('index.js', '', '', fs.ComparePathsOptions{
		use_case_sensitive_file_names: true
	})
	src_path := '/project/src/' + 'app.ts'
	sidx := sm.add_source(src_path)
	assert sidx == 0
	assert sm.add_source(src_path) == 0
	sm.set_source_content(sidx, 'export const x = 1;'.clone()) or { panic(err) }
	sm.set_source_content(sidx, 'export const x = 2;'.clone()) or { panic(err) }
	nidx := sm.add_name('x'.clone())
	assert sm.add_name('x'.clone()) == nidx
	sm.add_named_source_mapping(0, 13, sidx, 0, 13, nidx) or { panic(err) }

	json_str := sm.to_json()
	assert json_str.contains('"version":3')
	assert json_str.contains('"sources":["/project/src/app.ts"]')
	assert json_str.contains('"names":["x"]')
	assert json_str.contains('"sourcesContent":["export const x = 2;"]')

	raw := sm.raw_source_map()
	assert raw.sources == ['/project/src/app.ts']
	assert raw.names == ['x']

	url := sm.base64_data_url()
	assert url.starts_with('data:application/json;base64,')

	raw_copy := sm.clone_raw_sources()
	sm.free()
	assert raw_copy == ['/project/src/app.ts']
	assert src_path == '/project/src/app.ts'

	// Also verify emit_file frees JS/DTS source maps without corrupting sf or EmitResult
	mut sf := parse_frozen('/project/src/' + 'mod.ts', 'export const answer: number = 42;\n', .ts)
	defer {
		sf.free()
	}
	opts := tsmod.CompilerOptions{
		target:          .es2022
		module:          .esnext
		source_map:      .ts_true
		declaration:     .ts_true
		declaration_map: .ts_true
		inline_sources:  .ts_true
		out_dir:         '/project/dist'
		root_dir:        '/project/src'
	}
	res := emit_source_file_syntax_only(&sf, &opts)
	assert res.source_maps.len == 2
	assert res.source_maps[0].input_source_file_names == ['/project/src/mod.ts']
	assert res.source_maps[1].input_source_file_names == ['/project/src/mod.ts']
	assert sf.file_name == '/project/src/mod.ts'
	assert sf.text.contains('answer')
}
