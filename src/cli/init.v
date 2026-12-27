module cli

import diag
import fs
import module as tsmod
import strings

// write_init_tsconfig generates and writes a new `tsconfig.json` for `--init`.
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

fn generate_tsconfig_text(opts &tsmod.CompilerOptions, current_dir string) string {
	target_str := if opts.target != .none_ { opts.target.str().to_lower() } else { 'esnext' }
	module_str := if opts.module != .none_ { opts.module.str().to_lower() } else { 'nodenext' }
	strict_val := if !opts.strict.is_unknown() { opts.strict.is_true() } else { true }
	no_unchecked_idx := if !opts.no_unchecked_indexed_access.is_unknown() {
		opts.no_unchecked_indexed_access.is_true()
	} else {
		true
	}
	exact_opt := if !opts.exact_optional_property_types.is_unknown() {
		opts.exact_optional_property_types.is_true()
	} else {
		true
	}
	jsx_str := if opts.jsx != .none_ { opts.jsx.str().to_lower() } else { 'react-jsx' }
	verbatim_val := if !opts.verbatim_module_syntax.is_unknown() {
		opts.verbatim_module_syntax.is_true()
	} else {
		true
	}
	isolated_val := if !opts.isolated_modules.is_unknown() {
		opts.isolated_modules.is_true()
	} else {
		true
	}
	no_unchecked_side := if !opts.no_unchecked_side_effect_imports.is_unknown() {
		opts.no_unchecked_side_effect_imports.is_true()
	} else {
		true
	}
	mod_det_str := if opts.module_detection != .none_ {
		opts.module_detection.str().to_lower()
	} else {
		'force'
	}
	skip_lib_val := if !opts.skip_lib_check.is_unknown() {
		opts.skip_lib_check.is_true()
	} else {
		true
	}

	mut sb := strings.new_builder(1024)
	sb.write_string('{\n')
	sb.write_string('  // Visit https://aka.ms/tsconfig to read more about this file\n')
	sb.write_string('  "compilerOptions": {\n')
	sb.write_string('    // File Layout\n')
	if opts.root_dir != '' {
		sb.write_string('    "rootDir": ${init_json_str(rel_or_keep(opts.root_dir, current_dir))},\n')
	} else {
		sb.write_string('    // "rootDir": "./src",\n')
	}
	if opts.out_dir != '' {
		sb.write_string('    "outDir": ${init_json_str(rel_or_keep(opts.out_dir, current_dir))},\n')
	} else {
		sb.write_string('    // "outDir": "./dist",\n')
	}
	sb.write_string('\n')
	sb.write_string('    // Environment Settings\n')
	sb.write_string('    // See also https://aka.ms/tsconfig/module\n')
	sb.write_string('    "module": "${module_str}",\n')
	sb.write_string('    "target": "${target_str}",\n')
	if types := opts.types {
		sb.write_string('    "types": ${init_json_str_arr(types)},\n')
	} else {
		sb.write_string('    "types": [],\n')
	}
	if libs := opts.lib {
		sb.write_string('    "lib": ${init_json_str_arr(init_lib_short_names(libs))},\n')
	}
	sb.write_string('    // For nodejs:\n')
	sb.write_string('    // "lib": ["esnext"],\n')
	sb.write_string('    // "types": ["node"],\n')
	sb.write_string('    // and npm install -D @types/node\n')
	sb.write_string('\n')
	sm_val := if !opts.source_map.is_unknown() { opts.source_map.is_true() } else { true }
	decl_val := if !opts.declaration.is_unknown() { opts.declaration.is_true() } else { true }
	dmap_val := if !opts.declaration_map.is_unknown() {
		opts.declaration_map.is_true()
	} else {
		true
	}
	sb.write_string('    // Other Outputs\n')
	sb.write_string('    "sourceMap": ${sm_val},\n')
	sb.write_string('    "declaration": ${decl_val},\n')
	sb.write_string('    "declarationMap": ${dmap_val},\n')
	sb.write_string('\n')
	sb.write_string('    // Stricter Typechecking Options\n')
	sb.write_string('    "noUncheckedIndexedAccess": ${no_unchecked_idx},\n')
	sb.write_string('    "exactOptionalPropertyTypes": ${exact_opt},\n')
	sb.write_string('\n')
	sb.write_string('    // Style Options\n')
	init_write_commentable_tristate(mut sb, 'noImplicitReturns', opts.no_implicit_returns)
	init_write_commentable_tristate(mut sb, 'noImplicitOverride', opts.no_implicit_override)
	init_write_commentable_tristate(mut sb, 'noUnusedLocals', opts.no_unused_locals)
	init_write_commentable_tristate(mut sb, 'noUnusedParameters', opts.no_unused_parameters)
	init_write_commentable_tristate(mut sb, 'noFallthroughCasesInSwitch', opts.no_fallthrough_cases_in_switch)
	init_write_commentable_tristate(mut sb, 'noPropertyAccessFromIndexSignature', opts.no_property_access_from_index_signature)
	sb.write_string('\n')
	sb.write_string('    // Recommended Options\n')
	sb.write_string('    "strict": ${strict_val},\n')
	sb.write_string('    "jsx": "${jsx_str}",\n')
	sb.write_string('    "verbatimModuleSyntax": ${verbatim_val},\n')
	sb.write_string('    "isolatedModules": ${isolated_val},\n')
	sb.write_string('    "noUncheckedSideEffectImports": ${no_unchecked_side},\n')
	sb.write_string('    "moduleDetection": "${mod_det_str}",\n')
	sb.write_string('    "skipLibCheck": ${skip_lib_val},\n')

	mut extra := []string{}
	append_init_extra_options(mut extra, opts, current_dir)
	if extra.len > 0 {
		sb.write_string('\n')
		for line in extra {
			sb.write_string(line)
			sb.write_string('\n')
		}
	}

	sb.write_string('  }\n')
	sb.write_string('}\n')
	return unsafe { sb.str_and_free() }
}

@[noinline]
fn init_write_commentable_tristate(mut sb strings.Builder, name string, val tsmod.Tristate) {
	if !val.is_unknown() {
		sb.write_string('    "')
		sb.write_string(name)
		sb.write_string('": ')
		sb.write_string(if val.is_true() { 'true' } else { 'false' })
		sb.write_string(',\n')
	} else {
		sb.write_string('    // "')
		sb.write_string(name)
		sb.write_string('": true,\n')
	}
}

@[noinline]
fn init_append_tristate_opt(mut extra []string, name string, val tsmod.Tristate) {
	if !val.is_unknown() {
		extra << if val.is_true() { '    "${name}": true,' } else { '    "${name}": false,' }
	}
}

@[noinline]
fn append_init_extra_options(mut extra []string, opts &tsmod.CompilerOptions, current_dir string) {
	init_append_tristate_opt(mut extra, 'allowJs', opts.allow_js)
	init_append_tristate_opt(mut extra, 'checkJs', opts.check_js)
	init_append_tristate_opt(mut extra, 'composite', opts.composite)
	if opts.declaration_dir != '' {
		extra << '    "declarationDir": ${init_json_str(rel_no_dot(opts.declaration_dir, current_dir))},'
	}
	init_append_tristate_opt(mut extra, 'emitDeclarationOnly', opts.emit_declaration_only)
	init_append_tristate_opt(mut extra, 'emitBOM', opts.emit_bom)
	init_append_tristate_opt(mut extra, 'emitDecoratorMetadata', opts.emit_decorator_metadata)
	init_append_tristate_opt(mut extra, 'experimentalDecorators', opts.experimental_decorators)
	init_append_tristate_opt(mut extra, 'forceConsistentCasingInFileNames', opts.force_consistent_casing_in_file_names)
	init_append_tristate_opt(mut extra, 'incremental', opts.incremental)
	init_append_tristate_opt(mut extra, 'inlineSourceMap', opts.inline_source_map)
	init_append_tristate_opt(mut extra, 'inlineSources', opts.inline_sources)
	if opts.jsx_factory != '' {
		extra << '    "jsxFactory": ${init_json_str(opts.jsx_factory)},'
	}
	if opts.jsx_fragment_factory != '' {
		extra << '    "jsxFragmentFactory": ${init_json_str(opts.jsx_fragment_factory)},'
	}
	if opts.jsx_import_source != '' {
		extra << '    "jsxImportSource": ${init_json_str(opts.jsx_import_source)},'
	}
	if opts.module_resolution != .unknown {
		extra << '    "moduleResolution": "${opts.module_resolution.str().to_lower()}",'
	}
	if opts.new_line != .none_ {
		nl := if opts.new_line == .crlf { 'crlf' } else { 'lf' }
		extra << '    "newLine": "${nl}",'
	}
	init_append_tristate_opt(mut extra, 'noEmit', opts.no_emit)
	init_append_tristate_opt(mut extra, 'noEmitHelpers', opts.no_emit_helpers)
	init_append_tristate_opt(mut extra, 'noEmitOnError', opts.no_emit_on_error)
	init_append_tristate_opt(mut extra, 'noErrorTruncation', opts.no_error_truncation)
	init_append_tristate_opt(mut extra, 'noImplicitAny', opts.no_implicit_any)
	init_append_tristate_opt(mut extra, 'noImplicitThis', opts.no_implicit_this)
	init_append_tristate_opt(mut extra, 'noLib', opts.no_lib)
	init_append_tristate_opt(mut extra, 'noResolve', opts.no_resolve)
	init_append_tristate_opt(mut extra, 'preserveConstEnums', opts.preserve_const_enums)
	init_append_tristate_opt(mut extra, 'preserveSymlinks', opts.preserve_symlinks)
	init_append_tristate_opt(mut extra, 'pretty', opts.pretty)
	init_append_tristate_opt(mut extra, 'removeComments', opts.remove_comments)
	init_append_tristate_opt(mut extra, 'resolveJsonModule', opts.resolve_json_module)
	init_append_tristate_opt(mut extra, 'skipDefaultLibCheck', opts.skip_default_lib_check)
	init_append_tristate_opt(mut extra, 'strictBindCallApply', opts.strict_bind_call_apply)
	init_append_tristate_opt(mut extra, 'strictFunctionTypes', opts.strict_function_types)
	init_append_tristate_opt(mut extra, 'strictNullChecks', opts.strict_null_checks)
	init_append_tristate_opt(mut extra, 'strictPropertyInitialization', opts.strict_property_initialization)
	if opts.ts_build_info_file != '' {
		extra << '    "tsBuildInfoFile": ${init_json_str(rel_or_keep(opts.ts_build_info_file, current_dir))},'
	}
	init_append_tristate_opt(mut extra, 'useDefineForClassFields', opts.use_define_for_class_fields)
	init_append_tristate_opt(mut extra, 'useUnknownInCatchVariables', opts.use_unknown_in_catch_variables)
}
