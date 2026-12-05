//
//  RYMetaRuntime.m — 运行时元原语（dyld / ObjC / JIT / 编码 / 系统信息 / 半自动化）
//
#import "RYMetaRuntime.h"
#import <JavaScriptCore/JavaScriptCore.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <pthread.h>
#import <sys/mman.h>
#import <sys/sysctl.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonHMAC.h>
#import <Security/Security.h>

static NSDictionary *ryrErr(NSString *what) { return @{@"ok":@NO, @"error":what}; }
static NSDictionary *ryrOK(NSDictionary *extra) {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:extra ?: @{}];
    d[@"ok"] = @YES; return d;
}
static NSString *ryrStr(const char *s) { return s ? [NSString stringWithUTF8String:s] : @""; }
static NSDictionary *ryr_procInfoLite(int pid);   // 前置声明：captureState 用

// ===== C. dyld / 符号 =====
static NSDictionary *ryr_dyldImages(void) {
    uint32_t n = _dyld_image_count();
    NSMutableArray *a = [NSMutableArray array];
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        const struct mach_header *h = _dyld_get_image_header(i);
        [a addObject:@{@"index":@(i), @"name":ryrStr(name), @"slide":@(_dyld_get_image_vmaddr_slide(i)),
                       @"header":@((uint64_t)(uintptr_t)h)}];
    }
    return ryrOK(@{@"count":@(n), @"images":a});
}
static NSDictionary *ryr_dyldSymbol(NSString *image, NSString *sym) {
    void *h = dlopen([image UTF8String], RTLD_LAZY);
    if (!h) return ryrErr([NSString stringWithFormat:@"dlopen: %s", dlerror()]);
    void *p = dlsym(h, [sym UTF8String]);
    dlclose(h);
    return p ? ryrOK(@{@"addr":@((uint64_t)(uintptr_t)p), @"symbol":sym}) : ryrErr(@"symbol not found");
}
static NSDictionary *ryr_dladdr(NSNumber *addr) {
    Dl_info info; memset(&info, 0, sizeof(info));
    if (!dladdr((void*)(uintptr_t)[addr unsignedLongLongValue], &info)) return ryrErr(@"dladdr failed");
    return ryrOK(@{@"fname":ryrStr(info.dli_fname), @"sname":ryrStr(info.dli_sname),
                   @"fbase":@((uint64_t)(uintptr_t)info.dli_fbase), @"saddr":@((uint64_t)(uintptr_t)info.dli_saddr)});
}
static NSDictionary *ryr_objcClasses(id filter) {
    int n = objc_getClassList(NULL, 0);
    if (n <= 0) return ryrOK(@{@"count":@0, @"classes":@[]});
    Class *buf = (Class *)calloc((NSUInteger)n, sizeof(Class));
    objc_getClassList(buf, n);
    NSMutableArray *a = [NSMutableArray array];
    NSString *flt = [filter isKindOfClass:[NSString class]] ? (NSString *)filter : nil;
    for (int i = 0; i < n; i++) {
        NSString *nm = ryrStr(class_getName(buf[i]));
        if (flt.length && [nm rangeOfString:flt options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        [a addObject:nm];
    }
    free(buf);
    return ryrOK(@{@"count":@(a.count), @"classes":a});
}
static NSDictionary *ryr_objcMethods(NSString *cls, NSNumber *instance) {
    Class c = objc_getClass([cls UTF8String]);
    if (!c) return ryrErr(@"class not found");
    Class target = [instance boolValue] ? c : object_getClass(c);
    unsigned int n = 0; Method *ms = class_copyMethodList(target, &n);
    NSMutableArray *a = [NSMutableArray array];
    for (unsigned int i = 0; i < n; i++)
        [a addObject:@{@"name":ryrStr(sel_getName(method_getName(ms[i]))),
                       @"types":ryrStr(method_getTypeEncoding(ms[i])),
                       @"imp":@((uint64_t)(uintptr_t)method_getImplementation(ms[i]))}];
    free(ms);
    return ryrOK(@{@"count":@(n), @"methods":a});
}
static NSDictionary *ryr_objcIvars(NSString *cls) {
    Class c = objc_getClass([cls UTF8String]);
    if (!c) return ryrErr(@"class not found");
    unsigned int n = 0; Ivar *ivs = class_copyIvarList(c, &n);
    NSMutableArray *a = [NSMutableArray array];
    for (unsigned int i = 0; i < n; i++)
        [a addObject:@{@"name":ryrStr(ivar_getName(ivs[i])), @"type":ryrStr(ivar_getTypeEncoding(ivs[i])),
                       @"offset":@(ivar_getOffset(ivs[i]))}];
    free(ivs);
    return ryrOK(@{@"count":@(n), @"ivars":a});
}
static NSDictionary *ryr_objcProps(NSString *cls) {
    Class c = objc_getClass([cls UTF8String]);
    if (!c) return ryrErr(@"class not found");
    unsigned int n = 0; objc_property_t *ps = class_copyPropertyList(c, &n);
    NSMutableArray *a = [NSMutableArray array];
    for (unsigned int i = 0; i < n; i++)
        [a addObject:@{@"name":ryrStr(property_getName(ps[i])), @"attrs":ryrStr(property_getAttributes(ps[i]))}];
    free(ps);
    return ryrOK(@{@"count":@(n), @"properties":a});
}
static NSDictionary *ryr_objcSetImpl(NSString *cls, NSString *sel, NSNumber *imp, NSNumber *instance) {
    Class c = objc_getClass([cls UTF8String]);
    if (!c) return ryrErr(@"class not found");
    Class target = [instance boolValue] ? c : object_getClass(c);
    Method m = class_getInstanceMethod(target, NSSelectorFromString(sel));
    if (!m) return ryrErr(@"method not found");
    IMP old = method_setImplementation(m, (IMP)(uintptr_t)[imp unsignedLongLongValue]);
    return ryrOK(@{@"oldImp":@((uint64_t)(uintptr_t)old)});
}
static NSDictionary *ryr_objcNewClass(NSString *name, NSString *supercls) {
    Class sup = objc_getClass([supercls UTF8String]);
    if (!sup) return ryrErr(@"superclass not found");
    Class c = objc_allocateClassPair(sup, [name UTF8String], 0);
    if (!c) return ryrErr(@"allocateClassPair failed (duplicate?)");
    objc_registerClassPair(c);
    return ryrOK(@{@"name":name});
}

// ===== I. JIT =====
static NSDictionary *ryr_jitProtect(NSNumber *enableWrite) {
    if (!pthread_jit_write_protect_supported_np()) return ryrErr(@"JIT write protect not supported");
    // iOS SDK 未公开声明：用 dlsym 动态调用 libsystem_pthread
    void (*fn)(int) = (void (*)(int))dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_np");
    if (!fn) return ryrErr(@"pthread_jit_write_protect_np symbol not found");
    fn([enableWrite boolValue] ? 0 : 1);
    return ryrOK(@{@"writeEnabled":@([enableWrite boolValue])});
}
static NSDictionary *ryr_jitSupported(void) {
    bool (*fn)(void) = (bool (*)(void))dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_supported_np");
    return ryrOK(@{@"supported":@(fn ? fn() : false)});
}
static NSDictionary *ryr_mmapJIT(NSNumber *size) {
    NSUInteger n = MIN([size unsignedIntegerValue], 1<<24);
    void *p = mmap(NULL, n, PROT_READ|PROT_WRITE|PROT_EXEC, MAP_PRIVATE|MAP_ANON|MAP_JIT, -1, 0);
    return p == MAP_FAILED ? ryrErr([NSString stringWithFormat:@"mmap MAP_JIT failed errno=%d", errno])
                           : ryrOK(@{@"addr":@((uint64_t)(uintptr_t)p), @"size":@(n)});
}

// ===== J. 编码/加密 =====
static NSDictionary *ryr_hexDecode(NSString *hex) {
    NSData *d = [[NSData alloc] initWithBase64EncodedString:@"" options:0];
    NSMutableData *out = [NSMutableData data];
    const char *s = [hex UTF8String]; size_t len = strlen(s);
    if (len % 2 != 0) return ryrErr(@"odd hex length");
    unsigned char byte = 0; BOOL hi = YES;
    for (size_t i = 0; i < len; i++) {
        char c = s[i]; int v = -1;
        if (c >= '0' && c <= '9') v = c - '0';
        else if (c >= 'a' && c <= 'f') v = c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') v = c - 'A' + 10;
        else return ryrErr(@"invalid hex char");
        if (hi) { byte = (unsigned char)(v << 4); hi = NO; }
        else { byte |= (unsigned char)v; [out appendBytes:&byte length:1]; hi = YES; }
    }
    (void)d;
    return ryrOK(@{@"b64":[out base64EncodedStringWithOptions:0], @"count":@(out.length)});
}
static NSDictionary *ryr_sha(NSString *b64, NSNumber *alg) {
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!d) return ryrErr(@"bad base64");
    unsigned char out[CC_SHA512_DIGEST_LENGTH];
    switch ([alg intValue]) {
        case 1: CC_SHA1(d.bytes, (CC_LONG)d.length, out); break;
        case 256: CC_SHA256(d.bytes, (CC_LONG)d.length, out); break;
        case 512: CC_SHA512(d.bytes, (CC_LONG)d.length, out); break;
        default: return ryrErr(@"alg must be 1/256/512");
    }
    NSUInteger n = [alg intValue] == 1 ? CC_SHA1_DIGEST_LENGTH : ([alg intValue] == 256 ? CC_SHA256_DIGEST_LENGTH : CC_SHA512_DIGEST_LENGTH);
    NSMutableString *hs = [NSMutableString string];
    for (NSUInteger i = 0; i < n; i++) [hs appendFormat:@"%02x", out[i]];
    return ryrOK(@{@"hex":hs, @"size":@(n)});
}
static NSDictionary *ryr_hmac(NSString *b64, NSString *keyB64, NSNumber *alg) {
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    NSData *k = [[NSData alloc] initWithBase64EncodedString:keyB64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!d || !k) return ryrErr(@"bad base64");
    unsigned char out[CC_SHA256_DIGEST_LENGTH];
    CCHmac([alg intValue] == 1 ? kCCHmacAlgSHA1 : kCCHmacAlgSHA256, k.bytes, k.length, d.bytes, d.length, out);
    NSUInteger n = [alg intValue] == 1 ? CC_SHA1_DIGEST_LENGTH : CC_SHA256_DIGEST_LENGTH;
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < n; i++) [s appendFormat:@"%02x", out[i]];
    return ryrOK(@{@"hex":s});
}
static NSDictionary *ryr_randomBytes(NSNumber *len) {
    NSUInteger n = MIN([len unsignedIntegerValue], 1<<20);
    NSMutableData *d = [NSMutableData dataWithLength:n];
    if (SecRandomCopyBytes(kSecRandomDefault, n, [d mutableBytes]) != errSecSuccess) return ryrErr(@"SecRandom failed");
    return ryrOK(@{@"b64":[d base64EncodedStringWithOptions:0]});
}
static NSDictionary *ryr_plistRead(NSString *path) {
    NSError *e = nil;
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d) return ryrErr(@"read failed");
    id obj = [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListImmutable format:NULL error:&e];
    if (!obj) return ryrErr(e.localizedDescription ?: @"plist parse failed");
    return ryrOK(@{@"plist":obj});
}
static NSDictionary *ryr_plistWrite(NSString *path, NSDictionary *plist) {
    NSError *e = nil;
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListXMLFormat_v1_0 options:0 error:&e];
    if (!d) return ryrErr(e.localizedDescription ?: @"plist serialize failed");
    return [d writeToFile:path atomically:YES] ? ryrOK(@{@"bytes":@(d.length)}) : ryrErr(@"write failed");
}

// ===== K. 系统信息 =====
static NSDictionary *ryr_sysctlByName(NSString *name) {
    size_t len = 0;
    if (sysctlbyname([name UTF8String], NULL, &len, NULL, 0) != 0) return ryrErr(@"sysctlbyname size failed");
    NSMutableData *d = [NSMutableData dataWithLength:len];
    if (sysctlbyname([name UTF8String], [d mutableBytes], &len, NULL, 0) != 0) return ryrErr(@"sysctlbyname failed");
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (s) return ryrOK(@{@"string":s, @"size":@(len)});
    return ryrOK(@{@"b64":[d base64EncodedStringWithOptions:0], @"size":@(len)});
}
static NSDictionary *ryr_hostInfo(void) {
    host_basic_info_data_t info; mach_msg_type_number_t count = HOST_BASIC_INFO_COUNT;
    kern_return_t kr = host_info(mach_host_self(), HOST_BASIC_INFO, (host_info_t)&info, &count);
    if (kr != KERN_SUCCESS) return ryrErr([NSString stringWithFormat:@"host_info kr=0x%x", kr]);
    return ryrOK(@{@"maxCPUs":@(info.max_cpus), @"availCPUs":@(info.avail_cpus),
                   @"cpuType":@(info.cpu_type), @"cpuSubtype":@(info.cpu_subtype),
                   @"memSize":@(info.memory_size), @"physMem":@(info.max_mem)});
}
static NSDictionary *ryr_vmStat(void) {
    task_basic_info_data_t info; mach_msg_type_number_t count = TASK_BASIC_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_BASIC_INFO, (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS) return ryrErr(@"task_info failed");
    return ryrOK(@{@"virtual":@(info.virtual_size), @"resident":@(info.resident_size)});
}

// ===== L. 半自动化 =====
static NSDictionary *ryr_watchFile(NSString *path, NSNumber *intervalMs) {
    // 快照文件 metadata，供外层轮询 diff（不引入 runloop 常驻）
    NSDictionary *st = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if (!st) return ryrErr(@"file not found");
    return ryrOK(@{@"path":path, @"size":@([st fileSize]), @"mtime":[st fileModificationDate],
                   @"intervalMs":intervalMs ?: @500});
}
static NSDictionary *ryr_captureState(void) {
    uint32_t n = _dyld_image_count();
    int pid = getpid();
    NSDictionary *proc = ryr_procInfoLite(pid);
    return ryrOK(@{@"pid":@(pid), @"imageCount":@(n), @"proc":proc, @"ts":@(mach_absolute_time())});
}
static NSDictionary *ryr_procInfoLite(int pid) {
    return @{@"pid":@(pid)};
}

// ===== 注册 =====
void RYInstallMetaRuntime(JSContext *ctx) {
    if (!ctx) return;
    // C. dyld / objc
    ctx[@"dyldImages"] = ^NSDictionary *{ return ryr_dyldImages(); };
    ctx[@"dyldSymbol"] = ^(NSString *img, NSString *sym){ return ryr_dyldSymbol(img,sym); };
    ctx[@"dladdr"] = ^(NSNumber *a){ return ryr_dladdr(a); };
    ctx[@"objcClassList"] = ^(id filter){ return ryr_objcClasses([filter isKindOfClass:[NSNumber class]] ? nil : (NSString *)filter); };
    ctx[@"objcMethods"] = ^(NSString *cls, NSNumber *inst){ return ryr_objcMethods(cls,inst); };
    ctx[@"objcIvars"] = ^(NSString *cls){ return ryr_objcIvars(cls); };
    ctx[@"objcProps"] = ^(NSString *cls){ return ryr_objcProps(cls); };
    ctx[@"objcSetImpl"] = ^(NSString *cls, NSString *sel, NSNumber *imp, NSNumber *inst){ return ryr_objcSetImpl(cls,sel,imp,inst); };
    ctx[@"objcNewClass"] = ^(NSString *name, NSString *sup){ return ryr_objcNewClass(name,sup); };
    // I. JIT
    ctx[@"jitProtect"] = ^(NSNumber *w){ return ryr_jitProtect(w); };
    ctx[@"jitSupported"] = ^NSDictionary *{ return ryr_jitSupported(); };
    ctx[@"mmapJIT"] = ^(NSNumber *size){ return ryr_mmapJIT(size); };
    // J. 编码/加密
    ctx[@"hexDecode"] = ^(NSString *hex){ return ryr_hexDecode(hex); };
    ctx[@"cryptoHash"] = ^(NSString *b64, NSNumber *alg){ return ryr_sha(b64,alg); };
    ctx[@"hmac"] = ^(NSString *b64, NSString *key, NSNumber *alg){ return ryr_hmac(b64,key,alg); };
    ctx[@"randomBytes"] = ^(NSNumber *len){ return ryr_randomBytes(len); };
    ctx[@"plistRead"] = ^(NSString *path){ return ryr_plistRead(path); };
    ctx[@"plistWrite"] = ^(NSString *path, NSDictionary *p){ return ryr_plistWrite(path,p); };
    // K. 系统信息
    ctx[@"sysctlByName"] = ^(NSString *name){ return ryr_sysctlByName(name); };
    ctx[@"hostInfo"] = ^NSDictionary *{ return ryr_hostInfo(); };
    ctx[@"vmStat"] = ^NSDictionary *{ return ryr_vmStat(); };
    // L. 半自动化
    ctx[@"watchFile"] = ^(NSString *path, NSNumber *iv){ return ryr_watchFile(path,iv); };
    ctx[@"captureState"] = ^NSDictionary *{ return ryr_captureState(); };
}

NSDictionary<NSString *, NSNumber *> *RYRuntimeRiskMap(void) {
    NSArray *high = @[@"objcSetImpl",@"objcNewClass",@"jitProtect",@"mmapJIT",@"dyldSymbol"];
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    for (NSString *n in high) m[n] = @(1);
    return m;
}
NSDictionary<NSString *, NSString *> *RYRuntimeDomainMap(void) {
    return @{@"dyldImages":@"运行时", @"dyldSymbol":@"运行时", @"dladdr":@"运行时",
             @"objcClassList":@"运行时", @"objcMethods":@"运行时", @"objcIvars":@"运行时",
             @"objcProps":@"运行时", @"objcSetImpl":@"运行时", @"objcNewClass":@"运行时",
             @"jitProtect":@"JIT", @"jitSupported":@"JIT", @"mmapJIT":@"JIT",
             @"hexDecode":@"编码", @"cryptoHash":@"编码", @"hmac":@"编码", @"randomBytes":@"编码",
             @"plistRead":@"编码", @"plistWrite":@"编码",
             @"sysctlByName":@"系统信息", @"hostInfo":@"系统信息", @"vmStat":@"系统信息",
             @"watchFile":@"自动化", @"captureState":@"自动化"};
}
