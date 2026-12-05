//
//  RYResourcePack.m — 资源包系统实现（V2.6.0）
//
#import "RYResourcePack.h"
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>
extern char **environ;

@implementation RYResourcePackInfo
@end

@interface RYResourcePackManager ()
@property (nonatomic, strong) NSMutableDictionary *states;   // {key: {enabled, bridges:{name:enabled}}}
@end

@implementation RYResourcePackManager

+ (instancetype)shared {
    static RYResourcePackManager *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [RYResourcePackManager new]; });
    return s;
}

- (instancetype)init {
    self = [super init];
    if (self) [self loadStates];
    return self;
}

- (NSString *)docsRoot {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
}
- (NSString *)rootDir {
    NSString *d = [[self docsRoot] stringByAppendingPathComponent:@"ResourcePacks"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil];
    return d;
}
- (NSString *)statesPath {
    return [[self docsRoot] stringByAppendingPathComponent:@".ryc_resourcepack_states.json"];
}
- (void)loadStates {
    NSData *d = [NSData dataWithContentsOfFile:[self statesPath]];
    NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    self.states = [NSMutableDictionary dictionaryWithDictionary:j ?: @{}];
}
- (void)saveStates {
    [[NSJSONSerialization dataWithJSONObject:self.states options:NSJSONWritingPrettyPrinted error:nil] writeToFile:[self statesPath] atomically:YES];
}
- (NSMutableDictionary *)stateFor:(NSString *)key {
    NSMutableDictionary *s = [self.states[key] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (!s[@"enabled"]) s[@"enabled"] = @YES;
    if (![s[@"bridges"] isKindOfClass:[NSMutableDictionary class]]) {
        s[@"bridges"] = [NSMutableDictionary dictionaryWithDictionary:s[@"bridges"] ?: @{}];
    }
    self.states[key] = s;
    return s;
}

#pragma mark - 内置包

- (void)ensureBuiltinPacks {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = [self rootDir];
    // 安全兜底包
    NSString *safe = [root stringByAppendingPathComponent:@"ryc_safety"];
    if (![fm fileExistsAtPath:safe]) {
        [fm createDirectoryAtPath:[safe stringByAppendingPathComponent:@"bridge"] withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:[safe stringByAppendingPathComponent:@"script"] withIntermediateDirectories:YES attributes:nil error:nil];
        [self writeSystemJSON:@{@"name":@"安全兜底", @"description":@"参数守卫与类型检查，防止错误参数导致崩溃。建议始终启用。",
                                @"version":@"1.0", @"builtin":@YES} toDir:safe];
        [self copyBundledScript:@"bridge_guard.js" toDir:[safe stringByAppendingPathComponent:@"bridge"]];
    }
    // RyConsole 标准包
    NSString *std = [root stringByAppendingPathComponent:@"ryc_standard"];
    if (![fm fileExistsAtPath:std]) {
        [fm createDirectoryAtPath:[std stringByAppendingPathComponent:@"bridge"] withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:[std stringByAppendingPathComponent:@"script"] withIntermediateDirectories:YES attributes:nil error:nil];
        [self writeSystemJSON:@{@"name":@"RyConsole标准包", @"description":@"随包内置的 JS 桥：帮助/身份/IOKit/网络/ObjC/syscall/UI/XPC 等标准能力。",
                                @"version":@"1.0", @"builtin":@YES} toDir:std];
        NSArray *bridges = @[@"bridge_help.js",@"bridge_info.js",@"bridge_iokit.js",@"bridge_net.js",
                             @"bridge_objc.js",@"bridge_syscall.js",@"bridge_ui.js",@"bridge_xpc.js"];
        for (NSString *b in bridges) [self copyBundledScript:b toDir:[std stringByAppendingPathComponent:@"bridge"]];
        [self copyBundledScript:@"engine.js" toDir:[std stringByAppendingPathComponent:@"script"]];
    }
    // RyConsole 标准原语包（V2.6.1）：元原语帮助/分组桥
    NSString *meta = [root stringByAppendingPathComponent:@"ryc_meta"];
    if (![fm fileExistsAtPath:meta]) {
        [fm createDirectoryAtPath:[meta stringByAppendingPathComponent:@"bridge"] withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:[meta stringByAppendingPathComponent:@"script"] withIntermediateDirectories:YES attributes:nil error:nil];
        [self writeSystemJSON:@{@"name":@"RyConsole标准原语", @"description":@"元原语的帮助与分组查询（metaHelp / metaList / metaFind）。元原语本体已 compiled in main。",
                                @"version":@"1.0", @"builtin":@YES} toDir:meta];
        [self copyBundledScript:@"bridge_meta.js" toDir:[meta stringByAppendingPathComponent:@"bridge"]];
    }
}

- (void)writeSystemJSON:(NSDictionary *)j toDir:(NSString *)dir {
    NSData *d = [NSJSONSerialization dataWithJSONObject:j options:NSJSONWritingPrettyPrinted error:nil];
    [d writeToFile:[dir stringByAppendingPathComponent:@"system.json"] atomically:YES];
}
- (BOOL)copyBundledScript:(NSString *)name toDir:(NSString *)dir {
    NSString *res = [[NSBundle mainBundle] resourcePath];
    NSString *src = [res stringByAppendingPathComponent:name];
    if (![[NSFileManager defaultManager] fileExistsAtPath:src]) {
        NSDirectoryEnumerator *e = [[NSFileManager defaultManager] enumeratorAtPath:res];
        NSString *f;
        while ((f = [e nextObject])) {
            if ([[f lastPathComponent] isEqualToString:name]) { src = [res stringByAppendingPathComponent:f]; break; }
        }
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:src]) return NO;
    NSError *e = nil;
    [[NSFileManager defaultManager] copyItemAtPath:src toPath:[dir stringByAppendingPathComponent:name] error:&e];
    return e == nil;
}

#pragma mark - 枚举

- (NSArray<RYResourcePackInfo *> *)allPacks {
    [self ensureBuiltinPacks];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *out = [NSMutableArray array];
    NSArray *dirs = [[fm contentsOfDirectoryAtPath:[self rootDir] error:nil] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *key in dirs) {
        NSString *dir = [[self rootDir] stringByAppendingPathComponent:key];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:dir isDirectory:&isDir] || !isDir) continue;
        NSData *jd = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"system.json"]];
        NSDictionary *meta = jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil;
        RYResourcePackInfo *p = [RYResourcePackInfo new];
        p.key = key;
        p.name = meta[@"name"] ?: key;
        p.desc = meta[@"description"] ?: @"（无简介）";
        p.version = meta[@"version"] ?: @"?";
        p.builtin = [meta[@"builtin"] boolValue];
        NSMutableDictionary *st = [self stateFor:key];
        p.enabled = [st[@"enabled"] boolValue];
        NSString *bd = [dir stringByAppendingPathComponent:@"bridge"];
        NSString *sd = [dir stringByAppendingPathComponent:@"script"];
        p.bridges = [[fm contentsOfDirectoryAtPath:bd error:nil] filteredArrayUsingPredicate:
                     [NSPredicate predicateWithFormat:@"SELF ENDSWITH '.js'"]] ?: @[];
        p.scripts = [[fm contentsOfDirectoryAtPath:sd error:nil] filteredArrayUsingPredicate:
                     [NSPredicate predicateWithFormat:@"SELF ENDSWITH '.js'"]] ?: @[];
        NSMutableDictionary *bs = [NSMutableDictionary dictionary];
        for (NSString *b in p.bridges) {
            id v = st[@"bridges"][b];
            bs[b] = @(v ? [v boolValue] : YES);
        }
        p.bridgeStates = bs;
        [out addObject:p];
    }
    return out;
}

- (RYResourcePackInfo *)packForKey:(NSString *)key {
    for (RYResourcePackInfo *p in [self allPacks]) if ([p.key isEqualToString:key]) return p;
    return nil;
}

#pragma mark - 状态

- (BOOL)setPack:(NSString *)key enabled:(BOOL)enabled {
    NSMutableDictionary *st = [self stateFor:key];
    st[@"enabled"] = @(enabled);
    [self saveStates];
    return YES;
}
- (BOOL)deletePack:(NSString *)key {
    // 系统包也允许删除（用户要求），但 ensureBuiltinPacks 会在下次启动重建——用 tombstone 标记
    NSMutableDictionary *st = [self stateFor:key];
    st[@"deleted"] = @YES;
    st[@"enabled"] = @NO;
    [self saveStates];
    NSError *e = nil;
    return [[NSFileManager defaultManager] removeItemAtPath:[[self rootDir] stringByAppendingPathComponent:key] error:&e] || e == nil;
}
- (BOOL)setBridge:(NSString *)bridgeName enabled:(BOOL)enabled inPack:(NSString *)key {
    NSMutableDictionary *st = [self stateFor:key];
    st[@"bridges"][bridgeName] = @(enabled);
    [self saveStates];
    return YES;
}

#pragma mark - 导入 .rct

- (NSDictionary *)importRCT:(NSURL *)url {
    BOOL sec = [url startAccessingSecurityScopedResource];
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[url.lastPathComponent copy]];
    NSError *err = nil;
    [[NSFileManager defaultManager] copyItemAtURL:url toURL:[NSURL fileURLWithPath:tmp] error:&err];
    if (sec) [url stopAccessingSecurityScopedResource];
    if (err) return @{@"ok":@NO, @"error":err.localizedDescription};

    NSData *head = [NSData dataWithContentsOfFile:tmp];
    if (head.length < 4 || memcmp(head.bytes, "PK\x03\x04", 4) != 0)
        return @{@"ok":@NO, @"error":@"not a valid .rct (zip) file"};

    NSString *base = [url.lastPathComponent stringByDeletingPathExtension];
    NSString *dest = [[self rootDir] stringByAppendingPathComponent:base];
    if ([[NSFileManager defaultManager] fileExistsAtPath:dest])
        [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:dest withIntermediateDirectories:YES attributes:nil error:nil];

    const char *argv[] = {"/usr/bin/unzip", "-q", [tmp UTF8String], "-d", [dest UTF8String], NULL};
    pid_t pid = 0;
    int spawnErr = posix_spawn(&pid, "/usr/bin/unzip", NULL, NULL, (char *const *)argv, environ);
    if (spawnErr != 0) return @{@"ok":@NO, @"error":[NSString stringWithFormat:@"unzip spawn err=%d", spawnErr]};
    int status = 0; waitpid(pid, &status, 0);
    int code = WEXITSTATUS(status);
    if (code != 0 && code != 1)
        return @{@"ok":@NO, @"error":[NSString stringWithFormat:@"unzip exit=%d", code]};

    NSData *jd = [NSData dataWithContentsOfFile:[dest stringByAppendingPathComponent:@"system.json"]];
    NSDictionary *meta = jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil;
    if (!meta[@"name"]) return @{@"ok":@NO, @"error":@"system.json missing name"};
    return @{@"ok":@YES, @"key":base, @"name":meta[@"name"], @"desc":meta[@"description"] ?: @""};
}

- (NSArray<NSString *> *)enabledBridgeSources {
    NSMutableArray *out = [NSMutableArray array];
    for (RYResourcePackInfo *p in [self allPacks]) {
        if (!p.enabled) continue;
        for (NSString *b in p.bridges) {
            if (![p.bridgeStates[b] boolValue]) continue;
            NSString *path = [[[[self rootDir] stringByAppendingPathComponent:p.key] stringByAppendingPathComponent:@"bridge"] stringByAppendingPathComponent:b];
            NSString *src = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
            if (src.length) [out addObject:src];
        }
    }
    return out;
}
- (NSArray<NSString *> *)scriptSourcesForPack:(NSString *)key {
    RYResourcePackInfo *p = [self packForKey:key];
    if (!p || !p.enabled) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *s in p.scripts) {
        NSString *path = [[[[self rootDir] stringByAppendingPathComponent:key] stringByAppendingPathComponent:@"script"] stringByAppendingPathComponent:s];
        NSString *src = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (src.length) [out addObject:src];
    }
    return out;
}

#pragma mark - 官方源（GitHub ResourcePack）
static NSString * const RYOfficialRepo = @"https://api.github.com/repos/DanMianBenMian/RyConsole/contents/ResourcePack";

- (void)fetchOfficialPacks:(void (^)(NSArray<NSDictionary *> *packs, NSString *error))done {
    NSURLSession *s = [NSURLSession sharedSession];
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:RYOfficialRepo]
                                        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
    [[s dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data) { dispatch_async(dispatch_get_main_queue(), ^{ done(@[], err.localizedDescription ?: @"网络失败"); }); return; }
        NSArray *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![j isKindOfClass:[NSArray class]]) { dispatch_async(dispatch_get_main_queue(), ^{ done(@[], @"官方源返回格式错误"); }); return; }
        NSMutableArray *packs = [NSMutableArray array];
        for (NSDictionary *item in j) {
            NSString *nm = item[@"name"] ?: @"";
            if (![nm hasSuffix:@".rct"]) continue;
            NSString *key = [nm stringByDeletingPathExtension];
            [packs addObject:[NSMutableDictionary dictionaryWithDictionary:@{
                @"name":nm, @"key":key, @"download":item[@"download_url"] ?: @"", @"size":item[@"size"] ?: @0}]];
        }
        // 拉版本清单 versions.json：{ "ryc_safety": "1.0", ... }
        NSString *vurl = @"https://raw.githubusercontent.com/DanMianBenMian/RyConsole/main/ResourcePack/versions.json";
        NSURLRequest *vreq = [NSURLRequest requestWithURL:[NSURL URLWithString:vurl]
                                             cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
        [[s dataTaskWithRequest:vreq completionHandler:^(NSData *vd, NSURLResponse *vr, NSError *ve) {
            if (vd && !ve) {
                NSDictionary *versions = [NSJSONSerialization JSONObjectWithData:vd options:0 error:nil];
                if ([versions isKindOfClass:[NSDictionary class]]) {
                    for (NSMutableDictionary *p in packs) {
                        NSString *ver = versions[p[@"key"]];
                        if (ver) p[@"version"] = ver;
                    }
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{ done(packs, nil); });
        }] resume];
    }] resume];
}

- (NSDictionary *)installOfficialPack:(NSString *)rctName data:(NSData *)data {
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:rctName];
    if (![data writeToFile:tmp atomically:YES]) return @{@"ok":@NO, @"error":@"写入临时文件失败"};
    NSData *head = [data subdataWithRange:NSMakeRange(0, MIN((NSUInteger)4, data.length))];
    if (head.length < 4 || memcmp(head.bytes, "PK\x03\x04", 4) != 0)
        return @{@"ok":@NO, @"error":@"官方包不是有效 .rct"};
    NSString *base = [rctName stringByDeletingPathExtension];
    NSString *dest = [[self rootDir] stringByAppendingPathComponent:base];
    if ([[NSFileManager defaultManager] fileExistsAtPath:dest])
        [[NSFileManager defaultManager] removeItemAtPath:dest error:nil];
    [[NSFileManager defaultManager] createDirectoryAtPath:dest withIntermediateDirectories:YES attributes:nil error:nil];
    const char *argv[] = {"/usr/bin/unzip", "-q", [tmp UTF8String], "-d", [dest UTF8String], NULL};
    pid_t pid = 0;
    int e = posix_spawn(&pid, "/usr/bin/unzip", NULL, NULL, (char *const *)argv, environ);
    if (e != 0) return @{@"ok":@NO, @"error":[NSString stringWithFormat:@"unzip spawn err=%d", e]};
    int status = 0; waitpid(pid, &status, 0);
    if (WEXITSTATUS(status) > 1) return @{@"ok":@NO, @"error":[NSString stringWithFormat:@"unzip exit=%d", WEXITSTATUS(status)]};
    NSData *jd = [NSData dataWithContentsOfFile:[dest stringByAppendingPathComponent:@"system.json"]];
    NSDictionary *meta = jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil;
    if (!meta[@"name"]) return @{@"ok":@NO, @"error":@"system.json 缺少 name"};
    return @{@"ok":@YES, @"key":base, @"name":meta[@"name"], @"version":meta[@"version"] ?: @"?"};
}
@end
