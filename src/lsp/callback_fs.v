module lsp

import fs
import module as tsmod
import sync

pub const valid_callback_names = ['readFile', 'fileExists', 'directoryExists', 'getAccessibleEntries',
	'realpath', 'writeFile']

pub fn is_valid_callback_name(name string) bool {
	return name in valid_callback_names
}

pub type RpcCallFn = fn (method string, params_json string) !string

pub struct CallbackFS {
mut:
	base    fs.VFS
	enabled map[string]bool
	call_fn RpcCallFn = unsafe { nil }
	mu      sync.Mutex
}

pub fn new_callback_fs(base fs.VFS, callbacks []string) !&CallbackFS {
	mut enabled := map[string]bool{}
	for cb in callbacks {
		trimmed := cb.trim_space()
		if trimmed == '' {
			continue
		}
		if !is_valid_callback_name(trimmed) {
			return error("unknown callback name '${trimmed}'")
		}
		enabled[trimmed] = true
	}
	return &CallbackFS{
		base:    base
		enabled: enabled
	}
}

pub fn (mut c CallbackFS) set_call_fn(f RpcCallFn) {
	c.mu.lock()
	c.call_fn = f
	c.mu.unlock()
}

fn (c &CallbackFS) is_enabled(name string) bool {
	return c.enabled[name] or { false }
}

fn (c &CallbackFS) invoke(name string, params_json string) ?string {
	if !c.is_enabled(name) {
		return none
	}
	mut self := unsafe { c }
	self.mu.lock()
	f := self.call_fn
	self.mu.unlock()
	if isnil(f) {
		return none
	}
	res := f(name, params_json) or { return none }
	return res
}

pub fn (c &CallbackFS) use_case_sensitive_file_names() bool {
	return c.base.use_case_sensitive_file_names()
}

pub fn (c &CallbackFS) read_file(path string) ?string {
	if raw := c.invoke('readFile', json_str(path)) {
		trimmed := raw.trim_space()
		if trimmed != '' && trimmed != 'null' {
			parsed := tsmod.parse_strict_json(trimmed, 'callback.json')
			if !parsed.has_errors() && parsed.root.kind == .object_kind {
				if content_val := parsed.root.get('content') {
					if content_val.kind == .null_kind {
						return none
					}
					if content_val.kind == .string_kind {
						return content_val.str_val
					}
				}
			} else if parsed.root.kind == .string_kind {
				return parsed.root.str_val
			}
		}
	}
	return c.base.read_file(path)
}

pub fn (c &CallbackFS) file_exists(path string) bool {
	if raw := c.invoke('fileExists', json_str(path)) {
		trimmed := raw.trim_space()
		if trimmed == 'true' {
			return true
		}
		if trimmed == 'false' {
			return false
		}
	}
	return c.base.file_exists(path)
}

pub fn (c &CallbackFS) directory_exists(path string) bool {
	if raw := c.invoke('directoryExists', json_str(path)) {
		trimmed := raw.trim_space()
		if trimmed == 'true' {
			return true
		}
		if trimmed == 'false' {
			return false
		}
	}
	return c.base.directory_exists(path)
}

pub fn (mut c CallbackFS) get_accessible_entries(path string) fs.AccessibleEntries {
	if raw := c.invoke('getAccessibleEntries', json_str(path)) {
		trimmed := raw.trim_space()
		if trimmed != '' && trimmed != 'null' {
			parsed := tsmod.parse_strict_json(trimmed, 'callback.json')
			if !parsed.has_errors() && parsed.root.kind == .object_kind {
				mut files := []string{}
				mut dirs := []string{}
				if fv := parsed.root.get('files') {
					for el in fv.as_array() {
						files << el.as_string()
					}
				}
				if dv := parsed.root.get('directories') {
					for el in dv.as_array() {
						dirs << el.as_string()
					}
				}
				return fs.AccessibleEntries{
					files:       files
					directories: dirs
				}
			}
		}
	}
	return c.base.get_accessible_entries(path)
}

pub fn (c &CallbackFS) realpath(path string) string {
	if raw := c.invoke('realpath', json_str(path)) {
		trimmed := raw.trim_space()
		if trimmed != '' && trimmed != 'null' {
			parsed := tsmod.parse_strict_json(trimmed, 'callback.json')
			if !parsed.has_errors() && parsed.root.kind == .string_kind {
				return parsed.root.str_val
			}
		}
	}
	return c.base.realpath(path)
}

pub fn (mut c CallbackFS) write_file(path string, data string) ! {
	if c.is_enabled('writeFile') {
		payload := json_obj([
			JsonField{'path', json_str(path)},
			JsonField{'data', json_str(data)},
		])
		if _ := c.invoke('writeFile', payload) {
			return
		}
	}
	c.base.write_file(path, data)!
}

pub fn (mut c CallbackFS) remove(path string) ! {
	c.base.remove(path)!
}

pub fn (c &CallbackFS) stat(path string) fs.FileStat {
	if c.is_enabled('fileExists') || c.is_enabled('readFile') {
		if c.file_exists(path) {
			sz := if txt := c.read_file(path) { u64(txt.len) } else { u64(0) }
			return fs.FileStat{
				exists:  true
				is_file: true
				size:    sz
			}
		}
		if c.directory_exists(path) {
			return fs.FileStat{
				exists: true
				is_dir: true
			}
		}
	}
	return c.base.stat(path)
}
