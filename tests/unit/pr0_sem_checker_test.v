module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct SemCheckerFile {
	name string
	src  string
}

fn sem_check_files(files []SemCheckerFile, opts tsmod.CompilerOptions) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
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
				if ms != mem.nil_node_id {
					sf.tree.literal_text(ms)
				} else {
					''
				}
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_d := name_to_fid[base + '.d.ts'] {
					tfid = fid_d
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		checker_count:         1
		has_explicit_checkers: true
		mode:                  .single_threaded
	})
	return res.diagnostics.clone()
}

fn has_code(diags []diag.Diagnostic, code u32) bool {
	for d in diags {
		if d.code == code {
			return true
		}
	}
	return false
}

fn count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_c4_duplicate_class_and_interface_members() {
	opts := tsmod.CompilerOptions{
		strict: .ts_false
	}
	diags := sem_check_files([
		SemCheckerFile{
			name: 'dup.ts'
			src:  '
class A {
    public a: number;
    public a: number;
    public c: number;
    public c: string;
    public b() {}
    public b() {}
    x: number;
    get x(): number { return 1; }
}
interface I {
    p: string;
    p: string;
}
'
		},
	], opts)
	// a (x2), c (x2), x (x2), p (x2) => 8x TS2300
	assert count_code(diags, 2300) == 8
	// c: string vs number => 1x TS2717
	assert count_code(diags, 2717) == 1
	// b() {} x2 => 2x TS2393
	assert count_code(diags, 2393) == 2
}

fn test_c4_enum_private_identifier_and_method_overloads() {
	opts := tsmod.CompilerOptions{
		strict: .ts_false
	}
	diags := sem_check_files([
		SemCheckerFile{
			name: 'enum_priv.ts'
			src:  '
enum E {
    #a = 1
}
class C {
    m(a: number): void;
    m(a: string): void;
}
namespace N {
    export function f(a: number): void;
    export function f(): void;
    export function f(a?: number): void {}
}
namespace N {
    export function f(a: number): void {}
}
'
		},
	], opts)
	assert count_code(diags, 18024) == 1
	// Only the last consecutive overload `m(a: string)` reports TS2391
	assert count_code(diags, 2391) == 1
	// Duplicate implementations in merged namespace N report TS2393 on all 4 decls
	assert count_code(diags, 2393) == 4
}

fn test_c4_class_heritage_visibility_static_side_and_override_kinds() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	diags := sem_check_files([
		SemCheckerFile{
			name: 'inherit.ts'
			src:  '
class Base {
    protected a: number = 1;
    static s() { return "hi"; }
    m() {}
}
class DerivedOk extends Base {
    public a: number = 2;
}
class DerivedBadVis extends DerivedOk {
    protected a: number = 3;
}
class DerivedBadStatic extends Base {
    static get s() { return "hi"; }
}
class DerivedBadAccessor extends Base {
    get m() { return () => {}; }
}
declare class Animal {
    get sound(): string;
    set sound(v: string);
}
class Lion extends Animal {
    sound = "rawr";
}
class PropBase {
    x: string = "";
}
class AccDerived extends PropBase {
    get x() { return "ok"; }
}
'
		},
	], opts)
	// DerivedOk is valid; DerivedBadVis triggers TS2415
	assert count_code(diags, 2415) == 1
	assert diags.filter(it.code == 2415)[0].message_chain.len == 1
	assert diags.filter(it.code == 2415)[0].message_chain[0].code == 2444
	assert count_code(diags, 2417) == 1
	assert count_code(diags, 2423) == 1
	assert count_code(diags, 2610) == 1
	assert count_code(diags, 2611) == 1
	_ = has_code(diags, 2415)
}

fn test_c4_interface_extends_and_index_constraints() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	diags := sem_check_files([
		SemCheckerFile{
			name: 'iface.ts'
			src:  '
interface Base {
    x: number;
}
interface Bad extends Base {
    x: string;
}
interface Dict {
    [k: string]: number;
    badProp: string;
}
'
		},
	], opts)
	assert count_code(diags, 2430) == 1
	assert count_code(diags, 2411) == 1
}

fn test_c3_no_unused_locals_and_parameters() {
	src := '
import { usedFn, unusedFn } from "./mod";
const usedLocal = usedFn();
const unusedLocal = 1;
let writeOnly = 0;
writeOnly = 42;
class C {
    private unusedPriv = 1;
    private writeOnlyPriv = 0;
    private usedPriv = 2;
    constructor(unusedParam: number, writeOnlyParam: string, _ignored: boolean) {
        writeOnlyParam = "x";
        this.writeOnlyPriv = 1;
    }
    m<TUsed, TUnused>(x: TUsed): number {
        return x ? this.usedPriv : 0;
    }
}
export function run(c: C) {
    return c.m<number, string>(usedLocal);
}
'
	mod_file := SemCheckerFile{
		name: 'mod.ts'
		src:  'export function usedFn(): number { return 1; } export function unusedFn(): void {}'
	}
	main_file := SemCheckerFile{
		name: 'main.ts'
		src:  src
	}

	// Disabled => zero TS6133 / TS6196
	diags_off := sem_check_files([mod_file, main_file], tsmod.CompilerOptions{
		strict:               .ts_true
		no_unused_locals:     .ts_false
		no_unused_parameters: .ts_false
	})
	assert count_code(diags_off, 6133) == 0
	assert count_code(diags_off, 6196) == 0

	// Enabled => exact TS6133 & TS6196 detections
	diags_on := sem_check_files([mod_file, main_file], tsmod.CompilerOptions{
		strict:               .ts_true
		no_unused_locals:     .ts_true
		no_unused_parameters: .ts_true
	})
	// unusedFn, unusedLocal, writeOnly, unusedPriv, writeOnlyPriv, unusedParam, writeOnlyParam => 7x TS6133
	assert count_code(diags_on, 6133) == 7
	// TUnused => 1x TS6196
	assert count_code(diags_on, 6196) == 1
}
