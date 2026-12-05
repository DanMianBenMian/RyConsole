//
//  RYMetaPrimitives.h — RyConsole 元原语（系统级：POSIX / 跨进程 / 信号 / 网络 / 时间）
//
//  设计：compiled in main，不走 dylib（iOS library validation 硬限制）。
//  所有函数返回 Objective-C 对象（NSDictionary/NSNumber/NSString/NSArray），
//  由 RYInstallMetaPrimitives(ctx) 统一注册到 JSContext，自动进 __ry_gate 放行系统。
//
#import <Foundation/Foundation.h>
@class JSContext;

// 把全部系统级元原语注册到 ctx
void RYInstallMetaPrimitives(JSContext *ctx);

// 风险分级表（供 RYPermLog 登记）：name -> RYPermRisk number
NSDictionary<NSString *, NSNumber *> *RYMetaRiskMap(void);
// 能力域标签表（供放行 UI 搜索/分组）：name -> domain string
NSDictionary<NSString *, NSString *> *RYMetaDomainMap(void);
