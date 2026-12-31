module main

import os
import src.cli
import src.fs

struct P15bOutCap {
mut:
	out string
	err string
}

fn run_p15b_cli(args []string, cwd string) (int, string, string) {
	mut cap := &P15bOutCap{}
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

fn p15b_tmp_dir(tag string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel-p15b-trpc-${tag}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

fn test_p15b_trpc_exclude_merge_async_iterables_tuple() {
	tmp := p15b_tmp_dir('tuple')
	defer {
		os.rmdir_all(tmp) or {}
	}
	ts_file := fs.combine_paths(tmp, 'merge.ts')
	os.write_file(ts_file, '
type ManagedIteratorResult<TYield, TReturn> =
	| { status: "yield"; value: TYield }
	| { status: "return"; value: TReturn }
	| { status: "error"; error: unknown };

interface ManagedIterator<TYield, TReturn> {
	pull: () => undefined;
	destroy: () => Promise<void>;
}

export function mergeAsyncIterables<TYield>(
	iterator: ManagedIterator<TYield, void>,
	result: ManagedIteratorResult<TYield, void>,
) {
	const buffer: Array<
		[
			iterator: ManagedIterator<TYield, void>,
			result: Exclude<
				ManagedIteratorResult<TYield, void>,
				{ status: "return" }
			>,
		]
	> = [];

	switch (result.status) {
		case "yield":
			buffer.push([iterator, result]);
			break;
		case "error":
			buffer.push([iterator, result]);
			break;
		case "return":
			// @ts-expect-error return result must stay excluded
			buffer.push([iterator, result]);
			break;
	}
	return buffer;
}

export function directCond<TYield>(r: { status: "yield"; value: TYield }) {
	const ok: { status: "yield"; value: TYield } extends { status: "return" }
		? never
		: { status: "yield"; value: TYield } = r;
	// @ts-expect-error definitely false branch must evaluate to never
	const bad: { status: "yield"; value: TYield } extends { status: "return" }
		? { status: "yield"; value: TYield }
		: never = r;
	return [ok, bad] as const;
}

export function unionExtends<TYield>(
	r: { status: "yield"; value: TYield },
) {
	const ok: Exclude<
		ManagedIteratorResult<TYield, void>,
		{ status: "return" } | { status: "error" }
	> = r;
	return ok;
}

export function unionPropDisjoint<T>(
	okVal: { status: "a" | "b"; value: T } extends { status: "a" } ? "yes" : "no",
) {
	const n: "no" = okVal;
	return n;
}

export function soundnessDeferred<T>(
	r: { status: "yield"; value: T },
	v: { a: T } extends { a: never } ? "yes" : "no",
	u: { status: "yield"; value: T } extends { status: "yield"; value: string }
		? number
		: { status: "yield"; value: T },
) {
	// @ts-expect-error type parameter in matching property must stay deferred
	const bad1: "no" = v;
	// @ts-expect-error type parameter in matching property must stay deferred
	const bad2: { status: "yield"; value: T } = u;
	// @ts-expect-error type parameter in matching property must stay deferred
	const bad3: Exclude<
		ManagedIteratorResult<T, void>,
		{ status: "yield"; value: string }
	> = r;
	return [bad1, bad2, bad3] as const;
}
') or {
		panic(err)
	}

	st_code, st_out, st_err := run_p15b_cli(['kestrel', '--noEmit', '--strict', '--singleThreaded',
		ts_file], tmp)
	fast_code, fast_out, fast_err := run_p15b_cli(['kestrel', '--noEmit', '--strict', '--fast',
		ts_file], tmp)
	def_code, def_out, def_err := run_p15b_cli(['kestrel', '--noEmit', '--strict', ts_file], tmp)

	assert st_code == 0, 'expected 0 errors in ST, got rc=${st_code}:\n${st_out}\n${st_err}'
	assert st_out == '', 'expected empty stdout in ST:\n${st_out}'
	assert st_err == '', 'expected empty stderr in ST:\n${st_err}'
	assert st_code == fast_code, 'exit mismatch ST=${st_code} fast=${fast_code}'
	assert st_out == fast_out, 'output mismatch ST vs fast:\nST:\n${st_out}\nFAST:\n${fast_out}'
	assert st_err == fast_err, 'stderr mismatch ST vs fast:\nST:\n${st_err}\nFAST:\n${fast_err}'
	assert st_code == def_code, 'exit mismatch ST=${st_code} default=${def_code}'
	assert st_out == def_out, 'output mismatch ST vs default:\nST:\n${st_out}\nDEF:\n${def_out}'
	assert st_err == def_err, 'stderr mismatch ST vs default:\nST:\n${st_err}\nDEF:\n${def_err}'
}

fn test_p15b_trpc_exclude_non_strict() {
	tmp := p15b_tmp_dir('nonstrict')
	defer {
		os.rmdir_all(tmp) or {}
	}
	ts_file := fs.combine_paths(tmp, 'ns.ts')
	os.write_file(ts_file, '
type Result<T> =
	| { status: "yield"; value: T }
	| { status: "return"; value: void };

export function f<T>(r: { status: "yield"; value: T }) {
	const ok: Exclude<Result<T>, { status: "return" }> = r;
	return ok;
}

export function nullProp<T>(
	x: { status: null; value: T } extends { status: never } ? "yes" : "no",
) {
	return x;
}
') or {
		panic(err)
	}

	st_code, st_out, st_err := run_p15b_cli(['kestrel', '--noEmit', '--strict', 'false',
		'--singleThreaded', ts_file], tmp)
	fast_code, fast_out, fast_err := run_p15b_cli(['kestrel', '--noEmit', '--strict', 'false',
		'--fast', ts_file], tmp)
	assert st_code == 0, 'expected 0 errors in non-strict ST:\n${st_out}\n${st_err}'
	assert st_code == fast_code, 'exit mismatch ST=${st_code} fast=${fast_code}'
	assert st_out == fast_out, 'output mismatch ST vs fast:\nST:\n${st_out}\nFAST:\n${fast_out}'
	assert st_err == fast_err, 'stderr mismatch ST vs fast:\nST:\n${st_err}\nFAST:\n${fast_err}'
}
