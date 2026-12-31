module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p16o_run_with_libs(file_name string, src string, opts tsmod.CompilerOptions, mode_single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p16o_${os.getpid()}_${mode_single}_${file_name}')
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	entry := os.join_path(tmp, file_name)
	os.write_file(entry, src) or { panic(err) }
	mut o := opts
	if mode_single {
		o.single_threaded = .ts_true
	}
	osfs := fs.new_os_fs_with_case(true)
	lib_dir := os.join_path(os.getwd(), 'lib')
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  [entry]
		options:     o
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
	})
	diags := prog.check_and_emit(true)
	prog.free()
	return diags
}

fn p16o_flatten_chain(d &diag.Diagnostic) []string {
	mut out := []string{}
	mut cur := unsafe { d.message_chain }
	for cur.len > 0 {
		out << 'TS${cur[0].code}: ${cur[0].message}'
		cur = unsafe { cur[0].message_chain }
	}
	return out
}

fn test_p16o_typeref_recursion_erased_overload_and_predicate_chain() {
	src := '
interface A<T> {
    slice(): B<T>;
    every<S extends T>(predicate: (value: T) => value is S): this is A<S>;
    flatMap<U>(callback: (value: T) => U | readonly U[] | A<U>): U[];
}
interface B<T> extends A<T> {}
const a: A<0> = [];
const b: B<0> = [];
'
	opts := tsmod.CompilerOptions{
		target:                 .esnext
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	for mode_single in [true, false] {
		label := if mode_single { 'ST' } else { 'default' }
		diags := p16o_run_with_libs('tr.ts', src, opts, mode_single)
		assert diags.len == 2, '${label}: expected 2 TS2322 diagnostics, got ${diags.len}: ${diags}'
		for d in diags {
			assert d.code == 2322, '${label}: expected TS2322, got TS${d.code}'
			chain := p16o_flatten_chain(&d)
			joined := chain.join('\n')
			assert !joined.contains('TS2849'), '${label}: unexpected TS2849 in chain:\n${joined}'
			assert joined.contains("TS1226: Type predicate 'this is any[]' is not assignable to 'this is A<any>'"), '${label}: expected TS1226 predicate frame in chain:\n${joined}'
			assert joined.contains("TS2322: Type 'any[]' is not assignable to type 'A<any>'"), '${label}: expected any[] -> A<any> frame in chain:\n${joined}'
			assert joined.contains("TS2322: Type 'A<U> | U' is not assignable to type 'U'"), '${label}: expected A<U> | U -> U frame in chain:\n${joined}'
		}
	}
}

fn test_p16o_bivariant_param_error_order_avoids_ts2849() {
	src := '
interface Src {
    f(cb: (a: string, b: number, c: boolean) => number): void;
}
interface Tgt {
    f(cb: (a: string) => string): void;
}
declare const s: Src;
const t: Tgt = s;
'
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		no_lib:                 .ts_true
		skip_default_lib_check: .ts_true
	}
	diags := p16o_run_with_libs('biv.ts', src, opts, true)
	assert diags.len == 1, 'expected 1 diagnostic, got ${diags.len}: ${diags}'
	chain := p16o_flatten_chain(&diags[0])
	joined := chain.join('\n')
	assert !joined.contains('TS2849'), 'unexpected TS2849 in bivariant callback error chain:\n${joined}'
	assert joined.contains("Type 'string' is not assignable to type 'number'")
		|| joined.contains("Type 'number' is not assignable to type 'string'"), 'expected return type mismatch:\n${joined}'
}

fn test_p16o_discriminated_boolean_split_iterator_result() {
	src := '
interface IteratorYieldResult<TYield> {
    done?: false;
    value: TYield;
}
interface IteratorReturnResult<TReturn> {
    done: true;
    value: TReturn;
}
type IteratorResult<T, TReturn = any> = IteratorYieldResult<T> | IteratorReturnResult<TReturn>;
interface Iter<T, TReturn = undefined> {
    next(): IteratorResult<T, TReturn>;
}
declare function from<T>(value: Iter<T, unknown>): T;
declare const b: boolean;
const ok = from({
    next() {
        return { done: b, value: "a string" };
    }
});
declare const badObj: { done: boolean; value: number };
const bad: IteratorResult<number, undefined> = badObj;
'
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		strict_null_checks:     .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		no_lib:                 .ts_true
		skip_default_lib_check: .ts_true
	}
	diags := p16o_run_with_libs('disc.ts', src, opts, true)
	assert diags.filter(it.code == 2322).len == 1, 'expected exactly 1 TS2322 on bad, got ${diags}'
	assert !diags.any(it.code == 2345 || it.code == 2769), 'unexpected call error: ${diags}'
}

fn test_p16o_predicate_required_and_mismatch_frames() {
	src := '
interface GuardTarget {
    check(x: unknown): x is string;
}
declare const nonPred: { check(x: unknown): boolean };
const a: GuardTarget = nonPred;
declare const wrongPred: { check(x: unknown): x is number };
const b: GuardTarget = wrongPred;
'
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		no_lib:                 .ts_true
		skip_default_lib_check: .ts_true
	}
	diags := p16o_run_with_libs('pred.ts', src, opts, true)
	assert diags.len == 2, 'expected 2 diagnostics, got ${diags.len}: ${diags}'
	c0 := p16o_flatten_chain(&diags[0]).join('\n')
	c1 := p16o_flatten_chain(&diags[1]).join('\n')
	assert c0.contains('TS1224'), 'expected TS1224 when assigning boolean return to type predicate:\n${c0}'
	assert c1.contains("TS1226: Type predicate 'x is number' is not assignable to 'x is string'"), 'expected TS1226 predicate mismatch:\n${c1}'
}
