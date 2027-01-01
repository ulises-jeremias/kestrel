module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P20iFile {
	name string
	src  string
}

fn p20i_check(files []P20iFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			key := if spec.starts_with('./') { spec[2..] } else { spec }
			mut tfid := mem.nil_file_id
			for cand in [key, key + '.ts', key + '.d.ts', key + '/index.d.ts'] {
				if f := name_to_fid[cand] {
					tfid = f
					break
				}
			}
			if tfid != mem.nil_file_id {
				resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		mut mbf := unsafe { bfs[i] }
		mbf.free()
		unsafe {
			free(bfs[i])
		}
		mut msf := unsafe { sfs[i] }
		msf.free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res.diagnostics
}

fn test_p20i_st_packed_mtag_and_dual_meaning_collision() {
	// Exercises mtag=1 (all meanings), mtag=2 (type|ns|alias), mtag=3 (value|ns|alias),
	// nil_global_symbol_id caching, and same-node dual meaning lookups in ST vs fast.
	dep := 'export type Box<T> = { value: T };\nexport const boxVal = 42;\n'
	src := '
import { Box, boxVal } from "./dep";

interface Thing {
	id: number;
}
const Thing = {
	id: 1,
	make(x: number): Thing { return { id: x }; },
};

export function useDual(): Thing {
	const a: Thing = Thing.make(boxVal);
	const b: typeof Thing = Thing;
	const c: Box<typeof boxVal> = { value: b.id + a.id };
	const d: typeof a = { id: c.value };
	return d;
}

export function useUnresolved(): void {
	// Repeated unresolved checks exercise nil_global_symbol_id (0) packed with mtag.
	const r1 = missingSymA;
	const r2 = missingSymA;
	const t1: MissingTypeB = 1 as any;
	const t2: MissingTypeB = 2 as any;
	void r1; void r2; void t1; void t2;
}

export function useTypeQuery(): number {
	const q: typeof Thing.id = 7;
	return q;
}
'
	opts := tsmod.CompilerOptions{
		strict:               .ts_true
		no_lib:               .ts_true
		no_unused_locals:     .ts_true
		no_unused_parameters: .ts_true
	}
	files := [
		P20iFile{ name: 'dep.ts', src: dep },
		P20iFile{ name: 'main.ts', src: src },
	]
	diags_st := p20i_check(files, opts, .single_threaded, 1)
	diags_fast := p20i_check(files, opts, .fast, 4)
	assert diags_st.any(it.code == 2304 && it.message.contains('missingSymA')), '${diags_st}'
	assert diags_st.any(it.code == 2304 && it.message.contains('MissingTypeB')), '${diags_st}'
	assert !diags_st.any(it.code == 6133 || it.code == 6196), 'unexpected unused diag: ${diags_st}'
	assert diags_st.len == diags_fast.len, 'ST vs fast mismatch: ${diags_st} vs ${diags_fast}'
	for i in 0 .. diags_st.len {
		assert diags_st[i].code == diags_fast[i].code
		assert diags_st[i].message == diags_fast[i].message
	}
}

fn test_p20i_unused_seed_scratch_reuse_across_files() {
	// Exercises reusable scratch buffers across many sequential files (including files
	// with 0 locals, files with >32 aliases, files with private members, and a large file
	// followed by small files to verify clear() never leaks stale state across files).
	mut dep_lines := []string{}
	mut imp_names := []string{}
	mut use_lines := []string{}
	for i in 0 .. 40 {
		dep_lines << 'export const a${i} = ${i};'
		imp_names << 'a${i}'
		if i < 38 {
			use_lines << 'export const u${i} = a${i};'
		}
	}
	file_big := 'import { ${imp_names.join(', ')} } from "./dep";\n'
		+ use_lines.join('\n') + '\n'
		+ 'export class BigCls {\n'
		+ '	private pUsed = 1;\n'
		+ '	private pUnused = 2;\n'
		+ '	read(): number { return this.pUsed; }\n'
		+ '}\n'
		+ 'export function f(usedP: number, unusedP: number): number {\n'
		+ '	const localUnused = 1;\n'
		+ '	return usedP;\n'
		+ '}\n'
	file_empty := 'export const exportedOnly = 1;\n'
	file_small := '
export function g(a: number, b: number): number {
	const x = a;
	return x;
}
export type AliasUnused<T, U> = T;
export class SmallCls {
	private sUsed = 1;
	private sUnused = 2;
	get(): number { return this.sUsed; }
}
'
	// Script file (no module decls) and script file with namespace decl.
	file_script := 'var globalOnly = 1;\nfunction sf(sp: number): number { var sl = 2; return 0; }\n'
	file_ns := 'namespace NS { var nsUnused = 1; export var nsExp = 2; }\n'
	// Second file reusing same variable names as file_big to catch stale cand_map/sym_flags/seen.
	file_reuse := '
export function h(unusedP: number): number {
	const localUnused = 99;
	return localUnused;
}
export class BigCls2 {
	private pUnused = 1;
	read(): number { return this.pUnused; }
}
'
	opts := tsmod.CompilerOptions{
		strict:               .ts_true
		no_lib:               .ts_true
		no_unused_locals:     .ts_true
		no_unused_parameters: .ts_true
	}
	files := [
		P20iFile{ name: 'dep.ts', src: dep_lines.join('\n') + '\n' },
		P20iFile{ name: 'big.ts', src: file_big },
		P20iFile{ name: 'empty.ts', src: file_empty },
		P20iFile{ name: 'small.ts', src: file_small },
		P20iFile{ name: 'script.ts', src: file_script },
		P20iFile{ name: 'ns.ts', src: file_ns },
		P20iFile{ name: 'reuse.ts', src: file_reuse },
	]
	diags_st := p20i_check(files, opts, .single_threaded, 1)
	diags_fast := p20i_check(files, opts, .fast, 4)
	for label, diags in {
		'ST':   diags_st
		'fast': diags_fast
	} {
		// big.ts
		assert diags.any(it.code == 6133 && it.message.contains("'a38'")), '${label}: ${diags}'
		assert diags.any(it.code == 6133 && it.message.contains("'a39'")), '${label}: ${diags}'
		assert !diags.any(it.message.contains("'a0'")) && !diags.any(it.message.contains("'a37'")), '${label}: ${diags}'
		assert diags.any(it.code == 6133 && it.message.contains("'pUnused'")), '${label}: ${diags}'
		assert !diags.any(it.message.contains("'pUsed'")), '${label}: ${diags}'
		assert diags.filter(it.code == 6133 && it.message.contains("'unusedP'")).len == 2, '${label}: ${diags}'
		assert diags.filter(it.code == 6133 && it.message.contains("'localUnused'")).len == 1, '${label}: ${diags}'
		// small.ts
		assert diags.any(it.code == 6133 && it.message.contains("'b'")), '${label}: ${diags}'
		assert diags.any(it.code == 6196 && it.message.contains("'U'")), '${label}: ${diags}'
		assert diags.any(it.code == 6133 && it.message.contains("'sUnused'")), '${label}: ${diags}'
		assert !diags.any(it.message.contains("'sUsed'")), '${label}: ${diags}'
		// script.ts & ns.ts
		assert !diags.any(it.message.contains("'globalOnly'")), '${label}: ${diags}'
		assert diags.any(it.code == 6133 && it.message.contains("'sp'")), '${label}: ${diags}'
		assert diags.any(it.code == 6133 && it.message.contains("'sl'")), '${label}: ${diags}'
		assert diags.any(it.code == 6133 && it.message.contains("'nsUnused'")), '${label}: ${diags}'
		assert !diags.any(it.message.contains("'nsExp'")), '${label}: ${diags}'
		// reuse.ts: localUnused and BigCls2.pUnused ARE used (only BigCls.pUnused should be reported).
		assert diags.filter(it.code == 6133 && it.message.contains("'pUnused'")).len == 1, '${label}: ${diags}'
		assert !diags.any(it.message.contains("'exportedOnly'")), '${label}: ${diags}'
	}
	assert diags_st.len == diags_fast.len, 'ST vs fast count mismatch: ${diags_st.len} vs ${diags_fast.len}'
}

fn test_p20i_tr_1to3_and_noinfer_instantiation_parity() {
	src := '
interface Wrap1<A> { a: A; }
interface Wrap2<A, B> { a: A; b: B; }
interface Wrap3<A, B, C> { a: A; b: B; c: C; }
type NoInf<T> = T & { __brand?: never };
type Pair<X, Y> = Wrap2<X, Wrap1<Y>>;
export function mk1<T>(x: T): Wrap1<T> { return { a: x }; }
export function mk2<T, U>(x: T, y: U): Wrap2<T, U> { return { a: x, b: y }; }
export function mk3<T, U, V>(x: T, y: U, z: V): Wrap3<T, U, V> { return { a: x, b: y, c: z }; }
export function mkDisjoint<T>(x: Wrap3<number, string, boolean>, y: T): [Wrap3<number, string, boolean>, T] {
	return [x, y];
}
export function useAll(): number {
	const w1 = mk1("hi");
	const w2 = mk2(1, true);
	const w3 = mk3(1, "a", false);
	const p: Pair<number, string> = { a: 1, b: { a: "ok" } };
	const d = mkDisjoint({ a: 1, b: "x", c: true }, 9);
	const ni: NoInf<number> = 5;
	return w1.a.length + w2.a + w3.a + p.a + d[0].a + d[1] + ni;
}
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	files := [P20iFile{ name: 'inst.ts', src: src }]
	diags_st := p20i_check(files, opts, .single_threaded, 1)
	diags_fast := p20i_check(files, opts, .fast, 4)
	assert diags_st.len == 0, 'ST unexpected diags: ${diags_st}'
	assert diags_fast.len == 0, 'fast unexpected diags: ${diags_fast}'
}
