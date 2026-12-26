module cli

import program
import strings

pub struct TableRow {
pub:
	name  string
	value string
}

pub struct StatsTable {
pub mut:
	rows []TableRow
}

// add appends a row to the statistics table.
pub fn (mut t StatsTable) add(name string, value string) {
	t.rows << TableRow{
		name:  name
		value: value
	}
}

// add_duration appends a formatted millisecond-resolution duration row to the statistics table.
pub fn (mut t StatsTable) add_duration(name string, ns u64) {
	t.rows << TableRow{
		name:  name
		value: format_duration(ns)
	}
}

// format_duration formats a nanosecond duration as `S.MMMs`.
pub fn format_duration(ns u64) string {
	millis := (ns + 500_000) / 1_000_000
	secs := millis / 1000
	rem := millis % 1000
	return '${secs}.${rem:03}s'
}

// render aligns and formats all rows in the statistics table.
pub fn (t &StatsTable) render() string {
	if t.rows.len == 0 {
		return ''
	}
	mut max_name := 0
	mut max_val := 0
	for r in t.rows {
		if r.name.len > max_name {
			max_name = r.name.len
		}
		if r.value.len > max_val {
			max_val = r.value.len
		}
	}
	name_col_width := max_name + 1 // +1 for ':'
	mut sb := strings.new_builder(512)
	for r in t.rows {
		label := '${r.name}:'
		sb.write_string(label)
		pad_name := name_col_width - label.len
		for _ in 0 .. pad_name {
			sb.write_u8(` `)
		}
		sb.write_u8(` `)
		pad_val := max_val - r.value.len
		for _ in 0 .. pad_val {
			sb.write_u8(` `)
		}
		sb.write_string(r.value)
		sb.write_u8(`\n`)
	}
	return unsafe { sb.str_and_free() }
}

// format_statistics formats `--diagnostics` / `--extendedDiagnostics` output matching TS7.
pub fn format_statistics(stats &program.ProgramStatistics) string {
	mut table := StatsTable{}
	mut prefix := ''
	if stats.is_aggregate {
		prefix = 'Aggregate '
		table.add('Projects in scope', '${stats.projects_in_scope}')
		table.add('Projects built', '${stats.projects_built}')
		table.add('Timestamps only updates', '${stats.timestamp_updates}')
	}
	table.add('${prefix}Files', '${stats.files}')
	table.add('${prefix}Lines', '${stats.lines}')
	table.add('${prefix}Identifiers', '${stats.identifiers}')
	table.add('${prefix}Symbols', '${stats.symbols}')
	table.add('${prefix}Types', '${stats.types}')
	table.add('${prefix}Instantiations', '${stats.instantiations}')
	table.add('${prefix}Memory used', '${stats.memory_used_bytes / 1024}K')
	table.add('${prefix}Memory allocs', '${stats.memory_allocs}')

	if stats.config_time_ns > 0 {
		table.add_duration('${prefix}Config time', stats.config_time_ns)
	}
	if stats.build_info_read_time_ns > 0 {
		table.add_duration('${prefix}BuildInfo read time', stats.build_info_read_time_ns)
	}
	table.add_duration('${prefix}Parse time', stats.parse_time_ns)
	if stats.bind_time_ns > 0 {
		table.add_duration('${prefix}Bind time', stats.bind_time_ns)
	}
	if stats.check_time_ns > 0 {
		table.add_duration('${prefix}Check time', stats.check_time_ns)
	}
	if stats.emit_time_ns > 0 {
		table.add_duration('${prefix}Emit time', stats.emit_time_ns)
	}
	if stats.changes_compute_time_ns > 0 {
		table.add_duration('${prefix}Changes compute time', stats.changes_compute_time_ns)
	}
	table.add_duration('${prefix}Total time', stats.total_time_ns)
	return table.render()
}
