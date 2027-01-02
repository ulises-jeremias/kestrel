module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p29h_strict_opts() tsmod.CompilerOptions {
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

fn p29h_check(name string, src string, mode checker.CheckExecutionMode, workers int) []diag.Diagnostic {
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
	opts := p29h_strict_opts()
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved)
	mut res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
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

fn p29h_fmt_diags(diags []diag.Diagnostic) string {
	mut parts := []string{cap: diags.len}
	for d in diags {
		parts << 'TS${d.code}@${d.start}'
	}
	parts.sort()
	return parts.join(', ')
}

fn p29h_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_p29h_self_duplicate_cov_and_contra_commits_and_replay() {
	// Drives long (>16-step) walks that repeatedly infer the same candidate type in both
	// covariant and contravariant positions, ensuring dropping false memo_ext_hit on
	// candidate duplicates preserves exact inference across repeated memo replays.
	mut lines := []string{}
	lines << 'interface WideDup<T> {'
	for i in 0 .. 20 {
		lines << '\tc${i}: { readonly v: T; readonly k: ${i} };'
		lines << '\tf${i}: (x: T) => number;'
	}
	lines << '}'
	lines << 'declare function inferDup<T>(x: WideDup<T>): T;'
	lines << 'declare const srcStr: { ' +
		[]string{len: 20, init: 'c${index}: { readonly v: string; readonly k: ${index} }; f${index}: (x: string) => number;'}.join(' ') +
		' };'
	lines << 'declare const srcNum: { ' +
		[]string{len: 20, init: 'c${index}: { readonly v: number; readonly k: ${index} }; f${index}: (x: number) => number;'}.join(' ') +
		' };'
	lines << 'export function runDup(): void {'
	// Repeat calls to warm long_targets, commit memo entry, and replay.
	lines << '\tconst s1: string = inferDup(srcStr);'
	lines << '\tconst s2: string = inferDup(srcStr);'
	lines << '\tconst s3: string = inferDup(srcStr);'
	lines << '\tconst n1: number = inferDup(srcNum);'
	lines << '\tconst n2: number = inferDup(srcNum);'
	lines << '\tconst badS: number = inferDup(srcStr);'
	lines << '\tconst badN: string = inferDup(srcNum);'
	lines << '\tvoid [s1, s2, s3, n1, n2, badS, badN];'
	lines << '}'
	src := lines.join('\n')

	d_st := p29h_check('p29h_dup.ts', src, .single_threaded, 1)
	d_fast := p29h_check('p29h_dup.ts', src, .fast, 4)
	assert p29h_count_code(d_st, 2322) == 2, 'ST: ${p29h_fmt_diags(d_st)}'
	assert d_st.len == 2, 'ST total: ${p29h_fmt_diags(d_st)}'
	assert p29h_fmt_diags(d_st) == p29h_fmt_diags(d_fast), 'ST vs fast: ${p29h_fmt_diags(d_st)} vs ${p29h_fmt_diags(d_fast)}'
}

fn test_p29h_prior_noop_hit_does_not_poison_blind_slot() {
	// Ensures a prior-candidate walk whose candidates already cover every inferred candidate
	// (has_prior=true, delta_len=0) never poisons the blind (!has_prior) memo slot and
	// still sets memo_param_hit when replayed inside an enclosing recording walk.
	mut lines := []string{}
	lines << 'interface BigShape<T> {'
	for i in 0 .. 22 {
		lines << '\tp${i}: { readonly tag: ${i}; readonly val: T };'
	}
	lines << '}'
	lines << 'interface Wrapper<T> {'
	lines << '\tseed: T;'
	lines << '\tshape: BigShape<T>;'
	lines << '\textra: { readonly a: number; readonly b: string };'
	lines << '}'
	lines << 'declare function combine<T>(seed: T, shape: BigShape<T>): T;'
	lines << 'declare function wrap<T>(w: Wrapper<T>): T;'
	lines << 'declare const shapeStr: BigShape<string>;'
	lines << 'declare const shapeNum: BigShape<number>;'
	lines << 'declare const wrapNum: { seed: number; shape: BigShape<number>; extra: { readonly a: number; readonly b: string } };'
	lines << 'declare const wrapStr: { seed: string; shape: BigShape<string>; extra: { readonly a: number; readonly b: string } };'
	lines << 'export function runPrior(): void {'
	// First warm with prior T = string and matching shapeStr (delta_len == 0).
	lines << '\tconst a1: string = combine("x", shapeStr);'
	lines << '\tconst a2: string = combine("x", shapeStr);'
	lines << '\tconst a3: string = combine("x", shapeStr);'
	// Now call with different prior T = number (must infer number, never hit blind no-op).
	lines << '\tconst b1: number = combine(1, shapeNum);'
	lines << '\tconst b2: number = combine(1, shapeNum);'
	// Mismatched shape vs seed must fail cleanly.
	lines << '\tconst bad1: number = combine("x", shapeStr);'
	lines << '\tconst bad2: string = combine(1, shapeNum);'
	// Nested wrapper exercises outer walk replaying inner has_prior no-op slot.
	lines << '\tconst w1: number = wrap(wrapNum);'
	lines << '\tconst w2: string = wrap(wrapStr);'
	lines << '\tconst w3: number = wrap(wrapNum);'
	lines << '\tconst wBad: string = wrap(wrapNum);'
	lines << '\tvoid [a1, a2, a3, b1, b2, bad1, bad2, w1, w2, w3, wBad];'
	lines << '}'
	src := lines.join('\n')

	d_st := p29h_check('p29h_prior.ts', src, .single_threaded, 1)
	d_fast := p29h_check('p29h_prior.ts', src, .fast, 4)
	assert p29h_count_code(d_st, 2322) == 3, 'ST: ${p29h_fmt_diags(d_st)}'
	assert d_st.len == 3, 'ST total: ${p29h_fmt_diags(d_st)}'
	assert p29h_fmt_diags(d_st) == p29h_fmt_diags(d_fast), 'ST vs fast: ${p29h_fmt_diags(d_st)} vs ${p29h_fmt_diags(d_fast)}'
}

fn test_p29h_union_collapse_and_prior_candidates_sound() {
	// Checks union-source candidate collapsing (track_u) combined with repeated walks
	// that start with prior candidates and duplicate union members.
	mut lines := []string{}
	lines << 'interface UnionTarget<T> {'
	for i in 0 .. 20 {
		lines << '\tm${i}: { readonly id: ${i}; readonly payload: T };'
	}
	lines << '}'
	lines << 'declare function collectU<T>(seed: T, t: UnionTarget<T>): T;'
	lines << 'declare const uSrcA: { ' +
		[]string{len: 20, init: 'm${index}: { readonly id: ${index}; readonly payload: "a" | "b" };'}.join(' ') +
		' };'
	lines << 'declare const uSrcB: { ' +
		[]string{len: 20, init: 'm${index}: { readonly id: ${index}; readonly payload: "b" | "c" };'}.join(' ') +
		' };'
	lines << 'export function runUnion(): void {'
	lines << '\tconst r1: "a" | "b" = collectU("a" as "a", uSrcA);'
	lines << '\tconst r2: "a" | "b" = collectU("a" as "a", uSrcA);'
	lines << '\tconst r3: "a" | "b" | "c" = collectU("a" as "a", uSrcB);'
	lines << '\tconst rBad: "a" = r1;'
	lines << '\tvoid [r1, r2, r3, rBad];'
	lines << '}'
	src := lines.join('\n')

	d_st := p29h_check('p29h_union.ts', src, .single_threaded, 1)
	d_fast := p29h_check('p29h_union.ts', src, .fast, 4)
	assert p29h_count_code(d_st, 2322) == 1, 'ST 2322: ${p29h_fmt_diags(d_st)}'
	assert p29h_count_code(d_st, 2345) == 1, 'ST 2345: ${p29h_fmt_diags(d_st)}'
	assert d_st.len == 2, 'ST total: ${p29h_fmt_diags(d_st)}'
	assert p29h_fmt_diags(d_st) == p29h_fmt_diags(d_fast), 'ST vs fast: ${p29h_fmt_diags(d_st)} vs ${p29h_fmt_diags(d_fast)}'
}
