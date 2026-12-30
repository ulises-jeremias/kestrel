module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P8File {
	name string
	src  string
}

fn p8_line_col(src string, offset i32) (int, int) {
	mut line := 1
	mut col := 1
	lim := if int(offset) < src.len { int(offset) } else { src.len }
	for i in 0 .. lim {
		if src[i] == `\n` {
			line++
			col = 1
		} else {
			col++
		}
	}
	return line, col
}

fn p8_check_files(files []P8File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) (checker.CheckResult, &mem.AtomTable) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for i, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
		}, f.src, sk, atoms, unsafe { nil })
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
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         if mode == .fast { 2 } else { 1 }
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
	return res, atoms
}

fn p8_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		target:             .es2022
		module:             .commonjs
	}
}

fn test_p8_atom_text_diag_args_survive_atom_table_free() {
	src := '
class Base {
  private secretProp = 1;
  protected protProp = 2;
  #privField = 3;
  check(other: Base) {
    return this.#privField + other.protProp;
  }
}
class Derived extends Base {
  #privField = 4;
  bad(b: Base, o: { a: number }) {
    const x = b.secretProp;
    const y = b.protProp;
    const z = b.#privField;
    const w = this.initOrder;
    const initOrder = 1;
    const k: string = "a";
    const v = o[k];
    return x + y + z + w + initOrder + v;
  }
}
class SelfInit {
  a = this.b;
  b = 1;
}
function outside(b: Base) {
  return b.protProp;
}
'
	mut res, atoms := p8_check_files([P8File{ name: 'uaf_props.ts', src: src }], p8_strict_opts(),
		.single_threaded)
	// Free AtomTable BEFORE reading diagnostic message_args so any uncloned
	// borrowed atom_text() slices would be dangling/corrupted.
	atoms.free()
	mut saw_secret := false
	mut saw_prot_2445 := false
	mut saw_prot_2446 := false
	mut saw_priv := false
	mut saw_init := false
	for d in res.diagnostics {
		if d.code == 2341 && d.message_args.len > 0 {
			assert d.message_args[0] == 'secretProp'
			saw_secret = true
		} else if d.code == 2445 && d.message_args.len > 0 {
			assert d.message_args[0] == 'protProp'
			saw_prot_2445 = true
		} else if d.code == 2446 && d.message_args.len > 0 {
			assert d.message_args[0] == 'protProp'
			saw_prot_2446 = true
		} else if d.code in [u32(18013), 18014] && d.message_args.len > 0 {
			assert d.message_args[0] == '#privField'
			saw_priv = true
		} else if d.code == 2729 && d.message_args.len > 0 {
			assert d.message_args[0] == 'b'
			saw_init = true
		}
	}
	assert saw_secret && saw_prot_2445 && saw_prot_2446 && saw_priv && saw_init, 'missing expected diags: ${res.diagnostics.map('${it.code}:${it.message_args}')}'
}

fn test_p8_ts2349_property_access_callee_span() {
	src := 'declare const obj: { p: number; nested?: { q: string } };
obj.p();
(obj.p)();
obj.nested?.q();
'
	res, atoms := p8_check_files([P8File{ name: 'call_span.ts', src: src }], tsmod.CompilerOptions{
		target: .es2022
		module: .commonjs
		strict: .ts_false
	}, .single_threaded)
	atoms.free()
	mut got := []string{}
	for d in res.diagnostics {
		if d.code == 2349 {
			ln, col := p8_line_col(src, d.start)
			got << '${ln}:${col}:${d.length}'
			assert d.message_chain.len == 1 && d.message_chain[0].code == 2757, 'expected TS2757 chain on TS2349, got ${d.message_chain}'
		}
	}
	assert got == ['2:5:1', '3:1:9', '4:13:1'], 'unexpected TS2349 spans: ${got}'
}

fn test_p8_class_expr_extends_static_before_init_preserves_ts2729() {
	src := 'class D {
  static A = class extends D.B {
    [D.D]() {}
  };
  static B = class {};
  static D = "";
}
'
	res, atoms := p8_check_files([P8File{ name: 'ubd.ts', src: src }], tsmod.CompilerOptions{
		target: .es2015
		module: .commonjs
	}, .single_threaded)
	atoms.free()
	mut names := []string{}
	for d in res.diagnostics {
		if d.code == 2729 && d.message_args.len > 0 {
			names << d.message_args[0]
		}
	}
	assert 'B' in names, 'expected TS2729 for B, got ${res.diagnostics}'
}

fn test_p8_class_expr_self_referencing_base_has_static_prop() {
	src := 'const SelfReferencingBase = class extends (class {
  static self = SelfReferencingBase;
}) {};
const selfConstructor = SelfReferencingBase.self;
void selfConstructor;
'
	res, atoms := p8_check_files([P8File{ name: 'self_base.ts', src: src }], tsmod.CompilerOptions{
		target: .esnext
		module: .commonjs
	}, .single_threaded)
	atoms.free()
	assert !res.diagnostics.any(it.code == 2339), 'unexpected TS2339: ${res.diagnostics}'
	assert res.diagnostics.any(it.code == 2448), 'expected TS2448: ${res.diagnostics}'
}

fn test_p8_assign_retargets_did_you_mean_new_or_call_to_rhs() {
	src := 'class C { private x: number = 1; }
class D { private x: number = 1; }
const x6 = new C();
const x7 = new D();
declare const makeC: () => C;
declare const noop: () => void;
let target: C = x6;
target = x7;
target=C;
target=D;
target=makeC;
target=noop;
'
	res, atoms := p8_check_files([P8File{ name: 'assign_span.ts', src: src }], p8_strict_opts(),
		.single_threaded)
	atoms.free()
	mut got := []string{}
	for d in res.diagnostics {
		if d.code in [u32(2322), 2741] {
			ln, col := p8_line_col(src, d.start)
			got << '${ln}:${col}:TS${d.code}'
		}
	}
	assert got == ['8:1:TS2322', '9:8:TS2741', '10:1:TS2741', '11:8:TS2322', '12:1:TS2322'], 'unexpected assign spans: ${got}'
}
