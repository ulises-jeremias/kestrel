module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p19d_run(files map[string]string, opts tsmod.CompilerOptions, mode_single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p19d_${os.getpid()}_${mode_single}')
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

fn test_p19d_renderhook_parameters_tuple_vs_array() {
	files := {
		'test.ts': 'declare function useLocalStorageState<S>(
  key: string,
  initialState: S | ((value?: unknown, rawValue?: unknown) => S)
): [S, (value: S | ((prevState: S) => S)) => void];

interface RenderHookOptions<Props> {
  initialProps?: Props | undefined;
}
declare function renderHook<Result, Props>(
  render: (initialProps: Props) => Result,
  options?: RenderHookOptions<Props> | undefined
): { result: { current: Result } };

const r1 = renderHook(
  (args: Parameters<typeof useLocalStorageState>) =>
    useLocalStorageState(args[0], args[1]),
  { initialProps: ["key", "default value"] }
);
const fnInit = () => "default value";
const r2 = renderHook(
  (args: Parameters<typeof useLocalStorageState>) =>
    useLocalStorageState(args[0], args[1]),
  { initialProps: ["key", fnInit] }
);
const r3 = renderHook(
  (args: [string, number]) => args[0].length + args[1],
  { initialProps: ["key", 42] }
);
const r4 = renderHook(
  (args: [string, number]): number => args[0].length + args[1],
  { initialProps: ["key", 42] }
);
const badTuple = renderHook(
  (args: [string, number]) => args[0].length + args[1],
  { initialProps: ["key", "wrong"] }
);
declare const arr: string[];
declare function h<T>(cb: (x: T) => void, o: { p?: T }): T;
const badArr = h((x: [string, unknown]) => {}, { p: arr });
const badArrCheck: boolean = badArr;
'
	}
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	for mode_single in [true, false] {
		diags := p19d_run(files, opts, mode_single)
		assert diags.len == 3, 'mode_single=${mode_single}: expected 3 diags, got ${diags.len}: ${diags}'
		assert diags[0].code == 2322 && diags[0].message.contains('["key", "wrong"]') && diags[0].message.contains('[string, number] | undefined'), 'got: ${diags[0]}'
		assert diags[1].code == 2322 && diags[1].message.contains("'string[]' is not assignable to type '[string, unknown]'"), 'got: ${diags[1]}'
		assert diags[2].code == 2322 && diags[2].message.contains("'[string, unknown]' is not assignable to type 'boolean'"), 'got: ${diags[2]}'
	}
}

fn test_p19d_contra_edge_cases() {
	files := {
		'test.ts': 'declare function pair<T>(a: T, cb1: (x: T) => void, cb2: (x: T) => void): T;
const p1 = pair(["a", "b"], (x: [string, string]) => {}, (x: [number, number]) => {});
const bp1: boolean = p1;

declare function gc<T extends string[]>(a: T, cb: (x: T) => void): T;
const p2 = gc(["a", "b"], (x: [number, number]) => {});
const bp2: boolean = p2;

declare function gr<T>(o: { p: T }, cb: (x: T) => void): T;
const p3 = gr({ p: ["a", 1] }, (x: readonly [string, number]) => {});
const p3ok: readonly [string, number] = p3;
const p4 = gr({ p: ["a", "b"] }, (x: readonly string[]) => {});
const p4ok: readonly string[] = p4;
const p4bad: string[] = p4;
'
	}
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	diags := p19d_run(files, opts, true)
	assert diags.len == 5, 'expected 5 diags, got ${diags.len}: ${diags}'
	assert diags[0].code == 2345 && diags[0].message.contains('(x: [string, string]) => void'), 'got: ${diags[0]}'
	assert diags[1].code == 2322 && diags[1].message.contains("'string[]'"), 'got: ${diags[1]}'
	assert diags[2].code == 2345 && diags[2].message.contains('(x: [number, number]) => void'), 'got: ${diags[2]}'
	assert diags[3].code == 2322 && diags[3].message.contains('\'("a" | "b")[]\''), 'got: ${diags[3]}'
	assert diags[4].code == 2322 && diags[4].message.contains("'ReadonlyArray<string>'"), 'got: ${diags[4]}'
}

fn test_p19d_union_fallback_candidate_constraint() {
	files := {
		'test.ts': 'const CHART_PALETTE_LIGHT = [
  ["#7553FF"],
  ["#7553FF", "#3A1873"],
  ["#7553FF", "#3A1873", "#F0369A"],
] as const;
const CHART_PALETTE_DARK = [
  ["#7553FF"],
  ["#7553FF", "#3A1873"],
  ["#7553FF", "#3A1873", "#F0369A"],
] as const;
type ChartColorPalette = typeof CHART_PALETTE_LIGHT | typeof CHART_PALETTE_DARK;
type ColorLength = (typeof CHART_PALETTE_LIGHT | typeof CHART_PALETTE_DARK)["length"];
type TupleOf<N extends number, A extends unknown[] = []> = A["length"] extends N
  ? A
  : TupleOf<N, [...A, A["length"]]>;
type ValidLengthArgument = TupleOf<ColorLength>[number];

declare function makeChartColorPalette<T extends ChartColorPalette>(
  palette: T
): <Length extends ValidLengthArgument>(length: Length | number | "all") => T[Length];

interface Theme {
  chart: {
    getColorPalette: ReturnType<typeof makeChartColorPalette>;
  };
}
declare const theme: Theme;
const c1 = theme.chart.getColorPalette(1);
const c2 = theme.chart.getColorPalette(Math.max(0, 1));
const c3 = theme.chart.getColorPalette("all");
const c4 = theme.chart.getColorPalette(99);
const c5 = theme.chart.getColorPalette(1 as 1 | "all");
const b1: number = c1;
const b2: number = c2;
const b3: number = c3;
const b4: number = c4;
const b5: number = c5;

declare function h<T extends string = "def">(x: T | number): T;
const h1 = h(42);
const h2 = h("hi");
const bh1: null = h1;
const bh2: null = h2;

declare function hc<T extends string | number>(x: T | null): T;
const hc1 = hc(null);
const bhc1: boolean = hc1;

declare function hn<T>(x: T | null): T;
const hn1 = hn(null);
const bhn1: boolean = hn1;
'
	}
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	for mode_single in [true, false] {
		diags := p19d_run(files, opts, mode_single)
		assert diags.len == 9, 'mode_single=${mode_single}: expected 9 TS2322 diags, got ${diags.len}: ${diags}'
		for d in diags {
			assert d.code == 2322, 'expected TS2322, got ${d}'
			assert !d.message.contains('[Length]'), 'unexpected [Length] leak in: ${d.message}'
		}
		assert diags[0].message.contains('["#7553FF", "#3A1873"]'), 'got: ${diags[0]}'
		assert diags[1].message.contains('["#7553FF"]'), 'got: ${diags[1]}'
		assert diags[2].message.contains('["#7553FF"]'), 'got: ${diags[2]}'
		assert diags[3].message.contains('["#7553FF"]'), 'got: ${diags[3]}'
		assert diags[4].message.contains('["#7553FF"]'), 'got: ${diags[4]}'
		assert diags[5].message.contains("'string'"), 'got: ${diags[5]}'
		assert diags[6].message.contains('\'"hi"\''), 'got: ${diags[6]}'
		assert diags[7].message.contains("'string | number'"), 'got: ${diags[7]}'
		assert diags[8].message.contains("'null'"), 'got: ${diags[8]}'
	}
}
