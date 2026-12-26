module checker_unit_test

import os
import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w36_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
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

fn w36_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w36_error_range_keywords_and_literals_skip_disk_read() {
	src := '
export function f(x: string): number {
	const t = true;
	const n = null;
	const u: undefined = undefined;
	const s: string ="hello";
	const k: number =12345;
	const tpl =`abc`;
	if (false) {
		return(0);
	}
	return (t && n && u && s && tpl) ? k :1;
}
'
	atoms := mem.new_atom_table()
	// First compute reference ranges with live sf.text
	mut sf_live := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w36_nonexistent_1.ts'
		path:      'w36_nonexistent_1.ts'
	}, src, .ts, atoms, unsafe { nil })
	sf_live.file_id = mem.FileId(1)
	// Clone AST/released file pointing at a non-existent path to guarantee 0 disk reads
	mut sf_rel := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: os.join_path(os.temp_dir(), 'does_not_exist_w36_${os.getpid()}.ts')
		path:      'does_not_exist_w36.ts'
	}, src, .ts, atoms, unsafe { nil })
	sf_rel.file_id = mem.FileId(2)
	sf_rel.text_len_cached = i32(src.len)
	unsafe {
		sf_rel.text.free()
	}
	sf_rel.text = ''

	mut nodes := []mem.NodeId{}
	mut q := [sf_rel.root]
	for q.len > 0 {
		nid := q.pop()
		nodes << nid
		q_ptr := &q
		ast.for_each_child(&sf_rel.tree, nid, fn [q_ptr] (child mem.NodeId) bool {
			unsafe {
				mut qp := &[]mem.NodeId(q_ptr)
				*qp << child
			}
			return false
		})
	}
	mut cache := binder.ErrorTextCache{}
	mut checked := 0
	for nid in nodes {
		k := sf_rel.kind(nid)
		if k in [.true_keyword, .false_keyword, .null_keyword, .undefined_keyword, .string_keyword,
			.number_keyword, .numeric_literal, .string_literal, .no_substitution_template_literal] {
			exp := binder.get_error_range_for_node(&sf_live, nid)
			act := binder.get_error_range_for_node_cached(&sf_rel, nid, mut cache)
			assert act.pos == exp.pos && act.end == exp.end, 'range mismatch for ${k}: ${act} vs ${exp}'
			checked++
		}
	}
	assert checked >= 9
	assert cache.text == ''
	cache.free()
	sf_live.free()
	sf_rel.free()
	atoms.free()
}

fn test_w36_bound_file_alias_bloom_and_non_predicate_call_memo() {
	src_bloom := '
export function fn(a: string | number, pair: [boolean, number]) {
	const [ok] = pair;
	const isStr = typeof a === "string";
	return ok && isStr ? a.length : 0;
}
'
	atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w36_bloom.ts'
		path:      'w36_bloom.ts'
	}, src_bloom, .ts, atoms, unsafe { nil })
	sf.file_id = mem.FileId(1)
	mut bf := binder.bind_source_file(&sf, w36_strict_opts())
	assert bf.has_flow_alias_bloom
	ok_atom := atoms.intern('ok')
	is_str_atom := atoms.intern('isStr')
	assert (bf.flow_alias_bloom[(u32(ok_atom) >> 6) & 3] & (u64(1) << (u32(ok_atom) & 63))) != 0
	assert (bf.flow_alias_bloom[(u32(is_str_atom) >> 6) & 3] & (u64(1) << (u32(is_str_atom) & 63))) != 0
	bf.free()
	sf.free()
	atoms.free()

	mut filler := ''
	for i in 0 .. 18 {
		filler += '
	if (other === ${i}) {
		logger.log({ idx: ${i}, val: x });
	}
'
	}
	src := '
const logger = {
	log(entry: { idx: number; val: string | number }): void {}
};
export function drive(
	x: string | number,
	y: string | number,
	pair: [string | number, number],
	other: number,
): number {
	const [p0] = pair;
	const p0IsStr = typeof p0 === "string";
	const xIsStr = typeof x === "string";
	' + filler + '
	if (xIsStr && p0IsStr) {
		const a: number = x.length;
		const b: number = p0.length;
		const bad: string = y;
		return a + b + bad.length;
	}
	return 0;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w36_check_opts('w36_alias_call.ts', src, w36_strict_opts(), mode)
		assert res.diagnostics.len == 1, 'expected 1 TS2322 on bad in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2322
	}
}

fn test_w36_zero_flow_file_and_parallel_merge_edge_cursor() {
	// Zero-flow declaration-only file fast path
	res0 := w36_check_opts('w36_zero.ts', 'export interface Empty { a: string; b: number; }\nexport type Pair = [string, number];\n',
		w36_strict_opts(), .fast)
	assert res0.diagnostics.len == 0

	// Multi-file parallel merge covering 0, 1, 4, 10 members/exports & multi-decl overloads
	mut files := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	atoms := mem.new_atom_table()
	opts := w36_strict_opts()
	mut filler := ''
	for k in 0 .. 95 {
		filler += 'export const z_${k}: number = ${k};\n'
	}
	for fi in 0 .. 260 {
		fname := 'w36_p_${fi}.ts'
		src := if fi == 0 {
			'
export interface One { a0: number; }
export interface Four { a0: number; a1: number; a2: number; a3: number; }
export interface Ten { a0: number; a1: number; a2: number; a3: number; a4: number; a5: number; a6: number; a7: number; a8: number; a9: number; }
export function ov(x: string): string;
export function ov(x: number): number;
export function ov(x: string | number): string | number { return x; }
export function useAll(o: One, f: Four, t: Ten): number {
	const s: string = ov("ok");
	return o.a0 + f.a3 + t.a9 + s.length;
}
export const err: string = ({ a0: 1 } as One).a0;
' + filler
		} else {
			'export interface Mod_${fi} { m0: number; m1: number; m2: number; m3: number; m4: number; m5: number; m6: number; m7: number; m8: number; m9: number; }\n' +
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
	assert res.diagnostics.len == 1, 'expected 1 TS2322 across parallel merge, got ${res.diagnostics}'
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
