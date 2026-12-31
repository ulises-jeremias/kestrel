module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P16oFile {
	name string
	src  string
}

fn p16o_check(files []P16oFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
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
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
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

fn test_p16o_implements_generic_this_substitution_no_spurious_ts2416() {
	src := '
interface YieldRes<TYield> {
    done?: false;
    value: TYield;
}
interface ReturnRes<TReturn> {
    done: true;
    value: TReturn;
}
interface StrictIter<T, TReturn = undefined> {
    next(): YieldRes<T> | ReturnRes<TReturn>;
}
interface MapLike<K, V> {
    set(key: K, value: V): this;
    merge(other: this): this;
    wrap(): { self: this };
    values(): StrictIter<V, undefined>;
}
class MyMap implements MapLike<string, number> {
    set(key: string, value: number): this {
        return this;
    }
    merge(other: this): this {
        return this;
    }
    wrap(): { self: this } {
        return { self: this };
    }
    values(): StrictIter<number, void> {
        return null as any;
    }
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	diags_st := p16o_check([P16oFile{ name: 'mymap.ts', src: src }], opts, .single_threaded, 1)
	diags_fast := p16o_check([P16oFile{ name: 'mymap.ts', src: src }], opts, .fast, 4)
	values_pos := i32(src.index('values(): StrictIter<number, void>') or {
		panic('missing values')
	})
	for label, diags in {
		'ST':   diags_st
		'fast': diags_fast
	} {
		ts2416 := diags.filter(it.code == 2416)
		assert ts2416.len == 1, '${label}: expected exactly 1 TS2416 (on values only), got ${diags}'
		assert ts2416[0].start == values_pos && ts2416[0].length == 6, '${label}: unexpected span ${ts2416[0]}'
		assert ts2416[0].message.contains("'values'"), '${label}: expected values diagnostic, got ${ts2416[0]}'
		assert !diags.any(it.code == 2420), '${label}: unexpected TS2420: ${diags}'
	}
}

fn test_p16o_implements_nongeneric_and_inherited_this_and_real_mismatch() {
	src := '
interface Fluent {
    set(x: number): this;
    bad(): number;
}
class BadFluent implements Fluent {
    set(x: number): this {
        return this;
    }
    bad(): string {
        return "";
    }
}
interface Base<T> {
    chain(): this;
}
interface Sub<T> extends Base<T> {
    bad(): T;
}
class BadSub implements Sub<number> {
    chain(): this {
        return this;
    }
    bad(): string {
        return "";
    }
}
interface MapLike<K, V> {
    set(key: K, value: V): this;
    bad(): number;
}
class WrongRetWithBad implements MapLike<string, number> {
    set(key: string, value: number): MapLike<string, number> {
        return this;
    }
    bad(): string {
        return "";
    }
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	diags_st := p16o_check([P16oFile{ name: 'impl2.ts', src: src }], opts, .single_threaded, 1)
	diags_fast := p16o_check([P16oFile{ name: 'impl2.ts', src: src }], opts, .fast, 4)
	for label, diags in {
		'ST':   diags_st
		'fast': diags_fast
	} {
		ts2416 := diags.filter(it.code == 2416)
		bad_fluent := ts2416.filter(it.message.contains("'BadFluent'"))
		assert bad_fluent.len == 1 && bad_fluent[0].message.contains("'bad'"), '${label}: expected 1 TS2416 on BadFluent.bad only, got ${bad_fluent}'
		bad_sub := ts2416.filter(it.message.contains("'BadSub'"))
		assert bad_sub.len == 1 && bad_sub[0].message.contains("'bad'"), '${label}: expected 1 TS2416 on BadSub.bad only, got ${bad_sub}'
		wrong_ret := ts2416.filter(it.message.contains("'WrongRetWithBad'"))
		assert wrong_ret.len == 2, '${label}: expected 2 TS2416 on WrongRetWithBad (set + bad), got ${wrong_ret}'
		assert wrong_ret.any(it.message.contains("'set'")) && wrong_ret.any(it.message.contains("'bad'")), '${label}: missing set or bad on WrongRetWithBad: ${wrong_ret}'
		assert !diags.any(it.code == 2420), '${label}: unexpected TS2420: ${diags}'
	}
}
