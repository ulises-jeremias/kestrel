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
	if !opts.no_implicit_returns.is_unknown() {
		sb.write_string('    "noImplicitReturns": ${opts.no_implicit_returns.is_true()},\n')
	} else {
		sb.write_string('    // "noImplicitReturns": true,\n')
	}
	if !opts.no_implicit_override.is_unknown() {
		sb.write_string('    "noImplicitOverride": ${opts.no_implicit_override.is_true()},\n')
	} else {
		sb.write_string('    // "noImplicitOverride": true,\n')
	}
	if !opts.no_unused_locals.is_unknown() {
		sb.write_string('    "noUnusedLocals": ${opts.no_unused_locals.is_true()},\n')
	} else {
		sb.write_string('    // "noUnusedLocals": true,\n')
	}
	if !opts.no_unused_parameters.is_unknown() {
		sb.write_string('    "noUnusedParameters": ${opts.no_unused_parameters.is_true()},\n')
	} else {
		sb.write_string('    // "noUnusedParameters": true,\n')
	}
	if !opts.no_fallthrough_cases_in_switch.is_unknown() {
		sb.write_string('    "noFallthroughCasesInSwitch": ${opts.no_fallthrough_cases_in_switch.is_true()},\n')
	} else {
		sb.write_string('    // "noFallthroughCasesInSwitch": true,\n')
	}
	if !opts.no_property_access_from_index_signature.is_unknown() {
		sb.write_string('    "noPropertyAccessFromIndexSignature": ${opts.no_property_access_from_index_signature.is_true()},\n')
	} else {
		sb.write_string('    // "noPropertyAccessFromIndexSignature": true,\n')
	}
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
	if !opts.allow_js.is_unknown() {
		extra << '    "allowJs": ${opts.allow_js.is_true()},'
	}
	if !opts.check_js.is_unknown() {
		extra << '    "checkJs": ${opts.check_js.is_true()},'
	}
	if !opts.composite.is_unknown() {
		extra << '    "composite": ${opts.composite.is_true()},'
	}
	if opts.declaration_dir != '' {
		extra << '    "declarationDir": ${init_json_str(rel_no_dot(opts.declaration_dir, current_dir))},'
	}
	if !opts.emit_declaration_only.is_unknown() {
		extra << '    "emitDeclarationOnly": ${opts.emit_declaration_only.is_true()},'
	}
	if !opts.emit_bom.is_unknown() {
		extra << '    "emitBOM": ${opts.emit_bom.is_true()},'
	}
	if !opts.emit_decorator_metadata.is_unknown() {
		extra << '    "emitDecoratorMetadata": ${opts.emit_decorator_metadata.is_true()},'
	}
	if !opts.experimental_decorators.is_unknown() {
		extra << '    "experimentalDecorators": ${opts.experimental_decorators.is_true()},'
	}
	if !opts.force_consistent_casing_in_file_names.is_unknown() {
		extra << '    "forceConsistentCasingInFileNames": ${opts.force_consistent_casing_in_file_names.is_true()},'
	}
	if !opts.incremental.is_unknown() {
		extra << '    "incremental": ${opts.incremental.is_true()},'
	}
	if !opts.inline_source_map.is_unknown() {
		extra << '    "inlineSourceMap": ${opts.inline_source_map.is_true()},'
	}
	if !opts.inline_sources.is_unknown() {
		extra << '    "inlineSources": ${opts.inline_sources.is_true()},'
	}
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
	if !opts.no_emit.is_unknown() {
		extra << '    "noEmit": ${opts.no_emit.is_true()},'
	}
	if !opts.no_emit_helpers.is_unknown() {
		extra << '    "noEmitHelpers": ${opts.no_emit_helpers.is_true()},'
	}
	if !opts.no_emit_on_error.is_unknown() {
		extra << '    "noEmitOnError": ${opts.no_emit_on_error.is_true()},'
	}
	if !opts.no_error_truncation.is_unknown() {
		extra << '    "noErrorTruncation": ${opts.no_error_truncation.is_true()},'
	}
	if !opts.no_implicit_any.is_unknown() {
		extra << '    "noImplicitAny": ${opts.no_implicit_any.is_true()},'
	}
	if !opts.no_implicit_this.is_unknown() {
		extra << '    "noImplicitThis": ${opts.no_implicit_this.is_true()},'
	}
	if !opts.no_lib.is_unknown() {
		extra << '    "noLib": ${opts.no_lib.is_true()},'
	}
	if !opts.no_resolve.is_unknown() {
		extra << '    "noResolve": ${opts.no_resolve.is_true()},'
	}
	if !opts.preserve_const_enums.is_unknown() {
		extra << '    "preserveConstEnums": ${opts.preserve_const_enums.is_true()},'
	}
	if !opts.preserve_symlinks.is_unknown() {
		extra << '    "preserveSymlinks": ${opts.preserve_symlinks.is_true()},'
	}
	if !opts.pretty.is_unknown() {
		extra << '    "pretty": ${opts.pretty.is_true()},'
	}
	if !opts.remove_comments.is_unknown() {
		extra << '    "removeComments": ${opts.remove_comments.is_true()},'
	}
	if !opts.resolve_json_module.is_unknown() {
		extra << '    "resolveJsonModule": ${opts.resolve_json_module.is_true()},'
	}
	if !opts.skip_default_lib_check.is_unknown() {
		extra << '    "skipDefaultLibCheck": ${opts.skip_default_lib_check.is_true()},'
	}
	if !opts.strict_bind_call_apply.is_unknown() {
		extra << '    "strictBindCallApply": ${opts.strict_bind_call_apply.is_true()},'
	}
	if !opts.strict_function_types.is_unknown() {
		extra << '    "strictFunctionTypes": ${opts.strict_function_types.is_true()},'
	}
	if !opts.strict_null_checks.is_unknown() {
		extra << '    "strictNullChecks": ${opts.strict_null_checks.is_true()},'
	}
	if !opts.strict_property_initialization.is_unknown() {
		extra << '    "strictPropertyInitialization": ${opts.strict_property_initialization.is_true()},'
	}
	if opts.ts_build_info_file != '' {
		extra << '    "tsBuildInfoFile": ${init_json_str(rel_or_keep(opts.ts_build_info_file, current_dir))},'
	}
	if !opts.use_define_for_class_fields.is_unknown() {
		extra << '    "useDefineForClassFields": ${opts.use_define_for_class_fields.is_true()},'
	}
	if !opts.use_unknown_in_catch_variables.is_unknown() {
		extra << '    "useUnknownInCatchVariables": ${opts.use_unknown_in_catch_variables.is_true()},'
	}
	if extra.len > 0 {
		sb.write_string('\n')
		for line in extra {
			sb.write_string('${line}\n')
		}
	}

	sb.write_string('  }\n')
	sb.write_string('}\n')
	return unsafe { sb.str_and_free() }
}
