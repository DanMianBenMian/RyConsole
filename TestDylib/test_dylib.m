//
//  test_dylib.m — RyConsole dylib 装载链路验证包（V2.5.2）
//
//  目的：一次真机验证覆盖 4 件事
//    1) dlopen 成功（协议符号能被找到）
//    2) RYDylibRegister 注册的原语进入 JSContext
//    3) JSC ↔ ObjC 参数/返回值双向转换正常
//    4) 重签后 Team ID 匹配主 App（library validation 通过）
//
//  验证步骤（装载成功后在终端 eval）：
//    dylibPing()            → "pong from test dylib v1.0"
//    dylibInfo()            → {name, version, built, bundleId, teamHint}
//    dylibEcho("hello")     → {echo:"hello", from:"dylib"}
//    dylibMath(3, 4)        → {sum:7, product:12}
//
//  协议（必须导出这两个 C 符号）：
//    NSDictionary *RYDylibManifest(void)
//    void          RYDylibRegister(id ctx)   // ctx 是 JSContext*
//

#import <Foundation/Foundation.h>
#import <JavaScriptCore/JavaScriptCore.h>

static NSString *const kTestDylibVersion = @"1.0";
static NSString *const kTestDylibBuilt   = @"2026-12-05";

NSDictionary *RYDylibManifest(void) {
    return @{
        @"name":        @"RyConsole 测试库",
        @"version":     kTestDylibVersion,
        @"description": @"装载验证: dylibPing/dylibInfo/dylibEcho/dylibMath",
    };
}

void RYDylibRegister(id ctx) {
    JSContext *c = (JSContext *)ctx;
    if (![c isKindOfClass:[JSContext class]]) return;

    // 1) 无参字符串：验证注册 + 返回
    c[@"dylibPing"] = ^NSString *{
        return @"pong from test dylib v1.0";
    };

    // 2) 元信息：验证能读主 App bundle（证明 dylib 运行在宿主进程上下文）
    c[@"dylibInfo"] = ^NSDictionary *{
        NSBundle *mb = [NSBundle mainBundle];
        return @{
            @"name":     @"RyConsole 测试库",
            @"version":  kTestDylibVersion,
            @"built":    kTestDylibBuilt,
            @"bundleId": [mb objectForInfoDictionaryKey:@"CFBundleIdentifier"] ?: @"?",
            @"appVer":   [mb objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?",
            @"ok":       @YES,
        };
    };

    // 3) 字符串回显：验证 JSC → ObjC 参数传递
    c[@"dylibEcho"] = ^NSDictionary *(NSString *s) {
        NSString *v = [s isKindOfClass:[NSString class]] ? s : @"(non-string)";
        return @{@"echo": v, @"from": @"dylib"};
    };

    // 4) 双整数运算：验证多参数 + NSNumber 转换
    c[@"dylibMath"] = ^NSDictionary *(NSNumber *a, NSNumber *b) {
        long long x = [a isKindOfClass:[NSNumber class]] ? [a longLongValue] : 0;
        long long y = [b isKindOfClass:[NSNumber class]] ? [b longLongValue] : 0;
        return @{@"sum": @(x + y), @"product": @(x * y)};
    };

    // 5) 一次性标记：JS 侧可读，证明这条注册函数确实执行过
    c[@"RYC_TEST_DYLIB_LOADED"] = @YES;
}
