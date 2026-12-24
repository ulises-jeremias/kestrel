module scanner

import math
import math.big

pub const max_safe_integer = f64(9007199254740991.0) // 2^53 - 1
pub const min_safe_integer = f64(-9007199254740991.0)

pub struct PseudoBigInt {
pub:
	negative     bool
	base10_value string
}

// new_pseudo_big_int constructs a normalized PseudoBigInt from a base-10 digit string and sign.
pub fn new_pseudo_big_int(value string, negative bool) PseudoBigInt {
	trimmed := value.trim_left('0')
	return PseudoBigInt{
		negative:     negative && trimmed.len > 0
		base10_value: trimmed
	}
}

// str formats a PseudoBigInt in canonical base-10 notation.
pub fn (v PseudoBigInt) str() string {
	if v.base10_value == '' {
		return '0'
	}
	if v.negative {
		return '-' + v.base10_value
	}
	return v.base10_value
}

// sign returns -1, 0, or 1 indicating the sign of v.
pub fn (v PseudoBigInt) sign() int {
	if v.base10_value == '' {
		return 0
	}
	return if v.negative { -1 } else { 1 }
}

// parse_valid_big_int parses a valid BigInt literal string into a PseudoBigInt.
pub fn parse_valid_big_int(text string) PseudoBigInt {
	if text.starts_with('-') {
		return new_pseudo_big_int(parse_pseudo_big_int(text[1..]), true)
	}
	return new_pseudo_big_int(parse_pseudo_big_int(text), false)
}

// parse_pseudo_big_int converts a BigInt literal token string into normalized base-10 digits.
pub fn parse_pseudo_big_int(raw_val string) string {
	mut s := if raw_val.ends_with('n') { raw_val[..raw_val.len - 1] } else { raw_val }
	// Remove numeric separators if any
	if s.contains('_') {
		s = s.replace('_', '')
	}
	mut b1 := u8(0)
	if s.len > 1 {
		b1 = s[1]
	}
	match b1 {
		`b`, `B` {
			bi := big.integer_from_radix(s[2..], 2) or { return '0' }
			return bi.str()
		}
		`o`, `O` {
			bi := big.integer_from_radix(s[2..], 8) or { return '0' }
			return bi.str()
		}
		`x`, `X` {
			bi := big.integer_from_radix(s[2..], 16) or { return '0' }
			return bi.str()
		}
		else {
			trimmed := s.trim_left('0')
			if trimmed.len == 0 {
				return '0'
			}
			return trimmed
		}
	}
}

// js_number_to_string formats an IEEE-754 float64 using ECMAScript number formatting rules.
pub fn js_number_to_string(n f64) string {
	if math.is_nan(n) {
		return 'NaN'
	}
	if math.is_inf(n, 1) {
		return 'Infinity'
	}
	if math.is_inf(n, -1) {
		return '-Infinity'
	}
	if n == 0.0 {
		return '0'
	}
	if n >= min_safe_integer && n <= max_safe_integer {
		i := i64(n)
		if f64(i) == n {
			return i.str()
		}
	}
	return '${n}'
}

// js_number_from_string parses an ECMAScript numeric string into an IEEE-754 f64.
pub fn js_number_from_string(raw string) f64 {
	s := raw.trim_space()
	if s == '' {
		return 0.0
	}
	if s == 'Infinity' || s == '+Infinity' {
		return math.inf(1)
	}
	if s == '-Infinity' {
		return math.inf(-1)
	}
	if s.len > 2 {
		p0 := s[0]
		p1 := s[1]
		if p0 == `0` {
			if p1 == `b` || p1 == `B` {
				bi := big.integer_from_radix(s[2..], 2) or { return math.nan() }
				return bi.str().f64()
			}
			if p1 == `o` || p1 == `O` {
				bi := big.integer_from_radix(s[2..], 8) or { return math.nan() }
				return bi.str().f64()
			}
			if p1 == `x` || p1 == `X` {
				bi := big.integer_from_radix(s[2..], 16) or { return math.nan() }
				return bi.str().f64()
			}
		}
	}
	// Strip numeric separators if present, validate chars
	clean := if s.contains('_') { s.replace('_', '') } else { s }
	if clean.len == 0 {
		return math.nan()
	}
	// Validate float syntax
	mut start := 0
	mut neg := false
	if clean[0] == `-` {
		neg = true
		start = 1
	} else if clean[0] == `+` {
		start = 1
	}
	if start >= clean.len {
		return math.nan()
	}
	first := clean[start]
	if !((first >= `0` && first <= `9`) || first == `.`) {
		return math.nan()
	}
	// Check characters
	mut i := start
	mut seen_dot := false
	mut seen_exp := false
	for i < clean.len {
		c := clean[i]
		if c >= `0` && c <= `9` {
			i++
			continue
		}
		if c == `.` && !seen_dot && !seen_exp {
			seen_dot = true
			i++
			continue
		}
		if (c == `e` || c == `E`) && !seen_exp {
			seen_exp = true
			i++
			if i < clean.len && (clean[i] == `+` || clean[i] == `-`) {
				i++
			}
			if i >= clean.len || clean[i] < `0` || clean[i] > `9` {
				return math.nan()
			}
			continue
		}
		return math.nan()
	}
	val := clean.f64()
	if neg && val == 0.0 {
		return math.copysign(0.0, -1.0)
	}
	return val
}

// parse_hex_number_string parses a `0x...` hexadecimal numeric literal into f64.
pub fn parse_hex_number_string(s string) f64 {
	if s.len <= 2 {
		return 0.0
	}
	bi := big.integer_from_radix(s[2..], 16) or { return math.nan() }
	return bi.str().f64()
}

// parse_binary_or_octal_string parses a `0b...` or `0o...` numeric literal into f64.
pub fn parse_binary_or_octal_string(s string, radix int) f64 {
	if s.len <= 2 {
		return 0.0
	}
	bi := big.integer_from_radix(s[2..], u32(radix)) or { return math.nan() }
	return bi.str().f64()
}
