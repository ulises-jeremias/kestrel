module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w41_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w41_check(name string, src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w41_strict_opts()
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

fn w41_bind_diag_codes(name string, src string, opts tsmod.CompilerOptions) []u32 {
	atoms := mem.new_atom_table()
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
	mut bf := binder.bind_source_file(sf_ptr, opts)
	mut codes := []u32{cap: bf.bind_diagnostics.len}
	for d in bf.bind_diagnostics {
		codes << d.code
	}
	bf.free()
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
	return codes
}

fn w41_has_code(res checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_w41_flow_ref_cache_identifier_and_property_chain_narrowing() {
	src := '
		type Box = { kind: "a"; val: string } | { kind: "b"; count: number };
		function process(x: string | number, box: Box): number {
			if (typeof x === "string") {
				const a = x.length;
				const b = x.length;
				const c = x.toUpperCase();
				if (box.kind === "b") {
					return a + b + c.length + box.count;
				}
				return box.val.length + a;
			}
			return x + 1;
		}
	'
	res := w41_check('w41_ref_cache.ts', src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w41_sym_flow_meta_definite_assignment_and_destructuring() {
	// Uninitialized let triggers TS2454; for..of / destructuring / initialized let / const do not.
	uninit_src := '
		function bad(): number {
			let missing: number;
			return missing;
		}
	'
	res_bad := w41_check('w41_uninit.ts', uninit_src)
	assert w41_has_code(res_bad, 2454), 'expected TS2454, got ${res_bad.diagnostics}'

	ok_src := '
		function good(items: { a: number; b: string }[]): number {
			let sum = 0;
			const bias = 1;
			let assignedLater: number;
			assignedLater = 10;
			for (const item of items) {
				const { a, b } = item;
				sum += a + b.length;
			}
			return sum + bias + assignedLater;
		}
	'
	res_ok := w41_check('w41_init_ok.ts', ok_src)
	assert !w41_has_code(res_ok, 2454), 'unexpected TS2454: ${res_ok.diagnostics}'
	assert res_ok.diagnostics.len == 0, 'unexpected diagnostics: ${res_ok.diagnostics}'
}

fn test_w41_flow_container_outer_captured_closure_narrowing_and_reassignment() {
	// Outer variable reassigned across closure must NOT stay permanently narrowed inside nested closure,
	// whereas non-reassigned narrowed variable via flow_container check preserves narrowing cleanly.
	src := '
		function capturedReadOnly(x: string | number): () => number {
			if (typeof x === "string") {
				return () => x.length;
			}
			return () => x + 1;
		}

		function capturedReassigned(x: string | number): () => number {
			if (typeof x === "string") {
				const fn1 = () => x.length;
				x = 42;
				return fn1;
			}
			return () => 0;
		}
	'
	res := w41_check('w41_closure_flow.ts', src)
	// capturedReadOnly is valid; capturedReassigned sees x possibly string | number inside fn1 -> TS2339 on .length.
	assert w41_has_code(res, 2339), 'expected TS2339 on reassigned captured variable, got ${res.diagnostics}'
	mut err_count := 0
	for d in res.diagnostics {
		if d.code == 2339 {
			err_count++
		}
	}
	assert err_count == 1, 'expected exactly 1 TS2339, got ${res.diagnostics}'
}

fn test_w41_large_file_outer_captured_closure_ternary_narrowing() {
	mut pad := ''
	for i in 0 .. 25 {
		pad += 'function _pad${i}(z: number) { if (z > ${i}) return z + 1; return z; }\n'
	}
	src := pad + r'
		interface Identity {
			displayName?: string | null;
			owner?: string;
			name?: string;
			provider: string;
			webUrl?: string;
			locator: { remoteUrl: string };
		}
		function makeUrls(project?: { repositoryIdentity?: Identity }) {
			const identity = project?.repositoryIdentity;
			if (!project || !identity) return null;
			const repository = identity.displayName ?? (identity.owner && identity.name ? `${identity.owner}/${identity.name}` : null);
			if (repository === null) return null;
			const kind = identity.provider;
			return {
				webUrl: (num: number) =>
					kind === "forgejo" && identity.webUrl
						? `${identity.webUrl}/pulls/${num}`
						: [kind, repository, num, identity.locator.remoteUrl],
			};
		}
	'
	res := w41_check('w41_large_closure_ternary.ts', src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w41_ts2480_let_in_let_or_const_declarations() {
	strict_opts := w41_strict_opts()
	non_strict_opts := tsmod.CompilerOptions{
		strict:        .ts_false
		always_strict: .ts_false
	}

	codes_const := w41_bind_diag_codes('const_let.ts', 'const x = 50, let = 5;', non_strict_opts)
	assert 2480 in codes_const, 'expected TS2480 in const declaration, got ${codes_const}'

	codes_let := w41_bind_diag_codes('let_let.ts', 'let x = 50, let = 5;', non_strict_opts)
	assert 2480 in codes_let, 'expected TS2480 in let declaration, got ${codes_let}'

	codes_strict_const := w41_bind_diag_codes('strict_const_let.ts', 'const x = 50, let = 5;',
		strict_opts)
	assert 2480 in codes_strict_const, 'expected TS2480 in strict const declaration, got ${codes_strict_const}'

	// `var let = 1;` in non-strict mode must NOT emit TS2480.
	codes_var := w41_bind_diag_codes('var_let.ts', 'var let = 1;', non_strict_opts)
	assert 2480 !in codes_var, 'did not expect TS2480 in non-strict var declaration, got ${codes_var}'
}

fn test_w41_parallel_program_env_merge_many_files() {
	atoms := mem.new_atom_table()
	opts := w41_strict_opts()
	file_count := 120
	mut sfs := []&ast.SourceFileData{cap: file_count}
	mut bfs := []&binder.BoundFile{cap: file_count}
	for i in 0 .. file_count {
		name := 'w41_mod_${i}.ts'
		src := '
			export interface Item${i} { id: number; label: string; }
			export function makeItem${i}(id: number): Item${i} {
				return { id, label: "ok" };
			}
			export const count${i}: number = ${i};
		'
		sk := ast.script_kind_from_file_name(name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, sk, atoms, unsafe { nil })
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
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .parallel
		checker_count: 4
	})
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
	env.free()
	for i in 0 .. file_count {
		unsafe {
			bfs[i].free()
			free(bfs[i])
			sfs[i].free()
			free(sfs[i])
		}
	}
	atoms.free()
}
