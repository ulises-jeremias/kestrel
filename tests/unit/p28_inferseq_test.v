module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p28_strict_opts() tsmod.CompilerOptions {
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

fn p28_check(name string, src string, mode checker.CheckExecutionMode, workers int) []diag.Diagnostic {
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
	opts := p28_strict_opts()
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

fn p28_fmt_diags(diags []diag.Diagnostic) string {
	mut parts := []string{cap: diags.len}
	for d in diags {
		parts << 'TS${d.code}@${d.start}'
	}
	return parts.join(', ')
}

fn p28_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_p28_inferseq_wim_helpers() {
	assert checker.wim_long_target_check_for_test()
	assert checker.wim_key_parity_check_for_test()
}

fn test_p28_inferseq_overflow_ctx_depth_gt_6() {
	// Nested generic calls deeper than inf_ctx_pool[6] exercise overflow InferenceContext
	// creation with memo_walk_seq enabled (1 instead of 255), verifying repeated union/conditional
	// walks remain exact in both single-threaded and --fast modes.
	src := '
type Ev =
	| { t: "a"; v: 1 }
	| { t: "b"; v: 2 }
	| { t: "c"; v: 3 }
	| { t: "d"; v: 4 }
	| { t: "e"; v: 5 }
	| { t: "f"; v: 6 }
	| { t: "g"; v: 7 }
	| { t: "h"; v: 8 };

type EvOf<K extends Ev["t"]> = K extends any ? (Ev extends infer U ? (U extends { t: K } ? U : never) : never) : never;

interface Wrap<A, B> {
	readonly first: A;
	readonly second: B;
}

declare function chain<A, B>(a: A, f: (x: A) => B): Wrap<A, B>;
declare function mk<K extends Ev["t"]>(t: K, v: EvOf<K>["v"]): EvOf<K>;

export function runOverflow(): void {
	const ok = chain(mk("a", 1), (a1) =>
		chain(mk("b", 2), (a2) =>
			chain(mk("c", 3), (a3) =>
				chain(mk("d", 4), (a4) =>
					chain(mk("e", 5), (a5) =>
						chain(mk("f", 6), (a6) =>
							chain(mk("g", 7), (a7) =>
								chain(mk("h", 8), (a8) =>
									chain(mk("a", 1), (_a9) => [a1, a2, a3, a4, a5, a6, a7, a8])
								)
							)
						)
					)
				)
			)
		)
	);
	const bad = chain(mk("a", 1), (a1) =>
		chain(mk("b", 2), (a2) =>
			chain(mk("c", 3), (a3) =>
				chain(mk("d", 4), (a4) =>
					chain(mk("e", 5), (a5) =>
						chain(mk("f", 6), (a6) =>
							chain(mk("g", 7), (a7) =>
								chain(mk("a", 2), (_a8) => [a1, a2, a3, a4, a5, a6, a7])
							)
						)
					)
				)
			)
		)
	);
	void [ok, bad];
}
'
	d_st := p28_check('p28_ovf.ts', src, .single_threaded, 1)
	assert p28_count_code(d_st, 2345) == 1, 'ST: ${p28_fmt_diags(d_st)}'
	assert d_st.len == 1, 'ST total: ${p28_fmt_diags(d_st)}'

	d_fast := p28_check('p28_ovf.ts', src, .fast, 4)
	assert p28_count_code(d_fast, 2345) == 1, 'fast: ${p28_fmt_diags(d_fast)}'
	assert d_fast.len == 1, 'fast total: ${p28_fmt_diags(d_fast)}'
}

fn test_p28_inferseq_many_walks_past_u8_limit() {
	// Drives >280 repeated subwalks inside a single infer_types call so memo_walk_seq
	// advances cleanly past 254 without saturating or wrapping into 255/0/1.
	mut lines := []string{}
	lines << 'type Ev = { t: "a"; v: 1 } | { t: "b"; v: 2 } | { t: "c"; v: 3 } | { t: "d"; v: 4 } | { t: "e"; v: 5 } | { t: "f"; v: 6 };'
	lines << 'type Box<T> = { readonly x: T; readonly y: T };'
	lines << 'type Holder<T> = {'
	for i in 0 .. 280 {
		lines << '\tf${i}: Box<T>;'
	}
	lines << '};'
	lines << 'declare function collect<T>(h: Holder<T>): T;'
	lines << 'declare const ev: Ev;'
	lines << 'const good: Ev = collect({'
	for i in 0 .. 280 {
		lines << '\tf${i}: { x: ev, y: ev },'
	}
	lines << '});'
	lines << 'const bad: number = collect({'
	for i in 0 .. 280 {
		if i == 270 {
			lines << '\tf${i}: { x: "oops", y: "oops" },'
		} else {
			lines << '\tf${i}: { x: ev, y: ev },'
		}
	}
	lines << '});'
	lines << 'void [good, bad];'
	src := lines.join('\n')

	d_st := p28_check('p28_many.ts', src, .single_threaded, 1)
	assert p28_count_code(d_st, 2322) == 3, 'ST: ${p28_fmt_diags(d_st)}'
	assert d_st.len == 3, 'ST total: ${p28_fmt_diags(d_st)}'

	d_fast := p28_check('p28_many.ts', src, .fast, 4)
	assert p28_count_code(d_fast, 2322) == 3, 'fast: ${p28_fmt_diags(d_fast)}'
	assert d_fast.len == 3, 'fast total: ${p28_fmt_diags(d_fast)}'
}
