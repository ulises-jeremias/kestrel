module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P13File {
	name string
	src  string
}

fn p13_check(files []P13File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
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
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			key := if spec.starts_with('./') { spec[2..] } else { spec }
			mut tfid := mem.nil_file_id
			for cand in [key, key + '.ts', key + '.d.ts', key + '/index.d.ts'] {
				if f := name_to_fid[cand] {
					tfid = f
					break
				}
			}
			if tfid != mem.nil_file_id {
				resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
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

fn test_p13_st_l1_caches_initialized_and_freed() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	mut env := checker.build_program_env([]&ast.SourceFileData{}, []&binder.BoundFile{}, opts,
		map[u64]mem.FileId{})
	defer {
		env.free()
	}
	mut c := checker.new_checker(env, unsafe { nil }, [5]checker.RelationCache{}, unsafe { nil },
		.single_threaded, true, 0, unsafe { nil })
	assert !isnil(c.relations[0].l1_slots)
	assert c.relations[0].l1_mask == u64(2047)
	assert !isnil(c.relations[1].l1_slots)
	assert c.relations[1].l1_mask == u64(127)
	assert !isnil(c.inst_l1)
	assert c.inst_l1_mask == u64(1023)
	assert !isnil(c.sig_inst_l1)
	assert c.sig_inst_l1_mask == u64(511)
	// res_sym_l1 stays nil in ST mode because checker_types.v:152 gates res_sym_l1_get on c.store.shared
	assert isnil(c.res_sym_l1)
	assert c.res_sym_l1_mask == u64(0)

	// Verify L1 cache works in ST mode without shared map
	mut rc := checker.new_relation_cache(false)
	rc.init_l1(256)
	assert !isnil(rc.l1_slots)
	assert rc.l1_mask == u64(1023)
	rc.set(mem.TypeId(10), mem.TypeId(20), .true_)
	assert rc.get(mem.TypeId(10), mem.TypeId(20)) == .true_
	rc.set(mem.TypeId(10), mem.TypeId(21), .false_)
	assert rc.get(mem.TypeId(10), mem.TypeId(21)) == .false_
	rc.free()
	assert isnil(rc.l1_slots)

	c.free()
	assert isnil(c.relations[0].l1_slots)
	assert isnil(c.inst_l1)
	assert isnil(c.sig_inst_l1)
	assert isnil(c.res_sym_l1)
}

fn test_p13_es_module_interop_ts2658_and_ts7038_related() {
	imp_line := 'import * as foo from "./foo";'
	index_src := imp_line + '\nfunction invoke(f: () => void) { f(); }\ninvoke(foo);\nconst plain = { default: () => {} };\ninvoke(plain);\n'
	files := [
		P13File{
			name: 'foo.d.ts'
			src:  'declare function foo(): void;\ndeclare namespace foo {}\nexport = foo;\n'
		},
		P13File{
			name: 'index.ts'
			src:  index_src
		},
	]
	opts := tsmod.CompilerOptions{
		module:            .commonjs
		target:            .es2015
		es_module_interop: .ts_true
		no_lib:            .ts_true
	}
	diags_st := p13_check(files, opts, .single_threaded, 1)
	diags_fast := p13_check(files, opts, .fast, 4)
	for label, diags in {
		'ST':   diags_st
		'fast': diags_fast
	} {
		ts2345 := diags.filter(it.code == 2345)
		assert ts2345.len == 2, '${label}: expected 2 TS2345, got ${diags}'
		foo_diag := ts2345[0]
		assert foo_diag.message_chain.len == 1, '${label}: expected TS2658 chain, got ${foo_diag}'
		assert foo_diag.message_chain[0].code == 2658, '${label}: expected code 2658, got ${foo_diag.message_chain}'
		assert foo_diag.message_chain[0].message.contains('provides no match for the signature'), '${label}: ${foo_diag.message_chain[0]}'
		assert foo_diag.related.len == 1, '${label}: expected 1 related TS7038, got ${foo_diag.related}'
		assert foo_diag.related[0].code == 7038, '${label}: expected TS7038, got ${foo_diag.related[0]}'
		assert foo_diag.related[0].start == 0, '${label}: expected start=0, got ${foo_diag.related[0].start}'
		assert foo_diag.related[0].length == i32(imp_line.len), '${label}: expected length=${imp_line.len}, got ${foo_diag.related[0].length}'
		// Non-namespace object literal with `.default` must NOT emit TS7038
		plain_diag := ts2345[1]
		assert plain_diag.message_chain.any(it.code == 2658), '${label}: plain should still emit TS2658: ${plain_diag}'
		assert plain_diag.related.len == 0, '${label}: plain must not emit TS7038: ${plain_diag.related}'
	}
}

fn test_p13_implements_member_level_ts2416_and_ts2420_fallback() {
	src := '
interface MyIter<T, TReturn = undefined> {
    next(): { done?: false; value: T } | { done: true; value: TReturn };
}
interface MapLike<K, V> {
    set(key: K, value: V): this;
    values(): MyIter<V, undefined>;
}
interface GenLike<T, TReturn> {
    next(): { done?: false; value: T } | { done: true; value: TReturn };
}
class BadValues implements MapLike<string, number> {
    set(key: string, value: number): this {
        return this;
    }
    values(): GenLike<number, void> {
        return null as any;
    }
}
class MissingMember implements MapLike<string, number> {
}
class WithPrivBase {
    private secret: number = 1;
}
class PrivMismatch implements WithPrivBase {
    private secret: number = 2;
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	diags_st := p13_check([P13File{ name: 'impl.ts', src: src }], opts, .single_threaded, 1)
	diags_fast := p13_check([P13File{ name: 'impl.ts', src: src }], opts, .fast, 4)
	values_pos := i32(src.index('values(): GenLike') or { panic('missing values') })
	missing_pos := i32(src.index('MissingMember') or { panic('missing MissingMember') })
	priv_pos := i32(src.index('PrivMismatch') or { panic('missing PrivMismatch') })
	for label, diags in {
		'ST':   diags_st
		'fast': diags_fast
	} {
		ts2416 := diags.filter(it.code == 2416)
		assert ts2416.len == 1, '${label}: expected 1 TS2416 on BadValues.values, got ${diags}'
		assert ts2416[0].start == values_pos && ts2416[0].length == 6, '${label}: unexpected span ${ts2416[0]}'
		assert ts2416[0].message.contains("'values'") && ts2416[0].message.contains("'BadValues'"), '${label}: ${ts2416[0]}'
		ts2420 := diags.filter(it.code == 2420)
		assert ts2420.any(it.start == missing_pos && it.length == 13), '${label}: expected TS2420 on MissingMember, got ${ts2420}'
		assert ts2420.any(it.start == priv_pos && it.length == 12), '${label}: expected TS2420 on PrivMismatch, got ${ts2420}'
		assert !ts2420.any(it.message.contains('BadValues')), '${label}: BadValues should emit TS2416 not TS2420: ${ts2420}'
	}
}

fn test_p13_discriminated_union_boolean_iterator_result() {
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
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	diags_st := p13_check([P13File{ name: 'it.ts', src: src }], opts, .single_threaded, 1)
	diags_fast := p13_check([P13File{ name: 'it.ts', src: src }], opts, .fast, 4)
	for label, diags in {
		'ST':   diags_st
		'fast': diags_fast
	} {
		assert diags.filter(it.code == 2322).len == 1, '${label}: expected exactly 1 TS2322 on bad, got ${diags}'
		assert !diags.any(it.code == 2345 || it.code == 2769), '${label}: unexpected call error: ${diags}'
	}
}
