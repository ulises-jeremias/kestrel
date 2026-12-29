module emit

import ast
import fs
import mem
import module as tsmod
import os

struct CjsImportBinding {
	module_var string
	prop_name  string
	is_default bool
}

struct ModuleTransformer {
pub mut:
	ctx                   &EmitContext = unsafe { nil }
	f                     EmitNodeFactory
	resolver              EmitResolver
	opts                  TransformOptions
	effective_module_kind tsmod.ModuleKind
	es_module_interop     bool
	rewrite_relative_exts bool
	disable_dyn_rewrite   bool
	cjs_bindings          map[string]CjsImportBinding
	cjs_exported_names    map[string]bool
	cjs_exported_vars     map[string]bool
	cjs_shadowed          map[string]int
	need_es_module_marker bool
	has_export_equals     bool
	has_module_syntax     bool
	import_counter        int
}

// transform_module implements the emit transform module operation.
pub fn transform_module(mut ctx EmitContext, root mem.NodeId, resolver EmitResolver, opts TransformOptions) mem.NodeId {
	eff_mod := effective_module_kind_for_file(opts.module_kind, opts.source_file_path)
	mut t := ModuleTransformer{
		ctx:                   unsafe { ctx }
		f:                     new_emit_node_factory(ctx)
		resolver:              resolver
		opts:                  opts
		effective_module_kind: eff_mod
		es_module_interop:     opts.compiler_options.es_module_interop.is_true()
			|| opts.compiler_options.allow_synthetic_default_imports.is_true()
			|| eff_mod == .node16 || eff_mod == .nodenext
		rewrite_relative_exts: opts.compiler_options.rewrite_relative_import_extensions.is_true()
		disable_dyn_rewrite:   opts.compiler_options.disable_dynamic_import_extension_rewriting.is_true()
		cjs_bindings:          map[string]CjsImportBinding{}
		cjs_exported_names:    map[string]bool{}
		cjs_exported_vars:     map[string]bool{}
		cjs_shadowed:          map[string]int{}
	}
	return t.visit_source_file(root)
}

fn effective_module_kind_for_file(mk tsmod.ModuleKind, file_path string) tsmod.ModuleKind {
	if mk == .node16 || mk == .node18 || mk == .node20 || mk == .nodenext {
		if fs.file_extension_is(file_path, fs.ext_cts) || fs.file_extension_is(file_path, fs.ext_cjs) {
			return .commonjs
		}
		if fs.file_extension_is(file_path, fs.ext_mts) || fs.file_extension_is(file_path, fs.ext_mjs) {
			return .esnext
		}
		return node_module_kind_from_package_json(file_path)
	}
	return mk
}

fn node_module_kind_from_package_json(file_path string) tsmod.ModuleKind {
	norm := fs.normalize_slashes(file_path)
	mut dir := fs.get_directory_path(norm)
	if dir.len == 0 {
		dir = fs.normalize_slashes(os.getwd())
	}
	for dir.len > 0 {
		pkg_json := fs.combine_paths(dir, 'package.json')
		if os.is_file(pkg_json) {
			contents := os.read_file(pkg_json) or { return .commonjs }
			fields, parseable := tsmod.parse_package_json(contents)
			if parseable && fields.pkg_type.value == 'module' {
				return .esnext
			}
			return .commonjs
		}
		parent := fs.get_directory_path(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return .commonjs
}

fn (mut t ModuleTransformer) visit_source_file(sf_node mem.NodeId) mem.NodeId {
	stmts := t.ctx.statements_of(sf_node)
	items := t.ctx.list_slice(stmts)

	mut has_real_module_syntax := false
	// Detect if file has ESM import/export or `export =`
	for item in items {
		k := t.ctx.kind(item)
		match k {
			.import_declaration, .export_declaration {
				t.has_module_syntax = true
				has_real_module_syntax = true
				t.need_es_module_marker = true
			}
			.export_assignment {
				t.has_module_syntax = true
				has_real_module_syntax = true
				if t.ctx.has_bit(item, ast.nb_is_export_equals) {
					t.has_export_equals = true
				} else {
					t.need_es_module_marker = true
				}
			}
			.import_equals_declaration {
				t.has_module_syntax = true
				has_real_module_syntax = true
			}
			else {
				if t.ctx.has_modifier(item, ast.mf_export) {
					t.has_module_syntax = true
					has_real_module_syntax = true
					t.need_es_module_marker = true
				}
			}
		}
	}

	is_forced_module := t.opts.compiler_options.get_emit_module_detection_kind() == .force
	if is_forced_module {
		t.has_module_syntax = true
		if !t.has_export_equals {
			t.need_es_module_marker = true
		}
	}

	// Match TS7 estransforms.NewUseStrictTransformer:
	// ESM external modules are inherently strict when emitted as ESM;
	// scripts (including empty files) and CJS outputs emit `"use strict";` when alwaysStrict is enabled/default.
	skip_use_strict := t.has_module_syntax && int(t.opts.module_kind) >= int(tsmod.ModuleKind.es2015)
		&& (t.opts.module_kind == .preserve || int(t.effective_module_kind) >= int(tsmod.ModuleKind.es2015))
	if !skip_use_strict && t.opts.compiler_options.always_strict.is_true_or_unknown()
		&& !starts_with_use_strict_directive(t.ctx, items) {
		t.ctx.need_use_strict = true
	}

	if t.effective_module_kind == .commonjs {
		return t.transform_commonjs_source_file(sf_node, items)
	}
	return t.transform_esm_source_file(sf_node, stmts, items, is_forced_module && !has_real_module_syntax)
}

fn starts_with_use_strict_directive(ctx &EmitContext, items []mem.NodeId) bool {
	if items.len == 0 {
		return false
	}
	first := items[0]
	if ctx.kind(first) != .expression_statement {
		return false
	}
	expr := ctx.expression_of(first)
	return expr != mem.nil_node_id && ctx.kind(expr) == .string_literal
		&& ctx.literal_text(expr) == 'use strict'
}

// ── ESM & Relative Extension Rewriting ────────────────────────────────────────

fn (mut t ModuleTransformer) transform_esm_source_file(sf_node mem.NodeId, stmts mem.NodeListId, items []mem.NodeId, add_empty_export bool) mem.NodeId {
	mut need_create_require := false
	mut out := []mem.NodeId{cap: items.len}
	mut changed := false

	for item in items {
		k := t.ctx.kind(item)
		if k == .import_equals_declaration {
			mref := t.ctx.get_node_field_row(item, &ast.slot_module_reference)
			if t.ctx.kind(mref) == .external_module_reference {
				changed = true
				need_create_require = true
				name := t.ctx.name_of(item)
				spec_node := t.ctx.expression_of(mref)
				new_spec := t.maybe_rewrite_specifier(spec_node)
				req_call := t.f.new_call_expression(t.f.new_identifier('require'), mem.nil_node_id,
					mem.nil_node_list_id, t.f.new_node_list([new_spec]))
				vdecl := t.f.new_variable_declaration(name, mem.nil_node_id, mem.nil_node_id,
					req_call)
				vlist := t.f.new_variable_declaration_list(t.f.new_node_list([vdecl]),
					ast.nf_const)
				out << t.f.new_variable_statement(mem.nil_node_list_id, vlist)
				continue
			}
		}
		if k == .export_assignment && t.ctx.has_bit(item, ast.nb_is_export_equals) {
			// Preserve `export = ...` only if module: preserve; otherwise strip or leave
			out << item
			continue
		}
		next := t.visit_esm_node(item)
		if next != item {
			changed = true
		}
		out << next
	}

	if need_create_require {
		changed = true
		// import { createRequire as _createRequire } from "module";
		// const require = _createRequire(import.meta.url);
		spec := t.f.new_import_specifier(false, t.f.new_identifier('createRequire'),
			t.f.new_identifier('_createRequire'))
		clause := t.f.new_import_clause(.unknown, mem.nil_node_id, t.f.new_named_imports(t.f.new_node_list([
			spec,
		])))
		imp := t.f.new_import_declaration(mem.nil_node_list_id, clause, t.f.new_string_literal('module',
			false), mem.nil_node_id)

		meta := t.f.alloc(.meta_property, ast.nb_none, ast.nf_none)
		t.f.set_field_row(meta, &ast.slot_keyword_token, u32(ast.SyntaxKind.import_keyword))
		t.f.set_field_row(meta, &ast.slot_name, u32(t.f.new_identifier('meta')))
		meta_url := t.f.new_property_access_str(meta, 'url')
		cr_call := t.f.new_call_expression(t.f.new_identifier('_createRequire'), mem.nil_node_id,
			mem.nil_node_list_id, t.f.new_node_list([meta_url]))
		req_decl := t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
			t.f.new_variable_declaration(t.f.new_identifier('require'), mem.nil_node_id,
				mem.nil_node_id, cr_call),
		]), ast.nf_const))

		mut prefixed := []mem.NodeId{cap: out.len + 2}
		prefixed << imp
		prefixed << req_decl
		for s in out {
			prefixed << s
		}
		out = prefixed.clone()
	}

	if add_empty_export {
		changed = true
		out << t.f.new_export_declaration(mem.nil_node_list_id, false, t.f.new_named_exports(mem.empty_node_list_id),
			mem.nil_node_id, mem.nil_node_id)
	}

	if !changed {
		return sf_node
	}
	new_stmts := t.f.new_node_list(out)
	if new_stmts == stmts {
		return sf_node
	}
	eof := t.ctx.get_node_field_row(sf_node, &ast.slot_end_of_file_token)
	res := t.f.new_source_file(new_stmts, eof)
	t.ctx.set_original(res, sf_node)
	return res
}

fn (mut t ModuleTransformer) visit_esm_node(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id || !t.rewrite_relative_exts {
		return node
	}
	k := t.ctx.kind(node)
	if k == .import_declaration || k == .export_declaration {
		mod_spec := t.ctx.get_node_field_row(node, &ast.slot_module_specifier)
		if mod_spec != mem.nil_node_id {
			new_spec := t.maybe_rewrite_specifier(mod_spec)
			if new_spec != mod_spec {
				return clone_node_setting_slot_row(mut t.ctx, node, &ast.slot_module_specifier,
					u32(new_spec))
			}
		}
		return node
	}
	if k == .call_expression && !t.disable_dyn_rewrite {
		callee := t.ctx.expression_of(node)
		if t.ctx.kind(callee) == .import_keyword {
			args := t.ctx.list_slice(t.ctx.arguments_of(node))
			if args.len > 0 && t.ctx.kind(args[0]) == .string_literal {
				new_arg := t.maybe_rewrite_specifier(args[0])
				if new_arg != args[0] {
					mut new_args := args.clone()
					new_args[0] = new_arg
					res := t.f.new_call_expression(callee, mem.nil_node_id, mem.nil_node_list_id,
						t.f.new_node_list(new_args))
					t.ctx.set_original(res, node)
					return res
				}
			}
		}
	}
	return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_esm_node_cb)
}

fn visit_esm_node_cb(state voidptr, id mem.NodeId) mem.NodeId {
	mut t := unsafe { &ModuleTransformer(state) }
	return t.visit_esm_node(id)
}

fn rewrite_cjs_expr_cb(state voidptr, id mem.NodeId) mem.NodeId {
	mut t := unsafe { &ModuleTransformer(state) }
	return t.rewrite_cjs_expr(id)
}

fn rewrite_cjs_class_member_cb(state voidptr, id mem.NodeId) mem.NodeId {
	mut t := unsafe { &ModuleTransformer(state) }
	mk := t.ctx.kind(id)
	if mk == .property_declaration {
		pname := t.ctx.name_of(id)
		new_pname := if t.ctx.kind(pname) == .computed_property_name {
			t.rewrite_cjs_expr(pname)
		} else {
			pname
		}
		init := t.ctx.initializer_of(id)
		new_init := t.rewrite_cjs_expr(init)
		if new_pname == pname && new_init == init {
			return id
		}
		mut mres := id
		if new_pname != pname {
			mres = clone_node_setting_slot_row(mut t.ctx, mres, &ast.slot_name, u32(new_pname))
		}
		if new_init != init {
			mres = clone_node_setting_slot_row(mut t.ctx, mres, &ast.slot_initializer,
				u32(new_init))
		}
		return mres
	}
	return t.rewrite_cjs_expr(id)
}

fn (mut t ModuleTransformer) maybe_rewrite_specifier(spec_node mem.NodeId) mem.NodeId {
	if !t.rewrite_relative_exts || spec_node == mem.nil_node_id
		|| t.ctx.kind(spec_node) != .string_literal {
		return spec_node
	}
	raw := t.ctx.literal_text(spec_node)
	rewritten := rewrite_relative_ts_extension(raw)
	if rewritten == raw {
		return spec_node
	}
	single_q := (t.ctx.token_flags_of(spec_node) & ast.tok_single_quote) != 0
	res := t.f.new_string_literal(rewritten, single_q)
	t.ctx.set_original(res, spec_node)
	return res
}

// rewrite_relative_ts_extension implements the emit rewrite relative ts extension operation.
pub fn rewrite_relative_ts_extension(specifier string) string {
	if !specifier.starts_with('./') && !specifier.starts_with('../') {
		return specifier
	}
	// Split off ?query or #hash suffix if present
	mut path_part := specifier
	mut suffix := ''
	if q := specifier.index('?') {
		path_part = specifier[..q]
		suffix = specifier[q..]
	} else if h := specifier.index('#') {
		path_part = specifier[..h]
		suffix = specifier[h..]
	}
	// Never rewrite .d.ts / .d.mts / .d.cts
	if path_part.ends_with('.d.ts') || path_part.ends_with('.d.mts')
		|| path_part.ends_with('.d.cts') {
		return specifier
	}
	if path_part.ends_with('.mts') {
		return path_part[..path_part.len - 4] + '.mjs' + suffix
	}
	if path_part.ends_with('.cts') {
		return path_part[..path_part.len - 4] + '.cjs' + suffix
	}
	if path_part.ends_with('.tsx') {
		return path_part[..path_part.len - 4] + '.js' + suffix
	}
	if path_part.ends_with('.ts') {
		return path_part[..path_part.len - 3] + '.js' + suffix
	}
	return specifier
}

// ── CommonJS Transformation ───────────────────────────────────────────────────

@[noinline]
fn (mut t ModuleTransformer) collect_cjs_hoisted_exports(items []mem.NodeId) []string {
	mut hoisted_void_names := []string{}
	if t.has_export_equals {
		return hoisted_void_names
	}
	mut seen_void_names := map[string]bool{}
	for item in items {
		ik := t.ctx.kind(item)
		if ik == .variable_statement && t.ctx.has_modifier(item, ast.mf_export) {
			vlist := t.ctx.get_node_field_row(item, &ast.slot_declaration_list)
			for d in t.ctx.list_slice(t.ctx.get_list_field_row(vlist, &ast.slot_declarations)) {
				d_name := t.ctx.name_of(d)
				init := t.ctx.initializer_of(d)
				if t.ctx.kind(d_name) == .identifier {
					nstr := t.ctx.text_of(d_name)
					if nstr !in seen_void_names {
						seen_void_names[nstr] = true
						hoisted_void_names << nstr
					}
					t.cjs_exported_names[nstr] = true
					init_k := if init != mem.nil_node_id {
						t.ctx.kind(init)
					} else {
						ast.SyntaxKind.unknown
					}
					if init == mem.nil_node_id || (init_k != .arrow_function
						&& init_k != .function_expression && init_k != .class_expression) {
						t.cjs_exported_vars[nstr] = true
					}
				} else {
					t.collect_binding_names(d_name, mut hoisted_void_names, mut seen_void_names)
				}
			}
		} else if ik == .class_declaration && t.ctx.has_modifier(item, ast.mf_export)
			&& !t.ctx.has_modifier(item, ast.mf_default) {
			name := t.ctx.name_of(item)
			if name != mem.nil_node_id {
				nstr := t.ctx.text_of(name)
				if nstr !in seen_void_names {
					seen_void_names[nstr] = true
					hoisted_void_names << nstr
				}
				t.cjs_exported_names[nstr] = true
			}
		}
	}
	return hoisted_void_names
}

@[noinline]
fn (mut t ModuleTransformer) flush_cjs_kept_decls(mut out []mem.NodeId, vflags ast.NodeFlags, mut k_decls []mem.NodeId, mut k_exps []mem.NodeId) {
	if k_decls.len > 0 {
		new_vlist := t.f.new_variable_declaration_list(t.f.new_node_list(k_decls), vflags)
		out << t.f.new_variable_statement(mem.nil_node_list_id, new_vlist)
		k_decls.clear()
	}
	for es in k_exps {
		out << es
	}
	k_exps.clear()
}

@[noinline]
fn (mut t ModuleTransformer) transform_cjs_variable_statement(item mem.NodeId, mut out []mem.NodeId) {
	if !t.ctx.has_modifier(item, ast.mf_export) {
		out << t.rewrite_cjs_expr(item)
		return
	}
	vlist := t.ctx.get_node_field_row(item, &ast.slot_declaration_list)
	vflags := t.ctx.flags(vlist)
	decls := t.ctx.list_slice(t.ctx.get_list_field_row(vlist, &ast.slot_declarations))
	mut kept_decls := []mem.NodeId{}
	mut kept_export_stmts := []mem.NodeId{}
	for d in decls {
		d_name := t.ctx.name_of(d)
		init := t.ctx.initializer_of(d)
		if t.ctx.kind(d_name) == .identifier {
			nstr := t.ctx.text_of(d_name)
			if nstr in t.cjs_exported_vars {
				t.flush_cjs_kept_decls(mut out, vflags, mut kept_decls, mut kept_export_stmts)
				if init != mem.nil_node_id {
					prop_id := t.f.new_identifier(nstr)
					t.ctx.set_original(prop_id, d_name)
					lhs := t.f.new_property_access_expression(t.f.new_identifier('exports'),
						prop_id)
					assign := t.f.new_assignment(lhs, t.rewrite_cjs_expr(init))
					t.ctx.set_original(assign, d)
					stmt_out := t.f.new_expression_statement(assign)
					t.ctx.set_original(stmt_out, item)
					t.ctx.add_emit_flags(stmt_out, ef_no_leading_source_map)
					out << stmt_out
				}
				continue
			}
		}
		kept_decls << t.rewrite_cjs_expr(d)
		t.append_binding_exports(d_name, mut kept_export_stmts)
	}
	t.flush_cjs_kept_decls(mut out, vflags, mut kept_decls, mut kept_export_stmts)
}

@[noinline]
fn (mut t ModuleTransformer) transform_cjs_import_equals(item mem.NodeId, mut out []mem.NodeId) {
	mref := t.ctx.get_node_field_row(item, &ast.slot_module_reference)
	if t.ctx.kind(mref) != .external_module_reference {
		out << item
		return
	}
	name := t.ctx.name_of(item)
	spec_node := t.cjs_require_specifier(t.ctx.expression_of(mref))
	req_call := t.f.new_call_expression(t.f.new_identifier('require'), mem.nil_node_id,
		mem.nil_node_list_id, t.f.new_node_list([spec_node]))
	vdecl := t.f.new_variable_declaration(name, mem.nil_node_id, mem.nil_node_id, req_call)
	vlist := t.f.new_variable_declaration_list(t.f.new_node_list([vdecl]), ast.nf_none)
	out << t.f.new_variable_statement(mem.nil_node_list_id, vlist)
	if t.ctx.has_modifier(item, ast.mf_export) {
		exp_prop := t.f.new_property_access_expression(t.f.new_identifier('exports'),
			name)
		out << t.f.new_expression_statement(t.f.new_assignment(exp_prop, name))
	}
}

@[noinline]
fn (mut t ModuleTransformer) transform_cjs_function_decl(item mem.NodeId, mut out []mem.NodeId, mut deferred_hoisted_exports []mem.NodeId) {
	if !t.ctx.has_modifier(item, ast.mf_export) {
		out << t.rewrite_cjs_expr(item)
		return
	}
	is_def := t.ctx.has_modifier(item, ast.mf_default)
	name := t.ctx.name_of(item)
	mut stripped := clone_node_with_new_modifiers(mut t.ctx, item, strip_modifiers(mut t.ctx,
		t.ctx.modifiers_of(item), ast.mf_export | ast.mf_default))
	if name != mem.nil_node_id {
		stripped = clone_node_setting_slot_row(mut t.ctx, stripped, &ast.slot_name, u32(t.f.new_identifier(t.ctx.text_of(name))))
		t.ctx.set_original(stripped, item)
	}
	out << t.rewrite_cjs_expr(stripped)
	if is_def {
		if name != mem.nil_node_id {
			lhs := t.f.new_property_access_str(t.f.new_identifier('exports'), 'default')
			out << t.f.new_expression_statement(t.f.new_assignment(lhs, name))
		}
	} else if name != mem.nil_node_id {
		nstr := t.ctx.text_of(name)
		t.cjs_exported_names[nstr] = true
		lhs := t.f.new_property_access_str(t.f.new_identifier('exports'), nstr)
		deferred_hoisted_exports << t.f.new_expression_statement(t.f.new_assignment(lhs,
			t.f.new_identifier(nstr)))
	}
}

@[noinline]
fn (mut t ModuleTransformer) transform_cjs_class_decl(item mem.NodeId, mut out []mem.NodeId) {
	if !t.ctx.has_modifier(item, ast.mf_export) {
		out << t.rewrite_cjs_expr(item)
		return
	}
	is_def := t.ctx.has_modifier(item, ast.mf_default)
	stripped := clone_node_with_new_modifiers(mut t.ctx, item, strip_modifiers(mut t.ctx,
		t.ctx.modifiers_of(item), ast.mf_export | ast.mf_default))
	out << t.rewrite_cjs_expr(stripped)
	name := t.ctx.name_of(item)
	if name != mem.nil_node_id {
		nstr := t.ctx.text_of(name)
		exp_name := if is_def { 'default' } else { nstr }
		if !is_def {
			t.cjs_exported_names[nstr] = true
		}
		lhs := t.f.new_property_access_str(t.f.new_identifier('exports'), exp_name)
		out << t.f.new_expression_statement(t.f.new_assignment(lhs, t.f.new_identifier(nstr)))
	}
}

@[noinline]
fn (mut t ModuleTransformer) prepend_cjs_hoisted_exports(out []mem.NodeId, hoisted_void_names []string, deferred_hoisted_exports []mem.NodeId) []mem.NodeId {
	mut hoisted_void_stmts := []mem.NodeId{}
	if hoisted_void_names.len > 0 {
		chunk_size := 50
		for i := 0; i < hoisted_void_names.len; i += chunk_size {
			end_idx := if i + chunk_size < hoisted_void_names.len {
				i + chunk_size
			} else {
				hoisted_void_names.len
			}
			mut rhs := t.f.new_void_expression(t.f.new_numeric_literal('0'))
			for j := end_idx - 1; j >= i; j-- {
				lhs := t.f.new_property_access_str(t.f.new_identifier('exports'), hoisted_void_names[j])
				rhs = t.f.new_assignment(lhs, rhs)
			}
			hoisted_void_stmts << t.f.new_expression_statement(rhs)
		}
	}
	insert_at := if t.need_es_module_marker && !t.has_export_equals { 1 } else { 0 }
	mut merged := []mem.NodeId{cap: out.len + hoisted_void_stmts.len + deferred_hoisted_exports.len}
	for i := 0; i < insert_at && i < out.len; i++ {
		merged << out[i]
	}
	for hs in hoisted_void_stmts {
		merged << hs
	}
	for de in deferred_hoisted_exports {
		merged << de
	}
	for i := insert_at; i < out.len; i++ {
		merged << out[i]
	}
	return merged
}

fn (mut t ModuleTransformer) transform_commonjs_source_file(sf_node mem.NodeId, items []mem.NodeId) mem.NodeId {
	if !t.has_module_syntax {
		return sf_node
	}
	if t.opts.compiler_options.always_strict.is_true_or_unknown() {
		t.ctx.need_use_strict = true
	}

	mut out := []mem.NodeId{cap: items.len + 4}
	if t.need_es_module_marker && !t.has_export_equals {
		odp := t.f.new_property_access_str(t.f.new_identifier('Object'), 'defineProperty')
		desc := t.f.new_object_literal_expression(t.f.new_node_list([
			t.f.new_property_assignment(t.f.new_identifier('value'), t.f.new_token(.true_keyword)),
		]), false)
		call := t.f.new_call_expression(odp, mem.nil_node_id, mem.nil_node_list_id,
			t.f.new_node_list([
				t.f.new_identifier('exports'),
				t.f.new_string_literal('__esModule', false),
				desc,
			]))
		out << t.f.new_expression_statement(call)
	}

	hoisted_void_names := t.collect_cjs_hoisted_exports(items)
	mut deferred_hoisted_exports := []mem.NodeId{}

	for item in items {
		k := t.ctx.kind(item)
		match k {
			.not_emitted_statement {
				out << item
			}
			.import_declaration {
				for s in t.lower_cjs_import(item) {
					out << s
				}
			}
			.import_equals_declaration {
				t.transform_cjs_import_equals(item, mut out)
			}
			.export_assignment {
				expr := t.rewrite_cjs_expr(t.ctx.expression_of(item))
				lhs := t.f.new_property_access_str(t.f.new_identifier(if t.ctx.has_bit(item,
					ast.nb_is_export_equals) {
					'module'
				} else {
					'exports'
				}), if t.ctx.has_bit(item, ast.nb_is_export_equals) {
					'exports'
				} else {
					'default'
				})
				out << t.f.new_expression_statement(t.f.new_assignment(lhs, expr))
			}
			.export_declaration {
				for s in t.lower_cjs_export(item) {
					out << s
				}
			}
			.variable_statement {
				t.transform_cjs_variable_statement(item, mut out)
			}
			.function_declaration {
				t.transform_cjs_function_decl(item, mut out, mut deferred_hoisted_exports)
			}
			.class_declaration {
				t.transform_cjs_class_decl(item, mut out)
			}
			else {
				out << t.rewrite_cjs_expr(item)
			}
		}
	}

	final_out := if hoisted_void_names.len > 0 || deferred_hoisted_exports.len > 0 {
		t.prepend_cjs_hoisted_exports(out, hoisted_void_names, deferred_hoisted_exports)
	} else {
		out
	}

	eof := t.ctx.get_node_field_row(sf_node, &ast.slot_end_of_file_token)
	res := t.f.new_source_file(t.f.new_node_list(final_out), eof)
	t.ctx.set_original(res, sf_node)
	return res
}

fn (mut t ModuleTransformer) collect_binding_names(name_node mem.NodeId, mut out []string, mut seen map[string]bool) {
	k := t.ctx.kind(name_node)
	if k == .identifier {
		nstr := t.ctx.text_of(name_node)
		if nstr !in seen {
			seen[nstr] = true
			out << nstr
		}
		t.cjs_exported_names[nstr] = true
		return
	}
	if k == .object_binding_pattern || k == .array_binding_pattern {
		for el in t.ctx.list_slice(t.ctx.elements_of(name_node)) {
			if t.ctx.kind(el) == .binding_element {
				t.collect_binding_names(t.ctx.name_of(el), mut out, mut seen)
			}
		}
	}
}

fn (mut t ModuleTransformer) append_binding_exports(name_node mem.NodeId, mut out []mem.NodeId) {
	k := t.ctx.kind(name_node)
	if k == .identifier {
		nstr := t.ctx.text_of(name_node)
		t.cjs_exported_names[nstr] = true
		lhs := t.f.new_property_access_str(t.f.new_identifier('exports'), nstr)
		out << t.f.new_expression_statement(t.f.new_assignment(lhs, t.f.new_identifier(nstr)))
		return
	}
	if k == .object_binding_pattern || k == .array_binding_pattern {
		for el in t.ctx.list_slice(t.ctx.elements_of(name_node)) {
			if t.ctx.kind(el) == .binding_element {
				t.append_binding_exports(t.ctx.name_of(el), mut out)
			}
		}
	}
}

fn (mut t ModuleTransformer) make_module_var_name(specifier string) string {
	t.import_counter++
	base := fs.remove_any_file_extension(fs.get_base_file_name(specifier))
	mut clean := []u8{cap: base.len}
	for i := 0; i < base.len; i++ {
		b := base[i]
		if (b >= `a` && b <= `z`) || (b >= `A` && b <= `Z`) || b == `_` || b == `$`
			|| (clean.len > 0 && b >= `0` && b <= `9`) {
			clean << b
		} else {
			clean << `_`
		}
	}
	if clean.len == 0 {
		return 'mod_${t.import_counter}'
	}
	return '${clean.bytestr()}_${t.import_counter}'
}

fn (mut t ModuleTransformer) cjs_require_specifier(spec_node mem.NodeId) mem.NodeId {
	rewritten := t.maybe_rewrite_specifier(spec_node)
	if rewritten == mem.nil_node_id || t.ctx.kind(rewritten) != .string_literal {
		return rewritten
	}
	return t.f.new_string_literal(t.ctx.literal_text(rewritten), false)
}

fn (mut t ModuleTransformer) lower_cjs_import(node mem.NodeId) []mem.NodeId {
	mod_spec := t.cjs_require_specifier(t.ctx.get_node_field_row(node, &ast.slot_module_specifier))
	spec_str := t.ctx.literal_text(mod_spec)
	clause := t.ctx.get_node_field_row(node, &ast.slot_import_clause)
	req_call := t.f.new_call_expression(t.f.new_identifier('require'), mem.nil_node_id,
		mem.nil_node_list_id, t.f.new_node_list([mod_spec]))

	if clause == mem.nil_node_id {
		return [t.f.new_expression_statement(req_call)]
	}

	def_name := t.ctx.name_of(clause)
	bindings := t.ctx.get_node_field_row(clause, &ast.slot_named_bindings)
	decl_flag := if t.opts.target == .es5 { ast.nf_none } else { ast.nf_const }

	// `import * as ns from "m";`
	if bindings != mem.nil_node_id && t.ctx.kind(bindings) == .namespace_import && def_name == mem.nil_node_id {
		ns_id := t.ctx.name_of(bindings)
		init_expr := if t.es_module_interop {
			t.f.new_call_expression(t.f.new_helper_identifier('__importStar'), mem.nil_node_id,
				mem.nil_node_list_id, t.f.new_node_list([req_call]))
		} else {
			req_call
		}
		vdecl := t.f.new_variable_declaration(ns_id, mem.nil_node_id, mem.nil_node_id, init_expr)
		vstmt := t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
			vdecl,
		]), decl_flag))
		t.ctx.set_original(vstmt, node)
		return [vstmt]
	}

	// `import def from "m";` (without named bindings)
	if def_name != mem.nil_node_id && bindings == mem.nil_node_id {
		init_expr := if t.es_module_interop {
			t.f.new_call_expression(t.f.new_helper_identifier('__importDefault'), mem.nil_node_id,
				mem.nil_node_list_id, t.f.new_node_list([req_call]))
		} else {
			req_call
		}
		mod_var := t.make_module_var_name(spec_str)
		t.cjs_bindings[t.ctx.text_of(def_name)] = CjsImportBinding{
			module_var: mod_var
			prop_name:  'default'
			is_default: true
		}
		vdecl := t.f.new_variable_declaration(t.f.new_identifier(mod_var), mem.nil_node_id,
			mem.nil_node_id, init_expr)
		vstmt := t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
			vdecl,
		]), decl_flag))
		t.ctx.set_original(vstmt, node)
		return [vstmt]
	}

	// Named imports (and optional default)
	mod_var := t.make_module_var_name(spec_str)
	mut init_expr := req_call
	if def_name != mem.nil_node_id {
		t.cjs_bindings[t.ctx.text_of(def_name)] = CjsImportBinding{
			module_var: mod_var
			prop_name:  'default'
			is_default: true
		}
		if t.es_module_interop {
			init_expr = t.f.new_call_expression(t.f.new_helper_identifier('__importStar'),
				mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([req_call]))
		}
	}
	if bindings != mem.nil_node_id && t.ctx.kind(bindings) == .named_imports {
		for sp in t.ctx.list_slice(t.ctx.elements_of(bindings)) {
			local_name := t.ctx.text_of(t.ctx.name_of(sp))
			prop_node := t.ctx.get_node_field_row(sp, &ast.slot_property_name)
			prop_name := if prop_node != mem.nil_node_id {
				t.ctx.text_of(prop_node)
			} else {
				local_name
			}
			t.cjs_bindings[local_name] = CjsImportBinding{
				module_var: mod_var
				prop_name:  prop_name
			}
		}
	} else if bindings != mem.nil_node_id && t.ctx.kind(bindings) == .namespace_import {
		ns_name := t.ctx.text_of(t.ctx.name_of(bindings))
		// Add alias for namespace too
		vdecl := t.f.new_variable_declaration(t.f.new_identifier(mod_var), mem.nil_node_id,
			mem.nil_node_id, init_expr)
		ns_decl := t.f.new_variable_declaration(t.f.new_identifier(ns_name), mem.nil_node_id,
			mem.nil_node_id, t.f.new_identifier(mod_var))
		vstmt := t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
			vdecl,
			ns_decl,
		]), decl_flag))
		t.ctx.set_original(vstmt, node)
		return [vstmt]
	}

	vdecl := t.f.new_variable_declaration(t.f.new_identifier(mod_var), mem.nil_node_id,
		mem.nil_node_id, init_expr)
	vstmt := t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
		vdecl,
	]), decl_flag))
	t.ctx.set_original(vstmt, node)
	return [vstmt]
}

fn (mut t ModuleTransformer) lower_cjs_export(node mem.NodeId) []mem.NodeId {
	clause := t.ctx.get_node_field_row(node, &ast.slot_export_clause)
	mod_spec := t.cjs_require_specifier(t.ctx.get_node_field_row(node, &ast.slot_module_specifier))
	decl_flag := if t.opts.target == .es5 { ast.nf_none } else { ast.nf_const }

	// `export * from "m"`
	if clause == mem.nil_node_id && mod_spec != mem.nil_node_id {
		req := t.f.new_call_expression(t.f.new_identifier('require'), mem.nil_node_id,
			mem.nil_node_list_id, t.f.new_node_list([mod_spec]))
		helper := t.f.new_helper_identifier('__exportStar')
		call := t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id,
			t.f.new_node_list([req, t.f.new_identifier('exports')]))
		return [t.f.new_expression_statement(call)]
	}

	// `export * as ns from "m"`
	if clause != mem.nil_node_id && t.ctx.kind(clause) == .namespace_export && mod_spec != mem.nil_node_id {
		ns_name := t.ctx.text_of(t.ctx.name_of(clause))
		req := t.f.new_call_expression(t.f.new_identifier('require'), mem.nil_node_id,
			mem.nil_node_list_id, t.f.new_node_list([mod_spec]))
		rhs := if t.es_module_interop {
			t.f.new_call_expression(t.f.new_helper_identifier('__importStar'), mem.nil_node_id,
				mem.nil_node_list_id, t.f.new_node_list([req]))
		} else {
			req
		}
		lhs := t.f.new_property_access_str(t.f.new_identifier('exports'), ns_name)
		return [t.f.new_expression_statement(t.f.new_assignment(lhs, rhs))]
	}

	// `export { a, b as c } [from "m"]`
	if clause != mem.nil_node_id && t.ctx.kind(clause) == .named_exports {
		elems := t.ctx.list_slice(t.ctx.elements_of(clause))
		if elems.len == 0 {
			// `export {}` -> empty in CJS
			return []mem.NodeId{}
		}
		mut out := []mem.NodeId{}
		mut mod_var := ''
		if mod_spec != mem.nil_node_id {
			mod_var = t.make_module_var_name(t.ctx.literal_text(mod_spec))
			req := t.f.new_call_expression(t.f.new_identifier('require'), mem.nil_node_id,
				mem.nil_node_list_id, t.f.new_node_list([mod_spec]))
			vdecl := t.f.new_variable_declaration(t.f.new_identifier(mod_var), mem.nil_node_id,
				mem.nil_node_id, req)
			out << t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
				vdecl,
			]), decl_flag))
		}
		for sp in elems {
			exp_name := t.ctx.text_of(t.ctx.name_of(sp))
			prop_node := t.ctx.get_node_field_row(sp, &ast.slot_property_name)
			local_name := if prop_node != mem.nil_node_id {
				t.ctx.text_of(prop_node)
			} else {
				exp_name
			}
			val_expr := if mod_var.len > 0 {
				t.f.new_property_access_str(t.f.new_identifier(mod_var), local_name)
			} else {
				t.rewrite_cjs_ident(t.f.new_identifier(local_name))
			}
			// Object.defineProperty(exports, "exp_name", { enumerable: true, get: function () { return val_expr; } });
			odp := t.f.new_property_access_str(t.f.new_identifier('Object'), 'defineProperty')
			ret := t.f.new_return_statement(val_expr)
			getter := t.f.new_function_expression(mem.nil_node_list_id, mem.nil_node_id,
				mem.nil_node_id, mem.nil_node_list_id, mem.empty_node_list_id, mem.nil_node_id,
				t.f.new_block(t.f.new_node_list([ret]), false))
			desc := t.f.new_object_literal_expression(t.f.new_node_list([
				t.f.new_property_assignment(t.f.new_identifier('enumerable'), t.f.new_token(.true_keyword)),
				t.f.new_property_assignment(t.f.new_identifier('get'), getter),
			]), false)
			call := t.f.new_call_expression(odp, mem.nil_node_id, mem.nil_node_list_id,
				t.f.new_node_list([
					t.f.new_identifier('exports'),
					t.f.new_string_literal(exp_name, false),
					desc,
				]))
			out << t.f.new_expression_statement(call)
		}
		return out
	}
	return []mem.NodeId{}
}

fn (mut t ModuleTransformer) rewrite_cjs_ident(node mem.NodeId) mem.NodeId {
	name := t.ctx.text_of(node)
	if (t.cjs_shadowed[name] or { 0 }) > 0 {
		return node
	}
	if binding := t.cjs_bindings[name] {
		res := t.f.new_property_access_str(t.f.new_identifier(binding.module_var), binding.prop_name)
		t.ctx.set_original(res, node)
		return res
	}
	if name in t.cjs_exported_vars {
		res := t.f.new_property_access_str(t.f.new_identifier('exports'), name)
		t.ctx.set_original(res, node)
		return res
	}
	return node
}

fn (mut t ModuleTransformer) collect_shadow_binding_names(name_node mem.NodeId, mut names []string) {
	k := t.ctx.kind(name_node)
	if k == .identifier {
		nstr := t.ctx.text_of(name_node)
		if nstr.len > 0 {
			names << nstr
		}
		return
	}
	if k == .object_binding_pattern || k == .array_binding_pattern {
		for el in t.ctx.list_slice(t.ctx.elements_of(name_node)) {
			if t.ctx.kind(el) == .binding_element {
				t.collect_shadow_binding_names(t.ctx.name_of(el), mut names)
			}
		}
	}
}

fn (mut t ModuleTransformer) push_shadows(names []string) {
	for n in names {
		t.cjs_shadowed[n] = (t.cjs_shadowed[n] or { 0 }) + 1
	}
}

fn (mut t ModuleTransformer) pop_shadows(names []string) {
	for n in names {
		cur := t.cjs_shadowed[n] or { 0 }
		if cur <= 1 {
			t.cjs_shadowed.delete(n)
		} else {
			t.cjs_shadowed[n] = cur - 1
		}
	}
}

fn (mut t ModuleTransformer) rewrite_cjs_expr(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return node
	}
	k := t.ctx.kind(node)
	match k {
		.identifier {
			return t.rewrite_cjs_ident(node)
		}
		.property_access_expression {
			// Only rewrite the base expression, NOT the property name
			expr := t.ctx.expression_of(node)
			new_expr := t.rewrite_cjs_expr(expr)
			if new_expr == expr {
				return node
			}
			res := t.f.new_property_access_expression(new_expr, t.ctx.name_of(node))
			t.ctx.set_original(res, node)
			return res
		}
		.shorthand_property_assignment {
			name := t.ctx.name_of(node)
			name_str := t.ctx.text_of(name)
			if (t.cjs_shadowed[name_str] or { 0 }) == 0 {
				if binding := t.cjs_bindings[name_str] {
					val := t.f.new_property_access_str(t.f.new_identifier(binding.module_var),
						binding.prop_name)
					t.ctx.set_original(val, name)
					return t.f.new_property_assignment(name, val)
				}
				if name_str in t.cjs_exported_vars {
					val := t.f.new_property_access_str(t.f.new_identifier('exports'), name_str)
					t.ctx.set_original(val, name)
					return t.f.new_property_assignment(name, val)
				}
			}
			return node
		}
		.property_assignment {
			// Only rewrite initializer (and computed name if computed), NOT identifier property key
			pname := t.ctx.name_of(node)
			new_pname := if t.ctx.kind(pname) == .computed_property_name {
				t.rewrite_cjs_expr(pname)
			} else {
				pname
			}
			init := t.ctx.initializer_of(node)
			new_init := t.rewrite_cjs_expr(init)
			if new_pname == pname && new_init == init {
				return node
			}
			res := t.f.new_property_assignment(new_pname, new_init)
			t.ctx.set_original(res, node)
			return res
		}
		.block {
			stmts := t.ctx.statements_of(node)
			mut shadows := []string{}
			for st in t.ctx.list_slice(stmts) {
				if t.ctx.kind(st) == .variable_statement {
					vlist := t.ctx.get_node_field_row(st, &ast.slot_declaration_list)
					for d in t.ctx.list_slice(t.ctx.get_list_field_row(vlist, &ast.slot_declarations)) {
						t.collect_shadow_binding_names(t.ctx.name_of(d), mut shadows)
					}
				}
			}
			t.push_shadows(shadows)
			new_stmts := visit_node_list_ctx(mut t.ctx, stmts, unsafe { voidptr(&t) },
				rewrite_cjs_expr_cb)
			t.pop_shadows(shadows)
			if new_stmts == stmts {
				return node
			}
			return clone_node_setting_slot_row(mut t.ctx, node, &ast.slot_statements, u32(new_stmts))
		}
		.variable_declaration {
			init := t.ctx.initializer_of(node)
			new_init := t.rewrite_cjs_expr(init)
			if new_init == init {
				return node
			}
			return clone_node_setting_slot_row(mut t.ctx, node, &ast.slot_initializer, u32(new_init))
		}
		.parameter {
			init := t.ctx.initializer_of(node)
			new_init := t.rewrite_cjs_expr(init)
			if new_init == init {
				return node
			}
			return clone_node_setting_slot_row(mut t.ctx, node, &ast.slot_initializer, u32(new_init))
		}
		.function_declaration, .function_expression, .arrow_function, .method_declaration,
		.constructor, .get_accessor, .set_accessor {
			mut shadows := []string{}
			if k == .function_declaration || k == .function_expression {
				fn_name := t.ctx.name_of(node)
				if fn_name != mem.nil_node_id {
					t.collect_shadow_binding_names(fn_name, mut shadows)
				}
			}
			params := t.ctx.parameters_of(node)
			for p in t.ctx.list_slice(params) {
				t.collect_shadow_binding_names(t.ctx.name_of(p), mut shadows)
			}
			t.push_shadows(shadows)
			new_params := visit_node_list_ctx(mut t.ctx, params, unsafe { voidptr(&t) },
				rewrite_cjs_expr_cb)
			body := t.ctx.body_of(node)
			new_body := t.rewrite_cjs_expr(body)
			t.pop_shadows(shadows)
			if new_params == params && new_body == body {
				return node
			}
			mut res := node
			if new_params != params {
				res = clone_node_setting_slot_row(mut t.ctx, res, &ast.slot_parameters,
					u32(new_params))
			}
			if new_body != body {
				res = clone_node_setting_slot_row(mut t.ctx, res, &ast.slot_body, u32(new_body))
			}
			return res
		}
		.class_declaration, .class_expression {
			mut shadows := []string{}
			cname := t.ctx.name_of(node)
			if cname != mem.nil_node_id {
				t.collect_shadow_binding_names(cname, mut shadows)
			}
			t.push_shadows(shadows)
			heritage := t.ctx.get_list_field_row(node, &ast.slot_heritage_clauses)
			new_heritage := visit_node_list_ctx(mut t.ctx, heritage, unsafe { voidptr(&t) },
				rewrite_cjs_expr_cb)
			members := t.ctx.members_of(node)
			new_members := visit_node_list_ctx(mut t.ctx, members, unsafe { voidptr(&t) },
				rewrite_cjs_class_member_cb)
			t.pop_shadows(shadows)
			if new_heritage == heritage && new_members == members {
				return node
			}
			mut res := node
			if new_heritage != heritage {
				res = clone_node_setting_slot_row(mut t.ctx, res, &ast.slot_heritage_clauses,
					u32(new_heritage))
			}
			if new_members != members {
				res = clone_node_setting_slot_row(mut t.ctx, res, &ast.slot_members,
					u32(new_members))
			}
			return res
		}
		.call_expression {
			// Direct call to imported function `foo()` -> `(0, mod_1.foo)()` when needed
			expr := t.ctx.expression_of(node)
			new_expr := t.rewrite_cjs_expr(expr)
			args := t.ctx.arguments_of(node)
			new_args := visit_node_list_ctx(mut t.ctx, args, unsafe { voidptr(&t) },
				rewrite_cjs_expr_cb)
			if new_expr == expr && new_args == args {
				return node
			}
			res := t.f.new_call_expression(new_expr, t.ctx.get_node_field_row(node, &ast.slot_question_dot_token),
				mem.nil_node_list_id, new_args)
			if t.ctx.kind(expr) == .identifier && new_expr != expr {
				t.ctx.add_emit_flags(res, ef_indirect_call)
			}
			t.ctx.set_original(res, node)
			return res
		}
		else {
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, rewrite_cjs_expr_cb)
		}
	}
}
