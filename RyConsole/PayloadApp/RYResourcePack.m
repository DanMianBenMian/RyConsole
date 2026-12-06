//
//  RYResourcePack.m — 资源包系统实现（V2.6.0）
//
#import "RYResourcePack.h"
#import "RYZipExtract.h"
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
    // V2.6.2 起：IPA 不再内嵌资源包资源（bridge_*.js 已移出 bundle）。
    // 包全部来自官方源：首次启动（目录为空且未拉过）静默拉取 ryc_safety + ryc_standard。
    // 异步，不阻塞；失败不重试循环，用户可随时在「官方源」页手动装。
    [self rootDir];  // 确保目录存在
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray *existing = [fm contentsOfDirectoryAtPath:[self rootDir] error:nil] ?: @[];
    if (existing.count > 0 || [[NSUserDefaults standardUserDefaults] boolForKey:@"ryc_official_bootstrapped"]) return;
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"ryc_official_bootstrapped"];
    NSArray *seed = @[@"ryc_safety.rct", @"ryc_standard.rct"];
    for (NSString *nm in seed) {
        NSString *url = [NSString stringWithFormat:
            @"https://github.com/DanMianBenMian/RyConsole/raw/main/ResourcePack/%@", nm];
        // 用 api.github.com 拿 base64 content（与官方源同域，规避 raw 域名问题）
        NSString *api = [NSString stringWithFormat:
            @"https://api.github.com/repos/DanMianBenMian/RyConsole/contents/ResourcePack/%@", nm];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:api]
                                                            cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
        [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
        [req setValue:@"RyConsole" forHTTPHeaderField:@"User-Agent"];
        [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            if (!d || e) return;
            NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
            NSString *b64 = j[@"content"];
            if (![b64 isKindOfClass:[NSString class]]) return;
            NSData *rct = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
            NSDictionary *res = [self installOfficialPack:nm data:rct];
            if ([res[@"ok"] boolValue]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[NSNotificationCenter defaultCenter] postNotificationName:@"RYPacksChangedNotification" object:nil];
                });
            }
        }] resume];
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
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [[self rootDir] stringByAppendingPathComponent:key];
    NSError *e = nil;
    BOOL removed = YES;
    if ([fm fileExistsAtPath:dir]) removed = [fm removeItemAtPath:dir error:&e];
    // 标记 deleted：ensureBuiltinPacks 据此不再重建（彻底删除，不是禁用）
    NSMutableDictionary *st = [self stateFor:key];
    st[@"deleted"] = @YES;
    st[@"enabled"] = @NO;
    [self.states removeObjectForKey:key];   // 状态也清掉，下次 allPacks 不会重建
    [self.states setObject:@{@"deleted":@YES, @"enabled":@NO} forKey:key];
    [self saveStates];
    return removed || e == nil;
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
    NSString *base = [url.lastPathComponent stringByDeletingPathExtension];
    return [self installRCTData:[NSData dataWithContentsOfFile:tmp] baseName:base];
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

- (void)fetchOfficialPacks:(void (^)(NSArray<NSDictionary *> *packs, NSString *error, NSString *versionError))done {
    NSURLSession *s = [NSURLSession sharedSession];
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:RYOfficialRepo]
                                        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
    [[s dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data) { dispatch_async(dispatch_get_main_queue(), ^{ done(@[], err.localizedDescription ?: @"网络失败", nil); }); return; }
        NSArray *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![j isKindOfClass:[NSArray class]]) { dispatch_async(dispatch_get_main_queue(), ^{ done(@[], @"官方源返回格式错误", nil); }); return; }
        NSMutableArray *packs = [NSMutableArray array];
        for (NSDictionary *item in j) {
            NSString *nm = item[@"name"] ?: @"";
            if (![nm hasSuffix:@".rct"]) continue;
            NSString *key = [nm stringByDeletingPathExtension];
            // ★ 不用 Contents API 的 download_url（raw.githubusercontent.com 国内常不通）：
            //   用 api.github.com 同域拿 base64 content 再解码（版本清单也是这么拉的）。
            NSString *api = [NSString stringWithFormat:
                @"https://api.github.com/repos/DanMianBenMian/RyConsole/contents/ResourcePack/%@", nm];
            [packs addObject:[NSMutableDictionary dictionaryWithDictionary:@{
                @"name":nm, @"key":key, @"download":api, @"size":item[@"size"] ?: @0}]];
        }
        // 版本清单：走同一个 api.github.com 域（raw.githubusercontent.com 在国内常连不上）
        // Contents API 响应里带 base64 content，解码即得 versions.json 内容
        NSString *vurl = @"https://api.github.com/repos/DanMianBenMian/RyConsole/contents/ResourcePack/versions.json";
        NSMutableURLRequest *vreq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:vurl]
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
        [vreq setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
        [vreq setValue:@"RyConsole" forHTTPHeaderField:@"User-Agent"];
        [[s dataTaskWithRequest:vreq completionHandler:^(NSData *vd, NSURLResponse *vr, NSError *ve) {
            NSString *verr = nil;
            if (ve || !vd) {
                verr = ve.localizedDescription ?: @"版本清单请求失败";
            } else {
                NSDictionary *vj = [NSJSONSerialization JSONObjectWithData:vd options:0 error:nil];
                NSString *b64 = vj[@"content"];
                if ([b64 isKindOfClass:[NSString class]]) {
                    NSData *jd = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
                    NSDictionary *versions = [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil];
                    if ([versions isKindOfClass:[NSDictionary class]]) {
                        for (NSMutableDictionary *p in packs) {
                            NSString *ver = versions[p[@"key"]];
                            if (ver) p[@"version"] = ver;
                        }
                    } else verr = @"版本清单格式错误";
                } else verr = @"版本清单无 content 字段";
            }
            dispatch_async(dispatch_get_main_queue(), ^{ done(packs, nil, verr); });
        }] resume];
    }] resume];
}

- (NSDictionary *)installOfficialPack:(NSString *)rctName data:(NSData *)data {
    return [self installRCTData:data baseName:[rctName stringByDeletingPathExtension]];
}

// 安全安装：先解压到临时目录 + 校验 system.json，成功才原子替换目标（失败不损坏已有包）
- (NSDictionary *)installRCTData:(NSData *)data baseName:(NSString *)base {
    if (!data || data.length < 4) return @{@"ok":@NO, @"error":@"包数据为空"};
    const uint8_t *b = data.bytes;
    if (!(b[0]==0x50 && b[1]==0x4b && b[2]==0x03 && b[3]==0x04))
        return @{@"ok":@NO, @"error":@"不是有效的 .rct (zip) 文件"};

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"rct_install_%@_%d", base, (int)arc4random()]];
    [fm removeItemAtPath:tmpDir error:nil];

    NSString *zipErr = nil;
    if (![RYZipExtract unzipData:data toDirectory:tmpDir error:&zipErr])
        return @{@"ok":@NO, @"error":zipErr ?: @"解压失败"};

    NSData *jd = [NSData dataWithContentsOfFile:[tmpDir stringByAppendingPathComponent:@"system.json"]];
    NSDictionary *meta = jd ? [NSJSONSerialization JSONObjectWithData:jd options:0 error:nil] : nil;
    if (!meta[@"name"]) {
        [fm removeItemAtPath:tmpDir error:nil];
        return @{@"ok":@NO, @"error":@"system.json 缺少 name（包已丢弃，本地未改动）"};
    }

    NSString *dest = [[self rootDir] stringByAppendingPathComponent:base];
    NSString *backup = [dest stringByAppendingString:@".bak"];
    [fm removeItemAtPath:backup error:nil];
    BOOL hadOld = [fm fileExistsAtPath:dest];
    if (hadOld && ![fm moveItemAtPath:dest toPath:backup error:nil])
        return @{@"ok":@NO, @"error":@"备份旧包失败（本地未改动）"};
    if (![fm moveItemAtPath:tmpDir toPath:dest error:nil]) {
        if (hadOld) [fm moveItemAtPath:backup toPath:dest error:nil];
        return @{@"ok":@NO, @"error":@"安装移动失败（已回滚）"};
    }
    if (hadOld) [fm removeItemAtPath:backup error:nil];
    // 安装后自动启用（清掉之前的禁用/删除标记）
    NSMutableDictionary *st = [self stateFor:base];
    st[@"enabled"] = @YES;
    st[@"deleted"] = @NO;
    [self saveStates];

    return @{@"ok":@YES, @"key":base, @"name":meta[@"name"], @"version":meta[@"version"] ?: @"?",
             @"desc":meta[@"description"] ?: @""};
}

#pragma mark - JS 命令接口
static NSDictionary *ryPackDict(RYResourcePackInfo *p) {
    return @{@"key":p.key ?: @"", @"name":p.name ?: @"", @"version":p.version ?: @"?",
             @"enabled":@(p.enabled), @"bridges":p.bridges ?: @[], @"scripts":p.scripts ?: @[],
             @"bridgeStates":p.bridgeStates ?: @{}};
}
- (NSArray *)cmdPackList {
    NSMutableArray *a = [NSMutableArray array];
    for (RYResourcePackInfo *p in [self allPacks]) [a addObject:ryPackDict(p)];
    return a;
}
- (NSDictionary *)cmdPackInfo:(NSString *)key {
    RYResourcePackInfo *p = [self packForKey:key];
    return p ? ryPackDict(p) : @{@"ok":@NO, @"error":@"包不存在"};
}
- (NSDictionary *)cmdPackSet:(NSString *)key enabled:(BOOL)enabled {
    if (![self packForKey:key]) return @{@"ok":@NO, @"error":@"包不存在"};
    [self setPack:key enabled:enabled];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"RYPacksChangedNotification" object:nil];
    return @{@"ok":@YES, @"key":key, @"enabled":@(enabled)};
}
- (NSDictionary *)cmdPackRemove:(NSString *)key {
    if (![self packForKey:key]) return @{@"ok":@NO, @"error":@"包不存在"};
    BOOL ok = [self deletePack:key];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"RYPacksChangedNotification" object:nil];
    return ok ? @{@"ok":@YES, @"key":key} : @{@"ok":@NO, @"error":@"删除失败"};
}
- (NSDictionary *)cmdPackBridge:(NSString *)key bridge:(NSString *)bridge enabled:(BOOL)enabled {
    RYResourcePackInfo *p = [self packForKey:key];
    if (!p) return @{@"ok":@NO, @"error":@"包不存在"};
    if (![p.bridges containsObject:bridge]) return @{@"ok":@NO, @"error":@"桥不存在"};
    [self setBridge:bridge enabled:enabled inPack:key];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"RYPacksChangedNotification" object:nil];
    return @{@"ok":@YES, @"key":key, @"bridge":bridge, @"enabled":@(enabled)};
}
- (NSDictionary *)cmdPackImport:(NSString *)path {
    if (!path.length) return @{@"ok":@NO, @"error":@"路径为空"};
    return [self importRCT:[NSURL fileURLWithPath:path]];
}
@end
