#ifndef KESTREL_JE_CONF_H
#define KESTREL_JE_CONF_H

#if defined(__linux__) && (defined(__GNUC__) || defined(__clang__) || defined(__TINYC__))
__attribute__((visibility("default"), used)) const char *malloc_conf =
	"narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15";
__attribute__((visibility("default"), used)) const char *je_malloc_conf =
	"narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15";
#endif

#endif
