module main

import src.ast
import src.mem
import src.parser

fn test_w67_shared_handle_set_and_pair_map_base_block_lifecycle() {
	// Exercise grow from base_block (gen=0) to heap shards (gen>=1) and shrink()
	mut set := mem.new_shared_handle_set(64)
	mut pmap := mem.new_shared_pair_map(64)
	defer {
		set.free()
		pmap.free()
	}

	// Insert into just a few shards, then grow some past gen=0
	for i in 1 .. 600 {
		h := u32(i * 2654435761)
		id := set.find_or_insert_ctx(h, voidptr(&i), fn (ctx voidptr, existing u32) bool {
			return existing == u32(unsafe { *(&int(ctx)) } * 3 + 1)
		}, fn (ctx voidptr) u32 {
			return u32(unsafe { *(&int(ctx)) } * 3 + 1)
		})
		assert id == u32(i * 3 + 1)

		// Second lookup must return existing without calling alloc_fn
		id2 := set.find_or_insert_ctx(h, voidptr(&i), fn (ctx voidptr, existing u32) bool {
			return existing == u32(unsafe { *(&int(ctx)) } * 3 + 1)
		}, fn (ctx voidptr) u32 {
			panic('unexpected alloc on duplicate')
		})
		assert id2 == id

		k := (u64(i) << 32) | u64(i ^ 0xa5a5)
		assert pmap.insert_or_get(k, u32(i + 10)) == u32(i + 10)
		assert (pmap.get(k) or { u32(0) }) == u32(i + 10)
	}
	assert set.count() == 599
	assert pmap.count() == 599

	// Shrink must migrate cleanly without double-freeing gen=0 base_block
	set.shrink()
	pmap.shrink()
	assert set.count() == 599
	assert pmap.count() == 599
	for i in 1 .. 600 {
		h := u32(i * 2654435761)
		assert set.contains(h, u32(i * 3 + 1))
		k := (u64(i) << 32) | u64(i ^ 0xa5a5)
		assert (pmap.get(k) or { u32(0) }) == u32(i + 10)
	}
}

fn test_w67_atom_short_words_and_scanner_spaces() {
	samples := ['a', 'ab', 'abc', 'abcd', 'class', 'return', 'length8x', 'nineChars', 'twelveChars!',
		'sixteenByteName!']
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	for s in samples {
		buf := unsafe { s.str.vbytes(s.len) }
		lo, hi := mem.load_short_words(buf, 0, s.len)
		h0 := mem.hash_short_words_32(lo, hi, s.len)
		h1, b0, b1 := mem.hash_and_words_short_32(lo, hi, s.len)
		assert h0 == h1
		assert h0 == mem.hash_string_32(s)
		atoms.prefetch_shard_for_hash(h1)
		id1 := atoms.intern_short_words_with_hash(unsafe { &u8(s.str) }, s.len, h1, b0,
			b1)
		id2 := atoms.intern(s)
		assert id1 == id2
		assert atoms.text(id1) == s
	}

	// Verify >32B space/tab SIMD indent skipping and identifier cache parity
	long_indent := ' \t \t    \t\t    \t    \t\t        \t   '
	code := '${long_indent}const alphaBetaGamma = 1;\n${long_indent}return alphaBetaGamma;\n'
	idx := mem.skip_spaces_tabs_simd(unsafe { code.str.vbytes(code.len) }, 0, code.len)
	assert code[idx..].starts_with('const ')
}

fn test_w67_parser_outlined_object_call_primary_paths() {
	code := "
const req = require('./dep');
const obj = {
	shorthand,
	a: 1,
	async *gen<T>(x: T): Promise<T> { return x; },
	get prop() { return 1; },
	set prop(v: number) {},
	...rest,
};
const inst = new Box<string>('ok');
const meta = import.meta.url;
const dyn = import('./mod');
type TMap = { readonly [k: string]: number; m<U>(u: U): U; p?: boolean };
"
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: '/tmp/sample_w67.js'
	}, code, .js)
	assert sf.parse_diagnostics.len == 0
	assert sf.imports.len >= 2
	mut has_dep := false
	mut has_mod := false
	for imp in sf.imports {
		txt := sf.tree.literal_text(imp)
		if txt == './dep' {
			has_dep = true
		} else if txt == './mod' {
			has_mod = true
		}
	}
	assert has_dep
	assert has_mod
	sf.free()
}
