module checker_unit_test

import os
import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w35_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
	atoms := mem.new_atom_table()
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      name
	}, src, sk, atoms, unsafe { nil })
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
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: 1
	})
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
	return res
}

fn w35_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w35_error_range_cached_matches_uncached_when_text_released() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w35_err_range_${os.getpid()}.ts')
	src := '
export class C {
	constructor(x: number) {}
	method(a: string, b: number) {
		switch (a) {
			case "x":
				return b;
			default:
				return 0;
		}
	}
}
export const badNum: number = "oops";
export const badStr: string = 123;
'
	os.write_file(tmp, src) or { panic(err) }
	defer {
		os.rm(tmp) or {}
	}
	atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp
		path:      tmp
	}, src, .ts, atoms, unsafe { nil })
	sf.file_id = mem.FileId(1)
	// Release source text just like Program does pre-check
	sf.text_len_cached = i32(src.len)
	unsafe {
		sf.text.free()
	}
	sf.text = ''
	mut cache := binder.ErrorTextCache{}
	mut checked_nodes := 0
	mut all_nodes := []mem.NodeId{}
	mut q := [sf.root]
	for q.len > 0 {
		nid := q.pop()
		all_nodes << nid
		q_ptr := &q
		ast.for_each_child(&sf.tree, nid, fn [q_ptr] (child mem.NodeId) bool {
			unsafe {
				mut qp := &[]mem.NodeId(q_ptr)
				*qp << child
			}
			return false
		})
	}
	for nid in all_nodes {
		k := sf.kind(nid)
		if k in [.source_file, .identifier, .variable_declaration, .constructor, .return_statement,
			.case_clause, .default_clause] {
			expected := binder.get_error_range_for_node(&sf, nid)
			actual := binder.get_error_range_for_node_cached(&sf, nid, mut cache)
			assert actual.pos == expected.pos && actual.end == expected.end, 'range mismatch for ${k}: ${actual} vs ${expected}'
			checked_nodes++
		}
	}
	assert checked_nodes >= 10
	cache.free()
	assert cache.file_id == mem.nil_file_id
	assert cache.text == ''
	sf.free()
	atoms.free()
}

fn test_w35_flow_const_alias_bloom_and_call_never_memoization() {
	mut branches := ''
	for i in 0 .. 20 {
		branches += '
	if (other === ${i}) {
		sideEffect(${i});
	} else {
		sideEffect(${i} + 1);
	}
'
	}
	src := '
function failNever(msg: string): never {
	throw new Error(msg);
}
function sideEffect(n: number): void {}
function assertStr(v: unknown): asserts v is string {
	if (typeof v !== "string") {
		failNever("not string");
	}
}
export function run(
	x: string | number,
	y: string | number,
	z: string | number,
	other: number,
): number {
	const isXStr = typeof x === "string";
	' + branches + '
	sideEffect(other);
	if (isXStr) {
		const len1: number = x.length;
		const badY: string = y;
		assertStr(z);
		sideEffect(len1);
		const zLen: number = z.length;
		if (other < 0) {
			failNever("bad");
			const dead: string = y;
			return dead.length;
		}
		return zLen + badY.length;
	}
	return 0;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w35_check_opts('w35_flow_call.ts', src, w35_strict_opts(), mode)
		assert res.diagnostics.len == 1, 'expected exactly 1 TS2322 on badY in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2322, 'expected TS2322, got ${res.diagnostics[0].code}'
	}
}

fn test_w35_overflow_symbol_table_u_vals_and_parallel_large_edges() {
	// Also test SymbolTablePool overflow u_vals synchronization directly on overwrite.
	atoms := mem.new_atom_table()
	mut pool := binder.new_symbol_table_pool_ex(4, 16, true)
	tid := pool.alloc(2)
	for i in 0 .. 12 {
		a := atoms.intern('k_${i}')
		pool.set(tid, a, mem.SymbolId(i + 1))
	}
	assert pool.has_large_table(tid)
	k5 := atoms.intern('k_5')
	pool.set(tid, k5, mem.SymbolId(99))
	assert pool.get(tid, k5) == mem.SymbolId(99)
	vals := pool.values(tid)
	assert vals.len == 12
	assert vals[5] == mem.SymbolId(99)
	unsafe {
		vals.free()
	}
	pool.freeze()
	assert pool.get(tid, k5) == mem.SymbolId(99)
	pool.free()

	// Parallel >= 260 files with > 8 members/exports per interface/namespace (overflow tables).
	mut files := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	opts := w35_strict_opts()
	mut big_iface := 'export interface BigIface {\n'
	for m in 0 .. 16 {
		big_iface += '\tp_${m}: number;\n'
	}
	big_iface += '}\n'
	mut filler := ''
	for k in 0 .. 95 {
		filler += 'export const n_${k}: number = ${k};\n'
	}
	for fi in 0 .. 260 {
		fname := 'w35_f_${fi}.ts'
		src := if fi == 0 {
			big_iface + filler + '
export function useBig(b: BigIface): number {
	return b.p_0 + b.p_15;
}
export const badBig: string = ({ p_0: 1 } as BigIface).p_0;
'
		} else {
			'export interface Other_${fi} { q0: number; q1: number; q2: number; q3: number; q4: number; q5: number; q6: number; q7: number; q8: number; q9: number; }\n' +
				filler
		}
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fi + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		files << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(files, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .fast
		checker_count: 2
	})
	assert res.diagnostics.len == 1, 'expected 1 TS2322 across large-edge parallel merge, got ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		files[i].free()
		unsafe {
			free(files[i])
		}
	}
	atoms.free()
}
