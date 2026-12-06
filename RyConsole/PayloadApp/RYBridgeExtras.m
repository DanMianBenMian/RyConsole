//
//  RYBridgeExtras.m — V2.6.4 新增桥能力
//
#import "RYBridgeExtras.h"
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>

#pragma mark - ============================================================
#pragma mark #27 通用 C 回调 trampoline（发布 #27）
#pragma mark - ============================================================

// 固定原生 C 函数：ARM64 多传寄存器无害，按 8 参通用版承接任意回调 ABI。
// 只做「存 slot + fired++」，不做 JS→C 任意回调（那需要 JIT，分发证书沙盒拿不到页）。
static volatile uintptr_t g_cb_slots[8] = {0};
static volatile uint64_t g_cb_fired = 0;

// #28：回调内 PopString（← 帖子 #28，CGPDF 内容流真对象唯一入口）
// ★ 默认关闭（armed=0）：#27 的直接 callPtr 测试会传假参 0x1111，
//   此时调 CGPDFScannerPopString 必崩。CGPDF 场景先 callbackPopArm() 再 Scan。
static volatile uintptr_t g_cb_pop = 0;
static volatile int g_cb_pop_armed = 0;
typedef bool (*ryPopStringFn)(void *scanner, void **outString);
static ryPopStringFn ryCGPDFPopString(void) {
    static ryPopStringFn fn = NULL;
    static int tried = 0;
    if (!tried) {
        tried = 1;
        void *h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY);
        if (h) fn = (ryPopStringFn)dlsym(h, "CGPDFScannerPopString");
    }
    return fn;
}

static void ryGenericCallback(uintptr_t a0, uintptr_t a1, uintptr_t a2, uintptr_t a3,
                              uintptr_t a4, uintptr_t a5, uintptr_t a6, uintptr_t a7) {
    g_cb_slots[0] = a0; g_cb_slots[1] = a1; g_cb_slots[2] = a2; g_cb_slots[3] = a3;
    g_cb_slots[4] = a4; g_cb_slots[5] = a5; g_cb_slots[6] = a6; g_cb_slots[7] = a7;
    // ★ 回调内 pop：操作数栈只在此刻有效，扫描完就清空
    if (g_cb_pop_armed && a0 > 0x100000000ULL) {   // 门禁：挡住直接 callPtr 传的假小整数
        ryPopStringFn pop = ryCGPDFPopString();
        if (pop) {
            void *str_ref = NULL;
            if (pop((void *)a0, &str_ref) && str_ref) g_cb_pop = (uintptr_t)str_ref;
        }
    }
    __sync_fetch_and_add(&g_cb_fired, 1);
}
static NSString *ryHex(uintptr_t p) { return [NSString stringWithFormat:@"0x%016llx", (unsigned long long)p]; }
static uintptr_t ryPtr(id v) {
    if ([v isKindOfClass:[NSString class]]) {
        unsigned long long r = 0;
        NSScanner *s = [NSScanner scannerWithString:v]; [s scanHexLongLong:&r];
        return (uintptr_t)r;
    }
    if ([v isKindOfClass:[NSNumber class]]) return (uintptr_t)[v unsignedLongLongValue];
    return 0;
}

#pragma mark - ============================================================
#pragma mark #26 PAC 签名指针对象句柄表（发布 #26）
#pragma mark - ============================================================

// 关键：原生侧保存 **原始 id**（PAC 签名指针），JS 只拿整数句柄，
//       绝不把签名指针转成 hex 再还原（那是丢签名的根因）。
static NSMutableArray *g_objHandleTable = nil;   // 元素 = NSValue(pointerValue)
static NSMutableArray *g_objHandleKeep = nil;    // 并行强引用表：保活 objHandleCall 返回的真对象
static inline void ryObjTableInit(void) {
    if (!g_objHandleTable) g_objHandleTable = [[NSMutableArray alloc] init];
    if (!g_objHandleKeep) g_objHandleKeep = [[NSMutableArray alloc] init];
}
static inline NSInteger ryObjStoreRetained(id obj) {   // objHandleCall 返回值：强引用保活
    if (!obj) return 0;
    ryObjTableInit();
    [g_objHandleKeep addObject:obj];
    [g_objHandleTable addObject:[NSValue valueWithPointer:(__bridge void *)obj]];
    return (NSInteger)g_objHandleTable.count;
}
static inline NSInteger ryObjStore(id obj) {           // 外部 hex 建句柄：不 retain（未知对象）
    if (!obj) return 0;
    ryObjTableInit();
    [g_objHandleKeep addObject:[NSNull null]];         // 占位，保持下标对齐
    [g_objHandleTable addObject:[NSValue valueWithPointer:(__bridge void *)obj]];
    return (NSInteger)g_objHandleTable.count;
}
static inline id ryObjGet(NSInteger h) {
    if (h <= 0 || h > (NSInteger)g_objHandleTable.count) return nil;
    return (__bridge id)[g_objHandleTable[h - 1] pointerValue];  // 原始 id，PAC 签名保留
}
static void ryObjTableDrain(void) {
    [g_objHandleTable removeAllObjects];
    [g_objHandleKeep removeAllObjects];
}

#pragma mark - 注册
void RYInstallBridgeExtras(JSContext *ctx) {
    // ---------- #27 回调 trampoline ----------
    ctx[@"callbackAddr"] = ^NSString *(NSString *which) {
        if (![which isKindOfClass:[NSString class]] || ![which isEqualToString:@"generic"]) {
            return @"0x0000000000000000";
        }
        return ryHex((uintptr_t)&ryGenericCallback);
    };
    ctx[@"callbackState"] = ^NSDictionary *(NSNumber *clear) {
        NSMutableArray *slots = [NSMutableArray array];
        for (int i = 0; i < 8; i++) [slots addObject:ryHex(g_cb_slots[i])];
        NSDictionary *r = @{@"ok":@YES, @"slots":slots,
                            @"a":ryHex(g_cb_slots[0]), @"b":ryHex(g_cb_slots[1]),
                            @"fired":@(g_cb_fired)};
        if ([clear boolValue]) {
            for (int i = 0; i < 8; i++) g_cb_slots[i] = 0;
            g_cb_fired = 0;
        }
        return r;
    };
    ctx[@"callbackReset"] = ^NSDictionary *(void) {
        for (int i = 0; i < 8; i++) g_cb_slots[i] = 0;
        g_cb_fired = 0;
        g_cb_pop = 0;
        g_cb_pop_armed = 0;
        return @{@"ok":@YES};
    };
    // #28：arm 后才在回调内 PopString（保护 #27 假参测试不崩）
    ctx[@"callbackPopArm"] = ^NSDictionary *(NSNumber *on) {
        g_cb_pop_armed = [on boolValue] ? 1 : 0;
        g_cb_pop = 0;
        return @{@"ok":@YES, @"armed":@(g_cb_pop_armed)};
    };
    // 读回回调内 pop 到的真对象地址（读后自动清零）
    ctx[@"callbackPop"] = ^NSDictionary *(void) {
        uintptr_t p = g_cb_pop;
        g_cb_pop = 0;
        return p ? @{@"ok":@YES, @"pop":ryHex(p)} : @{@"ok":@NO, @"error":@"回调内未 pop 到对象（先 callbackPopArm(1) 并跑 CGPDF 扫描）"};
    };

    // ---------- #26 PAC 对象句柄 ----------
    // 从 hex 指针建句柄：hex → 裸指针一次，随后原生存 id（签名由 objc_msgSend 返回时才完整；
    // 若调用方传来的就是带签名 hex，那签名已在 hex 里丢了——所以推荐配 objHandleCall 用
    // objc_msgSend 的返回值直接建句柄，全程不过 hex）。
    ctx[@"objHandle"] = ^NSDictionary *(id ptrVal) {
        uintptr_t p = ryPtr(ptrVal);
        if (!p) return @{@"ok":@NO, @"error":@"ptr 为空"};
        // ★ 用 __unsafe_unretained：绝不对未知 hex 指针做 retain（解引用 isa 会崩，
        //   这正是 PAC 丢签名的后果）。对象由调用方保证有效。
        __unsafe_unretained id obj = (__bridge id)(void *)p;
        NSInteger h = ryObjStore(obj);
        return h ? @{@"ok":@YES, @"handle":@(h)} : @{@"ok":@NO, @"error":@"句柄表满"};
    };
    // 用原生 id 直接发消息（无参），返回值再存句柄 —— 全程不把签名指针转 hex 给 JS
    ctx[@"objHandleCall"] = ^NSDictionary *(NSNumber *hVal, NSString *selName) {
        NSInteger h = [hVal integerValue];
        id obj = ryObjGet(h);
        if (!obj) return @{@"ok":@NO, @"error":@"句柄无效"};
        SEL sel = NSSelectorFromString(selName);
        if (!sel) return @{@"ok":@NO, @"error":@"selector 无效"};
        if (![obj respondsToSelector:sel]) return @{@"ok":@NO, @"error":@"对象不响应该 selector"};
        // objc_msgSend 直接调用：原始 id 带签名，这正是 hex 往返会丢的东西
        IMP imp = class_getMethodImplementation(object_getClass(obj), sel);
        id (*fn)(id, SEL) = (id (*)(id, SEL))imp;
        id ret = fn(obj, sel);
        NSInteger rh = ryObjStoreRetained(ret);
        // 标量型（长度/计数）也用字符串回传，探针可读
        return @{@"ok":@YES, @"retHandle":@(rh),
                 @"ret":ret ? [NSString stringWithFormat:@"%@", ret] : @"(nil)"};
    };
    ctx[@"objHandleState"] = ^NSDictionary *(NSNumber *hVal) {
        NSInteger h = [hVal integerValue];
        id obj = ryObjGet(h);
        if (!obj) return @{@"ok":@NO, @"error":@"句柄无效"};
        return @{@"ok":@YES, @"handle":@(h), @"class":NSStringFromClass([obj class]),
                 @"desc":[obj description] ?: @"", @"count":@(g_objHandleTable.count)};
    };
    ctx[@"objHandleDrop"] = ^NSDictionary *(NSNumber *hVal) {
        NSInteger h = [hVal integerValue];
        if (h <= 0 || h > (NSInteger)g_objHandleTable.count) return @{@"ok":@NO, @"error":@"句柄无效"};
        [g_objHandleTable removeObjectAtIndex:(NSUInteger)(h - 1)];
        if (h <= (NSInteger)g_objHandleKeep.count) [g_objHandleKeep removeObjectAtIndex:(NSUInteger)(h - 1)];
        return @{@"ok":@YES, @"dropped":@(h)};
    };
    ctx[@"objHandleDrain"] = ^NSDictionary *(void) {
        ryObjTableDrain();
        return @{@"ok":@YES};
    };
}
