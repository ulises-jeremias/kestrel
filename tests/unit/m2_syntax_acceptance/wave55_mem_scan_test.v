module m2_syntax_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser
import src.scanner

fn test_wave55_atom_lockfree_lengths_and_concurrent_lookup() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	lengths := [1, 2, 3, 4, 5, 7, 8, 9, 12, 16, 17, 24, 32, 48]
	mut names := []string{}
	mut expected := []mem.AtomId{}
	for k, n in lengths {
		mut chars := []u8{len: n}
		for j in 0 .. n {
			chars[j] = u8(`a` + ((k + j) % 26))
		}
		s := chars.bytestr()
		names << s
		expected << atoms.intern(s)
		// Also probe prefix/suffix mutations that differ only at middle or end bytes.
		if n >= 4 {
			mut mutated := chars.clone()
			mutated[n / 2] = u8(`0` + (k % 10))
			ms := mutated.bytestr()
			names << ms
			expected << atoms.intern(ms)
		}
	}
	for i, name in names {
		assert atoms.intern(name) == expected[i]
		assert atoms.get(name) or { mem.empty_atom_id } == expected[i]
		assert atoms.text_view(expected[i]) == name
	}
	// Concurrent readers + writers hitting 4..7, 8..16, and <4/>16 lockfree paths.
	mut threads := []thread{cap: 4}
	for tid in 0 .. 4 {
		threads << spawn fn [mut atoms, names, expected, tid] () {
			for round in 0 .. 3 {
				for i, name in names {
					assert atoms.intern(name) == expected[i]
					assert atoms.get(name) or { mem.empty_atom_id } == expected[i]
				}
				local := 'w55_t_${tid}_r_${round}_ident'
				id1 := atoms.intern(local)
				id2 := atoms.intern(local)
				assert id1 == id2
				assert atoms.text_view(id1) == local
			}
		}()
	}
	for t in threads {
		t.wait()
	}
}

fn test_wave55_scanner_identifier_alt_l0_and_eof_tail() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut nc := scanner.acquire_name_cache(atoms)
	defer {
		scanner.release_name_cache(mut nc, atoms)
	}
	// Repeat identifiers of lengths 1..20 plus a trailing EOF identifier (< 16 B from end).
	src := 'const alpha beta gammaDeltaEpsilon value promiseResult veryLongIdentifierNameHere\nx y _z \$a1 eofTail'
	mut s := scanner.Scanner{}
	scanner.init_scanner_into_with_cache(mut s, src, .standard, .es_next, atoms, nc)
	mut toks := []string{}
	mut kinds := []ast.SyntaxKind{}
	for {
		tok := s.scan()
		if tok == .end_of_file {
			break
		}
		kinds << tok
		toks << atoms.text_view(s.token_atom())
	}
	assert kinds[0] == .const_keyword
	assert kinds[1] == .identifier
	assert toks[1] == 'alpha'
	assert toks[toks.len - 1] == 'eofTail'

	// Re-scan to verify warmed L0 + short 2-way cache hit & alt swap paths match cleanly.
	mut s2 := scanner.Scanner{}
	scanner.init_scanner_into_with_cache(mut s2, src, .standard, .es_next, atoms, nc)
	mut idx := 0
	for {
		tok := s2.scan()
		if tok == .end_of_file {
			break
		}
		assert tok == kinds[idx]
		assert atoms.text_view(s2.token_atom()) == toks[idx]
		idx++
	}
	assert idx == kinds.len
}

fn test_wave55_binder_uninit_ref_and_nameresolver_scopes() {
	src := '
export interface GenericBox<T> { value: T }
export class Outer<U> {
	method<V>(x: U, y: V) {
		type Local<W> = W extends infer R ? R : never;
		const z = x;
		return [z, y];
	}
}
export enum Color { Red, Blue }
export default function mainFn(p: number) { return p; }
'
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	opts := mod.CompilerOptions{}
	mut sf := ast.SourceFileData{}
	parser.parse_source_file_into(mut sf, ast.SourceFileParseOptions{
		file_name: 'wave55_scope.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.tree.free()
	}
	mut bf := binder.BoundFile{}
	binder.bind_source_file_into_uninit_ref(mut bf, &sf, &opts)
	defer {
		bf.free()
	}
	assert bf.symbol != mem.nil_symbol_id
	assert bf.symbols.count() > 0

	nr := binder.new_name_resolver(&bf, opts, binder.nil_symbol_table_id)
	def_sym := nr.resolve_atom(sf.root, atoms.intern('mainFn'), binder.sym_function)
	assert def_sym != mem.nil_symbol_id

	// Verify AstTree.init_ast_tree_sized_into dts hint path compiles & initializes cleanly.
	mut dts_tree := ast.AstTree{}
	ast.init_ast_tree_sized_into(mut dts_tree, 1024, 16, 32, 8, atoms)
	defer {
		dts_tree.free()
	}
	assert dts_tree.list_metas.len == 2
}
