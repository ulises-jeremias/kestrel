module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct Pr0SemExprFile {
	name string
	src  string
}

fn pr0_expr_check_files(files []Pr0SemExprFile, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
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

fn pr0_expr_has_code(diags []diag.Diagnostic, code u32) bool {
	return diags.any(it.code == code)
}

fn pr0_expr_count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_bigint_literal_target_ts2737_and_es2020_ok() {
	src := '
const a = 0n;
const b = 123n as const;
declare const c = 1n;
'
	mut opts_es2015 := tsmod.CompilerOptions{
		target: .es2015
		strict: .ts_true
	}
	res_old := pr0_expr_check_files([Pr0SemExprFile{
		name: 'main.ts'
		src:  src
	}], opts_es2015)
	assert pr0_expr_count_code(res_old.diagnostics, 2737) == 2

	mut opts_es2020 := tsmod.CompilerOptions{
		target: .es2020
		strict: .ts_true
	}
	res_new := pr0_expr_check_files([Pr0SemExprFile{
		name: 'main.ts'
		src:  src
	}], opts_es2020)
	assert pr0_expr_count_code(res_new.diagnostics, 2737) == 0
}

fn test_bigint_primitive_object_fallback_and_ts2550_lib_suggestion() {
	lib_es2015 := '
interface Object {
	toString(): string;
	toLocaleString(): string;
	valueOf(): Object;
}
interface DataView {
	getInt32(byteOffset: number): number;
}
declare var DataView: {
	new(buffer: any): DataView;
};
interface Array<T> {
	push(...items: T[]): number;
}
'
	main_src := '
declare let b: bigint;
const s1: string = b.toString();
const s2: string = b.toLocaleString();
const o1: Object = b.valueOf();
const badArg = b.valueOf(1);
declare const dv: DataView;
dv.setBigInt64(0, 0n);
dv.missingProp();
declare const arr: number[];
arr.at(0);
'
	opts := tsmod.CompilerOptions{
		target: .es2015
		strict: .ts_true
	}
	res := pr0_expr_check_files([
		Pr0SemExprFile{
			name: 'lib.es2015.d.ts'
			src:  lib_es2015
		},
		Pr0SemExprFile{
			name: 'main.ts'
			src:  main_src
		},
	], opts)
	assert !pr0_expr_has_code(res.diagnostics, 2339) || pr0_expr_count_code(res.diagnostics,
		2339) == 1
	assert pr0_expr_has_code(res.diagnostics, 2554)
	assert pr0_expr_count_code(res.diagnostics, 2550) == 2
	assert res.diagnostics.any(it.code == 2550 && it.message.contains("to 'es2020' or later"))
	assert res.diagnostics.any(it.code == 2550 && it.message.contains("to 'es2022' or later"))
}

fn test_class_circularity_ts2506_preserves_members_and_ts2507() {
	src := '
class Direct extends Direct {
	static value = 1;
	value = 2;
}
const sv: number = Direct.value;
const iv: number = new Direct().value;

class S18<T> extends S18<T[]> {}
const missing = new S18().blah;

interface RecIface extends RecIface {}

declare function makeNum(x: number): number;
class BadBase extends makeNum("nope") {}

class ExtNull extends null {
	constructor() {
		super();
	}
}
'
	opts := tsmod.CompilerOptions{
		target: .es2015
		strict: .ts_true
	}
	res := pr0_expr_check_files([Pr0SemExprFile{
		name: 'circ.ts'
		src:  src
	}], opts)
	assert pr0_expr_count_code(res.diagnostics, 2506) == 2
	assert pr0_expr_count_code(res.diagnostics, 2310) == 1
	assert !pr0_expr_has_code(res.diagnostics, 2351)
	assert pr0_expr_count_code(res.diagnostics, 2339) == 1
	assert pr0_expr_count_code(res.diagnostics, 2507) == 1
	assert pr0_expr_count_code(res.diagnostics, 17005) == 1
}

fn test_uninstantiated_namespace_value_ts2708() {
	src := '
namespace EmptyNs {}
const a = EmptyNs;
namespace Outer {
	export class Pepper {}
	export namespace Basil {}
	export const bad = Basil.Pepper;
}
'
	opts := tsmod.CompilerOptions{
		target: .es2015
		strict: .ts_true
	}
	res := pr0_expr_check_files([Pr0SemExprFile{
		name: 'ns.ts'
		src:  src
	}], opts)
	assert pr0_expr_count_code(res.diagnostics, 2708) == 2
	assert !pr0_expr_has_code(res.diagnostics, 2304)
}

fn test_array_spread_iterability_ts2488_and_custom_iterator_yield() {
	src := '
interface SymbolConstructor {
	readonly iterator: unique symbol;
}
declare var Symbol: SymbolConstructor;

class MissingNext {
	[Symbol.iterator]() {
		return this;
	}
}
class MissingSymIter {
	next() {
		return { value: 1, done: false };
	}
}
class GoodIter {
	next() {
		return { value: "hi", done: false };
	}
	[Symbol.iterator]() {
		return this;
	}
}

const bad1 = [...new MissingNext()];
const bad2 = [...new MissingSymIter()];
const good: number[] = [...new GoodIter()];
'
	opts := tsmod.CompilerOptions{
		target: .es2015
		strict: .ts_true
	}
	res := pr0_expr_check_files([Pr0SemExprFile{
		name: 'iter.ts'
		src:  src
	}], opts)
	assert pr0_expr_count_code(res.diagnostics, 2488) == 2
	assert pr0_expr_count_code(res.diagnostics, 2322) == 1
}
