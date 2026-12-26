module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W41TestFile {
	name string
	src  string
}

fn w41_check_files(files []W41TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
				''
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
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
	unsafe {
		bfs.free()
		sfs.free()
	}
	atoms.free()
	return res
}

fn test_w41_use_navigation_cycle_order() {
	types_dts := '
type Pick<T, K extends keyof T> = { [P in K]: T[P] };
type Exclude<T, U> = T extends U ? never : T;
type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;
type Record<K extends keyof any, T> = { [P in K]: T };
export interface RootNavigator {}
export interface NavProp<P> {
	goBack(): void;
	navigate(name: keyof P): void;
	getState(): { index: number };
}
declare global {
	namespace ReactNavigation {
		interface RootParamList extends ParamListForRootNavigator<RootNavigator> {}
	}
}
type ParamListForTypedNavigator<T> = T extends { screens: infer S } ? { [K in keyof S]: undefined } : {};
type ParamListForRootNavigator<T> = ParamListForTypedNavigator<T>;
export declare function createNativeStackNavigator<const Config extends { screens: Record<string, any> }>(cfg: Config): { screens: Config["screens"] };
export declare function useNavigation<T = Omit<NavProp<ReactNavigation.RootParamList>, "getState"> & { getState(): { index: number } | undefined }>(): T;
'
	screen_ts := '
import { useNavigation } from "./types";
export function BrowserPreviewRouteScreen() {
	const navigation = useNavigation();
	return navigation.goBack();
}
'
	stack_ts := '
import { createNativeStackNavigator } from "./types";
import { BrowserPreviewRouteScreen } from "./screen";
const RootStack = createNativeStackNavigator({
	screens: {
		BrowserPreview: BrowserPreviewRouteScreen,
	},
});
type RootStackType = typeof RootStack;
declare module "./types" {
	interface RootNavigator extends RootStackType {}
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		target:             .es2022
		strict_null_checks: .ts_true
	}
	// Order A: screen BEFORE stack
	res_a := w41_check_files([
		W41TestFile{ name: 'types.d.ts', src: types_dts },
		W41TestFile{ name: 'screen.ts', src: screen_ts },
		W41TestFile{ name: 'stack.ts', src: stack_ts },
	], opts, .single_threaded, 1)
	assert res_a.diagnostics.len == 0, 'Order A diags: ${res_a.diagnostics}'

	// Order B: stack BEFORE screen
	res_b := w41_check_files([
		W41TestFile{ name: 'types.d.ts', src: types_dts },
		W41TestFile{ name: 'stack.ts', src: stack_ts },
		W41TestFile{ name: 'screen.ts', src: screen_ts },
	], opts, .single_threaded, 1)
	assert res_b.diagnostics.len == 0, 'Order B diags: ${res_b.diagnostics}'

	// Multi-worker parallel (2 and 4 workers) and fast mode parity
	multi_files := [
		W41TestFile{ name: 'types.d.ts', src: types_dts },
		W41TestFile{ name: 'screen.ts', src: screen_ts },
		W41TestFile{ name: 'screen2.ts', src: 'import { useNavigation } from "./types"; export function S2() { const nav = useNavigation(); nav.goBack(); return nav.getState(); }' },
		W41TestFile{ name: 'screen3.ts', src: 'import { useNavigation } from "./types"; export function S3() { const nav = useNavigation(); nav.navigate("BrowserPreview"); }' },
		W41TestFile{ name: 'stack.ts', src: stack_ts },
	]
	for w in [2, 4] {
		res_p := w41_check_files(multi_files, opts, .parallel, w)
		assert res_p.diagnostics.len == 0, 'parallel(${w}) diags: ${res_p.diagnostics}'
	}
	res_f := w41_check_files(multi_files, opts, .fast, 4)
	assert res_f.diagnostics.len == 0, 'fast(4) diags: ${res_f.diagnostics}'
}

fn test_w41_mapped_and_conditional_hoisting_parity() {
	src := '
type Partial<T> = { [P in keyof T]?: T[P] };
type Pick<T, K extends keyof T> = { [P in K]: T[P] };
type Record<K extends keyof any, T> = { [P in K]: T };
type Exclude<T, U> = T extends U ? never : T;
type Extract<T, U> = T extends U ? T : never;
type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;

interface Box<T> { value: T; }
type Unbox<T> = T extends Box<infer U> ? U : never;

function testPrim<T>(x: Partial<T>) { return x; }
const pStr: string = testPrim<string>("ok");
const pNum: number = testPrim<number>(42);
const pObj: { a?: number; b?: string } = testPrim<{ a: number; b: string }>({ a: 1 });

type Rec = Record<"a" | "b" | "c", Box<number>>;
const r: Rec = { a: { value: 1 }, b: { value: 2 }, c: { value: 3 } };

type Ex = Exclude<"a" | "b" | "c" | undefined, undefined>;
const exOk: Ex = "b";
type Extr = Extract<"a" | "b" | 1 | 2, string>;
const extrOk: Extr = "a";
type Om = Omit<{ a: number; b: string; c: boolean }, "b">;
const omOk: Om = { a: 1, c: true };
const uOk: Unbox<Box<boolean> | Box<string>> = true;

void pStr;
void pNum;
void pObj;
void r;
void exOk;
void extrOk;
void omOk;
void uOk;

const badEx: Ex = "nope";
const badOm: Om = { a: 1, b: "extra", c: true };
void badEx;
void badOm;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		target:             .es2022
		strict_null_checks: .ts_true
	}
	for mode in [checker.CheckExecutionMode.single_threaded, .parallel, .fast] {
		workers := if mode == .single_threaded { 1 } else { 4 }
		res := w41_check_files([W41TestFile{ name: 'w41_hoist.ts', src: src }], opts, mode,
			workers)
		assert res.diagnostics.len == 2
		assert res.diagnostics[0].code == 2322
		assert res.diagnostics[1].code == 2353
	}
}
