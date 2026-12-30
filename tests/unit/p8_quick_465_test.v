module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P8QFile {
	name string
	src  string
}

fn p8q_check_files(files []P8QFile, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for idx, f in files {
		if f.name == '/b.mts' {
			for jdx, tf in files {
				if tf.name == '/mod.cts' {
					spec_atom := atoms.intern('./mod.cjs')
					resolved_imports[(u64(idx + 1) << 32) | u64(spec_atom)] = mem.FileId(jdx + 1)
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
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_p8q_typeof_module_import_display() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		module:             .node16
		module_resolution:  .node16
	}
	res := p8q_check_files([
		P8QFile{
			name: '/mod.cts'
			src:  'declare function fun(): void;\nexport default fun;\n'
		},
		P8QFile{
			name: '/b.mts'
			src:  'import a from "./mod.cjs";\nimport { default as b } from "./mod.cjs";\na();\nb();\n'
		},
	], opts)
	mut msgs := []string{}
	for d in res.diagnostics {
		msgs << d.message
		for mc in d.message_chain {
			msgs << mc.message
		}
	}
	assert res.diagnostics.len >= 2, 'got: ${msgs}'
	assert msgs.any(it.contains('typeof import("/mod")')), 'got: ${msgs}'
	assert !msgs.any(it.contains('\'typeof "/mod"\'')), 'got: ${msgs}'
}

fn test_p8q_typeof_class_enum_namespace_unchanged() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res := p8q_check_files([
		P8QFile{
			name: '/nonmod.ts'
			src:  'export {};
class Box { private x: number = 1; }
enum Kind { A = 1 }
namespace NS { export const v = 1; }
declare const boxCtor: typeof Box;
const badBox: Box = boxCtor;
const badEnum: number = Kind;
const badNs: { missing: number } = NS;
'
		},
	], opts)
	msgs := res.diagnostics.map(it.message)
	assert msgs.any(it.contains("'typeof Box'"))
	assert msgs.any(it.contains("'typeof Kind'"))
	assert msgs.any(it.contains("'typeof NS'"))
	assert !msgs.any(it.contains('typeof import('))
}
