module main

import os
import src.ast
import src.binder
import src.cli
import src.fs
import src.mem
import src.parser

fn collect_all_nodes_w65(sf &ast.SourceFileData) []mem.NodeId {
	mut q := [sf.root]
	for qi := 0; qi < q.len; qi++ {
		nid := q[qi]
		if nid == mem.nil_node_id {
			continue
		}
		mut walk := ast.class_walk[sf.tree.class(nid)]
		mut slot_idx := 0
		for walk != 0 {
			code := u8(walk & 0xf)
			val := sf.tree.slot(nid, slot_idx)
			if val != 0 {
				if code == ast.walk_node_list || code == ast.walk_modifier_list
					|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
					for ch in sf.tree.list_slice(mem.NodeListId(val)) {
						if ch != mem.nil_node_id {
							q << ch
						}
					}
				} else if code != ast.walk_stop {
					q << mem.NodeId(val)
				}
			}
			walk >>= 4
			slot_idx++
		}
	}
	return q
}

fn test_w65_je_conf_header_and_cli_locale_and_decay_api() {
	je_hdr := os.read_file('src/cli/je_conf.h') or { panic(err) }
	assert je_hdr.contains('narenas:8')
	assert je_hdr.contains('dirty_decay_ms:250')
	assert je_hdr.contains('muzzy_decay_ms:0')
	assert je_hdr.contains('thp:always')
	assert je_hdr.contains('metadata_thp:always')
	assert je_hdr.contains('lg_tcache_max:15')

	// Exercise locale validation (iso639_1_csv) via CLI build path and decay helper
	_ = mem.configure_allocator_decay(-1, -1)
	_ = mem.configure_allocator_decay(200, 0)

	fsys := fs.new_os_fs()
	mut errs_out := []string{}
	ep := voidptr(&errs_out)
	rc_bad := cli.run_with_io(['kestrel', '-b', '--locale', 'zz-invalid', '--help'],
		os.getwd(), fsys, cli.CliIo{
			out_fn: fn [ep] (s string) {
				mut arr := unsafe { &[]string(ep) }
				arr << s
			}
			err_fn: fn (s string) {}
			is_tty: false
		})
	assert rc_bad != 0
	assert errs_out.join('').contains('TS6048')

	mut ok_out := []string{}
	op := voidptr(&ok_out)
	rc_ok := cli.run_with_io(['kestrel', '-b', '--locale', 'es-ES', '--help'], os.getwd(),
		fsys, cli.CliIo{
			out_fn: fn [op] (s string) {
				mut arr := unsafe { &[]string(op) }
				arr << s
			}
			err_fn: fn (s string) {}
			is_tty: false
		})
	assert rc_ok == 0
}

fn test_w65_parser_vardecl_and_jsx_outlining_parity() {
	src := '
async function f() {
  var a = 1, b: string = "x";
  let { c, d } = obj;
  const e = 2;
  using u = getRes();
  await using au = getAsyncRes();
  return <Box a={1}><Inner /></Box>;
}
const adj = <A /><B />;
const unclosed = <Open>hello;
'
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w65/jsx_vars.tsx'
		path:      '/w65/jsx_vars.tsx'
	}, src, .tsx, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.any(it.code == 2657)
	assert sf.parse_diagnostics.any(it.code == 17008)
	nodes := collect_all_nodes_w65(&sf)
	mut vdl := 0
	mut jsx_el := 0
	mut jsx_self := 0
	for nid in nodes {
		match sf.kind(nid) {
			.variable_declaration_list { vdl++ }
			.jsx_element { jsx_el++ }
			.jsx_self_closing_element { jsx_self++ }
			else {}
		}
	}
	assert vdl >= 5
	assert jsx_el >= 2
	assert jsx_self >= 3
}

fn test_w65_fast_non_trivia_pos_unary_kw_block_jsx_and_return() {
	src := '
async function f(x: any) {
  const a = /*c*/ await /*c2*/ x;
  const b = /*c*/ delete x.k;
  const c = /*c*/ typeof x;
  const d = /*c*/ void 0;
  /*c*/ { const inner = 1; }
  const j1 = /*c*/ <Comp />;
  const j2 = /*c*/ <Box>hi</Box>;
  if (x) /*c*/ return /*c2*/ 1;
  if (!x) return;
  /*c*/ return;
}
'
	tmp_path := os.join_path(os.temp_dir(), 'kestrel_w65_ast_helpers_${os.getpid()}.tsx')
	os.write_file(tmp_path, src) or { panic(err) }
	defer {
		os.rm(tmp_path) or {}
	}
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_path
		path:      tmp_path
	}, src, .tsx, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.len == 0
	nodes := collect_all_nodes_w65(&sf)
	mut expected := map[u32]ast.TextRange{}
	for nid in nodes {
		k := sf.kind(nid)
		if k in [
			ast.SyntaxKind.await_expression,
			.delete_expression,
			.type_of_expression,
			.void_expression,
			.block,
			.jsx_element,
			.jsx_self_closing_element,
			.return_statement,
		] {
			tr := binder.get_error_range_for_node(&sf, nid)
			trimmed := src[int(tr.pos)..int(tr.end)]
			assert !trimmed.starts_with(' ') && !trimmed.starts_with('/*')
			raw_start := binder.skip_trivia(src, int(sf.pos(nid)))
			assert int(tr.pos) == raw_start
			expected[u32(nid)] = tr
		}
	}
	assert expected.len >= 10

	sf.text_len_cached = u32(src.len)
	sf.text = ''
	mut cache := binder.ErrorTextCache{}
	defer {
		cache.free()
	}
	for id_u32, exp in expected {
		got := binder.get_error_range_for_node_cached(&sf, mem.NodeId(id_u32), mut cache)
		assert got.pos == exp.pos && got.end == exp.end
	}
}
