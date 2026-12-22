module main

import cli
import os

fn main() {
	exit(cli.run(os.args))
}
