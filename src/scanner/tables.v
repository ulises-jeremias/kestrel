module scanner

import ast
import diag
import mem

pub const first_other = u8(0)
pub const first_name = u8(1)
pub const first_dot = u8(2)
pub const first_quote = u8(3)
pub const first_digit = u8(4)

// FIRST[256] single-byte dispatch table:
// 0 = scan_any, 1 = ASCII identifier/keyword start, 2 = dot, 3 = quote, 4 = digit, >= 18 = direct single-char SyntaxKind.
pub const first_table = [
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(3),
	u8(0),
	u8(1),
	u8(0),
	u8(0),
	u8(3),
	u8(20),
	u8(21),
	u8(0),
	u8(0),
	u8(27),
	u8(0),
	u8(2),
	u8(0),
	u8(4),
	u8(4),
	u8(4),
	u8(4),
	u8(4),
	u8(4),
	u8(4),
	u8(4),
	u8(4),
	u8(4),
	u8(58),
	u8(26),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(59),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(22),
	u8(0),
	u8(23),
	u8(0),
	u8(1),
	u8(0),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(18),
	u8(0),
	u8(19),
	u8(54),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
]!

pub const ident_start_ascii = [
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(1),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(1),
	u8(0),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
]!

pub const ident_part_ascii = [
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(1),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(1),
	u8(0),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(1),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
	u8(0),
]!

struct UnicodeRange16 {
	lo     u16
	hi     u16
	stride u16
}

struct UnicodeRange32 {
	lo     u32
	hi     u32
	stride u32
}

const unicode_ident_start_r16 = [
	UnicodeRange16{ lo: 0x41, hi: 0x5a, stride: 1 },
	UnicodeRange16{ lo: 0x61, hi: 0x7a, stride: 1 },
	UnicodeRange16{ lo: 0xaa, hi: 0xb5, stride: 11 },
	UnicodeRange16{ lo: 0xba, hi: 0xc0, stride: 6 },
	UnicodeRange16{ lo: 0xc1, hi: 0xd6, stride: 1 },
	UnicodeRange16{ lo: 0xd8, hi: 0xf6, stride: 1 },
	UnicodeRange16{ lo: 0xf8, hi: 0x2c1, stride: 1 },
	UnicodeRange16{ lo: 0x2c6, hi: 0x2d1, stride: 1 },
	UnicodeRange16{ lo: 0x2e0, hi: 0x2e4, stride: 1 },
	UnicodeRange16{ lo: 0x2ec, hi: 0x2ee, stride: 2 },
	UnicodeRange16{ lo: 0x370, hi: 0x374, stride: 1 },
	UnicodeRange16{ lo: 0x376, hi: 0x377, stride: 1 },
	UnicodeRange16{ lo: 0x37a, hi: 0x37d, stride: 1 },
	UnicodeRange16{ lo: 0x37f, hi: 0x386, stride: 7 },
	UnicodeRange16{ lo: 0x388, hi: 0x38a, stride: 1 },
	UnicodeRange16{ lo: 0x38c, hi: 0x38e, stride: 2 },
	UnicodeRange16{ lo: 0x38f, hi: 0x3a1, stride: 1 },
	UnicodeRange16{ lo: 0x3a3, hi: 0x3f5, stride: 1 },
	UnicodeRange16{ lo: 0x3f7, hi: 0x481, stride: 1 },
	UnicodeRange16{ lo: 0x48a, hi: 0x52f, stride: 1 },
	UnicodeRange16{ lo: 0x531, hi: 0x556, stride: 1 },
	UnicodeRange16{ lo: 0x559, hi: 0x560, stride: 7 },
	UnicodeRange16{ lo: 0x561, hi: 0x588, stride: 1 },
	UnicodeRange16{ lo: 0x5d0, hi: 0x5ea, stride: 1 },
	UnicodeRange16{ lo: 0x5ef, hi: 0x5f2, stride: 1 },
	UnicodeRange16{ lo: 0x620, hi: 0x64a, stride: 1 },
	UnicodeRange16{ lo: 0x66e, hi: 0x66f, stride: 1 },
	UnicodeRange16{ lo: 0x671, hi: 0x6d3, stride: 1 },
	UnicodeRange16{ lo: 0x6d5, hi: 0x6e5, stride: 16 },
	UnicodeRange16{ lo: 0x6e6, hi: 0x6ee, stride: 8 },
	UnicodeRange16{ lo: 0x6ef, hi: 0x6fa, stride: 11 },
	UnicodeRange16{ lo: 0x6fb, hi: 0x6fc, stride: 1 },
	UnicodeRange16{ lo: 0x6ff, hi: 0x710, stride: 17 },
	UnicodeRange16{ lo: 0x712, hi: 0x72f, stride: 1 },
	UnicodeRange16{ lo: 0x74d, hi: 0x7a5, stride: 1 },
	UnicodeRange16{ lo: 0x7b1, hi: 0x7ca, stride: 25 },
	UnicodeRange16{ lo: 0x7cb, hi: 0x7ea, stride: 1 },
	UnicodeRange16{ lo: 0x7f4, hi: 0x7f5, stride: 1 },
	UnicodeRange16{ lo: 0x7fa, hi: 0x800, stride: 6 },
	UnicodeRange16{ lo: 0x801, hi: 0x815, stride: 1 },
	UnicodeRange16{ lo: 0x81a, hi: 0x824, stride: 10 },
	UnicodeRange16{ lo: 0x828, hi: 0x840, stride: 24 },
	UnicodeRange16{ lo: 0x841, hi: 0x858, stride: 1 },
	UnicodeRange16{ lo: 0x860, hi: 0x86a, stride: 1 },
	UnicodeRange16{ lo: 0x870, hi: 0x887, stride: 1 },
	UnicodeRange16{ lo: 0x889, hi: 0x88e, stride: 1 },
	UnicodeRange16{ lo: 0x8a0, hi: 0x8c9, stride: 1 },
	UnicodeRange16{ lo: 0x904, hi: 0x939, stride: 1 },
	UnicodeRange16{ lo: 0x93d, hi: 0x950, stride: 19 },
	UnicodeRange16{ lo: 0x958, hi: 0x961, stride: 1 },
	UnicodeRange16{ lo: 0x971, hi: 0x980, stride: 1 },
	UnicodeRange16{ lo: 0x985, hi: 0x98c, stride: 1 },
	UnicodeRange16{ lo: 0x98f, hi: 0x990, stride: 1 },
	UnicodeRange16{ lo: 0x993, hi: 0x9a8, stride: 1 },
	UnicodeRange16{ lo: 0x9aa, hi: 0x9b0, stride: 1 },
	UnicodeRange16{ lo: 0x9b2, hi: 0x9b6, stride: 4 },
	UnicodeRange16{ lo: 0x9b7, hi: 0x9b9, stride: 1 },
	UnicodeRange16{ lo: 0x9bd, hi: 0x9ce, stride: 17 },
	UnicodeRange16{ lo: 0x9dc, hi: 0x9dd, stride: 1 },
	UnicodeRange16{ lo: 0x9df, hi: 0x9e1, stride: 1 },
	UnicodeRange16{ lo: 0x9f0, hi: 0x9f1, stride: 1 },
	UnicodeRange16{ lo: 0x9fc, hi: 0xa05, stride: 9 },
	UnicodeRange16{ lo: 0xa06, hi: 0xa0a, stride: 1 },
	UnicodeRange16{ lo: 0xa0f, hi: 0xa10, stride: 1 },
	UnicodeRange16{ lo: 0xa13, hi: 0xa28, stride: 1 },
	UnicodeRange16{ lo: 0xa2a, hi: 0xa30, stride: 1 },
	UnicodeRange16{ lo: 0xa32, hi: 0xa33, stride: 1 },
	UnicodeRange16{ lo: 0xa35, hi: 0xa36, stride: 1 },
	UnicodeRange16{ lo: 0xa38, hi: 0xa39, stride: 1 },
	UnicodeRange16{ lo: 0xa59, hi: 0xa5c, stride: 1 },
	UnicodeRange16{ lo: 0xa5e, hi: 0xa72, stride: 20 },
	UnicodeRange16{ lo: 0xa73, hi: 0xa74, stride: 1 },
	UnicodeRange16{ lo: 0xa85, hi: 0xa8d, stride: 1 },
	UnicodeRange16{ lo: 0xa8f, hi: 0xa91, stride: 1 },
	UnicodeRange16{ lo: 0xa93, hi: 0xaa8, stride: 1 },
	UnicodeRange16{ lo: 0xaaa, hi: 0xab0, stride: 1 },
	UnicodeRange16{ lo: 0xab2, hi: 0xab3, stride: 1 },
	UnicodeRange16{ lo: 0xab5, hi: 0xab9, stride: 1 },
	UnicodeRange16{ lo: 0xabd, hi: 0xad0, stride: 19 },
	UnicodeRange16{ lo: 0xae0, hi: 0xae1, stride: 1 },
	UnicodeRange16{ lo: 0xaf9, hi: 0xb05, stride: 12 },
	UnicodeRange16{ lo: 0xb06, hi: 0xb0c, stride: 1 },
	UnicodeRange16{ lo: 0xb0f, hi: 0xb10, stride: 1 },
	UnicodeRange16{ lo: 0xb13, hi: 0xb28, stride: 1 },
	UnicodeRange16{ lo: 0xb2a, hi: 0xb30, stride: 1 },
	UnicodeRange16{ lo: 0xb32, hi: 0xb33, stride: 1 },
	UnicodeRange16{ lo: 0xb35, hi: 0xb39, stride: 1 },
	UnicodeRange16{ lo: 0xb3d, hi: 0xb5c, stride: 31 },
	UnicodeRange16{ lo: 0xb5d, hi: 0xb5f, stride: 2 },
	UnicodeRange16{ lo: 0xb60, hi: 0xb61, stride: 1 },
	UnicodeRange16{ lo: 0xb71, hi: 0xb83, stride: 18 },
	UnicodeRange16{ lo: 0xb85, hi: 0xb8a, stride: 1 },
	UnicodeRange16{ lo: 0xb8e, hi: 0xb90, stride: 1 },
	UnicodeRange16{ lo: 0xb92, hi: 0xb95, stride: 1 },
	UnicodeRange16{ lo: 0xb99, hi: 0xb9a, stride: 1 },
	UnicodeRange16{ lo: 0xb9c, hi: 0xb9e, stride: 2 },
	UnicodeRange16{ lo: 0xb9f, hi: 0xba3, stride: 4 },
	UnicodeRange16{ lo: 0xba4, hi: 0xba8, stride: 4 },
	UnicodeRange16{ lo: 0xba9, hi: 0xbaa, stride: 1 },
	UnicodeRange16{ lo: 0xbae, hi: 0xbb9, stride: 1 },
	UnicodeRange16{ lo: 0xbd0, hi: 0xc05, stride: 53 },
	UnicodeRange16{ lo: 0xc06, hi: 0xc0c, stride: 1 },
	UnicodeRange16{ lo: 0xc0e, hi: 0xc10, stride: 1 },
	UnicodeRange16{ lo: 0xc12, hi: 0xc28, stride: 1 },
	UnicodeRange16{ lo: 0xc2a, hi: 0xc39, stride: 1 },
	UnicodeRange16{ lo: 0xc3d, hi: 0xc58, stride: 27 },
	UnicodeRange16{ lo: 0xc59, hi: 0xc5a, stride: 1 },
	UnicodeRange16{ lo: 0xc5d, hi: 0xc60, stride: 3 },
	UnicodeRange16{ lo: 0xc61, hi: 0xc80, stride: 31 },
	UnicodeRange16{ lo: 0xc85, hi: 0xc8c, stride: 1 },
	UnicodeRange16{ lo: 0xc8e, hi: 0xc90, stride: 1 },
	UnicodeRange16{ lo: 0xc92, hi: 0xca8, stride: 1 },
	UnicodeRange16{ lo: 0xcaa, hi: 0xcb3, stride: 1 },
	UnicodeRange16{ lo: 0xcb5, hi: 0xcb9, stride: 1 },
	UnicodeRange16{ lo: 0xcbd, hi: 0xcdd, stride: 32 },
	UnicodeRange16{ lo: 0xcde, hi: 0xce0, stride: 2 },
	UnicodeRange16{ lo: 0xce1, hi: 0xcf1, stride: 16 },
	UnicodeRange16{ lo: 0xcf2, hi: 0xd04, stride: 18 },
	UnicodeRange16{ lo: 0xd05, hi: 0xd0c, stride: 1 },
	UnicodeRange16{ lo: 0xd0e, hi: 0xd10, stride: 1 },
	UnicodeRange16{ lo: 0xd12, hi: 0xd3a, stride: 1 },
	UnicodeRange16{ lo: 0xd3d, hi: 0xd4e, stride: 17 },
	UnicodeRange16{ lo: 0xd54, hi: 0xd56, stride: 1 },
	UnicodeRange16{ lo: 0xd5f, hi: 0xd61, stride: 1 },
	UnicodeRange16{ lo: 0xd7a, hi: 0xd7f, stride: 1 },
	UnicodeRange16{ lo: 0xd85, hi: 0xd96, stride: 1 },
	UnicodeRange16{ lo: 0xd9a, hi: 0xdb1, stride: 1 },
	UnicodeRange16{ lo: 0xdb3, hi: 0xdbb, stride: 1 },
	UnicodeRange16{ lo: 0xdbd, hi: 0xdc0, stride: 3 },
	UnicodeRange16{ lo: 0xdc1, hi: 0xdc6, stride: 1 },
	UnicodeRange16{ lo: 0xe01, hi: 0xe30, stride: 1 },
	UnicodeRange16{ lo: 0xe32, hi: 0xe33, stride: 1 },
	UnicodeRange16{ lo: 0xe40, hi: 0xe46, stride: 1 },
	UnicodeRange16{ lo: 0xe81, hi: 0xe82, stride: 1 },
	UnicodeRange16{ lo: 0xe84, hi: 0xe86, stride: 2 },
	UnicodeRange16{ lo: 0xe87, hi: 0xe8a, stride: 1 },
	UnicodeRange16{ lo: 0xe8c, hi: 0xea3, stride: 1 },
	UnicodeRange16{ lo: 0xea5, hi: 0xea7, stride: 2 },
	UnicodeRange16{ lo: 0xea8, hi: 0xeb0, stride: 1 },
	UnicodeRange16{ lo: 0xeb2, hi: 0xeb3, stride: 1 },
	UnicodeRange16{ lo: 0xebd, hi: 0xec0, stride: 3 },
	UnicodeRange16{ lo: 0xec1, hi: 0xec4, stride: 1 },
	UnicodeRange16{ lo: 0xec6, hi: 0xedc, stride: 22 },
	UnicodeRange16{ lo: 0xedd, hi: 0xedf, stride: 1 },
	UnicodeRange16{ lo: 0xf00, hi: 0xf40, stride: 64 },
	UnicodeRange16{ lo: 0xf41, hi: 0xf47, stride: 1 },
	UnicodeRange16{ lo: 0xf49, hi: 0xf6c, stride: 1 },
	UnicodeRange16{ lo: 0xf88, hi: 0xf8c, stride: 1 },
	UnicodeRange16{ lo: 0x1000, hi: 0x102a, stride: 1 },
	UnicodeRange16{ lo: 0x103f, hi: 0x1050, stride: 17 },
	UnicodeRange16{ lo: 0x1051, hi: 0x1055, stride: 1 },
	UnicodeRange16{ lo: 0x105a, hi: 0x105d, stride: 1 },
	UnicodeRange16{ lo: 0x1061, hi: 0x1065, stride: 4 },
	UnicodeRange16{ lo: 0x1066, hi: 0x106e, stride: 8 },
	UnicodeRange16{ lo: 0x106f, hi: 0x1070, stride: 1 },
	UnicodeRange16{ lo: 0x1075, hi: 0x1081, stride: 1 },
	UnicodeRange16{ lo: 0x108e, hi: 0x10a0, stride: 18 },
	UnicodeRange16{ lo: 0x10a1, hi: 0x10c5, stride: 1 },
	UnicodeRange16{ lo: 0x10c7, hi: 0x10cd, stride: 6 },
	UnicodeRange16{ lo: 0x10d0, hi: 0x10fa, stride: 1 },
	UnicodeRange16{ lo: 0x10fc, hi: 0x1248, stride: 1 },
	UnicodeRange16{ lo: 0x124a, hi: 0x124d, stride: 1 },
	UnicodeRange16{ lo: 0x1250, hi: 0x1256, stride: 1 },
	UnicodeRange16{ lo: 0x1258, hi: 0x125a, stride: 2 },
	UnicodeRange16{ lo: 0x125b, hi: 0x125d, stride: 1 },
	UnicodeRange16{ lo: 0x1260, hi: 0x1288, stride: 1 },
	UnicodeRange16{ lo: 0x128a, hi: 0x128d, stride: 1 },
	UnicodeRange16{ lo: 0x1290, hi: 0x12b0, stride: 1 },
	UnicodeRange16{ lo: 0x12b2, hi: 0x12b5, stride: 1 },
	UnicodeRange16{ lo: 0x12b8, hi: 0x12be, stride: 1 },
	UnicodeRange16{ lo: 0x12c0, hi: 0x12c2, stride: 2 },
	UnicodeRange16{ lo: 0x12c3, hi: 0x12c5, stride: 1 },
	UnicodeRange16{ lo: 0x12c8, hi: 0x12d6, stride: 1 },
	UnicodeRange16{ lo: 0x12d8, hi: 0x1310, stride: 1 },
	UnicodeRange16{ lo: 0x1312, hi: 0x1315, stride: 1 },
	UnicodeRange16{ lo: 0x1318, hi: 0x135a, stride: 1 },
	UnicodeRange16{ lo: 0x1380, hi: 0x138f, stride: 1 },
	UnicodeRange16{ lo: 0x13a0, hi: 0x13f5, stride: 1 },
	UnicodeRange16{ lo: 0x13f8, hi: 0x13fd, stride: 1 },
	UnicodeRange16{ lo: 0x1401, hi: 0x166c, stride: 1 },
	UnicodeRange16{ lo: 0x166f, hi: 0x167f, stride: 1 },
	UnicodeRange16{ lo: 0x1681, hi: 0x169a, stride: 1 },
	UnicodeRange16{ lo: 0x16a0, hi: 0x16ea, stride: 1 },
	UnicodeRange16{ lo: 0x16ee, hi: 0x16f8, stride: 1 },
	UnicodeRange16{ lo: 0x1700, hi: 0x1711, stride: 1 },
	UnicodeRange16{ lo: 0x171f, hi: 0x1731, stride: 1 },
	UnicodeRange16{ lo: 0x1740, hi: 0x1751, stride: 1 },
	UnicodeRange16{ lo: 0x1760, hi: 0x176c, stride: 1 },
	UnicodeRange16{ lo: 0x176e, hi: 0x1770, stride: 1 },
	UnicodeRange16{ lo: 0x1780, hi: 0x17b3, stride: 1 },
	UnicodeRange16{ lo: 0x17d7, hi: 0x17dc, stride: 5 },
	UnicodeRange16{ lo: 0x1820, hi: 0x1878, stride: 1 },
	UnicodeRange16{ lo: 0x1880, hi: 0x18a8, stride: 1 },
	UnicodeRange16{ lo: 0x18aa, hi: 0x18b0, stride: 6 },
	UnicodeRange16{ lo: 0x18b1, hi: 0x18f5, stride: 1 },
	UnicodeRange16{ lo: 0x1900, hi: 0x191e, stride: 1 },
	UnicodeRange16{ lo: 0x1950, hi: 0x196d, stride: 1 },
	UnicodeRange16{ lo: 0x1970, hi: 0x1974, stride: 1 },
	UnicodeRange16{ lo: 0x1980, hi: 0x19ab, stride: 1 },
	UnicodeRange16{ lo: 0x19b0, hi: 0x19c9, stride: 1 },
	UnicodeRange16{ lo: 0x1a00, hi: 0x1a16, stride: 1 },
	UnicodeRange16{ lo: 0x1a20, hi: 0x1a54, stride: 1 },
	UnicodeRange16{ lo: 0x1aa7, hi: 0x1b05, stride: 94 },
	UnicodeRange16{ lo: 0x1b06, hi: 0x1b33, stride: 1 },
	UnicodeRange16{ lo: 0x1b45, hi: 0x1b4c, stride: 1 },
	UnicodeRange16{ lo: 0x1b83, hi: 0x1ba0, stride: 1 },
	UnicodeRange16{ lo: 0x1bae, hi: 0x1baf, stride: 1 },
	UnicodeRange16{ lo: 0x1bba, hi: 0x1be5, stride: 1 },
	UnicodeRange16{ lo: 0x1c00, hi: 0x1c23, stride: 1 },
	UnicodeRange16{ lo: 0x1c4d, hi: 0x1c4f, stride: 1 },
	UnicodeRange16{ lo: 0x1c5a, hi: 0x1c7d, stride: 1 },
	UnicodeRange16{ lo: 0x1c80, hi: 0x1c88, stride: 1 },
	UnicodeRange16{ lo: 0x1c90, hi: 0x1cba, stride: 1 },
	UnicodeRange16{ lo: 0x1cbd, hi: 0x1cbf, stride: 1 },
	UnicodeRange16{ lo: 0x1ce9, hi: 0x1cec, stride: 1 },
	UnicodeRange16{ lo: 0x1cee, hi: 0x1cf3, stride: 1 },
	UnicodeRange16{ lo: 0x1cf5, hi: 0x1cf6, stride: 1 },
	UnicodeRange16{ lo: 0x1cfa, hi: 0x1d00, stride: 6 },
	UnicodeRange16{ lo: 0x1d01, hi: 0x1dbf, stride: 1 },
	UnicodeRange16{ lo: 0x1e00, hi: 0x1f15, stride: 1 },
	UnicodeRange16{ lo: 0x1f18, hi: 0x1f1d, stride: 1 },
	UnicodeRange16{ lo: 0x1f20, hi: 0x1f45, stride: 1 },
	UnicodeRange16{ lo: 0x1f48, hi: 0x1f4d, stride: 1 },
	UnicodeRange16{ lo: 0x1f50, hi: 0x1f57, stride: 1 },
	UnicodeRange16{ lo: 0x1f59, hi: 0x1f5f, stride: 2 },
	UnicodeRange16{ lo: 0x1f60, hi: 0x1f7d, stride: 1 },
	UnicodeRange16{ lo: 0x1f80, hi: 0x1fb4, stride: 1 },
	UnicodeRange16{ lo: 0x1fb6, hi: 0x1fbc, stride: 1 },
	UnicodeRange16{ lo: 0x1fbe, hi: 0x1fc2, stride: 4 },
	UnicodeRange16{ lo: 0x1fc3, hi: 0x1fc4, stride: 1 },
	UnicodeRange16{ lo: 0x1fc6, hi: 0x1fcc, stride: 1 },
	UnicodeRange16{ lo: 0x1fd0, hi: 0x1fd3, stride: 1 },
	UnicodeRange16{ lo: 0x1fd6, hi: 0x1fdb, stride: 1 },
	UnicodeRange16{ lo: 0x1fe0, hi: 0x1fec, stride: 1 },
	UnicodeRange16{ lo: 0x1ff2, hi: 0x1ff4, stride: 1 },
	UnicodeRange16{ lo: 0x1ff6, hi: 0x1ffc, stride: 1 },
	UnicodeRange16{ lo: 0x2071, hi: 0x207f, stride: 14 },
	UnicodeRange16{ lo: 0x2090, hi: 0x209c, stride: 1 },
	UnicodeRange16{ lo: 0x2102, hi: 0x2107, stride: 5 },
	UnicodeRange16{ lo: 0x210a, hi: 0x2113, stride: 1 },
	UnicodeRange16{ lo: 0x2115, hi: 0x2118, stride: 3 },
	UnicodeRange16{ lo: 0x2119, hi: 0x211d, stride: 1 },
	UnicodeRange16{ lo: 0x2124, hi: 0x212a, stride: 2 },
	UnicodeRange16{ lo: 0x212b, hi: 0x2139, stride: 1 },
	UnicodeRange16{ lo: 0x213c, hi: 0x213f, stride: 1 },
	UnicodeRange16{ lo: 0x2145, hi: 0x2149, stride: 1 },
	UnicodeRange16{ lo: 0x214e, hi: 0x2160, stride: 18 },
	UnicodeRange16{ lo: 0x2161, hi: 0x2188, stride: 1 },
	UnicodeRange16{ lo: 0x2c00, hi: 0x2ce4, stride: 1 },
	UnicodeRange16{ lo: 0x2ceb, hi: 0x2cee, stride: 1 },
	UnicodeRange16{ lo: 0x2cf2, hi: 0x2cf3, stride: 1 },
	UnicodeRange16{ lo: 0x2d00, hi: 0x2d25, stride: 1 },
	UnicodeRange16{ lo: 0x2d27, hi: 0x2d2d, stride: 6 },
	UnicodeRange16{ lo: 0x2d30, hi: 0x2d67, stride: 1 },
	UnicodeRange16{ lo: 0x2d6f, hi: 0x2d80, stride: 17 },
	UnicodeRange16{ lo: 0x2d81, hi: 0x2d96, stride: 1 },
	UnicodeRange16{ lo: 0x2da0, hi: 0x2da6, stride: 1 },
	UnicodeRange16{ lo: 0x2da8, hi: 0x2dae, stride: 1 },
	UnicodeRange16{ lo: 0x2db0, hi: 0x2db6, stride: 1 },
	UnicodeRange16{ lo: 0x2db8, hi: 0x2dbe, stride: 1 },
	UnicodeRange16{ lo: 0x2dc0, hi: 0x2dc6, stride: 1 },
	UnicodeRange16{ lo: 0x2dc8, hi: 0x2dce, stride: 1 },
	UnicodeRange16{ lo: 0x2dd0, hi: 0x2dd6, stride: 1 },
	UnicodeRange16{ lo: 0x2dd8, hi: 0x2dde, stride: 1 },
	UnicodeRange16{ lo: 0x3005, hi: 0x3007, stride: 1 },
	UnicodeRange16{ lo: 0x3021, hi: 0x3029, stride: 1 },
	UnicodeRange16{ lo: 0x3031, hi: 0x3035, stride: 1 },
	UnicodeRange16{ lo: 0x3038, hi: 0x303c, stride: 1 },
	UnicodeRange16{ lo: 0x3041, hi: 0x3096, stride: 1 },
	UnicodeRange16{ lo: 0x309b, hi: 0x309f, stride: 1 },
	UnicodeRange16{ lo: 0x30a1, hi: 0x30fa, stride: 1 },
	UnicodeRange16{ lo: 0x30fc, hi: 0x30ff, stride: 1 },
	UnicodeRange16{ lo: 0x3105, hi: 0x312f, stride: 1 },
	UnicodeRange16{ lo: 0x3131, hi: 0x318e, stride: 1 },
	UnicodeRange16{ lo: 0x31a0, hi: 0x31bf, stride: 1 },
	UnicodeRange16{ lo: 0x31f0, hi: 0x31ff, stride: 1 },
	UnicodeRange16{ lo: 0x3400, hi: 0x4dbf, stride: 1 },
	UnicodeRange16{ lo: 0x4e00, hi: 0xa48c, stride: 1 },
	UnicodeRange16{ lo: 0xa4d0, hi: 0xa4fd, stride: 1 },
	UnicodeRange16{ lo: 0xa500, hi: 0xa60c, stride: 1 },
	UnicodeRange16{ lo: 0xa610, hi: 0xa61f, stride: 1 },
	UnicodeRange16{ lo: 0xa62a, hi: 0xa62b, stride: 1 },
	UnicodeRange16{ lo: 0xa640, hi: 0xa66e, stride: 1 },
	UnicodeRange16{ lo: 0xa67f, hi: 0xa69d, stride: 1 },
	UnicodeRange16{ lo: 0xa6a0, hi: 0xa6ef, stride: 1 },
	UnicodeRange16{ lo: 0xa717, hi: 0xa71f, stride: 1 },
	UnicodeRange16{ lo: 0xa722, hi: 0xa788, stride: 1 },
	UnicodeRange16{ lo: 0xa78b, hi: 0xa7ca, stride: 1 },
	UnicodeRange16{ lo: 0xa7d0, hi: 0xa7d1, stride: 1 },
	UnicodeRange16{ lo: 0xa7d3, hi: 0xa7d5, stride: 2 },
	UnicodeRange16{ lo: 0xa7d6, hi: 0xa7d9, stride: 1 },
	UnicodeRange16{ lo: 0xa7f2, hi: 0xa801, stride: 1 },
	UnicodeRange16{ lo: 0xa803, hi: 0xa805, stride: 1 },
	UnicodeRange16{ lo: 0xa807, hi: 0xa80a, stride: 1 },
	UnicodeRange16{ lo: 0xa80c, hi: 0xa822, stride: 1 },
	UnicodeRange16{ lo: 0xa840, hi: 0xa873, stride: 1 },
	UnicodeRange16{ lo: 0xa882, hi: 0xa8b3, stride: 1 },
	UnicodeRange16{ lo: 0xa8f2, hi: 0xa8f7, stride: 1 },
	UnicodeRange16{ lo: 0xa8fb, hi: 0xa8fd, stride: 2 },
	UnicodeRange16{ lo: 0xa8fe, hi: 0xa90a, stride: 12 },
	UnicodeRange16{ lo: 0xa90b, hi: 0xa925, stride: 1 },
	UnicodeRange16{ lo: 0xa930, hi: 0xa946, stride: 1 },
	UnicodeRange16{ lo: 0xa960, hi: 0xa97c, stride: 1 },
	UnicodeRange16{ lo: 0xa984, hi: 0xa9b2, stride: 1 },
	UnicodeRange16{ lo: 0xa9cf, hi: 0xa9e0, stride: 17 },
	UnicodeRange16{ lo: 0xa9e1, hi: 0xa9e4, stride: 1 },
	UnicodeRange16{ lo: 0xa9e6, hi: 0xa9ef, stride: 1 },
	UnicodeRange16{ lo: 0xa9fa, hi: 0xa9fe, stride: 1 },
	UnicodeRange16{ lo: 0xaa00, hi: 0xaa28, stride: 1 },
	UnicodeRange16{ lo: 0xaa40, hi: 0xaa42, stride: 1 },
	UnicodeRange16{ lo: 0xaa44, hi: 0xaa4b, stride: 1 },
	UnicodeRange16{ lo: 0xaa60, hi: 0xaa76, stride: 1 },
	UnicodeRange16{ lo: 0xaa7a, hi: 0xaa7e, stride: 4 },
	UnicodeRange16{ lo: 0xaa7f, hi: 0xaaaf, stride: 1 },
	UnicodeRange16{ lo: 0xaab1, hi: 0xaab5, stride: 4 },
	UnicodeRange16{ lo: 0xaab6, hi: 0xaab9, stride: 3 },
	UnicodeRange16{ lo: 0xaaba, hi: 0xaabd, stride: 1 },
	UnicodeRange16{ lo: 0xaac0, hi: 0xaac2, stride: 2 },
	UnicodeRange16{ lo: 0xaadb, hi: 0xaadd, stride: 1 },
	UnicodeRange16{ lo: 0xaae0, hi: 0xaaea, stride: 1 },
	UnicodeRange16{ lo: 0xaaf2, hi: 0xaaf4, stride: 1 },
	UnicodeRange16{ lo: 0xab01, hi: 0xab06, stride: 1 },
	UnicodeRange16{ lo: 0xab09, hi: 0xab0e, stride: 1 },
	UnicodeRange16{ lo: 0xab11, hi: 0xab16, stride: 1 },
	UnicodeRange16{ lo: 0xab20, hi: 0xab26, stride: 1 },
	UnicodeRange16{ lo: 0xab28, hi: 0xab2e, stride: 1 },
	UnicodeRange16{ lo: 0xab30, hi: 0xab5a, stride: 1 },
	UnicodeRange16{ lo: 0xab5c, hi: 0xab69, stride: 1 },
	UnicodeRange16{ lo: 0xab70, hi: 0xabe2, stride: 1 },
	UnicodeRange16{ lo: 0xac00, hi: 0xd7a3, stride: 1 },
	UnicodeRange16{ lo: 0xd7b0, hi: 0xd7c6, stride: 1 },
	UnicodeRange16{ lo: 0xd7cb, hi: 0xd7fb, stride: 1 },
	UnicodeRange16{ lo: 0xf900, hi: 0xfa6d, stride: 1 },
	UnicodeRange16{ lo: 0xfa70, hi: 0xfad9, stride: 1 },
	UnicodeRange16{ lo: 0xfb00, hi: 0xfb06, stride: 1 },
	UnicodeRange16{ lo: 0xfb13, hi: 0xfb17, stride: 1 },
	UnicodeRange16{ lo: 0xfb1d, hi: 0xfb1f, stride: 2 },
	UnicodeRange16{ lo: 0xfb20, hi: 0xfb28, stride: 1 },
	UnicodeRange16{ lo: 0xfb2a, hi: 0xfb36, stride: 1 },
	UnicodeRange16{ lo: 0xfb38, hi: 0xfb3c, stride: 1 },
	UnicodeRange16{ lo: 0xfb3e, hi: 0xfb40, stride: 2 },
	UnicodeRange16{ lo: 0xfb41, hi: 0xfb43, stride: 2 },
	UnicodeRange16{ lo: 0xfb44, hi: 0xfb46, stride: 2 },
	UnicodeRange16{ lo: 0xfb47, hi: 0xfbb1, stride: 1 },
	UnicodeRange16{ lo: 0xfbd3, hi: 0xfd3d, stride: 1 },
	UnicodeRange16{ lo: 0xfd50, hi: 0xfd8f, stride: 1 },
	UnicodeRange16{ lo: 0xfd92, hi: 0xfdc7, stride: 1 },
	UnicodeRange16{ lo: 0xfdf0, hi: 0xfdfb, stride: 1 },
	UnicodeRange16{ lo: 0xfe70, hi: 0xfe74, stride: 1 },
	UnicodeRange16{ lo: 0xfe76, hi: 0xfefc, stride: 1 },
	UnicodeRange16{ lo: 0xff21, hi: 0xff3a, stride: 1 },
	UnicodeRange16{ lo: 0xff41, hi: 0xff5a, stride: 1 },
	UnicodeRange16{ lo: 0xff66, hi: 0xffbe, stride: 1 },
	UnicodeRange16{ lo: 0xffc2, hi: 0xffc7, stride: 1 },
	UnicodeRange16{ lo: 0xffca, hi: 0xffcf, stride: 1 },
	UnicodeRange16{ lo: 0xffd2, hi: 0xffd7, stride: 1 },
	UnicodeRange16{ lo: 0xffda, hi: 0xffdc, stride: 1 },
]!

const unicode_ident_start_r32 = [
	UnicodeRange32{ lo: 0x10000, hi: 0x1000b, stride: 1 },
	UnicodeRange32{ lo: 0x1000d, hi: 0x10026, stride: 1 },
	UnicodeRange32{ lo: 0x10028, hi: 0x1003a, stride: 1 },
	UnicodeRange32{ lo: 0x1003c, hi: 0x1003d, stride: 1 },
	UnicodeRange32{ lo: 0x1003f, hi: 0x1004d, stride: 1 },
	UnicodeRange32{ lo: 0x10050, hi: 0x1005d, stride: 1 },
	UnicodeRange32{ lo: 0x10080, hi: 0x100fa, stride: 1 },
	UnicodeRange32{ lo: 0x10140, hi: 0x10174, stride: 1 },
	UnicodeRange32{ lo: 0x10280, hi: 0x1029c, stride: 1 },
	UnicodeRange32{ lo: 0x102a0, hi: 0x102d0, stride: 1 },
	UnicodeRange32{ lo: 0x10300, hi: 0x1031f, stride: 1 },
	UnicodeRange32{ lo: 0x1032d, hi: 0x1034a, stride: 1 },
	UnicodeRange32{ lo: 0x10350, hi: 0x10375, stride: 1 },
	UnicodeRange32{ lo: 0x10380, hi: 0x1039d, stride: 1 },
	UnicodeRange32{ lo: 0x103a0, hi: 0x103c3, stride: 1 },
	UnicodeRange32{ lo: 0x103c8, hi: 0x103cf, stride: 1 },
	UnicodeRange32{ lo: 0x103d1, hi: 0x103d5, stride: 1 },
	UnicodeRange32{ lo: 0x10400, hi: 0x1049d, stride: 1 },
	UnicodeRange32{ lo: 0x104b0, hi: 0x104d3, stride: 1 },
	UnicodeRange32{ lo: 0x104d8, hi: 0x104fb, stride: 1 },
	UnicodeRange32{ lo: 0x10500, hi: 0x10527, stride: 1 },
	UnicodeRange32{ lo: 0x10530, hi: 0x10563, stride: 1 },
	UnicodeRange32{ lo: 0x10570, hi: 0x1057a, stride: 1 },
	UnicodeRange32{ lo: 0x1057c, hi: 0x1058a, stride: 1 },
	UnicodeRange32{ lo: 0x1058c, hi: 0x10592, stride: 1 },
	UnicodeRange32{ lo: 0x10594, hi: 0x10595, stride: 1 },
	UnicodeRange32{ lo: 0x10597, hi: 0x105a1, stride: 1 },
	UnicodeRange32{ lo: 0x105a3, hi: 0x105b1, stride: 1 },
	UnicodeRange32{ lo: 0x105b3, hi: 0x105b9, stride: 1 },
	UnicodeRange32{ lo: 0x105bb, hi: 0x105bc, stride: 1 },
	UnicodeRange32{ lo: 0x10600, hi: 0x10736, stride: 1 },
	UnicodeRange32{ lo: 0x10740, hi: 0x10755, stride: 1 },
	UnicodeRange32{ lo: 0x10760, hi: 0x10767, stride: 1 },
	UnicodeRange32{ lo: 0x10780, hi: 0x10785, stride: 1 },
	UnicodeRange32{ lo: 0x10787, hi: 0x107b0, stride: 1 },
	UnicodeRange32{ lo: 0x107b2, hi: 0x107ba, stride: 1 },
	UnicodeRange32{ lo: 0x10800, hi: 0x10805, stride: 1 },
	UnicodeRange32{ lo: 0x10808, hi: 0x1080a, stride: 2 },
	UnicodeRange32{ lo: 0x1080b, hi: 0x10835, stride: 1 },
	UnicodeRange32{ lo: 0x10837, hi: 0x10838, stride: 1 },
	UnicodeRange32{ lo: 0x1083c, hi: 0x1083f, stride: 3 },
	UnicodeRange32{ lo: 0x10840, hi: 0x10855, stride: 1 },
	UnicodeRange32{ lo: 0x10860, hi: 0x10876, stride: 1 },
	UnicodeRange32{ lo: 0x10880, hi: 0x1089e, stride: 1 },
	UnicodeRange32{ lo: 0x108e0, hi: 0x108f2, stride: 1 },
	UnicodeRange32{ lo: 0x108f4, hi: 0x108f5, stride: 1 },
	UnicodeRange32{ lo: 0x10900, hi: 0x10915, stride: 1 },
	UnicodeRange32{ lo: 0x10920, hi: 0x10939, stride: 1 },
	UnicodeRange32{ lo: 0x10980, hi: 0x109b7, stride: 1 },
	UnicodeRange32{ lo: 0x109be, hi: 0x109bf, stride: 1 },
	UnicodeRange32{ lo: 0x10a00, hi: 0x10a10, stride: 16 },
	UnicodeRange32{ lo: 0x10a11, hi: 0x10a13, stride: 1 },
	UnicodeRange32{ lo: 0x10a15, hi: 0x10a17, stride: 1 },
	UnicodeRange32{ lo: 0x10a19, hi: 0x10a35, stride: 1 },
	UnicodeRange32{ lo: 0x10a60, hi: 0x10a7c, stride: 1 },
	UnicodeRange32{ lo: 0x10a80, hi: 0x10a9c, stride: 1 },
	UnicodeRange32{ lo: 0x10ac0, hi: 0x10ac7, stride: 1 },
	UnicodeRange32{ lo: 0x10ac9, hi: 0x10ae4, stride: 1 },
	UnicodeRange32{ lo: 0x10b00, hi: 0x10b35, stride: 1 },
	UnicodeRange32{ lo: 0x10b40, hi: 0x10b55, stride: 1 },
	UnicodeRange32{ lo: 0x10b60, hi: 0x10b72, stride: 1 },
	UnicodeRange32{ lo: 0x10b80, hi: 0x10b91, stride: 1 },
	UnicodeRange32{ lo: 0x10c00, hi: 0x10c48, stride: 1 },
	UnicodeRange32{ lo: 0x10c80, hi: 0x10cb2, stride: 1 },
	UnicodeRange32{ lo: 0x10cc0, hi: 0x10cf2, stride: 1 },
	UnicodeRange32{ lo: 0x10d00, hi: 0x10d23, stride: 1 },
	UnicodeRange32{ lo: 0x10e80, hi: 0x10ea9, stride: 1 },
	UnicodeRange32{ lo: 0x10eb0, hi: 0x10eb1, stride: 1 },
	UnicodeRange32{ lo: 0x10f00, hi: 0x10f1c, stride: 1 },
	UnicodeRange32{ lo: 0x10f27, hi: 0x10f30, stride: 9 },
	UnicodeRange32{ lo: 0x10f31, hi: 0x10f45, stride: 1 },
	UnicodeRange32{ lo: 0x10f70, hi: 0x10f81, stride: 1 },
	UnicodeRange32{ lo: 0x10fb0, hi: 0x10fc4, stride: 1 },
	UnicodeRange32{ lo: 0x10fe0, hi: 0x10ff6, stride: 1 },
	UnicodeRange32{ lo: 0x11003, hi: 0x11037, stride: 1 },
	UnicodeRange32{ lo: 0x11071, hi: 0x11072, stride: 1 },
	UnicodeRange32{ lo: 0x11075, hi: 0x11083, stride: 14 },
	UnicodeRange32{ lo: 0x11084, hi: 0x110af, stride: 1 },
	UnicodeRange32{ lo: 0x110d0, hi: 0x110e8, stride: 1 },
	UnicodeRange32{ lo: 0x11103, hi: 0x11126, stride: 1 },
	UnicodeRange32{ lo: 0x11144, hi: 0x11147, stride: 3 },
	UnicodeRange32{ lo: 0x11150, hi: 0x11172, stride: 1 },
	UnicodeRange32{ lo: 0x11176, hi: 0x11183, stride: 13 },
	UnicodeRange32{ lo: 0x11184, hi: 0x111b2, stride: 1 },
	UnicodeRange32{ lo: 0x111c1, hi: 0x111c4, stride: 1 },
	UnicodeRange32{ lo: 0x111da, hi: 0x111dc, stride: 2 },
	UnicodeRange32{ lo: 0x11200, hi: 0x11211, stride: 1 },
	UnicodeRange32{ lo: 0x11213, hi: 0x1122b, stride: 1 },
	UnicodeRange32{ lo: 0x1123f, hi: 0x11240, stride: 1 },
	UnicodeRange32{ lo: 0x11280, hi: 0x11286, stride: 1 },
	UnicodeRange32{ lo: 0x11288, hi: 0x1128a, stride: 2 },
	UnicodeRange32{ lo: 0x1128b, hi: 0x1128d, stride: 1 },
	UnicodeRange32{ lo: 0x1128f, hi: 0x1129d, stride: 1 },
	UnicodeRange32{ lo: 0x1129f, hi: 0x112a8, stride: 1 },
	UnicodeRange32{ lo: 0x112b0, hi: 0x112de, stride: 1 },
	UnicodeRange32{ lo: 0x11305, hi: 0x1130c, stride: 1 },
	UnicodeRange32{ lo: 0x1130f, hi: 0x11310, stride: 1 },
	UnicodeRange32{ lo: 0x11313, hi: 0x11328, stride: 1 },
	UnicodeRange32{ lo: 0x1132a, hi: 0x11330, stride: 1 },
	UnicodeRange32{ lo: 0x11332, hi: 0x11333, stride: 1 },
	UnicodeRange32{ lo: 0x11335, hi: 0x11339, stride: 1 },
	UnicodeRange32{ lo: 0x1133d, hi: 0x11350, stride: 19 },
	UnicodeRange32{ lo: 0x1135d, hi: 0x11361, stride: 1 },
	UnicodeRange32{ lo: 0x11400, hi: 0x11434, stride: 1 },
	UnicodeRange32{ lo: 0x11447, hi: 0x1144a, stride: 1 },
	UnicodeRange32{ lo: 0x1145f, hi: 0x11461, stride: 1 },
	UnicodeRange32{ lo: 0x11480, hi: 0x114af, stride: 1 },
	UnicodeRange32{ lo: 0x114c4, hi: 0x114c5, stride: 1 },
	UnicodeRange32{ lo: 0x114c7, hi: 0x11580, stride: 185 },
	UnicodeRange32{ lo: 0x11581, hi: 0x115ae, stride: 1 },
	UnicodeRange32{ lo: 0x115d8, hi: 0x115db, stride: 1 },
	UnicodeRange32{ lo: 0x11600, hi: 0x1162f, stride: 1 },
	UnicodeRange32{ lo: 0x11644, hi: 0x11680, stride: 60 },
	UnicodeRange32{ lo: 0x11681, hi: 0x116aa, stride: 1 },
	UnicodeRange32{ lo: 0x116b8, hi: 0x11700, stride: 72 },
	UnicodeRange32{ lo: 0x11701, hi: 0x1171a, stride: 1 },
	UnicodeRange32{ lo: 0x11740, hi: 0x11746, stride: 1 },
	UnicodeRange32{ lo: 0x11800, hi: 0x1182b, stride: 1 },
	UnicodeRange32{ lo: 0x118a0, hi: 0x118df, stride: 1 },
	UnicodeRange32{ lo: 0x118ff, hi: 0x11906, stride: 1 },
	UnicodeRange32{ lo: 0x11909, hi: 0x1190c, stride: 3 },
	UnicodeRange32{ lo: 0x1190d, hi: 0x11913, stride: 1 },
	UnicodeRange32{ lo: 0x11915, hi: 0x11916, stride: 1 },
	UnicodeRange32{ lo: 0x11918, hi: 0x1192f, stride: 1 },
	UnicodeRange32{ lo: 0x1193f, hi: 0x11941, stride: 2 },
	UnicodeRange32{ lo: 0x119a0, hi: 0x119a7, stride: 1 },
	UnicodeRange32{ lo: 0x119aa, hi: 0x119d0, stride: 1 },
	UnicodeRange32{ lo: 0x119e1, hi: 0x119e3, stride: 2 },
	UnicodeRange32{ lo: 0x11a00, hi: 0x11a0b, stride: 11 },
	UnicodeRange32{ lo: 0x11a0c, hi: 0x11a32, stride: 1 },
	UnicodeRange32{ lo: 0x11a3a, hi: 0x11a50, stride: 22 },
	UnicodeRange32{ lo: 0x11a5c, hi: 0x11a89, stride: 1 },
	UnicodeRange32{ lo: 0x11a9d, hi: 0x11ab0, stride: 19 },
	UnicodeRange32{ lo: 0x11ab1, hi: 0x11af8, stride: 1 },
	UnicodeRange32{ lo: 0x11c00, hi: 0x11c08, stride: 1 },
	UnicodeRange32{ lo: 0x11c0a, hi: 0x11c2e, stride: 1 },
	UnicodeRange32{ lo: 0x11c40, hi: 0x11c72, stride: 50 },
	UnicodeRange32{ lo: 0x11c73, hi: 0x11c8f, stride: 1 },
	UnicodeRange32{ lo: 0x11d00, hi: 0x11d06, stride: 1 },
	UnicodeRange32{ lo: 0x11d08, hi: 0x11d09, stride: 1 },
	UnicodeRange32{ lo: 0x11d0b, hi: 0x11d30, stride: 1 },
	UnicodeRange32{ lo: 0x11d46, hi: 0x11d60, stride: 26 },
	UnicodeRange32{ lo: 0x11d61, hi: 0x11d65, stride: 1 },
	UnicodeRange32{ lo: 0x11d67, hi: 0x11d68, stride: 1 },
	UnicodeRange32{ lo: 0x11d6a, hi: 0x11d89, stride: 1 },
	UnicodeRange32{ lo: 0x11d98, hi: 0x11ee0, stride: 328 },
	UnicodeRange32{ lo: 0x11ee1, hi: 0x11ef2, stride: 1 },
	UnicodeRange32{ lo: 0x11f02, hi: 0x11f04, stride: 2 },
	UnicodeRange32{ lo: 0x11f05, hi: 0x11f10, stride: 1 },
	UnicodeRange32{ lo: 0x11f12, hi: 0x11f33, stride: 1 },
	UnicodeRange32{ lo: 0x11fb0, hi: 0x12000, stride: 80 },
	UnicodeRange32{ lo: 0x12001, hi: 0x12399, stride: 1 },
	UnicodeRange32{ lo: 0x12400, hi: 0x1246e, stride: 1 },
	UnicodeRange32{ lo: 0x12480, hi: 0x12543, stride: 1 },
	UnicodeRange32{ lo: 0x12f90, hi: 0x12ff0, stride: 1 },
	UnicodeRange32{ lo: 0x13000, hi: 0x1342f, stride: 1 },
	UnicodeRange32{ lo: 0x13441, hi: 0x13446, stride: 1 },
	UnicodeRange32{ lo: 0x14400, hi: 0x14646, stride: 1 },
	UnicodeRange32{ lo: 0x16800, hi: 0x16a38, stride: 1 },
	UnicodeRange32{ lo: 0x16a40, hi: 0x16a5e, stride: 1 },
	UnicodeRange32{ lo: 0x16a70, hi: 0x16abe, stride: 1 },
	UnicodeRange32{ lo: 0x16ad0, hi: 0x16aed, stride: 1 },
	UnicodeRange32{ lo: 0x16b00, hi: 0x16b2f, stride: 1 },
	UnicodeRange32{ lo: 0x16b40, hi: 0x16b43, stride: 1 },
	UnicodeRange32{ lo: 0x16b63, hi: 0x16b77, stride: 1 },
	UnicodeRange32{ lo: 0x16b7d, hi: 0x16b8f, stride: 1 },
	UnicodeRange32{ lo: 0x16e40, hi: 0x16e7f, stride: 1 },
	UnicodeRange32{ lo: 0x16f00, hi: 0x16f4a, stride: 1 },
	UnicodeRange32{ lo: 0x16f50, hi: 0x16f93, stride: 67 },
	UnicodeRange32{ lo: 0x16f94, hi: 0x16f9f, stride: 1 },
	UnicodeRange32{ lo: 0x16fe0, hi: 0x16fe1, stride: 1 },
	UnicodeRange32{ lo: 0x16fe3, hi: 0x17000, stride: 29 },
	UnicodeRange32{ lo: 0x17001, hi: 0x187f7, stride: 1 },
	UnicodeRange32{ lo: 0x18800, hi: 0x18cd5, stride: 1 },
	UnicodeRange32{ lo: 0x18d00, hi: 0x18d08, stride: 1 },
	UnicodeRange32{ lo: 0x1aff0, hi: 0x1aff3, stride: 1 },
	UnicodeRange32{ lo: 0x1aff5, hi: 0x1affb, stride: 1 },
	UnicodeRange32{ lo: 0x1affd, hi: 0x1affe, stride: 1 },
	UnicodeRange32{ lo: 0x1b000, hi: 0x1b122, stride: 1 },
	UnicodeRange32{ lo: 0x1b132, hi: 0x1b150, stride: 30 },
	UnicodeRange32{ lo: 0x1b151, hi: 0x1b152, stride: 1 },
	UnicodeRange32{ lo: 0x1b155, hi: 0x1b164, stride: 15 },
	UnicodeRange32{ lo: 0x1b165, hi: 0x1b167, stride: 1 },
	UnicodeRange32{ lo: 0x1b170, hi: 0x1b2fb, stride: 1 },
	UnicodeRange32{ lo: 0x1bc00, hi: 0x1bc6a, stride: 1 },
	UnicodeRange32{ lo: 0x1bc70, hi: 0x1bc7c, stride: 1 },
	UnicodeRange32{ lo: 0x1bc80, hi: 0x1bc88, stride: 1 },
	UnicodeRange32{ lo: 0x1bc90, hi: 0x1bc99, stride: 1 },
	UnicodeRange32{ lo: 0x1d400, hi: 0x1d454, stride: 1 },
	UnicodeRange32{ lo: 0x1d456, hi: 0x1d49c, stride: 1 },
	UnicodeRange32{ lo: 0x1d49e, hi: 0x1d49f, stride: 1 },
	UnicodeRange32{ lo: 0x1d4a2, hi: 0x1d4a5, stride: 3 },
	UnicodeRange32{ lo: 0x1d4a6, hi: 0x1d4a9, stride: 3 },
	UnicodeRange32{ lo: 0x1d4aa, hi: 0x1d4ac, stride: 1 },
	UnicodeRange32{ lo: 0x1d4ae, hi: 0x1d4b9, stride: 1 },
	UnicodeRange32{ lo: 0x1d4bb, hi: 0x1d4bd, stride: 2 },
	UnicodeRange32{ lo: 0x1d4be, hi: 0x1d4c3, stride: 1 },
	UnicodeRange32{ lo: 0x1d4c5, hi: 0x1d505, stride: 1 },
	UnicodeRange32{ lo: 0x1d507, hi: 0x1d50a, stride: 1 },
	UnicodeRange32{ lo: 0x1d50d, hi: 0x1d514, stride: 1 },
	UnicodeRange32{ lo: 0x1d516, hi: 0x1d51c, stride: 1 },
	UnicodeRange32{ lo: 0x1d51e, hi: 0x1d539, stride: 1 },
	UnicodeRange32{ lo: 0x1d53b, hi: 0x1d53e, stride: 1 },
	UnicodeRange32{ lo: 0x1d540, hi: 0x1d544, stride: 1 },
	UnicodeRange32{ lo: 0x1d546, hi: 0x1d54a, stride: 4 },
	UnicodeRange32{ lo: 0x1d54b, hi: 0x1d550, stride: 1 },
	UnicodeRange32{ lo: 0x1d552, hi: 0x1d6a5, stride: 1 },
	UnicodeRange32{ lo: 0x1d6a8, hi: 0x1d6c0, stride: 1 },
	UnicodeRange32{ lo: 0x1d6c2, hi: 0x1d6da, stride: 1 },
	UnicodeRange32{ lo: 0x1d6dc, hi: 0x1d6fa, stride: 1 },
	UnicodeRange32{ lo: 0x1d6fc, hi: 0x1d714, stride: 1 },
	UnicodeRange32{ lo: 0x1d716, hi: 0x1d734, stride: 1 },
	UnicodeRange32{ lo: 0x1d736, hi: 0x1d74e, stride: 1 },
	UnicodeRange32{ lo: 0x1d750, hi: 0x1d76e, stride: 1 },
	UnicodeRange32{ lo: 0x1d770, hi: 0x1d788, stride: 1 },
	UnicodeRange32{ lo: 0x1d78a, hi: 0x1d7a8, stride: 1 },
	UnicodeRange32{ lo: 0x1d7aa, hi: 0x1d7c2, stride: 1 },
	UnicodeRange32{ lo: 0x1d7c4, hi: 0x1d7cb, stride: 1 },
	UnicodeRange32{ lo: 0x1df00, hi: 0x1df1e, stride: 1 },
	UnicodeRange32{ lo: 0x1df25, hi: 0x1df2a, stride: 1 },
	UnicodeRange32{ lo: 0x1e030, hi: 0x1e06d, stride: 1 },
	UnicodeRange32{ lo: 0x1e100, hi: 0x1e12c, stride: 1 },
	UnicodeRange32{ lo: 0x1e137, hi: 0x1e13d, stride: 1 },
	UnicodeRange32{ lo: 0x1e14e, hi: 0x1e290, stride: 322 },
	UnicodeRange32{ lo: 0x1e291, hi: 0x1e2ad, stride: 1 },
	UnicodeRange32{ lo: 0x1e2c0, hi: 0x1e2eb, stride: 1 },
	UnicodeRange32{ lo: 0x1e4d0, hi: 0x1e4eb, stride: 1 },
	UnicodeRange32{ lo: 0x1e7e0, hi: 0x1e7e6, stride: 1 },
	UnicodeRange32{ lo: 0x1e7e8, hi: 0x1e7eb, stride: 1 },
	UnicodeRange32{ lo: 0x1e7ed, hi: 0x1e7ee, stride: 1 },
	UnicodeRange32{ lo: 0x1e7f0, hi: 0x1e7fe, stride: 1 },
	UnicodeRange32{ lo: 0x1e800, hi: 0x1e8c4, stride: 1 },
	UnicodeRange32{ lo: 0x1e900, hi: 0x1e943, stride: 1 },
	UnicodeRange32{ lo: 0x1e94b, hi: 0x1ee00, stride: 1205 },
	UnicodeRange32{ lo: 0x1ee01, hi: 0x1ee03, stride: 1 },
	UnicodeRange32{ lo: 0x1ee05, hi: 0x1ee1f, stride: 1 },
	UnicodeRange32{ lo: 0x1ee21, hi: 0x1ee22, stride: 1 },
	UnicodeRange32{ lo: 0x1ee24, hi: 0x1ee27, stride: 3 },
	UnicodeRange32{ lo: 0x1ee29, hi: 0x1ee32, stride: 1 },
	UnicodeRange32{ lo: 0x1ee34, hi: 0x1ee37, stride: 1 },
	UnicodeRange32{ lo: 0x1ee39, hi: 0x1ee3b, stride: 2 },
	UnicodeRange32{ lo: 0x1ee42, hi: 0x1ee47, stride: 5 },
	UnicodeRange32{ lo: 0x1ee49, hi: 0x1ee4d, stride: 2 },
	UnicodeRange32{ lo: 0x1ee4e, hi: 0x1ee4f, stride: 1 },
	UnicodeRange32{ lo: 0x1ee51, hi: 0x1ee52, stride: 1 },
	UnicodeRange32{ lo: 0x1ee54, hi: 0x1ee57, stride: 3 },
	UnicodeRange32{ lo: 0x1ee59, hi: 0x1ee61, stride: 2 },
	UnicodeRange32{ lo: 0x1ee62, hi: 0x1ee64, stride: 2 },
	UnicodeRange32{ lo: 0x1ee67, hi: 0x1ee6a, stride: 1 },
	UnicodeRange32{ lo: 0x1ee6c, hi: 0x1ee72, stride: 1 },
	UnicodeRange32{ lo: 0x1ee74, hi: 0x1ee77, stride: 1 },
	UnicodeRange32{ lo: 0x1ee79, hi: 0x1ee7c, stride: 1 },
	UnicodeRange32{ lo: 0x1ee7e, hi: 0x1ee80, stride: 2 },
	UnicodeRange32{ lo: 0x1ee81, hi: 0x1ee89, stride: 1 },
	UnicodeRange32{ lo: 0x1ee8b, hi: 0x1ee9b, stride: 1 },
	UnicodeRange32{ lo: 0x1eea1, hi: 0x1eea3, stride: 1 },
	UnicodeRange32{ lo: 0x1eea5, hi: 0x1eea9, stride: 1 },
	UnicodeRange32{ lo: 0x1eeab, hi: 0x1eebb, stride: 1 },
	UnicodeRange32{ lo: 0x20000, hi: 0x2a6df, stride: 1 },
	UnicodeRange32{ lo: 0x2a700, hi: 0x2b739, stride: 1 },
	UnicodeRange32{ lo: 0x2b740, hi: 0x2b81d, stride: 1 },
	UnicodeRange32{ lo: 0x2b820, hi: 0x2cea1, stride: 1 },
	UnicodeRange32{ lo: 0x2ceb0, hi: 0x2ebe0, stride: 1 },
	UnicodeRange32{ lo: 0x2ebf0, hi: 0x2ee5d, stride: 1 },
	UnicodeRange32{ lo: 0x2f800, hi: 0x2fa1d, stride: 1 },
	UnicodeRange32{ lo: 0x30000, hi: 0x3134a, stride: 1 },
	UnicodeRange32{ lo: 0x31350, hi: 0x323af, stride: 1 },
]!

const unicode_ident_part_r16 = [
	UnicodeRange16{ lo: 0x30, hi: 0x39, stride: 1 },
	UnicodeRange16{ lo: 0x41, hi: 0x5a, stride: 1 },
	UnicodeRange16{ lo: 0x5f, hi: 0x61, stride: 2 },
	UnicodeRange16{ lo: 0x62, hi: 0x7a, stride: 1 },
	UnicodeRange16{ lo: 0xaa, hi: 0xb5, stride: 11 },
	UnicodeRange16{ lo: 0xb7, hi: 0xba, stride: 3 },
	UnicodeRange16{ lo: 0xc0, hi: 0xd6, stride: 1 },
	UnicodeRange16{ lo: 0xd8, hi: 0xf6, stride: 1 },
	UnicodeRange16{ lo: 0xf8, hi: 0x2c1, stride: 1 },
	UnicodeRange16{ lo: 0x2c6, hi: 0x2d1, stride: 1 },
	UnicodeRange16{ lo: 0x2e0, hi: 0x2e4, stride: 1 },
	UnicodeRange16{ lo: 0x2ec, hi: 0x2ee, stride: 2 },
	UnicodeRange16{ lo: 0x300, hi: 0x374, stride: 1 },
	UnicodeRange16{ lo: 0x376, hi: 0x377, stride: 1 },
	UnicodeRange16{ lo: 0x37a, hi: 0x37d, stride: 1 },
	UnicodeRange16{ lo: 0x37f, hi: 0x386, stride: 7 },
	UnicodeRange16{ lo: 0x387, hi: 0x38a, stride: 1 },
	UnicodeRange16{ lo: 0x38c, hi: 0x38e, stride: 2 },
	UnicodeRange16{ lo: 0x38f, hi: 0x3a1, stride: 1 },
	UnicodeRange16{ lo: 0x3a3, hi: 0x3f5, stride: 1 },
	UnicodeRange16{ lo: 0x3f7, hi: 0x481, stride: 1 },
	UnicodeRange16{ lo: 0x483, hi: 0x487, stride: 1 },
	UnicodeRange16{ lo: 0x48a, hi: 0x52f, stride: 1 },
	UnicodeRange16{ lo: 0x531, hi: 0x556, stride: 1 },
	UnicodeRange16{ lo: 0x559, hi: 0x560, stride: 7 },
	UnicodeRange16{ lo: 0x561, hi: 0x588, stride: 1 },
	UnicodeRange16{ lo: 0x591, hi: 0x5bd, stride: 1 },
	UnicodeRange16{ lo: 0x5bf, hi: 0x5c1, stride: 2 },
	UnicodeRange16{ lo: 0x5c2, hi: 0x5c4, stride: 2 },
	UnicodeRange16{ lo: 0x5c5, hi: 0x5c7, stride: 2 },
	UnicodeRange16{ lo: 0x5d0, hi: 0x5ea, stride: 1 },
	UnicodeRange16{ lo: 0x5ef, hi: 0x5f2, stride: 1 },
	UnicodeRange16{ lo: 0x610, hi: 0x61a, stride: 1 },
	UnicodeRange16{ lo: 0x620, hi: 0x669, stride: 1 },
	UnicodeRange16{ lo: 0x66e, hi: 0x6d3, stride: 1 },
	UnicodeRange16{ lo: 0x6d5, hi: 0x6dc, stride: 1 },
	UnicodeRange16{ lo: 0x6df, hi: 0x6e8, stride: 1 },
	UnicodeRange16{ lo: 0x6ea, hi: 0x6fc, stride: 1 },
	UnicodeRange16{ lo: 0x6ff, hi: 0x710, stride: 17 },
	UnicodeRange16{ lo: 0x711, hi: 0x74a, stride: 1 },
	UnicodeRange16{ lo: 0x74d, hi: 0x7b1, stride: 1 },
	UnicodeRange16{ lo: 0x7c0, hi: 0x7f5, stride: 1 },
	UnicodeRange16{ lo: 0x7fa, hi: 0x800, stride: 3 },
	UnicodeRange16{ lo: 0x801, hi: 0x82d, stride: 1 },
	UnicodeRange16{ lo: 0x840, hi: 0x85b, stride: 1 },
	UnicodeRange16{ lo: 0x860, hi: 0x86a, stride: 1 },
	UnicodeRange16{ lo: 0x870, hi: 0x887, stride: 1 },
	UnicodeRange16{ lo: 0x889, hi: 0x88e, stride: 1 },
	UnicodeRange16{ lo: 0x898, hi: 0x8e1, stride: 1 },
	UnicodeRange16{ lo: 0x8e3, hi: 0x963, stride: 1 },
	UnicodeRange16{ lo: 0x966, hi: 0x96f, stride: 1 },
	UnicodeRange16{ lo: 0x971, hi: 0x983, stride: 1 },
	UnicodeRange16{ lo: 0x985, hi: 0x98c, stride: 1 },
	UnicodeRange16{ lo: 0x98f, hi: 0x990, stride: 1 },
	UnicodeRange16{ lo: 0x993, hi: 0x9a8, stride: 1 },
	UnicodeRange16{ lo: 0x9aa, hi: 0x9b0, stride: 1 },
	UnicodeRange16{ lo: 0x9b2, hi: 0x9b6, stride: 4 },
	UnicodeRange16{ lo: 0x9b7, hi: 0x9b9, stride: 1 },
	UnicodeRange16{ lo: 0x9bc, hi: 0x9c4, stride: 1 },
	UnicodeRange16{ lo: 0x9c7, hi: 0x9c8, stride: 1 },
	UnicodeRange16{ lo: 0x9cb, hi: 0x9ce, stride: 1 },
	UnicodeRange16{ lo: 0x9d7, hi: 0x9dc, stride: 5 },
	UnicodeRange16{ lo: 0x9dd, hi: 0x9df, stride: 2 },
	UnicodeRange16{ lo: 0x9e0, hi: 0x9e3, stride: 1 },
	UnicodeRange16{ lo: 0x9e6, hi: 0x9f1, stride: 1 },
	UnicodeRange16{ lo: 0x9fc, hi: 0x9fe, stride: 2 },
	UnicodeRange16{ lo: 0xa01, hi: 0xa03, stride: 1 },
	UnicodeRange16{ lo: 0xa05, hi: 0xa0a, stride: 1 },
	UnicodeRange16{ lo: 0xa0f, hi: 0xa10, stride: 1 },
	UnicodeRange16{ lo: 0xa13, hi: 0xa28, stride: 1 },
	UnicodeRange16{ lo: 0xa2a, hi: 0xa30, stride: 1 },
	UnicodeRange16{ lo: 0xa32, hi: 0xa33, stride: 1 },
	UnicodeRange16{ lo: 0xa35, hi: 0xa36, stride: 1 },
	UnicodeRange16{ lo: 0xa38, hi: 0xa39, stride: 1 },
	UnicodeRange16{ lo: 0xa3c, hi: 0xa3e, stride: 2 },
	UnicodeRange16{ lo: 0xa3f, hi: 0xa42, stride: 1 },
	UnicodeRange16{ lo: 0xa47, hi: 0xa48, stride: 1 },
	UnicodeRange16{ lo: 0xa4b, hi: 0xa4d, stride: 1 },
	UnicodeRange16{ lo: 0xa51, hi: 0xa59, stride: 8 },
	UnicodeRange16{ lo: 0xa5a, hi: 0xa5c, stride: 1 },
	UnicodeRange16{ lo: 0xa5e, hi: 0xa66, stride: 8 },
	UnicodeRange16{ lo: 0xa67, hi: 0xa75, stride: 1 },
	UnicodeRange16{ lo: 0xa81, hi: 0xa83, stride: 1 },
	UnicodeRange16{ lo: 0xa85, hi: 0xa8d, stride: 1 },
	UnicodeRange16{ lo: 0xa8f, hi: 0xa91, stride: 1 },
	UnicodeRange16{ lo: 0xa93, hi: 0xaa8, stride: 1 },
	UnicodeRange16{ lo: 0xaaa, hi: 0xab0, stride: 1 },
	UnicodeRange16{ lo: 0xab2, hi: 0xab3, stride: 1 },
	UnicodeRange16{ lo: 0xab5, hi: 0xab9, stride: 1 },
	UnicodeRange16{ lo: 0xabc, hi: 0xac5, stride: 1 },
	UnicodeRange16{ lo: 0xac7, hi: 0xac9, stride: 1 },
	UnicodeRange16{ lo: 0xacb, hi: 0xacd, stride: 1 },
	UnicodeRange16{ lo: 0xad0, hi: 0xae0, stride: 16 },
	UnicodeRange16{ lo: 0xae1, hi: 0xae3, stride: 1 },
	UnicodeRange16{ lo: 0xae6, hi: 0xaef, stride: 1 },
	UnicodeRange16{ lo: 0xaf9, hi: 0xaff, stride: 1 },
	UnicodeRange16{ lo: 0xb01, hi: 0xb03, stride: 1 },
	UnicodeRange16{ lo: 0xb05, hi: 0xb0c, stride: 1 },
	UnicodeRange16{ lo: 0xb0f, hi: 0xb10, stride: 1 },
	UnicodeRange16{ lo: 0xb13, hi: 0xb28, stride: 1 },
	UnicodeRange16{ lo: 0xb2a, hi: 0xb30, stride: 1 },
	UnicodeRange16{ lo: 0xb32, hi: 0xb33, stride: 1 },
	UnicodeRange16{ lo: 0xb35, hi: 0xb39, stride: 1 },
	UnicodeRange16{ lo: 0xb3c, hi: 0xb44, stride: 1 },
	UnicodeRange16{ lo: 0xb47, hi: 0xb48, stride: 1 },
	UnicodeRange16{ lo: 0xb4b, hi: 0xb4d, stride: 1 },
	UnicodeRange16{ lo: 0xb55, hi: 0xb57, stride: 1 },
	UnicodeRange16{ lo: 0xb5c, hi: 0xb5d, stride: 1 },
	UnicodeRange16{ lo: 0xb5f, hi: 0xb63, stride: 1 },
	UnicodeRange16{ lo: 0xb66, hi: 0xb6f, stride: 1 },
	UnicodeRange16{ lo: 0xb71, hi: 0xb82, stride: 17 },
	UnicodeRange16{ lo: 0xb83, hi: 0xb85, stride: 2 },
	UnicodeRange16{ lo: 0xb86, hi: 0xb8a, stride: 1 },
	UnicodeRange16{ lo: 0xb8e, hi: 0xb90, stride: 1 },
	UnicodeRange16{ lo: 0xb92, hi: 0xb95, stride: 1 },
	UnicodeRange16{ lo: 0xb99, hi: 0xb9a, stride: 1 },
	UnicodeRange16{ lo: 0xb9c, hi: 0xb9e, stride: 2 },
	UnicodeRange16{ lo: 0xb9f, hi: 0xba3, stride: 4 },
	UnicodeRange16{ lo: 0xba4, hi: 0xba8, stride: 4 },
	UnicodeRange16{ lo: 0xba9, hi: 0xbaa, stride: 1 },
	UnicodeRange16{ lo: 0xbae, hi: 0xbb9, stride: 1 },
	UnicodeRange16{ lo: 0xbbe, hi: 0xbc2, stride: 1 },
	UnicodeRange16{ lo: 0xbc6, hi: 0xbc8, stride: 1 },
	UnicodeRange16{ lo: 0xbca, hi: 0xbcd, stride: 1 },
	UnicodeRange16{ lo: 0xbd0, hi: 0xbd7, stride: 7 },
	UnicodeRange16{ lo: 0xbe6, hi: 0xbef, stride: 1 },
	UnicodeRange16{ lo: 0xc00, hi: 0xc0c, stride: 1 },
	UnicodeRange16{ lo: 0xc0e, hi: 0xc10, stride: 1 },
	UnicodeRange16{ lo: 0xc12, hi: 0xc28, stride: 1 },
	UnicodeRange16{ lo: 0xc2a, hi: 0xc39, stride: 1 },
	UnicodeRange16{ lo: 0xc3c, hi: 0xc44, stride: 1 },
	UnicodeRange16{ lo: 0xc46, hi: 0xc48, stride: 1 },
	UnicodeRange16{ lo: 0xc4a, hi: 0xc4d, stride: 1 },
	UnicodeRange16{ lo: 0xc55, hi: 0xc56, stride: 1 },
	UnicodeRange16{ lo: 0xc58, hi: 0xc5a, stride: 1 },
	UnicodeRange16{ lo: 0xc5d, hi: 0xc60, stride: 3 },
	UnicodeRange16{ lo: 0xc61, hi: 0xc63, stride: 1 },
	UnicodeRange16{ lo: 0xc66, hi: 0xc6f, stride: 1 },
	UnicodeRange16{ lo: 0xc80, hi: 0xc83, stride: 1 },
	UnicodeRange16{ lo: 0xc85, hi: 0xc8c, stride: 1 },
	UnicodeRange16{ lo: 0xc8e, hi: 0xc90, stride: 1 },
	UnicodeRange16{ lo: 0xc92, hi: 0xca8, stride: 1 },
	UnicodeRange16{ lo: 0xcaa, hi: 0xcb3, stride: 1 },
	UnicodeRange16{ lo: 0xcb5, hi: 0xcb9, stride: 1 },
	UnicodeRange16{ lo: 0xcbc, hi: 0xcc4, stride: 1 },
	UnicodeRange16{ lo: 0xcc6, hi: 0xcc8, stride: 1 },
	UnicodeRange16{ lo: 0xcca, hi: 0xccd, stride: 1 },
	UnicodeRange16{ lo: 0xcd5, hi: 0xcd6, stride: 1 },
	UnicodeRange16{ lo: 0xcdd, hi: 0xcde, stride: 1 },
	UnicodeRange16{ lo: 0xce0, hi: 0xce3, stride: 1 },
	UnicodeRange16{ lo: 0xce6, hi: 0xcef, stride: 1 },
	UnicodeRange16{ lo: 0xcf1, hi: 0xcf3, stride: 1 },
	UnicodeRange16{ lo: 0xd00, hi: 0xd0c, stride: 1 },
	UnicodeRange16{ lo: 0xd0e, hi: 0xd10, stride: 1 },
	UnicodeRange16{ lo: 0xd12, hi: 0xd44, stride: 1 },
	UnicodeRange16{ lo: 0xd46, hi: 0xd48, stride: 1 },
	UnicodeRange16{ lo: 0xd4a, hi: 0xd4e, stride: 1 },
	UnicodeRange16{ lo: 0xd54, hi: 0xd57, stride: 1 },
	UnicodeRange16{ lo: 0xd5f, hi: 0xd63, stride: 1 },
	UnicodeRange16{ lo: 0xd66, hi: 0xd6f, stride: 1 },
	UnicodeRange16{ lo: 0xd7a, hi: 0xd7f, stride: 1 },
	UnicodeRange16{ lo: 0xd81, hi: 0xd83, stride: 1 },
	UnicodeRange16{ lo: 0xd85, hi: 0xd96, stride: 1 },
	UnicodeRange16{ lo: 0xd9a, hi: 0xdb1, stride: 1 },
	UnicodeRange16{ lo: 0xdb3, hi: 0xdbb, stride: 1 },
	UnicodeRange16{ lo: 0xdbd, hi: 0xdc0, stride: 3 },
	UnicodeRange16{ lo: 0xdc1, hi: 0xdc6, stride: 1 },
	UnicodeRange16{ lo: 0xdca, hi: 0xdcf, stride: 5 },
	UnicodeRange16{ lo: 0xdd0, hi: 0xdd4, stride: 1 },
	UnicodeRange16{ lo: 0xdd6, hi: 0xdd8, stride: 2 },
	UnicodeRange16{ lo: 0xdd9, hi: 0xddf, stride: 1 },
	UnicodeRange16{ lo: 0xde6, hi: 0xdef, stride: 1 },
	UnicodeRange16{ lo: 0xdf2, hi: 0xdf3, stride: 1 },
	UnicodeRange16{ lo: 0xe01, hi: 0xe3a, stride: 1 },
	UnicodeRange16{ lo: 0xe40, hi: 0xe4e, stride: 1 },
	UnicodeRange16{ lo: 0xe50, hi: 0xe59, stride: 1 },
	UnicodeRange16{ lo: 0xe81, hi: 0xe82, stride: 1 },
	UnicodeRange16{ lo: 0xe84, hi: 0xe86, stride: 2 },
	UnicodeRange16{ lo: 0xe87, hi: 0xe8a, stride: 1 },
	UnicodeRange16{ lo: 0xe8c, hi: 0xea3, stride: 1 },
	UnicodeRange16{ lo: 0xea5, hi: 0xea7, stride: 2 },
	UnicodeRange16{ lo: 0xea8, hi: 0xebd, stride: 1 },
	UnicodeRange16{ lo: 0xec0, hi: 0xec4, stride: 1 },
	UnicodeRange16{ lo: 0xec6, hi: 0xec8, stride: 2 },
	UnicodeRange16{ lo: 0xec9, hi: 0xece, stride: 1 },
	UnicodeRange16{ lo: 0xed0, hi: 0xed9, stride: 1 },
	UnicodeRange16{ lo: 0xedc, hi: 0xedf, stride: 1 },
	UnicodeRange16{ lo: 0xf00, hi: 0xf18, stride: 24 },
	UnicodeRange16{ lo: 0xf19, hi: 0xf20, stride: 7 },
	UnicodeRange16{ lo: 0xf21, hi: 0xf29, stride: 1 },
	UnicodeRange16{ lo: 0xf35, hi: 0xf39, stride: 2 },
	UnicodeRange16{ lo: 0xf3e, hi: 0xf47, stride: 1 },
	UnicodeRange16{ lo: 0xf49, hi: 0xf6c, stride: 1 },
	UnicodeRange16{ lo: 0xf71, hi: 0xf84, stride: 1 },
	UnicodeRange16{ lo: 0xf86, hi: 0xf97, stride: 1 },
	UnicodeRange16{ lo: 0xf99, hi: 0xfbc, stride: 1 },
	UnicodeRange16{ lo: 0xfc6, hi: 0x1000, stride: 58 },
	UnicodeRange16{ lo: 0x1001, hi: 0x1049, stride: 1 },
	UnicodeRange16{ lo: 0x1050, hi: 0x109d, stride: 1 },
	UnicodeRange16{ lo: 0x10a0, hi: 0x10c5, stride: 1 },
	UnicodeRange16{ lo: 0x10c7, hi: 0x10cd, stride: 6 },
	UnicodeRange16{ lo: 0x10d0, hi: 0x10fa, stride: 1 },
	UnicodeRange16{ lo: 0x10fc, hi: 0x1248, stride: 1 },
	UnicodeRange16{ lo: 0x124a, hi: 0x124d, stride: 1 },
	UnicodeRange16{ lo: 0x1250, hi: 0x1256, stride: 1 },
	UnicodeRange16{ lo: 0x1258, hi: 0x125a, stride: 2 },
	UnicodeRange16{ lo: 0x125b, hi: 0x125d, stride: 1 },
	UnicodeRange16{ lo: 0x1260, hi: 0x1288, stride: 1 },
	UnicodeRange16{ lo: 0x128a, hi: 0x128d, stride: 1 },
	UnicodeRange16{ lo: 0x1290, hi: 0x12b0, stride: 1 },
	UnicodeRange16{ lo: 0x12b2, hi: 0x12b5, stride: 1 },
	UnicodeRange16{ lo: 0x12b8, hi: 0x12be, stride: 1 },
	UnicodeRange16{ lo: 0x12c0, hi: 0x12c2, stride: 2 },
	UnicodeRange16{ lo: 0x12c3, hi: 0x12c5, stride: 1 },
	UnicodeRange16{ lo: 0x12c8, hi: 0x12d6, stride: 1 },
	UnicodeRange16{ lo: 0x12d8, hi: 0x1310, stride: 1 },
	UnicodeRange16{ lo: 0x1312, hi: 0x1315, stride: 1 },
	UnicodeRange16{ lo: 0x1318, hi: 0x135a, stride: 1 },
	UnicodeRange16{ lo: 0x135d, hi: 0x135f, stride: 1 },
	UnicodeRange16{ lo: 0x1369, hi: 0x1371, stride: 1 },
	UnicodeRange16{ lo: 0x1380, hi: 0x138f, stride: 1 },
	UnicodeRange16{ lo: 0x13a0, hi: 0x13f5, stride: 1 },
	UnicodeRange16{ lo: 0x13f8, hi: 0x13fd, stride: 1 },
	UnicodeRange16{ lo: 0x1401, hi: 0x166c, stride: 1 },
	UnicodeRange16{ lo: 0x166f, hi: 0x167f, stride: 1 },
	UnicodeRange16{ lo: 0x1681, hi: 0x169a, stride: 1 },
	UnicodeRange16{ lo: 0x16a0, hi: 0x16ea, stride: 1 },
	UnicodeRange16{ lo: 0x16ee, hi: 0x16f8, stride: 1 },
	UnicodeRange16{ lo: 0x1700, hi: 0x1715, stride: 1 },
	UnicodeRange16{ lo: 0x171f, hi: 0x1734, stride: 1 },
	UnicodeRange16{ lo: 0x1740, hi: 0x1753, stride: 1 },
	UnicodeRange16{ lo: 0x1760, hi: 0x176c, stride: 1 },
	UnicodeRange16{ lo: 0x176e, hi: 0x1770, stride: 1 },
	UnicodeRange16{ lo: 0x1772, hi: 0x1773, stride: 1 },
	UnicodeRange16{ lo: 0x1780, hi: 0x17d3, stride: 1 },
	UnicodeRange16{ lo: 0x17d7, hi: 0x17dc, stride: 5 },
	UnicodeRange16{ lo: 0x17dd, hi: 0x17e0, stride: 3 },
	UnicodeRange16{ lo: 0x17e1, hi: 0x17e9, stride: 1 },
	UnicodeRange16{ lo: 0x180b, hi: 0x180d, stride: 1 },
	UnicodeRange16{ lo: 0x180f, hi: 0x1819, stride: 1 },
	UnicodeRange16{ lo: 0x1820, hi: 0x1878, stride: 1 },
	UnicodeRange16{ lo: 0x1880, hi: 0x18aa, stride: 1 },
	UnicodeRange16{ lo: 0x18b0, hi: 0x18f5, stride: 1 },
	UnicodeRange16{ lo: 0x1900, hi: 0x191e, stride: 1 },
	UnicodeRange16{ lo: 0x1920, hi: 0x192b, stride: 1 },
	UnicodeRange16{ lo: 0x1930, hi: 0x193b, stride: 1 },
	UnicodeRange16{ lo: 0x1946, hi: 0x196d, stride: 1 },
	UnicodeRange16{ lo: 0x1970, hi: 0x1974, stride: 1 },
	UnicodeRange16{ lo: 0x1980, hi: 0x19ab, stride: 1 },
	UnicodeRange16{ lo: 0x19b0, hi: 0x19c9, stride: 1 },
	UnicodeRange16{ lo: 0x19d0, hi: 0x19da, stride: 1 },
	UnicodeRange16{ lo: 0x1a00, hi: 0x1a1b, stride: 1 },
	UnicodeRange16{ lo: 0x1a20, hi: 0x1a5e, stride: 1 },
	UnicodeRange16{ lo: 0x1a60, hi: 0x1a7c, stride: 1 },
	UnicodeRange16{ lo: 0x1a7f, hi: 0x1a89, stride: 1 },
	UnicodeRange16{ lo: 0x1a90, hi: 0x1a99, stride: 1 },
	UnicodeRange16{ lo: 0x1aa7, hi: 0x1ab0, stride: 9 },
	UnicodeRange16{ lo: 0x1ab1, hi: 0x1abd, stride: 1 },
	UnicodeRange16{ lo: 0x1abf, hi: 0x1ace, stride: 1 },
	UnicodeRange16{ lo: 0x1b00, hi: 0x1b4c, stride: 1 },
	UnicodeRange16{ lo: 0x1b50, hi: 0x1b59, stride: 1 },
	UnicodeRange16{ lo: 0x1b6b, hi: 0x1b73, stride: 1 },
	UnicodeRange16{ lo: 0x1b80, hi: 0x1bf3, stride: 1 },
	UnicodeRange16{ lo: 0x1c00, hi: 0x1c37, stride: 1 },
	UnicodeRange16{ lo: 0x1c40, hi: 0x1c49, stride: 1 },
	UnicodeRange16{ lo: 0x1c4d, hi: 0x1c7d, stride: 1 },
	UnicodeRange16{ lo: 0x1c80, hi: 0x1c88, stride: 1 },
	UnicodeRange16{ lo: 0x1c90, hi: 0x1cba, stride: 1 },
	UnicodeRange16{ lo: 0x1cbd, hi: 0x1cbf, stride: 1 },
	UnicodeRange16{ lo: 0x1cd0, hi: 0x1cd2, stride: 1 },
	UnicodeRange16{ lo: 0x1cd4, hi: 0x1cfa, stride: 1 },
	UnicodeRange16{ lo: 0x1d00, hi: 0x1f15, stride: 1 },
	UnicodeRange16{ lo: 0x1f18, hi: 0x1f1d, stride: 1 },
	UnicodeRange16{ lo: 0x1f20, hi: 0x1f45, stride: 1 },
	UnicodeRange16{ lo: 0x1f48, hi: 0x1f4d, stride: 1 },
	UnicodeRange16{ lo: 0x1f50, hi: 0x1f57, stride: 1 },
	UnicodeRange16{ lo: 0x1f59, hi: 0x1f5f, stride: 2 },
	UnicodeRange16{ lo: 0x1f60, hi: 0x1f7d, stride: 1 },
	UnicodeRange16{ lo: 0x1f80, hi: 0x1fb4, stride: 1 },
	UnicodeRange16{ lo: 0x1fb6, hi: 0x1fbc, stride: 1 },
	UnicodeRange16{ lo: 0x1fbe, hi: 0x1fc2, stride: 4 },
	UnicodeRange16{ lo: 0x1fc3, hi: 0x1fc4, stride: 1 },
	UnicodeRange16{ lo: 0x1fc6, hi: 0x1fcc, stride: 1 },
	UnicodeRange16{ lo: 0x1fd0, hi: 0x1fd3, stride: 1 },
	UnicodeRange16{ lo: 0x1fd6, hi: 0x1fdb, stride: 1 },
	UnicodeRange16{ lo: 0x1fe0, hi: 0x1fec, stride: 1 },
	UnicodeRange16{ lo: 0x1ff2, hi: 0x1ff4, stride: 1 },
	UnicodeRange16{ lo: 0x1ff6, hi: 0x1ffc, stride: 1 },
	UnicodeRange16{ lo: 0x200c, hi: 0x200d, stride: 1 },
	UnicodeRange16{ lo: 0x203f, hi: 0x2040, stride: 1 },
	UnicodeRange16{ lo: 0x2054, hi: 0x2071, stride: 29 },
	UnicodeRange16{ lo: 0x207f, hi: 0x2090, stride: 17 },
	UnicodeRange16{ lo: 0x2091, hi: 0x209c, stride: 1 },
	UnicodeRange16{ lo: 0x20d0, hi: 0x20dc, stride: 1 },
	UnicodeRange16{ lo: 0x20e1, hi: 0x20e5, stride: 4 },
	UnicodeRange16{ lo: 0x20e6, hi: 0x20f0, stride: 1 },
	UnicodeRange16{ lo: 0x2102, hi: 0x2107, stride: 5 },
	UnicodeRange16{ lo: 0x210a, hi: 0x2113, stride: 1 },
	UnicodeRange16{ lo: 0x2115, hi: 0x2118, stride: 3 },
	UnicodeRange16{ lo: 0x2119, hi: 0x211d, stride: 1 },
	UnicodeRange16{ lo: 0x2124, hi: 0x212a, stride: 2 },
	UnicodeRange16{ lo: 0x212b, hi: 0x2139, stride: 1 },
	UnicodeRange16{ lo: 0x213c, hi: 0x213f, stride: 1 },
	UnicodeRange16{ lo: 0x2145, hi: 0x2149, stride: 1 },
	UnicodeRange16{ lo: 0x214e, hi: 0x2160, stride: 18 },
	UnicodeRange16{ lo: 0x2161, hi: 0x2188, stride: 1 },
	UnicodeRange16{ lo: 0x2c00, hi: 0x2ce4, stride: 1 },
	UnicodeRange16{ lo: 0x2ceb, hi: 0x2cf3, stride: 1 },
	UnicodeRange16{ lo: 0x2d00, hi: 0x2d25, stride: 1 },
	UnicodeRange16{ lo: 0x2d27, hi: 0x2d2d, stride: 6 },
	UnicodeRange16{ lo: 0x2d30, hi: 0x2d67, stride: 1 },
	UnicodeRange16{ lo: 0x2d6f, hi: 0x2d7f, stride: 16 },
	UnicodeRange16{ lo: 0x2d80, hi: 0x2d96, stride: 1 },
	UnicodeRange16{ lo: 0x2da0, hi: 0x2da6, stride: 1 },
	UnicodeRange16{ lo: 0x2da8, hi: 0x2dae, stride: 1 },
	UnicodeRange16{ lo: 0x2db0, hi: 0x2db6, stride: 1 },
	UnicodeRange16{ lo: 0x2db8, hi: 0x2dbe, stride: 1 },
	UnicodeRange16{ lo: 0x2dc0, hi: 0x2dc6, stride: 1 },
	UnicodeRange16{ lo: 0x2dc8, hi: 0x2dce, stride: 1 },
	UnicodeRange16{ lo: 0x2dd0, hi: 0x2dd6, stride: 1 },
	UnicodeRange16{ lo: 0x2dd8, hi: 0x2dde, stride: 1 },
	UnicodeRange16{ lo: 0x2de0, hi: 0x2dff, stride: 1 },
	UnicodeRange16{ lo: 0x3005, hi: 0x3007, stride: 1 },
	UnicodeRange16{ lo: 0x3021, hi: 0x302f, stride: 1 },
	UnicodeRange16{ lo: 0x3031, hi: 0x3035, stride: 1 },
	UnicodeRange16{ lo: 0x3038, hi: 0x303c, stride: 1 },
	UnicodeRange16{ lo: 0x3041, hi: 0x3096, stride: 1 },
	UnicodeRange16{ lo: 0x3099, hi: 0x309f, stride: 1 },
	UnicodeRange16{ lo: 0x30a1, hi: 0x30ff, stride: 1 },
	UnicodeRange16{ lo: 0x3105, hi: 0x312f, stride: 1 },
	UnicodeRange16{ lo: 0x3131, hi: 0x318e, stride: 1 },
	UnicodeRange16{ lo: 0x31a0, hi: 0x31bf, stride: 1 },
	UnicodeRange16{ lo: 0x31f0, hi: 0x31ff, stride: 1 },
	UnicodeRange16{ lo: 0x3400, hi: 0x4dbf, stride: 1 },
	UnicodeRange16{ lo: 0x4e00, hi: 0xa48c, stride: 1 },
	UnicodeRange16{ lo: 0xa4d0, hi: 0xa4fd, stride: 1 },
	UnicodeRange16{ lo: 0xa500, hi: 0xa60c, stride: 1 },
	UnicodeRange16{ lo: 0xa610, hi: 0xa62b, stride: 1 },
	UnicodeRange16{ lo: 0xa640, hi: 0xa66f, stride: 1 },
	UnicodeRange16{ lo: 0xa674, hi: 0xa67d, stride: 1 },
	UnicodeRange16{ lo: 0xa67f, hi: 0xa6f1, stride: 1 },
	UnicodeRange16{ lo: 0xa717, hi: 0xa71f, stride: 1 },
	UnicodeRange16{ lo: 0xa722, hi: 0xa788, stride: 1 },
	UnicodeRange16{ lo: 0xa78b, hi: 0xa7ca, stride: 1 },
	UnicodeRange16{ lo: 0xa7d0, hi: 0xa7d1, stride: 1 },
	UnicodeRange16{ lo: 0xa7d3, hi: 0xa7d5, stride: 2 },
	UnicodeRange16{ lo: 0xa7d6, hi: 0xa7d9, stride: 1 },
	UnicodeRange16{ lo: 0xa7f2, hi: 0xa827, stride: 1 },
	UnicodeRange16{ lo: 0xa82c, hi: 0xa840, stride: 20 },
	UnicodeRange16{ lo: 0xa841, hi: 0xa873, stride: 1 },
	UnicodeRange16{ lo: 0xa880, hi: 0xa8c5, stride: 1 },
	UnicodeRange16{ lo: 0xa8d0, hi: 0xa8d9, stride: 1 },
	UnicodeRange16{ lo: 0xa8e0, hi: 0xa8f7, stride: 1 },
	UnicodeRange16{ lo: 0xa8fb, hi: 0xa8fd, stride: 2 },
	UnicodeRange16{ lo: 0xa8fe, hi: 0xa92d, stride: 1 },
	UnicodeRange16{ lo: 0xa930, hi: 0xa953, stride: 1 },
	UnicodeRange16{ lo: 0xa960, hi: 0xa97c, stride: 1 },
	UnicodeRange16{ lo: 0xa980, hi: 0xa9c0, stride: 1 },
	UnicodeRange16{ lo: 0xa9cf, hi: 0xa9d9, stride: 1 },
	UnicodeRange16{ lo: 0xa9e0, hi: 0xa9fe, stride: 1 },
	UnicodeRange16{ lo: 0xaa00, hi: 0xaa36, stride: 1 },
	UnicodeRange16{ lo: 0xaa40, hi: 0xaa4d, stride: 1 },
	UnicodeRange16{ lo: 0xaa50, hi: 0xaa59, stride: 1 },
	UnicodeRange16{ lo: 0xaa60, hi: 0xaa76, stride: 1 },
	UnicodeRange16{ lo: 0xaa7a, hi: 0xaac2, stride: 1 },
	UnicodeRange16{ lo: 0xaadb, hi: 0xaadd, stride: 1 },
	UnicodeRange16{ lo: 0xaae0, hi: 0xaaef, stride: 1 },
	UnicodeRange16{ lo: 0xaaf2, hi: 0xaaf6, stride: 1 },
	UnicodeRange16{ lo: 0xab01, hi: 0xab06, stride: 1 },
	UnicodeRange16{ lo: 0xab09, hi: 0xab0e, stride: 1 },
	UnicodeRange16{ lo: 0xab11, hi: 0xab16, stride: 1 },
	UnicodeRange16{ lo: 0xab20, hi: 0xab26, stride: 1 },
	UnicodeRange16{ lo: 0xab28, hi: 0xab2e, stride: 1 },
	UnicodeRange16{ lo: 0xab30, hi: 0xab5a, stride: 1 },
	UnicodeRange16{ lo: 0xab5c, hi: 0xab69, stride: 1 },
	UnicodeRange16{ lo: 0xab70, hi: 0xabea, stride: 1 },
	UnicodeRange16{ lo: 0xabec, hi: 0xabed, stride: 1 },
	UnicodeRange16{ lo: 0xabf0, hi: 0xabf9, stride: 1 },
	UnicodeRange16{ lo: 0xac00, hi: 0xd7a3, stride: 1 },
	UnicodeRange16{ lo: 0xd7b0, hi: 0xd7c6, stride: 1 },
	UnicodeRange16{ lo: 0xd7cb, hi: 0xd7fb, stride: 1 },
	UnicodeRange16{ lo: 0xf900, hi: 0xfa6d, stride: 1 },
	UnicodeRange16{ lo: 0xfa70, hi: 0xfad9, stride: 1 },
	UnicodeRange16{ lo: 0xfb00, hi: 0xfb06, stride: 1 },
	UnicodeRange16{ lo: 0xfb13, hi: 0xfb17, stride: 1 },
	UnicodeRange16{ lo: 0xfb1d, hi: 0xfb28, stride: 1 },
	UnicodeRange16{ lo: 0xfb2a, hi: 0xfb36, stride: 1 },
	UnicodeRange16{ lo: 0xfb38, hi: 0xfb3c, stride: 1 },
	UnicodeRange16{ lo: 0xfb3e, hi: 0xfb40, stride: 2 },
	UnicodeRange16{ lo: 0xfb41, hi: 0xfb43, stride: 2 },
	UnicodeRange16{ lo: 0xfb44, hi: 0xfb46, stride: 2 },
	UnicodeRange16{ lo: 0xfb47, hi: 0xfbb1, stride: 1 },
	UnicodeRange16{ lo: 0xfbd3, hi: 0xfd3d, stride: 1 },
	UnicodeRange16{ lo: 0xfd50, hi: 0xfd8f, stride: 1 },
	UnicodeRange16{ lo: 0xfd92, hi: 0xfdc7, stride: 1 },
	UnicodeRange16{ lo: 0xfdf0, hi: 0xfdfb, stride: 1 },
	UnicodeRange16{ lo: 0xfe00, hi: 0xfe0f, stride: 1 },
	UnicodeRange16{ lo: 0xfe20, hi: 0xfe2f, stride: 1 },
	UnicodeRange16{ lo: 0xfe33, hi: 0xfe34, stride: 1 },
	UnicodeRange16{ lo: 0xfe4d, hi: 0xfe4f, stride: 1 },
	UnicodeRange16{ lo: 0xfe70, hi: 0xfe74, stride: 1 },
	UnicodeRange16{ lo: 0xfe76, hi: 0xfefc, stride: 1 },
	UnicodeRange16{ lo: 0xff10, hi: 0xff19, stride: 1 },
	UnicodeRange16{ lo: 0xff21, hi: 0xff3a, stride: 1 },
	UnicodeRange16{ lo: 0xff3f, hi: 0xff41, stride: 2 },
	UnicodeRange16{ lo: 0xff42, hi: 0xff5a, stride: 1 },
	UnicodeRange16{ lo: 0xff65, hi: 0xffbe, stride: 1 },
	UnicodeRange16{ lo: 0xffc2, hi: 0xffc7, stride: 1 },
	UnicodeRange16{ lo: 0xffca, hi: 0xffcf, stride: 1 },
	UnicodeRange16{ lo: 0xffd2, hi: 0xffd7, stride: 1 },
	UnicodeRange16{ lo: 0xffda, hi: 0xffdc, stride: 1 },
]!

const unicode_ident_part_r32 = [
	UnicodeRange32{ lo: 0x10000, hi: 0x1000b, stride: 1 },
	UnicodeRange32{ lo: 0x1000d, hi: 0x10026, stride: 1 },
	UnicodeRange32{ lo: 0x10028, hi: 0x1003a, stride: 1 },
	UnicodeRange32{ lo: 0x1003c, hi: 0x1003d, stride: 1 },
	UnicodeRange32{ lo: 0x1003f, hi: 0x1004d, stride: 1 },
	UnicodeRange32{ lo: 0x10050, hi: 0x1005d, stride: 1 },
	UnicodeRange32{ lo: 0x10080, hi: 0x100fa, stride: 1 },
	UnicodeRange32{ lo: 0x10140, hi: 0x10174, stride: 1 },
	UnicodeRange32{ lo: 0x101fd, hi: 0x10280, stride: 131 },
	UnicodeRange32{ lo: 0x10281, hi: 0x1029c, stride: 1 },
	UnicodeRange32{ lo: 0x102a0, hi: 0x102d0, stride: 1 },
	UnicodeRange32{ lo: 0x102e0, hi: 0x10300, stride: 32 },
	UnicodeRange32{ lo: 0x10301, hi: 0x1031f, stride: 1 },
	UnicodeRange32{ lo: 0x1032d, hi: 0x1034a, stride: 1 },
	UnicodeRange32{ lo: 0x10350, hi: 0x1037a, stride: 1 },
	UnicodeRange32{ lo: 0x10380, hi: 0x1039d, stride: 1 },
	UnicodeRange32{ lo: 0x103a0, hi: 0x103c3, stride: 1 },
	UnicodeRange32{ lo: 0x103c8, hi: 0x103cf, stride: 1 },
	UnicodeRange32{ lo: 0x103d1, hi: 0x103d5, stride: 1 },
	UnicodeRange32{ lo: 0x10400, hi: 0x1049d, stride: 1 },
	UnicodeRange32{ lo: 0x104a0, hi: 0x104a9, stride: 1 },
	UnicodeRange32{ lo: 0x104b0, hi: 0x104d3, stride: 1 },
	UnicodeRange32{ lo: 0x104d8, hi: 0x104fb, stride: 1 },
	UnicodeRange32{ lo: 0x10500, hi: 0x10527, stride: 1 },
	UnicodeRange32{ lo: 0x10530, hi: 0x10563, stride: 1 },
	UnicodeRange32{ lo: 0x10570, hi: 0x1057a, stride: 1 },
	UnicodeRange32{ lo: 0x1057c, hi: 0x1058a, stride: 1 },
	UnicodeRange32{ lo: 0x1058c, hi: 0x10592, stride: 1 },
	UnicodeRange32{ lo: 0x10594, hi: 0x10595, stride: 1 },
	UnicodeRange32{ lo: 0x10597, hi: 0x105a1, stride: 1 },
	UnicodeRange32{ lo: 0x105a3, hi: 0x105b1, stride: 1 },
	UnicodeRange32{ lo: 0x105b3, hi: 0x105b9, stride: 1 },
	UnicodeRange32{ lo: 0x105bb, hi: 0x105bc, stride: 1 },
	UnicodeRange32{ lo: 0x10600, hi: 0x10736, stride: 1 },
	UnicodeRange32{ lo: 0x10740, hi: 0x10755, stride: 1 },
	UnicodeRange32{ lo: 0x10760, hi: 0x10767, stride: 1 },
	UnicodeRange32{ lo: 0x10780, hi: 0x10785, stride: 1 },
	UnicodeRange32{ lo: 0x10787, hi: 0x107b0, stride: 1 },
	UnicodeRange32{ lo: 0x107b2, hi: 0x107ba, stride: 1 },
	UnicodeRange32{ lo: 0x10800, hi: 0x10805, stride: 1 },
	UnicodeRange32{ lo: 0x10808, hi: 0x1080a, stride: 2 },
	UnicodeRange32{ lo: 0x1080b, hi: 0x10835, stride: 1 },
	UnicodeRange32{ lo: 0x10837, hi: 0x10838, stride: 1 },
	UnicodeRange32{ lo: 0x1083c, hi: 0x1083f, stride: 3 },
	UnicodeRange32{ lo: 0x10840, hi: 0x10855, stride: 1 },
	UnicodeRange32{ lo: 0x10860, hi: 0x10876, stride: 1 },
	UnicodeRange32{ lo: 0x10880, hi: 0x1089e, stride: 1 },
	UnicodeRange32{ lo: 0x108e0, hi: 0x108f2, stride: 1 },
	UnicodeRange32{ lo: 0x108f4, hi: 0x108f5, stride: 1 },
	UnicodeRange32{ lo: 0x10900, hi: 0x10915, stride: 1 },
	UnicodeRange32{ lo: 0x10920, hi: 0x10939, stride: 1 },
	UnicodeRange32{ lo: 0x10980, hi: 0x109b7, stride: 1 },
	UnicodeRange32{ lo: 0x109be, hi: 0x109bf, stride: 1 },
	UnicodeRange32{ lo: 0x10a00, hi: 0x10a03, stride: 1 },
	UnicodeRange32{ lo: 0x10a05, hi: 0x10a06, stride: 1 },
	UnicodeRange32{ lo: 0x10a0c, hi: 0x10a13, stride: 1 },
	UnicodeRange32{ lo: 0x10a15, hi: 0x10a17, stride: 1 },
	UnicodeRange32{ lo: 0x10a19, hi: 0x10a35, stride: 1 },
	UnicodeRange32{ lo: 0x10a38, hi: 0x10a3a, stride: 1 },
	UnicodeRange32{ lo: 0x10a3f, hi: 0x10a60, stride: 33 },
	UnicodeRange32{ lo: 0x10a61, hi: 0x10a7c, stride: 1 },
	UnicodeRange32{ lo: 0x10a80, hi: 0x10a9c, stride: 1 },
	UnicodeRange32{ lo: 0x10ac0, hi: 0x10ac7, stride: 1 },
	UnicodeRange32{ lo: 0x10ac9, hi: 0x10ae6, stride: 1 },
	UnicodeRange32{ lo: 0x10b00, hi: 0x10b35, stride: 1 },
	UnicodeRange32{ lo: 0x10b40, hi: 0x10b55, stride: 1 },
	UnicodeRange32{ lo: 0x10b60, hi: 0x10b72, stride: 1 },
	UnicodeRange32{ lo: 0x10b80, hi: 0x10b91, stride: 1 },
	UnicodeRange32{ lo: 0x10c00, hi: 0x10c48, stride: 1 },
	UnicodeRange32{ lo: 0x10c80, hi: 0x10cb2, stride: 1 },
	UnicodeRange32{ lo: 0x10cc0, hi: 0x10cf2, stride: 1 },
	UnicodeRange32{ lo: 0x10d00, hi: 0x10d27, stride: 1 },
	UnicodeRange32{ lo: 0x10d30, hi: 0x10d39, stride: 1 },
	UnicodeRange32{ lo: 0x10e80, hi: 0x10ea9, stride: 1 },
	UnicodeRange32{ lo: 0x10eab, hi: 0x10eac, stride: 1 },
	UnicodeRange32{ lo: 0x10eb0, hi: 0x10eb1, stride: 1 },
	UnicodeRange32{ lo: 0x10efd, hi: 0x10f1c, stride: 1 },
	UnicodeRange32{ lo: 0x10f27, hi: 0x10f30, stride: 9 },
	UnicodeRange32{ lo: 0x10f31, hi: 0x10f50, stride: 1 },
	UnicodeRange32{ lo: 0x10f70, hi: 0x10f85, stride: 1 },
	UnicodeRange32{ lo: 0x10fb0, hi: 0x10fc4, stride: 1 },
	UnicodeRange32{ lo: 0x10fe0, hi: 0x10ff6, stride: 1 },
	UnicodeRange32{ lo: 0x11000, hi: 0x11046, stride: 1 },
	UnicodeRange32{ lo: 0x11066, hi: 0x11075, stride: 1 },
	UnicodeRange32{ lo: 0x1107f, hi: 0x110ba, stride: 1 },
	UnicodeRange32{ lo: 0x110c2, hi: 0x110d0, stride: 14 },
	UnicodeRange32{ lo: 0x110d1, hi: 0x110e8, stride: 1 },
	UnicodeRange32{ lo: 0x110f0, hi: 0x110f9, stride: 1 },
	UnicodeRange32{ lo: 0x11100, hi: 0x11134, stride: 1 },
	UnicodeRange32{ lo: 0x11136, hi: 0x1113f, stride: 1 },
	UnicodeRange32{ lo: 0x11144, hi: 0x11147, stride: 1 },
	UnicodeRange32{ lo: 0x11150, hi: 0x11173, stride: 1 },
	UnicodeRange32{ lo: 0x11176, hi: 0x11180, stride: 10 },
	UnicodeRange32{ lo: 0x11181, hi: 0x111c4, stride: 1 },
	UnicodeRange32{ lo: 0x111c9, hi: 0x111cc, stride: 1 },
	UnicodeRange32{ lo: 0x111ce, hi: 0x111da, stride: 1 },
	UnicodeRange32{ lo: 0x111dc, hi: 0x11200, stride: 36 },
	UnicodeRange32{ lo: 0x11201, hi: 0x11211, stride: 1 },
	UnicodeRange32{ lo: 0x11213, hi: 0x11237, stride: 1 },
	UnicodeRange32{ lo: 0x1123e, hi: 0x11241, stride: 1 },
	UnicodeRange32{ lo: 0x11280, hi: 0x11286, stride: 1 },
	UnicodeRange32{ lo: 0x11288, hi: 0x1128a, stride: 2 },
	UnicodeRange32{ lo: 0x1128b, hi: 0x1128d, stride: 1 },
	UnicodeRange32{ lo: 0x1128f, hi: 0x1129d, stride: 1 },
	UnicodeRange32{ lo: 0x1129f, hi: 0x112a8, stride: 1 },
	UnicodeRange32{ lo: 0x112b0, hi: 0x112ea, stride: 1 },
	UnicodeRange32{ lo: 0x112f0, hi: 0x112f9, stride: 1 },
	UnicodeRange32{ lo: 0x11300, hi: 0x11303, stride: 1 },
	UnicodeRange32{ lo: 0x11305, hi: 0x1130c, stride: 1 },
	UnicodeRange32{ lo: 0x1130f, hi: 0x11310, stride: 1 },
	UnicodeRange32{ lo: 0x11313, hi: 0x11328, stride: 1 },
	UnicodeRange32{ lo: 0x1132a, hi: 0x11330, stride: 1 },
	UnicodeRange32{ lo: 0x11332, hi: 0x11333, stride: 1 },
	UnicodeRange32{ lo: 0x11335, hi: 0x11339, stride: 1 },
	UnicodeRange32{ lo: 0x1133b, hi: 0x11344, stride: 1 },
	UnicodeRange32{ lo: 0x11347, hi: 0x11348, stride: 1 },
	UnicodeRange32{ lo: 0x1134b, hi: 0x1134d, stride: 1 },
	UnicodeRange32{ lo: 0x11350, hi: 0x11357, stride: 7 },
	UnicodeRange32{ lo: 0x1135d, hi: 0x11363, stride: 1 },
	UnicodeRange32{ lo: 0x11366, hi: 0x1136c, stride: 1 },
	UnicodeRange32{ lo: 0x11370, hi: 0x11374, stride: 1 },
	UnicodeRange32{ lo: 0x11400, hi: 0x1144a, stride: 1 },
	UnicodeRange32{ lo: 0x11450, hi: 0x11459, stride: 1 },
	UnicodeRange32{ lo: 0x1145e, hi: 0x11461, stride: 1 },
	UnicodeRange32{ lo: 0x11480, hi: 0x114c5, stride: 1 },
	UnicodeRange32{ lo: 0x114c7, hi: 0x114d0, stride: 9 },
	UnicodeRange32{ lo: 0x114d1, hi: 0x114d9, stride: 1 },
	UnicodeRange32{ lo: 0x11580, hi: 0x115b5, stride: 1 },
	UnicodeRange32{ lo: 0x115b8, hi: 0x115c0, stride: 1 },
	UnicodeRange32{ lo: 0x115d8, hi: 0x115dd, stride: 1 },
	UnicodeRange32{ lo: 0x11600, hi: 0x11640, stride: 1 },
	UnicodeRange32{ lo: 0x11644, hi: 0x11650, stride: 12 },
	UnicodeRange32{ lo: 0x11651, hi: 0x11659, stride: 1 },
	UnicodeRange32{ lo: 0x11680, hi: 0x116b8, stride: 1 },
	UnicodeRange32{ lo: 0x116c0, hi: 0x116c9, stride: 1 },
	UnicodeRange32{ lo: 0x11700, hi: 0x1171a, stride: 1 },
	UnicodeRange32{ lo: 0x1171d, hi: 0x1172b, stride: 1 },
	UnicodeRange32{ lo: 0x11730, hi: 0x11739, stride: 1 },
	UnicodeRange32{ lo: 0x11740, hi: 0x11746, stride: 1 },
	UnicodeRange32{ lo: 0x11800, hi: 0x1183a, stride: 1 },
	UnicodeRange32{ lo: 0x118a0, hi: 0x118e9, stride: 1 },
	UnicodeRange32{ lo: 0x118ff, hi: 0x11906, stride: 1 },
	UnicodeRange32{ lo: 0x11909, hi: 0x1190c, stride: 3 },
	UnicodeRange32{ lo: 0x1190d, hi: 0x11913, stride: 1 },
	UnicodeRange32{ lo: 0x11915, hi: 0x11916, stride: 1 },
	UnicodeRange32{ lo: 0x11918, hi: 0x11935, stride: 1 },
	UnicodeRange32{ lo: 0x11937, hi: 0x11938, stride: 1 },
	UnicodeRange32{ lo: 0x1193b, hi: 0x11943, stride: 1 },
	UnicodeRange32{ lo: 0x11950, hi: 0x11959, stride: 1 },
	UnicodeRange32{ lo: 0x119a0, hi: 0x119a7, stride: 1 },
	UnicodeRange32{ lo: 0x119aa, hi: 0x119d7, stride: 1 },
	UnicodeRange32{ lo: 0x119da, hi: 0x119e1, stride: 1 },
	UnicodeRange32{ lo: 0x119e3, hi: 0x119e4, stride: 1 },
	UnicodeRange32{ lo: 0x11a00, hi: 0x11a3e, stride: 1 },
	UnicodeRange32{ lo: 0x11a47, hi: 0x11a50, stride: 9 },
	UnicodeRange32{ lo: 0x11a51, hi: 0x11a99, stride: 1 },
	UnicodeRange32{ lo: 0x11a9d, hi: 0x11ab0, stride: 19 },
	UnicodeRange32{ lo: 0x11ab1, hi: 0x11af8, stride: 1 },
	UnicodeRange32{ lo: 0x11c00, hi: 0x11c08, stride: 1 },
	UnicodeRange32{ lo: 0x11c0a, hi: 0x11c36, stride: 1 },
	UnicodeRange32{ lo: 0x11c38, hi: 0x11c40, stride: 1 },
	UnicodeRange32{ lo: 0x11c50, hi: 0x11c59, stride: 1 },
	UnicodeRange32{ lo: 0x11c72, hi: 0x11c8f, stride: 1 },
	UnicodeRange32{ lo: 0x11c92, hi: 0x11ca7, stride: 1 },
	UnicodeRange32{ lo: 0x11ca9, hi: 0x11cb6, stride: 1 },
	UnicodeRange32{ lo: 0x11d00, hi: 0x11d06, stride: 1 },
	UnicodeRange32{ lo: 0x11d08, hi: 0x11d09, stride: 1 },
	UnicodeRange32{ lo: 0x11d0b, hi: 0x11d36, stride: 1 },
	UnicodeRange32{ lo: 0x11d3a, hi: 0x11d3c, stride: 2 },
	UnicodeRange32{ lo: 0x11d3d, hi: 0x11d3f, stride: 2 },
	UnicodeRange32{ lo: 0x11d40, hi: 0x11d47, stride: 1 },
	UnicodeRange32{ lo: 0x11d50, hi: 0x11d59, stride: 1 },
	UnicodeRange32{ lo: 0x11d60, hi: 0x11d65, stride: 1 },
	UnicodeRange32{ lo: 0x11d67, hi: 0x11d68, stride: 1 },
	UnicodeRange32{ lo: 0x11d6a, hi: 0x11d8e, stride: 1 },
	UnicodeRange32{ lo: 0x11d90, hi: 0x11d91, stride: 1 },
	UnicodeRange32{ lo: 0x11d93, hi: 0x11d98, stride: 1 },
	UnicodeRange32{ lo: 0x11da0, hi: 0x11da9, stride: 1 },
	UnicodeRange32{ lo: 0x11ee0, hi: 0x11ef6, stride: 1 },
	UnicodeRange32{ lo: 0x11f00, hi: 0x11f10, stride: 1 },
	UnicodeRange32{ lo: 0x11f12, hi: 0x11f3a, stride: 1 },
	UnicodeRange32{ lo: 0x11f3e, hi: 0x11f42, stride: 1 },
	UnicodeRange32{ lo: 0x11f50, hi: 0x11f59, stride: 1 },
	UnicodeRange32{ lo: 0x11fb0, hi: 0x12000, stride: 80 },
	UnicodeRange32{ lo: 0x12001, hi: 0x12399, stride: 1 },
	UnicodeRange32{ lo: 0x12400, hi: 0x1246e, stride: 1 },
	UnicodeRange32{ lo: 0x12480, hi: 0x12543, stride: 1 },
	UnicodeRange32{ lo: 0x12f90, hi: 0x12ff0, stride: 1 },
	UnicodeRange32{ lo: 0x13000, hi: 0x1342f, stride: 1 },
	UnicodeRange32{ lo: 0x13440, hi: 0x13455, stride: 1 },
	UnicodeRange32{ lo: 0x14400, hi: 0x14646, stride: 1 },
	UnicodeRange32{ lo: 0x16800, hi: 0x16a38, stride: 1 },
	UnicodeRange32{ lo: 0x16a40, hi: 0x16a5e, stride: 1 },
	UnicodeRange32{ lo: 0x16a60, hi: 0x16a69, stride: 1 },
	UnicodeRange32{ lo: 0x16a70, hi: 0x16abe, stride: 1 },
	UnicodeRange32{ lo: 0x16ac0, hi: 0x16ac9, stride: 1 },
	UnicodeRange32{ lo: 0x16ad0, hi: 0x16aed, stride: 1 },
	UnicodeRange32{ lo: 0x16af0, hi: 0x16af4, stride: 1 },
	UnicodeRange32{ lo: 0x16b00, hi: 0x16b36, stride: 1 },
	UnicodeRange32{ lo: 0x16b40, hi: 0x16b43, stride: 1 },
	UnicodeRange32{ lo: 0x16b50, hi: 0x16b59, stride: 1 },
	UnicodeRange32{ lo: 0x16b63, hi: 0x16b77, stride: 1 },
	UnicodeRange32{ lo: 0x16b7d, hi: 0x16b8f, stride: 1 },
	UnicodeRange32{ lo: 0x16e40, hi: 0x16e7f, stride: 1 },
	UnicodeRange32{ lo: 0x16f00, hi: 0x16f4a, stride: 1 },
	UnicodeRange32{ lo: 0x16f4f, hi: 0x16f87, stride: 1 },
	UnicodeRange32{ lo: 0x16f8f, hi: 0x16f9f, stride: 1 },
	UnicodeRange32{ lo: 0x16fe0, hi: 0x16fe1, stride: 1 },
	UnicodeRange32{ lo: 0x16fe3, hi: 0x16fe4, stride: 1 },
	UnicodeRange32{ lo: 0x16ff0, hi: 0x16ff1, stride: 1 },
	UnicodeRange32{ lo: 0x17000, hi: 0x187f7, stride: 1 },
	UnicodeRange32{ lo: 0x18800, hi: 0x18cd5, stride: 1 },
	UnicodeRange32{ lo: 0x18d00, hi: 0x18d08, stride: 1 },
	UnicodeRange32{ lo: 0x1aff0, hi: 0x1aff3, stride: 1 },
	UnicodeRange32{ lo: 0x1aff5, hi: 0x1affb, stride: 1 },
	UnicodeRange32{ lo: 0x1affd, hi: 0x1affe, stride: 1 },
	UnicodeRange32{ lo: 0x1b000, hi: 0x1b122, stride: 1 },
	UnicodeRange32{ lo: 0x1b132, hi: 0x1b150, stride: 30 },
	UnicodeRange32{ lo: 0x1b151, hi: 0x1b152, stride: 1 },
	UnicodeRange32{ lo: 0x1b155, hi: 0x1b164, stride: 15 },
	UnicodeRange32{ lo: 0x1b165, hi: 0x1b167, stride: 1 },
	UnicodeRange32{ lo: 0x1b170, hi: 0x1b2fb, stride: 1 },
	UnicodeRange32{ lo: 0x1bc00, hi: 0x1bc6a, stride: 1 },
	UnicodeRange32{ lo: 0x1bc70, hi: 0x1bc7c, stride: 1 },
	UnicodeRange32{ lo: 0x1bc80, hi: 0x1bc88, stride: 1 },
	UnicodeRange32{ lo: 0x1bc90, hi: 0x1bc99, stride: 1 },
	UnicodeRange32{ lo: 0x1bc9d, hi: 0x1bc9e, stride: 1 },
	UnicodeRange32{ lo: 0x1cf00, hi: 0x1cf2d, stride: 1 },
	UnicodeRange32{ lo: 0x1cf30, hi: 0x1cf46, stride: 1 },
	UnicodeRange32{ lo: 0x1d165, hi: 0x1d169, stride: 1 },
	UnicodeRange32{ lo: 0x1d16d, hi: 0x1d172, stride: 1 },
	UnicodeRange32{ lo: 0x1d17b, hi: 0x1d182, stride: 1 },
	UnicodeRange32{ lo: 0x1d185, hi: 0x1d18b, stride: 1 },
	UnicodeRange32{ lo: 0x1d1aa, hi: 0x1d1ad, stride: 1 },
	UnicodeRange32{ lo: 0x1d242, hi: 0x1d244, stride: 1 },
	UnicodeRange32{ lo: 0x1d400, hi: 0x1d454, stride: 1 },
	UnicodeRange32{ lo: 0x1d456, hi: 0x1d49c, stride: 1 },
	UnicodeRange32{ lo: 0x1d49e, hi: 0x1d49f, stride: 1 },
	UnicodeRange32{ lo: 0x1d4a2, hi: 0x1d4a5, stride: 3 },
	UnicodeRange32{ lo: 0x1d4a6, hi: 0x1d4a9, stride: 3 },
	UnicodeRange32{ lo: 0x1d4aa, hi: 0x1d4ac, stride: 1 },
	UnicodeRange32{ lo: 0x1d4ae, hi: 0x1d4b9, stride: 1 },
	UnicodeRange32{ lo: 0x1d4bb, hi: 0x1d4bd, stride: 2 },
	UnicodeRange32{ lo: 0x1d4be, hi: 0x1d4c3, stride: 1 },
	UnicodeRange32{ lo: 0x1d4c5, hi: 0x1d505, stride: 1 },
	UnicodeRange32{ lo: 0x1d507, hi: 0x1d50a, stride: 1 },
	UnicodeRange32{ lo: 0x1d50d, hi: 0x1d514, stride: 1 },
	UnicodeRange32{ lo: 0x1d516, hi: 0x1d51c, stride: 1 },
	UnicodeRange32{ lo: 0x1d51e, hi: 0x1d539, stride: 1 },
	UnicodeRange32{ lo: 0x1d53b, hi: 0x1d53e, stride: 1 },
	UnicodeRange32{ lo: 0x1d540, hi: 0x1d544, stride: 1 },
	UnicodeRange32{ lo: 0x1d546, hi: 0x1d54a, stride: 4 },
	UnicodeRange32{ lo: 0x1d54b, hi: 0x1d550, stride: 1 },
	UnicodeRange32{ lo: 0x1d552, hi: 0x1d6a5, stride: 1 },
	UnicodeRange32{ lo: 0x1d6a8, hi: 0x1d6c0, stride: 1 },
	UnicodeRange32{ lo: 0x1d6c2, hi: 0x1d6da, stride: 1 },
	UnicodeRange32{ lo: 0x1d6dc, hi: 0x1d6fa, stride: 1 },
	UnicodeRange32{ lo: 0x1d6fc, hi: 0x1d714, stride: 1 },
	UnicodeRange32{ lo: 0x1d716, hi: 0x1d734, stride: 1 },
	UnicodeRange32{ lo: 0x1d736, hi: 0x1d74e, stride: 1 },
	UnicodeRange32{ lo: 0x1d750, hi: 0x1d76e, stride: 1 },
	UnicodeRange32{ lo: 0x1d770, hi: 0x1d788, stride: 1 },
	UnicodeRange32{ lo: 0x1d78a, hi: 0x1d7a8, stride: 1 },
	UnicodeRange32{ lo: 0x1d7aa, hi: 0x1d7c2, stride: 1 },
	UnicodeRange32{ lo: 0x1d7c4, hi: 0x1d7cb, stride: 1 },
	UnicodeRange32{ lo: 0x1d7ce, hi: 0x1d7ff, stride: 1 },
	UnicodeRange32{ lo: 0x1da00, hi: 0x1da36, stride: 1 },
	UnicodeRange32{ lo: 0x1da3b, hi: 0x1da6c, stride: 1 },
	UnicodeRange32{ lo: 0x1da75, hi: 0x1da84, stride: 15 },
	UnicodeRange32{ lo: 0x1da9b, hi: 0x1da9f, stride: 1 },
	UnicodeRange32{ lo: 0x1daa1, hi: 0x1daaf, stride: 1 },
	UnicodeRange32{ lo: 0x1df00, hi: 0x1df1e, stride: 1 },
	UnicodeRange32{ lo: 0x1df25, hi: 0x1df2a, stride: 1 },
	UnicodeRange32{ lo: 0x1e000, hi: 0x1e006, stride: 1 },
	UnicodeRange32{ lo: 0x1e008, hi: 0x1e018, stride: 1 },
	UnicodeRange32{ lo: 0x1e01b, hi: 0x1e021, stride: 1 },
	UnicodeRange32{ lo: 0x1e023, hi: 0x1e024, stride: 1 },
	UnicodeRange32{ lo: 0x1e026, hi: 0x1e02a, stride: 1 },
	UnicodeRange32{ lo: 0x1e030, hi: 0x1e06d, stride: 1 },
	UnicodeRange32{ lo: 0x1e08f, hi: 0x1e100, stride: 113 },
	UnicodeRange32{ lo: 0x1e101, hi: 0x1e12c, stride: 1 },
	UnicodeRange32{ lo: 0x1e130, hi: 0x1e13d, stride: 1 },
	UnicodeRange32{ lo: 0x1e140, hi: 0x1e149, stride: 1 },
	UnicodeRange32{ lo: 0x1e14e, hi: 0x1e290, stride: 322 },
	UnicodeRange32{ lo: 0x1e291, hi: 0x1e2ae, stride: 1 },
	UnicodeRange32{ lo: 0x1e2c0, hi: 0x1e2f9, stride: 1 },
	UnicodeRange32{ lo: 0x1e4d0, hi: 0x1e4f9, stride: 1 },
	UnicodeRange32{ lo: 0x1e7e0, hi: 0x1e7e6, stride: 1 },
	UnicodeRange32{ lo: 0x1e7e8, hi: 0x1e7eb, stride: 1 },
	UnicodeRange32{ lo: 0x1e7ed, hi: 0x1e7ee, stride: 1 },
	UnicodeRange32{ lo: 0x1e7f0, hi: 0x1e7fe, stride: 1 },
	UnicodeRange32{ lo: 0x1e800, hi: 0x1e8c4, stride: 1 },
	UnicodeRange32{ lo: 0x1e8d0, hi: 0x1e8d6, stride: 1 },
	UnicodeRange32{ lo: 0x1e900, hi: 0x1e94b, stride: 1 },
	UnicodeRange32{ lo: 0x1e950, hi: 0x1e959, stride: 1 },
	UnicodeRange32{ lo: 0x1ee00, hi: 0x1ee03, stride: 1 },
	UnicodeRange32{ lo: 0x1ee05, hi: 0x1ee1f, stride: 1 },
	UnicodeRange32{ lo: 0x1ee21, hi: 0x1ee22, stride: 1 },
	UnicodeRange32{ lo: 0x1ee24, hi: 0x1ee27, stride: 3 },
	UnicodeRange32{ lo: 0x1ee29, hi: 0x1ee32, stride: 1 },
	UnicodeRange32{ lo: 0x1ee34, hi: 0x1ee37, stride: 1 },
	UnicodeRange32{ lo: 0x1ee39, hi: 0x1ee3b, stride: 2 },
	UnicodeRange32{ lo: 0x1ee42, hi: 0x1ee47, stride: 5 },
	UnicodeRange32{ lo: 0x1ee49, hi: 0x1ee4d, stride: 2 },
	UnicodeRange32{ lo: 0x1ee4e, hi: 0x1ee4f, stride: 1 },
	UnicodeRange32{ lo: 0x1ee51, hi: 0x1ee52, stride: 1 },
	UnicodeRange32{ lo: 0x1ee54, hi: 0x1ee57, stride: 3 },
	UnicodeRange32{ lo: 0x1ee59, hi: 0x1ee61, stride: 2 },
	UnicodeRange32{ lo: 0x1ee62, hi: 0x1ee64, stride: 2 },
	UnicodeRange32{ lo: 0x1ee67, hi: 0x1ee6a, stride: 1 },
	UnicodeRange32{ lo: 0x1ee6c, hi: 0x1ee72, stride: 1 },
	UnicodeRange32{ lo: 0x1ee74, hi: 0x1ee77, stride: 1 },
	UnicodeRange32{ lo: 0x1ee79, hi: 0x1ee7c, stride: 1 },
	UnicodeRange32{ lo: 0x1ee7e, hi: 0x1ee80, stride: 2 },
	UnicodeRange32{ lo: 0x1ee81, hi: 0x1ee89, stride: 1 },
	UnicodeRange32{ lo: 0x1ee8b, hi: 0x1ee9b, stride: 1 },
	UnicodeRange32{ lo: 0x1eea1, hi: 0x1eea3, stride: 1 },
	UnicodeRange32{ lo: 0x1eea5, hi: 0x1eea9, stride: 1 },
	UnicodeRange32{ lo: 0x1eeab, hi: 0x1eebb, stride: 1 },
	UnicodeRange32{ lo: 0x1fbf0, hi: 0x1fbf9, stride: 1 },
	UnicodeRange32{ lo: 0x20000, hi: 0x2a6df, stride: 1 },
	UnicodeRange32{ lo: 0x2a700, hi: 0x2b739, stride: 1 },
	UnicodeRange32{ lo: 0x2b740, hi: 0x2b81d, stride: 1 },
	UnicodeRange32{ lo: 0x2b820, hi: 0x2cea1, stride: 1 },
	UnicodeRange32{ lo: 0x2ceb0, hi: 0x2ebe0, stride: 1 },
	UnicodeRange32{ lo: 0x2ebf0, hi: 0x2ee5d, stride: 1 },
	UnicodeRange32{ lo: 0x2f800, hi: 0x2fa1d, stride: 1 },
	UnicodeRange32{ lo: 0x30000, hi: 0x3134a, stride: 1 },
	UnicodeRange32{ lo: 0x31350, hi: 0x323af, stride: 1 },
	UnicodeRange32{ lo: 0xe0100, hi: 0xe01ef, stride: 1 },
]!

// is_ascii_ident_start reports whether b is a valid ASCII identifier start byte.
@[direct_array_access; inline]
pub fn is_ascii_ident_start(b u8) bool {
	return ident_start_ascii[b] != 0
}

// is_ascii_ident_part reports whether b is a valid ASCII identifier continuation byte.
@[direct_array_access; inline]
pub fn is_ascii_ident_part(b u8) bool {
	return ident_part_ascii[b] != 0
}

// is_unicode_identifier_start reports whether cp is a valid Unicode ID_Start code point.
@[direct_array_access; noalloc]
pub fn is_unicode_identifier_start(cp u32) bool {
	if cp <= 0xffff {
		c := u16(cp)
		mut lo := 0
		mut hi := unicode_ident_start_r16.len
		for lo < hi {
			mid := lo + ((hi - lo) >> 1)
			r := unicode_ident_start_r16[mid]
			if c < r.lo {
				hi = mid
			} else if c > r.hi {
				lo = mid + 1
			} else {
				return r.stride == 1 || ((c - r.lo) % r.stride) == 0
			}
		}
		return false
	}
	mut lo := 0
	mut hi := unicode_ident_start_r32.len
	for lo < hi {
		mid := lo + ((hi - lo) >> 1)
		r := unicode_ident_start_r32[mid]
		if cp < r.lo {
			hi = mid
		} else if cp > r.hi {
			lo = mid + 1
		} else {
			return r.stride == 1 || ((cp - r.lo) % r.stride) == 0
		}
	}
	return false
}

// is_unicode_identifier_part reports whether cp is a valid Unicode ID_Continue code point.
@[direct_array_access; noalloc]
pub fn is_unicode_identifier_part(cp u32) bool {
	if cp <= 0xffff {
		c := u16(cp)
		mut lo := 0
		mut hi := unicode_ident_part_r16.len
		for lo < hi {
			mid := lo + ((hi - lo) >> 1)
			r := unicode_ident_part_r16[mid]
			if c < r.lo {
				hi = mid
			} else if c > r.hi {
				lo = mid + 1
			} else {
				return r.stride == 1 || ((c - r.lo) % r.stride) == 0
			}
		}
		return false
	}
	mut lo := 0
	mut hi := unicode_ident_part_r32.len
	for lo < hi {
		mid := lo + ((hi - lo) >> 1)
		r := unicode_ident_part_r32[mid]
		if cp < r.lo {
			hi = mid
		} else if cp > r.hi {
			lo = mid + 1
		} else {
			return r.stride == 1 || ((cp - r.lo) % r.stride) == 0
		}
	}
	return false
}

// is_identifier_start reports whether code point cp can start an identifier.
@[inline; noalloc]
pub fn is_identifier_start(cp u32) bool {
	if cp < 0x80 {
		return ident_start_ascii[cp] != 0
	}
	return is_unicode_identifier_start(cp)
}

// is_identifier_part reports whether code point cp can continue an identifier for variant.
@[inline; noalloc]
pub fn is_identifier_part(cp u32, variant ast.LanguageVariant) bool {
	if cp < 0x80 {
		return ident_part_ascii[cp] != 0 || (variant == .jsx && cp == u32(`-`))
	}
	// ZWNJ (U+200C) and ZWJ (U+200D) are valid identifier parts in ECMAScript.
	return cp == 0x200c || cp == 0x200d || is_unicode_identifier_part(cp)
}

// is_line_break reports whether cp is an ECMAScript line terminator code point.
@[inline; noalloc]
pub fn is_line_break(cp u32) bool {
	return cp == u32(`\n`) || cp == u32(`\r`) || cp == 0x2028 || cp == 0x2029
}

// is_whitespace_single_line reports whether cp is a non-line-break ECMAScript whitespace character.
@[inline; noalloc]
pub fn is_whitespace_single_line(cp u32) bool {
	match cp {
		u32(` `), u32(`\t`), u32(`\v`), u32(`\f`), 0x0085, 0x00a0, 0x1680,
		0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007,
		0x2008, 0x2009, 0x200a, 0x200b, 0x202f, 0x205f, 0x3000, 0xfeff {
			return true
		}
		else {
			return false
		}
	}
}

// is_whitespace_like reports whether cp is any ECMAScript whitespace or line terminator character.
@[inline; noalloc]
pub fn is_whitespace_like(cp u32) bool {
	return is_whitespace_single_line(cp) || is_line_break(cp)
}

// lookup_keyword_bytes resolves TS7 keywords without heap allocation.
@[direct_array_access; noalloc]
pub fn lookup_keyword_bytes(buf []u8) ast.SyntaxKind {
	match buf.len {
		2 {
			match buf[0] {
				`a` {
					if buf[1] == `s` { return .as_keyword }
				}
				`d` {
					if buf[1] == `o` { return .do_keyword }
				}
				`i` {
					if buf[1] == `f` { return .if_keyword }
					if buf[1] == `n` { return .in_keyword }
					if buf[1] == `s` { return .is_keyword }
				}
				`o` {
					if buf[1] == `f` { return .of_keyword }
				}
				else {}
			}
		}
		3 {
			match buf[0] {
				`a` {
					if buf[1] == `n` && buf[2] == `y` { return .any_keyword }
				}
				`f` {
					if buf[1] == `o` && buf[2] == `r` { return .for_keyword }
				}
				`g` {
					if buf[1] == `e` && buf[2] == `t` { return .get_keyword }
				}
				`l` {
					if buf[1] == `e` && buf[2] == `t` { return .let_keyword }
				}
				`n` {
					if buf[1] == `e` && buf[2] == `w` { return .new_keyword }
				}
				`o` {
					if buf[1] == `u` && buf[2] == `t` { return .out_keyword }
				}
				`s` {
					if buf[1] == `e` && buf[2] == `t` { return .set_keyword }
				}
				`t` {
					if buf[1] == `r` && buf[2] == `y` { return .try_keyword }
				}
				`v` {
					if buf[1] == `a` && buf[2] == `r` { return .var_keyword }
				}
				else {}
			}
		}
		4 {
			match buf[0] {
				`c` {
					if buf[1] == `a` && buf[2] == `s` && buf[3] == `e` { return .case_keyword }
				}
				`e` {
					if buf[1] == `l` && buf[2] == `s` && buf[3] == `e` { return .else_keyword }
					if buf[1] == `n` && buf[2] == `u` && buf[3] == `m` { return .enum_keyword }
				}
				`f` {
					if buf[1] == `r` && buf[2] == `o` && buf[3] == `m` { return .from_keyword }
				}
				`n` {
					if buf[1] == `u` && buf[2] == `l` && buf[3] == `l` { return .null_keyword }
				}
				`t` {
					if buf[1] == `h` && buf[2] == `i` && buf[3] == `s` { return .this_keyword }
					if buf[1] == `r` && buf[2] == `u` && buf[3] == `e` { return .true_keyword }
					if buf[1] == `y` && buf[2] == `p` && buf[3] == `e` { return .type_keyword }
				}
				`v` {
					if buf[1] == `o` && buf[2] == `i` && buf[3] == `d` { return .void_keyword }
				}
				`w` {
					if buf[1] == `i` && buf[2] == `t` && buf[3] == `h` { return .with_keyword }
				}
				else {}
			}
		}
		5 {
			match buf[0] {
				`a` {
					if buf[1] == `s` && buf[2] == `y` && buf[3] == `n` && buf[4] == `c` {
						return .async_keyword
					}
					if buf[1] == `w` && buf[2] == `a` && buf[3] == `i` && buf[4] == `t` {
						return .await_keyword
					}
				}
				`b` {
					if buf[1] == `r` && buf[2] == `e` && buf[3] == `a` && buf[4] == `k` {
						return .break_keyword
					}
				}
				`c` {
					if buf[1] == `a` && buf[2] == `t` && buf[3] == `c` && buf[4] == `h` {
						return .catch_keyword
					}
					if buf[1] == `l` && buf[2] == `a` && buf[3] == `s` && buf[4] == `s` {
						return .class_keyword
					}
					if buf[1] == `o` && buf[2] == `n` && buf[3] == `s` && buf[4] == `t` {
						return .const_keyword
					}
				}
				`d` {
					if buf[1] == `e` && buf[2] == `f` && buf[3] == `e` && buf[4] == `r` {
						return .defer_keyword
					}
				}
				`f` {
					if buf[1] == `a` && buf[2] == `l` && buf[3] == `s` && buf[4] == `e` {
						return .false_keyword
					}
				}
				`i` {
					if buf[1] == `n` && buf[2] == `f` && buf[3] == `e` && buf[4] == `r` {
						return .infer_keyword
					}
				}
				`k` {
					if buf[1] == `e` && buf[2] == `y` && buf[3] == `o` && buf[4] == `f` {
						return .key_of_keyword
					}
				}
				`n` {
					if buf[1] == `e` && buf[2] == `v` && buf[3] == `e` && buf[4] == `r` {
						return .never_keyword
					}
				}
				`s` {
					if buf[1] == `u` && buf[2] == `p` && buf[3] == `e` && buf[4] == `r` {
						return .super_keyword
					}
				}
				`t` {
					if buf[1] == `h` && buf[2] == `r` && buf[3] == `o` && buf[4] == `w` {
						return .throw_keyword
					}
				}
				`u` {
					if buf[1] == `s` && buf[2] == `i` && buf[3] == `n` && buf[4] == `g` {
						return .using_keyword
					}
				}
				`w` {
					if buf[1] == `h` && buf[2] == `i` && buf[3] == `l` && buf[4] == `e` {
						return .while_keyword
					}
				}
				`y` {
					if buf[1] == `i` && buf[2] == `e` && buf[3] == `l` && buf[4] == `d` {
						return .yield_keyword
					}
				}
				else {}
			}
		}
		6 {
			match buf[0] {
				`a` {
					if buf[1] == `s` && buf[2] == `s` && buf[3] == `e` && buf[4] == `r` && buf[5] == `t` {
						return .assert_keyword
					}
				}
				`b` {
					if buf[1] == `i` && buf[2] == `g` && buf[3] == `i` && buf[4] == `n` && buf[5] == `t` {
						return .big_int_keyword
					}
				}
				`d` {
					if buf[1] == `e` && buf[2] == `l` && buf[3] == `e` && buf[4] == `t` && buf[5] == `e` {
						return .delete_keyword
					}
				}
				`e` {
					if buf[1] == `x` && buf[2] == `p` && buf[3] == `o` && buf[4] == `r` && buf[5] == `t` {
						return .export_keyword
					}
				}
				`g` {
					if buf[1] == `l` && buf[2] == `o` && buf[3] == `b` && buf[4] == `a` && buf[5] == `l` {
						return .global_keyword
					}
				}
				`i` {
					if buf[1] == `m` && buf[2] == `p` && buf[3] == `o` && buf[4] == `r` && buf[5] == `t` {
						return .import_keyword
					}
				}
				`m` {
					if buf[1] == `o` && buf[2] == `d` && buf[3] == `u` && buf[4] == `l` && buf[5] == `e` {
						return .module_keyword
					}
				}
				`n` {
					if buf[1] == `u` && buf[2] == `m` && buf[3] == `b` && buf[4] == `e` && buf[5] == `r` {
						return .number_keyword
					}
				}
				`o` {
					if buf[1] == `b` && buf[2] == `j` && buf[3] == `e` && buf[4] == `c` && buf[5] == `t` {
						return .object_keyword
					}
				}
				`p` {
					if buf[1] == `u` && buf[2] == `b` && buf[3] == `l` && buf[4] == `i` && buf[5] == `c` {
						return .public_keyword
					}
				}
				`r` {
					if buf[1] == `e` && buf[2] == `t` && buf[3] == `u` && buf[4] == `r` && buf[5] == `n` {
						return .return_keyword
					}
				}
				`s` {
					if buf[1] == `t` && buf[2] == `a` && buf[3] == `t` && buf[4] == `i` && buf[5] == `c` {
						return .static_keyword
					}
					if buf[1] == `t` && buf[2] == `r` && buf[3] == `i` && buf[4] == `n` && buf[5] == `g` {
						return .string_keyword
					}
					if buf[1] == `w` && buf[2] == `i` && buf[3] == `t` && buf[4] == `c` && buf[5] == `h` {
						return .switch_keyword
					}
					if buf[1] == `y` && buf[2] == `m` && buf[3] == `b` && buf[4] == `o` && buf[5] == `l` {
						return .symbol_keyword
					}
				}
				`t` {
					if buf[1] == `y` && buf[2] == `p` && buf[3] == `e` && buf[4] == `o` && buf[5] == `f` {
						return .type_of_keyword
					}
				}
				`u` {
					if buf[1] == `n` && buf[2] == `i` && buf[3] == `q` && buf[4] == `u` && buf[5] == `e` {
						return .unique_keyword
					}
				}
				else {}
			}
		}
		7 {
			match buf[0] {
				`a` {
					if buf[1] == `s` && buf[2] == `s` && buf[3] == `e` && buf[4] == `r` && buf[5] == `t` && buf[6] == `s` {
						return .asserts_keyword
					}
				}
				`b` {
					if buf[1] == `o` && buf[2] == `o` && buf[3] == `l` && buf[4] == `e` && buf[5] == `a` && buf[6] == `n` {
						return .boolean_keyword
					}
				}
				`d` {
					if buf[1] == `e` && buf[2] == `c` && buf[3] == `l` && buf[4] == `a` && buf[5] == `r` && buf[6] == `e` {
						return .declare_keyword
					}
					if buf[1] == `e` && buf[2] == `f` && buf[3] == `a` && buf[4] == `u` && buf[5] == `l` && buf[6] == `t` {
						return .default_keyword
					}
				}
				`e` {
					if buf[1] == `x` && buf[2] == `t` && buf[3] == `e` && buf[4] == `n` && buf[5] == `d` && buf[6] == `s` {
						return .extends_keyword
					}
				}
				`f` {
					if buf[1] == `i` && buf[2] == `n` && buf[3] == `a` && buf[4] == `l` && buf[5] == `l` && buf[6] == `y` {
						return .finally_keyword
					}
				}
				`p` {
					if buf[1] == `a` && buf[2] == `c` && buf[3] == `k` && buf[4] == `a` && buf[5] == `g` && buf[6] == `e` {
						return .package_keyword
					}
					if buf[1] == `r` && buf[2] == `i` && buf[3] == `v` && buf[4] == `a` && buf[5] == `t` && buf[6] == `e` {
						return .private_keyword
					}
				}
				`r` {
					if buf[1] == `e` && buf[2] == `q` && buf[3] == `u` && buf[4] == `i` && buf[5] == `r` && buf[6] == `e` {
						return .require_keyword
					}
				}
				`u` {
					if buf[1] == `n` && buf[2] == `k` && buf[3] == `n` && buf[4] == `o` && buf[5] == `w` && buf[6] == `n` {
						return .unknown_keyword
					}
				}
				else {}
			}
		}
		8 {
			match buf[0] {
				`a` {
					if buf[1] == `b` && buf[2] == `s` && buf[3] == `t` && buf[4] == `r` && buf[5] == `a` && buf[6] == `c` && buf[7] == `t` {
						return .abstract_keyword
					}
					if buf[1] == `c` && buf[2] == `c` && buf[3] == `e` && buf[4] == `s` && buf[5] == `s` && buf[6] == `o` && buf[7] == `r` {
						return .accessor_keyword
					}
				}
				`c` {
					if buf[1] == `o` && buf[2] == `n` && buf[3] == `t` && buf[4] == `i` && buf[5] == `n` && buf[6] == `u` && buf[7] == `e` {
						return .continue_keyword
					}
				}
				`d` {
					if buf[1] == `e` && buf[2] == `b` && buf[3] == `u` && buf[4] == `g` && buf[5] == `g` && buf[6] == `e` && buf[7] == `r` {
						return .debugger_keyword
					}
				}
				`f` {
					if buf[1] == `u` && buf[2] == `n` && buf[3] == `c` && buf[4] == `t` && buf[5] == `i` && buf[6] == `o` && buf[7] == `n` {
						return .function_keyword
					}
				}
				`o` {
					if buf[1] == `v` && buf[2] == `e` && buf[3] == `r` && buf[4] == `r` && buf[5] == `i` && buf[6] == `d` && buf[7] == `e` {
						return .override_keyword
					}
				}
				`r` {
					if buf[1] == `e` && buf[2] == `a` && buf[3] == `d` && buf[4] == `o` && buf[5] == `n` && buf[6] == `l` && buf[7] == `y` {
						return .readonly_keyword
					}
				}
				else {}
			}
		}
		9 {
			match buf[0] {
				`i` {
					if buf[1] == `m` && buf[2] == `m` && buf[3] == `e` && buf[4] == `d` && buf[5] == `i` && buf[6] == `a` && buf[7] == `t` && buf[8] == `e` {
						return .immediate_keyword
					}
					if buf[1] == `n` && buf[2] == `t` && buf[3] == `e` && buf[4] == `r` && buf[5] == `f` && buf[6] == `a` && buf[7] == `c` && buf[8] == `e` {
						return .interface_keyword
					}
					if buf[1] == `n` && buf[2] == `t` && buf[3] == `r` && buf[4] == `i` && buf[5] == `n` && buf[6] == `s` && buf[7] == `i` && buf[8] == `c` {
						return .intrinsic_keyword
					}
				}
				`n` {
					if buf[1] == `a` && buf[2] == `m` && buf[3] == `e` && buf[4] == `s` && buf[5] == `p` && buf[6] == `a` && buf[7] == `c` && buf[8] == `e` {
						return .namespace_keyword
					}
				}
				`p` {
					if buf[1] == `r` && buf[2] == `o` && buf[3] == `t` && buf[4] == `e` && buf[5] == `c` && buf[6] == `t` && buf[7] == `e` && buf[8] == `d` {
						return .protected_keyword
					}
				}
				`s` {
					if buf[1] == `a` && buf[2] == `t` && buf[3] == `i` && buf[4] == `s` && buf[5] == `f` && buf[6] == `i` && buf[7] == `e` && buf[8] == `s` {
						return .satisfies_keyword
					}
				}
				`u` {
					if buf[1] == `n` && buf[2] == `d` && buf[3] == `e` && buf[4] == `f` && buf[5] == `i` && buf[6] == `n` && buf[7] == `e` && buf[8] == `d` {
						return .undefined_keyword
					}
				}
				else {}
			}
		}
		10 {
			match buf[0] {
				`i` {
					if buf[1] == `m` && buf[2] == `p` && buf[3] == `l` && buf[4] == `e` && buf[5] == `m` && buf[6] == `e` && buf[7] == `n` && buf[8] == `t` && buf[9] == `s` {
						return .implements_keyword
					}
					if buf[1] == `n` && buf[2] == `s` && buf[3] == `t` && buf[4] == `a` && buf[5] == `n` && buf[6] == `c` && buf[7] == `e` && buf[8] == `o` && buf[9] == `f` {
						return .instance_of_keyword
					}
				}
				else {}
			}
		}
		11 {
			match buf[0] {
				`c` {
					if buf[1] == `o` && buf[2] == `n` && buf[3] == `s` && buf[4] == `t` && buf[5] == `r` && buf[6] == `u` && buf[7] == `c` && buf[8] == `t` && buf[9] == `o` && buf[10] == `r` {
						return .constructor_keyword
					}
				}
				else {}
			}
		}
		else {}
	}
	return .identifier
}

// Bitmask per starting ASCII letter ('a'..'y') of valid keyword lengths (bit len set => possible keyword).
pub const kw_len_mask_by_first = [
	u16((1 << 2) | (1 << 3) | (1 << 5) | (1 << 6) | (1 << 7) | (1 << 8)), // a
	u16((1 << 5) | (1 << 6) | (1 << 7)), // b
	u16((1 << 4) | (1 << 5) | (1 << 8) | (1 << 11)), // c
	u16((1 << 2) | (1 << 5) | (1 << 6) | (1 << 7) | (1 << 8)), // d
	u16((1 << 4) | (1 << 6) | (1 << 7)), // e
	u16((1 << 3) | (1 << 4) | (1 << 5) | (1 << 7) | (1 << 8)), // f
	u16((1 << 3) | (1 << 6)), // g
	u16(0), // h
	u16((1 << 2) | (1 << 5) | (1 << 6) | (1 << 9) | (1 << 10)), // i
	u16(0), // j
	u16(1 << 5), // k
	u16(1 << 3), // l
	u16(1 << 6), // m
	u16((1 << 3) | (1 << 4) | (1 << 5) | (1 << 6) | (1 << 9)), // n
	u16((1 << 2) | (1 << 3) | (1 << 6) | (1 << 8)), // o
	u16((1 << 6) | (1 << 7) | (1 << 9)), // p
	u16(0), // q
	u16((1 << 6) | (1 << 7) | (1 << 8)), // r
	u16((1 << 3) | (1 << 5) | (1 << 6) | (1 << 9)), // s
	u16((1 << 3) | (1 << 4) | (1 << 5) | (1 << 6)), // t
	u16((1 << 5) | (1 << 6) | (1 << 7) | (1 << 9)), // u
	u16((1 << 3) | (1 << 4)), // v
	u16((1 << 4) | (1 << 5)), // w
	u16(0), // x
	u16(1 << 5), // y
]!

// lookup_keyword_words resolves 2..11-byte TS7 keywords directly from LE-packed (lo, hi) registers.
@[noalloc; noinline]
pub fn lookup_keyword_words(lo u64, hi u64, len int) ast.SyntaxKind {
	match len {
		2 {
			match lo {
				0x0000000000007361 { return .as_keyword }
				0x0000000000006f64 { return .do_keyword }
				0x0000000000006669 { return .if_keyword }
				0x0000000000006e69 { return .in_keyword }
				0x0000000000007369 { return .is_keyword }
				0x000000000000666f { return .of_keyword }
				else {}
			}
		}
		3 {
			match lo {
				0x0000000000796e61 { return .any_keyword }
				0x0000000000726f66 { return .for_keyword }
				0x0000000000746567 { return .get_keyword }
				0x000000000074656c { return .let_keyword }
				0x000000000077656e { return .new_keyword }
				0x000000000074756f { return .out_keyword }
				0x0000000000746573 { return .set_keyword }
				0x0000000000797274 { return .try_keyword }
				0x0000000000726176 { return .var_keyword }
				else {}
			}
		}
		4 {
			match lo {
				0x0000000065736163 { return .case_keyword }
				0x0000000065736c65 { return .else_keyword }
				0x000000006d756e65 { return .enum_keyword }
				0x000000006d6f7266 { return .from_keyword }
				0x000000006c6c756e { return .null_keyword }
				0x0000000073696874 { return .this_keyword }
				0x0000000065757274 { return .true_keyword }
				0x0000000065707974 { return .type_keyword }
				0x0000000064696f76 { return .void_keyword }
				0x0000000068746977 { return .with_keyword }
				else {}
			}
		}
		5 {
			match lo {
				0x000000636e797361 { return .async_keyword }
				0x0000007469617761 { return .await_keyword }
				0x0000006b61657262 { return .break_keyword }
				0x0000006863746163 { return .catch_keyword }
				0x0000007373616c63 { return .class_keyword }
				0x00000074736e6f63 { return .const_keyword }
				0x0000007265666564 { return .defer_keyword }
				0x00000065736c6166 { return .false_keyword }
				0x0000007265666e69 { return .infer_keyword }
				0x000000666f79656b { return .key_of_keyword }
				0x000000726576656e { return .never_keyword }
				0x0000007265707573 { return .super_keyword }
				0x000000776f726874 { return .throw_keyword }
				0x000000676e697375 { return .using_keyword }
				0x000000656c696877 { return .while_keyword }
				0x000000646c656979 { return .yield_keyword }
				else {}
			}
		}
		6 {
			match lo {
				0x0000747265737361 { return .assert_keyword }
				0x0000746e69676962 { return .big_int_keyword }
				0x00006574656c6564 { return .delete_keyword }
				0x000074726f707865 { return .export_keyword }
				0x00006c61626f6c67 { return .global_keyword }
				0x000074726f706d69 { return .import_keyword }
				0x0000656c75646f6d { return .module_keyword }
				0x00007265626d756e { return .number_keyword }
				0x00007463656a626f { return .object_keyword }
				0x000063696c627570 { return .public_keyword }
				0x00006e7275746572 { return .return_keyword }
				0x0000636974617473 { return .static_keyword }
				0x0000676e69727473 { return .string_keyword }
				0x0000686374697773 { return .switch_keyword }
				0x00006c6f626d7973 { return .symbol_keyword }
				0x0000666f65707974 { return .type_of_keyword }
				0x0000657571696e75 { return .unique_keyword }
				else {}
			}
		}
		7 {
			match lo {
				0x0073747265737361 { return .asserts_keyword }
				0x006e61656c6f6f62 { return .boolean_keyword }
				0x006572616c636564 { return .declare_keyword }
				0x00746c7561666564 { return .default_keyword }
				0x0073646e65747865 { return .extends_keyword }
				0x00796c6c616e6966 { return .finally_keyword }
				0x006567616b636170 { return .package_keyword }
				0x0065746176697270 { return .private_keyword }
				0x0065726975716572 { return .require_keyword }
				0x006e776f6e6b6e75 { return .unknown_keyword }
				else {}
			}
		}
		8 {
			match lo {
				0x7463617274736261 { return .abstract_keyword }
				0x726f737365636361 { return .accessor_keyword }
				0x65756e69746e6f63 { return .continue_keyword }
				0x7265676775626564 { return .debugger_keyword }
				0x6e6f6974636e7566 { return .function_keyword }
				0x656469727265766f { return .override_keyword }
				0x796c6e6f64616572 { return .readonly_keyword }
				else {}
			}
		}
		9 {
			match lo {
				0x74616964656d6d69 {
					if hi == 0x65 { return .immediate_keyword }
				}
				0x6361667265746e69 {
					if hi == 0x65 { return .interface_keyword }
				}
				0x69736e6972746e69 {
					if hi == 0x63 { return .intrinsic_keyword }
				}
				0x63617073656d616e {
					if hi == 0x65 { return .namespace_keyword }
				}
				0x65746365746f7270 {
					if hi == 0x64 { return .protected_keyword }
				}
				0x6569667369746173 {
					if hi == 0x73 { return .satisfies_keyword }
				}
				0x656e696665646e75 {
					if hi == 0x64 { return .undefined_keyword }
				}
				else {}
			}
		}
		10 {
			if lo == 0x6e656d656c706d69 && hi == 0x7374 {
				return .implements_keyword
			}
			if lo == 0x65636e6174736e69 && hi == 0x666f {
				return .instance_of_keyword
			}
		}
		11 {
			if lo == 0x63757274736e6f63 && hi == 0x726f74 {
				return .constructor_keyword
			}
		}
		else {}
	}
	return .identifier
}

// lookup_keyword resolves s to its TS7 keyword SyntaxKind or `.identifier`.
@[inline]
pub fn lookup_keyword(s string) ast.SyntaxKind {
	if s == '' {
		return .identifier
	}
	return lookup_keyword_bytes(unsafe { s.str.vbytes(s.len) })
}

// is_identifier_text reports whether name is a valid ECMAScript/JSX identifier string.
pub fn is_identifier_text(name string, variant ast.LanguageVariant) bool {
	if name == '' {
		return false
	}
	cp0, sz0 := diag.decode_utf8_at(name, 0)
	if !is_identifier_start(cp0) {
		return false
	}
	mut i := sz0
	for i < name.len {
		cp, sz := diag.decode_utf8_at(name, i)
		if sz == 0 || !is_identifier_part(cp, variant) {
			return false
		}
		i += sz
	}
	return true
}

// skip_trivia skips whitespace and comments (and optional line breaks/conflict markers) using SWAR.
@[direct_array_access]
pub fn skip_trivia(text string, start_pos int) int {
	return skip_trivia_ex(text, start_pos, false, false, false)
}

// skip_trivia_ex advances start_pos past trivia with optional stops at line breaks or comments.
@[direct_array_access]
pub fn skip_trivia_ex(text string, start_pos int, stop_after_line_break bool, stop_at_comments bool, in_jsdoc bool) int {
	mut pos := start_pos
	n := text.len
	buf := unsafe { text.str.vbytes(text.len) }
	mut can_consume_star := false
	for pos < n {
		b := buf[pos]
		match b {
			` `, `\t` {
				pos = mem.skip_spaces_tabs_simd(buf, pos + 1, n)
				continue
			}
			`\v`, `\f` {
				pos++
				continue
			}
			`\r` {
				pos++
				if pos < n && buf[pos] == `\n` {
					pos++
				}
				if stop_after_line_break {
					return pos
				}
				can_consume_star = in_jsdoc
				continue
			}
			`\n` {
				pos++
				if stop_after_line_break {
					return pos
				}
				can_consume_star = in_jsdoc
				continue
			}
			`/` {
				if stop_at_comments || pos + 1 >= n {
					return pos
				}
				next := buf[pos + 1]
				if next == `/` {
					nl, _ := mem.find_newline_simd(buf, pos + 2)
					if nl < 0 {
						return n
					}
					// Check if 0xE2 was not U+2028/U+2029
					if buf[nl] == 0xe2 {
						mut k := nl
						for k < n {
							c := buf[k]
							if c == `\n` || c == `\r` {
								break
							}
							if c == 0xe2 && k + 2 < n && buf[k + 1] == 0x80 && (buf[k + 2] == 0xa8 || buf[k + 2] == 0xa9) {
								break
							}
							k++
						}
						pos = k
					} else {
						pos = nl
					}
					continue
				}
				if next == `*` {
					mut p := pos + 2
					for p < n {
						hit := mem.find_byte_simd(buf, p, `*`)
						if hit < 0 {
							return n
						}
						if hit + 1 < n && buf[hit + 1] == `/` {
							pos = hit + 2
							break
						}
						p = hit + 1
					}
					if p >= n {
						return n
					}
					continue
				}
				return pos
			}
			`*` {
				if can_consume_star {
					pos++
					can_consume_star = false
					continue
				}
				return pos
			}
			`#` {
				// Shebang trivia only at position 0
				if pos == 0 && pos + 1 < n && buf[pos + 1] == `!` {
					nl, _ := mem.find_newline_simd(buf, pos + 2)
					pos = if nl < 0 { n } else { nl }
					continue
				}
				return pos
			}
			else {
				if b < 0x80 {
					return pos
				}
				cp, sz := diag.decode_utf8_at(text, pos)
				if sz > 0 && is_whitespace_like(cp) {
					pos += sz
					if is_line_break(cp) && stop_after_line_break {
						return pos
					}
					continue
				}
				return pos
			}
		}
	}
	return pos
}
