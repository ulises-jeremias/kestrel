module emit

const xxh_prime32_1 = u64(0x9E3779B1)
const xxh_prime32_2 = u64(0x85EBCA77)
const xxh_prime32_3 = u64(0xC2B2AE3D)

const xxh_prime64_1 = u64(0x9E3779B185EBCA87)
const xxh_prime64_2 = u64(0xC2B2AE3D27D4EB4F)
const xxh_prime64_3 = u64(0x165667B19E3779F9)
const xxh_prime64_4 = u64(0x85EBCA77C2B2AE63)
const xxh_prime64_5 = u64(0x27D4EB2F165667C5)

const xxh_prime_mx1 = u64(0x165667919E3779F9)
const xxh_prime_mx2 = u64(0x9FB21C651E98DF25)

const xxh3_secret_size_min = 136
const xxh3_midsize_max = 240
const xxh3_midsize_startoffset = 3
const xxh3_midsize_lastoffset = 17
const xxh3_stripe_len = 64
const xxh3_secret_consume_rate = 8
const xxh3_secret_lastacc_start = 7
const xxh3_secret_mergeaccs_start = 11

const xxh3_k_secret = [
	u8(0xb8),
	0xfe,
	0x6c,
	0x39,
	0x23,
	0xa4,
	0x4b,
	0xbe,
	0x7c,
	0x01,
	0x81,
	0x2c,
	0xf7,
	0x21,
	0xad,
	0x1c,
	0xde,
	0xd4,
	0x6d,
	0xe9,
	0x83,
	0x90,
	0x97,
	0xdb,
	0x72,
	0x40,
	0xa4,
	0xa4,
	0xb7,
	0xb3,
	0x67,
	0x1f,
	0xcb,
	0x79,
	0xe6,
	0x4e,
	0xcc,
	0xc0,
	0xe5,
	0x78,
	0x82,
	0x5a,
	0xd0,
	0x7d,
	0xcc,
	0xff,
	0x72,
	0x21,
	0xb8,
	0x08,
	0x46,
	0x74,
	0xf7,
	0x43,
	0x24,
	0x8e,
	0xe0,
	0x35,
	0x90,
	0xe6,
	0x81,
	0x3a,
	0x26,
	0x4c,
	0x3c,
	0x28,
	0x52,
	0xbb,
	0x91,
	0xc3,
	0x00,
	0xcb,
	0x88,
	0xd0,
	0x65,
	0x8b,
	0x1b,
	0x53,
	0x2e,
	0xa3,
	0x71,
	0x64,
	0x48,
	0x97,
	0xa2,
	0x0d,
	0xf9,
	0x4e,
	0x38,
	0x19,
	0xef,
	0x46,
	0xa9,
	0xde,
	0xac,
	0xd8,
	0xa8,
	0xfa,
	0x76,
	0x3f,
	0xe3,
	0x9c,
	0x34,
	0x3f,
	0xf9,
	0xdc,
	0xbb,
	0xc7,
	0xc7,
	0x0b,
	0x4f,
	0x1d,
	0x8a,
	0x51,
	0xe0,
	0x4b,
	0xcd,
	0xb4,
	0x59,
	0x31,
	0xc8,
	0x9f,
	0x7e,
	0xc9,
	0xd9,
	0x78,
	0x73,
	0x64,
	0xea,
	0xc5,
	0xac,
	0x83,
	0x34,
	0xd3,
	0xeb,
	0xc3,
	0xc5,
	0x81,
	0xa0,
	0xff,
	0xfa,
	0x13,
	0x63,
	0xeb,
	0x17,
	0x0d,
	0xdd,
	0x51,
	0xb7,
	0xf0,
	0xda,
	0x49,
	0xd3,
	0x16,
	0x55,
	0x26,
	0x29,
	0xd4,
	0x68,
	0x9e,
	0x2b,
	0x16,
	0xbe,
	0x58,
	0x7d,
	0x47,
	0xa1,
	0xfc,
	0x8f,
	0xf8,
	0xb8,
	0xd1,
	0x7a,
	0xd0,
	0x31,
	0xce,
	0x45,
	0xcb,
	0x3a,
	0x8f,
	0x95,
	0x16,
	0x04,
	0x28,
	0xaf,
	0xd7,
	0xfb,
	0xca,
	0xbb,
	0x4b,
	0x40,
	0x7e,
]!

@[direct_array_access; inline]
fn xxh_read_le32(b string, off int) u32 {
	return u32(b[off]) | (u32(b[off + 1]) << 8) | (u32(b[off + 2]) << 16) | (u32(b[off + 3]) << 24)
}

@[direct_array_access; inline]
fn xxh_read_le64(b string, off int) u64 {
	return u64(b[off]) | (u64(b[off + 1]) << 8) | (u64(b[off + 2]) << 16) | (u64(b[off + 3]) << 24) |
		(u64(b[off + 4]) << 32) | (u64(b[off + 5]) << 40) | (u64(b[off + 6]) << 48) | (u64(b[off + 7]) << 56)
}

@[direct_array_access; inline]
fn xxh_read_secret_le32(off int) u32 {
	return u32(xxh3_k_secret[off]) | (u32(xxh3_k_secret[off + 1]) << 8) | (u32(xxh3_k_secret[off + 2]) << 16) |
		(u32(xxh3_k_secret[off + 3]) << 24)
}

@[direct_array_access; inline]
fn xxh_read_secret_le64(off int) u64 {
	return u64(xxh3_k_secret[off]) | (u64(xxh3_k_secret[off + 1]) << 8) | (u64(xxh3_k_secret[off + 2]) << 16) |
		(u64(xxh3_k_secret[off + 3]) << 24) | (u64(xxh3_k_secret[off + 4]) << 32) | (u64(xxh3_k_secret[off + 5]) << 40) |
		(u64(xxh3_k_secret[off + 6]) << 48) | (u64(xxh3_k_secret[off + 7]) << 56)
}

@[inline]
fn xxh_swap32(v u32) u32 {
	return ((v & 0x000000FF) << 24) | ((v & 0x0000FF00) << 8) | ((v & 0x00FF0000) >> 8) |
		((v & 0xFF000000) >> 24)
}

@[inline]
fn xxh_swap64(v u64) u64 {
	return ((v & 0x00000000000000FF) << 56) | ((v & 0x000000000000FF00) << 40) |
		((v & 0x0000000000FF0000) << 24) | ((v & 0x00000000FF000000) << 8) |
		((v & 0x000000FF00000000) >> 8) | ((v & 0x0000FF0000000000) >> 24) |
		((v & 0x00FF000000000000) >> 40) | ((v & 0xFF00000000000000) >> 56)
}

@[inline]
fn xxh_rotl32(v u32, r int) u32 {
	return (v << r) | (v >> (32 - r))
}

@[inline]
fn xxh_mult64to128(lhs u64, rhs u64) (u64, u64) {
	lhs_lo := lhs & 0xFFFFFFFF
	lhs_hi := lhs >> 32
	rhs_lo := rhs & 0xFFFFFFFF
	rhs_hi := rhs >> 32
	lo_lo := lhs_lo * rhs_lo
	hi_lo := lhs_hi * rhs_lo
	lo_hi := lhs_lo * rhs_hi
	hi_hi := lhs_hi * rhs_hi
	cross := (lo_lo >> 32) + (hi_lo & 0xFFFFFFFF) + lo_hi
	upper := (hi_lo >> 32) + (cross >> 32) + hi_hi
	lower := (cross << 32) | (lo_lo & 0xFFFFFFFF)
	return lower, upper
}

@[inline]
fn xxh3_mul128_fold64(lhs u64, rhs u64) u64 {
	lo, hi := xxh_mult64to128(lhs, rhs)
	return lo ^ hi
}

@[inline]
fn xxh64_avalanche(h u64) u64 {
	mut hash := h
	hash ^= hash >> 33
	hash *= xxh_prime64_2
	hash ^= hash >> 29
	hash *= xxh_prime64_3
	hash ^= hash >> 32
	return hash
}

@[inline]
fn xxh3_avalanche(h u64) u64 {
	mut h64 := h ^ (h >> 37)
	h64 *= xxh_prime_mx1
	h64 ^= h64 >> 32
	return h64
}

@[inline]
fn xxh3_mix16b(input string, in_off int, sec_off int, seed u64) u64 {
	input_lo := xxh_read_le64(input, in_off)
	input_hi := xxh_read_le64(input, in_off + 8)
	return xxh3_mul128_fold64(input_lo ^ (xxh_read_secret_le64(sec_off) + seed),
		input_hi ^ (xxh_read_secret_le64(sec_off + 8) - seed))
}

@[inline]
fn xxh128_mix32b(lo_in u64, hi_in u64, input string, off1 int, off2 int, sec_off int, seed u64) (u64, u64) {
	mut lo := lo_in
	mut hi := hi_in
	lo += xxh3_mix16b(input, off1, sec_off, seed)
	lo ^= xxh_read_le64(input, off2) + xxh_read_le64(input, off2 + 8)
	hi += xxh3_mix16b(input, off2, sec_off + 16, seed)
	hi ^= xxh_read_le64(input, off1) + xxh_read_le64(input, off1 + 8)
	return lo, hi
}

fn xxh3_len_1to3_128b(input string) (u64, u64) {
	len := input.len
	c1 := u32(input[0])
	c2 := u32(input[len >> 1])
	c3 := u32(input[len - 1])
	combinedl := (c1 << 16) | (c2 << 24) | c3 | (u32(len) << 8)
	combinedh := xxh_rotl32(xxh_swap32(combinedl), 13)
	bitflipl := u64(xxh_read_secret_le32(0) ^ xxh_read_secret_le32(4))
	bitfliph := u64(xxh_read_secret_le32(8) ^ xxh_read_secret_le32(12))
	lo := xxh64_avalanche(u64(combinedl) ^ bitflipl)
	hi := xxh64_avalanche(u64(combinedh) ^ bitfliph)
	return lo, hi
}

fn xxh3_len_4to8_128b(input string) (u64, u64) {
	len := u64(input.len)
	input_lo := u64(xxh_read_le32(input, 0))
	input_hi := u64(xxh_read_le32(input, input.len - 4))
	input_64 := input_lo + (input_hi << 32)
	bitflip := xxh_read_secret_le64(16) ^ xxh_read_secret_le64(24)
	keyed := input_64 ^ bitflip
	mut m_lo, mut m_hi := xxh_mult64to128(keyed, xxh_prime64_1 + (len << 2))
	m_hi += m_lo << 1
	m_lo ^= m_hi >> 3
	m_lo ^= m_lo >> 35
	m_lo *= xxh_prime_mx2
	m_lo ^= m_lo >> 28
	m_hi = xxh3_avalanche(m_hi)
	return m_lo, m_hi
}

fn xxh3_len_9to16_128b(input string) (u64, u64) {
	len := u64(input.len)
	bitflipl := xxh_read_secret_le64(32) ^ xxh_read_secret_le64(40)
	bitfliph := xxh_read_secret_le64(48) ^ xxh_read_secret_le64(56)
	input_lo := xxh_read_le64(input, 0)
	mut input_hi := xxh_read_le64(input, input.len - 8)
	mut m_lo, mut m_hi := xxh_mult64to128(input_lo ^ input_hi ^ bitflipl, xxh_prime64_1)
	m_lo += (len - 1) << 54
	input_hi ^= bitfliph
	m_hi += input_hi + (u64(u32(input_hi)) * (xxh_prime32_2 - 1))
	m_lo ^= xxh_swap64(m_hi)
	mut h_lo, mut h_hi := xxh_mult64to128(m_lo, xxh_prime64_2)
	h_hi += m_hi * xxh_prime64_2
	return xxh3_avalanche(h_lo), xxh3_avalanche(h_hi)
}

fn xxh3_len_17to128_128b(input string) (u64, u64) {
	len := input.len
	mut acc_lo := u64(len) * xxh_prime64_1
	mut acc_hi := u64(0)
	if len > 32 {
		if len > 64 {
			if len > 96 {
				acc_lo, acc_hi = xxh128_mix32b(acc_lo, acc_hi, input, 48, len - 64, 96, 0)
			}
			acc_lo, acc_hi = xxh128_mix32b(acc_lo, acc_hi, input, 32, len - 48, 64, 0)
		}
		acc_lo, acc_hi = xxh128_mix32b(acc_lo, acc_hi, input, 16, len - 32, 32, 0)
	}
	acc_lo, acc_hi = xxh128_mix32b(acc_lo, acc_hi, input, 0, len - 16, 0, 0)
	h_lo := xxh3_avalanche(acc_lo + acc_hi)
	h_hi := u64(0) - xxh3_avalanche((acc_lo * xxh_prime64_1) + (acc_hi * xxh_prime64_4) + (u64(len) * xxh_prime64_2))
	return h_lo, h_hi
}

fn xxh3_len_129to240_128b(input string) (u64, u64) {
	len := input.len
	mut acc_lo := u64(len) * xxh_prime64_1
	mut acc_hi := u64(0)
	for i := 32; i < 160; i += 32 {
		acc_lo, acc_hi = xxh128_mix32b(acc_lo, acc_hi, input, i - 32, i - 16, i - 32, 0)
	}
	acc_lo = xxh3_avalanche(acc_lo)
	acc_hi = xxh3_avalanche(acc_hi)
	for i := 160; i <= len; i += 32 {
		acc_lo, acc_hi = xxh128_mix32b(acc_lo, acc_hi, input, i - 32, i - 16, xxh3_midsize_startoffset + i - 160, 0)
	}
	acc_lo, acc_hi = xxh128_mix32b(acc_lo, acc_hi, input, len - 16, len - 32, xxh3_secret_size_min - xxh3_midsize_lastoffset - 16, 0)
	h_lo := xxh3_avalanche(acc_lo + acc_hi)
	h_hi := u64(0) - xxh3_avalanche((acc_lo * xxh_prime64_1) + (acc_hi * xxh_prime64_4) + (u64(len) * xxh_prime64_2))
	return h_lo, h_hi
}

@[direct_array_access; inline]
fn xxh3_accumulate_512(mut acc []u64, input string, in_off int, sec_off int) {
	for lane in 0 .. 8 {
		data_val := xxh_read_le64(input, in_off + lane * 8)
		data_key := data_val ^ xxh_read_secret_le64(sec_off + lane * 8)
		acc[lane ^ 1] += data_val
		acc[lane] += (data_key & 0xFFFFFFFF) * (data_key >> 32)
	}
}

@[direct_array_access; inline]
fn xxh3_scramble_acc(mut acc []u64, sec_off int) {
	for lane in 0 .. 8 {
		key64 := xxh_read_secret_le64(sec_off + lane * 8)
		mut acc64 := acc[lane]
		acc64 ^= acc64 >> 47
		acc64 ^= key64
		acc64 *= xxh_prime32_1
		acc[lane] = acc64
	}
}

@[direct_array_access]
fn xxh3_accumulate(mut acc []u64, input string, in_off int, nb_stripes int) {
	for n in 0 .. nb_stripes {
		xxh3_accumulate_512(mut acc, input, in_off + n * xxh3_stripe_len, n * xxh3_secret_consume_rate)
	}
}

@[direct_array_access]
fn xxh3_merge_accs(acc []u64, sec_off int, start u64) u64 {
	mut result64 := start
	for i in 0 .. 4 {
		result64 += xxh3_mul128_fold64(acc[2 * i] ^ xxh_read_secret_le64(sec_off + 16 * i),
			acc[2 * i + 1] ^ xxh_read_secret_le64(sec_off + 16 * i + 8))
	}
	return xxh3_avalanche(result64)
}

fn xxh3_hash_long_128b(input string) (u64, u64) {
	mut acc := [
		xxh_prime32_3,
		xxh_prime64_1,
		xxh_prime64_2,
		xxh_prime64_3,
		xxh_prime64_4,
		xxh_prime32_2,
		xxh_prime64_5,
		xxh_prime32_1,
	]
	secret_size := xxh3_k_secret.len
	nb_stripes_per_block := (secret_size - xxh3_stripe_len) / xxh3_secret_consume_rate
	block_len := xxh3_stripe_len * nb_stripes_per_block
	len := input.len
	nb_blocks := (len - 1) / block_len

	for n in 0 .. nb_blocks {
		xxh3_accumulate(mut acc, input, n * block_len, nb_stripes_per_block)
		xxh3_scramble_acc(mut acc, secret_size - xxh3_stripe_len)
	}

	nb_stripes := ((len - 1) - (block_len * nb_blocks)) / xxh3_stripe_len
	xxh3_accumulate(mut acc, input, nb_blocks * block_len, nb_stripes)
	xxh3_accumulate_512(mut acc, input, len - xxh3_stripe_len, secret_size - xxh3_stripe_len - xxh3_secret_lastacc_start)

	h_lo := xxh3_merge_accs(acc, xxh3_secret_mergeaccs_start, u64(len) * xxh_prime64_1)
	h_hi := xxh3_merge_accs(acc, secret_size - xxh3_stripe_len - xxh3_secret_mergeaccs_start,
		~(u64(len) * xxh_prime64_2))
	return h_lo, h_hi
}

// xxh3_128bits implements the emit xxh3 128bits operation.
pub fn xxh3_128bits(input string) (u64, u64) {
	len := input.len
	if len <= 16 {
		if len > 8 {
			return xxh3_len_9to16_128b(input)
		}
		if len >= 4 {
			return xxh3_len_4to8_128b(input)
		}
		if len > 0 {
			return xxh3_len_1to3_128b(input)
		}
		bitflipl := xxh_read_secret_le64(64) ^ xxh_read_secret_le64(72)
		bitfliph := xxh_read_secret_le64(80) ^ xxh_read_secret_le64(88)
		return xxh64_avalanche(bitflipl), xxh64_avalanche(bitfliph)
	}
	if len <= 128 {
		return xxh3_len_17to128_128b(input)
	}
	if len <= xxh3_midsize_max {
		return xxh3_len_129to240_128b(input)
	}
	return xxh3_hash_long_128b(input)
}

// xxh3_128_hex implements the emit xxh3 128 hex operation.
pub fn xxh3_128_hex(content string) string {
	lo, hi := xxh3_128bits(content)
	hex_chars := '0123456789abcdef'
	mut out := []u8{len: 32}
	for i in 0 .. 8 {
		b := u8((hi >> (56 - i * 8)) & 0xFF)
		out[i * 2] = hex_chars[b >> 4]
		out[i * 2 + 1] = hex_chars[b & 0x0F]
	}
	for i in 0 .. 8 {
		b := u8((lo >> (56 - i * 8)) & 0xFF)
		out[16 + i * 2] = hex_chars[b >> 4]
		out[16 + i * 2 + 1] = hex_chars[b & 0x0F]
	}
	return out.bytestr()
}
