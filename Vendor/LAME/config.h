/* iOS configuration for the portable LAME encoder. Decoder and x86 assembly are disabled. */
#define STDC_HEADERS 1
#define HAVE_STDINT_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_MEMCPY 1
#define HAVE_STRCHR 1
#define SIZEOF_SHORT 2
#define SIZEOF_INT 4
#ifdef __LP64__
#define SIZEOF_LONG 8
#else
#define SIZEOF_LONG 4
#endif
#define SIZEOF_LONG_LONG 8
#define SIZEOF_FLOAT 4
#define SIZEOF_DOUBLE 8
#define SIZEOF_UNSIGNED_SHORT SIZEOF_SHORT
#define SIZEOF_UNSIGNED_INT SIZEOF_INT
#define SIZEOF_UNSIGNED_LONG SIZEOF_LONG
#define SIZEOF_UNSIGNED_LONG_LONG SIZEOF_LONG_LONG
/* LAME configure 生成的 config.h 原本带这个类型 */
#define ieee754_float32_t float
