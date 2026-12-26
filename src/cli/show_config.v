module cli

import fs
import module as tsmod
import strings

// format_show_config serializes resolved compiler options and file lists for `--showConfig`.
pub fn format_show_config(parsed &tsmod.ParsedCommandLine, current_dir string) string {
	mut sb := strings.new_builder(1024)
	sb.write_string('{\n')
	sb.write_string('    "compilerOptions": {\n')

	co_entries := compiler_options_to_json_entries(&parsed.compiler_options, current_dir)
	for i, entry in co_entries {
		comma := if i + 1 < co_entries.len { ',' } else { '' }
		sb.write_string('        "${entry.key}": ${entry.val}${comma}\n')
	}
	sb.write_string('    }')

	if parsed.file_names.len > 0 {
		sb.write_string(',\n    "files": [\n')
		for i, f in parsed.file_names {
			comma := if i + 1 < parsed.file_names.len { ',' } else { '' }
			rel := relative_display(f, parsed.base_path, current_dir)
			sb.write_string('        "${escape_json_str(rel)}"${comma}\n')
		}
		sb.write_string('    ]')
	}

	if parsed.config_specs.has_include && parsed.config_specs.validated_include_specs.len > 0 {
		sb.write_string(',\n    "include": [\n')
		for i, inc in parsed.config_specs.validated_include_specs {
			comma := if i + 1 < parsed.config_specs.validated_include_specs.len { ',' } else { '' }
			sb.write_string('        "${escape_json_str(inc)}"${comma}\n')
		}
		sb.write_string('    ]')
	}

	if parsed.config_specs.has_exclude && parsed.config_specs.validated_exclude_specs.len > 0 {
		sb.write_string(',\n    "exclude": [\n')
		for i, exc in parsed.config_specs.validated_exclude_specs {
			comma := if i + 1 < parsed.config_specs.validated_exclude_specs.len { ',' } else { '' }
			sb.write_string('        "${escape_json_str(exc)}"${comma}\n')
		}
		sb.write_string('    ]')
	}

	if parsed.project_references.len > 0 {
		sb.write_string(',\n    "references": [\n')
		for i, r in parsed.project_references {
			comma := if i + 1 < parsed.project_references.len { ',' } else { '' }
			sb.write_string('        {\n            "path": "${escape_json_str(r.path)}"\n        }${comma}\n')
		}
		sb.write_string('    ]')
	}

	sb.write_string('\n}\n')
	return unsafe { sb.str_and_free() }
}

struct JsonEntry {
	key string
	val string
}

fn push_tristate(mut out []JsonEntry, key string, t tsmod.Tristate) {
	if !t.is_unknown() {
		out << JsonEntry{key, if t.is_true() { 'true' } else { 'false' }}
	}
}

fn push_str(mut out []JsonEntry, key string, v string) {
	if v != '' {
		out << JsonEntry{key, '"${escape_json_str(v)}"'}
	}
}

fn push_str_arr(mut out []JsonEntry, key string, opt ?[]string) {
	if arr := opt {
		items := arr.map('"${escape_json_str(it)}"').join(', ')
		out << JsonEntry{key, '[${items}]'}
	}
}

fn compiler_options_to_json_entries(o &tsmod.CompilerOptions, current_dir string) []JsonEntry {
	_ = current_dir
	mut out := []JsonEntry{}
	if o.target != .none_ {
		out << JsonEntry{'target', '"${o.target.str().to_lower()}"'}
	}
	if o.module != .none_ {
		out << JsonEntry{'module', '"${o.module.str().to_lower()}"'}
	}
	if o.module_resolution != .unknown {
		out << JsonEntry{'moduleResolution', '"${o.module_resolution.str().to_lower()}"'}
	}
	if o.module_detection != .none_ {
		out << JsonEntry{'moduleDetection', '"${o.module_detection.str().to_lower()}"'}
	}
	if o.jsx != .none_ {
		out << JsonEntry{'jsx', '"${o.jsx.str()}"'}
	}
	if o.new_line != .none_ {
		out << JsonEntry{'newLine', if o.new_line == .crlf { '"crlf"' } else { '"lf"' }}
	}
	push_str_arr(mut out, 'lib', o.lib)
	push_str_arr(mut out, 'types', o.types)
	push_str_arr(mut out, 'typeRoots', o.type_roots)
	push_str_arr(mut out, 'rootDirs', o.root_dirs)
	push_str_arr(mut out, 'customConditions', o.custom_conditions)
	push_str_arr(mut out, 'moduleSuffixes', o.module_suffixes)
	push_str(mut out, 'rootDir', o.root_dir)
	push_str(mut out, 'outDir', o.out_dir)
	push_str(mut out, 'declarationDir', o.declaration_dir)
	push_str(mut out, 'tsBuildInfoFile', o.ts_build_info_file)
	push_str(mut out, 'baseUrl', o.base_url)
	push_str(mut out, 'jsxFactory', o.jsx_factory)
	push_str(mut out, 'jsxFragmentFactory', o.jsx_fragment_factory)
	push_str(mut out, 'jsxImportSource', o.jsx_import_source)
	push_str(mut out, 'sourceRoot', o.source_root)
	push_str(mut out, 'mapRoot', o.map_root)

	push_tristate(mut out, 'allowJs', o.allow_js)
	push_tristate(mut out, 'checkJs', o.check_js)
	push_tristate(mut out, 'composite', o.composite)
	push_tristate(mut out, 'declaration', o.declaration)
	push_tristate(mut out, 'declarationMap', o.declaration_map)
	push_tristate(mut out, 'emitDeclarationOnly', o.emit_declaration_only)
	push_tristate(mut out, 'esModuleInterop', o.es_module_interop)
	push_tristate(mut out, 'allowSyntheticDefaultImports', o.allow_synthetic_default_imports)
	push_tristate(mut out, 'exactOptionalPropertyTypes', o.exact_optional_property_types)
	push_tristate(mut out, 'experimentalDecorators', o.experimental_decorators)
	push_tristate(mut out, 'emitDecoratorMetadata', o.emit_decorator_metadata)
	push_tristate(mut out, 'forceConsistentCasingInFileNames', o.force_consistent_casing_in_file_names)
	push_tristate(mut out, 'incremental', o.incremental)
	push_tristate(mut out, 'inlineSourceMap', o.inline_source_map)
	push_tristate(mut out, 'inlineSources', o.inline_sources)
	push_tristate(mut out, 'isolatedDeclarations', o.isolated_declarations)
	push_tristate(mut out, 'isolatedModules', o.isolated_modules)
	push_tristate(mut out, 'noEmit', o.no_emit)
	push_tristate(mut out, 'noEmitOnError', o.no_emit_on_error)
	push_tristate(mut out, 'noFallthroughCasesInSwitch', o.no_fallthrough_cases_in_switch)
	push_tristate(mut out, 'noImplicitAny', o.no_implicit_any)
	push_tristate(mut out, 'noImplicitOverride', o.no_implicit_override)
	push_tristate(mut out, 'noImplicitReturns', o.no_implicit_returns)
	push_tristate(mut out, 'noImplicitThis', o.no_implicit_this)
	push_tristate(mut out, 'noLib', o.no_lib)
	push_tristate(mut out, 'noPropertyAccessFromIndexSignature', o.no_property_access_from_index_signature)
	push_tristate(mut out, 'noUncheckedIndexedAccess', o.no_unchecked_indexed_access)
	push_tristate(mut out, 'noUncheckedSideEffectImports', o.no_unchecked_side_effect_imports)
	push_tristate(mut out, 'noUnusedLocals', o.no_unused_locals)
	push_tristate(mut out, 'noUnusedParameters', o.no_unused_parameters)
	push_tristate(mut out, 'preserveConstEnums', o.preserve_const_enums)
	push_tristate(mut out, 'removeComments', o.remove_comments)
	push_tristate(mut out, 'resolveJsonModule', o.resolve_json_module)
	push_tristate(mut out, 'skipLibCheck', o.skip_lib_check)
	push_tristate(mut out, 'skipDefaultLibCheck', o.skip_default_lib_check)
	push_tristate(mut out, 'sourceMap', o.source_map)
	push_tristate(mut out, 'strict', o.strict)
	push_tristate(mut out, 'strictBindCallApply', o.strict_bind_call_apply)
	push_tristate(mut out, 'strictBuiltinIteratorReturn', o.strict_builtin_iterator_return)
	push_tristate(mut out, 'strictFunctionTypes', o.strict_function_types)
	push_tristate(mut out, 'strictNullChecks', o.strict_null_checks)
	push_tristate(mut out, 'strictPropertyInitialization', o.strict_property_initialization)
	push_tristate(mut out, 'useDefineForClassFields', o.use_define_for_class_fields)
	push_tristate(mut out, 'useUnknownInCatchVariables', o.use_unknown_in_catch_variables)
	push_tristate(mut out, 'verbatimModuleSyntax', o.verbatim_module_syntax)
	push_tristate(mut out, 'noCheck', o.no_check)
	push_tristate(mut out, 'singleThreaded', o.single_threaded)
	push_tristate(mut out, 'fast', o.fast)
	return out
}

fn relative_display(file string, base string, cur_dir string) string {
	b := if base != '' { base } else { cur_dir }
	rel := fs.get_relative_path_from_directory(b, file, fs.ComparePathsOptions{
		use_case_sensitive_file_names: true
		current_directory:             b
	})
	if rel != '' {
		return rel
	}
	return file
}

fn escape_json_str(s string) string {
	return s.replace('\\', '\\\\').replace('"', '\\"')
}
