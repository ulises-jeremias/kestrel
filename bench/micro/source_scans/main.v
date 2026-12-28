module main

import src.diag
import src.fs
import src.mem
import src.scanner
import time

fn report(label string, sw time.StopWatch, sum i64) {
	println('${label} ${f64(sw.elapsed().microseconds()) / 1000:.3f} ms checksum=${sum}')
}

fn lines(label string, ending string) {
	unit := 'export const value = someFunction(input);' + ending
	buf := unit.repeat(1048576 / unit.len).bytes()
	mut sum := i64(0)
	sw := time.new_stopwatch()
	for r in 0 .. 64 {
		mut lm := diag.new_line_map_bytes(buf[r % 32..])
		sum += lm.line_starts.len + lm.line_starts[r + 1] + lm.line_starts.last()
		lm.free()
	}
	report(label, sw, sum)
}

fn jsx(label string, unit string) {
	text := unit.repeat(524288 / unit.len)
	mut atoms := mem.new_atom_table()
	mut sum := i64(0)
	sw := time.new_stopwatch()
	for _ in 0 .. 32 {
		mut s := scanner.new_scanner(text, .jsx, .es_next, atoms)
		for s.scan_jsx_token(true) != .end_of_file {
			sum += 1 + s.token_value().len
		}
		s.free()
	}
	report(label, sw, sum)
	atoms.free()
}

fn paths(label string, prefix string, rounds int) {
	mut names := []string{}
	for i in 0 .. 256 {
		names << '${prefix}${i}.ts'
	}
	mut sum := i64(0)
	sw := time.new_stopwatch()
	for _ in 0 .. rounds {
		for name in names {
			sum += fs.normalize_path(name).len
		}
	}
	report(label, sw, sum)
}

fn main() {
	lines('lf', '\n')
	lines('crlf', '\r\n')
	lines('unicode', ' // —\u2028')
	jsx('short', 'Hello<')
	jsx('long', 'Text with some words and spaces. '.repeat(6) + '<')
	jsx('indent', '\n' + ' '.repeat(48) + '{')
	paths('short_path', 'src/a', 3000)
	paths('clean', '/home/user/project/packages/compiler/src/generated/component', 3000)
	paths('dotfile', '/home/user/project/.cache/generated/component', 3000)
	paths('parent', '/home/user/project/src/../lib/component', 300)
}
