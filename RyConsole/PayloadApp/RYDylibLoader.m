//
//  RYDylibLoader.m — 见 .h。V2.5.0 初版：完整装载/重载/注册/证书配置框架。
//  ★ 签名引擎：本版提供 RYDylibReSign 接口骨架 + 明确"未就绪"错误；
//    下一版接入 zsign（源码已备 .tmp_zsign，MIT，15k 行 C++ + OpenSSL）。
//    不假装成功——有证书但引擎未就绪时直接报错让调用方知道。
//
//  ★ 协议（模板工程按此实现）：
//    NSDictionary *RYDylibManifest(void)   → {name, version, description}
//    void          RYDylibRegister(id ctx) → ctx 是 JSContext*，用 JSC ObjC API 注册原语
//

#import "RYDylibLoader.h"
#import "RYZSignBridge.h"
#import <dlfcn.h>

typedef NSDictionary *(*RYManifestFn)(void);
typedef void (*RYRegisterFn)(id);

static NSString *const kRYCertP12  = @"ryc_dylib_cert_p12";
static NSString *const kRYCertPass = @"ryc_dylib_cert_password";
static NSString *const kRYCertProv = @"ryc_dylib_cert_prov";

@interface RYDylibEntry : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *detail;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) BOOL bundled;
@property (nonatomic, assign) void *handle;
@property (nonatomic, assign) RYRegisterFn registerFn;
@end
@implementation RYDylibEntry
@end

static NSMutableDictionary<NSString *, RYDylibEntry *> *gDylibs = nil;
static NSHashTable<JSContext *> *gContexts = nil;

static void rydInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gDylibs = [NSMutableDictionary dictionary];
        gContexts = [NSHashTable weakObjectsHashTable];
    });
}

static NSString *ryDylibDir(void) {
    NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *d = [[docs firstObject] stringByAppendingPathComponent:@"Dylibs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
static NSString *ryCertDir(void) {
    NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *d = [[docs firstObject] stringByAppendingPathComponent:@"Certs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}

// ---- 注册到 context：供 installPrimitives 与本文件内部调用 ----
static void rydRegisterInto(JSContext *ctx) {
    rydInit();
    @synchronized (gDylibs) {
        [gContexts addObject:ctx];
        for (RYDylibEntry *e in gDylibs.allValues) {
            if (!e.registerFn) continue;
            @try { e.registerFn(ctx); }
            @catch (NSException *ex) { NSLog(@"[dylib] register %@ into ctx threw: %@", e.name, ex); }
        }
    }
}
void RYDylibRegisterIntoContext(JSContext *ctx) { rydRegisterInto(ctx); }

static void rydRegisterAll(void) {
    rydInit();
    @synchronized (gDylibs) {
        NSArray *ctxs = [gContexts allObjects];
        for (JSContext *ctx in ctxs) {
            for (RYDylibEntry *e in gDylibs.allValues) {
                if (!e.registerFn) continue;
                @try { e.registerFn(ctx); }
                @catch (NSException *ex) { NSLog(@"[dylib] reload register %@ threw: %@", e.name, ex); }
            }
        }
    }
}

#pragma mark - 内置锚点

static RYDylibEntry *ryBundledEntry(void) {
    RYDylibEntry *e = [RYDylibEntry new];
    e.name = @"RyConsole标准-1.0";
    e.version = @"1.0";
    e.detail = @"内置基准库（随 IPA 打包 · 不可禁用/删除/修改）";
    e.path = @"<bundled>";
    e.bundled = YES;
    e.handle = NULL;
    e.registerFn = NULL;
    return e;
}
void RYDylibLoadBundledIfNeeded(void) {
    rydInit();
    @synchronized (gDylibs) {
        if (!gDylibs[@"RyConsole标准-1.0"]) gDylibs[@"RyConsole标准-1.0"] = ryBundledEntry();
    }
}

#pragma mark - 证书

BOOL RYDylibHasCertificate(void) {
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    NSString *p12 = [u stringForKey:kRYCertP12], *prov = [u stringForKey:kRYCertProv];
    if (p12.length == 0 || prov.length == 0) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    return [fm fileExistsAtPath:[[ryCertDir() stringByAppendingPathComponent:p12] stringByStandardizingPath]]
        && [fm fileExistsAtPath:[[ryCertDir() stringByAppendingPathComponent:prov] stringByStandardizingPath]];
}

NSDictionary *RYDylibConfigureCert(NSString *p12Path, NSString *password, NSString *provPath) {
    if (p12Path.length == 0 || provPath.length == 0)
        return @{@"ok":@NO, @"error":@"p12 / provision 路径都不能为空"};
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:p12Path]) return @{@"ok":@NO, @"error":@"p12 文件不存在"};
    if (![fm fileExistsAtPath:provPath]) return @{@"ok":@NO, @"error":@"provision 文件不存在"};
    NSString *dir = ryCertDir();
    NSString *p12Name = [p12Path lastPathComponent], *provName = [provPath lastPathComponent];
    NSError *err = nil;
    [fm copyItemAtPath:p12Path toPath:[dir stringByAppendingPathComponent:p12Name] error:&err];
    if (err) return @{@"ok":@NO, @"error":([NSString stringWithFormat:@"拷贝 p12 失败: %@", err.localizedDescription])};
    err = nil;
    [fm copyItemAtPath:provPath toPath:[dir stringByAppendingPathComponent:provName] error:&err];
    if (err) return @{@"ok":@NO, @"error":([NSString stringWithFormat:@"拷贝 provision 失败: %@", err.localizedDescription])};
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    [u setObject:p12Name forKey:kRYCertP12];
    [u setObject:(password ?: @"") forKey:kRYCertPass];
    [u setObject:provName forKey:kRYCertProv];
    [u synchronize];
    return @{@"ok":@YES, @"p12":p12Name, @"prov":provName};
}

NSDictionary *RYDylibClearCert(void) {
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    [u removeObjectForKey:kRYCertP12];
    [u removeObjectForKey:kRYCertPass];
    [u removeObjectForKey:kRYCertProv];
    [u synchronize];
    return @{@"ok":@YES};
}

#pragma mark - 签名门禁

// V2.5.1：内嵌 zsign（OpenSSL3）签名引擎，设备端直接重签 dylib。
static NSDictionary *RYDylibReSign(NSString *srcPath, NSString *dstPath,
                                   NSString *p12Path, NSString *password, NSString *provPath,
                                   void (^progress)(NSString *phase, int percent)) {
    if (progress) progress(@"读取证书", 15);
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    NSString *certDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/Certs"];
    NSString *p12 = p12Path ?: [certDir stringByAppendingPathComponent:([u stringForKey:kRYCertP12] ?: @"")];
    NSString *prov = provPath ?: [certDir stringByAppendingPathComponent:([u stringForKey:kRYCertProv] ?: @"")];
    NSString *pass = password ?: ([u stringForKey:kRYCertPass] ?: @"");
    if (![[NSFileManager defaultManager] fileExistsAtPath:p12] || ![[NSFileManager defaultManager] fileExistsAtPath:prov])
        return @{@"ok":@NO, @"error":@"证书文件不存在（请到设置页重新配置）", @"code":@"CERT_FILE_MISSING"};
    if (progress) progress(@"zsign 重签中", 40);
    char err[512] = {0};
    int rc = RYZSignDylib([srcPath UTF8String], [dstPath UTF8String],
                          [p12 UTF8String], [pass UTF8String], [prov UTF8String], err, (int)sizeof(err));
    if (rc != 0) {
        NSString *msg = [NSString stringWithUTF8String:err];
        return @{@"ok":@NO,
                 @"error":([NSString stringWithFormat:@"zsign 重签失败 (rc=%d): %@", rc, msg.length ? msg : @"未知错误"]),
                 @"code":@"ZSIGN_FAILED"};
    }
    if (progress) progress(@"签名完成", 80);
    NSString *engine = [NSString stringWithUTF8String:RYZSignVersion()] ?: @"zsign";
    return @{@"ok":@YES, @"path":dstPath, @"engine":engine};
}

// iOS 没有 SecStaticCode 那套 Code Signing API（macOS-only）。改为直接解析 Mach-O 的
// LC_CODE_SIGNATURE → CSSuperBlob → CodeDirectory → teamOffset，零依赖、iOS 可用。
// 解析失败返回 nil（跳过预检，交给 dlopen 自己做 library validation）。
static NSString *ryTeamIDOfPath(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || data.length < 32) return nil;
    const unsigned char *p = data.bytes;
    NSUInteger n = data.length;
    // Mach-O 64-bit LE magic = 0xfeedfacf（字节 cf fa ed fe）
    uint32_t magic = CFSwapInt32LittleToHost(*(const uint32_t *)p);
    if (magic != 0xfeedfacf) return nil;   // fat/32bit/非 Mach-O：跳过预检
    uint32_t ncmds = CFSwapInt32LittleToHost(*(const uint32_t *)(p + 16));
    uint32_t sizeofcmds = CFSwapInt32LittleToHost(*(const uint32_t *)(p + 20));
    if (sizeofcmds > n - 32) return nil;
    NSUInteger off = 32;
    uint32_t sigOff = 0, sigSize = 0;
    for (uint32_t i = 0; i < ncmds && off + 8 <= n; i++) {
        uint32_t cmd = CFSwapInt32LittleToHost(*(const uint32_t *)(p + off));
        uint32_t cmdsize = CFSwapInt32LittleToHost(*(const uint32_t *)(p + off + 4));
        if (cmdsize < 8 || off + cmdsize > n) break;
        if (cmd == 0x1d /* LC_CODE_SIGNATURE */ && off + 16 <= n) {
            sigOff = CFSwapInt32LittleToHost(*(const uint32_t *)(p + off + 8));
            sigSize = CFSwapInt32LittleToHost(*(const uint32_t *)(p + off + 12));
            break;
        }
        off += cmdsize;
    }
    if (!sigOff || !sigSize || (NSUInteger)sigOff + sigSize > n) return nil;
    const unsigned char *sb = p + sigOff;
    // CSSuperBlob: magic 0xfade0cc0, count, offset[]（big-endian）
    uint32_t sbMagic = CFSwapInt32BigToHost(*(const uint32_t *)sb);
    if (sbMagic != 0xfade0cc0) return nil;
    uint32_t count = CFSwapInt32BigToHost(*(const uint32_t *)(sb + 4));
    if (count < 1 || count > 32) return nil;
    uint32_t cdOff = CFSwapInt32BigToHost(*(const uint32_t *)(sb + 8));
    if ((NSUInteger)cdOff + 80 > sigSize) return nil;
    const unsigned char *cd = sb + cdOff;
    uint32_t cdMagic = CFSwapInt32BigToHost(*(const uint32_t *)cd);
    if (cdMagic != 0xfade0c02) return nil;   // CodeDirectory
    // CodeDirectory v2+: teamOffset 在偏移 76（4+4+4+4+4+4+4+4+4+4+4+4+4+4+4+4+4+4+4+4=80 前）
    // 实际布局：magic(4) version(4) flags(4) hashOff(4) identOff(4) nSpecial(4) nCode(4)
    //           codeLimit(8) hashSize(4) hashType(4) platform(4) pageSize(4) spare2(4)
    //           scatterOff(4) teamOff(4) => 偏移 76
    uint32_t teamOff = CFSwapInt32BigToHost(*(const uint32_t *)(cd + 76));
    if (!teamOff || (NSUInteger)cdOff + teamOff >= sigSize) return nil;
    const char *teamCStr = (const char *)(cd + teamOff);
    NSUInteger maxLen = sigSize - cdOff - teamOff;
    NSUInteger len = 0;
    while (len < maxLen && len < 32 && teamCStr[len] != '\0') len++;
    if (!len) return nil;
    return [[NSString alloc] initWithBytes:teamCStr length:len encoding:NSUTF8StringEncoding];
}
static NSString *ryAppTeamID(void) { return ryTeamIDOfPath([[NSBundle mainBundle] executablePath]); }

#pragma mark - 装载

NSDictionary *RYDylibInstall(NSString *path, BOOL allowUnsigned, NSString *certPath,
                             NSString *password, NSString *provPath,
                             void (^progress)(NSString *phase, int percent)) {
    rydInit();
    if (![[NSFileManager defaultManager] fileExistsAtPath:path])
        return @{@"ok":@NO, @"error":([NSString stringWithFormat:@"文件不存在: %@", path])};

    if (certPath.length) {
        NSDictionary *cr = RYDylibConfigureCert(certPath, password, provPath);
        if (![cr[@"ok"] boolValue]) return cr;
    }

    BOOL hasCert = RYDylibHasCertificate();
    NSString *finalPath = path;
    if (!allowUnsigned) {
        if (!hasCert)
            return @{@"ok":@NO,
                     @"error":@"未配置证书且未指定「不重签」。请到「设置 → 证书」配齐 p12/provision，或显式传 noResign=1（仅装载已签好且 Team ID 匹配的 dylib）。",
                     @"code":@"NO_CERT_NO_RESIGN"};
        NSString *tmp = [[NSTemporaryDirectory() stringByAppendingPathComponent:[[path lastPathComponent] stringByDeletingPathExtension]] stringByAppendingPathExtension:@"dylib"];
        NSDictionary *sr = RYDylibReSign(path, tmp, certPath, password, provPath, progress);
        if (![sr[@"ok"] boolValue]) return sr;
        finalPath = tmp;
    } else if (progress) {
        progress(@"跳过重签（直接装载）", 40);
    }

    if (progress) progress(@"校验签名", 50);
    NSString *dTeam = ryTeamIDOfPath(finalPath), *aTeam = ryAppTeamID();
    // 只有两边都能读到 team 时才强制比对（adhoc/未签 dylib 会 dlopen 自己失败，交给下一步报错）
    if (aTeam.length && dTeam.length && ![dTeam isEqualToString:aTeam])
        return @{@"ok":@NO,
                 @"error":([NSString stringWithFormat:@"dylib Team ID (%@) 与主 App (%@) 不一致，iOS library validation 会拒装（code signature invalid / SIGKILL）。请用同一证书重签，或换已匹配签名的库。", dTeam, aTeam]),
                 @"code":@"TEAM_MISMATCH"};

    if (progress) progress(@"装载 dylib", 70);
    void *h = dlopen([finalPath UTF8String], RTLD_NOW);
    if (!h) {
        const char *e = dlerror();
        return @{@"ok":@NO, @"error":([NSString stringWithFormat:@"dlopen 失败: %s", e ? e : "unknown"]), @"code":@"DLOPEN_FAILED"};
    }
    RYManifestFn manifest = (RYManifestFn)dlsym(h, "RYDylibManifest");
    RYRegisterFn reg = (RYRegisterFn)dlsym(h, "RYDylibRegister");
    if (!manifest || !reg) {
        dlclose(h);
        return @{@"ok":@NO, @"error":@"dylib 未实现协议符号 RYDylibManifest / RYDylibRegister（见 RyConsole Dylib 模板工程）", @"code":@"BAD_PROTOCOL"};
    }
    NSDictionary *meta = manifest() ?: @{};
    NSString *name = meta[@"name"] ?: [[path lastPathComponent] stringByDeletingPathExtension];
    NSString *ver = meta[@"version"] ?: @"?";

    RYDylibEntry *e = [RYDylibEntry new];
    e.name = name; e.version = ver; e.detail = meta[@"description"] ?: @"";
    e.path = path; e.bundled = NO; e.handle = h; e.registerFn = reg;
    @synchronized (gDylibs) { gDylibs[name] = e; }
    rydRegisterAll();
    if (progress) progress(@"完成", 100);
    NSMutableDictionary *r = [@{@"ok":@YES, @"name":name, @"version":ver, @"path":path, @"bundled":@NO} mutableCopy];
    if (meta[@"error"]) r[@"warning"] = meta[@"error"];
    return r;
}

NSDictionary *RYDylibReload(NSString *name) {
    rydInit();
    if ([name isEqualToString:@"RyConsole标准-1.0"])
        return @{@"ok":@NO, @"error":@"内置锚点不可重载（不可禁用/删除/修改）"};
    RYDylibEntry *e = nil;
    @synchronized (gDylibs) { e = gDylibs[name]; }
    if (!e || !e.handle) return @{@"ok":@NO, @"error":([NSString stringWithFormat:@"未找到已加载的动态库: %@", name])};
    // 重载不主动 dlclose：dylib 注册的原语可能仍被 JS 引用，dlclose 会造成悬垂。
    // 同一路径再 dlopen 让 dyld 引用计数+1，重新 dlsym 并注册（幂等覆盖）。
    void *h2 = dlopen([e.path UTF8String], RTLD_NOW);
    if (!h2) { const char *er = dlerror(); return @{@"ok":@NO, @"error":([NSString stringWithFormat:@"重载 dlopen 失败: %s", er ? er : "unknown"])}; }
    RYRegisterFn reg = (RYRegisterFn)dlsym(h2, "RYDylibRegister");
    if (!reg) return @{@"ok":@NO, @"error":@"重载后找不到 RYDylibRegister 符号"};
    e.handle = h2; e.registerFn = reg;
    rydRegisterAll();
    return @{@"ok":@YES, @"name":name, @"reused":@YES};
}

NSArray<NSDictionary *> *RYDylibList(void) {
    rydInit();
    NSMutableArray *out = [NSMutableArray array];
    @synchronized (gDylibs) {
        for (RYDylibEntry *e in gDylibs.allValues)
            [out addObject:@{@"name":e.name, @"version":e.version, @"description":e.detail,
                             @"path":e.path, @"bundled":@(e.bundled),
                             @"loaded":@(e.handle != NULL || e.bundled), @"canRemove":@(!e.bundled)}];
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL ba = [a[@"bundled"] boolValue], bb = [b[@"bundled"] boolValue];
        if (ba != bb) return ba ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] compare:b[@"name"]];
    }];
    return out;
}

NSDictionary *RYDylibRemove(NSString *name) {
    rydInit();
    if ([name isEqualToString:@"RyConsole标准-1.0"]) return @{@"ok":@NO, @"error":@"内置库不可删除"};
    @synchronized (gDylibs) {
        RYDylibEntry *e = gDylibs[name];
        if (!e) return @{@"ok":@NO, @"error":@"未找到"};
        // 不 dlclose：可能有 JS 引用悬垂风险；仅从注册表摘除 + 删文件，重启 App 彻底释放
        [gDylibs removeObjectForKey:name];
    }
    NSString *p = [[ryDylibDir() stringByAppendingPathComponent:name] stringByAppendingPathExtension:@"dylib"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:p]) {
        NSError *err = nil;
        [[NSFileManager defaultManager] removeItemAtPath:p error:&err];
        if (err) return @{@"ok":@NO, @"error":err.localizedDescription};
    }
    return @{@"ok":@YES};
}
