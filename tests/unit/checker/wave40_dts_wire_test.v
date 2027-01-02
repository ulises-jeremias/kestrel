module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W40TestFile {
	name string
	src  string
}

fn w40_check_files(files []W40TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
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

fn w40_dts_fixture_src() string {
	return '
declare const tagSym: unique symbol;
declare type PairTuple = readonly [string, number];
declare type StatusUnion = "open" | "closed";
declare type NamedLiteral = {
	readonly [tagSym]: StatusUnion;
	pair: PairTuple;
	nested: { ok: boolean };
};
declare type ReadonlyNamed = { readonly [K in keyof NamedLiteral]: NamedLiteral[K] };
declare interface FluentBox<T> {
	value: T;
	clone(): this;
}
declare interface FPair<A, B> {
	left: A;
	right: B;
}
declare interface RecBox<T extends FPair<T, T>> {
	self: T;
}
declare type DefaultEventMap = [never];
declare type EventMap<T> = Record<keyof T, any[]> | DefaultEventMap;
declare type Key<K, T> = T extends DefaultEventMap ? string | symbol : K | keyof T;
declare class MiniEmitter<T extends EventMap<T> = DefaultEventMap> {
	once<K>(eventName: Key<K, T>, cb: () => void): this;
}
declare const globalLiteral: ReadonlyNamed;
declare const globalBox: FluentBox<number>;
declare function makeEmitter(): MiniEmitter;
declare function takeBox<T extends FPair<T, T>>(b: RecBox<T>): T;
'
}

fn test_w40_dts_shared_node_types_and_modes_determinism() {
	dts := w40_dts_fixture_src()
	consumer_a := '
const em = makeEmitter();
em.once("connected", () => {});
const symVal: typeof tagSym = globalLiteral[tagSym] === "open" ? globalLiteral[tagSym] : tagSym;
void symVal;
const p0: string = globalLiteral.pair[0];
const b0: boolean = globalLiteral.nested.ok;
const cloned: FluentBox<number> = globalBox.clone();
void p0;
void b0;
void cloned;
'
	consumer_b := '
const em2 = makeEmitter();
em2.once("ready", () => {});
interface NodeSelf extends FPair<NodeSelf, NodeSelf> { id: number; }
declare const rb: RecBox<NodeSelf>;
const got: NodeSelf = takeBox(rb);
void got;
'
	bad_consumer := '
const em3 = makeEmitter();
em3.once(123, () => {});
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		target:             .es2022
		strict_null_checks: .ts_true
	}
	ok_files := [
		W40TestFile{
			name: 'types.d.ts'
			src:  dts
		},
		W40TestFile{
			name: 'a.ts'
			src:  consumer_a
		},
		W40TestFile{
			name: 'b.ts'
			src:  consumer_b
		},
	]
	for mode in [checker.CheckExecutionMode.single_threaded, .parallel, .fast] {
		workers := if mode == .single_threaded { 1 } else { 4 }
		res := w40_check_files(ok_files, opts, mode, workers)
		// a.ts assigns `StatusUnion | typeof tagSym` to `typeof tagSym`, matching tsc TS2322.
		assert res.diagnostics.len == 1
		assert res.diagnostics[0].code == 2322
	}

	err_files := [
		W40TestFile{
			name: 'types.d.ts'
			src:  dts
		},
		W40TestFile{
			name: 'a.ts'
			src:  consumer_a
		},
		W40TestFile{
			name: 'bad.ts'
			src:  bad_consumer
		},
	]
	res_st := w40_check_files(err_files, opts, .single_threaded, 1)
	res_par := w40_check_files(err_files, opts, .parallel, 4)
	res_fast := w40_check_files(err_files, opts, .fast, 4)
	assert res_st.diagnostics.len == 2
	st_codes := res_st.diagnostics.map(int(it.code))
	assert 2322 in st_codes
	assert 2345 in st_codes
	assert res_par.diagnostics.len == res_st.diagnostics.len
	assert res_fast.diagnostics.len == res_st.diagnostics.len
	fast_codes := res_fast.diagnostics.map(int(it.code))
	assert 2322 in fast_codes
	assert 2345 in fast_codes
}

fn test_w40_shared_dts_node_types_direct_store_pop_and_reuse() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		target:             .es2022
		strict_null_checks: .ts_true
	}
	files := [
		W40TestFile{
			name: 'lib_types.d.ts'
			src:  w40_dts_fixture_src()
		},
		W40TestFile{
			name: 'user1.ts'
			src:  '
const em = makeEmitter();
em.once("connected", () => {});
const p: readonly [string, number] = globalLiteral.pair;
const c: FluentBox<number> = globalBox.clone();
void p;
void c;
'
		},
		W40TestFile{
			name: 'user2.ts'
			src:  '
const em2 = makeEmitter();
em2.once("ready", () => {});
const ok: boolean = globalLiteral.nested.ok;
const cloned2: FluentBox<number> = globalBox.clone();
void ok;
void cloned2;
'
		},
	]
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
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	// size_hint == 0 enables shared_dts_node_types on TypeStore
	mut store := checker.new_type_store(true, env.atoms)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache_sized(true, 1024)
	}
	mut sym_cache := checker.new_shared_symbol_cache(env.symbols.len)
	mut c1 := checker.new_checker(env, store, rels, sym_cache, .fast, false, 0, unsafe { nil })
	d1 := c1.check_source_file(1)
	assert d1.len == 0
	cnt_after_c1 := store.shared_dts_node_types_count()
	assert cnt_after_c1 > 0

	mut c2 := checker.new_checker(env, store, rels, sym_cache, .fast, false, 1, unsafe { nil })
	d2 := c2.check_source_file(2)
	assert d2.len == 0
	assert store.shared_dts_node_types_count() >= cnt_after_c1

	c2.free()
	c1.free()
	sym_cache.free()
	for i in 0 .. 5 {
		rels[i].free()
	}
	store.free()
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
}
