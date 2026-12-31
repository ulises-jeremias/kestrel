module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P13FeiFile {
	name string
	src  string
}

fn p13fei_opts(strict bool, allow_js bool, check_js bool) tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                if strict { .ts_true } else { .ts_false }
		strict_null_checks:    if strict { .ts_true } else { .ts_false }
		strict_function_types: if strict { .ts_true } else { .ts_false }
		no_implicit_any:       if strict { .ts_true } else { .ts_false }
		allow_js:              if allow_js { .ts_true } else { .ts_false }
		check_js:              if check_js { .ts_true } else { .ts_false }
		no_lib:                .ts_true
		target:                .es2015
		module:                .commonjs
	}
}

fn p13fei_check(files []P13FeiFile, opts tsmod.CompilerOptions, clear_text_files []string) []diag.Diagnostic {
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		if f.name in clear_text_files {
			sf_ptr.text = ''
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	mut res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	for di in 0 .. res.diagnostics.len {
		res.diagnostics[di].message = res.diagnostics[di].message.clone()
		for ai in 0 .. res.diagnostics[di].message_args.len {
			res.diagnostics[di].message_args[ai] = res.diagnostics[di].message_args[ai].clone()
		}
	}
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

fn test_p13fei_get_non_nullable_sorted_union_bypass() {
	atoms := mem.new_atom_table()
	opts := p13fei_opts(true, false, false)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'u.ts'
		path:      '/proj/u.ts'
	}, 'export const x = 1;', .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	store := checker.new_type_store(false, atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	mut c := checker.new_checker(env, store, rels, unsafe { nil }, .single_threaded, true,
		0, unsafe { nil })

	u_sn := c.get_union_type([c.store.string_type, c.store.number_type])
	assert c.get_non_nullable_type(u_sn) == u_sn

	u_snb := c.get_union_type([c.store.string_type, c.store.number_type, c.store.boolean_type])
	assert c.get_non_nullable_type(u_snb) == u_snb

	u_s_null := c.get_union_type([c.store.string_type, c.store.null_type])
	assert c.get_non_nullable_type(u_s_null) == c.store.string_type

	u_sn_null := c.get_union_type([c.store.string_type, c.store.number_type, c.store.null_type])
	assert c.get_non_nullable_type(u_sn_null) == u_sn

	u_snb_undef := c.get_union_type([c.store.string_type, c.store.number_type,
		c.store.boolean_type, c.store.undefined_type])
	assert c.get_non_nullable_type(u_snb_undef) == u_snb

	u_null_undef := c.get_union_type([c.store.null_type, c.store.undefined_type])
	assert c.get_non_nullable_type(u_null_undef) == c.store.never_type

	mut many := []mem.TypeId{cap: 18}
	for i in 0 .. 18 {
		many << c.store.get_number_literal_type(f64(i), false)
	}
	u_many := c.get_union_type(many)
	assert c.get_non_nullable_type(u_many) == u_many

	mut many_null := many.clone()
	many_null << c.store.null_type
	many_null << c.store.undefined_type
	u_many_null := c.get_union_type(many_null)
	assert c.get_non_nullable_type(u_many_null) == u_many

	unsafe {
		many.free()
		many_null.free()
	}
	c.free()
	for i in 0 .. 5 {
		rels[i].free()
	}
	store.free()
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
}

fn test_p13fei_narrowing_mutual_subtypes_array_is_array() {
	src := '
interface Array<T> { length: number; [n: number]: T; }
interface ArrayConstructor { isArray(arg: any): arg is any[]; }
declare const Array: ArrayConstructor;
type Record<K extends keyof any, T> = { [P in K]: T };
function checksArrayOrObject1(obj: Record<string, any> | Record<string, any>[]) {
	if (Array.isArray(obj) && obj.length) {
		for (let key in obj) {
			if (obj[key] !== undefined) {
				void obj[key];
			}
		}
	} else {
		for (let key in obj) {
			if (obj[key] !== undefined) {
				void obj[key];
			}
		}
	}
}
'
	diags := p13fei_check([P13FeiFile{'n.ts', src}], p13fei_opts(true, false, false), [])
	mut c7053 := 0
	for d in diags {
		if d.code == 7053 {
			c7053++
			assert !d.message.contains('Record<string, any>[]'), 'unexpected leftover array subtype: ${d.message}'
			assert d.message.contains('any[]'), 'expected any[] in message: ${d.message}'
			assert d.message.contains('Record<string, any>'), 'expected Record<string, any> in message: ${d.message}'
		}
	}
	assert c7053 == 2, 'expected 2 TS7053 errors, got ${c7053}: ${diags}'
}

fn test_p13fei_js_class_constructor_prop_synthesis() {
	foo_js := '
class C {
	constructor() {
		if (cond) {
			this.p = null;
		} else {
			this.p = 0;
		}
	}
}
'
	bar_ts := '
(new C()).p = "string";
'
	diags := p13fei_check([
		P13FeiFile{'foo.js', foo_js},
		P13FeiFile{'bar.ts', bar_ts},
	], p13fei_opts(false, true, false), [])
	assert diags.len == 1, 'expected 1 diag, got ${diags}'
	assert diags[0].code == 2322
	assert diags[0].message == "Type 'string' is not assignable to type 'number'."
}

fn test_p13fei_js_class_jsdoc_this_prop() {
	index_js := '
declare function Number(v: any): number;
export class BaseProduct {
	Price = 0;
}
export class Product extends BaseProduct {
	Compute() {
		this.Price = Number(this.Price);
	}
}
export class Annotated {
	Compute() {
		/** @type {number} */
		this.Price = this.Price + 1;
	}
}
'
	diags := p13fei_check([P13FeiFile{'index.js', index_js}], p13fei_opts(true, true,
		true), [])
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}

fn test_p13fei_declare_global_augmentation_empty_text() {
	lib_base := '
interface IteratorObject<T, TReturn = unknown, TNext = unknown> {}
interface MapIterator<T> extends IteratorObject<T, any, unknown> {}
declare var iter: MapIterator<[string, { a: number }]>;
'
	lib_aug := '
export {};

// Long comment exceeding 8 bytes before declare global
declare global {
	interface IteratorObject<T, TReturn, TNext> {
		some(predicate: (value: T, index: number) => unknown): boolean;
	}
}
'
	user_ts := '
export const ok = iter.some(([k, v]) => k.length > 0 && v.a > 0);
'
	diags := p13fei_check([
		P13FeiFile{'base.d.ts', lib_base},
		P13FeiFile{'aug.d.ts', lib_aug},
		P13FeiFile{'user.ts', user_ts},
	], p13fei_opts(true, false, false), ['aug.d.ts'])
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}

fn test_p13fei_control_flow_nullish_coalescing_falsy_left_ts72() {
	src := '
function f2(a: "" | undefined, b: boolean) {
	if (a ?? b) {} else {
		const x: undefined = a;
	}
}
function f5(a: object | undefined, b: boolean) {
	if (a ?? b) {} else {
		const r: false = b;
	}
}
'
	diags := p13fei_check([P13FeiFile{'nc.ts', src}], p13fei_opts(true, false, false),
		[])
	assert diags.len == 2, 'expected 2 TS2322 errors (TS 7.2 / #65402), got ${diags}'
	assert diags[0].code == 2322
	assert diags[1].code == 2322
}
