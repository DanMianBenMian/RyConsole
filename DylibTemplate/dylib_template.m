//
//  dylib_template.m — RyConsole 运行时原语包模板（V2.5.0）
//
//  改这里加你自己的原语 → push → GitHub Actions 自动编出 .dylib → 推到 iPad
//  → 资源 Tab → dylib → 右上角 + 装载（有证书默认重签；无证书需库已签好并走「不重签」）。
//
//  协议（必须导出这两个 C 符号，名字不能改）：
//    NSDictionary *RYDylibManifest(void)
//    void          RYDylibRegister(id ctx)   // ctx 是 JSContext*
//

#import <Foundation/Foundation.h>
#import <JavaScriptCore/JavaScriptCore.h>

// ---- 元信息：改这里 ----
NSDictionary *RYDylibManifest(void) {
    return @{
        @"name":        @"我的原语包",          // ← 改：显示在 dylib 列表
        @"version":     @"1.0",                 // ← 改
        @"description": @"模板示例：dylibPing()", // ← 改
    };
}

// ---- 注册原语：在这里给 ctx 挂函数 ----
// 写法与 RyConsole 原生桥一致：ctx[@"函数名"] = ^(参数类型...){ ... };
void RYDylibRegister(id ctx) {
    JSContext *c = (JSContext *)ctx;

    // 示例原语 1：无参，返回字符串
    c[@"dylibPing"] = ^NSString *{
        return @"pong from dylib";
    };

    // 示例原语 2：带参，返回字典（JS 侧拿到的就是对象）
    c[@"dylibAdd"] = ^NSDictionary *(NSNumber *a, NSNumber *b) {
        long long x = [a longLongValue], y = [b longLongValue];
        return @{@"sum": @(x + y), @"from": @"dylib"};
    };

    // ★ 加你的原语：照上面写 c[@"名字"] = ^返回类型(参数...){ ... };
    //   - 参数用 NSNumber*/NSString*/NSArray*/NSDictionary*（JSC 自动转换）
    //   - 返回 NSString*/NSNumber*/NSDictionary* 等；复杂逻辑注意别泄漏内存
    //   - 崩溃会被 RyConsole 的 crashGuard 兜底（但内核 panic 救不回来，探针要保守）
}
