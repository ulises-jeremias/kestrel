module checker_unit_test

import os
import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W7FileSpec {
	name string
	text string
}

fn w7_check_files(specs []W7FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path: sp.name
		}, sp.text, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn read_vm_rss_kb() int {
	txt := os.read_file('/proc/self/status') or { return 0 }
	for line in txt.split_into_lines() {
		if line.starts_with('VmRSS:') {
			parts := line.split_any(' \t').filter(it.len > 0)
			if parts.len >= 2 {
				return parts[1].int()
			}
		}
	}
	return 0
}

fn test_repeated_checker_create_free_no_rss_growth() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
	}
	src := '
		interface Box<T> { value: T; map<U>(fn: (x: T) => U): Box<U>; }
		type Pair<A, B> = [A, B];
		export function run(xs: Box<number>): Box<string> {
			const p: Pair<number, string> = [1, "ok"];
			return xs.map((n) => p[1] + n.toFixed());
		}
	'
	for _ in 0 .. 5 {
		res := w7_check_files([W7FileSpec{ name: 'a.ts', text: src }], opts)
		assert res.diagnostics.len == 0
	}
	gc_collect()
	rss_start := read_vm_rss_kb()
	for _ in 0 .. 200 {
		res := w7_check_files([W7FileSpec{ name: 'a.ts', text: src }], opts)
		assert res.diagnostics.len == 0
	}
	gc_collect()
	rss_end := read_vm_rss_kb()
	diff_kb := rss_end - rss_start
	eprintln('wave7 checker 200x RSS delta: ${diff_kb} kB (${rss_start} -> ${rss_end})')
	assert diff_kb < 4096
}
