module main

import runtime
import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn p25b_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		no_emit:               .ts_true
		skip_lib_check:        .ts_true
		skip_default_lib_check: .ts_true
	}
}

fn p25b_check_files(names []string, srcs []string, mode checker.CheckExecutionMode, workers int, resolved_fn fn ([]&ast.SourceFileData, mut map[u64]mem.FileId)) checker.CheckResult {
	atoms := mem.new_preseeded_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := p25b_strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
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
	mut resolved := map[u64]mem.FileId{}
	resolved_fn(sfs, mut resolved)
	env := checker.build_program_env(sfs, bfs, opts, resolved)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	mut mut_env := unsafe { env }
	mut_env.free()
	unsafe {
		for bf in bfs {
			bf.free()
			free(bf)
		}
		for sf in sfs {
			sf.free()
			free(sf)
		}
		bfs.free()
		sfs.free()
		resolved.free()
	}
	atoms.free()
	return res
}

fn test_p25b_effective_fast_cpus_cached_and_thread_safe() {
	first := checker.effective_fast_cpus()
	assert first >= 1 && first <= 16
	assert first <= runtime.nr_cpus()
	for _ in 0 .. 16 {
		assert checker.effective_fast_cpus() == first
	}
	mut ths := []thread int{}
	for _ in 0 .. 8 {
		ths << spawn fn () int {
			mut v := 0
			for _ in 0 .. 32 {
				v = checker.effective_fast_cpus()
			}
			return v
		}()
	}
	for th in ths {
		got := th.wait()
		assert got == first
	}
	unsafe {
		ths.free()
	}
}

fn test_p25b_bare_spec_aug_texts_prefilter_exactness() {
	names := [
		'/p25b/rel1.ts',
		'/p25b/rel2.ts',
		'/p25b/rel3.ts',
		'/p25b/node_modules/pkg-a/index.d.ts',
		'/p25b/node_modules/pkg-b/index.d.ts',
		'/p25b/decoy_str.ts',
		'/p25b/no_lits.ts',
		'/p25b/real_imp.ts',
		'/p25b/aug.ts',
	]
	srcs := [
		'export const r1 = 1;\n',
		'export const r2 = 2;\n',
		'export const r3 = 3;\n',
		'export interface PkgA { a: number; }\n',
		'export interface PkgB { b: string; }\n',
		// Contains "pkg-a" only as a regular value string literal; MUST NOT redirect ./rel1 to pkg-a!
		'import { r1 } from "./rel1";\nimport { r2 } from "./rel2";\nimport { r3 } from "./rel3";\nexport const decoy = "pkg-a";\nexport const decoySum = r1 + r2 + r3;\n',
		'export const plain = 42;\n',
		'import { r1 } from "./rel1";\nimport { r2 } from "./rel2";\nimport { r3 } from "./rel3";\nimport type { PkgA } from "pkg-a";\nimport type { PkgB } from "pkg-b";\nexport const okPair: [PkgA, PkgB, number] = [{ a: r1, extraA: "ok" }, { b: "hi", extraB: r2 + r3 }, 0];\nexport const badA: PkgA = { a: 1, extraA: 123 };\nexport const badB: PkgB = { b: "hi", extraB: "nope" };\n',
		'import "./rel1";\ndeclare module "pkg-a" { interface PkgA { extraA: string; } }\ndeclare module "pkg-b" { interface PkgB { extraB: number; } }\ndeclare module "missing-ambient" { interface MissingIface { missingVal: number; } }\n',
	]
	res := p25b_check_files(names, srcs, .single_threaded, 1, fn (sfs []&ast.SourceFileData, mut resolved map[u64]mem.FileId) {
		for sf in sfs {
			for st in sf.statement_nodes() {
				if sf.kind(st) != .import_declaration {
					continue
				}
				spec := sf.tree.get_node_field_row(st, &ast.slot_module_specifier)
				if spec == mem.nil_node_id {
					continue
				}
				txt := sf.tree.literal_text(spec)
				mut target := mem.nil_file_id
				if txt.contains('./rel1') {
					target = sfs[0].file_id
				} else if txt.contains('./rel2') {
					target = sfs[1].file_id
				} else if txt.contains('./rel3') {
					target = sfs[2].file_id
				} else if txt.contains('pkg-a') {
					target = sfs[3].file_id
				} else if txt.contains('pkg-b') {
					target = sfs[4].file_id
				}
				if target != mem.nil_file_id {
					resolved[(u64(sf.file_id) << 32) | u64(st)] = target
					resolved[(u64(sf.file_id) << 32) | u64(spec)] = target
				}
			}
		}
	})
	mut codes := []int{}
	for d in res.diagnostics {
		codes << int(d.code)
	}
	assert codes == [2322, 2322], 'expected two TS2322 errors from augmented PkgA & PkgB, got: ${res.diagnostics}'
}

fn test_p25b_facts_member_and_sig_dedup_parity_and_cycles() {
	mut names := ['/p25b/defs.d.ts']
	defs := '
export interface BigBox<T, U> {
	f01: T; f02: U; f03: T; f04: U; f05: T; f06: U;
	f07: T; f08: U; f09: T; f10: U; f11: T; f12: U;
	f13: string; f14: number;
	call(a: T, b: U): T;
	other(x: U): T;
}
export interface Part1 { p1: string; p2: number; }
export interface Part2 { p3: boolean; p4: string; }
export interface Part3 { p5: number; p6: boolean; }
export interface CycA<T> {
	a01: T; a02: T; a03: T; a04: T; a05: T; a06: T;
	a07: T; a08: T; a09: T; a10: T; a11: T; a12: T;
	next?: CycB<T>;
}
export interface CycB<T> {
	b01: T; b02: T; b03: T; b04: T; b05: T; b06: T;
	b07: T; b08: T; b09: T; b10: T; b11: T; b12: T;
	prev?: CycA<T>;
}
export declare function computeLongGenericHelper<T extends string | number, U extends object>(
	firstArg: BigBox<T, U>,
	secondArg: Part1 & Part2 & Part3,
	flag: boolean,
): BigBox<T, U>;
'
	mut srcs := [defs]
	for i in 0 .. 8 {
		names << '/p25b/use_${i}.ts'
		srcs << '
import { BigBox, Part1, Part2, Part3, CycA, computeLongGenericHelper } from "./defs";
declare const box_${i}: BigBox<string, { id: number }>;
declare const combo_${i}: Part1 & Part2 & Part3;
declare const u_${i}: ({ k: number; a: string } | { k: number; b: boolean } | { k: number; c: number });
declare const cyc_${i}: CycA<string>;
export const res_${i} = computeLongGenericHelper(box_${i}, combo_${i}, true).f01;
export const uk_${i}: number = u_${i}.k;
export const cycNext_${i}: string | undefined = cyc_${i}.next?.b01;
export const bad_${i}: number = box_${i}.f01;
'
	}
	resolve_defs := fn (sfs []&ast.SourceFileData, mut resolved map[u64]mem.FileId) {
		for sf in sfs {
			for st in sf.statement_nodes() {
				if sf.kind(st) == .import_declaration {
					spec := sf.tree.get_node_field_row(st, &ast.slot_module_specifier)
					if spec != mem.nil_node_id && sf.tree.literal_text(spec).contains('./defs') {
						resolved[(u64(sf.file_id) << 32) | u64(st)] = sfs[0].file_id
						resolved[(u64(sf.file_id) << 32) | u64(spec)] = sfs[0].file_id
					}
				}
			}
		}
	}
	res_st := p25b_check_files(names, srcs, .single_threaded, 1, resolve_defs)
	res_fast := p25b_check_files(names, srcs, .fast, 4, resolve_defs)
	assert res_st.diagnostics.len == 8
	assert res_fast.diagnostics.len == res_st.diagnostics.len
	for i in 0 .. res_st.diagnostics.len {
		assert res_fast.diagnostics[i].code == res_st.diagnostics[i].code
		assert res_fast.diagnostics[i].code == 2322
		assert res_fast.diagnostics[i].file_id == res_st.diagnostics[i].file_id
	}
}
