module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p17j_run(files map[string]string, opts tsmod.CompilerOptions, mode_single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p17j_${os.getpid()}_${mode_single}')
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

fn test_p17j_spyon_deferred_conditional_alias_constraint() {
	files := {
		'test.ts': 'type Func = (...args: any[]) => any;
type Constructor = abstract new (...args: any[]) => any;
type NonFunctionPropertyNames<T> = keyof { [K in keyof T as T[K] extends Func ? never : K]: T[K] };
type GetAccessor = "get";
type SetAccessor = "set";
type PropertyAccessors<M extends keyof T, T extends {}> = M extends NonFunctionPropertyNames<Required<T>>
    ? GetAccessor | SetAccessor
    : never;
interface SpyInstance<T = any, Y extends any[] = any, C = any> {
    mockReturnValue(value: T): this;
}
declare function spyOn<
    T extends {},
    Key extends keyof T,
    A extends PropertyAccessors<Key, T> = PropertyAccessors<Key, T>,
    Value extends Required<T>[Key] = Required<T>[Key],
>(
    object: T,
    method: Key,
    accessType: A,
): A extends SetAccessor ? SpyInstance<void, [Value]>
    : A extends GetAccessor ? SpyInstance<Value, []>
    : Value extends Constructor ? SpyInstance<any, any>
    : Value extends Func ? SpyInstance<any, any>
    : never;
declare function spyOn<T extends {}, M extends keyof T>(object: T, method: M): SpyInstance<any, any>;

interface El {
    readonly clientWidth: number;
    hidden: boolean;
    foo(): void;
}
declare const proto: El;
const sg = spyOn(proto, "clientWidth", "get");
sg.mockReturnValue(0);
const sb = spyOn(proto, "hidden", "get");
sb.mockReturnValue(true);
const ss = spyOn(proto, "clientWidth", "set");
ss.mockReturnValue(undefined);
const bad_g: string = sg;
const bad_s: string = ss;
'
	}
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	for mode_single in [true, false] {
		diags := p17j_run(files, opts, mode_single)
		assert diags.len == 2, 'mode_single=${mode_single}: expected 2 TS2322 diagnostics, got ${diags.len}: ${diags}'
		for d in diags {
			assert d.code == 2322, 'expected TS2322, got TS${d.code}: ${d.message}'
			assert !d.message.contains(' | '), 'unexpected union spy type in: ${d.message}'
			assert !d.message.contains('& void'), 'unexpected & void in: ${d.message}'
		}
		assert diags[0].message.contains('SpyInstance<number, [], any>'), 'got: ${diags[0].message}'
		assert diags[1].message.contains('SpyInstance<void, [number], any>'), 'got: ${diags[1].message}'
	}
}

fn test_p17j_wrapped_and_union_deferred_alias_constraints() {
	files := {
		'test.ts': 'type Cond<K> = K extends string ? "get" | "set" : never;
type WrappedCond<K> = Cond<K>;
type UnionCond<K> = "auto" | Cond<K>;
declare function pickWrapped<K extends string, A extends WrappedCond<K>>(k: K, a: A): A;
declare function pickUnion<K extends string, A extends UnionCond<K>>(k: K, a: A): A;
const a1: "get" = pickWrapped("x", "get");
const a2: "set" = pickUnion("x", "set");
const a3: "auto" = pickUnion("x", "auto");
const bad1: "set" = pickWrapped("x", "get");
const bad2: "get" = pickUnion("x", "set");
'
	}
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	diags := p17j_run(files, opts, true)
	assert diags.len == 2, 'expected 2 TS2322 diagnostics, got ${diags.len}: ${diags}'
	assert diags[0].code == 2322 && diags[0].message.contains("'\"get\"'"), 'got: ${diags[0]}'
	assert diags[1].code == 2322 && diags[1].message.contains("'\"set\"'"), 'got: ${diags[1]}'
}
