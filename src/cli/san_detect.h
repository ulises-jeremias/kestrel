#ifndef KESTREL_SAN_DETECT_H
#define KESTREL_SAN_DETECT_H

#if defined(__SANITIZE_ADDRESS__)
#define KESTREL_IS_ASAN 1
#elif defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(leak_sanitizer)
#define KESTREL_IS_ASAN 1
#else
#define KESTREL_IS_ASAN 0
#endif
#else
#define KESTREL_IS_ASAN 0
#endif

static inline int kestrel_is_sanitizer_build(void) {
	return KESTREL_IS_ASAN;
}

#endif
