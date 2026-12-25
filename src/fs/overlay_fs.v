module fs

import sync

pub struct OverlayEntry {
pub:
	file_name string
	content   string
	version   i32
	deleted   bool
}

// OverlayFS is a thread-safe in-memory overlay layer on top of a base VFS.
// Used for --lsp, --api, and isolated unit tests.
pub struct OverlayFS {
mut:
	base        VFS
	current_dir string
	mu          sync.RwMutex
	overlays    map[string]OverlayEntry // canonical key -> entry
}

pub fn new_overlay_fs(base VFS, current_dir string) &OverlayFS {
	return &OverlayFS{
		base:        base
		current_dir: normalize_path(current_dir)
	}
}

fn (o &OverlayFS) canon(path string) string {
	return to_path(path, o.current_dir, o.base.use_case_sensitive_file_names())
}

fn (o &OverlayFS) norm(path string) string {
	return get_normalized_absolute_path(path, o.current_dir)
}

pub fn (mut o OverlayFS) set_overlay(path string, content string, version i32) {
	key := o.canon(path)
	norm_name := o.norm(path)
	o.mu.lock()
	o.overlays[key] = OverlayEntry{
		file_name: norm_name
		content:   content
		version:   version
		deleted:   false
	}
	o.mu.unlock()
}

pub fn (mut o OverlayFS) remove_overlay(path string) {
	key := o.canon(path)
	o.mu.lock()
	o.overlays.delete(key)
	o.mu.unlock()
}

pub fn (o &OverlayFS) has_overlay(path string) bool {
	key := o.canon(path)
	mut self := unsafe { o }
	self.mu.rlock()
	defer {
		self.mu.runlock()
	}
	if entry := self.overlays[key] {
		return !entry.deleted
	}
	return false
}

pub fn (o &OverlayFS) get_overlay_version(path string) ?i32 {
	key := o.canon(path)
	mut self := unsafe { o }
	self.mu.rlock()
	defer {
		self.mu.runlock()
	}
	if entry := self.overlays[key] {
		if !entry.deleted {
			return entry.version
		}
	}
	return none
}

pub fn (mut o OverlayFS) clear_overlays() {
	o.mu.lock()
	o.overlays.clear()
	o.mu.unlock()
}

pub fn (o &OverlayFS) overlay_paths() []string {
	mut self := unsafe { o }
	self.mu.rlock()
	defer {
		self.mu.runlock()
	}
	mut out := []string{}
	for _, entry in self.overlays {
		if !entry.deleted {
			out << entry.file_name
		}
	}
	out.sort()
	return out
}

pub fn (o &OverlayFS) use_case_sensitive_file_names() bool {
	return o.base.use_case_sensitive_file_names()
}

pub fn (o &OverlayFS) file_exists(path string) bool {
	key := o.canon(path)
	mut self := unsafe { o }
	self.mu.rlock()
	if entry := self.overlays[key] {
		self.mu.runlock()
		return !entry.deleted
	}
	self.mu.runlock()
	return o.base.file_exists(path)
}

pub fn (o &OverlayFS) directory_exists(path string) bool {
	dir_canon := remove_trailing_directory_separators(o.canon(path))
	prefix := if dir_canon == '/' { '/' } else { dir_canon + '/' }
	mut self := unsafe { o }
	self.mu.rlock()
	for k, entry in self.overlays {
		if !entry.deleted && k.starts_with(prefix) {
			self.mu.runlock()
			return true
		}
	}
	self.mu.runlock()
	return o.base.directory_exists(path)
}

pub fn (o &OverlayFS) read_file(path string) ?string {
	key := o.canon(path)
	mut self := unsafe { o }
	self.mu.rlock()
	if entry := self.overlays[key] {
		if entry.deleted {
			self.mu.runlock()
			return none
		}
		res := entry.content.clone()
		self.mu.runlock()
		return res
	}
	self.mu.runlock()
	return o.base.read_file(path)
}

pub fn (mut o OverlayFS) write_file(path string, data string) ! {
	key := o.canon(path)
	norm_name := o.norm(path)
	o.mu.lock()
	prev_ver := if prev := o.overlays[key] { prev.version } else { i32(0) }
	o.overlays[key] = OverlayEntry{
		file_name: norm_name
		content:   data
		version:   prev_ver + 1
		deleted:   false
	}
	o.mu.unlock()
}

pub fn (mut o OverlayFS) remove(path string) ! {
	key := o.canon(path)
	norm_name := o.norm(path)
	o.mu.lock()
	o.overlays[key] = OverlayEntry{
		file_name: norm_name
		content:   ''
		version:   0
		deleted:   true
	}
	o.mu.unlock()
}

pub fn (mut o OverlayFS) get_accessible_entries(path string) AccessibleEntries {
	mut res := o.base.get_accessible_entries(path)
	o.mu.rlock()
	if o.overlays.len == 0 {
		o.mu.runlock()
		return res
	}
	dir_canon := remove_trailing_directory_separators(o.canon(path))
	prefix := if dir_canon == '/' { '/' } else { dir_canon + '/' }
	mut has_match := false
	for k, _ in o.overlays {
		if k.starts_with(prefix) {
			has_match = true
			break
		}
	}
	if !has_match {
		o.mu.runlock()
		return res
	}

	mut file_set := map[string]bool{}
	mut dir_set := map[string]bool{}
	for f in res.files {
		file_set[f] = true
	}
	for d in res.directories {
		dir_set[d] = true
	}

	for k, entry in o.overlays {
		if !k.starts_with(prefix) {
			continue
		}
		norm_entry := remove_trailing_directory_separators(o.norm(entry.file_name))
		// Match against normalized dir prefix too for display names
		rel := k[prefix.len..]
		if rel == '' {
			continue
		}
		if slash := rel.index('/') {
			if !entry.deleted {
				// Find original-cased segment name from norm_entry
				orig_dir := get_base_file_name(norm_entry[..norm_entry.len - (rel.len - slash)])
				if orig_dir != '' {
					dir_set[orig_dir] = true
				}
			}
		} else {
			base_name := get_base_file_name(norm_entry)
			if entry.deleted {
				file_set.delete(base_name)
			} else {
				file_set[base_name] = true
			}
		}
	}
	o.mu.runlock()

	res.files = file_set.keys()
	res.directories = dir_set.keys()
	res.files.sort()
	res.directories.sort()
	return res
}

pub fn (o &OverlayFS) realpath(path string) string {
	if o.has_overlay(path) {
		return o.norm(path)
	}
	return o.base.realpath(path)
}

pub fn (o &OverlayFS) stat(path string) FileStat {
	key := o.canon(path)
	mut self := unsafe { o }
	self.mu.rlock()
	if entry := self.overlays[key] {
		self.mu.runlock()
		if entry.deleted {
			return FileStat{}
		}
		return FileStat{
			exists:  true
			is_file: true
			size:    u64(entry.content.len)
		}
	}
	self.mu.runlock()
	if o.directory_exists(path) {
		base_st := o.base.stat(path)
		if base_st.exists {
			return base_st
		}
		return FileStat{
			exists: true
			is_dir: true
		}
	}
	return o.base.stat(path)
}
