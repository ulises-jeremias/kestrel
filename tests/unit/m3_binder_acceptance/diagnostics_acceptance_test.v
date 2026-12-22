module m3_binder_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn parse_and_bind_diag(file_name string, src string, sk ast.ScriptKind) (ast.SourceFileData, binder.BoundFile, &mem.AtomTable) {
	mut atoms := mem.new_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: file_name
		path:      '/proj/${file_name}'
	}, src, sk, atoms, unsafe { nil })
	bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	return sf, bf, atoms
}

fn count_code(bf &binder.BoundFile, code u32) int {
	mut n := 0
	for d in bf.bind_diagnostics {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_ts2300_duplicate_identifiers() {
	src := '
type Alias = number;
type Alias = string;

function dupParam(a: number, a: string) { return a; }

class DupMembers {
	m() {}
	m = 2;
	get acc() { return 1; }
	get acc() { return 2; }
}

namespace BadProto {
	export const prototype = 1;
}
class BadProto {}

const enum MixEnum { A = 1 }
enum MixEnum { B = 2 }
'
	mut sf, mut bf, mut atoms := parse_and_bind_diag('ts2300.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0

	// Duplicate type alias (2x), duplicate param (2x), method vs property (2x), duplicate getter (2x), static prototype (1x)
	assert count_code(&bf, 2300) >= 9
	// const enum + regular enum triggers TS2567
	assert count_code(&bf, 2567) >= 2

	// Verify diagnostic spans are non-empty and within source bounds
	for d in bf.bind_diagnostics {
		assert d.start >= 0
		assert d.length > 0
		assert int(d.start + d.length) <= src.len
	}

	bf.free()
	sf.free()
	atoms.free()
}

fn test_ts2451_block_scoped_redeclarations_let_const_using_await_using() {
	src := '
let l = 1;
let l = 2;

const c = 1;
var c = 2;

async function resourceTests(getRes: () => any) {
	using u = getRes();
	using u = getRes();

	await using au = getRes();
	const au = 1;

	// Shadowing in nested block must NOT produce TS2451
	let shadowed = 10;
	{
		let shadowed = 20;
		const c = 30;
		using u = getRes();
		await using au = getRes();
		void (shadowed + c + Number(u) + Number(au));
	}
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_diag('ts2451.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0

	// 4 pairs of redeclarations in outer scopes => 8 diagnostics (2 per pair)
	assert count_code(&bf, 2451) == 8

	bf.free()
	sf.free()
	atoms.free()
}

fn test_ts2567_enum_merging_conflicts() {
	src := '
enum E1 { A }
class E1 {}

enum E2 { A }
function E2() {}

const enum CE { X = 1 }
namespace CE {
	export const runtimeVal = 42;
}

// Allowed: const enum + uninstantiated namespace (types only)
const enum ValidCE { Y = 1 }
namespace ValidCE {
	export interface Meta { ok: boolean; }
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_diag('ts2567.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0

	// E1 (enum+class), E2 (enum+function), CE (const enum + value namespace) => 3 conflict pairs = 6 diagnostics
	assert count_code(&bf, 2567) == 6

	bf.free()
	sf.free()
	atoms.free()
}

fn test_ts2528_multiple_default_exports() {
	src1 := '
export default class First {}
export default class Second {}
export default class Third {}
'
	mut sf1, mut bf1, mut atoms1 := parse_and_bind_diag('ts2528_a.ts', src1, .ts)
	assert sf1.parse_diagnostics.len == 0
	assert count_code(&bf1, 2528) >= 3

	mut has_2752 := false
	mut has_2753 := false
	for d in bf1.bind_diagnostics {
		if d.code == 2528 {
			for r in d.related {
				if r.code == 2752 {
					has_2752 = true
				}
				if r.code == 2753 {
					has_2753 = true
				}
			}
		}
	}
	assert has_2752
	assert has_2753

	bf1.free()
	sf1.free()
	atoms1.free()

	// Mixing `export default expr` and `export { x as default }`
	src2 := '
const x = 1;
export default x;
export { x as default };
'
	mut sf2, mut bf2, mut atoms2 := parse_and_bind_diag('ts2528_b.ts', src2, .ts)
	assert sf2.parse_diagnostics.len == 0
	assert count_code(&bf2, 2528) == 2

	bf2.free()
	sf2.free()
	atoms2.free()
}

fn test_ts1100_and_strict_mode_eval_arguments_diagnostics() {
	// Script mode with strict checks in binder: TS1100 for eval/arguments in vars, params, catch, assignments, unary
	script_src := '
"use strict";
var eval = 1;
function arguments() {}
function fn(eval) {
	eval = 2;
	arguments++;
	++eval;
	try {} catch (arguments) {}
}
'
	mut sf1, mut bf1, mut atoms1 := parse_and_bind_diag('strict_script.ts', script_src, .ts)
	assert sf1.parse_diagnostics.len == 0
	// All 7 syntactic constructs produce TS1100 (catch clause parameter is checked on both catch_clause and variable_declaration -> 8)
	assert count_code(&bf1, 1100) == 8

	bf1.free()
	sf1.free()
	atoms1.free()

	// External module context uses TS1215, class context uses TS1210
	mod_src := '
export function f(eval: number) {
	let arguments = 1;
	return eval + arguments;
}
class C {
	m(eval: number) {
		eval = 2;
	}
}
'
	mut sf2, mut bf2, mut atoms2 := parse_and_bind_diag('strict_mod.ts', mod_src, .ts)
	assert sf2.parse_diagnostics.len == 0
	assert count_code(&bf2, 1215) == 2
	assert count_code(&bf2, 1210) == 2

	bf2.free()
	sf2.free()
	atoms2.free()

	// Pattern ambient modules with >1 '*' (e.g. "*/*.css") trigger TS5061
	pat_src := 'declare module "*/*.css" { export const styles: Record<string, string>; }'
	mut sf3, mut bf3, mut atoms3 := parse_and_bind_diag('badpat.d.ts', pat_src, .ts)
	assert sf3.parse_diagnostics.len == 0
	assert count_code(&bf3, 5061) == 1
	bf3.free()
	sf3.free()
	atoms3.free()
}
