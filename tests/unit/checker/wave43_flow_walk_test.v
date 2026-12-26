module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w43_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w43_check(name string, src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w43_strict_opts()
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

fn w43_has_code(res checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_w43_flow_walk_sub_memo_across_calls_and_assignments() {
	src := '
		function sideEffect(n: number): number {
			return n + 1;
		}
		function pick(x: string | number | null): number {
			if (x === null) {
				return 0;
			}
			const a = typeof x === "string" ? x.length : sideEffect(x);
			if (typeof x === "string") {
				const b = sideEffect(a);
				const c = x.length;
				const d = sideEffect(b + c);
				const e = x.toUpperCase().length;
				return d + e;
			}
			const f = sideEffect(x);
			return x + f;
		}
	'
	res := w43_check('w43_sub_memo.ts', src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w43_loop_and_reassignment_do_not_poison_sub_memo() {
	src := '
		function loopNarrow(cond: boolean, init: string | number): number {
			let cur: string | number = init;
			let acc = 0;
			if (typeof cur === "string") {
				while (cond) {
					acc += cur.length;
					cur = 123;
					cond = false;
				}
				return acc + cur.length;
			}
			return acc;
		}
	'
	res := w43_check('w43_loop_memo.ts', src)
	// Inside loop after cur = 123 and after loop exit, cur can be number -> TS2339 on .length.
	assert w43_has_code(res, 2339), 'expected TS2339 after loop reassignment, got ${res.diagnostics}'
}

fn test_w43_overload_ts2454_raw_flow_memo() {
	src := '
		function fmt(v: string): number;
		function fmt(v: number): number;
		function fmt(v: string | number): number {
			return typeof v === "string" ? v.length : v;
		}
		function run(flag: boolean): number {
			let missing: number;
			if (flag) {
				const k = fmt(missing);
				return k + missing;
			}
			return 0;
		}
	'
	res := w43_check('w43_ts2454_memo.ts', src)
	assert w43_has_code(res, 2454), 'expected TS2454, got ${res.diagnostics}'
}

fn test_w43_discriminant_atom_and_truthiness_narrowing() {
	src := '
		type Base = { id: string; tag: string };
		type KindA = Base & { kind: "a"; payload: { len: number }; note?: string };
		type KindB = Base & { kind: "b"; count: number };
		type KindC = Base & { kind: "c"; items: string[] };
		type UnionItem = KindA | KindB | KindC;

		function inspect(item: UnionItem | null, opt?: KindA | KindB): number {
			if (item?.kind === "a") {
				return item.payload.len;
			}
			if (item && "count" in item && item.kind === "b") {
				return item.count;
			}
			if (opt && opt.kind === "a") {
				return opt.payload.len;
			}
			return 0;
		}

		type TruthyObj = { kind: "x"; meta: { score: number } } | { kind: "y"; meta?: undefined; other: string };
		function checkObjProp(v: TruthyObj): number {
			if (v.meta) {
				return v.meta.score;
			}
			if (v.kind === "y") {
				return v.other.length;
			}
			return 0;
		}
	'
	res := w43_check('w43_discriminant_atom.ts', src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
