module main

import os
import src.cli
import src.fs

struct P14JSDocOutCap {
mut:
	out string
	err string
}

fn run_p14_jsdoc_cli(args []string, cwd string) (int, string, string) {
	mut cap := &P14JSDocOutCap{}
	fsys := fs.new_os_fs()
	io := cli.CliIo{
		out_fn: fn [mut cap] (s string) {
			cap.out += s
		}
		err_fn: fn [mut cap] (s string) {
			cap.err += s
		}
		is_tty: false
	}
	code := cli.run_with_io(args, cwd, fsys, io)
	return code, cap.out, cap.err
}

fn p14_jsdoc_tmp_dir(tag string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel-p14jsdoc-ut-${tag}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

fn test_p14_jsdoc_strict_optional_properties_typedef_alias_and_object() {
	tmp := p14_jsdoc_tmp_dir('strict_opt')
	defer {
		os.rmdir_all(tmp) or {}
	}
	a_js := fs.combine_paths(tmp, 'a.js')
	os.write_file(a_js, '/**
 * @typedef {object} A
 * @property {number} [value]
 */

/** @type {A} */
const a = { value: undefined }; // error

/**
 * @typedef {{ value?: number }} B
 */

/** @type {B} */
const b = { value: undefined }; // error
') or {
		panic(err)
	}

	code, out, _ := run_p14_jsdoc_cli(['kestrel', '--target', 'es2015', '--strictNullChecks',
		'--exactOptionalPropertyTypes', '--allowJs', '--checkJs', '--noEmit', a_js], tmp)
	assert code != 0, 'expected TS2375 errors, got exit 0'
	assert out.contains('a.js(7,7): error TS2375:'), 'missing TS2375 for A: ${out}'
	assert out.contains("not assignable to type 'A'"), 'expected alias name A: ${out}'
	assert out.contains('a.js(14,7): error TS2375:'), 'missing TS2375 for B: ${out}'
	assert out.contains("not assignable to type 'B'"), 'expected alias name B: ${out}'
}

fn test_p14_jsdoc_non_identifier_properties_and_param_return_typing() {
	tmp := p14_jsdoc_tmp_dir('non_ident')
	defer {
		os.rmdir_all(tmp) or {}
	}
	idx_js := fs.combine_paths(tmp, 'index.js')
	os.write_file(idx_js, '/**
 * @typedef {Object} ButtonProps
 * @property {string} label The button label
 * @property {string | null | undefined} [data-test-name] Test automation attribute
 * @property {string | null | undefined} [aria-label] Accessibility label
 */

/**
 * @param {ButtonProps} props
 * @returns {ButtonProps}
 */
export function Button(props) {
    return { ...props }
}

/**
 * @callback ButtonPropsCallback
 * @param {ButtonProps} [props-like]
 * @returns {ButtonProps}
 */
') or {
		panic(err)
	}

	code, out, err := run_p14_jsdoc_cli(['kestrel', '--strict', '--allowJs', '--checkJs',
		'--noEmit', idx_js], tmp)
	assert code == 0, 'expected 0 errors for valid ButtonProps, got out=${out} err=${err}'
	assert out.trim_space() == '', 'unexpected diagnostics: ${out}'

	// Verify ButtonProps properties (including bracketed non-identifier names) and @returns are real types, not any.
	bad_js := fs.combine_paths(tmp, 'bad.js')
	os.write_file(bad_js, '/**
 * @typedef {Object} ButtonProps
 * @property {string} label
 * @property {string | null | undefined} [data-test-name]
 */

/**
 * @param {ButtonProps} props
 * @returns {ButtonProps}
 */
export function BadButton(props) {
    return { ...props, "data-test-name": 123 }
}

/**
 * @param {number} n
 * @returns {string}
 */
export const badFn = (n) => {
    return n;
};

/**
 * @param {number} [opt]
 * @returns {number}
 */
export function useOpt(opt) {
    return opt;
}
') or {
		panic(err)
	}

	code2, out2, _ := run_p14_jsdoc_cli(['kestrel', '--strict', '--allowJs', '--checkJs',
		'--noEmit', bad_js], tmp)
	assert code2 != 0, 'expected errors for bad JSDoc usages'
	assert !out2.contains('TS7006'), 'unexpected TS7006 with @param present: ${out2}'
	assert out2.contains('bad.js(12,24): error TS2322:'), 'expected TS2322 on non-identifier property data-test-name: ${out2}'
	assert out2.contains('bad.js(20,5): error TS2322:'), 'expected TS2322 on arrow @returns mismatch: ${out2}'
	assert out2.contains('bad.js(28,5): error TS2322:'), 'expected TS2322 on optional @param return mismatch: ${out2}'
}

fn test_p14_jsdoc_multiple_typedefs_and_wrappers_isolated() {
	tmp := p14_jsdoc_tmp_dir('multi')
	defer {
		os.rmdir_all(tmp) or {}
	}
	f_js := fs.combine_paths(tmp, 'multi.js')
	os.write_file(f_js, '/**
 * @typedef {object} First
 * @property {number} a
 */

/**
 * @typedef {object} Second
 * @property {string} b
 * @property {number=} optEq
 * @property {?string} nullable
 * @property {!string} nonNull
 * @property {*} anything
 */

/** @type {First} */
const x = { a: 1 };

/** @type {Second} */
const y = { b: "ok", nullable: null, nonNull: "s", anything: true };

/** @type {Second} */
const z = { b: "ok", nullable: null, nonNull: "s", anything: true, optEq: "nope" };
') or {
		panic(err)
	}

	code, out, _ := run_p14_jsdoc_cli(['kestrel', '--strict', '--allowJs', '--checkJs',
		'--noEmit', f_js], tmp)
	assert code != 0, 'expected error for optEq: "nope"'
	assert !out.contains("Property 'b' is missing"), 'Second leaked into First: ${out}'
	assert out.contains('multi.js(22,68): error TS2322:'), 'expected optEq TS2322 at line 22 col 68: ${out}'
}

fn test_p14_jsdoc_has_zero_effect_on_ts_files() {
	tmp := p14_jsdoc_tmp_dir('ts_noop')
	defer {
		os.rmdir_all(tmp) or {}
	}
	f_ts := fs.combine_paths(tmp, 'plain.ts')
	os.write_file(f_ts, '/**
 * @param {string} x
 * @returns {number}
 */
export function f(x) {
    return x;
}

/** @type {number} */
export const s = "hello";
') or {
		panic(err)
	}

	code, out, _ := run_p14_jsdoc_cli(['kestrel', '--strict', '--noEmit', f_ts], tmp)
	assert code != 0, 'expected TS7006 in .ts file'
	assert out.contains('error TS7006:'), 'TS file must ignore JSDoc @param: ${out}'
	assert !out.contains('error TS2322:'), 'TS file must ignore JSDoc @type/@returns: ${out}'
}
