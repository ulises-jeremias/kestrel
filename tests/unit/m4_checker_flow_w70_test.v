module m4_checker_flow_w70_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W70TestFile {
	path string
	src  string
}

fn w70_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		module:                .esnext
	}
}

fn w70_build_files(spec []W70TestFile, opts tsmod.CompilerOptions) ([]&ast.SourceFileData, []&binder.BoundFile, &mem.AtomTable) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: spec.len}
	for i, item in spec {
		sk := if item.path.ends_with('.tsx') {
			ast.ScriptKind.tsx
		} else if item.path.ends_with('.d.ts') {
			ast.ScriptKind.ts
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

fn test_w70_zero_write_pure_local_concurrent_lazy_materialize() {
	opts := w70_strict_opts()
	mut spec := []W70TestFile{cap: 160}
	mut bulk_iface := ''
	for i in 0 .. 180 {
		bulk_iface += 'export interface W70I${i} { x: number; }\n'
	}
	for fi in 0 .. 145 {
		spec << W70TestFile{
			path: '/w70_f_${fi}.ts'
			src:  bulk_iface + '
export function fn${fi}(paramA: number): number {
	const localB = paramA + ${fi};
	let localC: number = localB * 2;
	return localC;
}
'
		}
	}
	sfs, bfs, atoms := w70_build_files(spec, opts)
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	defer {
		env.free()
		atoms.free()
	}

	// Verify parallel lazy materialization of pure-local symbols is data-race-free and exact.
	mut target_gids := []checker.GlobalSymbolId{}
	mut expected_names := []string{}
	for fi in [0, 40, 90, 144] {
		bf := bfs[fi]
		sf := sfs[fi]
		for s_i in 1 .. bf.symbols.items.len {
			lsym := bf.symbols.items[s_i]
			nm := atoms.text(lsym.name_atom)
			if nm == 'paramA' || nm == 'localB' || nm == 'localC' {
				gid := env.get_global_id(sf.file_id, mem.SymbolId(s_i))
				assert gid != checker.nil_global_symbol_id
				target_gids << gid
				expected_names << nm
			}
		}
	}
	assert target_gids.len == 12

	mut ths := []thread{}
	for _ in 0 .. 4 {
		ths << spawn fn [env, target_gids, expected_names] () {
			for i, gid in target_gids {
				cs := env.get_symbol_compact(gid)
				assert cs.decl_inline
				assert cs.decl_len == 1
				assert env.symbol_flags(gid) != 0
				assert env.symbol_name(gid) == expected_names[i]
				d0 := env.symbol_decl_first(gid) or { panic('missing lazy decl_first') }
				assert d0.file_id != mem.nil_file_id
			}
		}()
	}
	for th in ths {
		th.wait()
	}

	// Also verify check_program executes cleanly over files with pure-local skipped symbols
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
}

fn test_w70_flow_label_branches_closure_and_large_discriminants() {
	opts := w70_strict_opts()
	mut big_fields := ''
	for i in 0 .. 60 {
		big_fields += '	f${i}?: number;\n'
	}
	mut many_arms := ''
	for i in 0 .. 18 {
		if i % 2 == 0 {
			many_arms += '	else if (mode === ${i}) { v = { kind: "a", aVal: ${i} }; }\n'
		} else {
			many_arms += '	else if (mode === ${i}) { v = { kind: "b", bVal: "s${i}" }; }\n'
		}
	}
	src := '
interface OptOnly {
	a?: number;
	b?: string;
	c?: boolean;
	d?: number;
	e?: string;
	f?: number;
}
interface MedBloomMiss {
	alpha: number;
	beta: string;
	gamma: boolean;
	delta: number;
	eps: string;
	zeta: number;
	eta: string;
	theta: number;
}
interface BigStateA {
	kind: "a";
	aVal: number;
${big_fields}
}
interface BigStateB {
	kind: "b";
	bVal: string;
${big_fields}
}
export function testFlow(mode: number, u: BigStateA | BigStateB, o: OptOnly | MedBloomMiss): number {
	let v: BigStateA | BigStateB = u;
	if (mode === -1) {
		v = { kind: "a", aVal: 1 };
	}
${many_arms}
	else {
		v = { kind: "b", bVal: "end" };
	}
	const cb = (): number => {
		if (v.kind === "a") {
			return v.aVal;
		}
		return v.bVal.length;
	};
	if ("alpha" in o) {
		return o.alpha + cb();
	}
	return cb();
}
'
	sfs, bfs, atoms := w70_build_files([W70TestFile{
		path: '/w70_flow.ts'
		src:  src
	}], opts)
	defer {
		atoms.free()
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
}

fn test_w70_module_aug_relative_hash_and_export_star_merge() {
	opts := w70_strict_opts()
	spec := [
		W70TestFile{
			path: '/pkg/inner.ts'
			src:  'export interface Box { x: number; }\n'
		},
		W70TestFile{
			path: '/pkg/barrel.ts'
			src:  'export * from "./inner";\n'
		},
		W70TestFile{
			path: '/pkg/aug.ts'
			src:  '
import { Box } from "./barrel";
declare module "./barrel" {
	interface Box {
		y: string;
	}
}
export function useBox(b: Box): number {
	return b.x + b.y.length;
}
'
		},
	]
	sfs, bfs, atoms := w70_build_files(spec, opts)
	mut resolved := map[u64]mem.FileId{}
	// Resolve barrel -> inner import explicitly; leave aug's declare module "./barrel" unresolved to exercise Pass 2 fast path.
	for st in sfs[1].statement_nodes() {
		if sfs[1].kind(st) == .export_declaration {
			ed := sfs[1].tree.as_export_decl(st)
			if ed.module_specifier != mem.nil_node_id {
				resolved[(u64(sfs[1].file_id) << 32) | u64(ed.module_specifier)] = sfs[0].file_id
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved)
	defer {
		env.free()
		atoms.free()
	}
	// Exercise concurrent file_by_path_hash lazy init and lookups
	mut ths := []thread{}
	from_fid := sfs[2].file_id
	inner_fid := sfs[0].file_id
	barrel_fid := sfs[1].file_id
	for _ in 0 .. 4 {
		ths << spawn fn [env, from_fid, inner_fid, barrel_fid] () {
			assert env.resolve_module_specifier(from_fid, './inner') == inner_fid
			assert env.resolve_module_specifier(from_fid, './barrel') == barrel_fid
			assert env.resolve_module_specifier(from_fid, './missing') == mem.nil_file_id
		}()
	}
	for th in ths {
		th.wait()
	}
	res := checker.check_program(sfs, bfs, opts, resolved, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
}
