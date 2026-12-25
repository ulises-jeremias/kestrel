module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W20FileSpec {
	name string
	text string
}

fn w20_check_files(specs []W20FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path:      sp.name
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
		mode:          mode
		checker_count: workers
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
	}
	for i in 0 .. sfs.len {
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res
}

fn w20_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		strict_null_checks:            .ts_true
		no_implicit_any:               .ts_true
		strict_function_types:         .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}
}

fn w20_check(text string) checker.CheckResult {
	return w20_check_files([
		W20FileSpec{
			name: 'w20.ts'
			text: text
		},
	], w20_strict_opts(), .single_threaded, 1)
}

fn test_wave20_generic_object_spread_intersection() {
	res := w20_check('
type LinkedNode<T> = T & {
	prev: LinkedNode<T> | null;
	next: LinkedNode<T> | null;
};
function wrapNode<T>(curr: T): LinkedNode<T> {
	const node: LinkedNode<T> = { ...curr, prev: null, next: null };
	return node;
}
')
	assert res.diagnostics.len == 0
}

fn test_wave20_union_target_naked_tp_fallback_and_literal_ctx() {
	res := w20_check("
interface MyEvents {
	ready: [];
	add: [file: string, count: number];
}
type Key<K, T> = K | keyof T;
type Listener<K, T> = K extends keyof T
	? T[K] extends unknown[]
		? (...args: T[K]) => void
		: never
	: never;
declare class Emitter<T> {
	once<K>(eventName: Key<K, T>, listener: Listener<K, T>): this;
}
declare const ee: Emitter<MyEvents>;
ee.once('ready', () => {});
ee.once('add', (file, count) => {
	const u: string = file.toUpperCase();
	const n: number = count + 1;
	void u;
	void n;
});
")
	assert res.diagnostics.len == 0
}

fn test_wave20_callback_pass2_suppression_with_initial_value() {
	res := w20_check('
interface Promise<T> {
	then<R>(onfulfilled?: (value: T) => R): Promise<R>;
}
declare function useAsyncMemo<T>(fn: () => Promise<T>, deps: number[], initialValue: T): T;
declare function fetchText(): Promise<string>;
function demo(flag: boolean): string | undefined {
	return useAsyncMemo(async () => {
		if (!flag) return undefined;
		const text = await fetchText();
		return text;
	}, [1], undefined);
}
void demo;
')
	assert res.diagnostics.len == 0
}

fn test_wave20_nested_tuple_inference_from_constraint_and_get_accessor() {
	res := w20_check("
interface Array<T> {
	readonly length: number;
	filter(predicate: (value: T) => boolean): T[];
	[n: number]: T;
}
interface ReadonlyArray<T> {
	readonly length: number;
	[n: number]: T;
}
declare function eachCase<T extends any[] | [any]>(
	cases: ReadonlyArray<T>
): (name: string, fn: (...args: T) => void) => void;

eachCase([
	['a.ts', 'text'],
	['b.ts', null],
])('case %s', (path, kind) => {
	const p: string = path;
	const k: string | null = kind;
	void p;
	void k;
});

function pickOverload(x: string): string[];
function pickOverload(x: number): number[];
function pickOverload(x: string | number): (string | number)[] {
	return [];
}

class Holder {
	private _items: string[] = [];
	get items() {
		return this._items;
	}
	get fn() {
		return pickOverload;
	}
}
const h = new Holder();
const arr: string[] = h.items;
const filtered: string[] = h.fn('hi').filter(s => s.length > 0);
void arr;
void filtered;
")
	assert res.diagnostics.len == 0
}

fn test_wave20_dynamic_import_type() {
	res := w20_check_files([
		W20FileSpec{
			name: 'mod.ts'
			text: 'export const answer = 42; export default function greet(x: string): number { return x.length; }'
		},
		W20FileSpec{
			name: 'main.ts'
			text: "
interface Promise<T> {
	then<R>(onfulfilled?: (value: T) => R): Promise<R>;
}
const p = import('./mod').then(m => m.default('hi'));
const p2: Promise<number> = p;
void p2;
"
		},
	], w20_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0
}

fn test_wave20_flow_skip_index_with_loops_and_branches() {
	res := w20_check('
function process(items: (string | null)[], flag: boolean): number {
	let total = 0;
	for (let i = 0; i < 4; i++) {
		let cur: string | number | null = flag ? "abc" : 10;
		if (typeof cur === "string") {
			total += cur.length;
		} else if (cur !== null) {
			total += cur;
		}
		if (flag) {
			cur = 5;
		} else {
			cur = 6;
		}
		total += cur;
	}
	return total;
}
void process;
')
	assert res.diagnostics.len == 0
}
