module mem_diag_fs

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser
import src.scanner

fn pack_le_words(s string) (u64, u64) {
	mut lo := u64(0)
	mut hi := u64(0)
	for i := 0; i < s.len && i < 8; i++ {
		lo |= u64(s[i]) << u64(i * 8)
	}
	for i := 8; i < s.len && i < 16; i++ {
		hi |= u64(s[i]) << u64((i - 8) * 8)
	}
	return lo, hi
}

fn test_wave50_lookup_keyword_words_matches_bytes_all_keywords() {
	for k := int(ast.kind_first_keyword); k <= int(ast.kind_last_keyword); k++ {
		sk := unsafe { ast.SyntaxKind(u16(k)) }
		text := ast.token_to_string(sk)
		assert text.len >= 2 && text.len <= 11
		lo, hi := pack_le_words(text)
		got_words := scanner.lookup_keyword_words(lo, hi, text.len)
		got_bytes := scanner.lookup_keyword_bytes(text.bytes())
		assert got_words == sk
		assert got_bytes == sk
	}

	non_kws := [
		'a',
		'x',
		'As',
		'CLASS',
		'_as',
		'\$if',
		'cons',
		'const1',
		'interfaces',
		'constructors',
		'undefinedd',
		'typeofx',
		'export_',
		'Yield',
	]
	for w in non_kws {
		lo, hi := pack_le_words(w)
		assert scanner.lookup_keyword_words(lo, hi, w.len) == .identifier
		assert scanner.lookup_keyword_bytes(w.bytes()) == .identifier
	}
}

fn test_wave50_hash_short_words_matches_hash_string_all_lengths() {
	samples := [
		'a',
		'ab',
		'abc',
		'abcd',
		'abcde',
		'abcdef',
		'abcdefg',
		'abcdefgh',
		'abcdefghi',
		'abcdefghij',
		'abcdefghijk',
		'abcdefghijkl',
		'abcdefghijklm',
		'abcdefghijklmn',
		'abcdefghijklmno',
		'abcdefghijklmnop',
	]
	for s in samples {
		lo, hi := pack_le_words(s)
		assert mem.hash_short_words_32(lo, hi, s.len) == mem.hash_string_32(s)
	}
}

fn test_wave50_scanner_short_miss_keywords_and_identifiers() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	src := 'const FooBar = _helper + \$val + class MyCls implements IFoo { constructor() { return this.yieldValue; } }'
	mut sc := scanner.new_scanner(src, ast.LanguageVariant.standard, ast.ScriptTarget.es_next,
		atoms)
	defer {
		sc.free()
	}

	mut kinds := []ast.SyntaxKind{}
	mut idents := []string{}
	for {
		k := sc.scan()
		kinds << k
		if k == .identifier {
			idents << atoms.text(sc.state.token_atom)
		}
		if k == .end_of_file {
			break
		}
	}
	assert kinds[0] == .const_keyword
	assert kinds[1] == .identifier
	assert kinds[7] == .class_keyword
	assert kinds[9] == .implements_keyword
	assert kinds[12] == .constructor_keyword
	assert kinds[16] == .return_keyword
	assert kinds[17] == .this_keyword
	assert idents == ['FooBar', '_helper', '\$val', 'MyCls', 'IFoo', 'yieldValue']
}

fn test_wave50_parser_lazy_list_scratch_small_and_large_lists() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	// Small file: no list > 8 elements, should work with lazy unallocated list_scratch
	small_src := 'export const a = 1; export function f(x: number, y: string): number { return x; }'
	mut sf_small := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'small_w50.ts'
		path:      '/small_w50.ts'
	}, small_src, .ts, atoms, unsafe { nil })
	defer {
		sf_small.free()
	}
	assert sf_small.parse_diagnostics.len == 0
	assert sf_small.node_count > 10

	// Large lists (> 8 elements) + union + JSDoc to trigger lazy grow_unmanaged_array_raw
	large_src := '
		/**
		 * @param p0 first
		 * @param p1 second
		 * @param p2 third
		 * @param p3 fourth
		 * @param p4 fifth
		 * @returns sum
		 */
		export type U = A | B | C | D | E | F | G | H | I | J | K;
		export const arr = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12];
		export function fn10(a1: number, a2: number, a3: number, a4: number, a5: number, a6: number, a7: number, a8: number, a9: number, a10: number) {
			return (a1, a2, a3, a4, a5, a6, a7, a8, a9, a10);
		}
	'
	mut sf_large := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'large_w50.ts'
		path:      '/large_w50.ts'
	}, large_src, .ts, atoms, unsafe { nil })
	defer {
		sf_large.free()
	}
	assert sf_large.parse_diagnostics.len == 0
	assert sf_large.node_count > 60
}

fn test_wave50_binder_invariants_and_traversal() {
	// Verify identifier layout invariant relied on by bind_identifier_child
	assert ast.kind_to_class[int(ast.SyntaxKind.identifier)] == 1
	assert ast.slot_text[1] == 0

	// Verify UnmanagedMapU32.set_nonzero + rehash
	mut um := binder.new_unmanaged_map_u32(4)
	defer {
		um.free()
	}
	for i := u32(1); i <= 100; i++ {
		um.set_nonzero(i * 3, i * 17)
	}
	for i := u32(1); i <= 100; i++ {
		assert um.get_or_zero(i * 3) == i * 17
	}
	um.set_nonzero(300, 999)
	assert um.get_or_zero(300) == 999

	// Verify Binder across 0/1/multi-stmt blocks, function hoisting, default exports, this/super/#priv, and .d.ts
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	ts_src := '
		function emptyBlk() {}
		function oneStmt() { const a = 1; }
		function oneFnStmt() { function inner() {} }
		function noFnMany() { const x = 1; const y = x + 2; return y; }
		function onlyNonFnPlusFn() { const z = hoisted(); function hoisted() { return 42; } }
		function multiFn() {
			const a = f1() + f2();
			function f1() { return 1; }
			function f2() { return 2; }
			return a;
		}
		class Base { m() { return this; } }
		class Sub extends Base {
			#priv = 1;
			getVal() { return super.m(); }
		}
		export default function defFn(awaitArg?: number) { return awaitArg ?? 0; }
	'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'binder_w50.ts'
		path:      '/binder_w50.ts'
	}, ts_src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	defer {
		bf.free()
	}
	assert bf.bind_diagnostics.len == 0
	assert bf.symbols.count() >= 14
	assert bf.lookup_export(bf.symbol, 'default') != mem.nil_symbol_id

	// Verify .d.ts skip_flow + passthrough path
	dts_src := '
		export interface Props { a: string; b: number; }
		export declare function make(p: Props): Props | undefined;
	'
	mut sf_dts := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'binder_w50.d.ts'
		path:      '/binder_w50.d.ts'
	}, dts_src, .ts, atoms, unsafe { nil })
	defer {
		sf_dts.free()
	}
	mut bf_dts := binder.bind_source_file(&sf_dts, mod.CompilerOptions{})
	defer {
		bf_dts.free()
	}
	assert bf_dts.bind_diagnostics.len == 0
	assert bf_dts.lookup_export(bf_dts.symbol, 'Props') != mem.nil_symbol_id
	assert bf_dts.lookup_export(bf_dts.symbol, 'make') != mem.nil_symbol_id
}
