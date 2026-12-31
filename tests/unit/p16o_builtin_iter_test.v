module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p16o_bi_run(files map[string]string, root_file string, opts tsmod.CompilerOptions, mode_single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p16o_bi_${os.getpid()}_${mode_single}_${os.file_name(root_file)}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut roots := []string{}
	for name, content in files {
		p := os.join_path(tmp, name)
		os.mkdir_all(os.dir(p)) or { panic(err) }
		os.write_file(p, content) or { panic(err) }
		roots << p
	}
	mut o := opts
	if mode_single {
		o.single_threaded = .ts_true
	}
	osfs := fs.new_os_fs_with_case(true)
	lib_dir := os.join_path(os.getwd(), 'lib')
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     o
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
	})
	diags := prog.check_and_emit(true)
	prog.free()
	return diags
}

fn p16o_bi_flatten_chain(d &diag.Diagnostic) []string {
	mut out := []string{}
	mut cur := unsafe { d.message_chain }
	for cur.len > 0 {
		out << 'TS${cur[0].code}: ${cur[0].message}'
		cur = unsafe { cur[0].message_chain }
	}
	return out
}

fn test_p16o_bi_builtin_iterator_from_and_single_overload_errors() {
	src := '
const iterator = Iterator.from([0, 1, 2]);
const iteratorFromBare = Iterator.from({
  next() {
    return {
      done: Math.random() < .5,
      value: "a string",
    };
  },
});
type FromParam = Parameters<typeof Iterator.from>[0];
const okParam: FromParam = { next: () => ({ done: false, value: 1 }) };
declare const g1: Generator<string, number, boolean>;
const iter1 = Iterator.from(g1);
declare const iter2: IteratorObject<string>;
const iter3 = iter2.flatMap(() => g1);
'
	opts := tsmod.CompilerOptions{
		target:                 .esnext
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	for mode_single in [true, false] {
		label := if mode_single { 'ST' } else { 'default' }
		diags := p16o_bi_run({
			'bi.ts': src
		}, 'bi.ts', opts, mode_single)
		assert !diags.any(it.code == 2769), '${label}: unexpected TS2769 duplicate-overload error: ${diags}'
		assert diags.len == 2, '${label}: expected 2 errors (TS2345 + TS2322), got ${diags.len}: ${diags}'
		assert diags.any(it.code == 2345), '${label}: expected TS2345 on Iterator.from(g1), got ${diags}'
		assert diags.any(it.code == 2322), '${label}: expected TS2322 on iter2.flatMap(() => g1), got ${diags}'
	}
}

fn test_p16o_bi_declare_global_resolution_order() {
	files := {
		'globals.d.ts': 'interface Shared { fromGlobal: string; }\ninterface LocalOnly { fromGlobal: string; }\n'
		'mod.ts':       'export {};
declare abstract class Shared { fromLocal: number; }
interface Shared { extraLocal: boolean; }
declare abstract class LocalOnly { fromLocal: number; }
type LocalAlias = { localBase: number };
declare global {
    var Shared: { tag: string };
    interface Bar extends LocalAlias {
        useShared(x: Shared): void;
        useLocalOnly(x: LocalOnly): void;
    }
}
'
		'use.ts':       'declare const b: Bar;
b.useShared({ fromGlobal: "ok" });
b.useShared({ fromLocal: 1, extraLocal: true });
b.useLocalOnly({ fromLocal: 1 });
const baseCheck: number = b.localBase;
'
	}
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		no_lib:                 .ts_true
		skip_default_lib_check: .ts_true
	}
	diags := p16o_bi_run(files, 'use.ts', opts, true)
	assert diags.len == 1, 'expected exactly 1 error on fromLocal for Shared, got ${diags.len}: ${diags}'
	assert diags[0].code == 2353 || diags[0].code == 2561, 'expected excess property error, got TS${diags[0].code}: ${diags[0].message}'
	assert diags[0].message.contains('fromLocal'), 'expected fromLocal error, got ${diags[0].message}'
}

fn test_p16o_bi_write_sig_predicate_formatting() {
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
	diags := p16o_bi_run({
		'pred_fmt.ts': src
	}, 'pred_fmt.ts', opts, true)
	assert diags.len == 2, 'expected 2 TS2322 diagnostics, got ${diags.len}: ${diags}'
	chain0 := p16o_bi_flatten_chain(&diags[0]).join('\n')
	assert chain0.contains('value is S'), 'expected value is S in signature display:\n${chain0}'
	assert chain0.contains('this is A<S>'), 'expected this is A<S> in signature display:\n${chain0}'
	assert chain0.contains('this is S[]'), 'expected this is S[] in signature display:\n${chain0}'
	assert !chain0.contains('=> boolean): boolean'), 'unexpected => boolean): boolean in signature display:\n${chain0}'
}

fn test_p16o_bi_return_type_generic_overloaded_global() {
	files := {
		'timers.d.ts': 'export {};
declare global {
    namespace NodeJS { interface Timeout { _tag: "node"; } }
    function setTimeout<TArgs extends any[]>(
        callback: (...args: TArgs) => void,
        delay?: number,
        ...args: TArgs
    ): NodeJS.Timeout;
    function setTimeout(callback: (_: void) => void, delay?: number): NodeJS.Timeout;
    namespace setTimeout {
        const __promisify__: () => Promise<void>;
    }
}
'
		'use.ts':      'let timer: ReturnType<typeof setTimeout> | null = null;
timer = setTimeout(() => {}, 10);
const wrong: string = timer!;
'
	}
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	diags := p16o_bi_run(files, 'use.ts', opts, true)
	assert diags.len == 1, 'expected 1 TS2322 (Timeout -> string), got ${diags.len}: ${diags}'
	assert diags[0].code == 2322, 'expected TS2322, got TS${diags[0].code}: ${diags[0].message}'
	assert diags[0].message.contains("Type 'Timeout' is not assignable to type 'string'"), 'got: ${diags[0].message}'
}
