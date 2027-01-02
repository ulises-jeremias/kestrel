module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p27_wpe_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2015
		module:                .commonjs
	}
}

fn p27_wpe_check(name string, src string) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
	}, src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	opts := p27_wpe_strict_opts()
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved)
	mut res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	mut out := []diag.Diagnostic{len: res.diagnostics.len}
	for i, d in res.diagnostics {
		out[i] = d
	}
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
	return out
}

fn p27_wpe_fmt_diags(diags []diag.Diagnostic) string {
	mut parts := []string{cap: diags.len}
	for d in diags {
		parts << 'TS${d.code}@${d.start}'
	}
	return parts.join(', ')
}

fn p27_wpe_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_p27_wpe_long_target_bloom_and_threshold() {
	assert checker.wim_long_target_check_for_test()
	assert checker.wim_key_parity_check_for_test()
}

fn test_p27_wpe_repeated_union_conditional_inference_parity() {
	// Exercises repeated long (>16-step) contextual union -> conditional walks alongside
	// short (<16-step) generic calls to confirm zero false hits or missed diagnostics.
	src := '
type Ev =
	| { t: "a"; v: 1 }
	| { t: "b"; v: 2 }
	| { t: "c"; v: 3 }
	| { t: "d"; v: 4 }
	| { t: "e"; v: 5 }
	| { t: "f"; v: 6 }
	| { t: "g"; v: 7 }
	| { t: "h"; v: 8 }
	| { t: "i"; v: 9 }
	| { t: "j"; v: 10 };

type EvOf<K extends Ev["t"]> = K extends any ? (Ev extends infer U ? (U extends { t: K } ? U : never) : never) : never;

declare function shortId<T>(x: T): T;
declare function mk<K extends Ev["t"]>(t: K, v: EvOf<K>["v"]): EvOf<K>;

const s1: number = shortId(42);
const s2: string = shortId("hi");
const s3: boolean = shortId(true);
const badShort: number = shortId("nope");

const arr: Ev[] = [
	mk("a", 1),
	mk("b", 2),
	mk("c", 3),
	mk("d", 4),
	mk("e", 5),
	mk("f", 6),
	mk("g", 7),
	mk("h", 8),
	mk("i", 9),
	mk("j", 10),
	mk("a", 1),
	mk("b", 2),
	mk("c", 3),
	mk("d", 4),
	mk("a", 2),
];
'
	diags := p27_wpe_check('p27_wpe.ts', src)
	assert p27_wpe_count_code(diags, 2322) == 1, p27_wpe_fmt_diags(diags)
	assert p27_wpe_count_code(diags, 2345) == 1, p27_wpe_fmt_diags(diags)
}
