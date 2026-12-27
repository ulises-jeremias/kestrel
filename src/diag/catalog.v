// Diagnostic catalog backed by static .rodata tables in diag_catalog.h.
module diag

#include "@VMODROOT/src/diag/diag_catalog.h"

pub const diagnostic_catalog_count = 2206

fn C.kestrel_diag_find_by_key(a voidptr, alen int) int
fn C.kestrel_diag_code_at(i int) u32
fn C.kestrel_diag_cat_at(i int) u8
fn C.kestrel_diag_flags_at(i int) u8
fn C.kestrel_diag_key_ptr_at(i int) &u8
fn C.kestrel_diag_key_len_at(i int) int
fn C.kestrel_diag_text_ptr_at(i int) &u8
fn C.kestrel_diag_text_len_at(i int) int

@[noinline]
fn build_diagnostic_catalog() [diagnostic_catalog_count]DiagnosticTemplate {
	mut tbl := [diagnostic_catalog_count]DiagnosticTemplate{}
	for i in 0 .. diagnostic_catalog_count {
		fl := C.kestrel_diag_flags_at(i)
		tbl[i] = DiagnosticTemplate{
			code:                            C.kestrel_diag_code_at(i)
			category:                        unsafe { DiagnosticCategory(C.kestrel_diag_cat_at(i)) }
			key:                             unsafe {
				string{
					str:    C.kestrel_diag_key_ptr_at(i)
					len:    C.kestrel_diag_key_len_at(i)
					is_lit: 1
				}
			}
			text:                            unsafe {
				string{
					str:    C.kestrel_diag_text_ptr_at(i)
					len:    C.kestrel_diag_text_len_at(i)
					is_lit: 1
				}
			}
			reports_unnecessary:             (fl & 1) != 0
			reports_deprecated:              (fl & 2) != 0
			elided_in_compatibility_pyramid: (fl & 4) != 0
		}
	}
	return tbl
}

pub const diagnostic_catalog = build_diagnostic_catalog()

// diagnostic_by_code binary-searches diagnostic_catalog for diagnostic template `code`.
@[direct_array_access]
pub fn diagnostic_by_code(code u32) ?&DiagnosticTemplate {
	mut lo := 0
	mut hi := diagnostic_catalog.len
	for lo < hi {
		mid := lo + ((hi - lo) >> 1)
		c := diagnostic_catalog[mid].code
		if c == code {
			return &diagnostic_catalog[mid]
		}
		if c < code {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return none
}

// diagnostic_by_key binary-searches the static key index for template key `key`.
@[direct_array_access]
pub fn diagnostic_by_key(key string) ?&DiagnosticTemplate {
	idx := C.kestrel_diag_find_by_key(key.str, key.len)
	if idx >= 0 {
		return &diagnostic_catalog[idx]
	}
	return none
}
