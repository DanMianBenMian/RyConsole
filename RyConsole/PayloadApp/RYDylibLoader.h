//
//  RYDylibLoader.h — 运行时 dylib 原语包加载器（V2.5.0）
//  设计：dylib 导出两个 C 符号，App dlopen 后注册其原语到所有 JSContext。
//    NSDictionary *RYDylibManifest(void)   // {name, version, description, author?}
//    void          RYDylibRegister(id ctx) // ctx = JSContext*；dylib 用 JSC ObjC API 注册原语
//  内置 "RyConsole标准-1.0" 随 IPA 打包，不可禁用 / 删除 / 修改（锚点）。
//  用户 dylib 存 Documents/Dylibs/；签名 Team ID 须与主 App 一致（iOS library validation）。
//

#import <Foundation/Foundation.h>
#import <JavaScriptCore/JavaScriptCore.h>

NS_ASSUME_NONNULL_BEGIN

// 装载结果：{ok, name, version, path, bundled, reused, error?}
NSDictionary *RYDylibInstall(NSString *path, BOOL allowUnsigned, NSString * _Nullable certPath,
                             NSString * _Nullable p12Password, NSString * _Nullable provPath,
                             void (^ _Nullable progress)(NSString *phase, int percent));
// 重载：先 dlclose（若安全）再 dlopen 并重新注册；返回 {ok, name, error?}
NSDictionary *RYDylibReload(NSString *name);
// 列表：{name, version, description, path, bundled, loaded, canRemove}
NSArray<NSDictionary *> *RYDylibList(void);
// 删除用户 dylib（内置库拒删）：{ok, error?}
NSDictionary *RYDylibRemove(NSString *name);
// 把已加载 dylib 的原语注册到新 context（installPrimitives 尾部调用）
void RYDylibRegisterIntoContext(JSContext *ctx);
// 证书是否已配齐（p12 + 密码 + prov 路径均非空且文件存在）
BOOL RYDylibHasCertificate(void);
// 配置 / 清除证书（路径会拷入 Documents/Certs）
NSDictionary *RYDylibConfigureCert(NSString *p12Path, NSString *password, NSString *provPath);
NSDictionary *RYDylibClearCert(void);
// App 启动/首次使用时装载内置标准库（幂等）
void RYDylibLoadBundledIfNeeded(void);

NS_ASSUME_NONNULL_END
