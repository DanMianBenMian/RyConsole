//
//  RYMetaRuntime.h — 运行时元原语（dyld / ObjC 运行时 / JIT / 编码加密 / 系统信息 / 半自动化）
//
#import <Foundation/Foundation.h>
@class JSContext;

void RYInstallMetaRuntime(JSContext *ctx);
NSDictionary<NSString *, NSNumber *> *RYRuntimeRiskMap(void);
NSDictionary<NSString *, NSString *> *RYRuntimeDomainMap(void);
