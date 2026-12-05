//
//  RYZipExtract.h — 纯 native ZIP 解压（zlib，不依赖 /usr/bin/unzip）
//
#import <Foundation/Foundation.h>

@interface RYZipExtract : NSObject
// 解压 zipData 到 destDir。成功返回 YES，失败返回 NO 并填 errorOut。
+ (BOOL)unzipData:(NSData *)zipData toDirectory:(NSString *)destDir error:(NSString **)errorOut;
@end
