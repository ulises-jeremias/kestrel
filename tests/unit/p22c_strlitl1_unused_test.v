module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p22c_run(files map[string]string, opts tsmod.CompilerOptions, mode_single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p22c_${os.getpid()}_${mode_single}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut roots := []string{}
	for name, content in files {
		p := os.join_path(tmp, name)
		os.mkdir_all(os.dir(p)) or { panic(err) }
		os.write_file(p, content) or { panic(err) }
		roots << p
	}
	mut o := opts
	if mode_single {
		o.single_threaded = .ts_true
	}
	osfs := fs.new_os_fs_with_case(true)
	lib_dir := os.join_path(os.getwd(), 'lib')
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     o
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
	})
	diags := prog.check_and_emit(true)
	prog.free()
	return diags
}

fn p22c_base_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
}

fn test_p22c_strlit_fresh_vs_regular_and_eviction() {
	// Exercises fresh vs regular ordering (fresh-first and const-first), empty literal,
	// 64/65 B boundary, >512 distinct literals forcing str_lit_l1 evictions, and
	// explicit `this` parameters using pre-interned this_atom.
	mut lines := []string{}
	lines << 'const e0: "" = "";'
	lines << 'const e1 = "" as const;'
	lines << 'const e2: "" = e1;'
	lines << 'let eFresh = "";'
	lines << 'eFresh = "other";'
	lines << 'const o1 = { kind: "a" };'
	lines << 'const o2 = { kind: "a" as const };'
	lines << 'const t1: { kind: "a" } = o1;' // TS2322 (freshness/widening)
	lines << 'const t2: { kind: "a" } = o2;'
	lines << 'const fFirst = "fresh_first";'
	lines << 'const fFirstConst = "fresh_first" as const;'
	lines << 'const fFirstBad: "other" = fFirstConst;' // TS2322
	lines << 'const rFirstConst = "reg_first" as const;'
	lines << 'const rFirst = "reg_first";'
	lines << 'const rFirstBad: "other" = rFirst;' // TS2322
	s64 := 'k'.repeat(64)
	s65 := 'm'.repeat(65)
	lines << 'const b64a: "${s64}" = "${s64}";'
	lines << 'const b64b: "${s64}" = "${s64}";'
	lines << 'const b65a: "${s65}" = "${s65}";'
	lines << 'const b65b: "${s65}" = "${s65}";'
	lines << 'const b65bad: "${s64}" = "${s65}";' // TS2322
	lines << 'function withThis(this: { n: number }, delta: number): number { return this.n + delta; }'
	lines << 'const okThis = withThis.call({ n: 1 }, 2);'
	lines << 'const evictBad0: "lit_0" = "lit_520";' // TS2322
	for i in 0 .. 540 {
		lines << 'const lv${i}: "lit_${i}" = "lit_${i}";'
	}
	lines << 'const evictBad1: "lit_1" = "lit_530";' // TS2322
	files := {
		'strlit.ts': lines.join('\n')
	}
	opts := p22c_base_opts()
	for mode_single in [true, false] {
		diags := p22c_run(files, opts, mode_single)
		assert diags.len == 6, 'mode_single=${mode_single}: expected 6 diagnostics, got ${diags.len}: ${diags}'
		for d in diags {
			assert d.code == 2322, 'mode_single=${mode_single}: expected TS2322, got ${d}'
		}
	}
}

fn test_p22c_unused_dedup_all_decl_kinds() {
	// Exercises every declaration kind in collect_unused_refs_in_node's merged skip_name loop
	// under noUnusedLocals + noUnusedParameters in both ST and multi-worker fast modes.
	src := '
const usedCompKey = "k";
const unusedCompKey = 1;
const usedDefault = 10;
const usedEnumBase = 5;
const unusedLocal = 99;
const usedByLabel = 7;
const usedByBind = 3;
const usedTypeParamRef = 1;

const { a: usedDestr, b: unusedDestr = usedByBind } = { a: 1, b: 2 };
void usedDestr;
void usedTypeParamRef;

function usedFn(this: { v: number }, usedP: number, unusedP: number, _ignoredP: number, defP: number = usedDefault): number {
	const innerUsed = usedP + defP + this.v;
	return innerUsed;
}

const usedFnExpr = function selfUnused(x: number): number {
	return x + 1;
};

const usedArrow = (pUsed: number, pUnused: number): number => pUsed;

interface UsedIface<TUsed, TUnused> {
	propSig: TUsed;
	methodSig(a: number): number;
}

type UsedAlias<TUsed, TUnused> = {
	[usedCompKey]: TUsed;
};

enum UsedEnum {
	A = usedEnumBase,
	B = 2,
}

class UsedBase {
	baseVal = 1;
}

class UsedClass extends UsedBase implements UsedIface<number, string> {
	propSig = 1;
	[usedCompKey] = 2;
	#privRead = 3;
	#privUnused = 4;
	constructor(cpUsed: number, cpUnused: number) {
		super();
		void cpUsed;
	}
	methodSig(a: number): number {
		return a + this.#privRead + this.baseVal;
	}
	get acc(): number {
		return this.propSig;
	}
	set acc(v: number) {
		this.propSig = v;
	}
}

namespace UsedNs {
	export const x = 1;
}

export function entry(): number {
	let acc = 0;
	lbl: {
		acc += usedByLabel;
		break lbl;
	}
	const c = new UsedClass(1, 2);
	c.acc = c.acc + 1;
	const f: UsedAlias<number, string> = { k: 1 };
	return acc + usedFn.call({ v: 1 }, 1, 2, 3) + usedFnExpr(1) + usedArrow(1, 2) + UsedEnum.A + c.methodSig(1) + f.k + UsedNs.x;
}

class UnusedClass {}
'
	mut opts := p22c_base_opts()
	opts.no_unused_locals = .ts_true
	opts.no_unused_parameters = .ts_true
	files := {
		'unused.ts': src
	}
	st_diags := p22c_run(files, opts, true)
	mt_diags := p22c_run(files, opts, false)
	assert st_diags.len == mt_diags.len, 'ST vs MT diag count mismatch: ST=${st_diags.len} MT=${mt_diags.len}\nST=${st_diags}\nMT=${mt_diags}'
	mut st_msgs := st_diags.map('TS${it.code}:${it.message}')
	mut mt_msgs := mt_diags.map('TS${it.code}:${it.message}')
	st_msgs.sort()
	mt_msgs.sort()
	assert st_msgs == mt_msgs, 'ST vs MT diag mismatch:\nST=${st_msgs}\nMT=${mt_msgs}'

	joined := st_msgs.join('\n')
	for name in ['unusedCompKey', 'unusedLocal', 'unusedDestr', 'unusedP', 'pUnused', 'TUnused',
		'cpUnused', '#privUnused', 'UnusedClass'] {
		assert joined.contains("'${name}'"), 'expected unused diag for ${name}, got:\n${joined}'
	}
	for name in ['usedCompKey', 'usedDefault', 'usedEnumBase', 'usedByLabel', 'usedByBind',
		'usedDestr', 'usedP', 'pUsed', 'cpUsed', '#privRead', 'UsedClass', 'UsedBase',
		'UsedIface', 'UsedAlias', 'UsedEnum', 'UsedNs', 'usedFn', 'usedFnExpr', 'usedArrow',
		'_ignoredP', 'selfUnused'] {
		assert !joined.contains("'${name}'"), 'unexpected unused diag for ${name}, got:\n${joined}'
	}
}
