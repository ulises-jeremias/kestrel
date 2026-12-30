module main

import os
import src.ast
import src.binder
import src.checker
import src.diag
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

struct P11IOFile {
	name string
	src  string
}

fn p11io_opts(unused_locals bool, unused_params bool) tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:               .ts_true
		strict_null_checks:   .ts_true
		no_implicit_any:      .ts_true
		no_unused_locals:     if unused_locals { .ts_true } else { .ts_false }
		no_unused_parameters: if unused_params { .ts_true } else { .ts_false }
		no_lib:               .ts_true
		target:               .esnext
		module:               .esnext
		module_resolution:    .bundler
		no_emit:              .ts_true
	}
}

fn p11io_check(files []P11IOFile, opts tsmod.CompilerOptions) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			key := if spec.starts_with('./') { spec[2..] } else { spec }
			for cand in [key, key + '.ts', key + '.d.ts', key + '/index.d.ts'] {
				if tfid := name_to_fid[cand] {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
					break
				}
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		mut mbf := unsafe { bfs[i] }
		mbf.free()
		unsafe {
			free(bfs[i])
		}
		mut msf := unsafe { sfs[i] }
		msf.free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res.diagnostics
}

fn diag_codes(diags []diag.Diagnostic) []u32 {
	mut out := []u32{cap: diags.len}
	for d in diags {
		out << d.code
	}
	out.sort()
	return out
}

fn test_unused_locals_and_exports() {
	diags := p11io_check([
		P11IOFile{
			name: 'a.ts'
			src:  '
				export const kept = 1;
				const usedLocal = 2;
				const unusedLocal = 3;
				const a = 1, b = 2;
				const [p, q] = [1, 2];
				const { r, s: _ok, ...rest } = { r: 1, s: 2, t: 3 };
				export const sum = usedLocal + rest.t;
				void a;
				function unusedFn() { return 1; }
				class UnusedClass {}
				interface UnusedIface { x: number }
				type UnusedType = string;
				enum UnusedEnum { A }
				declare namespace AmbientNs { const neverReported: number; }
			'
		},
	], p11io_opts(true, false))
	codes := diag_codes(diags)
	assert 6133 in codes // unusedLocal, b, unusedFn
	assert 6196 in codes // UnusedClass, UnusedIface, UnusedType, UnusedEnum
	assert 6198 in codes // [p, q]
	assert 6199 !in codes // a is used
	// r is ignored because rest sibling exists; _ok is ignored because property_name is present
	mut cnt_6133 := 0
	for c in codes {
		if c == 6133 {
			cnt_6133++
		}
	}
	assert cnt_6133 == 3, 'expected 3 TS6133 diagnostics, got ${diags}'
}

fn test_unused_all_var_decl_and_imports_and_aliases() {
	diags := p11io_check([
		P11IOFile{
			name: 'dep.ts'
			src:  'export const x = 1; export const y = 2; export const z = 3;'
		},
		P11IOFile{
			name: 'main.ts'
			src:  '
				import { x, y } from "./dep";
				import { z } from "./dep";
				const allA = 1, allB = 2;
				namespace OrigNs { export const v = 1; }
				export import AliasNs = OrigNs;
				const reExp = 42;
				export { reExp as exportedAlias };
				export const out = z;
			'
		},
	], p11io_opts(true, false))
	mut main_codes := []u32{}
	for d in diags {
		if d.file_name == 'main.ts' && (d.code == 6133 || d.code == 6192 || d.code == 6196 || d.code == 6199) {
			main_codes << d.code
		}
	}
	main_codes.sort()
	// import { x, y } -> 6192; const allA = 1, allB = 2 -> 6199; OrigNs used via AliasNs; reExp exported via export {}
	assert main_codes == [u32(6192), 6199], 'unexpected codes: ${main_codes} (${diags})'
}

fn test_unused_params_type_params_and_infer() {
	diags_off := p11io_check([
		P11IOFile{
			name: 'p.ts'
			src:  'export function f<T, U>(a: number, b: string) { return 1; } export type X<Z> = Z extends Array<infer R> ? 1 : 0;'
		},
	], p11io_opts(true, false))
	assert diag_codes(diags_off).len == 0

	diags_on := p11io_check([
		P11IOFile{
			name: 'p.ts'
			src:  'export function f<T, U>(a: number, _b: string) { return 1; } export type X<Z> = Z extends Array<infer R> ? 1 : 0;'
		},
	], p11io_opts(true, true))
	codes := diag_codes(diags_on)
	assert 6205 in codes // <T, U> all unused
	assert 6133 in codes // a unused (_b ignored)
	assert 6196 in codes // infer R unused
}

fn test_unused_private_members_and_early_exit() {
	diags := p11io_check([
		P11IOFile{
			name: 'only_exports.ts'
			src:  'export const alpha = 1; export const beta = alpha + 2;'
		},
		P11IOFile{
			name: 'cls.ts'
			src:  '
				export class Widget {
					private usedProp = 1;
					private unusedProp = 2;
					#usedHash = 3;
					#unusedHash = 4;
					private "unusedStr" = 6;
					constructor(private usedCtor: number, private unusedCtor: number) {}
					private get val() { return 1; }
					private set val(v: number) { void v; }
					read(): number {
						return this.usedProp + this.#usedHash + this.usedCtor + this.val;
					}
					readOther(other: Widget): number {
						return other.usedProp;
					}
				}
			'
		},
	], p11io_opts(true, false))
	mut unused_msgs := []string{}
	for d in diags {
		if d.code == 6133 {
			unused_msgs << d.message
		}
	}
	assert unused_msgs.any(it.contains('unusedProp')), 'missing unusedProp: ${unused_msgs}'
	assert unused_msgs.any(it.contains('#unusedHash')), 'missing #unusedHash: ${unused_msgs}'
	assert unused_msgs.any(it.contains('unusedCtor')), 'missing unusedCtor: ${unused_msgs}'
	assert unused_msgs.any(it.contains('unusedStr')), 'missing unusedStr: ${unused_msgs}'
	assert !unused_msgs.any(it.contains("'usedProp'")), 'false positive usedProp: ${unused_msgs}'
	assert !unused_msgs.any(it.contains("'#usedHash'")), 'false positive #usedHash: ${unused_msgs}'
	assert !unused_msgs.any(it.contains("'usedCtor'")), 'false positive usedCtor: ${unused_msgs}'
}

fn test_program_source_io_mixed_files_and_fallbacks() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p11io_test_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut roots := []string{}
	// Empty file
	p_empty := os.join_path(tmp, 'empty.ts')
	os.write_file(p_empty, '') or { panic(err) }
	roots << p_empty
	// UTF-8 BOM file
	p_bom := os.join_path(tmp, 'bom.ts')
	os.write_file(p_bom, '\xEF\xBB\xBFexport const bomVal: number = 1;\n') or { panic(err) }
	roots << p_bom
	// Exact 65535B file
	pad_65535 := 'export const exact65k = "' + 'a'.repeat(65535 - 28) + '";\n'
	p_65535 := os.join_path(tmp, 'exact65535.ts')
	os.write_file(p_65535, pad_65535) or { panic(err) }
	assert pad_65535.len == 65535
	roots << p_65535
	// Exact 65536B file
	pad_65536 := 'export const exact64k = "' + 'b'.repeat(65536 - 28) + '";\n'
	p_65536 := os.join_path(tmp, 'exact65536.ts')
	os.write_file(p_65536, pad_65536) or { panic(err) }
	assert pad_65536.len == 65536
	roots << p_65536
	// >65536B large file
	pad_big := 'export const bigVal = "' + 'c'.repeat(80000) + '";\n'
	p_big := os.join_path(tmp, 'big.ts')
	os.write_file(p_big, pad_big) or { panic(err) }
	roots << p_big
	// Symlink (ELOOP fallback without O_NOFOLLOW)
	p_target := os.join_path(tmp, 'real_target.ts')
	os.write_file(p_target, 'export const symTarget: string = "ok";\n') or { panic(err) }
	p_link := os.join_path(tmp, 'sym.ts')
	os.symlink(p_target, p_link) or { panic(err) }
	roots << p_link
	// Missing file
	roots << os.join_path(tmp, 'missing_nope.ts')
	// Directory
	p_dir := os.join_path(tmp, 'adir.ts')
	os.mkdir_all(p_dir) or { panic(err) }
	roots << p_dir
	// Extra small regular files for multi-worker batches
	for i in 0 .. 12 {
		pf := os.join_path(tmp, 'f${i}.ts')
		os.write_file(pf, 'export const v${i}: number = ${i};\n') or { panic(err) }
		roots << pf
	}

	opts := tsmod.CompilerOptions{
		no_lib:       .ts_true
		no_emit:      .ts_true
		target:       .esnext
		module:       .esnext
		strict:       .ts_true
		fast:         .ts_true
	}
	mut prog_mt := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     opts
		fsys:        fs.new_os_fs()
		current_dir: tmp
	})
	diags_mt := prog_mt.check_and_emit(false)
	assert prog_mt.files.len == 18, 'expected 18 loaded files, got ${prog_mt.files.len}'
	mut st_opts := opts
	st_opts.single_threaded = .ts_true
	st_opts.fast = .ts_false
	mut prog_st := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     st_opts
		fsys:        fs.new_os_fs()
		current_dir: tmp
	})
	diags_st := prog_st.check_and_emit(false)
	assert prog_st.files.len == prog_mt.files.len
	assert diags_mt.len == diags_st.len, 'MT/ST diag count mismatch: ${diags_mt.len} vs ${diags_st.len}'
}
