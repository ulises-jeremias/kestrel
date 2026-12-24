module diag

import compress.gzip
import os
import x.json2

pub const supported_locales = [
	'cs-CZ',
	'de-DE',
	'es-ES',
	'fr-FR',
	'it-IT',
	'ja-JP',
	'ko-KR',
	'pl-PL',
	'pt-BR',
	'ru-RU',
	'tr-TR',
	'zh-CN',
	'zh-TW',
]!

pub struct LocaleCatalog {
pub:
	tag      string
	messages map[string]string
}

// free releases the localized message map under -gc none.
pub fn (mut c LocaleCatalog) free() {
	unsafe {
		c.messages.free()
	}
}

// normalize_locale_tag canonicalizes a BCP-47 locale tag to a supported catalog tag or 'en'.
pub fn normalize_locale_tag(raw string) string {
	trimmed_ws := raw.trim_space()
	trimmed := if trimmed_ws.contains('_') {
		trimmed_ws.replace('_', '-')
	} else {
		trimmed_ws
	}
	if trimmed == '' {
		return 'en'
	}
	lower := trimmed.to_lower()
	if lower == 'en' || lower.starts_with('en-') {
		return 'en'
	}
	for loc in supported_locales {
		if loc.to_lower() == lower {
			return loc
		}
	}
	// Language-only fallback match
	lang := if lower.contains('-') { lower.all_before('-') } else { lower }
	if lang == 'zh' {
		if lower.contains('tw') || lower.contains('hk') || lower.contains('hant') {
			return 'zh-TW'
		}
		return 'zh-CN'
	}
	for loc in supported_locales {
		loc_lang := loc.all_before('-').to_lower()
		if loc_lang == lang {
			return loc
		}
	}
	return trimmed
}

// load_locale_catalog loads a gzipped JSON localized diagnostic catalog for `locale_tag`.
pub fn load_locale_catalog(locale_tag string, loc_dir string) !LocaleCatalog {
	norm := normalize_locale_tag(locale_tag)
	if norm == 'en' {
		return LocaleCatalog{
			tag:      'en'
			messages: map[string]string{}
		}
	}
	path := os.join_path(loc_dir, norm + '.json.gz')
	if !os.exists(path) {
		return error('locale catalog not found: ' + path)
	}
	compressed := os.read_bytes(path)!
	defer {
		unsafe {
			compressed.free()
		}
	}
	decompressed := gzip.decompress(compressed)!
	defer {
		unsafe {
			decompressed.free()
		}
	}
	json_str := decompressed.bytestr()
	defer {
		unsafe {
			json_str.free()
		}
	}
	raw := json2.decode[json2.Any](json_str)!
	mp := raw.as_map()
	defer {
		unsafe {
			mp.free()
		}
	}
	mut msgs := map[string]string{}
	for k, v in mp {
		msgs[k] = v.str()
	}
	return LocaleCatalog{
		tag:      norm
		messages: msgs
	}
}

// localize_template formats `tmpl` using localized template text from `cat` when available.
pub fn localize_template(tmpl &DiagnosticTemplate, cat ?&LocaleCatalog, args ...string) string {
	mut text := tmpl.text
	if c := cat {
		if localized := c.messages[tmpl.key] {
			text = localized
		}
	}
	return format_template(text, args)
}
