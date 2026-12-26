module fs

import os
import sync

$if linux {
	#include <sys/inotify.h>
	#include <unistd.h>

	struct C.inotify_event {
		wd     int
		mask   u32
		cookie u32
		len    u32
	}

	fn C.inotify_init1(int) int
	fn C.inotify_add_watch(int, &char, u32) int
	fn C.inotify_rm_watch(int, int) int
	fn C.read(int, voidptr, u32) int
	fn C.close(int) int
}

pub enum WatchEventKind {
	created
	modified
	deleted
}

pub struct WatchEvent {
pub:
	path string
	kind WatchEventKind
}

pub enum WatcherMode {
	polling
	inotify
}

struct PollEntry {
mut:
	exists bool
	size   u64
	mtime  i64
}

pub struct FileWatcher {
pub:
	mode WatcherMode
mut:
	mu         sync.Mutex
	fsys       VFS
	files      map[string]PollEntry
	dirs       map[string]bool // dir -> recursive
	dir_files  map[string]map[string]PollEntry
	inotify_fd int = -1
	wd_to_path map[int]string
	path_to_wd map[string]int
	closed     bool
}

pub fn new_polling_watcher(fsys VFS) &FileWatcher {
	return &FileWatcher{
		mode:       .polling
		fsys:       fsys
		inotify_fd: -1
	}
}

pub fn new_inotify_watcher(fsys VFS) !&FileWatcher {
	$if linux {
		fd := C.inotify_init1(C.IN_NONBLOCK | C.IN_CLOEXEC)
		if fd < 0 {
			return error('inotify_init1 failed: ${os.posix_get_error_msg(C.errno)}')
		}
		return &FileWatcher{
			mode:       .inotify
			fsys:       fsys
			inotify_fd: fd
		}
	} $else {
		return error('inotify is only supported on Linux')
	}
}

pub fn new_file_watcher(fsys VFS) &FileWatcher {
	return new_inotify_watcher(fsys) or { new_polling_watcher(fsys) }
}

fn snapshot_stat(fsys VFS, path string) PollEntry {
	st := fsys.stat(path)
	if !st.exists {
		return PollEntry{}
	}
	return PollEntry{
		exists: true
		size:   st.size
		mtime:  st.mtime_sec * 1_000_000_000 + st.mtime_ns
	}
}

fn (mut w FileWatcher) scan_dir_snapshot(dir string, recursive bool, mut out map[string]PollEntry) {
	entries := w.fsys.get_accessible_entries(dir)
	for f in entries.files {
		full := combine_paths(dir, f)
		out[full] = snapshot_stat(w.fsys, full)
	}
	if recursive {
		for d in entries.directories {
			sub := combine_paths(dir, d)
			w.scan_dir_snapshot(sub, true, mut out)
		}
	}
}

pub fn (mut w FileWatcher) watch_file(path string) ! {
	norm := normalize_path(path)
	w.mu.lock()
	defer {
		w.mu.unlock()
	}
	if w.closed {
		return error('watcher is closed')
	}
	if w.mode == .inotify && w.inotify_fd >= 0 {
		$if linux {
			mask := u32(C.IN_MODIFY | C.IN_ATTRIB | C.IN_DELETE_SELF | C.IN_MOVE_SELF | C.IN_CREATE | C.IN_DELETE)
			wd := C.inotify_add_watch(w.inotify_fd, &char(norm.str), mask)
			if wd >= 0 {
				w.wd_to_path[wd] = norm
				w.path_to_wd[norm] = wd
				return
			}
		}
	}
	w.files[norm] = snapshot_stat(w.fsys, norm)
}

pub fn (mut w FileWatcher) watch_dir(dir string, recursive bool) ! {
	norm := normalize_path(dir)
	w.mu.lock()
	defer {
		w.mu.unlock()
	}
	if w.closed {
		return error('watcher is closed')
	}
	if w.mode == .inotify && w.inotify_fd >= 0 {
		$if linux {
			w.add_inotify_dir_locked(norm, recursive)
			return
		}
	}
	w.dirs[norm] = recursive
	mut snap := map[string]PollEntry{}
	w.scan_dir_snapshot(norm, recursive, mut snap)
	w.dir_files[norm] = snap.clone()
}

$if linux {
	fn (mut w FileWatcher) add_inotify_dir_locked(dir string, recursive bool) {
		mask := u32(C.IN_MODIFY | C.IN_CREATE | C.IN_DELETE | C.IN_MOVED_FROM | C.IN_MOVED_TO | C.IN_ATTRIB | C.IN_DELETE_SELF)
		wd := C.inotify_add_watch(w.inotify_fd, &char(dir.str), mask)
		if wd >= 0 {
			w.wd_to_path[wd] = dir
			w.path_to_wd[dir] = wd
			w.dirs[dir] = recursive
		}
		if recursive {
			entries := w.fsys.get_accessible_entries(dir)
			for sub_name in entries.directories {
				sub := combine_paths(dir, sub_name)
				w.add_inotify_dir_locked(sub, true)
			}
		}
	}
}

pub fn (mut w FileWatcher) unwatch(path string) {
	norm := normalize_path(path)
	w.mu.lock()
	defer {
		w.mu.unlock()
	}
	w.files.delete(norm)
	w.dirs.delete(norm)
	w.dir_files.delete(norm)
	if wd := w.path_to_wd[norm] {
		$if linux {
			if w.inotify_fd >= 0 {
				C.inotify_rm_watch(w.inotify_fd, wd)
			}
		}
		w.path_to_wd.delete(norm)
		w.wd_to_path.delete(wd)
	}
}

pub fn (mut w FileWatcher) poll_events() []WatchEvent {
	w.mu.lock()
	defer {
		w.mu.unlock()
	}
	if w.closed {
		return []
	}
	mut events := []WatchEvent{}
	if w.mode == .inotify && w.inotify_fd >= 0 {
		$if linux {
			bptr := unsafe { &u8(malloc_noscan(4096)) }
			if isnil(bptr) {
				return events
			}
			defer {
				unsafe {
					free(bptr)
				}
			}
			for {
				n := int(C.read(w.inotify_fd, bptr, 4096))
				if n <= 0 {
					break
				}
				mut off := 0
				ev_sz := int(sizeof(C.inotify_event))
				for off + ev_sz <= n {
					mut ev := C.inotify_event{}
					unsafe {
						C.memcpy(&ev, bptr + off, ev_sz)
					}
					mut name := ''
					if ev.len > 0 && off + ev_sz + int(ev.len) <= n {
						name_ptr := unsafe { &char(bptr + off + ev_sz) }
						name = unsafe { cstring_to_vstring(name_ptr) }
					}
					base := w.wd_to_path[ev.wd] or { '' }
					full := if name != '' && base != '' {
						combine_paths(base, name)
					} else {
						base
					}
					if full != '' {
						if (ev.mask & u32(C.IN_CREATE | C.IN_MOVED_TO)) != 0 {
							events << WatchEvent{
								path: full
								kind: .created
							}
							if (ev.mask & u32(C.IN_ISDIR)) != 0 && (w.dirs[base] or { false }) {
								w.add_inotify_dir_locked(full, true)
							}
						} else if (ev.mask & u32(C.IN_DELETE | C.IN_DELETE_SELF | C.IN_MOVED_FROM)) != 0 {
							events << WatchEvent{
								path: full
								kind: .deleted
							}
						} else if (ev.mask & u32(C.IN_MODIFY | C.IN_ATTRIB)) != 0 {
							events << WatchEvent{
								path: full
								kind: .modified
							}
						}
					}
					off += ev_sz + int(ev.len)
				}
			}
			return events
		}
	}

	// Polling mode: compare tracked files and directory snapshots
	mut file_keys := w.files.keys()
	file_keys.sort()
	for path in file_keys {
		prev := w.files[path]
		cur := snapshot_stat(w.fsys, path)
		if !prev.exists && cur.exists {
			events << WatchEvent{
				path: path
				kind: .created
			}
		} else if prev.exists && !cur.exists {
			events << WatchEvent{
				path: path
				kind: .deleted
			}
		} else if prev.exists && cur.exists && (prev.size != cur.size || prev.mtime != cur.mtime) {
			events << WatchEvent{
				path: path
				kind: .modified
			}
		}
		w.files[path] = cur
	}

	mut dir_keys := w.dirs.keys()
	dir_keys.sort()
	for dir in dir_keys {
		rec := w.dirs[dir]
		prev_map := (w.dir_files[dir] or { map[string]PollEntry{} }).clone()
		mut cur_map := map[string]PollEntry{}
		w.scan_dir_snapshot(dir, rec, mut cur_map)

		mut cur_paths := cur_map.keys()
		cur_paths.sort()
		for p in cur_paths {
			cur := cur_map[p]
			if prev := prev_map[p] {
				if prev.size != cur.size || prev.mtime != cur.mtime {
					events << WatchEvent{
						path: p
						kind: .modified
					}
				}
			} else {
				events << WatchEvent{
					path: p
					kind: .created
				}
			}
		}
		mut prev_paths := prev_map.keys()
		prev_paths.sort()
		for p in prev_paths {
			if p !in cur_map {
				events << WatchEvent{
					path: p
					kind: .deleted
				}
			}
		}
		w.dir_files[dir] = cur_map.clone()
	}
	return events
}

pub fn (mut w FileWatcher) close() {
	w.mu.lock()
	defer {
		w.mu.unlock()
	}
	if w.closed {
		return
	}
	w.closed = true
	if w.inotify_fd >= 0 {
		$if linux {
			C.close(w.inotify_fd)
		}
		w.inotify_fd = -1
	}
	w.files.clear()
	w.dirs.clear()
	w.dir_files.clear()
	w.wd_to_path.clear()
	w.path_to_wd.clear()
}
