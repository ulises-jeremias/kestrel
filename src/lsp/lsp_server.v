module lsp

import fs
import io

pub struct LspRunOptions {
pub:
	current_dir string
	lib_dir     string
	pipe_path   string
}

pub fn run_lsp_stdio(opts LspRunOptions) int {
	mut tr := new_stdio_transport()
	return run_lsp_with_transport(mut tr, fs.new_os_fs(), opts)
}

pub fn run_lsp_pipe(opts LspRunOptions) !int {
	mut tr := listen_unix_pipe_transport(opts.pipe_path)!
	return run_lsp_with_transport(mut tr, fs.new_os_fs(), opts)
}

pub fn run_lsp_with_transport(mut tr Transport, base_fs fs.VFS, opts LspRunOptions) int {
	mut srv := new_lsp_server(tr, base_fs, opts.current_dir, opts.lib_dir)
	defer {
		srv.free()
		tr.close()
	}
	for !srv.should_exit {
		payload := read_lsp_payload(mut tr) or {
			if err is io.Eof {
				if srv.shutdown_received {
					return 0
				}
				return 0
			}
			break
		}
		if payload == '' {
			continue
		}
		msg := parse_rpc_message(payload) or {
			write_rpc_error(mut tr, RpcId{
				present: true
				is_null: true
			}, err_parse_error, err.msg()) or {}
			continue
		}
		srv.handle_message(msg)
	}
	return srv.exit_code
}
