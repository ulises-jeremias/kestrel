module emit

import diag
import module as tsmod
import strings
import x.json2

pub const kestrel_compiler_version = '7.1.2'

pub type BuildInfoFileId = int
pub type BuildInfoFileIdListId = int
pub type FileEmitKind = u32

pub const file_emit_none = FileEmitKind(0)
pub const file_emit_js = FileEmitKind(1) << 0
pub const file_emit_js_map = FileEmitKind(1) << 1
pub const file_emit_js_inline_map = FileEmitKind(1) << 2
pub const file_emit_dts = FileEmitKind(1) << 3
pub const file_emit_dts_map = FileEmitKind(1) << 4
pub const file_emit_all_js = file_emit_js | file_emit_js_map | file_emit_js_inline_map
pub const file_emit_all_dts = file_emit_dts | file_emit_dts_map
pub const file_emit_all = file_emit_all_js | file_emit_all_dts

pub struct BuildInfoFileInfo {
pub mut:
	version              string
	signature            string
	no_signature         bool
	affects_global_scope bool
	implied_node_format  tsmod.ResolutionMode = .commonjs
}

pub struct BuildInfoRoot {
pub mut:
	start           BuildInfoFileId
	end             BuildInfoFileId
	non_incremental string
}

pub struct BuildInfoReferenceMapEntry {
pub mut:
	file_id         BuildInfoFileId
	file_id_list_id BuildInfoFileIdListId
}

pub struct BuildInfoDiagnostic {
pub mut:
	file                BuildInfoFileId
	no_file             bool
	pos                 int
	end                 int
	code                i32
	category            int
	source              string
	message_text        string
	message_key         string
	message_args        []string
	reports_unnecessary bool
	reports_deprecated  bool
	skipped_on_no_emit  bool
}

pub struct BuildInfoDiagnosticsOfFile {
pub mut:
	file_id     BuildInfoFileId
	diagnostics []BuildInfoDiagnostic
}

pub struct BuildInfoSemanticDiagnostic {
pub mut:
	file_id     BuildInfoFileId // Non-zero when file is unchanged & cached with 0 diagnostics
	diagnostics ?BuildInfoDiagnosticsOfFile
}

pub struct BuildInfoFilePendingEmit {
pub mut:
	file_id   BuildInfoFileId
	emit_kind FileEmitKind
}

pub struct BuildInfoEmitSignature {
pub mut:
	file_id                 BuildInfoFileId
	signature               string
	no_diff_write           bool
	differs_only_in_dts_map bool
	differs_in_options      bool
}

pub struct BuildInfoProgram {
pub mut:
	file_names                    []string
	file_infos                    []BuildInfoFileInfo
	root                          []BuildInfoRoot
	package_jsons                 []string
	missing_package_jsons         []string
	options                       map[string]json2.Any
	file_ids_list                 [][]BuildInfoFileId
	referenced_map                []BuildInfoReferenceMapEntry
	semantic_diagnostics_per_file []BuildInfoSemanticDiagnostic
	emit_diagnostics_per_file     []BuildInfoDiagnosticsOfFile
	affected_files_pending_emit   []BuildInfoFilePendingEmit
	change_file_set               []BuildInfoFileId
	latest_changed_dts_file       string
	emit_signatures               []BuildInfoEmitSignature
	errors                        bool
}

pub struct BuildInfo {
pub mut:
	program ?BuildInfoProgram
	version string = kestrel_compiler_version
}

// compute_content_hash implements the emit compute content hash operation.
pub fn compute_content_hash(content string) string {
	return xxh3_128_hex(content)
}

// compiler_options_to_build_info_map implements the emit compiler options to build info map operation.
pub fn compiler_options_to_build_info_map(opts &tsmod.CompilerOptions) map[string]json2.Any {
	mut m := map[string]json2.Any{}
	if opts.target != .none_ {
		m['target'] = json2.Any(int(opts.target))
	}
	if opts.module != .none_ {
		m['module'] = json2.Any(int(opts.module))
	}
	if opts.module_resolution != .unknown {
		m['moduleResolution'] = json2.Any(int(opts.module_resolution))
	}
	if opts.module_detection != .none_ {
		m['moduleDetection'] = json2.Any(int(opts.module_detection))
	}
	if opts.jsx != .none_ {
		m['jsx'] = json2.Any(int(opts.jsx))
	}
	if opts.jsx_factory.len > 0 {
		m['jsxFactory'] = json2.Any(opts.jsx_factory)
	}
	if opts.jsx_fragment_factory.len > 0 {
		m['jsxFragmentFactory'] = json2.Any(opts.jsx_fragment_factory)
	}
	if opts.jsx_import_source.len > 0 {
		m['jsxImportSource'] = json2.Any(opts.jsx_import_source)
	}
	if opts.react_namespace.len > 0 {
		m['reactNamespace'] = json2.Any(opts.react_namespace)
	}
	if opts.new_line != .none_ {
		m['newLine'] = json2.Any(int(opts.new_line))
	}
	if opts.out_dir.len > 0 {
		m['outDir'] = json2.Any(opts.out_dir)
	}
	if opts.root_dir.len > 0 {
		m['rootDir'] = json2.Any(opts.root_dir)
	}
	if opts.declaration_dir.len > 0 {
		m['declarationDir'] = json2.Any(opts.declaration_dir)
	}
	if opts.ts_build_info_file.len > 0 {
		m['tsBuildInfoFile'] = json2.Any(opts.ts_build_info_file)
	}
	if !opts.allow_js.is_unknown() {
		m['allowJs'] = json2.Any(opts.allow_js.is_true())
	}
	if !opts.check_js.is_unknown() {
		m['checkJs'] = json2.Any(opts.check_js.is_true())
	}
	if !opts.strict.is_unknown() {
		m['strict'] = json2.Any(opts.strict.is_true())
	}
	if !opts.declaration.is_unknown() {
		m['declaration'] = json2.Any(opts.declaration.is_true())
	}
	if !opts.declaration_map.is_unknown() {
		m['declarationMap'] = json2.Any(opts.declaration_map.is_true())
	}
	if !opts.source_map.is_unknown() {
		m['sourceMap'] = json2.Any(opts.source_map.is_true())
	}
	if !opts.composite.is_unknown() {
		m['composite'] = json2.Any(opts.composite.is_true())
	}
	if !opts.isolated_declarations.is_unknown() {
		m['isolatedDeclarations'] = json2.Any(opts.isolated_declarations.is_true())
	}
	if !opts.isolated_modules.is_unknown() {
		m['isolatedModules'] = json2.Any(opts.isolated_modules.is_true())
	}
	if !opts.preserve_const_enums.is_unknown() {
		m['preserveConstEnums'] = json2.Any(opts.preserve_const_enums.is_true())
	}
	if !opts.emit_declaration_only.is_unknown() {
		m['emitDeclarationOnly'] = json2.Any(opts.emit_declaration_only.is_true())
	}
	if !opts.emit_bom.is_unknown() {
		m['emitBOM'] = json2.Any(opts.emit_bom.is_true())
	}
	if !opts.inline_source_map.is_unknown() {
		m['inlineSourceMap'] = json2.Any(opts.inline_source_map.is_true())
	}
	if !opts.inline_sources.is_unknown() {
		m['inlineSources'] = json2.Any(opts.inline_sources.is_true())
	}
	if opts.source_root.len > 0 {
		m['sourceRoot'] = json2.Any(opts.source_root)
	}
	if opts.map_root.len > 0 {
		m['mapRoot'] = json2.Any(opts.map_root)
	}
	if !opts.remove_comments.is_unknown() {
		m['removeComments'] = json2.Any(opts.remove_comments.is_true())
	}
	if !opts.strip_internal.is_unknown() {
		m['stripInternal'] = json2.Any(opts.strip_internal.is_true())
	}
	if !opts.import_helpers.is_unknown() {
		m['importHelpers'] = json2.Any(opts.import_helpers.is_true())
	}
	if !opts.no_emit_helpers.is_unknown() {
		m['noEmitHelpers'] = json2.Any(opts.no_emit_helpers.is_true())
	}
	if !opts.no_emit_on_error.is_unknown() {
		m['noEmitOnError'] = json2.Any(opts.no_emit_on_error.is_true())
	}
	if !opts.no_error_truncation.is_unknown() {
		m['noErrorTruncation'] = json2.Any(opts.no_error_truncation.is_true())
	}
	if !opts.downlevel_iteration.is_unknown() {
		m['downlevelIteration'] = json2.Any(opts.downlevel_iteration.is_true())
	}
	if !opts.verbatim_module_syntax.is_unknown() {
		m['verbatimModuleSyntax'] = json2.Any(opts.verbatim_module_syntax.is_true())
	}
	if !opts.erasable_syntax_only.is_unknown() {
		m['erasableSyntaxOnly'] = json2.Any(opts.erasable_syntax_only.is_true())
	}
	if !opts.no_implicit_any.is_unknown() {
		m['noImplicitAny'] = json2.Any(opts.no_implicit_any.is_true())
	}
	if !opts.strict_null_checks.is_unknown() {
		m['strictNullChecks'] = json2.Any(opts.strict_null_checks.is_true())
	}
	if !opts.strict_function_types.is_unknown() {
		m['strictFunctionTypes'] = json2.Any(opts.strict_function_types.is_true())
	}
	if !opts.strict_bind_call_apply.is_unknown() {
		m['strictBindCallApply'] = json2.Any(opts.strict_bind_call_apply.is_true())
	}
	if !opts.strict_property_initialization.is_unknown() {
		m['strictPropertyInitialization'] = json2.Any(opts.strict_property_initialization.is_true())
	}
	if !opts.strict_builtin_iterator_return.is_unknown() {
		m['strictBuiltinIteratorReturn'] = json2.Any(opts.strict_builtin_iterator_return.is_true())
	}
	if !opts.no_implicit_this.is_unknown() {
		m['noImplicitThis'] = json2.Any(opts.no_implicit_this.is_true())
	}
	if !opts.use_unknown_in_catch_variables.is_unknown() {
		m['useUnknownInCatchVariables'] = json2.Any(opts.use_unknown_in_catch_variables.is_true())
	}
	if !opts.always_strict.is_unknown() {
		m['alwaysStrict'] = json2.Any(opts.always_strict.is_true())
	}
	if !opts.stable_type_ordering.is_unknown() {
		m['stableTypeOrdering'] = json2.Any(opts.stable_type_ordering.is_true())
	}
	if !opts.no_unused_locals.is_unknown() {
		m['noUnusedLocals'] = json2.Any(opts.no_unused_locals.is_true())
	}
	if !opts.no_unused_parameters.is_unknown() {
		m['noUnusedParameters'] = json2.Any(opts.no_unused_parameters.is_true())
	}
	if !opts.exact_optional_property_types.is_unknown() {
		m['exactOptionalPropertyTypes'] = json2.Any(opts.exact_optional_property_types.is_true())
	}
	if !opts.no_implicit_returns.is_unknown() {
		m['noImplicitReturns'] = json2.Any(opts.no_implicit_returns.is_true())
	}
	if !opts.no_fallthrough_cases_in_switch.is_unknown() {
		m['noFallthroughCasesInSwitch'] = json2.Any(opts.no_fallthrough_cases_in_switch.is_true())
	}
	if !opts.no_unchecked_indexed_access.is_unknown() {
		m['noUncheckedIndexedAccess'] = json2.Any(opts.no_unchecked_indexed_access.is_true())
	}
	if !opts.no_implicit_override.is_unknown() {
		m['noImplicitOverride'] = json2.Any(opts.no_implicit_override.is_true())
	}
	if !opts.no_property_access_from_index_signature.is_unknown() {
		m['noPropertyAccessFromIndexSignature'] = json2.Any(opts.no_property_access_from_index_signature.is_true())
	}
	if !opts.es_module_interop.is_unknown() {
		m['esModuleInterop'] = json2.Any(opts.es_module_interop.is_true())
	}
	if !opts.allow_synthetic_default_imports.is_unknown() {
		m['allowSyntheticDefaultImports'] = json2.Any(opts.allow_synthetic_default_imports.is_true())
	}
	if !opts.allow_umd_global_access.is_unknown() {
		m['allowUmdGlobalAccess'] = json2.Any(opts.allow_umd_global_access.is_true())
	}
	if !opts.allow_importing_ts_extensions.is_unknown() {
		m['allowImportingTsExtensions'] = json2.Any(opts.allow_importing_ts_extensions.is_true())
	}
	if !opts.allow_arbitrary_extensions.is_unknown() {
		m['allowArbitraryExtensions'] = json2.Any(opts.allow_arbitrary_extensions.is_true())
	}
	if !opts.deduplicate_packages.is_unknown() {
		m['deduplicatePackages'] = json2.Any(opts.deduplicate_packages.is_true())
	}
	if !opts.assume_changes_only_affect_direct_dependencies.is_unknown() {
		m['assumeChangesOnlyAffectDirectDependencies'] = json2.Any(opts.assume_changes_only_affect_direct_dependencies.is_true())
	}
	if !opts.no_unchecked_side_effect_imports.is_unknown() {
		m['noUncheckedSideEffectImports'] = json2.Any(opts.no_unchecked_side_effect_imports.is_true())
	}
	if !opts.skip_lib_check.is_unknown() {
		m['skipLibCheck'] = json2.Any(opts.skip_lib_check.is_true())
	}
	if !opts.skip_default_lib_check.is_unknown() {
		m['skipDefaultLibCheck'] = json2.Any(opts.skip_default_lib_check.is_true())
	}
	if !opts.allow_unused_labels.is_unknown() {
		m['allowUnusedLabels'] = json2.Any(opts.allow_unused_labels.is_true())
	}
	if !opts.allow_unreachable_code.is_unknown() {
		m['allowUnreachableCode'] = json2.Any(opts.allow_unreachable_code.is_true())
	}
	if !opts.use_define_for_class_fields.is_unknown() {
		m['useDefineForClassFields'] = json2.Any(opts.use_define_for_class_fields.is_true())
	}
	if cc := opts.custom_conditions {
		mut arr := []json2.Any{cap: cc.len}
		for cond in cc {
			arr << json2.Any(cond)
		}
		m['customConditions'] = json2.Any(arr)
	}
	if !opts.rewrite_relative_import_extensions.is_unknown() {
		m['rewriteRelativeImportExtensions'] = json2.Any(opts.rewrite_relative_import_extensions.is_true())
	}
	if !opts.experimental_decorators.is_unknown() {
		m['experimentalDecorators'] = json2.Any(opts.experimental_decorators.is_true())
	}
	if !opts.emit_decorator_metadata.is_unknown() {
		m['emitDecoratorMetadata'] = json2.Any(opts.emit_decorator_metadata.is_true())
	}
	if p := opts.paths {
		if p.entries.len > 0 {
			mut pm := map[string]json2.Any{}
			for entry in p.entries {
				if subs := entry.substitutions {
					mut arr := []json2.Any{cap: subs.len}
					for t in subs {
						arr << json2.Any(t)
					}
					pm[entry.pattern] = json2.Any(arr)
				}
			}
			m['paths'] = json2.Any(pm)
		}
	}
	if opts.paths_base_path.len > 0 {
		m['pathsBasePath'] = json2.Any(opts.paths_base_path)
	}
	return m
}

// ============================================================================
// JSON Serialization (matches TS7 buildInfo.go flat compact schema)
// ============================================================================

// to_json serializes a BuildInfo structure into TS7 compact JSON format.
pub fn (b &BuildInfo) to_json() string {
	mut sb := strings.new_builder(1024)
	sb.write_u8(`{`)
	mut first := true
	if b.version.len > 0 {
		first = write_key_sep(mut sb, first, 'version')
		append_json_string(mut sb, b.version)
	}
	if prog := b.program {
		first = prog.write_fields_json(mut sb, first)
	}
	sb.write_u8(`}`)
	return unsafe { sb.str_and_free() }
}

@[noinline]
fn (p &BuildInfoProgram) write_field_root(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'root')
	sb.write_u8(`[`)
	for i, r in p.root {
		if i > 0 {
			sb.write_u8(`,`)
		}
		r.write_json(mut sb)
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn write_field_string_array(mut sb strings.Builder, start_first bool, key string, items []string) bool {
	first := write_key_sep(mut sb, start_first, key)
	sb.write_u8(`[`)
	for i, s in items {
		if i > 0 {
			sb.write_u8(`,`)
		}
		append_json_string(mut sb, s)
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_file_names(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'fileNames')
	sb.write_u8(`[`)
	for i, name in p.file_names {
		if i > 0 {
			sb.write_u8(`,`)
		}
		append_json_string(mut sb, name)
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_file_infos(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'fileInfos')
	sb.write_u8(`[`)
	for i, fi in p.file_infos {
		if i > 0 {
			sb.write_u8(`,`)
		}
		fi.write_json(mut sb)
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_file_ids_list(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'fileIdsList')
	sb.write_u8(`[`)
	for i, list in p.file_ids_list {
		if i > 0 {
			sb.write_u8(`,`)
		}
		sb.write_u8(`[`)
		for j, fid in list {
			if j > 0 {
				sb.write_u8(`,`)
			}
			sb.write_string('${fid}')
		}
		sb.write_u8(`]`)
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_referenced_map(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'referencedMap')
	sb.write_u8(`[`)
	for i, entry in p.referenced_map {
		if i > 0 {
			sb.write_u8(`,`)
		}
		sb.write_string('[${entry.file_id},${entry.file_id_list_id}]')
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_semantic_diagnostics(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'semanticDiagnosticsPerFile')
	sb.write_u8(`[`)
	for i, sd in p.semantic_diagnostics_per_file {
		if i > 0 {
			sb.write_u8(`,`)
		}
		if sd.file_id != 0 {
			sb.write_string('${sd.file_id}')
		} else if d := sd.diagnostics {
			d.write_json(mut sb)
		} else {
			sb.write_string('0')
		}
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_emit_diagnostics(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'emitDiagnosticsPerFile')
	sb.write_u8(`[`)
	for i, ed in p.emit_diagnostics_per_file {
		if i > 0 {
			sb.write_u8(`,`)
		}
		ed.write_json(mut sb)
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_change_file_set(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'changeFileSet')
	sb.write_u8(`[`)
	for i, fid in p.change_file_set {
		if i > 0 {
			sb.write_u8(`,`)
		}
		sb.write_string('${fid}')
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_affected_files(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'affectedFilesPendingEmit')
	sb.write_u8(`[`)
	for i, pe in p.affected_files_pending_emit {
		if i > 0 {
			sb.write_u8(`,`)
		}
		if pe.emit_kind == 0 {
			sb.write_string('${pe.file_id}')
		} else if pe.emit_kind == file_emit_all_dts {
			sb.write_string('[${pe.file_id}]')
		} else {
			sb.write_string('[${pe.file_id},${pe.emit_kind}]')
		}
	}
	sb.write_u8(`]`)
	return first
}

@[noinline]
fn (p &BuildInfoProgram) write_field_emit_signatures(mut sb strings.Builder, start_first bool) bool {
	first := write_key_sep(mut sb, start_first, 'emitSignatures')
	sb.write_u8(`[`)
	for i, es in p.emit_signatures {
		if i > 0 {
			sb.write_u8(`,`)
		}
		if es.signature.len == 0 && !es.no_diff_write && !es.differs_only_in_dts_map
			&& !es.differs_in_options {
			sb.write_string('${es.file_id}')
		} else if es.differs_only_in_dts_map {
			sb.write_string('[${es.file_id},[]]')
		} else if es.differs_in_options {
			sb.write_string('[${es.file_id},[')
			append_json_string(mut sb, es.signature)
			sb.write_string(']]')
		} else if !es.no_diff_write {
			sb.write_string('[${es.file_id},')
			append_json_string(mut sb, es.signature)
			sb.write_u8(`]`)
		} else {
			sb.write_string('[${es.file_id},')
			append_json_string(mut sb, es.signature)
			sb.write_string(',true]')
		}
	}
	sb.write_u8(`]`)
	return first
}

fn (p &BuildInfoProgram) write_fields_json(mut sb strings.Builder, start_first bool) bool {
	mut first := start_first

	if p.errors {
		first = write_key_sep(mut sb, first, 'errors')
		sb.write_string('true')
	}

	if p.root.len > 0 {
		first = p.write_field_root(mut sb, first)
	}

	if p.package_jsons.len > 0 {
		first = write_field_string_array(mut sb, first, 'packageJsons', p.package_jsons)
	}

	if p.missing_package_jsons.len > 0 {
		first = write_field_string_array(mut sb, first, 'missingPackageJsons', p.missing_package_jsons)
	}

	if p.file_names.len > 0 {
		first = p.write_field_file_names(mut sb, first)
	}

	if p.file_infos.len > 0 {
		first = p.write_field_file_infos(mut sb, first)
	}

	if p.file_ids_list.len > 0 {
		first = p.write_field_file_ids_list(mut sb, first)
	}

	if p.options.len > 0 {
		first = write_key_sep(mut sb, first, 'options')
		write_json_any_map(mut sb, p.options)
	}

	if p.referenced_map.len > 0 {
		first = p.write_field_referenced_map(mut sb, first)
	}

	if p.semantic_diagnostics_per_file.len > 0 {
		first = p.write_field_semantic_diagnostics(mut sb, first)
	}

	if p.emit_diagnostics_per_file.len > 0 {
		first = p.write_field_emit_diagnostics(mut sb, first)
	}

	if p.change_file_set.len > 0 {
		first = p.write_field_change_file_set(mut sb, first)
	}

	if p.affected_files_pending_emit.len > 0 {
		first = p.write_field_affected_files(mut sb, first)
	}

	if p.latest_changed_dts_file.len > 0 {
		first = write_key_sep(mut sb, first, 'latestChangedDtsFile')
		append_json_string(mut sb, p.latest_changed_dts_file)
	}

	if p.emit_signatures.len > 0 {
		first = p.write_field_emit_signatures(mut sb, first)
	}

	return first
}

fn write_key_sep(mut sb strings.Builder, first bool, key string) bool {
	if !first {
		sb.write_u8(`,`)
	}
	append_json_string(mut sb, key)
	sb.write_u8(`:`)
	return false
}

const ts7_compiler_options_order = [
	'allowJs',
	'allowArbitraryExtensions',
	'allowImportingTsExtensions',
	'allowUmdGlobalAccess',
	'allowUnreachableCode',
	'allowUnusedLabels',
	'assumeChangesOnlyAffectDirectDependencies',
	'checkJs',
	'customConditions',
	'composite',
	'emitDeclarationOnly',
	'emitBOM',
	'emitDecoratorMetadata',
	'declaration',
	'declarationDir',
	'declarationMap',
	'deduplicatePackages',
	'erasableSyntaxOnly',
	'exactOptionalPropertyTypes',
	'experimentalDecorators',
	'isolatedModules',
	'isolatedDeclarations',
	'importHelpers',
	'inlineSourceMap',
	'inlineSources',
	'jsx',
	'jsxFactory',
	'jsxFragmentFactory',
	'jsxImportSource',
	'mapRoot',
	'module',
	'moduleResolution',
	'moduleDetection',
	'newLine',
	'noErrorTruncation',
	'noFallthroughCasesInSwitch',
	'noImplicitAny',
	'noImplicitThis',
	'noImplicitReturns',
	'noEmitHelpers',
	'noPropertyAccessFromIndexSignature',
	'noUncheckedIndexedAccess',
	'noEmitOnError',
	'noUnusedLocals',
	'noUnusedParameters',
	'noImplicitOverride',
	'noUncheckedSideEffectImports',
	'outDir',
	'paths',
	'preserveConstEnums',
	'removeComments',
	'rewriteRelativeImportExtensions',
	'reactNamespace',
	'rootDir',
	'skipLibCheck',
	'stableTypeOrdering',
	'strict',
	'strictBindCallApply',
	'strictBuiltinIteratorReturn',
	'strictFunctionTypes',
	'strictNullChecks',
	'strictPropertyInitialization',
	'stripInternal',
	'skipDefaultLibCheck',
	'sourceMap',
	'sourceRoot',
	'target',
	'tsBuildInfoFile',
	'useDefineForClassFields',
	'useUnknownInCatchVariables',
	'verbatimModuleSyntax',
	'downlevelIteration',
	'alwaysStrict',
	'esModuleInterop',
	'allowSyntheticDefaultImports',
]!

fn write_json_any_map(mut sb strings.Builder, m map[string]json2.Any) {
	mut ordered := []string{cap: m.len}
	mut seen := map[string]bool{}
	for k in ts7_compiler_options_order {
		if k in m {
			ordered << k
			seen[k] = true
		}
	}
	mut extra := []string{}
	for k in m.keys() {
		if k !in seen {
			extra << k
		}
	}
	extra.sort()
	for k in extra {
		ordered << k
	}
	sb.write_u8(`{`)
	for i, k in ordered {
		if i > 0 {
			sb.write_u8(`,`)
		}
		append_json_string(mut sb, k)
		sb.write_u8(`:`)
		sb.write_string((m[k] or { json2.Any('') }).json_str())
	}
	sb.write_u8(`}`)
}

fn (fi &BuildInfoFileInfo) write_json(mut sb strings.Builder) {
	// Compact string shorthand matching TS7 buildInfo.go
	if !fi.no_signature && fi.version == fi.signature && !fi.affects_global_scope
		&& fi.implied_node_format == .commonjs {
		append_json_string(mut sb, fi.version)
		return
	}
	sb.write_u8(`{`)
	mut first := true
	if fi.version.len > 0 {
		first = write_key_sep(mut sb, first, 'version')
		append_json_string(mut sb, fi.version)
	}
	if fi.no_signature {
		first = write_key_sep(mut sb, first, 'noSignature')
		sb.write_string('true')
	} else if fi.signature.len > 0 && fi.signature != fi.version {
		first = write_key_sep(mut sb, first, 'signature')
		append_json_string(mut sb, fi.signature)
	}
	if fi.affects_global_scope {
		first = write_key_sep(mut sb, first, 'affectsGlobalScope')
		sb.write_string('true')
	}
	if fi.implied_node_format != .none_ {
		first = write_key_sep(mut sb, first, 'impliedNodeFormat')
		sb.write_string('${int(fi.implied_node_format)}')
	}
	sb.write_u8(`}`)
}

fn (r &BuildInfoRoot) write_json(mut sb strings.Builder) {
	if r.start != 0 {
		if r.end != 0 {
			sb.write_string('[${r.start},${r.end}]')
		} else {
			sb.write_string('${r.start}')
		}
	} else {
		append_json_string(mut sb, r.non_incremental)
	}
}

fn (d &BuildInfoDiagnosticsOfFile) write_json(mut sb strings.Builder) {
	sb.write_string('[${d.file_id},[')
	for i, diag_item in d.diagnostics {
		if i > 0 {
			sb.write_u8(`,`)
		}
		diag_item.write_json(mut sb)
	}
	sb.write_string(']]')
}

fn (d &BuildInfoDiagnostic) write_json(mut sb strings.Builder) {
	sb.write_u8(`{`)
	mut first := true
	if d.file != 0 {
		first = write_key_sep(mut sb, first, 'file')
		sb.write_string('${d.file}')
	}
	if d.no_file {
		first = write_key_sep(mut sb, first, 'noFile')
		sb.write_string('true')
	}
	if d.pos != 0 {
		first = write_key_sep(mut sb, first, 'pos')
		sb.write_string('${d.pos}')
	}
	if d.end != 0 {
		first = write_key_sep(mut sb, first, 'end')
		sb.write_string('${d.end}')
	}
	if d.code != 0 {
		first = write_key_sep(mut sb, first, 'code')
		sb.write_string('${d.code}')
	}
	if d.category != 0 {
		first = write_key_sep(mut sb, first, 'category')
		sb.write_string('${d.category}')
	}
	if d.source.len > 0 {
		first = write_key_sep(mut sb, first, 'source')
		append_json_string(mut sb, d.source)
	}
	mut msg_key := d.message_key
	mut msg_args := []string{}
	if msg_key.len > 0 {
		msg_args = d.message_args.clone()
	} else if d.code != 0 && d.message_text.len > 0 {
		msg_key, msg_args = extract_diagnostic_key_and_args(d.code, d.message_text)
	}
	if msg_key.len > 0 {
		first = write_key_sep(mut sb, first, 'messageKey')
		append_json_string(mut sb, msg_key)
		if msg_args.len > 0 {
			first = write_key_sep(mut sb, first, 'messageArgs')
			sb.write_u8(`[`)
			for i, arg in msg_args {
				if i > 0 {
					sb.write_u8(`,`)
				}
				append_json_string(mut sb, arg)
			}
			sb.write_u8(`]`)
		}
	} else if d.message_text.len > 0 {
		first = write_key_sep(mut sb, first, 'messageText')
		append_json_string(mut sb, d.message_text)
	}
	if d.reports_unnecessary {
		first = write_key_sep(mut sb, first, 'reportsUnnecessary')
		sb.write_string('true')
	}
	if d.reports_deprecated {
		first = write_key_sep(mut sb, first, 'reportsDeprecated')
		sb.write_string('true')
	}
	if d.skipped_on_no_emit {
		first = write_key_sep(mut sb, first, 'skippedOnNoEmit')
		sb.write_string('true')
	}
	sb.write_u8(`}`)
}

// ============================================================================
// JSON Deserialization
// ============================================================================

// parse_build_info parses TS7 or legacy JSON into a BuildInfo structure.
pub fn parse_build_info(raw_json string) !BuildInfo {
	val := json2.decode[json2.Any](raw_json)!
	obj := val.as_map()
	mut info := BuildInfo{
		version: if v := obj['version'] { v.str() } else { '' }
	}
	if p_val := obj['program'] {
		info.program = parse_build_info_program(p_val)!
	} else if has_top_level_build_info_program_fields(obj) {
		info.program = parse_build_info_program(val)!
	}
	return info
}

fn has_top_level_build_info_program_fields(obj map[string]json2.Any) bool {
	return 'fileNames' in obj || 'fileInfos' in obj || 'root' in obj
		|| 'packageJsons' in obj || 'missingPackageJsons' in obj || 'options' in obj
		|| 'fileIdsList' in obj || 'referencedMap' in obj
		|| 'semanticDiagnosticsPerFile' in obj || 'emitDiagnosticsPerFile' in obj
		|| 'affectedFilesPendingEmit' in obj || 'changeFileSet' in obj
		|| 'latestChangedDtsFile' in obj || 'emitSignatures' in obj || 'errors' in obj
}

fn parse_build_info_program(val json2.Any) !BuildInfoProgram {
	obj := val.as_map()
	mut p := BuildInfoProgram{}

	if fn_val := obj['fileNames'] {
		for item in fn_val.as_array() {
			p.file_names << item.str()
		}
	}
	if fi_val := obj['fileInfos'] {
		for item in fi_val.as_array() {
			p.file_infos << parse_build_info_file_info(item)
		}
	}
	if rt_val := obj['root'] {
		for item in rt_val.as_array() {
			p.root << parse_build_info_root(item)
		}
	}
	if pj_val := obj['packageJsons'] {
		for item in pj_val.as_array() {
			p.package_jsons << item.str()
		}
	}
	if mpj_val := obj['missingPackageJsons'] {
		for item in mpj_val.as_array() {
			p.missing_package_jsons << item.str()
		}
	}
	if opt_val := obj['options'] {
		p.options = opt_val.as_map()
	}
	if fl_val := obj['fileIdsList'] {
		for arr_item in fl_val.as_array() {
			mut inner := []BuildInfoFileId{}
			for id_item in arr_item.as_array() {
				inner << BuildInfoFileId(id_item.int())
			}
			p.file_ids_list << inner
		}
	}
	if rm_val := obj['referencedMap'] {
		for item in rm_val.as_array() {
			arr := item.as_array()
			if arr.len >= 2 {
				p.referenced_map << BuildInfoReferenceMapEntry{
					file_id:         BuildInfoFileId(arr[0].int())
					file_id_list_id: BuildInfoFileIdListId(arr[1].int())
				}
			}
		}
	}
	if sd_val := obj['semanticDiagnosticsPerFile'] {
		for item in sd_val.as_array() {
			match item {
				[]json2.Any {
					p.semantic_diagnostics_per_file << BuildInfoSemanticDiagnostic{
						diagnostics: parse_build_info_diags_of_file(item)
					}
				}
				else {
					p.semantic_diagnostics_per_file << BuildInfoSemanticDiagnostic{
						file_id: BuildInfoFileId(item.int())
					}
				}
			}
		}
	}
	if ed_val := obj['emitDiagnosticsPerFile'] {
		for item in ed_val.as_array() {
			p.emit_diagnostics_per_file << parse_build_info_diags_of_file(item.as_array())
		}
	}
	if pe_val := obj['affectedFilesPendingEmit'] {
		for item in pe_val.as_array() {
			match item {
				[]json2.Any {
					if item.len == 1 {
						p.affected_files_pending_emit << BuildInfoFilePendingEmit{
							file_id:   BuildInfoFileId(item[0].int())
							emit_kind: file_emit_all_dts
						}
					} else if item.len >= 2 {
						p.affected_files_pending_emit << BuildInfoFilePendingEmit{
							file_id:   BuildInfoFileId(item[0].int())
							emit_kind: FileEmitKind(u32(item[1].int()))
						}
					}
				}
				else {
					p.affected_files_pending_emit << BuildInfoFilePendingEmit{
						file_id:   BuildInfoFileId(item.int())
						emit_kind: file_emit_none
					}
				}
			}
		}
	}
	if cf_val := obj['changeFileSet'] {
		for item in cf_val.as_array() {
			p.change_file_set << BuildInfoFileId(item.int())
		}
	}
	if ld_val := obj['latestChangedDtsFile'] {
		p.latest_changed_dts_file = ld_val.str()
	}
	if es_val := obj['emitSignatures'] {
		for item in es_val.as_array() {
			match item {
				[]json2.Any {
					if item.len >= 2 {
						second := item[1]
						match second {
							[]json2.Any {
								if second.len == 0 {
									p.emit_signatures << BuildInfoEmitSignature{
										file_id:                 BuildInfoFileId(item[0].int())
										differs_only_in_dts_map: true
									}
								} else {
									p.emit_signatures << BuildInfoEmitSignature{
										file_id:            BuildInfoFileId(item[0].int())
										signature:          second[0].str()
										differs_in_options: true
									}
								}
							}
							else {
								p.emit_signatures << BuildInfoEmitSignature{
									file_id:       BuildInfoFileId(item[0].int())
									signature:     second.str()
									no_diff_write: item.len >= 3 && item[2].bool()
								}
							}
						}
					}
				}
				else {
					p.emit_signatures << BuildInfoEmitSignature{
						file_id: BuildInfoFileId(item.int())
					}
				}
			}
		}
	}
	if err_val := obj['errors'] {
		p.errors = err_val.bool()
	}
	return p
}

fn parse_build_info_file_info(val json2.Any) BuildInfoFileInfo {
	match val {
		string {
			return BuildInfoFileInfo{
				version:             val
				signature:           val
				implied_node_format: .commonjs
			}
		}
		else {
			obj := val.as_map()
			ver := if v := obj['version'] { v.str() } else { '' }
			no_sig := if v := obj['noSignature'] { v.bool() } else { false }
			sig := if no_sig {
				''
			} else if v := obj['signature'] {
				v.str()
			} else {
				ver
			}
			aff := if v := obj['affectsGlobalScope'] { v.bool() } else { false }
			fmt := if v := obj['impliedNodeFormat'] {
				unsafe { tsmod.ResolutionMode(v.int()) }
			} else {
				tsmod.ResolutionMode.commonjs
			}
			return BuildInfoFileInfo{
				version:              ver
				signature:            sig
				no_signature:         no_sig
				affects_global_scope: aff
				implied_node_format:  fmt
			}
		}
	}
}

fn parse_build_info_root(val json2.Any) BuildInfoRoot {
	match val {
		[]json2.Any {
			if val.len >= 2 {
				return BuildInfoRoot{
					start: BuildInfoFileId(val[0].int())
					end:   BuildInfoFileId(val[1].int())
				}
			}
			return BuildInfoRoot{}
		}
		string {
			return BuildInfoRoot{
				non_incremental: val
			}
		}
		else {
			return BuildInfoRoot{
				start: BuildInfoFileId(val.int())
			}
		}
	}
}

fn parse_build_info_diags_of_file(arr []json2.Any) BuildInfoDiagnosticsOfFile {
	if arr.len < 2 {
		return BuildInfoDiagnosticsOfFile{}
	}
	mut diags := []BuildInfoDiagnostic{}
	for item in arr[1].as_array() {
		m := item.as_map()
		mkey := if v := m['messageKey'] { v.str() } else { '' }
		mut margs := []string{}
		if v := m['messageArgs'] {
			for a in v.as_array() {
				margs << a.str()
			}
		}
		mut mtext := if v := m['messageText'] { v.str() } else { '' }
		if mtext.len == 0 && mkey.len > 0 {
			if tmpl := diag.diagnostic_by_key(mkey) {
				mtext = diag.format_template(tmpl.text, margs)
			}
		}
		diags << BuildInfoDiagnostic{
			file:                if v := m['file'] { BuildInfoFileId(v.int()) } else { 0 }
			no_file:             if v := m['noFile'] { v.bool() } else { false }
			pos:                 if v := m['pos'] { v.int() } else { 0 }
			end:                 if v := m['end'] { v.int() } else { 0 }
			code:                if v := m['code'] { i32(v.int()) } else { 0 }
			category:            if v := m['category'] { v.int() } else { 0 }
			source:              if v := m['source'] { v.str() } else { '' }
			message_text:        mtext
			message_key:         mkey
			message_args:        margs
			reports_unnecessary: if v := m['reportsUnnecessary'] { v.bool() } else { false }
			reports_deprecated:  if v := m['reportsDeprecated'] { v.bool() } else { false }
			skipped_on_no_emit:  if v := m['skippedOnNoEmit'] { v.bool() } else { false }
		}
	}
	return BuildInfoDiagnosticsOfFile{
		file_id:     BuildInfoFileId(arr[0].int())
		diagnostics: diags
	}
}

fn extract_diagnostic_key_and_args(code i32, message_text string) (string, []string) {
	if code <= 0 || message_text == '' {
		return '', []string{}
	}
	tmpl := diag.diagnostic_by_code(u32(code)) or { return '', []string{} }
	args := extract_template_args(tmpl.text, message_text) or { return '', []string{} }
	return tmpl.key, args
}

fn extract_template_args(tmpl string, msg string) ?[]string {
	if !tmpl.contains('{') {
		if tmpl == msg {
			return []string{}
		}
		return none
	}
	mut lits := []string{}
	mut slots := []int{}
	mut max_idx := -1
	mut last := 0
	mut i := 0
	for i < tmpl.len {
		if tmpl[i] == `{` {
			mut j := i + 1
			for j < tmpl.len && tmpl[j] >= `0` && tmpl[j] <= `9` {
				j++
			}
			if j > i + 1 && j < tmpl.len && tmpl[j] == `}` {
				idx := tmpl[i + 1..j].int()
				lits << tmpl[last..i]
				slots << idx
				if idx > max_idx {
					max_idx = idx
				}
				last = j + 1
				i = j + 1
				continue
			}
		}
		i++
	}
	if slots.len == 0 {
		if tmpl == msg {
			return []string{}
		}
		return none
	}
	lits << tmpl[last..]
	if !msg.starts_with(lits[0]) {
		return none
	}
	mut args := []string{len: max_idx + 1}
	mut has_arg := []bool{len: max_idx + 1}
	if !match_template_slots(lits, slots, 0, msg, lits[0].len, mut args, mut has_arg) {
		return none
	}
	return args
}

fn match_template_slots(lits []string, slots []int, slot_i int, msg string, msg_pos int, mut args []string, mut has_arg []bool) bool {
	slot_idx := slots[slot_i]
	if slot_i == slots.len - 1 {
		tail := lits[slots.len]
		if msg.len - msg_pos < tail.len || !msg[msg_pos..].ends_with(tail) {
			return false
		}
		val := msg[msg_pos..msg.len - tail.len]
		if has_arg[slot_idx] && args[slot_idx] != val {
			return false
		}
		args[slot_idx] = val
		has_arg[slot_idx] = true
		return true
	}
	sep := lits[slot_i + 1]
	mut search := msg_pos
	for search + sep.len <= msg.len {
		found := msg.index_after(sep, search) or { break }
		val := msg[msg_pos..found]
		prev_has := has_arg[slot_idx]
		prev_val := args[slot_idx]
		if !prev_has || prev_val == val {
			has_arg[slot_idx] = true
			args[slot_idx] = val
			if match_template_slots(lits, slots, slot_i + 1, msg, found + sep.len, mut args, mut has_arg) {
				return true
			}
			has_arg[slot_idx] = prev_has
			args[slot_idx] = prev_val
		}
		search = found + 1
	}
	return false
}
