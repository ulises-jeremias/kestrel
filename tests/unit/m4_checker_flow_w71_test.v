module m4_checker_flow_w71_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W71TestFile {
	path string
	src  string
}

fn w71_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		module:                .esnext
	}
}

fn w71_build_files(spec []W71TestFile, opts tsmod.CompilerOptions) ([]&ast.SourceFileData, []&binder.BoundFile, &mem.AtomTable) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: spec.len}
	for i, item in spec {
		sk := if item.path.ends_with('.tsx') {
			ast.ScriptKind.tsx
		} else {
			ast.ScriptKind.ts
		}
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: item.path
			path:      item.path
		}, item.src, sk, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(i + 1)
		sfs << sf
	}
	batoms := binder.init_binder_atoms(atoms)
	mut bfs := []&binder.BoundFile{cap: spec.len}
	for sf in sfs {
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		bfs << bf
	}
	return sfs, bfs, atoms
}

fn test_w71_lazy_short_decl_and_binding_element_skip() {
	opts := w71_strict_opts()
	src := '
interface Payload {
	a: number;
	nested: { b: string; c: boolean };
}
export function checkReactBranches(
	mode: number,
	p: Payload,
	maybeStr: string | undefined,
	arr: number[]
): number {
	let ev: any[] = [];
	const { a, nested: { b, c } } = p;
	let out = a + b.length;
	if (typeof maybeStr === "string") {
		const { nested: { b: b2 } } = p;
		arr[0] = 42;
		out += maybeStr.length + b2.length;
	}
	if (mode === 0) {
		ev.push(1);
	} else if (mode === 1) {
		ev.push("x");
	} else if (mode === 2) {
		ev.push(true);
	} else {
		ev.push(2);
	}
	if (c) {
		if (maybeStr) {
			return out + maybeStr.length + ev.length;
		}
	}
	return out + ev.length;
}
'
	sfs, bfs, atoms := w71_build_files([W71TestFile{
		path: '/w71_flow.ts'
		src:  src
	}], opts)
	defer {
		atoms.free()
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
}

fn test_w71_merge_slow_overloads_edges_and_large_symbol_table() {
	opts := w71_strict_opts()
	mut big_block := ''
	for i in 0 .. 250 {
		big_block += 'export function f${i}(x: number): number;\nexport function f${i}(x: string): string;\nexport function f${i}(x: number | string): number | string { return x; }\nexport namespace NS${i} { export const val${i} = ${i}; }\n'
	}
	mut spec := []W71TestFile{cap: 40}
	for fi in 0 .. 38 {
		spec << W71TestFile{
			path: '/w71_mod_${fi}.ts'
			src:  big_block
		}
	}
	spec << W71TestFile{
		path: '/w71_entry.ts'
		src:  '
import { f0, NS0 } from "./w71_mod_0";
export function run(): number {
	return f0(1) + f0("hi").length + NS0.val0;
}
'
	}
	sfs, bfs, atoms := w71_build_files(spec, opts)
	mut resolved := map[u64]mem.FileId{}
	entry_sf := sfs[spec.len - 1]
	for st in entry_sf.statement_nodes() {
		if entry_sf.kind(st) == .import_declaration {
			ms := entry_sf.tree.get_node_field_row(st, &ast.slot_module_specifier)
			if ms != mem.nil_node_id {
				resolved[(u64(entry_sf.file_id) << 32) | u64(ms)] = sfs[0].file_id
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved)
	defer {
		env.free()
		atoms.free()
	}
	mod0 := env.module_symbols[0]
	assert mod0 != checker.nil_global_symbol_id
	f0_gid := env.get_export(mod0, env.intern_atom('f0')) or { panic('missing f0 export') }
	assert env.symbol_decl_count(f0_gid) == 3
	ns0_gid := env.get_export(mod0, env.intern_atom('NS0')) or { panic('missing NS0 export') }
	assert env.get_export(ns0_gid, env.intern_atom('val0')) != none

	res := checker.check_program(sfs, bfs, opts, resolved, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
}
