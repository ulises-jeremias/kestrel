module main

import cli
import os

$if !gcboehm ? {
	#include "@VMODROOT/src/cli/je_conf.h"
	$if !tinyc ? {
		#flag linux -Wl,--export-dynamic-symbol=malloc_conf -Wl,--export-dynamic-symbol=je_malloc_conf
	}
}

$if gcboehm ? {
	fn C.GC_set_free_space_divisor(u32)
}

fn C.fflush(stream voidptr) int
fn C._exit(status int)

fn main() {
	$if gcboehm ? {
		unsafe {
			C.setenv(c'GC_FREE_SPACE_DIVISOR', c'1', 0)
		}
		$if !gcboehm_opt ? {
			cur_div := os.getenv('GC_FREE_SPACE_DIVISOR')
			if cur_div == '' || cur_div == '1' {
				C.GC_set_free_space_divisor(1)
			}
		}
	}
	code := cli.run(os.args)
	$if !gcboehm ?&& !pgo_train ?&& linux && !freestanding {
		unsafe {
			C.fflush(nil)
			C._exit(code)
		}
	}
	exit(code)
}
