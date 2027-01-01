module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p20d_run(files map[string]string, opts tsmod.CompilerOptions, mode_single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p20d_${os.getpid()}_${mode_single}')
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

fn p20d_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
}

fn test_p20d_numeric_literal_fast_and_fallback_paths() {
	files := {
		'test.ts': 'const n0: 0 = 0;
const nNeg0: 0 = -0;
const n1: 1 = 1;
const n42: 42 = 42;
const nNeg42: -42 = -42;
const n15: 999999999999999 = 999999999999999;
const n16: 1000000000000000 = 1000000000000000;
const nSafe: 9007199254740991 = 9007199254740991;
const nFrac: 1.5 = 1.5;
const nNegFrac: -0.5 = -0.5;
const nExp: 100000 = 1e5;
const nSep: 1000 = 1_000;
const nHex: 31 = 0x1f;
const nBin: 10 = 0b1010;
const nOct: 15 = 0o17;
const nConst = 12345 as const;
const nConstOk: 12345 = nConst;

// Intentional mismatches (TS2322) verifying exact numeric literal values
const b0: 1 = 0;
const b15: 1 = 999999999999999;
const b16: 1 = 1000000000000000;
const bHex: 1 = 0x1f;
const bBin: 1 = 0b1010;
const bOct: 1 = 0o17;
const bSep: 1 = 1_000;
const bExp: 1 = 1e5;
const bFrac: 1 = 1.5;
const bNeg: 1 = -42;
'
	}
	opts := p20d_opts()
	for mode_single in [true, false] {
		diags := p20d_run(files, opts, mode_single)
		assert diags.len == 10, 'mode_single=${mode_single}: expected 10 TS2322 diagnostics, got ${diags.len}: ${diags}'
		for d in diags {
			assert d.code == 2322, 'expected TS2322, got TS${d.code}: ${d.message}'
		}
		assert diags[0].message.contains("'0'"), 'got: ${diags[0]}'
		assert diags[1].message.contains("'999999999999999'"), 'got: ${diags[1]}'
		assert diags[2].message.contains("'1000000000000000'"), 'got: ${diags[2]}'
		assert diags[3].message.contains("'31'"), 'got: ${diags[3]}'
		assert diags[4].message.contains("'10'"), 'got: ${diags[4]}'
		assert diags[5].message.contains("'15'"), 'got: ${diags[5]}'
		assert diags[6].message.contains("'1000'"), 'got: ${diags[6]}'
		assert diags[7].message.contains("'100000'"), 'got: ${diags[7]}'
		assert diags[8].message.contains("'1.5'"), 'got: ${diags[8]}'
		assert diags[9].message.contains("'-42'"), 'got: ${diags[9]}'
	}
}

fn test_p20d_string_literals_typeof_and_mapped_keys() {
	long_lit := 'prefix_' + '0123456789abcdef'.repeat(5)
	files := {
		'test.ts': 'const empty: "" = "";
const single: "a" = "a";
const digit: "0" = "0";
const tmpl: "hello" = `hello`;
const rep1: "alpha" = "alpha";
const rep2: "alpha" = "alpha";
const rep3: "alpha" = "alpha";
const long1: "${long_lit}" = "${long_lit}";
const long2: "${long_lit}" = "${long_lit}";
const cStr = "pinned" as const;
const cStrOk: "pinned" = cStr;

type P20dEvent = { kind: "click"; x: number } | { kind: "key"; code: string };
declare function send(e: P20dEvent): void;
send({ kind: "click", x: 1 });
send({ kind: "key", code: "Enter" });

declare const anyVal: unknown;
const tOf: "string" | "number" | "bigint" | "boolean" | "symbol" | "undefined" | "object" | "function" = typeof anyVal;

type KeyEcho<T> = { [K in keyof T]: K };
type KE = KeyEcho<{ foo: number; bar: string }>;
const keOk: KE = { foo: "foo", bar: "bar" };

// Intentional mismatches (TS2322)
const badEmpty: "x" = "";
const badTmpl: "world" = `hello`;
const badLong: "other" = "${long_lit}";
const badTypeof: "string" | "number" = typeof anyVal;
const badKey: KE = { foo: "bar", bar: "bar" };
'
	}
	opts := p20d_opts()
	for mode_single in [true, false] {
		diags := p20d_run(files, opts, mode_single)
		assert diags.len == 5, 'mode_single=${mode_single}: expected 5 TS2322 diagnostics, got ${diags.len}: ${diags}'
		for d in diags {
			assert d.code == 2322, 'expected TS2322, got TS${d.code}: ${d.message}'
		}
		assert diags[0].message.contains("'\"\"'"), 'got: ${diags[0]}'
		assert diags[1].message.contains("'\"hello\"'"), 'got: ${diags[1]}'
		assert diags[2].message.contains(long_lit), 'got: ${diags[2]}'
		assert diags[4].message.contains("'\"bar\"'"), 'got: ${diags[4]}'
	}
}

fn test_p20d_outlined_cold_expr_arms_and_global_lookups() {
	files := {
		'test.ts': 'const bigOk: 123n = 123n;
const bigZero: 0n = 0n;
const rx: RegExp = /abc/gi;
const vd: undefined = void 0;
declare const maybeStr: string | null;
const nn: string = maybeStr!;
const obj: { a?: number } = { a: 1 };
const delOk: boolean = delete obj.a;
const spread: number[] = [...[1, 2, 3]];
const ClsExpr = class { value = 7; };
const clsVal: number = new ClsExpr().value;

function argsCheck() {
	const a: IArguments = arguments;
	return a.length;
}
async function promCheck(): Promise<number> {
	return await Promise.resolve(1);
}
function* genCheck(): Generator<number, string, unknown> {
	yield 1;
	return "done";
}
async function* asyncGenCheck(): AsyncGenerator<number, string, unknown> {
	yield 2;
	return "ok";
}
declare const nonPrim: object;
const npStr: string = nonPrim.toString();
declare const fnCand: unknown;
const isFn: boolean = fnCand instanceof Function;

class PrivDel {
	#secret = 1;
	drop() {
		delete this.#secret;
	}
}

// Intentional errors
const badRx: number = /xyz/;
const badBig: 1n = 2n;
'
	}
	opts := p20d_opts()
	for mode_single in [true, false] {
		diags := p20d_run(files, opts, mode_single)
		mut codes := []int{}
		for d in diags {
			codes << d.code
		}
		assert codes.contains(18011) && codes.contains(2790), 'mode_single=${mode_single}: expected TS18011+TS2790 for private delete, got ${diags}'
		assert codes.filter(it == 2322).len == 2, 'mode_single=${mode_single}: expected 2 TS2322 diagnostics, got ${diags}'
		assert diags.len == 4, 'mode_single=${mode_single}: expected 4 diagnostics total, got ${diags.len}: ${diags}'
	}
}
