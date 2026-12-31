module main

import os
import src.ast
import src.binder
import src.cli
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

struct P14OutCap {
mut:
	out string
	err string
}

fn run_p14_cli(args []string, cwd string) (int, string, string) {
	mut cap := &P14OutCap{}
	fsys := fs.new_os_fs()
	io := cli.CliIo{
		out_fn: fn [mut cap] (s string) {
			cap.out += s
		}
		err_fn: fn [mut cap] (s string) {
			cap.err += s
		}
		is_tty: false
	}
	code := cli.run_with_io(args, cwd, fsys, io)
	return code, cap.out, cap.err
}

fn p14_tmp_dir(tag string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel-p14fpb-${tag}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

fn test_p14_pretty_error_summary_matches_ts7() {
	tmp := p14_tmp_dir('summary')
	defer {
		os.rmdir_all(tmp) or {}
	}
	foo_dts := fs.combine_paths(tmp, 'foo.d.ts')
	index_ts := fs.combine_paths(tmp, 'index.ts')
	two_ts := fs.combine_paths(tmp, 'two.ts')
	os.write_file(foo_dts, 'declare function foo(): void;\ndeclare namespace foo {}\nexport = foo;\n') or {
		panic(err)
	}
	os.write_file(index_ts, 'import * as foo from "./foo";\nfunction invoke(f: () => void) { f(); }\ninvoke(foo);\n') or {
		panic(err)
	}
	os.write_file(two_ts, 'export const x: number = "a";\nexport const y: string = 1;\n') or {
		panic(err)
	}

	// 1 error in 1 file
	c1, out1, _ := run_p14_cli(['kestrel', '--module', 'commonjs', '--target', 'es2015', '--pretty',
		'true', '--esModuleInterop', 'true', index_ts], tmp)
	assert c1 != 0
	assert out1.ends_with('\n\n\nFound 1 error in index.ts\x1b[90m:3\x1b[0m\n\n'), 'got: ${out1.str()}'

	// 2 errors in 1 file
	c2, out2, _ := run_p14_cli(['kestrel', '--pretty', 'true', two_ts], tmp)
	assert c2 != 0
	assert out2.ends_with('\n\n\nFound 2 errors in the same file, starting at: two.ts\x1b[90m:1\x1b[0m\n\n'), 'got: ${out2.str()}'

	// 3 errors across 2 files
	c3, out3, _ := run_p14_cli(['kestrel', '--module', 'commonjs', '--target', 'es2015', '--pretty',
		'true', '--esModuleInterop', 'true', index_ts, two_ts], tmp)
	assert c3 != 0
	expected_table := '\n\n\nFound 3 errors in 2 files.\n\nErrors  Files\n     1  index.ts\x1b[90m:3\x1b[0m\n     2  two.ts\x1b[90m:1\x1b[0m\n\n'
	assert out3.ends_with(expected_table), 'got: ${out3.str()}'
}

fn test_p14_no_emit_preserves_js_text_and_releases_ts_text() {
	tmp := p14_tmp_dir('js_text')
	defer {
		os.rmdir_all(tmp) or {}
	}
	f_js := fs.combine_paths(tmp, 'a.js')
	f_jsx := fs.combine_paths(tmp, 'b.jsx')
	f_mjs := fs.combine_paths(tmp, 'c.mjs')
	f_cjs := fs.combine_paths(tmp, 'd.cjs')
	f_ts := fs.combine_paths(tmp, 'e.ts')
	js_body := 'export class C {\n  m() {\n    /** @type {number} */\n    this.p = 1;\n  }\n}\n'
	ts_body := 'export const v: number = 1;\n'
	for p in [f_js, f_jsx, f_mjs, f_cjs] {
		os.write_file(p, js_body) or { panic(err) }
	}
	os.write_file(f_ts, ts_body) or { panic(err) }

	mut prog := program.create_program(program.ProgramOptions{
		root_names:                      [f_js, f_jsx, f_mjs, f_cjs, f_ts]
		options:                         tsmod.CompilerOptions{
			allow_js: .ts_true
			check_js: .ts_true
			no_emit:  .ts_true
			no_lib:   .ts_true
			target:   .esnext
			module:   .esnext
		}
		fsys:                            fs.new_os_fs()
		current_dir:                     tmp
		release_non_pretty_no_emit_text: true
	})
	defer {
		prog.free()
	}

	for name in [f_js, f_jsx, f_mjs, f_cjs] {
		sf := prog.get_source_file(name) or { panic('missing ${name}') }
		assert sf.text.len > 0, 'expected JS file text preserved for ${name}'
		assert sf.text.contains('@type {number}')
	}
	sf_ts := prog.get_source_file(f_ts) or { panic('missing ${f_ts}') }
	assert sf_ts.text.len == 0, 'expected TS file text released under noEmit'
}

fn test_p14_global_scope_augmentation_with_empty_text() {
	src := '/* leading trivia longer than eight bytes before declare global */\ndeclare global {\n  interface Window { p14Flag: number; }\n}\ndeclare module "p14-pkg" {\n  export const x: number;\n}\ndeclare namespace otherNs {\n  export const y: number;\n}\ndeclare module global {\n  export const z: number;\n}\n'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'glob.d.ts'
		path:      '/glob.d.ts'
	}, src, .ts)
	defer {
		sf.free()
	}
	stmts := sf.statement_nodes()
	assert stmts.len == 4
	global_atom := binder.fast_ident_atom(&sf, sf.tree.name_of(stmts[0]))
	assert global_atom != mem.empty_atom_id

	// Simulate warm .klib snapshot with released sf.text.
	saved_text := sf.text
	sf.text = ''
	assert binder.is_global_scope_augmentation(&sf, stmts[0])
	assert binder.is_global_scope_augmentation_atom(&sf, stmts[0], global_atom)
	assert !binder.is_global_scope_augmentation(&sf, stmts[1])
	assert !binder.is_global_scope_augmentation_atom(&sf, stmts[1], global_atom)
	assert !binder.is_global_scope_augmentation(&sf, stmts[2])
	assert !binder.is_global_scope_augmentation_atom(&sf, stmts[2], global_atom)
	assert !binder.is_global_scope_augmentation(&sf, stmts[3])
	assert !binder.is_global_scope_augmentation_atom(&sf, stmts[3], global_atom)
	sf.text = saved_text

	// With sf.text intact, `namespace global` inside `declare module` stays false.
	ns_src := 'declare module "pkg" {\n  namespace global {\n    export const notAug: number;\n  }\n}\n'
	mut sf_ns := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ns.d.ts'
		path:      '/ns.d.ts'
	}, ns_src, .ts)
	defer {
		sf_ns.free()
	}
	mod_decl := sf_ns.statement_nodes()[0]
	mod_body := sf_ns.tree.get_node_field_row(mod_decl, &ast.slot_body)
	inner_stmts := sf_ns.tree.list_slice(sf_ns.tree.get_list_field_row(mod_body, &ast.slot_statements))
	assert inner_stmts.len == 1
	assert !binder.is_global_scope_augmentation(&sf_ns, inner_stmts[0])
}

fn p14_jsdoc_tag_name(sf &ast.SourceFileData, tag mem.NodeId) (string, bool, string) {
	name_node := sf.tree.get_node_field_row(tag, &ast.slot_name)
	is_bracketed := sf.tree.has_bit(tag, ast.nb_is_bracketed)
	comment_list := sf.tree.get_list_field_row(tag, &ast.slot_comment)
	mut comment := ''
	if comment_list != mem.nil_node_list_id && sf.tree.list_len(comment_list) > 0 {
		cn := sf.tree.list_at(comment_list, 0)
		tidx := int(sf.tree.get_field_row(cn, &ast.slot_comment_texts))
		if tidx >= 0 && tidx < sf.tree.texts.len {
			comment = sf.tree.texts[tidx]
		}
	}
	if sf.kind(name_node) == .qualified_name {
		left := sf.tree.get_node_field_row(name_node, &ast.slot_left)
		right := sf.tree.get_node_field_row(name_node, &ast.slot_right)
		return '${sf.tree.identifier_text(left)}.${sf.tree.identifier_text(right)}', is_bracketed, comment
	}
	return sf.tree.identifier_text(name_node), is_bracketed, comment
}

fn test_p14_jsdoc_bracketed_non_identifier_names() {
	src := '/**
 * @typedef {Object} ButtonProps
 * @property {string} label The button label
 * @property {string | null | undefined} [data-test-name] Test automation attribute
 * @property {string | null | undefined} [aria-label] Accessibility label
 * @property {string} [data-foo = "bar"] With default
 * @property {string} [simple] Simple optional
 * @property {string} [obj.sub] Qualified optional
 * @property {string} [a.b-c] Dotted hyphen
 * @property {number} [x = 42] Ident default
 * @param {ButtonProps} [props-like] Callback param
 */
export function f(p) { return p; }
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'btn.js'
		path:      '/btn.js'
	}, src, .js)
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.len == 0
	mut seen_jd := map[u32]bool{}
	mut tags := []mem.NodeId{}
	for _, jds in sf.jsdoc_cache {
		for jd in jds {
			if u32(jd) in seen_jd {
				continue
			}
			seen_jd[u32(jd)] = true
			for t in sf.tree.list_slice(sf.tree.get_list_field_row(jd, &ast.slot_tags)) {
				k := sf.kind(t)
				if k == .jsdoc_property_tag || k == .jsdoc_parameter_tag {
					tags << t
				}
			}
		}
	}
	assert tags.len == 9

	cases := [
		['label', 'false', 'The button label'],
		['data-test-name', 'true', 'Test automation attribute'],
		['aria-label', 'true', 'Accessibility label'],
		['data-foo', 'true', 'With default'],
		['simple', 'true', 'Simple optional'],
		['obj.sub', 'true', 'Qualified optional'],
		['a.b-c', 'true', 'Dotted hyphen'],
		['x', 'true', 'Ident default'],
		['props-like', 'true', 'Callback param'],
	]
	for i, want in cases {
		tag := tags[i]
		name, bracketed, comment := p14_jsdoc_tag_name(&sf, tag)
		assert name == want[0], 'tag ${i}: got name=${name}, want=${want[0]}'
		assert bracketed.str() == want[1], 'tag ${i}: got bracketed=${bracketed}, want=${want[1]}'
		assert comment == want[2], 'tag ${i}: got comment=${comment}, want=${want[2]}'
	}
	// Verify [obj.sub] preserved qualified_name AST node
	obj_sub_name := sf.tree.get_node_field_row(tags[5], &ast.slot_name)
	assert sf.kind(obj_sub_name) == .qualified_name
}
