module fs

pub struct FileStat {
pub:
	exists     bool
	is_dir     bool
	is_file    bool
	is_symlink bool
	size       u64
	mtime_sec  i64
	mtime_ns   i64
}

pub struct AccessibleEntries {
pub mut:
	files       []string
	directories []string
	symlinks    []string
}

pub interface VFS {
	use_case_sensitive_file_names() bool
	file_exists(path string) bool
	directory_exists(path string) bool
	read_file(path string) ?string
	realpath(path string) string
	stat(path string) FileStat
mut:
	write_file(path string, data string) !
	remove(path string) !
	get_accessible_entries(path string) AccessibleEntries
}
