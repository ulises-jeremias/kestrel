module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct SaFile {
	name string
	src  string
}

fn sa_check(files []SaFile, opts tsmod.CompilerOptions, link_imports bool) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut by_name := map[string]mem.FileId{}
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
		by_name[f.name] = sf_ptr.file_id
	}
	mut resolved_imports := map[u64]mem.FileId{}
	if link_imports {
		for sf in sfs {
			for st in sf.tree.list_slice(sf.tree.statements_of(sf.root)) {
				sk := sf.kind(st)
				mut spec_node := mem.nil_node_id
				if sk == .export_declaration {
					spec_node = sf.tree.get_node_field_row(st, &ast.slot_module_specifier)
				} else if sk == .import_equals_declaration {
					mref := sf.tree.get_node_field_row(st, &ast.slot_module_reference)
					if mref != mem.nil_node_id && sf.kind(mref) == .external_module_reference {
						spec_node = sf.tree.expression_of(mref)
					}
				} else if sk == .import_declaration {
					spec_node = sf.tree.get_node_field_row(st, &ast.slot_module_specifier)
				}
				if spec_node != mem.nil_node_id {
					mut raw := sf.tree.literal_text(spec_node)
					if raw.len >= 2 && ((raw[0] == `"` && raw[raw.len - 1] == `"`)
						|| (raw[0] == `'` && raw[raw.len - 1] == `'`)) {
						raw = raw[1..raw.len - 1]
					}
					if raw.starts_with('./') {
						cand := '${raw[2..]}.ts'
						if tfid := by_name[cand] {
							resolved_imports[(u64(sf.file_id) << 32) | u64(spec_node)] = tfid
						}
					}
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

fn sa_count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_sa_ts7006_non_callable_contextual_type() {
	res := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'declare const host: any;
host.createProgram = (rootNames, options) => {};
host.afterProgramCreate = program => {};
declare const cb: ((x: number) => void) | undefined;
declare function setState(v: boolean | ((prev: boolean) => boolean)): void;
setState(prev => !prev);
const fnOk = (x) => x;
'
		},
	], tsmod.CompilerOptions{
		no_implicit_any:    .ts_true
		strict_null_checks: .ts_true
	}, false)
	assert sa_count_code(res.diagnostics, 7006) == 4 // rootNames, options, program, fnOk's x
}

fn test_sa_ts2449_property_access_and_no_ts2415_on_primitive_base() {
	res := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'export namespace pub {
  export class Derived extends priv.Base {}
}
namespace priv {
  export class Base {}
}
declare function makeInvalid(): number;
class Bad extends makeInvalid() {}
'
		},
	], tsmod.CompilerOptions{}, false)
	assert sa_count_code(res.diagnostics, 2449) == 1
	assert sa_count_code(res.diagnostics, 2507) == 1
	assert sa_count_code(res.diagnostics, 2415) == 0
}

fn test_sa_ts2411_merged_interface_fragment() {
	res := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'interface Merged { [key: string]: number; }'
		},
		SaFile{
			name: 'b.ts'
			src:  'interface Merged { bBad: string; ok: number; }'
		},
	], tsmod.CompilerOptions{
		strict: .ts_true
	}, false)
	assert sa_count_code(res.diagnostics, 2411) == 1
	assert res.diagnostics.any(it.code == 2411 && it.message.contains("'bBad'"))
}

fn test_sa_ts2564_name_kinds_and_formatting() {
	res := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'declare const s: string;
declare const sym: unique symbol;
class C {
  0: number;
  "3": number;
  [0]: number;
  // comment before computed name
  [s]: number;
  [sym]: string;
  constructor() {
    this[sym] = "ok";
  }
}
'
		},
	], tsmod.CompilerOptions{
		strict: .ts_true
	}, false)
	assert sa_count_code(res.diagnostics, 2564) == 2
	assert res.diagnostics.any(it.code == 2564 && it.message.contains("'[0]'"))
	assert res.diagnostics.any(it.code == 2564 && it.message.contains("Property '[s]'"))
}

fn test_sa_ts2452_enum_numeric_names() {
	res := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'enum E {
  1 = 1,
  [2] = 2,
  "3" = 3,
  ["4"] = 4,
  "foo" = 5,
  ["bar"] = 6,
  "01" = 7,
  "Infinity" = 8,
}
'
		},
	], tsmod.CompilerOptions{}, false)
	assert sa_count_code(res.diagnostics, 2452) == 4
}

fn test_sa_ts2369_param_property_and_ts2377_missing_super() {
	res := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'class A {}
class B extends A {
  constructor() { super(); }
  foo(public x: number) {}
}
class C extends A {
  constructor() { const x = 1; }
}
class D extends null {
  constructor() {}
}
'
		},
	], tsmod.CompilerOptions{}, false)
	assert sa_count_code(res.diagnostics, 2369) == 1
	assert sa_count_code(res.diagnostics, 2377) == 1
}

fn test_sa_ts2437_ts2306_ts2303() {
	res_2437 := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'class A { aProp: string = ""; }
namespace A { export var a = 1; }
namespace B {
  var A = 1;
  import Y = A;
}
'
		},
	], tsmod.CompilerOptions{}, false)
	assert sa_count_code(res_2437.diagnostics, 2437) == 1

	res_2306 := sa_check([
		SaFile{
			name: 'empty.ts'
			src:  '// empty script file'
		},
		SaFile{
			name: 'reexp.ts'
			src:  'export * from "./empty";'
		},
	], tsmod.CompilerOptions{}, true)
	assert sa_count_code(res_2306.diagnostics, 2306) == 1

	res_2303 := sa_check([
		SaFile{
			name: 'modc.ts'
			src:  'import self = require("./modc");
export = self;
'
		},
		SaFile{
			name: 'moda.ts'
			src:  'import modc = require("./modc");
export const x = modc;
'
		},
	], tsmod.CompilerOptions{}, true)
	assert sa_count_code(res_2303.diagnostics, 2303) == 2
}

fn test_sa_ts1064_ts1058_async_return_and_thenable() {
	res := sa_check([
		SaFile{
			name: 'lib.d.ts'
			src:  'interface Promise<T> {}
interface PromiseLike<T> { then<TResult>(onfulfilled?: (value: T) => TResult): PromiseLike<TResult>; }'
		},
		SaFile{
			name: 'a.ts'
			src:  'declare class Thenable { then(): void; }
declare let thenable: Thenable;
async function f1(): {} {}
async function f2(): Thenable {}
async function f3() { return thenable; }
'
		},
	], tsmod.CompilerOptions{
		skip_lib_check: .ts_true
	}, false)
	assert sa_count_code(res.diagnostics, 1064) == 2
	assert sa_count_code(res.diagnostics, 1058) == 1
	assert res.diagnostics.any(it.code == 1064 && it.message.contains("'Promise<void>'"))
	assert sa_count_code(res.diagnostics, 2355) == 1 // only f1, not f2
}

fn test_sa_ts7022_ts2372_param_self_ref() {
	res_strict := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'function f(x = x) {}'
		},
	], tsmod.CompilerOptions{
		no_implicit_any: .ts_true
	}, false)
	assert sa_count_code(res_strict.diagnostics, 7022) == 1
	assert sa_count_code(res_strict.diagnostics, 2372) == 1

	res_loose := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'function f(x = x) {}'
		},
	], tsmod.CompilerOptions{
		no_implicit_any: .ts_false
	}, false)
	assert sa_count_code(res_loose.diagnostics, 7022) == 0
	assert sa_count_code(res_loose.diagnostics, 2372) == 1
}

fn test_sa_ts1238_ts1308_decorators() {
	res := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'class CtorDtor {}
@CtorDtor
class C {}
declare function dec(a: any): any;
function fn(value: any): any {
  class K {
    async m(@dec(await value) arg: number) {}
  }
  return K;
}
'
		},
	], tsmod.CompilerOptions{
		experimental_decorators: .ts_true
	}, false)
	assert sa_count_code(res.diagnostics, 1238) == 1
	assert res.diagnostics.any(it.code == 1238 && it.message_chain.len == 1
		&& it.message_chain[0].code == 2349 && it.message_chain[0].message_chain.len == 1
		&& it.message_chain[0].message_chain[0].code == 2757)
	assert sa_count_code(res.diagnostics, 1308) == 1
}

fn test_sa_ts7062_index_sig_missing_type_and_ts2403_var_redecl() {
	res := sa_check([
		SaFile{
			name: 'a.ts'
			src:  'interface I {
  [x: string];
}
class C {
  [x: string]
}
type T = {
  [x: string];
};
var y: number;
var y: string;
'
		},
	], tsmod.CompilerOptions{
		no_implicit_any: .ts_true
	}, false)
	assert sa_count_code(res.diagnostics, 7062) == 3
	assert sa_count_code(res.diagnostics, 2403) == 1
}
