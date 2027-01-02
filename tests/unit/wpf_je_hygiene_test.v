module main

import os
import src.mem

fn test_wpf_configure_allocator_decay_if_unset_respects_malloc_conf() {
	had_env := os.getenv_opt('MALLOC_CONF')
	defer {
		if prev := had_env {
			os.setenv('MALLOC_CONF', prev, true)
		} else {
			os.unsetenv('MALLOC_CONF')
		}
	}

	os.setenv('MALLOC_CONF', 'dirty_decay_ms:500,muzzy_decay_ms:0', true)
	assert !mem.configure_allocator_decay_if_unset(200, 0)

	// Empty string still counts as an explicit MALLOC_CONF override (matches init()).
	os.setenv('MALLOC_CONF', '', true)
	assert !mem.configure_allocator_decay_if_unset(200, 0)

	os.unsetenv('MALLOC_CONF')
	_ = mem.configure_allocator_decay_if_unset(250, 0)
}

fn test_wpf_cli_has_no_unguarded_decay_overrides() {
	cli_src := os.read_file('src/cli/cli.v') or { panic(err) }
	assert !cli_src.contains('mem.configure_allocator_decay(')
	assert cli_src.count('mem.configure_allocator_decay_if_unset(200, 0)') == 4

	je_hdr := os.read_file('src/cli/je_conf.h') or { panic(err) }
	assert je_hdr.contains('narenas:8')
	assert je_hdr.contains('dirty_decay_ms:250')
	assert je_hdr.contains('muzzy_decay_ms:0')
	assert je_hdr.contains('thp:always')
	assert je_hdr.contains('metadata_thp:always')
	assert je_hdr.contains('lg_tcache_max:15')
}
