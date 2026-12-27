module m4_checker_flow_w54_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn check_single(src string) []string {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w54/flow.ts'
		path:      '/w54/flow.ts'
	}, src, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	sf.file_id = mem.FileId(1)
	mut bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
	bf.freeze()
	res := checker.check_program([sf], [bf], opts, map[u64]mem.FileId{}, unsafe { nil })
	mut out := []string{}
	for d in res.diagnostics {
		out << 'TS${d.code}:${d.message}'
	}
	return out
}

fn test_w54_shared_bloom_diamond_and_loop_labels() {
	src := '
export function diamondAndLoop(x: string | number | boolean, condA: boolean, condB: boolean, items: number[]): number {
	let acc = 0;
	if (condA) {
		if (typeof x === "string") {
			acc += x.length;
		} else if (typeof x === "number") {
			acc += x;
		} else {
			const b: boolean = x;
			acc += b ? 1 : 0;
		}
	} else {
		if (typeof x === "boolean") {
			acc += x ? 2 : 3;
		} else {
			const sn: string | number = x;
			acc += typeof sn === "string" ? sn.length : sn;
		}
	}
	let loopVar: string | number = "start";
	for (const n of items) {
		if (condB) {
			loopVar = n;
		}
		if (typeof loopVar === "string") {
			acc += loopVar.length;
		} else {
			acc += loopVar;
		}
	}
	return acc;
}
'
	diags := check_single(src)
	assert diags.len == 0, 'unexpected diamond/loop flow diagnostics: ${diags}'
}

fn test_w54_is_matching_reference_ident_and_prop_chain() {
	src := '
interface Holder {
	nested: { val: string | number };
	other: string | number;
}
export function checkRefs(x: string | number, h: Holder): number {
	let res = 0;
	if (typeof x === "string") {
		h.other = 10;
		res += x.length;
	} else {
		res += x;
	}
	if (typeof h.nested.val === "string") {
		res += h.nested.val.length;
	} else {
		res += h.nested.val;
	}
	return res;
}
'
	diags := check_single(src)
	assert diags.len == 0, 'unexpected is_matching_reference diagnostics: ${diags}'
}
