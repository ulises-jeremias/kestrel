module main

import src.module as tsmod
import time

// Run from the repository root with v -prod -cc gcc run bench/micro/json_strings
fn bench(label string, value string, rounds int) {
	mut entries := []string{}
	for i in 0 .. 128 {
		entries << '"@example/package-${i}":"${value}"'
	}
	doc := '{"name":"example","dependencies":{' + entries.join(',') + '}}'
	mut checksum := 0
	sw := time.new_stopwatch()
	for _ in 0 .. rounds {
		fields, ok := tsmod.parse_package_json_selective(doc)
		if !ok {
			panic('invalid fixture')
		}
		checksum += fields.name.value.len
	}
	ms := f64(sw.elapsed().microseconds()) / 1000
	println('${label} ${doc.len} B x ${rounds}: ${ms:.3f} ms checksum=${checksum}')
}

fn main() {
	bench('versions', '^1.2.3', 10000)
	bench('paths', 'file:../' + 'long-directory/'.repeat(16) + 'pkg', 3000)
	bench('escaped', 'file:../' + 'long-directory/'.repeat(16) + r'pkg\u002dname', 3000)
}
