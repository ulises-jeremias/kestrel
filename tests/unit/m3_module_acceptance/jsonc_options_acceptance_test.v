module m3_module_acceptance

import src.fs
import src.module

fn make_cli_vfs(root string) &fs.OverlayFS {
	disk := fs.new_os_fs_with_case(true)
	cached := fs.new_dir_cache(disk)
	return fs.new_overlay_fs(cached, root)
}

fn test_jsonc_comments_trailing_commas_unicode_surrogates_and_duplicates() {
	// Include UTF-8 BOM, // and /* */ comments, trailing commas, escaped Unicode + surrogate pairs, duplicate keys
	bom := '\xef\xbb\xbf'
	src := bom + '// header comment\n{\n  /* multi\n     line */\n  "unicode": "\\u0041\\u03b1\\uD83D\\uDE80\\uD834\\uDD1E",\n  "escapes": "\\"\\\\\\/\\b\\f\\n\\r\\t",\n  "dup": "first",\n  "dup": "second",\n  "arr": [10, -3.5e1, true, false, null,],\n}\n'

	res := module.parse_jsonc(src, module.JsonParseOptions{
		allow_comments: true
		allow_trailing_commas: true
		allow_duplicate_keys: true
		file_name: 'tsconfig.json'
	})
	assert !res.has_errors()
	assert res.root.kind == .object_kind
	assert (res.root.get('unicode') or { module.JsonValue{} }).as_string() == 'Aα🚀𝄞'
	assert (res.root.get('escapes') or { module.JsonValue{} }).as_string() == '"\\/\b\f\n\r\t'
	assert (res.root.get('dup') or { module.JsonValue{} }).as_string() == 'second'

	arr := (res.root.get('arr') or { module.JsonValue{} }).as_array()
	assert arr.len == 5
	assert arr[0].as_number() == 10.0
	assert arr[1].as_number() == -35.0
	assert arr[2].as_bool() == true
	assert arr[3].as_bool() == false
	assert arr[4].is_null()

	// allow_duplicate_keys: false preserves first value
	res_nodup := module.parse_jsonc('{"k":"first","k":"second"}', module.JsonParseOptions{
		allow_duplicate_keys: false
		file_name: 'nodup.json'
	})
	assert !res_nodup.has_errors()
	assert (res_nodup.root.get('k') or { module.JsonValue{} }).as_string() == 'first'
}

fn test_jsonc_strict_vs_jsonc_diagnostics_and_spans() {
	// Strict JSON rejects line comments, block comments, trailing commas, leading zero numbers, single quotes
	strict_src := '// c\n{"a": [1,], /* bc */ "b": 01}'
	strict := module.parse_strict_json(strict_src, 'package.json')
	assert strict.has_errors()

	// Comment '//' starts at offset 0, len 2
	assert strict.diagnostics[0].code == 1012
	assert strict.diagnostics[0].start == 0
	assert strict.diagnostics[0].length == 2

	// Trailing comma ',' in [1,] at offset 13, len 1
	assert strict.diagnostics.any(it.code == 1009 && it.start == 13 && it.length == 1)

	// Block comment '/*' starts at offset 17, len 2
	assert strict.diagnostics.any(it.code == 1012 && it.start == 17 && it.length == 2)

	// Leading zero '01' starts at offset 31, len 2
	assert strict.diagnostics.any(it.code == 1012 && it.start == 31 && it.length == 2)

	// JSONC allows comments and trailing commas without diagnostics
	jsonc_ok := module.parse_jsonc('// c\n{"a": [1,], /* bc */ "b": 1}', module.JsonParseOptions{
		allow_comments: true
		allow_trailing_commas: true
		file_name: 'tsconfig.json'
	})
	assert !jsonc_ok.has_errors()

	// Unterminated block comment (TS1010) and unterminated string (TS1002) and single-quoted string (TS1327)
	r_unclosed := module.parse_jsonc('  /* unclosed', module.JsonParseOptions{
		file_name: 'a.json'
	})
	assert r_unclosed.diagnostics.len == 1
	assert r_unclosed.diagnostics[0].code == 1010
	assert r_unclosed.diagnostics[0].start == 2
	assert r_unclosed.diagnostics[0].length == 2

	r_unterm_str := module.parse_jsonc('{"x": "abc\n}', module.JsonParseOptions{
		file_name: 'b.json'
	})
	assert r_unterm_str.diagnostics.any(it.code == 1002 && it.start == 6)

	r_single_q := module.parse_jsonc("{'x': 'y'}", module.JsonParseOptions{
		file_name: 'c.json'
	})
	assert r_single_q.diagnostics.any(it.code == 1327)

	// Missing colon (TS1005 ':') and property key expected (TS1136)
	r_missing_colon := module.parse_jsonc('{"x" 1}', module.JsonParseOptions{
		file_name: 'd.json'
	})
	assert r_missing_colon.diagnostics.any(it.code == 1005)

	r_bad_key := module.parse_jsonc('{123: 1}', module.JsonParseOptions{
		file_name: 'e.json'
	})
	assert r_bad_key.diagnostics.any(it.code == 1136)

	// Trailing garbage after root value (TS1012)
	r_trailing := module.parse_jsonc('{"a": 1} extra', module.JsonParseOptions{
		file_name: 'f.json'
	})
	assert r_trailing.diagnostics.any(it.code == 1012 && it.start == 9)
}

fn test_options_cli_flags_response_files_and_build_mode() {
	mut vfs := make_cli_vfs('/cli')
	vfs.set_overlay('/cli/nested.rsp', '--pretty false --singleThreaded', 1)
	vfs.set_overlay('/cli/main.rsp', '--noEmit --incremental @nested.rsp "src/my file.ts"',
		1)

	res := module.parse_command_line([
		'-p',
		'tsconfig.build.json',
		'--composite',
		'false',
		'--extendedDiagnostics',
		'--checkers',
		'8',
		'--fast',
		'-w',
		'--version',
		'--help',
		'@main.rsp',
	], vfs, '/cli')
	assert res.errors.len == 0
	assert res.compiler_options.project == '/cli/tsconfig.build.json'
	assert res.compiler_options.no_emit.is_true()
	assert res.compiler_options.incremental.is_true()
	assert res.compiler_options.pretty.is_false()
	assert res.compiler_options.composite.is_false()
	assert res.compiler_options.extended_diagnostics.is_true()
	assert res.compiler_options.single_threaded.is_true()
	assert (res.compiler_options.checkers or { 0 }) == 8
	assert res.compiler_options.fast.is_true()
	assert res.compiler_options.watch.is_true()
	assert res.compiler_options.version.is_true()
	assert res.compiler_options.help.is_true()
	assert res.file_names == ['src/my file.ts']

	// Build command line (-b / --build flags)
	bres := module.parse_build_command_line([
		'-b',
		'--dry',
		'--force',
		'--verbose',
		'--builders',
		'3',
		'--stopBuildOnErrors',
		'pkg/a',
		'pkg/b',
	], vfs, '/cli')
	assert bres.errors.len == 0
	assert bres.build_options.dry.is_true()
	assert bres.build_options.force.is_true()
	assert bres.build_options.verbose.is_true()
	assert (bres.build_options.builders or { 0 }) == 3
	assert bres.build_options.stop_build_on_errors.is_true()
	assert bres.projects == ['pkg/a', 'pkg/b']

	// Build clean conflict diagnostics (TS5053)
	b_clean_conflict := module.parse_build_command_line(['--clean', '--force', '--verbose',
		'--watch'], vfs, '/cli')
	assert b_clean_conflict.errors.any(it.code == 5053)

	// Missing response file (TS5083) & unterminated quote in response file (TS6045)
	vfs.set_overlay('/cli/badquote.rsp', '"unterminated', 1)
	rsp_err := module.parse_command_line(['@missing.rsp', '@badquote.rsp'], vfs, '/cli')
	assert rsp_err.errors.any(it.code == 5083)
	assert rsp_err.errors.any(it.code == 6045)
}

fn test_options_spelling_suggestions_and_invalid_flag_error_codes() {
	mut vfs := make_cli_vfs('/errs')

	// Compiler-mode spelling suggestion (TS5025) and unknown option (TS5023)
	r1 := module.parse_command_line(['--noEmti', '--totallyNonexistentCompilerFlagXYZ'],
		vfs, '/errs')
	assert r1.errors.any(it.code == 5025 && it.message.contains('noEmit'))
	assert r1.errors.any(it.code == 5023)

	// Passing --build to parse_command_line -> TS6369; passing build-only --dry -> TS5093; --composite -> TS6232
	r2 := module.parse_command_line(['--build', '--dry', '--composite'], vfs, '/errs')
	assert r2.errors.any(it.code == 6369)
	assert r2.errors.any(it.code == 5093)
	assert r2.errors.any(it.code == 6232)

	// Build-mode spelling suggestion (TS5077), unknown option (TS5072), compiler-only flag (TS5094)
	r3 := module.parse_build_command_line(['--verboze', '--totallyUnknownBuildFlag', '--strict'],
		vfs, '/errs')
	assert r3.errors.any(it.code == 5077 && it.message.contains('verbose'))
	assert r3.errors.any(it.code == 5072)
	assert r3.errors.any(it.code == 5094)

	// Note: --lsp / --stdio / --api are M6/M7 CLI entrypoint dispatch flags, not CompilerOptions
	// declarations; in module.parse_command_line they are reported as unknown options (TS5023).
	r_srv := module.parse_command_line(['--lsp', '--stdio', '--api'], vfs, '/errs')
	assert r_srv.errors.len == 3
	assert r_srv.errors.all(it.code == 5023)

	// Invalid enum (TS6046), min_value violation (TS6235), number type mismatch (TS5024), tsconfig-only (TS6231/TS6232)
	r4 := module.parse_command_line([
		'--target',
		'es1999',
		'--checkers',
		'0',
		'--maxNodeModuleJsDepth',
		'abc',
		'--paths',
		'foo',
		'--composite',
		'true',
	], vfs, '/errs')
	assert r4.errors.any(it.code == 6046)
	assert r4.errors.any(it.code == 6235)
	assert r4.errors.any(it.code == 5024)
	assert r4.errors.any(it.code == 6231)
	assert r4.errors.any(it.code == 6232)
}
