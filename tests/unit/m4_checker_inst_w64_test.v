module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W64InstFile {
	name string
	src  string
}

fn w64_inst_check_files(files []W64InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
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
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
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
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w64_resolving_symbols_cyclic_heritage_does_not_poison_param_list() {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		no_lib:                .ts_true
		no_emit:               .ts_true
		skip_lib_check:        .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
	}
	nav_dts := '
export interface RootNavigator {}
export type ParamListForTyped<T> = T extends { readonly params: infer P } ? P : {};
export type ParamListForStatic<T> = T extends { readonly config: infer C } ? C : {};
export type ParamListForRoot<T> = string extends keyof ParamListForTyped<T>
	? ParamListForStatic<T>
	: ParamListForTyped<T>;
export interface RootParamList extends ParamListForRoot<RootNavigator> {}
export interface Nav<P> {
	dispatch(cb: (state: { routes: Array<keyof P & string> }) => void): void;
}
export function useNav<T = Nav<RootParamList>>(): T;
'
	stack_ts := '
import { useNav } from "./nav";
function makeRoot(cfg: { screens: { Home: number; Settings: string } }) {
	return { config: { Home: undefined as undefined, Settings: { id: "s" } }, cfg };
}
function layout() {
	const nav = useNav();
	return nav;
}
export const RootStack = makeRoot({ screens: { Home: 1, Settings: "ok" } });
const _layoutRef = layout();
export type RootStackType = typeof RootStack;
'
	aug_ts := '
import type { RootStackType } from "./stack";
declare module "./nav" {
	interface RootNavigator extends RootStackType {}
}
'
	consumer_a := '
import { useNav } from "./nav";
const n = useNav();
n.dispatch((state) => {
	const _r: string[] = state.routes;
});
'
	consumer_b := '
import { useNav, type RootParamList } from "./nav";
export const pCheck: keyof RootParamList = "Home";
const n2 = useNav();
n2.dispatch((state) => {
	const _r: string[] = state.routes;
});
'
	files := [
		W64InstFile{
			name: 'nav.d.ts'
			src:  nav_dts
		},
		W64InstFile{
			name: 'stack.ts'
			src:  stack_ts
		},
		W64InstFile{
			name: 'aug.ts'
			src:  aug_ts
		},
		W64InstFile{
			name: 'consumer_a.ts'
			src:  consumer_a
		},
		W64InstFile{
			name: 'consumer_b.ts'
			src:  consumer_b
		},
	]
	base := w64_inst_check_files(files, opts, .fast, 1)
	for _ in 0 .. 8 {
		res := w64_inst_check_files(files, opts, .fast, 4)
		assert res.diagnostics.len == base.diagnostics.len
		assert res.stats.types < 10000
	}
}

fn test_w64_indexed_access_and_object_prop_fast_paths() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		no_lib:             .ts_true
		no_emit:            .ts_true
		skip_lib_check:     .ts_true
		strict_null_checks: .ts_true
	}
	src := '
type Obj = { readonly a: number; b?: string };
type PickedA<T extends Obj> = T["a"];
type PickedB = Obj["b"];
type TupleNoRest = [number, string, boolean];
type TupleWithRest = [number, ...string[]];
type ElemNoRest = TupleNoRest[1];
type ElemWithRest = TupleWithRest[0];
type UnionAcc = ({ k: "x"; v: 1 } | { k: "y"; v: 2 })["v"];

export function checkVals(
	a: PickedA<Obj>,
	b: PickedB,
	e1: ElemNoRest,
	e2: ElemWithRest,
	u: UnionAcc,
	box: { count: number; nested: { flag: boolean } }
) {
	const okA: number = a;
	const okB: string | undefined = b;
	const okE1: string = e1;
	const okE2: number | string = e2;
	const okU: 1 | 2 = u;
	const okCnt: number = box.count;
	const okFlag: boolean = box.nested.flag;
	return [okA, okB, okE1, okE2, okU, okCnt, okFlag];
}
'
	res := w64_inst_check_files([W64InstFile{
		name: 'test.ts'
		src:  src
	}], opts, .fast, 2)
	assert res.diagnostics.len == 0
}

fn test_w64_mutual_cyclic_alias_outside_resolving_members_bounded() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		no_lib:             .ts_true
		no_emit:            .ts_true
		skip_lib_check:     .ts_true
		strict_null_checks: .ts_true
	}
	nav_dts := '
export interface NavBag<P> {
	readonly params: P;
	readonly parent?: NavBag<{ nested: P }>;
}
export type StaticScreens<B> = {
	readonly [K: string]: StaticNav<B> | { screen: B };
};
export type StaticConfigInternal<B> = {
	readonly screens: StaticScreens<B>;
};
export type StaticConfig<B> = StaticConfigInternal<{ bag: B }>;
export type StaticNav<B> = {
	readonly config: StaticConfig<B>;
};
export declare function createNav<B>(cfg: StaticConfig<B>): StaticNav<B>;
'
	app_ts := '
import { createNav, type NavBag } from "./nav";
export const appNav = createNav<NavBag<{ id: string }>>({
	screens: {
		Main: {
			screen: {
				bag: {
					params: { id: "1" },
				},
			},
		},
	},
});
'
	files := [
		W64InstFile{
			name: 'nav.d.ts'
			src:  nav_dts
		},
		W64InstFile{
			name: 'app.ts'
			src:  app_ts
		},
	]
	for _ in 0 .. 4 {
		res := w64_inst_check_files(files, opts, .fast, 4)
		for d in res.diagnostics {
			assert d.code != 2589
		}
		assert res.stats.types < 20000
	}
}
