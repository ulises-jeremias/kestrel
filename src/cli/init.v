module cli

import diag
import fs
import module as tsmod
import strings

// write_init_tsconfig generates and writes a new `tsconfig.json` for `--init`.
@[noinline]
pub fn write_init_tsconfig(opts &tsmod.CompilerOptions, fsys fs.VFS, current_dir string) (string, ?diag.Diagnostic, int) {
	target_path := fs.normalize_path(fs.combine_paths(current_dir, 'tsconfig.json'))
	if fsys.file_exists(target_path) {
		return '', diag.new_diagnostic_by_code(0, '', 0, 0, 5054, target_path), int(diag.ExitStatus.success)
	}

	content := generate_tsconfig_text(opts, current_dir)
	mut mut_fs := unsafe { fsys }
	mut_fs.write_file(target_path, content) or {
		return '', diag.new_diagnostic_by_code(0, '', 0, 0, 5033, target_path, err.msg()), int(diag.ExitStatus.diagnostics_outputs_skipped)
	}

	mut out := strings.new_builder(256)
	out.write_string('\nCreated a new tsconfig.json\n\n')
	out.write_string('You can learn more at https://aka.ms/tsconfig\n')
	return unsafe { out.str_and_free() }, none, int(diag.ExitStatus.success)
}

fn rel_no_dot(p string, current_dir string) string {
	norm := fs.normalize_path(p)
	base := fs.ensure_trailing_directory_separator(fs.normalize_path(current_dir))
	if norm.starts_with(base) {
		return norm[base.len..]
	}
	return p
}

fn rel_or_keep(p string, current_dir string) string {
	norm := fs.normalize_path(p)
	base := fs.ensure_trailing_directory_separator(fs.normalize_path(current_dir))
	if norm.starts_with(base) {
		return './' + norm[base.len..]
	}
	return p
}

fn init_json_str(s string) string {
	escaped := s.replace('\\', '\\\\').replace('"', '\\"')
	return '"${escaped}"'
}

fn init_lib_short_names(libs []string) []string {
	mut out := []string{cap: libs.len}
	for l in libs {
		if l.starts_with('lib.') && l.ends_with('.d.ts') {
			out << l[4..l.len - 5]
		} else {
			out << l
		}
	}
	return out
}

fn init_json_str_arr(arr []string) string {
	mut parts := []string{cap: arr.len}
	for s in arr {
		parts << init_json_str(s)
	}
	return '[' + parts.join(', ') + ']'
}

fn init_tristate_or(val tsmod.Tristate, def bool) bool {
	return if !val.is_unknown() { val.is_true() } else { def }
}

@[noinline]
fn init_write_kv_raw(mut sb strings.Builder, key string, raw_val string) {
	sb.write_string('    "')
	sb.write_string(key)
	sb.write_string('": ')
	sb.write_string(raw_val)
	sb.write_string(',\n')
}

@[noinline]
fn init_write_bool_kv(mut sb strings.Builder, key string, b bool) {
	init_write_kv_raw(mut sb, key, if b { 'true' } else { 'false' })
}

@[noinline]
fn init_write_str_kv(mut sb strings.Builder, key string, val string) {
	sb.write_string('    "')
	sb.write_string(key)
	sb.write_string('": "')
	sb.write_string(val)
	sb.write_string('",\n')
}

@[noinline]
fn init_write_extra_raw(mut sb strings.Builder, hdr_anchor int, key string, raw_val string) {
	if sb.len == hdr_anchor {
		sb.write_byte(`\n`)
	}
	init_write_kv_raw(mut sb, key, raw_val)
}

@[noinline]
fn init_write_extra_tristate(mut sb strings.Builder, hdr_anchor int, key string, val tsmod.Tristate) {
	if !val.is_unknown() {
		init_write_extra_raw(mut sb, hdr_anchor, key, if val.is_true() {
			'true'
		} else {
			'false'
		})
	}
}

fn generate_tsconfig_text(opts &tsmod.CompilerOptions, current_dir string) string {
	target_str := if opts.target != .none_ { opts.target.str().to_lower() } else { 'esnext' }
	module_str := if opts.module != .none_ { opts.module.str().to_lower() } else { 'nodenext' }
	jsx_str := if opts.jsx != .none_ { opts.jsx.str().to_lower() } else { 'react-jsx' }
	mod_det_str := if opts.module_detection != .none_ {
		opts.module_detection.str().to_lower()
	} else {
		'force'
	}

	mut sb := strings.new_builder(1536)
	sb.write_string('{\n  // Visit https://aka.ms/tsconfig to read more about this file\n  "compilerOptions": {\n    // File Layout\n')
	if opts.root_dir != '' {
		init_write_kv_raw(mut sb, 'rootDir', init_json_str(rel_or_keep(opts.root_dir,
			current_dir)))
	} else {
		sb.write_string('    // "rootDir": "./src",\n')
	}
	if opts.out_dir != '' {
		init_write_kv_raw(mut sb, 'outDir', init_json_str(rel_or_keep(opts.out_dir,
			current_dir)))
	} else {
		sb.write_string('    // "outDir": "./dist",\n')
	}
	sb.write_string('\n    // Environment Settings\n    // See also https://aka.ms/tsconfig/module\n')
	init_write_str_kv(mut sb, 'module', module_str)
	init_write_str_kv(mut sb, 'target', target_str)
	if types := opts.types {
		init_write_kv_raw(mut sb, 'types', init_json_str_arr(types))
	} else {
		init_write_kv_raw(mut sb, 'types', '[]')
	}
	if libs := opts.lib {
		init_write_kv_raw(mut sb, 'lib', init_json_str_arr(init_lib_short_names(libs)))
	}
	sb.write_string('    // For nodejs:\n    // "lib": ["esnext"],\n    // "types": ["node"],\n    // and npm install -D @types/node\n\n    // Other Outputs\n')
	init_write_bool_kv(mut sb, 'sourceMap', init_tristate_or(opts.source_map, true))
	init_write_bool_kv(mut sb, 'declaration', init_tristate_or(opts.declaration, true))
	init_write_bool_kv(mut sb, 'declarationMap', init_tristate_or(opts.declaration_map,
		true))
	sb.write_string('\n    // Stricter Typechecking Options\n')
	init_write_bool_kv(mut sb, 'noUncheckedIndexedAccess', init_tristate_or(opts.no_unchecked_indexed_access,
		true))
	init_write_bool_kv(mut sb, 'exactOptionalPropertyTypes', init_tristate_or(opts.exact_optional_property_types,
		true))
	sb.write_string('\n    // Style Options\n')
	init_write_commentable_tristate(mut sb, 'noImplicitReturns', opts.no_implicit_returns)
	init_write_commentable_tristate(mut sb, 'noImplicitOverride', opts.no_implicit_override)
	init_write_commentable_tristate(mut sb, 'noUnusedLocals', opts.no_unused_locals)
	init_write_commentable_tristate(mut sb, 'noUnusedParameters', opts.no_unused_parameters)
	init_write_commentable_tristate(mut sb, 'noFallthroughCasesInSwitch', opts.no_fallthrough_cases_in_switch)
	init_write_commentable_tristate(mut sb, 'noPropertyAccessFromIndexSignature', opts.no_property_access_from_index_signature)
	sb.write_string('\n    // Recommended Options\n')
	init_write_bool_kv(mut sb, 'strict', init_tristate_or(opts.strict, true))
	init_write_str_kv(mut sb, 'jsx', jsx_str)
	init_write_bool_kv(mut sb, 'verbatimModuleSyntax', init_tristate_or(opts.verbatim_module_syntax,
		true))
	init_write_bool_kv(mut sb, 'isolatedModules', init_tristate_or(opts.isolated_modules,
		true))
	init_write_bool_kv(mut sb, 'noUncheckedSideEffectImports', init_tristate_or(opts.no_unchecked_side_effect_imports,
		true))
	init_write_str_kv(mut sb, 'moduleDetection', mod_det_str)
	init_write_bool_kv(mut sb, 'skipLibCheck', init_tristate_or(opts.skip_lib_check, true))

	append_init_extra_options(mut sb, opts, current_dir)

	sb.write_string('  }\n}\n')
	return unsafe { sb.str_and_free() }
}

@[noinline]
fn init_write_commentable_tristate(mut sb strings.Builder, name string, val tsmod.Tristate) {
	if !val.is_unknown() {
		init_write_bool_kv(mut sb, name, val.is_true())
	} else {
		sb.write_string('    // "')
		sb.write_string(name)
		sb.write_string('": true,\n')
	}
}

@[noinline]
fn append_init_extra_options(mut sb strings.Builder, opts &tsmod.CompilerOptions, current_dir string) {
	hdr_anchor := sb.len
	init_write_extra_tristate(mut sb, hdr_anchor, 'allowJs', opts.allow_js)
	init_write_extra_tristate(mut sb, hdr_anchor, 'checkJs', opts.check_js)
	init_write_extra_tristate(mut sb, hdr_anchor, 'composite', opts.composite)
	if opts.declaration_dir != '' {
		init_write_extra_raw(mut sb, hdr_anchor, 'declarationDir', init_json_str(rel_no_dot(opts.declaration_dir,
			current_dir)))
	}
	init_write_extra_tristate(mut sb, hdr_anchor, 'emitDeclarationOnly', opts.emit_declaration_only)
	init_write_extra_tristate(mut sb, hdr_anchor, 'emitBOM', opts.emit_bom)
	init_write_extra_tristate(mut sb, hdr_anchor, 'emitDecoratorMetadata', opts.emit_decorator_metadata)
	init_write_extra_tristate(mut sb, hdr_anchor, 'experimentalDecorators', opts.experimental_decorators)
	init_write_extra_tristate(mut sb, hdr_anchor, 'forceConsistentCasingInFileNames',
		opts.force_consistent_casing_in_file_names)
	init_write_extra_tristate(mut sb, hdr_anchor, 'incremental', opts.incremental)
	init_write_extra_tristate(mut sb, hdr_anchor, 'inlineSourceMap', opts.inline_source_map)
	init_write_extra_tristate(mut sb, hdr_anchor, 'inlineSources', opts.inline_sources)
	if opts.jsx_factory != '' {
		init_write_extra_raw(mut sb, hdr_anchor, 'jsxFactory', init_json_str(opts.jsx_factory))
	}
	if opts.jsx_fragment_factory != '' {
		init_write_extra_raw(mut sb, hdr_anchor, 'jsxFragmentFactory', init_json_str(opts.jsx_fragment_factory))
	}
	if opts.jsx_import_source != '' {
		init_write_extra_raw(mut sb, hdr_anchor, 'jsxImportSource', init_json_str(opts.jsx_import_source))
	}
	if opts.module_resolution != .unknown {
		init_write_extra_raw(mut sb, hdr_anchor, 'moduleResolution', '"${opts.module_resolution.str().to_lower()}"')
	}
	if opts.new_line != .none_ {
		nl := if opts.new_line == .crlf { 'crlf' } else { 'lf' }
		init_write_extra_raw(mut sb, hdr_anchor, 'newLine', '"${nl}"')
	}
	init_write_extra_tristate(mut sb, hdr_anchor, 'noEmit', opts.no_emit)
	init_write_extra_tristate(mut sb, hdr_anchor, 'noEmitHelpers', opts.no_emit_helpers)
	init_write_extra_tristate(mut sb, hdr_anchor, 'noEmitOnError', opts.no_emit_on_error)
	init_write_extra_tristate(mut sb, hdr_anchor, 'noErrorTruncation', opts.no_error_truncation)
	init_write_extra_tristate(mut sb, hdr_anchor, 'noImplicitAny', opts.no_implicit_any)
	init_write_extra_tristate(mut sb, hdr_anchor, 'noImplicitThis', opts.no_implicit_this)
	init_write_extra_tristate(mut sb, hdr_anchor, 'noLib', opts.no_lib)
	init_write_extra_tristate(mut sb, hdr_anchor, 'noResolve', opts.no_resolve)
	init_write_extra_tristate(mut sb, hdr_anchor, 'preserveConstEnums', opts.preserve_const_enums)
	init_write_extra_tristate(mut sb, hdr_anchor, 'preserveSymlinks', opts.preserve_symlinks)
	init_write_extra_tristate(mut sb, hdr_anchor, 'pretty', opts.pretty)
	init_write_extra_tristate(mut sb, hdr_anchor, 'removeComments', opts.remove_comments)
	init_write_extra_tristate(mut sb, hdr_anchor, 'resolveJsonModule', opts.resolve_json_module)
	init_write_extra_tristate(mut sb, hdr_anchor, 'skipDefaultLibCheck', opts.skip_default_lib_check)
	init_write_extra_tristate(mut sb, hdr_anchor, 'strictBindCallApply', opts.strict_bind_call_apply)
	init_write_extra_tristate(mut sb, hdr_anchor, 'strictFunctionTypes', opts.strict_function_types)
	init_write_extra_tristate(mut sb, hdr_anchor, 'strictNullChecks', opts.strict_null_checks)
	init_write_extra_tristate(mut sb, hdr_anchor, 'strictPropertyInitialization', opts.strict_property_initialization)
	if opts.ts_build_info_file != '' {
		init_write_extra_raw(mut sb, hdr_anchor, 'tsBuildInfoFile', init_json_str(rel_or_keep(opts.ts_build_info_file,
			current_dir)))
	}
	init_write_extra_tristate(mut sb, hdr_anchor, 'useDefineForClassFields', opts.use_define_for_class_fields)
	init_write_extra_tristate(mut sb, hdr_anchor, 'useUnknownInCatchVariables', opts.use_unknown_in_catch_variables)
}
