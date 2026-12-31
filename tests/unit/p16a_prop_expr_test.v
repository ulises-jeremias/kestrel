module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P16aFile {
	name string
	src  string
}

struct P16aEnv {
mut:
	atoms &mem.AtomTable      = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
	store &checker.TypeStore  = unsafe { nil }
	c     &checker.Checker    = unsafe { nil }
}

fn p16a_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2020
		module:                .esnext
	}
}

fn new_p16a_env(files []P16aFile) P16aEnv {
	atoms := mem.new_atom_table()
	opts := p16a_opts()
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
		sfs << sf_ptr
		bfs << bf_ptr
	}
	env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	store := checker.new_type_store(false, atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache(false)
	}
	c := checker.new_checker(env, store, rels, unsafe { nil }, .single_threaded, true,
		0, unsafe { nil })
	return P16aEnv{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
		store: store
		c:     c
	}
}

fn (mut e P16aEnv) free() {
	e.c.free()
	e.store.free()
	e.env.free()
	for i in 0 .. e.bfs.len {
		mut mbf := unsafe { e.bfs[i] }
		mbf.free()
		unsafe {
			free(e.bfs[i])
		}
		mut msf := unsafe { e.sfs[i] }
		msf.free()
		unsafe {
			free(e.sfs[i])
		}
	}
	e.atoms.free()
}

fn p16a_check(files []P16aFile) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	opts := p16a_opts()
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

fn p16a_global_type(mut e P16aEnv, name string) mem.TypeId {
	sym := e.env.lookup_global(name)
	assert sym != checker.nil_global_symbol_id, 'missing global symbol ${name}'
	ty := e.c.get_declared_type_of_symbol(sym)
	assert ty != mem.nil_type_id, 'missing declared type for ${name}'
	return ty
}

fn p16a_var_init(sf &ast.SourceFileData, target_name string) mem.NodeId {
	for st in sf.tree.list_slice(sf.tree.statements_of(sf.root)) {
		if sf.kind(st) != .variable_statement {
			continue
		}
		decl_list := sf.tree.get_node_field_row(st, &ast.slot_declaration_list)
		for decl in sf.tree.list_slice(sf.tree.get_list_field_row(decl_list, &ast.slot_declarations)) {
			name_node := sf.tree.name_of(decl)
			if name_node != mem.nil_node_id && sf.tree.identifier_text(name_node) == target_name {
				return sf.tree.initializer_of(decl)
			}
		}
	}
	panic('variable ${target_name} not found')
}

fn p16a_make_obj(mut st checker.TypeStore, atoms &mem.AtomTable, names []string, ty mem.TypeId, callable bool) mem.TypeId {
	mut props := []checker.PropertyInfo{cap: names.len}
	for n in names {
		props << st.make_prop(atoms.intern(n), checker.nil_global_symbol_id, ty,
			mem.nil_type_id, 0, mem.FileId(1), mem.nil_node_id)
	}
	mut calls := []mem.SignatureId{}
	if callable {
		calls << st.alloc_signature(checker.SignatureData{
			resolved_ret_type: ty
		})
	}
	obj_ty, _ := unsafe {
		st.get_or_create_anon_obj_raw(checker.of_anonymous, if props.len > 0 {
			&checker.PropertyInfo(props.data)
		} else {
			nil
		}, props.len, if calls.len > 0 {
			&mem.SignatureId(calls.data)
		} else {
			nil
		}, calls.len, nil, 0, nil, 0)
	}
	if st.get_members(obj_ty) == none {
		st.publish_members(obj_ty, props, calls, []mem.SignatureId{}, []checker.IndexInfo{})
	}
	return obj_ty
}

fn test_p16a_yield_star_fused_and_atomified() {
	src := '
interface Generator<T = unknown, TReturn = any, TNext = unknown> {}
interface AsyncGenerator<T = unknown, TReturn = any, TNext = unknown> {}
interface Iterator<T, TReturn = any, TNext = undefined> {}
interface AsyncIterator<T, TReturn = any, TNext = undefined> {}
interface IteratorObject<T, TReturn = any, TNext = unknown> {}
interface Promise<T> {}
interface SymbolConstructor {
	readonly iterator: unique symbol;
	readonly asyncIterator: unique symbol;
}
declare var Symbol: SymbolConstructor;

interface GenNS extends Generator<number, string, boolean> {}
interface AsyncGenBN extends AsyncGenerator<boolean, number, string> {}
interface IterNS extends Iterator<number, string> {}
interface IterN1 extends Iterator<number> {}
interface IterObjSN extends IteratorObject<string, number> {}

interface CustomIter {
	[Symbol.iterator](): {
		next(): { done: false; value: number } | { done: true; value: string };
	};
}

interface CustomAsyncIter {
	[Symbol.asyncIterator](): {
		next(): Promise<{ done: false; value: boolean } | { done: true; value: number }>;
	};
}

interface MultiDoneIter {
	next(): { done: true; value: string } | { done: true; value: number } | { done: false; value: boolean };
}

interface NoDoneTrueIter {
	next(): { done: boolean; value: number } | { done: false; value: string };
}

interface OverloadedIter {
	[Symbol.iterator](x: number): { next(): { done: true; value: boolean } | { done: false; value: string } };
	[Symbol.iterator](): { next(): { done: false; value: number } | { done: true; value: string } };
}

interface SelfIter {
	[Symbol.iterator](): SelfIter;
}

interface BigUnionIter {
	next():
		| { done: false; value: 1 }
		| { done: false; value: 2 }
		| { done: false; value: 3 }
		| { done: false; value: 4 }
		| { done: false; value: 5 }
		| { done: false; value: 6 }
		| { done: false; value: 7 }
		| { done: false; value: 8 }
		| { done: false; value: 9 }
		| { done: true; value: string };
}
'
	mut e := new_p16a_env([P16aFile{ name: 'ys.d.ts', src: src }])
	defer {
		e.free()
	}

	// any -> (any, any)
	ya, ra := e.c.get_yield_star_types(e.store.any_type)
	assert ya == e.store.any_type
	assert ra == e.store.any_type

	// Built-in generator/iterator type references
	gen_iface := p16a_global_type(mut e, 'Generator')
	async_gen_iface := p16a_global_type(mut e, 'AsyncGenerator')
	iter_iface := p16a_global_type(mut e, 'Iterator')
	iter_obj_iface := p16a_global_type(mut e, 'IteratorObject')
	cases := [
		[e.store.create_type_reference(gen_iface, [e.store.number_type, e.store.string_type,
			e.store.boolean_type]), e.store.number_type, e.store.string_type],
		[e.store.create_type_reference(async_gen_iface, [e.store.boolean_type, e.store.number_type,
			e.store.string_type]), e.store.boolean_type, e.store.number_type],
		[e.store.create_type_reference(iter_iface, [e.store.number_type, e.store.string_type]),
			e.store.number_type, e.store.string_type],
		[e.store.create_type_reference(iter_obj_iface, [e.store.string_type, e.store.number_type]),
			e.store.string_type, e.store.number_type],
	]
	for idx, tc in cases {
		y_ty, r_ty := e.c.get_yield_star_types(tc[0])
		assert e.c.is_type_identical_to(y_ty, tc[1]), 'case ${idx} yielded mismatch'
		assert e.c.is_type_identical_to(r_ty, tc[2]), 'case ${idx} return mismatch'
		assert e.c.get_yield_star_yielded_type(tc[0]) == y_ty
		assert e.c.get_yield_star_return_type(tc[0]) == r_ty
	}

	// Unpadded 1-arg type_reference directly (scalar1 == 1) -> yielded=number, return=any
	raw_iter1 := e.store.create_type_reference(iter_iface, [e.store.number_type])
	ry1, rr1 := e.c.get_yield_star_types(raw_iter1)
	assert ry1 == e.store.number_type
	assert rr1 == e.store.any_type

	// Custom sync iterable
	ci := p16a_global_type(mut e, 'CustomIter')
	cy, cr := e.c.get_yield_star_types(ci)
	assert e.c.is_type_identical_to(cy, e.store.number_type)
	assert e.c.is_type_identical_to(cr, e.store.string_type)
	assert e.c.get_yield_star_yielded_type(ci) == cy
	assert e.c.get_yield_star_return_type(ci) == cr

	// Custom async iterable
	cai := p16a_global_type(mut e, 'CustomAsyncIter')
	cay, car := e.c.get_yield_star_types(cai)
	assert e.c.is_type_identical_to(cay, e.store.boolean_type)
	assert e.c.is_type_identical_to(car, e.store.number_type)
	assert e.c.get_yield_star_yielded_type(cai) == cay
	assert e.c.get_yield_star_return_type(cai) == car

	// Multiple done:true members -> first match wins for return type
	md := p16a_global_type(mut e, 'MultiDoneIter')
	mdy, mdr := e.c.get_yield_star_types(md)
	assert e.c.is_type_identical_to(mdy, e.store.boolean_type)
	assert e.c.is_type_identical_to(mdr, e.store.string_type)

	// Missing done:true -> return is any, yielded unions non-done values
	nd := p16a_global_type(mut e, 'NoDoneTrueIter')
	ndy, ndr := e.c.get_yield_star_types(nd)
	exp_ndy := e.c.get_union_type_2(e.store.number_type, e.store.string_type)
	assert e.c.is_type_identical_to(ndy, exp_ndy)
	assert ndr == e.store.any_type

	// Overloaded [Symbol.iterator]: 0-arg overload drives yielded, first sig drives return (parity)
	ov := p16a_global_type(mut e, 'OverloadedIter')
	ovy, ovr := e.c.get_yield_star_types(ov)
	assert e.c.is_type_identical_to(ovy, e.store.number_type)
	assert e.c.is_type_identical_to(ovr, e.store.boolean_type)
	assert e.c.get_yield_star_yielded_type(ov) == ovy
	assert e.c.get_yield_star_return_type(ov) == ovr

	// Self-referential [Symbol.iterator] terminates cleanly
	si := p16a_global_type(mut e, 'SelfIter')
	sy, sr := e.c.get_yield_star_types(si)
	assert sy == si
	assert sr == e.store.any_type

	// Union with > 8 members exercises heap h_y buffer cleanly
	bu := p16a_global_type(mut e, 'BigUnionIter')
	buy, bur := e.c.get_yield_star_types(bu)
	assert e.c.is_type_identical_to(bur, e.store.string_type)
	assert (e.store.flags(buy) & checker.tf_union) != 0
	assert e.store.get(buy).scalar1 == 9
}

fn test_p16a_augment_bloom_and_inline_small_rm() {
	mut e := new_p16a_env([
		P16aFile{
			name: 'globals.d.ts'
			src:  '
interface Object {
	toString(): string;
	valueOf(): Object;
	hasOwnProperty(v: string): boolean;
	__p16aObjAug(): number;
}
interface Function {
	apply(thisArg: any, argArray?: any): any;
	call(thisArg: any, ...argArray: any[]): any;
	bind(thisArg: any, ...argArray: any[]): any;
	__p16aFnAug(): string;
}
'
		},
	])
	defer {
		e.free()
	}

	obj0 := p16a_make_obj(mut e.store, e.atoms, [], e.store.number_type, false)
	obj1 := p16a_make_obj(mut e.store, e.atoms, ['a'], e.store.number_type, false)
	obj5 := p16a_make_obj(mut e.store, e.atoms, ['a', 'b', 'c', 'd', 'e'], e.store.string_type,
		false)
	obj6 := p16a_make_obj(mut e.store, e.atoms, ['a', 'b', 'c', 'd', 'e', 'f'],
		e.store.boolean_type, false)
	fn_obj5 := p16a_make_obj(mut e.store, e.atoms, ['p1', 'p2', 'p3', 'p4', 'p5'],
		e.store.number_type, true)

	// Inline small-rm hits and misses
	assert e.c.get_property_of_type(obj1, e.atoms.intern('a')) != none
	assert e.c.get_property_of_type(obj5, e.atoms.intern('a')) != none
	assert e.c.get_property_of_type(obj5, e.atoms.intern('e')) != none
	assert e.c.get_property_of_type(obj6, e.atoms.intern('f')) != none
	assert e.c.get_property_of_type(obj0, e.atoms.intern('missing0')) == none
	assert e.c.get_property_of_type(obj1, e.atoms.intern('missing1')) == none
	assert e.c.get_property_of_type(obj5, e.atoms.intern('missing5')) == none
	assert e.c.get_property_of_type(obj6, e.atoms.intern('missing6')) == none

	// Zero false negatives on Object / Function members (including augmentations)
	for o in [obj0, obj1, obj5, obj6, fn_obj5] {
		assert e.c.get_property_of_type(o, e.atoms.intern('toString')) != none
		assert e.c.get_property_of_type(o, e.atoms.intern('hasOwnProperty')) != none
		assert e.c.get_property_of_type(o, e.atoms.intern('__p16aObjAug')) != none
	}
	assert e.c.get_property_of_type(fn_obj5, e.atoms.intern('call')) != none
	assert e.c.get_property_of_type(fn_obj5, e.atoms.intern('bind')) != none
	assert e.c.get_property_of_type(fn_obj5, e.atoms.intern('__p16aFnAug')) != none
	// Non-callable objects must NOT gain Function members
	assert e.c.get_property_of_type(obj5, e.atoms.intern('call')) == none
	assert e.c.get_property_of_type(obj5, e.atoms.intern('__p16aFnAug')) == none

	// Repeated misses across many distinct atoms stay exact
	for i in 0 .. 32 {
		miss := e.atoms.intern('__p16a_nonexistent_${i}')
		assert e.c.get_property_of_type(obj5, miss) == none
		assert e.c.get_property_of_type(fn_obj5, miss) == none
	}

	// End-to-end declare global augmentation diagnostics
	diags := p16a_check([
		P16aFile{
			name: 'env.d.ts'
			src:  '
interface Object {
	toString(): string;
}
interface Function {
	call(thisArg: any): any;
}
'
		},
		P16aFile{
			name: 'aug.ts'
			src:  '
export {};
declare global {
	interface Object {
		__p16aGlobalObj(): number;
	}
	interface Function {
		__p16aGlobalFn(): string;
	}
}
const o = { x: 1 };
const f = () => 1;
export const ok1: number = o.__p16aGlobalObj();
export const ok2: string = f.__p16aGlobalFn();
export const bad1 = o.__p16aDoesNotExist();
export const bad2 = f.__p16aDoesNotExist();
'
		},
	])
	assert diags.len == 2, 'expected 2 TS2339 diags, got ${diags.len}: ${diags}'
	assert diags[0].code == 2339
	assert diags[1].code == 2339
}

fn test_p16a_contextual_literal_parity() {
	src := '
export const n_null = null;
export const n_true = true;
export const n_false = false;
export const n_num = 42;
export const n_str = "hello";
export const n_tmpl = `world`;
export const n_big = 10n;
export const n_obj = { kind: "a" };
export const n_arr = [1, 2];
export const n_fn = (x) => x;
'
	mut e := new_p16a_env([P16aFile{ name: 'leaves.ts', src: src }])
	defer {
		e.free()
	}
	e.c.sf = e.sfs[0]

	sf := e.sfs[0]
	n_null := p16a_var_init(sf, 'n_null')
	n_true := p16a_var_init(sf, 'n_true')
	n_false := p16a_var_init(sf, 'n_false')
	n_num := p16a_var_init(sf, 'n_num')
	n_str := p16a_var_init(sf, 'n_str')
	n_tmpl := p16a_var_init(sf, 'n_tmpl')

	str_null := e.c.get_union_type_2(e.store.string_type, e.store.null_type)
	assert e.c.check_expression_with_contextual_type(n_null, mem.nil_type_id) == e.store.null_type
	assert e.c.check_expression_with_contextual_type(n_null, str_null) == e.store.null_type

	// true/false: nil/boolean ctx -> fresh true/false; boolean literal ctx -> regular true/false
	assert e.c.check_expression_with_contextual_type(n_true, mem.nil_type_id) == e.store.true_type
	assert e.c.check_expression_with_contextual_type(n_true, e.store.true_type) == e.store.regular_true_type
	assert e.c.check_expression_with_contextual_type(n_true, e.store.boolean_type) == e.store.true_type
	assert e.c.check_expression_with_contextual_type(n_true, e.c.get_union_type_2(e.store.regular_true_type,
		e.store.string_type)) == e.store.regular_true_type
	assert e.c.check_expression_with_contextual_type(n_false, mem.nil_type_id) == e.store.false_type
	assert e.c.check_expression_with_contextual_type(n_false, e.store.false_type) == e.store.regular_false_type

	// numeric_literal: widening ctx keeps fresh literal; literal union ctx produces regular literal
	fresh_42 := e.store.get_number_literal_type(42.0, true)
	reg_42 := e.store.get_number_literal_type(42.0, false)
	num_ctx := e.c.get_union_type_2(reg_42, e.store.get_number_literal_type(99.0, false))
	assert e.c.check_expression_with_contextual_type(n_num, mem.nil_type_id) == fresh_42
	assert e.c.check_expression_with_contextual_type(n_num, e.store.number_type) == fresh_42
	assert e.c.check_expression_with_contextual_type(n_num, num_ctx) == reg_42

	// string_literal and no_substitution_template_literal
	fresh_hi := e.store.get_string_literal_type('hello', true)
	reg_hi := e.store.get_string_literal_type('hello', false)
	str_ctx := e.c.get_union_type_2(reg_hi, e.store.get_string_literal_type('other', false))
	assert e.c.check_expression_with_contextual_type(n_str, mem.nil_type_id) == fresh_hi
	assert e.c.check_expression_with_contextual_type(n_str, e.store.string_type) == fresh_hi
	assert e.c.check_expression_with_contextual_type(n_str, str_ctx) == reg_hi

	fresh_w := e.store.get_string_literal_type('world', true)
	reg_w := e.store.get_string_literal_type('world', false)
	tmpl_ctx := e.c.get_union_type_2(reg_w, e.store.get_string_literal_type('x', false))
	assert e.c.check_expression_with_contextual_type(n_tmpl, mem.nil_type_id) == fresh_w
	assert e.c.check_expression_with_contextual_type(n_tmpl, e.store.string_type) == fresh_w
	assert e.c.check_expression_with_contextual_type(n_tmpl, tmpl_ctx) == reg_w

	// Non-bypassed kinds still get contextual typing end-to-end (no spurious errors)
	diags := p16a_check([
		P16aFile{
			name: 'ctx.ts'
			src:  '
type Item = { kind: "a" } | { kind: "b" };
export const okObj: Item = { kind: "a" };
export const okArr: ("x" | "y")[] = ["x", "y"];
export const okFn: (n: number) => string = (x) => (x > 0 ? "p" : "n");
export const okFnExpr: (n: number) => number = function (x) { return x + 1; };
const id = <T>(v: T): T => v;
export const okCall: "a" | "b" = id("a");
export const okCond: "a" | "b" = true ? "a" : "b";
export const okBig: 10n | 20n = 10n;
const tag: "a" | "b" = "a";
export const okIdent: "a" | "b" = tag;
'
		},
	])
	assert diags.len == 0, 'unexpected contextual typing diags: ${diags}'
}
