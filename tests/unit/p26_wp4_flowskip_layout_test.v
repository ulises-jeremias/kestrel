module main

import src.checker

struct P26Wp4AlignProbe {
	tag u8
	e   checker.FlowSkipEntry
}

fn test_p26_wp4_flow_skip_entry_layout() {
	assert sizeof(checker.FlowSkipEntry) == 24
	// sizeof(u8 + FlowSkipEntry) == 32 confirms alignof(FlowSkipEntry) == 8 and zero internal padding.
	assert sizeof(P26Wp4AlignProbe) == 32
	assert __offsetof(P26Wp4AlignProbe, e) == 8
	assert __offsetof(checker.FlowSkipEntry, reach_bloom) == 0
	assert __offsetof(checker.FlowSkipEntry, reach_opaque) == 8
	assert __offsetof(checker.FlowSkipEntry, node_opaque) == 9
	assert __offsetof(checker.FlowSkipEntry, pad) == 10
	assert __offsetof(checker.FlowSkipEntry, start_jump) == 12
	assert __offsetof(checker.FlowSkipEntry, node_bloom) == 16

	// Verify stride in contiguous array and absence of field overlap.
	mut arr := [
		checker.FlowSkipEntry{
			reach_bloom:  0x0123456789abcdef
			reach_opaque: 0xaa
			node_opaque:  0x55
			pad:          0xbeef
			start_jump:   0xdeadcafe
			node_bloom:   0xfedcba9876543210
		},
		checker.FlowSkipEntry{},
	]
	stride := unsafe { u64(&arr[1]) - u64(&arr[0]) }
	assert stride == 24
	assert arr[0].reach_bloom == 0x0123456789abcdef
	assert arr[0].reach_opaque == 0xaa
	assert arr[0].node_opaque == 0x55
	assert arr[0].pad == 0xbeef
	assert arr[0].start_jump == 0xdeadcafe
	assert arr[0].node_bloom == 0xfedcba9876543210
	assert arr[1].reach_bloom == 0
	assert arr[1].reach_opaque == 0
	assert arr[1].node_opaque == 0
	assert arr[1].pad == 0
	assert arr[1].start_jump == 0
	assert arr[1].node_bloom == 0
}
