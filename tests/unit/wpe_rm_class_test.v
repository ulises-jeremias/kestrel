module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn wpe_run(files map[string]string, single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_wpe_unit_${os.getpid()}_${single}')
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
	mut opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
		jsx:                    .react_jsx
	}
	if single {
		opts.single_threaded = .ts_true
	} else {
		opts.fast = .ts_true
	}
	osfs := fs.new_os_fs_with_case(true)
	lib_dir := os.join_path(os.getwd(), 'lib')
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     opts
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
	})
	diags := prog.check_and_emit(true)
	prog.free()
	return diags
}

fn wpe_diag_keys(diags []diag.Diagnostic) []string {
	mut out := diags.map('${it.code}:${it.message}')
	out.sort()
	return out
}

fn wpe_has_code(diags []diag.Diagnostic, code int) bool {
	for d in diags {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_wpe_deferred_block_fn_returns_and_body_diags() {
	mut files := map[string]string{}
	files['host.ts'] = '
export class Worker {
	private count = 0;

	public noop = () => {
		const inner = () => {
			return 123;
		};
		this.count += inner();
	};

	public bareReturn = (flag: boolean) => {
		if (flag) {
			return;
		}
		this.count += 1;
	};

	public asyncNoop = async () => {
		await Promise.resolve(1);
	};

	public alwaysThrow = (msg: string) => {
		throw new Error(msg);
	};

	public boolLit = (flag: boolean) => {
		if (flag) {
			return true;
		}
		return false;
	};

	public strLit = (flag: boolean) => {
		if (flag) {
			return "a";
		}
		return `b`;
	};

	public numLit = (flag: boolean) => {
		if (flag) {
			return 1;
		}
		return 2;
	};

	public nullOrStr = (flag: boolean) => {
		if (flag) {
			return null;
		}
		return "ok";
	};

	public narrowedReturn = (x: string | null) => {
		if (!x) {
			return "";
		}
		return x.toUpperCase();
	};

	public badVoidBody = () => {
		const n: number = "not-a-number";
		void n;
	};
}
'
	files['use.ts'] = '
import { Worker } from "./host";

const w = new Worker();
const v1: void = w.noop();
const v2: Promise<void> = w.asyncNoop();
const v3: boolean = w.boolLit(true);
const v4: string = w.strLit(false);
const v5: number = w.numLit(true);
const v6: string | null = w.nullOrStr(false);
const v7: string = w.narrowedReturn("hi");
const bad1: number = w.boolLit(true);
const bad2: number = w.strLit(true);
const bad3: string = w.numLit(true);
const bad4: string = w.asyncNoop();
const bad5: number = w.alwaysThrow("boom");
void v1; void v2; void v3; void v4; void v5; void v6; void v7;
void bad1; void bad2; void bad3; void bad4; void bad5;
void w.bareReturn(true);
'
	st := wpe_run(files, true)
	par := wpe_run(files, false)
	assert wpe_diag_keys(st) == wpe_diag_keys(par)
	// `badVoidBody` must still emit TS2322, and `use.ts` must still catch the 4 return-type mismatches (bad1..bad4).
	mut ts2322 := 0
	for d in st {
		if d.code == 2322 {
			ts2322++
		}
	}
	assert ts2322 >= 5, 'expected >= 5 TS2322 diagnostics, got ${ts2322}: ${wpe_diag_keys(st)}'
	assert !wpe_has_code(st, 2355)
}

fn test_wpe_mutual_class_type_alias_indexed_access() {
	mut files := map[string]string{}
	files['types.ts'] = '
import type { AppLike } from "./app";

export type AppLikeProps = {
	canvas: HTMLCanvasElement;
	interactiveCanvas: HTMLCanvasElement | null;
	label: string;
	run: AppLike["run"];
	check: AppLike["check"];
	compute: AppLike["compute"];
	asyncOp: AppLike["asyncOp"];
	narrow: AppLike["narrow"];
};

export interface HTMLCanvasElement {
	width: number;
}
'
	files['app.ts'] = '
import type { AppLikeProps } from "./types";

export class AppLike {
	canvas: AppLikeProps["canvas"];
	interactiveCanvas: AppLikeProps["interactiveCanvas"] = null;
	label: AppLikeProps["label"] = "ok";

	constructor(canvas: AppLikeProps["canvas"]) {
		this.canvas = canvas;
	}

	public run = (x: number) => {
		const y = x + 1;
		void y;
	};

	public check = (ok: boolean) => {
		if (ok) {
			return true;
		}
		return false;
	};

	public compute = (a: number, b: number) => {
		return a + b;
	};

	public asyncOp = async (flag: boolean) => {
		if (flag) {
			await Promise.resolve();
		}
	};

	public narrow = (s: string | null) => {
		if (!s) {
			return "";
		}
		return s.trim();
	};
}
'
	for i in 0 .. 4 {
		files['consumer_${i}.ts'] = '
import type { AppLikeProps } from "./types";
import { AppLike } from "./app";

export function use${i}(p: AppLikeProps, a: AppLike) {
	const r1: void = p.run(1);
	const r2: boolean = p.check(true);
	const r3: number = p.compute(1, 2);
	const r4: Promise<void> = p.asyncOp(false);
	const r5: string = p.narrow(null);
	const bad: string = p.check(true);
	const bad2: number = a.narrow("x");
	void r1; void r2; void r3; void r4; void r5; void bad; void bad2;
}
'
	}
	st := wpe_run(files, true)
	par := wpe_run(files, false)
	assert wpe_diag_keys(st) == wpe_diag_keys(par)
	mut ts2322 := 0
	for d in st {
		if d.code == 2322 {
			ts2322++
		}
	}
	assert ts2322 == 8, 'expected 8 TS2322 diagnostics, got ${ts2322}: ${wpe_diag_keys(st)}'
}

fn test_wpe_circular_type_alias_still_reports_ts2456() {
	mut files := map[string]string{}
	files['cyc.ts'] = '
type Loop = Loop;
export const x: Loop = 1 as any;
'
	st := wpe_run(files, true)
	par := wpe_run(files, false)
	assert wpe_diag_keys(st) == wpe_diag_keys(par)
	assert wpe_has_code(st, 2456)
}

fn test_wpe_class_render_jsx_return_and_body_diag() {
	mut files := map[string]string{}
	files['jsx.d.ts'] = '
declare namespace JSX {
	interface Element {
		kind: "el";
	}
	interface IntrinsicElements {
		div: { title?: string };
	}
}
'
	files['comp.tsx'] = '
export class View {
	public render() {
		return <div title="ok" />;
	}
	public badRender() {
		return <div title={123} />;
	}
}
'
	files['use.tsx'] = '
import { View } from "./comp";

const v = new View();
const el: JSX.Element = v.render();
const bad: number = v.render();
void el; void bad;
'
	st := wpe_run(files, true)
	par := wpe_run(files, false)
	assert wpe_diag_keys(st) == wpe_diag_keys(par)
	mut ts2322 := 0
	for d in st {
		if d.code == 2322 {
			ts2322++
		}
	}
	assert ts2322 >= 2, 'expected >= 2 TS2322 diagnostics, got ${ts2322}: ${wpe_diag_keys(st)}'
}
