module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P17eFile {
	name string
	src  string
}

fn p17e_check(files []P17eFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) []diag.Diagnostic {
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

fn test_p17e_cache_constants_and_st_gate() {
	assert checker.res_sym_l2_slots == 32768
	assert checker.res_sym_l2_mask == u64(32767)

	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	mut env := checker.build_program_env([]&ast.SourceFileData{}, []&binder.BoundFile{}, opts,
		map[u64]mem.FileId{})
	defer {
		env.free()
	}
	mut store := checker.new_type_store(true, atoms)
	defer {
		store.free()
	}
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(true)
	}
	defer {
		for i in 0 .. 5 {
			rels[i].free()
		}
	}
	mut sym_cache := checker.new_shared_symbol_cache(16)
	defer {
		sym_cache.free()
	}
	mut c_fast := checker.new_checker(env, store, rels, sym_cache, .fast, false, 0, unsafe { nil })
	assert !isnil(c_fast.res_sym_l1)
	assert c_fast.res_sym_l1_mask == u64(2047)
	k := (u64(1) << 32) | (u64(7) << 4)
	c_fast.res_sym_l1_put(k, 123)
	assert (c_fast.res_sym_l1_get(k) or { u32(0) }) == 123
	c_fast.free()
	assert isnil(c_fast.res_sym_l1)

	mut c_st := checker.new_checker(env, unsafe { nil }, [5]checker.RelationCache{}, unsafe { nil },
		.single_threaded, true, 0, unsafe { nil })
	assert isnil(c_st.res_sym_l1)
	assert c_st.res_sym_l1_mask == u64(0)
	c_st.free()
	assert isnil(c_st.res_sym_l1)
}

fn test_p17e_unused_locals_params_imports_aliases_and_shadowing() {
	files := [
		P17eFile{
			name: 'globals.d.ts'
			src:  'declare var GlobalEvent: { new(): object };\n'
		},
		P17eFile{
			name: 'dep.ts'
			src:  'export const A = 1;\nexport const B = 2;\nexport const C = 3;\nexport const D1 = 4;\nexport const D2 = 5;\nexport interface UsedType { v: number; }\nexport interface UnusedType { w: string; }\n'
		},
		P17eFile{
			name: 'main.ts'
			src:  '
import { A, B } from "./dep";
import { C as UnusedC } from "./dep";
import { D1, D2 } from "./dep";
import type { UsedType, UnusedType } from "./dep";

const unusedLocal = 1;
const usedLocal = A;
const usedViaExport = 42;
export { usedViaExport };
export { B as ReexportedB };

export const usedViaAlias = (() => {
    const target = 99;
    return target;
})();

export function sameNameScopes(x: number): number {
    return x + usedLocal;
}
export function sameNameUnused(x: number): number {
    return 0;
}
export function ignoredParams(this: void, _ignored: number, used: UsedType): number {
    return used.v;
}
export function allUnusedMulti(): void {
    const m1 = 1, m2 = 2;
    const { k1, k2 } = { k1: 1, k2: 2 };
    const { omitted, ...rest } = { omitted: 1, keep: 2 };
    void rest;
    return;
}
export function unusedTypeParams<T, U>(): number {
    return 0;
}
export function oneUnusedTypeParam<T, U>(x: T): T {
    return x;
}
export function unusedLocalTypes(): number {
    type LocalUnused = number;
    type LocalUsed = string;
    interface UnusedIface { a: number; }
    class UnusedClass {}
    const s: LocalUsed = "ok";
    return s.length;
}
export type InferAlias<T> = T extends Array<infer Item> ? number : T;
export function valueVsTypeShadow(): number {
    const val = 10;
    {
        type val = string;
        return val + 1;
    }
}
type GlobalEvent = { kind: string };
export interface SubEvent extends GlobalEvent {
    extra: number;
}
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:               .ts_true
		no_lib:               .ts_true
		no_unused_locals:     .ts_true
		no_unused_parameters: .ts_true
	}
	diags_st := p17e_check(files, opts, .single_threaded, 1)
	diags_fast := p17e_check(files, opts, .fast, 4)
	for label, diags in {
		'ST':   diags_st
		'fast': diags_fast
	} {
		unused_codes := [u32(6133), 6192, 6196, 6198, 6199, 6205]
		u := diags.filter(it.code in unused_codes)
		assert u.any(it.code == 6133 && it.message.contains("'UnusedC'")), '${label}: expected TS6133 for single UnusedC import: ${u}'
		assert u.any(it.code == 6192), '${label}: expected TS6192 for all-unused D1, D2 import decl: ${u}'
		assert u.any(it.code == 6133 && it.message.contains("'unusedLocal'")), '${label}: missing unusedLocal: ${u}'
		assert !u.any(it.message.contains("'usedLocal'")), '${label}: false positive usedLocal: ${u}'
		assert !u.any(it.message.contains("'usedViaExport'")), '${label}: false positive usedViaExport: ${u}'
		assert !u.any(it.message.contains("'ReexportedB'")) && !u.any(it.message.contains("'B'")), '${label}: false positive B: ${u}'
		assert !u.any(it.message.contains("'target'")), '${label}: false positive target: ${u}'
		assert u.any(it.code == 6133 && it.message.contains("'x'")), '${label}: missing unused param x: ${u}'
		assert u.filter(it.code == 6133 && it.message.contains("'x'")).len == 1, '${label}: expected exactly 1 unused x: ${u}'
		assert !u.any(it.message.contains("'_ignored'")) && !u.any(it.message.contains("'this'")), '${label}: false positive ignored/this param: ${u}'
		assert u.any(it.code == 6199), '${label}: missing TS6199 for m1, m2: ${u}'
		assert u.any(it.code == 6198), '${label}: missing TS6198 for k1, k2: ${u}'
		assert !u.any(it.message.contains("'omitted'")), '${label}: rest-omitted property should be ignored: ${u}'
		assert u.any(it.code == 6205), '${label}: missing TS6205 for <T, U>: ${u}'
		assert u.any(it.code == 6196 && it.message.contains("'U'")), '${label}: missing TS6196 for U: ${u}'
		assert u.any(it.code == 6196 && it.message.contains("'LocalUnused'")), '${label}: missing LocalUnused: ${u}'
		assert !u.any(it.message.contains("'LocalUsed'")), '${label}: false positive LocalUsed: ${u}'
		assert u.any(it.code == 6196 && it.message.contains("'UnusedIface'")), '${label}: missing UnusedIface: ${u}'
		assert u.any(it.code == 6196 && it.message.contains("'UnusedClass'")), '${label}: missing UnusedClass: ${u}'
		assert u.any(it.code == 6133 && it.message.contains("'UnusedType'")), '${label}: missing UnusedType: ${u}'
		assert !u.any(it.message.contains("'UsedType'")), '${label}: false positive UsedType: ${u}'
		assert u.any(it.code == 6196 && it.message.contains("'Item'")), '${label}: missing unused infer Item: ${u}'
		assert !u.any(it.code == 6133 && it.message.contains("'val'")), '${label}: valueVsTypeShadow should mark const val used: ${u}'
		assert u.any(it.code == 6196 && it.message.contains("'val'")), '${label}: valueVsTypeShadow should keep type val unused: ${u}'
		assert !u.any(it.message.contains("'GlobalEvent'")), '${label}: interface extends should mark local type GlobalEvent used: ${u}'
	}
	assert diags_st.len == diags_fast.len, 'ST vs fast diag count mismatch: ${diags_st} vs ${diags_fast}'
}

fn test_p17e_private_members_and_locals_only_mode() {
	src := '
export class Widget {
    private usedField = 1;
    private unusedField = 2;
    #usedHash = 3;
    #unusedHash = 4;
    private get prop(): number { return 5; }
    private set prop(v: number) { void v; }
    private get unusedProp(): number { return 6; }
    private set unusedProp(v: number) { void v; }
    constructor(private usedCtor: number, private unusedCtor: number) {}
    read(other: Widget): number {
        return this.usedField + this.#usedHash + this.prop + this.usedCtor + other.usedField;
    }
}
export function fnWithTypeNoise(x: { a: number; b: string } | Array<number>, unusedParam: number): number {
    const unusedLoc = 1;
    type IgnoredWhenParamsOff<Z> = Z;
    void unusedLoc;
    return x instanceof Array ? x.length : x.a;
}
'
	opts_locals := tsmod.CompilerOptions{
		strict:           .ts_true
		no_lib:           .ts_true
		no_unused_locals: .ts_true
	}
	diags_l_st := p17e_check([P17eFile{ name: 'w.ts', src: src }], opts_locals, .single_threaded,
		1)
	diags_l_fast := p17e_check([P17eFile{ name: 'w.ts', src: src }], opts_locals, .fast, 4)
	for label, diags in {
		'ST':   diags_l_st
		'fast': diags_l_fast
	} {
		u := diags.filter(it.code in [u32(6133), 6196])
		assert u.any(it.code == 6133 && it.message.contains("'unusedField'")), '${label}: ${u}'
		assert u.any(it.code == 6133 && it.message.contains("'#unusedHash'")), '${label}: ${u}'
		assert u.any(it.code == 6133 && it.message.contains("'unusedProp'")), '${label}: ${u}'
		assert u.any(it.code == 6133 && it.message.contains("'unusedCtor'")), '${label}: ${u}'
		assert !u.any(it.message.contains("'usedField'")), '${label}: ${u}'
		assert !u.any(it.message.contains("'#usedHash'")), '${label}: ${u}'
		assert !u.any(it.message.contains("'usedCtor'")), '${label}: ${u}'
		assert !u.any(it.message.contains("'prop'")), '${label}: ${u}'
		assert !u.any(it.message.contains("'unusedParam'")), '${label}: params off should ignore unusedParam: ${u}'
		assert !u.any(it.message.contains("'Z'")), '${label}: params off should ignore unused type param Z: ${u}'
		assert u.any(it.code == 6196 && it.message.contains("'IgnoredWhenParamsOff'")), '${label}: ${u}'
	}

	opts_params := tsmod.CompilerOptions{
		strict:               .ts_true
		no_lib:               .ts_true
		no_unused_parameters: .ts_true
	}
	diags_p_st := p17e_check([P17eFile{ name: 'w.ts', src: src }], opts_params, .single_threaded,
		1)
	u_p := diags_p_st.filter(it.code in [u32(6133), 6196])
	assert u_p.any(it.code == 6133 && it.message.contains("'unusedParam'")), '${u_p}'
	assert !u_p.any(it.message.contains("'unusedField'")), 'params-only must not flag private fields: ${u_p}'
	assert !u_p.any(it.message.contains("'#unusedHash'")), 'params-only must not flag private hash: ${u_p}'
	assert !u_p.any(it.message.contains("'unusedCtor'")), 'params-only must not flag private ctor param: ${u_p}'
}
