//
//  RYZipExtract.m — 纯 native ZIP 解压（zlib deflate）
//  不依赖外部 unzip 命令（iOS 没有 /usr/bin/unzip，posix_spawn 必失败）。
//  支持 store(0) / deflate(8)，目录条目，ZIP64 不管（资源包很小）。
//
#import "RYZipExtract.h"
#import <zlib.h>

// 从 data 的小端读无符号整数（通用）
static uint32_t ryLe32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24);
}
static uint16_t ryLe16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1]<<8); }

@implementation RYZipExtract

+ (BOOL)unzipData:(NSData *)zipData toDirectory:(NSString *)destDir error:(NSString **)errorOut {
    const uint8_t *buf = zipData.bytes;
    NSUInteger len = zipData.length;
    if (len < 22) { if (errorOut) *errorOut = @"zip 太小"; return NO; }

    // 1. 从尾部找 EOCD (0x06054b50)
    NSInteger eocd = -1;
    for (NSInteger i = (NSInteger)len - 22; i >= 0 && i >= (NSInteger)len - 65557; i--) {
        if (buf[i] == 0x50 && buf[i+1] == 0x4b && buf[i+2] == 0x05 && buf[i+3] == 0x06) { eocd = i; break; }
    }
    if (eocd < 0) { if (errorOut) *errorOut = @"找不到 EOCD"; return NO; }

    uint16_t entries = ryLe16(buf + eocd + 10);
    uint32_t cdOffset = ryLe32(buf + eocd + 16);
    if ((NSUInteger)cdOffset + 4 > len) { if (errorOut) *errorOut = @"central directory 偏移越界"; return NO; }

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:nil];

    const uint8_t *p = buf + cdOffset;
    for (uint16_t idx = 0; idx < entries; idx++) {
        if (p + 46 > buf + len) break;
        if (!(p[0]==0x50 && p[1]==0x4b && p[2]==0x01 && p[3]==0x02)) { if(errorOut)*errorOut=@"central header 损坏"; return NO; }

        uint16_t method   = ryLe16(p + 10);
        uint32_t compSize = ryLe32(p + 20);
        uint32_t uncompSize = ryLe32(p + 24);
        uint16_t nameLen  = ryLe16(p + 28);
        uint16_t extraLen = ryLe16(p + 30);
        uint16_t commentLen = ryLe16(p + 32);
        uint32_t localOff = ryLe32(p + 42);

        NSData *nameData = [NSData dataWithBytes:p + 46 length:nameLen];
        NSString *name = [[NSString alloc] initWithData:nameData encoding:NSUTF8StringEncoding];
        if (!name.length) { p += 46 + nameLen + extraLen + commentLen; continue; }

        // 安全：拒绝路径穿越
        if ([name hasPrefix:@"/"] || [name rangeOfString:@".."].location != NSNotFound) {
            p += 46 + nameLen + extraLen + commentLen; continue;
        }

        NSString *full = [destDir stringByAppendingPathComponent:name];
        BOOL isDir = [name hasSuffix:@"/"];
        if (isDir) {
            [fm createDirectoryAtPath:full withIntermediateDirectories:YES attributes:nil error:nil];
            p += 46 + nameLen + extraLen + commentLen; continue;
        }
        [fm createDirectoryAtPath:[full stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];

        // 2. 读 local header 拿真正的数据起点
        const uint8_t *lh = buf + localOff;
        if (lh + 30 > buf + len) { if(errorOut)*errorOut=@"local header 越界"; return NO; }
        uint16_t lhNameLen = ryLe16(lh + 26);
        uint16_t lhExtraLen = ryLe16(lh + 28);
        const uint8_t *dataPtr = lh + 30 + lhNameLen + lhExtraLen;
        if (dataPtr + compSize > buf + len) { if(errorOut)*errorOut=@"压缩数据越界"; return NO; }

        NSMutableData *out = [NSMutableData dataWithLength:uncompSize];
        if (method == 0) {
            memcpy([out mutableBytes], dataPtr, MIN(compSize, uncompSize));
        } else if (method == 8) {
            z_stream strm; memset(&strm, 0, sizeof(strm));
            if (inflateInit2(&strm, -MAX_WBITS) != Z_OK) { if(errorOut)*errorOut=@"inflateInit 失败"; return NO; }
            strm.next_in = (Bytef *)dataPtr;
            strm.avail_in = (uInt)compSize;
            strm.next_out = [out mutableBytes];
            strm.avail_out = (uInt)uncompSize;
            int r = inflate(&strm, Z_FINISH);
            inflateEnd(&strm);
            if (r != Z_STREAM_END && r != Z_OK) { if(errorOut)*errorOut=[NSString stringWithFormat:@"inflate 失败 r=%d", r]; return NO; }
        } else {
            if(errorOut)*errorOut=[NSString stringWithFormat:@"不支持的压缩方法 %d", method]; return NO;
        }
        if (![out writeToFile:full atomically:YES]) { if(errorOut)*errorOut=[NSString stringWithFormat:@"写入失败 %@", name]; return NO; }

        p += 46 + nameLen + extraLen + commentLen;
    }
    return YES;
}
@end
