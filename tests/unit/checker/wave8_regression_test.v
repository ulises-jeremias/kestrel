module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W8FileSpec {
	name string
	text string
}

fn w8_check_files_mode(specs []W8FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path: sp.name
		}, sp.text, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode: mode
		checker_count: workers
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn w8_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict: .ts_true
		no_emit: .ts_true
		skip_lib_check: .ts_true
	}
}

fn test_w8_noinfer_unwrap_and_relation() {
	src := '
type NoInfer<T> = [T][T extends any ? 0 : never];
interface State<K> { latestByKey: Record<string, K>; }
function update<K>(s: NoInfer<State<K>>, k: K): NoInfer<State<K>> {
	const cur = s.latestByKey;
	const ok: State<K> = s;
	void cur;
	return ok;
}
function invoke<K>(initial: State<K>, fn: (s: NoInfer<State<K>>) => State<K>): State<K> {
	return fn(initial);
}
const out = invoke({ latestByKey: { a: "x" } }, (s) => {
	const keys = s.latestByKey;
	void keys;
	return s;
});
void out;
void update;
'
	res := w8_check_files_mode([W8FileSpec{
		name: 'noinfer.ts'
		text: src
	}], w8_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map(it.message)}'
}

fn test_w8_record_symbol_index_and_pick_union() {
	src := '
type Record<K extends keyof any, T> = { [P in K]: T };
type Pick<T, K extends keyof T> = { [P in K]: T[P] };
type EventMap<T> = Record<keyof T, any[]> | [never];
type Key<K, T> = T extends [never] ? string | symbol : K | keyof T;
declare class Emitter<T extends EventMap<T> = [never]> {
	on<K>(ev: Key<K, T>, cb: (...args: any[]) => void): this;
}
type PlayMap = Record<string | symbol, any[]>;
declare const em: Emitter<PlayMap>;
em.on(Symbol("k"), () => {});

type Att = { type: "a"; mimeType: string; sizeBytes: number } | { type: "b"; mimeType: string; sizeBytes: number; extra: boolean };
type BaseAtt = Pick<Att, "type" | "mimeType" | "sizeBytes">;
const att: BaseAtt = { type: "a", mimeType: "image/png", sizeBytes: 12 };
void att;
'
	res := w8_check_files_mode([W8FileSpec{
		name: 'rec_pick.ts'
		text: src
	}], w8_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map(it.message)}'
}

fn test_w8_tagged_template_generics_and_switch_true() {
	src := '
interface TemplateStringsArray extends ReadonlyArray<string> {}
interface StyledTag {
	<P>(fn: (p: P) => string): (p: P) => string;
}
declare function styled(tag: string): (strings: TemplateStringsArray, ...vals: any[]) => void;
declare function styledGen(tag: string): <P>(strings: TemplateStringsArray, fn: (p: P) => string) => void;
styledGen("div")<{ count: number }>`width: \${(p) => String(p.count)}px;`;

interface MdxNode { kind: "mdx"; children: (MdxNode | { kind: "para"; text: string })[]; }
interface OtherNode { kind: "other"; }
function isMdx(n: unknown): n is MdxNode { return true; }
function isPara(n: unknown): n is { kind: "para"; text: string } { return true; }
function checkSwitch(node: MdxNode | OtherNode): string {
	switch (true) {
		case isMdx(node) && isPara(node.children[0]):
			return node.children[0].text;
		default:
			return "";
	}
}
void checkSwitch;
'
	res := w8_check_files_mode([W8FileSpec{
		name: 'tag_switch.ts'
		text: src
	}], w8_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map(it.message)}'
}

fn test_w8_as_const_dedup_const_array_param_and_obj_literal_infer() {
	src := '
type ExType = "rectangle" | "text" | "selection";
type Exclude<T, U> = T extends U ? never : T;
declare function createEl<T extends Exclude<ExType, "selection"> = "rectangle">(opts: {
	type?: T;
	text?: T extends "text" ? string : never;
}): { type: T };
const r = createEl({ type: "rectangle" });
const t = createEl({ type: "text", text: "hi" });

declare function withConstArr<const T extends Array<number>>(arr: T): T;
const c1 = withConstArr([1, 2]);
const base = { a: 1, b: 2 };
const dedup = { ...base, b: 3 } as const;
const bVal: 3 = dedup.b;
void r; void t; void c1; void bVal;
'
	res := w8_check_files_mode([W8FileSpec{
		name: 'const_obj.ts'
		text: src
	}], w8_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map(it.message)}'
}

fn test_w8_this_return_expando_nocheck_and_ts2564() {
	src := '
class Emitter {
	on!: (x: string) => this;
	constructor() {
		this.on = this.addListener;
	}
	addListener(x: string): this {
		return this._add();
	}
	private _add(): this {
		return this;
	}
}
function Table(x: number): number { return x; }
Table.Row = function(y: string): string { return y; };
const rowStr: string = Table.Row("ok");

class OptProp {
	maybe: string | undefined;
	inBranch: number;
	constructor(flag: boolean) {
		if (flag) {
			this.inBranch = 1;
		} else {
			this.inBranch = 2;
		}
	}
}
void Emitter; void rowStr; void OptProp;
'
	nocheck_src := '
// @ts-nocheck
const broken: number = "not a number";
'
	res := w8_check_files_mode([
		W8FileSpec{
			name: 'misc.ts'
			text: src
		},
		W8FileSpec{
			name: 'ignored.ts'
			text: nocheck_src
		},
	], w8_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diags: ${res.diagnostics.map(it.message)}'
}

fn test_w8_module_augmentation_overload_and_reexport_alias() {
	base_dts := '
export interface Store { base(): void; }
export interface Def { [k: string]: any; }
export function createStore(d: Def): Store;
'
	aug_dts := '
import type { Store, Def } from "./base";
declare module "./base" {
	function createStore<T extends Def>(d: T): Store & T;
}
'
	chunk_dts := '
interface Callable {
	<E>(name: string, fn: () => void): void;
}
type Chain<T, F extends (...args: any) => any> = F & { [K in keyof T]: Chain<T, F> };
type TestAPI<EC = {}> = Chain<{ skip: true }, Callable> & { ec: EC };
export type { TestAPI as J };
'
	barrel_dts := '
import { J as TestAPI } from "./chunk";
export { TestAPI };
'
	consumer_ts := '
import { createStore } from "./base";
import type * as V from "./barrel";
interface Methods<EC = {}> extends V.TestAPI<EC> {
	effect(name: string): void;
}
declare const it: Methods;
it("works", () => {});
const s = createStore({ loadInitialData() { return 42; } });
const n: number = s.loadInitialData();
void n;
'
	specs := [
		W8FileSpec{
			name: '/proj/base.d.ts'
			text: base_dts
		},
		W8FileSpec{
			name: '/proj/aug.d.ts'
			text: aug_dts
		},
		W8FileSpec{
			name: '/proj/chunk.d.ts'
			text: chunk_dts
		},
		W8FileSpec{
			name: '/proj/barrel.d.ts'
			text: barrel_dts
		},
		W8FileSpec{
			name: '/proj/consumer.ts'
			text: consumer_ts
		},
	]
	r1 := w8_check_files_mode(specs, w8_strict_opts(), .single_threaded, 1)
	assert r1.diagnostics.len == 0, 'unexpected 1T diags: ${r1.diagnostics.map(it.message)}'
	rd := w8_check_files_mode(specs, w8_strict_opts(), .parallel, 4)
	assert rd.diagnostics.len == 0, 'unexpected default diags: ${rd.diagnostics.map(it.message)}'
	rf := w8_check_files_mode(specs, w8_strict_opts(), .fast, 4)
	assert rf.diagnostics.len == 0, 'unexpected fast diags: ${rf.diagnostics.map(it.message)}'
}
