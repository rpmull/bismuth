#ifndef _MC_ZLIB_H
#define _MC_ZLIB_H
/* zlib on std.io.compression.deflate. The API and the values are zlib's.
 * Limits: deflate makes output only at Z_FINISH (other flush values give
 * Z_OK and keep the input); inflate decodes when it has the whole stream,
 * and data after the stream's end is an error; a gzFile opened for
 * writing writes its data at gzclose; zalloc, zfree and opaque are kept
 * but not used. The compressed bytes can differ from zlib's. */
#include <stddef.h>
#define ZLIB_VERSION "1.3.1"
#define ZLIB_VERNUM 0x1310
#define ZLIB_VER_MAJOR 1
#define ZLIB_VER_MINOR 3
#define ZLIB_VER_REVISION 1
typedef unsigned char Byte;
typedef Byte Bytef;
typedef unsigned int uInt;
typedef unsigned long uLong;
typedef uInt uIntf;
typedef uLong uLongf;
typedef char charf;
typedef int intf;
typedef void *voidpf;
typedef void *voidp;
typedef const void *voidpc;
typedef unsigned long z_size_t;
typedef long z_off_t;
typedef long z_off64_t;
typedef voidpf (*alloc_func)(voidpf opaque, uInt items, uInt size);
typedef void (*free_func)(voidpf opaque, voidpf address);
typedef struct z_stream_s {
    const Bytef *next_in;
    uInt avail_in;
    uLong total_in;
    Bytef *next_out;
    uInt avail_out;
    uLong total_out;
    const char *msg;
    void *state;
    void *zalloc;
    void *zfree;
    void *opaque;
    int data_type;
    uLong adler;
    uLong reserved;
} z_stream;
typedef z_stream *z_streamp;
typedef struct gzFile_s *gzFile;
#define Z_NO_FLUSH 0
#define Z_PARTIAL_FLUSH 1
#define Z_SYNC_FLUSH 2
#define Z_FULL_FLUSH 3
#define Z_FINISH 4
#define Z_BLOCK 5
#define Z_TREES 6
#define Z_OK 0
#define Z_STREAM_END 1
#define Z_NEED_DICT 2
#define Z_ERRNO (-1)
#define Z_STREAM_ERROR (-2)
#define Z_DATA_ERROR (-3)
#define Z_MEM_ERROR (-4)
#define Z_BUF_ERROR (-5)
#define Z_VERSION_ERROR (-6)
#define Z_NO_COMPRESSION 0
#define Z_BEST_SPEED 1
#define Z_BEST_COMPRESSION 9
#define Z_DEFAULT_COMPRESSION (-1)
#define Z_FILTERED 1
#define Z_HUFFMAN_ONLY 2
#define Z_RLE 3
#define Z_FIXED 4
#define Z_DEFAULT_STRATEGY 0
#define Z_BINARY 0
#define Z_TEXT 1
#define Z_ASCII Z_TEXT
#define Z_UNKNOWN 2
#define Z_DEFLATED 8
#define Z_NULL 0
#define MAX_WBITS 15
#define MAX_MEM_LEVEL 9
#define DEF_MEM_LEVEL 8

int deflateInit2(z_streamp strm, int level, int method, int windowBits, int memLevel, int strategy);
int deflate(z_streamp strm, int flush);
int deflateEnd(z_streamp strm);
int deflateReset(z_streamp strm);
int inflateInit2(z_streamp strm, int windowBits);
int inflate(z_streamp strm, int flush);
int inflateEnd(z_streamp strm);
int inflateReset(z_streamp strm);
int compress2(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen, int level);
int uncompress(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen);
uLong crc32(uLong crc, const Bytef *buf, uInt len);
uLong crc32_z(uLong crc, const Bytef *buf, z_size_t len);
uLong adler32(uLong adler, const Bytef *buf, uInt len);
uLong adler32_z(uLong adler, const Bytef *buf, z_size_t len);
gzFile gzopen(const char *path, const char *mode);
gzFile gzdopen(int fd, const char *mode);
int gzwrite(gzFile file, const void *buf, unsigned len);
int gzputs(gzFile file, const char *s);
int gzputc(gzFile file, int c);
int gzread(gzFile file, void *buf, unsigned len);
int gzgetc(gzFile file);
char *gzgets(gzFile file, char *buf, int len);
int gzeof(gzFile file);
int gzflush(gzFile file, int flush);
int gzclose(gzFile file);
const char *gzerror(gzFile file, int *errnum);

#define deflateInit(strm, level) deflateInit2((strm), (level), Z_DEFLATED, MAX_WBITS, DEF_MEM_LEVEL, Z_DEFAULT_STRATEGY)
#define inflateInit(strm) inflateInit2((strm), MAX_WBITS)

static inline const char *zlibVersion(void) { return ZLIB_VERSION; }
static inline uLong zlibCompileFlags(void) { return 0; }
/* The bound covers std's compressor: stored blocks are 5 bytes per 16 KiB,
 * plus a zlib or gzip header and trailer. */
static inline uLong compressBound(uLong n) { return n + (n >> 12) + (n >> 14) + (n >> 25) + 13 + 18; }
static inline uLong deflateBound(z_streamp strm, uLong n) { (void)strm; return compressBound(n); }
static inline int compress(Bytef *dest, uLongf *destLen, const Bytef *source, uLong sourceLen)
{
    return compress2(dest, destLen, source, sourceLen, Z_DEFAULT_COMPRESSION);
}
static inline int gzclose_r(gzFile file) { return gzclose(file); }
static inline int gzclose_w(gzFile file) { return gzclose(file); }
static inline int gzbuffer(gzFile file, unsigned size) { (void)file; (void)size; return 0; }
static inline int gzsetparams(gzFile file, int level, int strategy) { (void)file; (void)level; (void)strategy; return Z_OK; }
static inline const char *zError(int err)
{
    switch (err) {
    case Z_OK: return "";
    case Z_STREAM_END: return "stream end";
    case Z_NEED_DICT: return "need dictionary";
    case Z_ERRNO: return "file error";
    case Z_STREAM_ERROR: return "stream error";
    case Z_DATA_ERROR: return "data error";
    case Z_MEM_ERROR: return "insufficient memory";
    case Z_BUF_ERROR: return "buffer error";
    case Z_VERSION_ERROR: return "incompatible version";
    }
    return "";
}
#endif
