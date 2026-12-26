module emit

import ast
import fs
import module as tsmod

// get_output_paths_for_source_file implements the emit get output paths for source file operation.
pub fn get_output_paths_for_source_file(file_name string, options &tsmod.CompilerOptions, common_source_dir string) OutputPaths {
	norm_file := fs.normalize_slashes(file_name)
	is_dts := fs.is_declaration_file_name(norm_file)
	if is_dts {
		return OutputPaths{}
	}

	// Determine JS output extension
	mut js_ext := fs.ext_js
	if fs.file_extension_is(norm_file, fs.ext_mts) || fs.file_extension_is(norm_file, fs.ext_mjs) {
		js_ext = fs.ext_mjs
	} else if fs.file_extension_is(norm_file, fs.ext_cts)
		|| fs.file_extension_is(norm_file, fs.ext_cjs) {
		js_ext = fs.ext_cjs
	} else if (fs.file_extension_is(norm_file, fs.ext_tsx)
		|| fs.file_extension_is(norm_file, fs.ext_jsx))
		&& (options.jsx == .preserve || options.jsx == .react_native) {
		js_ext = fs.ext_jsx
	}

	base_js_path := if options.out_dir.len > 0 {
		rel := compute_relative_in_root(norm_file, options.root_dir, common_source_dir)
		fs.change_extension(fs.combine_paths(fs.normalize_slashes(options.out_dir), rel), js_ext)
	} else {
		fs.change_extension(norm_file, js_ext)
	}

	mut dts_path := ''
	if options.get_emit_declarations() {
		dts_ext := fs.get_declaration_emit_extension_for_path(norm_file)
		decl_base_dir := if options.declaration_dir.len > 0 {
			options.declaration_dir
		} else {
			options.out_dir
		}
		dts_path = if decl_base_dir.len > 0 {
			rel := compute_relative_in_root(norm_file, options.root_dir, common_source_dir)
			fs.change_extension(fs.combine_paths(fs.normalize_slashes(decl_base_dir), rel),
				dts_ext)
		} else {
			fs.change_extension(norm_file, dts_ext)
		}
	}

	sm_path := if options.source_map.is_true() && !options.inline_source_map.is_true() {
		'${base_js_path}.map'
	} else {
		''
	}
	dmap_path := if options.get_are_declaration_maps_enabled() && dts_path.len > 0 {
		'${dts_path}.map'
	} else {
		''
	}
	return OutputPaths{
		js_file_path:              base_js_path
		source_map_file_path:      sm_path
		declaration_file_path:     dts_path
		declaration_map_file_path: dmap_path
	}
}

fn compute_relative_in_root(file_name string, root_dir string, common_source_dir string) string {
	base_dir := if root_dir != '' {
		fs.normalize_slashes(root_dir)
	} else {
		fs.normalize_slashes(common_source_dir)
	}
	if base_dir.len > 0 {
		cmp_opts := fs.ComparePathsOptions{
			use_case_sensitive_file_names: true
		}
		rel := fs.get_relative_path_from_directory(base_dir, file_name, cmp_opts)
		if !rel.starts_with('..') && !fs.path_is_absolute(rel) {
			return rel
		}
	}
	return fs.get_base_file_name(file_name)
}

fn format_source_map_url(map_file_path string, out_file_path string, map_root string) string {
	base := fs.get_base_file_name(map_file_path)
	if map_root != '' {
		root := if map_root.ends_with('/') { map_root } else { map_root + '/' }
		out_dir := fs.get_directory_path(out_file_path)
		rel := if out_dir.len > 0 {
			fs.get_relative_path_from_directory(out_dir, map_file_path, fs.ComparePathsOptions{
				use_case_sensitive_file_names: true
			})
		} else {
			base
		}
		if rel.starts_with('./') {
			return root + rel[2..]
		}
		return root + rel
	}
	return base
}

// emit_source_file_syntax_only implements the emit emit source file syntax only operation.
pub fn emit_source_file_syntax_only(sf &ast.SourceFileData, options &tsmod.CompilerOptions) EmitResult {
	return emit_file(sf, options, none, .all, '')
}

// emit_file implements the emit emit file operation.
pub fn emit_file(sf &ast.SourceFileData, options &tsmod.CompilerOptions, resolver_opt ?EmitResolver, emit_only EmitOnly, common_source_dir string) EmitResult {
	paths := get_output_paths_for_source_file(sf.file_name, options, common_source_dir)
	mut res := EmitResult{
		paths: paths
	}
	if options.no_emit.is_true() {
		res.emit_skipped = true
		return res
	}
	if sf.is_declaration_file {
		res.emit_skipped = true
		return res
	}

	mut ctx := new_emit_context(sf)
	defer {
		ctx.free()
	}

	mut fallback_res := new_no_checker_emit_resolver(ctx)
	if options.jsx_factory.len > 0 {
		// Propagate explicit jsxFactory to fallback resolver
		fallback_res = NoCheckerEmitResolver{
			strict_off_checker: false
			jsx_factory:        options.jsx_factory
			jsx_fragment:       if options.jsx_fragment_factory.len > 0 {
				options.jsx_fragment_factory
			} else {
				'React.Fragment'
			}
			ctx:                ctx
		}
	}
	resolver := if r := resolver_opt { r } else { EmitResolver(fallback_res) }

	p_opts := printer_options_from_compiler_options(options)
	mut t_opts := new_transform_options(options, sf.file_name)

	emit_js := emit_only != .dts && !options.emit_declaration_only.is_true()
	emit_dts := emit_only != .js && (emit_only == .dts || options.get_emit_declarations())

	// 1. JS / JSX emit
	if emit_js && paths.js_file_path.len > 0 {
		transformed_js := run_script_transformers(mut ctx, sf.root, resolver, mut t_opts)
		sm_file := fs.get_base_file_name(paths.js_file_path)
		sm_dir := fs.get_directory_path(if paths.source_map_file_path.len > 0 {
			paths.source_map_file_path
		} else {
			paths.js_file_path
		})
		mut js_printer := new_printer(ctx, p_opts, sm_file, sm_dir, false)
		// Print AST first, then finalize source map URL
		js_printer.emit_source_file(transformed_js)
		if options.inline_source_map.is_true() {
			data_url := js_printer.sm.base64_data_url()
			js_printer.writer.write_line_if_needed()
			js_printer.writer.write('//# sourceMappingURL=${data_url}')
		} else if options.source_map.is_true() && paths.source_map_file_path.len > 0 {
			sm_json := js_printer.sm.to_json()
			url := format_source_map_url(paths.source_map_file_path, paths.js_file_path,
				options.map_root)
			js_printer.writer.write_line_if_needed()
			js_printer.writer.write('//# sourceMappingURL=${url}')
			res.emitted_files << EmittedFile{
				file_name: paths.source_map_file_path
				text:      sm_json
			}
			res.source_maps << SourceMapEmitResult{
				input_source_file_names: js_printer.sm.raw_sources.clone()
				source_map_file:         paths.source_map_file_path
				source_map_text:         sm_json
			}
		}
		res.emitted_files << EmittedFile{
			file_name: paths.js_file_path
			text:      js_printer.writer.text_and_free()
			write_bom: p_opts.write_byte_order_mark
		}
		js_printer.sm.free()
	}

	// 2. Declaration (.d.ts / .d.mts / .d.cts) emit
	if emit_dts && paths.declaration_file_path.len > 0 {
		// Use a separate context for declaration transforms so JS helper requests
		// and CJS bindings do not leak into .d.ts output
		mut dts_ctx := new_emit_context(sf)
		defer {
			dts_ctx.free()
		}
		mut dts_t_opts := new_transform_options(options, sf.file_name)
		dts_t_opts.is_declaration = true
		transformed_dts := run_declaration_transformers(mut dts_ctx, sf.root, resolver, mut dts_t_opts)
		for d in dts_t_opts.diagnostics {
			res.diagnostics << d
		}
		dsm_file := fs.get_base_file_name(paths.declaration_file_path)
		dsm_dir := fs.get_directory_path(if paths.declaration_map_file_path.len > 0 {
			paths.declaration_map_file_path
		} else {
			paths.declaration_file_path
		})
		mut dts_printer := new_printer(dts_ctx, p_opts, dsm_file, dsm_dir, true)
		dts_printer.emit_source_file(transformed_dts)
		if options.get_are_declaration_maps_enabled() && paths.declaration_map_file_path.len > 0 {
			dmap_json := dts_printer.sm.to_json()
			url := format_source_map_url(paths.declaration_map_file_path, paths.declaration_file_path,
				options.map_root)
			dts_printer.writer.write_line_if_needed()
			dts_printer.writer.write('//# sourceMappingURL=${url}')
			res.emitted_files << EmittedFile{
				file_name: paths.declaration_map_file_path
				text:      dmap_json
			}
			res.source_maps << SourceMapEmitResult{
				input_source_file_names: dts_printer.sm.raw_sources.clone()
				source_map_file:         paths.declaration_map_file_path
				source_map_text:         dmap_json
			}
		}
		res.emitted_files << EmittedFile{
			file_name: paths.declaration_file_path
			text:      dts_printer.writer.text_and_free()
			write_bom: p_opts.write_byte_order_mark
		}
		dts_printer.sm.free()
	}

	for d in t_opts.diagnostics {
		res.diagnostics << d
	}
	return res
}
