module m4_checker_flow_w65_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W65TestFile {
	path string
	src  string
}

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn check_files_with_imports(entries []W65TestFile, imports map[u64]mem.FileId) []string {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for idx, entry in entries {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: entry.path
			path:      entry.path
		}, entry.src, .ts, atoms, unsafe { nil })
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
	res := checker.check_program(sfs, bfs, opts, imports, unsafe { nil })
	mut out := []string{}
	for d in res.diagnostics {
		out << 'TS${d.code}:${d.message}'
	}
	return out
}

fn test_w65_nested_intersection_discriminant_cache() {
	src := '
type BaseMeta = { readonly id: string; readonly version: number };
type TagA = { readonly kind: "rect" };
type TagB = { readonly kind: "text" };
type TagC = { readonly kind: "arrow"; readonly mode: "curved" | "sharp" };

type RectBase = BaseMeta & TagA & { width: number };
type RectElem = RectBase & { height: number };

type TextBase = BaseMeta & TagB & { content: string };
type TextElem = TextBase & { fontSize: number };

type CurvedArrow = BaseMeta & TagC & { mode: "curved"; radius: number };
type SharpArrow = BaseMeta & TagC & { mode: "sharp"; points: number };

type SceneElem = RectElem | TextElem | CurvedArrow | SharpArrow;

function area(el: SceneElem): number {
	switch (el.kind) {
		case "rect":
			return el.width * el.height;
		case "text":
			return el.content.length + el.fontSize;
		case "arrow":
			if (el.mode === "curved") {
				return el.radius;
			}
			return el.points;
	}
}

function badAccess(el: SceneElem): number {
	if (el.kind === "rect") {
		return el.fontSize;
	}
	return el.width;
}
'
	diags := check_files_with_imports([W65TestFile{
		path: '/w65_disc.ts'
		src:  src
	}], map[u64]mem.FileId{})
	assert diags.len == 2, 'expected 2 TS2339 errors on badAccess, got: ${diags}'
	assert diags.all(it.starts_with('TS2339:')), 'expected TS2339 diagnostics, got: ${diags}'
}

fn test_w65_parallel_merge_module_symbols_and_single_member_edges() {
	// Exercise parallel merge_all_files (>= 128 files and >= 24_000 local symbols),
	// single-member inline edge emission, multi-member exports, and global/module merging.
	mut files := []W65TestFile{cap: 145}
	files << W65TestFile{
		path: '/w65_script_global.d.ts'
		src:  '
declare var W65_GLOBAL_NUM: number;
declare namespace W65GlobalNs {
	export const singleVal: number;
}
'
	}
	files << W65TestFile{
		path: '/node_modules/w65pkg/index.d.ts'
		src:  '
export namespace SingleOnly {
	export const ok: string;
}
export namespace MultiNs {
	export const a: number;
	export const b: number;
	export const c: number;
	export const d: number;
	export const e: number;
	export const f: number;
	export const g: number;
	export const h: number;
}
'
	}
	// Create 142 external module files (~200 symbols each => >28,400 total symbols)
	mut bulk := 'export const seed = 1;\n'
	for s in 0 .. 95 {
		bulk += 'export interface BulkIface${s} { val: number; }\n'
	}
	for fi in 0 .. 142 {
		files << W65TestFile{
			path: '/w65_bulk_${fi}.ts'
			src:  bulk + 'export const tag_${fi}: number = ${fi};\n'
		}
	}
	files << W65TestFile{
		path: '/w65_consumer.ts'
		src:  '
import { SingleOnly, MultiNs } from "w65pkg";
const x1: string = SingleOnly.ok;
const x2: number = MultiNs.h + W65_GLOBAL_NUM + W65GlobalNs.singleVal;
const bad1: number = SingleOnly.ok;
export { x1, x2, bad1 };
'
	}
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut imports := map[u64]mem.FileId{}
	for idx, entry in files {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: entry.path
			path:      entry.path
		}, entry.src, if entry.path.ends_with('.d.ts') {
			ast.ScriptKind.ts
		} else {
			ast.ScriptKind.ts
		}, atoms, unsafe { nil })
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
	// Resolve `import { SingleOnly, MultiNs } from "w65pkg"` in consumer (last file)
	consumer_sf := sfs[sfs.len - 1]
	pkg_fid := sfs[1].file_id
	for st in consumer_sf.statement_nodes() {
		if consumer_sf.kind(st) == .import_declaration {
			ms := consumer_sf.tree.get_node_field_row(st, &ast.slot_module_specifier)
			if ms != mem.nil_node_id {
				imports[(u64(consumer_sf.file_id) << 32) | u64(ms)] = pkg_fid
			}
			imports[(u64(consumer_sf.file_id) << 32) | u64(st)] = pkg_fid
		}
	}
	res := checker.check_program(sfs, bfs, opts, imports, unsafe { nil })
	mut codes := []string{}
	for d in res.diagnostics {
		codes << 'TS${d.code}'
	}
	assert codes == ['TS2322'], 'expected exactly [TS2322] from bad1, got: ${codes}'
}
