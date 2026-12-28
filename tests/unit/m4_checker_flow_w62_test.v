module m4_checker_flow_w62_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn check_single(src string) []string {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w62/flow.ts'
		path:      '/w62/flow.ts'
	}, src, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	sf.file_id = mem.FileId(1)
	mut bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
	bf.freeze()
	res := checker.check_program([sf], [bf], opts, map[u64]mem.FileId{}, unsafe { nil })
	mut out := []string{}
	for d in res.diagnostics {
		out << 'TS${d.code}:${d.message}'
	}
	return out
}

fn test_w62_bare_spec_augmentation_via_import_pairs() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()

	pkg_src := 'export interface Widget { id: string; }'
	imp_src := '
import { Widget } from "bare-pkg";
export const okWidget: Widget = { id: "ok", extraW62: 42 };
export const badWidget: Widget = { id: "bad", extraW62: "wrong" };
'
	aug_src := '
export {};
declare module "bare-pkg" {
  interface Widget {
    extraW62: number;
  }
}
'
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	names := ['/w62/node_modules/bare-pkg/index.d.ts', '/w62/importer.ts', '/w62/aug.ts']
	srcs := [pkg_src, imp_src, aug_src]
	for idx in 0 .. srcs.len {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: names[idx]
			path:      names[idx]
		}, srcs[idx], .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(idx + 1))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	// Resolve ONLY the import in importer.ts, leaving aug.ts's declare module specifier
	// to be resolved via ensure_bare_spec_to_fid_for_augs -> scan_bare_spec_range.
	mut resolved := map[u64]mem.FileId{}
	imp_sf := sfs[1]
	for st in imp_sf.statement_nodes() {
		if imp_sf.kind(st) == .import_declaration {
			spec := imp_sf.tree.get_node_field_row(st, &ast.slot_module_specifier)
			resolved[(u64(imp_sf.file_id) << 32) | u64(st)] = sfs[0].file_id
			if spec != mem.nil_node_id {
				resolved[(u64(imp_sf.file_id) << 32) | u64(spec)] = sfs[0].file_id
			}
		}
	}
	res := checker.check_program(sfs, bfs, opts, resolved, unsafe { nil })
	mut codes := []int{}
	for d in res.diagnostics {
		codes << d.code
	}
	assert codes == [2322], 'expected only TS2322 for badWidget.extraW62, got: ${res.diagnostics}'
}

fn test_w62_nested_declare_global_inside_ambient_module() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()

	amb_with_global := '
declare module "w62-amb-global" {
  export const version: number;
  global {
    interface W62GlobalItem {
      active: boolean;
    }
  }
}
'
	amb_plain := '
declare module "w62-amb-plain" {
  export function ping(): string;
}
'
	user_src := '
const item: W62GlobalItem = { active: true };
const badItem: W62GlobalItem = { active: "no" };
'
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	names := ['/w62/amb1.d.ts', '/w62/amb2.d.ts', '/w62/user.ts']
	srcs := [amb_with_global, amb_plain, user_src]
	for idx in 0 .. srcs.len {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: names[idx]
			path:      names[idx]
		}, srcs[idx], .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(idx + 1))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 1 && res.diagnostics[0].code == 2322, 'expected single TS2322, got: ${res.diagnostics}'
}

fn test_w62_parallel_merge_t0_sort_and_many_files() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()

	mut big_sb1 := []string{}
	big_sb1 << 'export interface BigOne {'
	for i in 0 .. 2200 {
		big_sb1 << '  f${i}: number;'
	}
	big_sb1 << '}'
	mut big_sb2 := []string{}
	big_sb2 << 'export interface BigTwo {'
	for i in 0 .. 2600 {
		big_sb2 << '  g${i}: string;'
	}
	big_sb2 << '}'

	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for idx in 0 .. 135 {
		fname := '/w62/many/f_${idx}.ts'
		src := if idx == 10 {
			big_sb1.join('\n')
		} else if idx == 100 {
			big_sb2.join('\n')
		} else {
			'export const v${idx}: number = ${idx};'
		}
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(idx + 1))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	defer {
		env.free()
	}
	assert env.symbols.len >= 4800
}

fn test_w62_single_prop_discriminant_intersection_and_dag_overflow() {
	mut sb := []string{}
	sb << 'interface BaseElem { id: string; x: number; y: number; w: number; h: number; }'
	sb << 'type RectElem = BaseElem & { type: "rect" } & { r: number };'
	sb << 'type TextElem = BaseElem & { type: "text" } & { text: string };'
	sb << 'type Elem = RectElem | TextElem;'
	sb << 'export function render(el: Elem, flag: boolean): number {'
	sb << '  let uninit: number;'
	sb << '  if (el.type === "rect") {'
	sb << '    return el.r + uninit;'
	sb << '  }'
	sb << '  let acc: string | number = el.text;'
	for i in 0 .. 54 {
		sb << '  if (flag && ${i} >= 0) { acc = "a${i}"; } else { acc = "b${i}"; }'
	}
	sb << '  return acc.length;'
	sb << '}'
	diags := check_single(sb.join('\n'))
	assert diags.len == 1 && diags[0].starts_with('TS2454:'), 'expected single TS2454 for uninit, got: ${diags}'
}
