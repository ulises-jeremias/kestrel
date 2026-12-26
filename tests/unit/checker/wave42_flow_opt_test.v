module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w42_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w42_check(name string, src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w42_strict_opts()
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

fn w42_has_code(res checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_w42_binder_sym_needs_def_assign_bit() {
	src := '
		declare let amb: number;
		export function f(param: number, items: { k: string }[]) {
			let uninit: number;
			let initVar = 10;
			let bang!: number;
			const cval = 1;
			for (let item of items) {
				const { k } = item;
				void k;
			}
			return initVar + bang + cval + param + amb + uninit;
		}
	'
	atoms := mem.new_atom_table()
	opts := w42_strict_opts()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w42_def_bit.ts'
		path:      'w42_def_bit.ts'
	}, src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	mut bf := binder.bind_source_file(sf_ptr, opts)

	mut saw_uninit := false
	mut saw_init_var := false
	mut saw_bang := false
	mut saw_cval := false
	mut saw_amb := false
	mut saw_param := false
	mut saw_k := false
	for i in 1 .. bf.symbols.items.len {
		sym := bf.symbols.items[i]
		name := bf.symbol_name(mem.SymbolId(i))
		has_bit := (sym.flags & binder.sym_needs_def_assign) != 0
		match name {
			'uninit' {
				assert has_bit
				saw_uninit = true
			}
			'initVar' {
				assert !has_bit
				saw_init_var = true
			}
			'bang' {
				assert !has_bit
				saw_bang = true
			}
			'cval' {
				assert !has_bit
				saw_cval = true
			}
			'amb' {
				assert !has_bit
				saw_amb = true
			}
			'param' {
				assert !has_bit
				saw_param = true
			}
			'k' {
				assert !has_bit
				saw_k = true
			}
			else {}
		}
	}
	assert saw_uninit && saw_init_var && saw_bang && saw_cval && saw_amb && saw_param && saw_k
	bf.free()
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
}

fn test_w42_flow_walk_once_overload_and_ts2454() {
	src := '
		function overloaded(x: string): number;
		function overloaded(x: number): string;
		function overloaded(x: string | number): string | number {
			return x;
		}

		function run(v: string | number): number {
			let uninit: number;
			if (typeof v === "string") {
				const n = overloaded(v);
				return n + uninit;
			}
			return v;
		}
	'
	res := w42_check('w42_overload_flow.ts', src)
	assert w42_has_code(res, 2454), 'expected TS2454, got ${res.diagnostics}'
	assert res.diagnostics.len == 1, 'expected only TS2454, got ${res.diagnostics}'
}

fn test_w42_symbol_links_swiss_map_eviction_and_clear() {
	mut m := mem.SwissMapU64[checker.SymbolLinks]{}
	total := 3000
	for i in 1 .. total + 1 {
		m.set(u64(i), checker.SymbolLinks{
			resolved_type: mem.TypeId(i + 100)
			declared_type: mem.TypeId(i + 200)
			is_checked:    true
		})
	}
	assert m.count() == total
	for i in 1 .. total + 1 {
		got := m.get(u64(i)) or { panic('missing symbol ${i}') }
		assert got.resolved_type == mem.TypeId(i + 100)
		assert got.declared_type == mem.TypeId(i + 200)
		assert got.is_checked
		d := m.get_or_default(u64(i), checker.SymbolLinks{})
		assert d.resolved_type == mem.TypeId(i + 100)
	}
	assert m.get(u64(999999)) == none
	m.clear()
	assert m.count() == 0
	assert m.get(u64(1)) == none
	m.free()
}

fn test_w42_parallel_edge_batch_tiny_small_and_large_tables() {
	atoms := mem.new_atom_table()
	opts := w42_strict_opts()
	src := '
		export namespace Tiny {
			export const a = 1;
			export const b = 2;
		}
		export namespace ManySmall {
			export const m0 = 0; export const m1 = 1; export const m2 = 2; export const m3 = 3;
			export const m4 = 4; export const m5 = 5; export const m6 = 6; export const m7 = 7;
			export const m8 = 8;
		}
		export namespace LargeNS {
			export const l0 = 0; export const l1 = 1; export const l2 = 2; export const l3 = 3;
			export const l4 = 4; export const l5 = 5; export const l6 = 6; export const l7 = 7;
			export const l8 = 8; export const l9 = 9; export const l10 = 10; export const l11 = 11;
			export const l12 = 12; export const l13 = 13; export const l14 = 14; export const l15 = 15;
			export const l16 = 16; export const l17 = 17; export const l18 = 18;
		}
		export const sum = Tiny.a + Tiny.b + ManySmall.m0 + ManySmall.m8 + LargeNS.l0 + LargeNS.l18;
	'
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w42_ns_edges.ts'
		path:      'w42_ns_edges.ts'
	}, src, .ts, atoms, unsafe { nil })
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
		mode:          .parallel
		checker_count: 2
	})
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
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
