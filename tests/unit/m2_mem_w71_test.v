module main

import src.ast
import src.emit
import src.mem
import src.scanner
import x.json2

fn test_w71_buildinfo_write_fields_json_outlined_parity() {
	bi := emit.BuildInfo{
		version: emit.kestrel_compiler_version
		program: emit.BuildInfoProgram{
			errors:                        true
			file_names:                    ['a.ts', 'b.ts']
			file_infos:                    [
				emit.BuildInfoFileInfo{
					version:   'v1'
					signature: 's1'
				},
				emit.BuildInfoFileInfo{
					version:      'v2'
					no_signature: true
				},
			]
			root:                          [
				emit.BuildInfoRoot{
					start: 1
					end:   2
				},
			]
			options:                       {
				'strict': json2.Any(true)
			}
			file_ids_list:                 [[1, 2]]
			referenced_map:                [
				emit.BuildInfoReferenceMapEntry{
					file_id:         1
					file_id_list_id: 1
				},
			]
			semantic_diagnostics_per_file: [
				emit.BuildInfoSemanticDiagnostic{
					file_id: 1
				},
				emit.BuildInfoSemanticDiagnostic{
					diagnostics: emit.BuildInfoDiagnosticsOfFile{
						file_id:     2
						diagnostics: [
							emit.BuildInfoDiagnostic{
								file:         2
								pos:          0
								end:          3
								code:         2322
								category:     1
								message_text: 'Type mismatch'
							},
						]
					}
				},
			]
			emit_diagnostics_per_file:     [
				emit.BuildInfoDiagnosticsOfFile{
					file_id:     2
					diagnostics: []
				},
			]
			change_file_set:               [2]
			affected_files_pending_emit:   [
				emit.BuildInfoFilePendingEmit{
					file_id:   1
					emit_kind: emit.file_emit_none
				},
				emit.BuildInfoFilePendingEmit{
					file_id:   2
					emit_kind: emit.file_emit_all_dts
				},
				emit.BuildInfoFilePendingEmit{
					file_id:   3
					emit_kind: emit.file_emit_js
				},
			]
			latest_changed_dts_file:       'b.d.ts'
			emit_signatures:               [
				emit.BuildInfoEmitSignature{
					file_id: 1
				},
				emit.BuildInfoEmitSignature{
					file_id:                 2
					differs_only_in_dts_map: true
				},
				emit.BuildInfoEmitSignature{
					file_id:            3
					signature:          'sig3'
					differs_in_options: true
				},
				emit.BuildInfoEmitSignature{
					file_id:   4
					signature: 'sig4'
				},
				emit.BuildInfoEmitSignature{
					file_id:       5
					signature:     'sig5'
					no_diff_write: true
				},
			]
		}
	}
	js := bi.to_json()
	assert js.contains('"errors":true')
	assert js.contains('"root":[[1,2]]')
	assert js.contains('"fileNames":["a.ts","b.ts"]')
	assert js.contains('"fileInfos":[')
	assert js.contains('"fileIdsList":[[1,2]]')
	assert js.contains('"options":{"strict":true}')
	assert js.contains('"referencedMap":[[1,1]]')
	assert js.contains('"semanticDiagnosticsPerFile":[1,')
	assert js.contains('"emitDiagnosticsPerFile":[')
	assert js.contains('"changeFileSet":[2]')
	assert js.contains('"affectedFilesPendingEmit":[1,[2],[3,1]]')
	assert js.contains('"latestChangedDtsFile":"b.d.ts"')
	assert js.contains('"emitSignatures":[1,[2,[]],[3,["sig3"]],[4,"sig4"],[5,"sig5",true]]')
}

fn test_w71_madvise_populate_write_and_large_slabs() {
	assert !mem.madvise_populate_write(unsafe { nil }, mem.populate_write_min_bytes)
	small := mem.alloc_noscan_raw(65536)
	assert !mem.madvise_populate_write(small, 65536)
	mem.free_noscan(small)

	large := mem.alloc_noscan_raw(uint(mem.populate_write_min_bytes + 8192))
	$if linux {
		assert mem.madvise_populate_write(unsafe { &u8(large) + 64 }, mem.populate_write_min_bytes)
	}
	mem.free_noscan(large)

	mut np := mem.new_node_slab_pool(70000)
	nid := np.alloc_node_fields(1, 0, 0, 0, mem.nil_node_id, 0, 10, 1, 3)
	assert np.get_slot(nid, 2) == 0
	np.free()

	mut set := mem.new_shared_handle_set(512)
	mut pmap := mem.new_shared_pair_map(256)
	defer {
		set.free()
		pmap.free()
	}
	assert set.insert(0x1234, 7)
	assert set.contains(0x1234, 7)
	assert pmap.insert_or_get(99, 123) == 123
	assert (pmap.get(99) or { u32(0) }) == 123
}

fn test_w71_scanner_keyword_lowercase_mask_parity() {
	src := 'as do if in is of set get asdf setItem typeName forEach user_id v2_name construct_or implementS constructor implements instanceof satisfies undefined protected namespace interface immediate intrinsic'
	mut atoms := mem.new_atom_table()
	atoms.preseed_well_known_atoms()
	mut sc := scanner.new_scanner(src, .standard, .es_next, atoms)
	defer {
		sc.free()
		atoms.free()
	}

	expected := [
		ast.SyntaxKind.as_keyword,
		.do_keyword,
		.if_keyword,
		.in_keyword,
		.is_keyword,
		.of_keyword,
		.set_keyword,
		.get_keyword,
		.identifier, // asdf
		.identifier, // setItem
		.identifier, // typeName
		.identifier, // forEach
		.identifier, // user_id
		.identifier, // v2_name
		.identifier, // construct_or
		.identifier, // implementS
		.constructor_keyword,
		.implements_keyword,
		.instance_of_keyword,
		.satisfies_keyword,
		.undefined_keyword,
		.protected_keyword,
		.namespace_keyword,
		.interface_keyword,
		.immediate_keyword,
		.intrinsic_keyword,
		.end_of_file,
	]
	mut got := []ast.SyntaxKind{}
	for {
		tok := sc.scan()
		got << tok
		if tok == .end_of_file {
			break
		}
	}
	assert got == expected
}
