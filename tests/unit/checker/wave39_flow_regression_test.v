module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w39_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w39_check(name string, src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w39_strict_opts()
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
		mode:          .single_threaded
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

fn w39_has_code(res checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_w39_discriminant_disjoint_and_union_cache() {
	// Tests single-pass discriminant extraction on props_len < 24, non-discriminated early exit,
	// and cached union vs object disjointness checks.
	src := '
		type PlainConfig = {
			a1: number; a2: number; a3: number; a4: number;
			a5: number; a6: number; a7: number; a8: string;
		};
		type RectEl = {
			x: number; y: number; w: number; h: number;
			angle: number; opacity: number; stroke: string;
			type: "rectangle";
			roundness: number;
		};
		type TextEl = {
			x: number; y: number; w: number; h: number;
			angle: number; opacity: number; stroke: string;
			type: "text";
			text: string;
		};
		type ArrowEl = {
			x: number; y: number; w: number; h: number;
			angle: number; opacity: number; stroke: string;
			_tag: "arrow";
			points: number[];
		};
		type AnyEl = RectEl | TextEl | ArrowEl;

		function measure(el: AnyEl): number {
			if (el.type === "rectangle") {
				return el.roundness;
			}
			if (el.type === "text") {
				return el.text.length;
			}
			return el.points.length;
		}

		function checkPlain(p: PlainConfig | RectEl): number {
			if ("roundness" in p) {
				return p.roundness;
			}
			return p.a1 !== undefined ? p.a1 : p.x;
		}
	'
	// Note: `el.type` on `AnyEl` reports TS2339 on `ArrowEl`, so test exact valid discriminated union:
	valid_src := '
		type PlainA = {
			a1: number; a2: number; a3: number; a4: number;
			a5: number; a6: number; a7: number; labelA: string;
		};
		type PlainB = {
			b1: number; b2: number; b3: number; b4: number;
			b5: number; b6: number; b7: number; labelB: number;
		};
		type RectEl = {
			x: number; y: number; w: number; h: number;
			angle: number; opacity: number; stroke: string;
			type: "rectangle";
			roundness: number;
		};
		type TextEl = {
			x: number; y: number; w: number; h: number;
			angle: number; opacity: number; stroke: string;
			type: "text";
			text: string;
		};
		type LineEl = {
			x: number; y: number; w: number; h: number;
			angle: number; opacity: number; stroke: string;
			type: "line";
			len: number;
		};
		function processEl(el: RectEl | TextEl | LineEl): number {
			if (el.type === "rectangle") {
				return el.roundness;
			}
			if (el.type === "text") {
				return el.text.length;
			}
			return el.len;
		}
		function pickPlain(v: PlainA | PlainB): number {
			if ("labelA" in v) {
				return v.labelA.length;
			}
			return v.labelB;
		}
	'
	res := w39_check('w39_disjoint.ts', valid_src)
	assert res.diagnostics.len == 0
	_ = src
}

fn test_w39_property_access_condition_bloom_and_binder_contextual() {
	src := '
		type Box = { kind: "str"; val: string } | { kind: "num"; val: number };
		function inspectBox(b: Box, extra: string | null): number {
			if (b.kind === "str" && extra !== null) {
				return b.val.length + extra.length;
			}
			if (!b.kind) {
				return 0;
			}
			const other = b;
			if (b === other && b.kind === "num") {
				return b.val;
			}
			return 0;
		}
	'
	res := w39_check('w39_cond_bloom.ts', src)
	assert res.diagnostics.len == 0

	// Strict mode future reserved contextual identifier inside class triggers binder TS1213.
	strict_kw_src := '
		class C {
			m() {
				const implements = 1;
				return implements;
			}
		}
	'
	atoms := mem.new_atom_table()
	opts := w39_strict_opts()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w39_ctx_kw.ts'
		path:      'w39_ctx_kw.ts'
	}, strict_kw_src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut has_1213 := false
	for d in bf.bind_diagnostics {
		if d.code == 1213 {
			has_1213 = true
			break
		}
	}
	assert has_1213
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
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

fn test_w39_multi_file_merge_and_zero_nil_slot() {
	atoms := mem.new_atom_table()
	opts := w39_strict_opts()
	file_count := 64
	mut sfs := []&ast.SourceFileData{cap: file_count}
	mut bfs := []&binder.BoundFile{cap: file_count}
	for i in 0 .. file_count {
		name := 'w39_f_${i}.ts'
		src := 'export type Box_${i}<T> = { value: T; tag: ${i} };\nexport const v_${i}: Box_${i}<number> = { value: ${i}, tag: ${i} };\n'
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(u32(i + 1))
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	// Verify nil symbol slot at file_sym_base remains zeroed after merge_all_files without per-file vmemset.
	for i in 0 .. file_count {
		sym_base := env.file_sym_base[i]
		cs := env.get_symbol_compact(checker.GlobalSymbolId(sym_base))
		assert cs.name_atom == mem.empty_atom_id
		assert cs.decl_len == 0
	}
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .parallel
		checker_count: 2
	})
	assert res.diagnostics.len == 0
	env.free()
	for i in 0 .. file_count {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
}
