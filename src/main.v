module main

import cli
import os

$if gcboehm ? {
	fn C.GC_set_free_space_divisor(u32)
}

fn main() {
	$if !gc_none ? {
		unsafe {
			C.setenv(c'GC_FREE_SPACE_DIVISOR', c'1', 0)
		}
		$if gcboehm ? && !gcboehm_opt ? {
			cur_div := os.getenv('GC_FREE_SPACE_DIVISOR')
			if cur_div == '' || cur_div == '1' {
				C.GC_set_free_space_divisor(1)
			}
		}
	}
	exit(cli.run(os.args))
}
