//
//  RYMetricApp.m — 内嵌 dylib App 宿主（V2.6.9）
//
#import "RYMetricApp.h"
#import <dlfcn.h>
#import <objc/runtime.h>

typedef id (*RYCreateVCFn)(void);
typedef const char *(*RYDataFn)(void);

#pragma mark - RYAppInfo
@implementation RYAppInfo
@end

#pragma mark - 会话
@interface RYAppSession : NSObject
@property (nonatomic, strong) RYAppInfo *info;
@property (nonatomic, assign) void *handle;
@property (nonatomic, assign) RYCreateVCFn createVC;
@property (nonatomic, assign) RYDataFn dataFn;
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) UIViewController *container;
@property (nonatomic, assign) BOOL background;
@end
@implementation RYAppSession
@end

@interface RYMetricApp ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, RYAppSession *> *sessions;
@property (nonatomic, strong) UIWindow *barWindow;
@property (nonatomic, strong) UIWindow *switcherWindow;
@property (nonatomic, strong) NSTimer *barCheckTimer;
@property (nonatomic, assign) CGRect lastBarFrame;
@property (nonatomic, weak) UIViewController *presenter;
@end

@implementation RYMetricApp

+ (instancetype)shared {
    static RYMetricApp *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[RYMetricApp alloc] init]; });
    return s;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _sessions = [NSMutableDictionary dictionary];
        // 窗口/方向变化时即时重算白条位置
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onHostGeometryChanged)
            name:UIDeviceOrientationDidChangeNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onHostGeometryChanged)
            name:UIApplicationDidChangeStatusBarFrameNotification object:nil];
    }
    return self;
}
- (void)onHostGeometryChanged { [self refreshSwitcherBar]; }

#pragma mark - App 注册表（数据驱动）
- (NSArray<RYAppInfo *> *)allApps {
    NSMutableArray *a = [NSMutableArray array];
    RYAppInfo *m = [RYAppInfo new];
    m.key = @"metric"; m.name = @"MetricMeasurement";
    m.dylibName = @"MetricMeasurementDylib"; m.createSymbol = @"MetricMeasurementCreateViewController";
    m.dataSymbol = @"MetricMeasurementProcessesJSON"; m.iconName = @"waveform.path.ecg";
    m.minOS = @"26.0"; m.maxOS = nil;
    m.detail = @"非越狱全进程 CPU/内存监控（私有 MetricMeasurement.framework trace）";
    [a addObject:m];
    RYAppInfo *c = [RYAppInfo new];
    c.key = @"coremedia"; c.name = @"CoreMedia PoC";
    c.dylibName = @"CoreMediaPoC"; c.createSymbol = @"CoreMediaPoCCreateViewController";
    c.dataSymbol = @"CoreMediaPoCResultJSON"; c.iconName = @"doc.badge.gearshape";
    c.minOS = @"26.5"; c.maxOS = @"27.0.1";
    c.detail = @"CVE-2026-112706 CoreMedia bytestream XPC 沙盒 fd 泄露 PoC（产物自动落盘）";
    [a addObject:c];
    return a;
}
- (RYAppInfo *)appByKey:(NSString *)key {
    for (RYAppInfo *i in [self allApps]) if ([i.key isEqualToString:key]) return i;
    return nil;
}
static NSArray<NSNumber *> *ryVerParts(NSString *v) {
    NSMutableArray *r = [NSMutableArray array];
    for (NSString *s in [v componentsSeparatedByString:@"."]) [r addObject:@([s integerValue])];
    while (r.count < 3) [r addObject:@0];
    return r;
}
static NSComparisonResult ryVerCmp(NSString *a, NSString *b) {
    NSArray *x = ryVerParts(a), *y = ryVerParts(b);
    for (int i = 0; i < 3; i++) {
        NSInteger d = [x[i] integerValue] - [y[i] integerValue];
        if (d != 0) return d < 0 ? NSOrderedAscending : NSOrderedDescending;
    }
    return NSOrderedSame;
}
- (BOOL)appApplicable:(RYAppInfo *)info {
    NSString *cur = [UIDevice currentDevice].systemVersion;
    if (info.minOS && ryVerCmp(cur, info.minOS) == NSOrderedAscending) return NO;
    if (info.maxOS && ryVerCmp(cur, info.maxOS) == NSOrderedDescending) return NO;
    return YES;
}
- (NSArray<RYAppInfo *> *)applicableApps {
    return [[self allApps] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(RYAppInfo *i, NSDictionary *_) {
        return [self appApplicable:i];
    }]];
}

#pragma mark - dylib 加载
- (BOOL)loadSession:(RYAppSession *)s info:(RYAppInfo *)info err:(NSString **)err {
    if (s.handle) return YES;
    NSString *path = [[NSBundle mainBundle] pathForResource:info.dylibName ofType:@"dylib"];
    if (!path) path = [[NSBundle mainBundle] pathForResource:info.dylibName ofType:@"dylib" inDirectory:@"Frameworks"];
    if (!path) { if (err) *err = [NSString stringWithFormat:@"%@.dylib 未找到", info.dylibName]; return NO; }
    void *h = dlopen([path fileSystemRepresentation], RTLD_NOW | RTLD_LOCAL);
    if (!h) { if (err) *err = [NSString stringWithUTF8String:dlerror()]; return NO; }
    s.createVC = (RYCreateVCFn)dlsym(h, [info.createSymbol UTF8String]);
    if (info.dataSymbol) s.dataFn = (RYDataFn)dlsym(h, [info.dataSymbol UTF8String]);
    if (!s.createVC) { dlclose(h); if (err) *err = @"createVC 符号缺失"; return NO; }
    s.handle = h;
    return YES;
}

#pragma mark - 红绿灯按钮动作
- (RYAppSession *)frontSession {
    for (RYAppSession *s in self.sessions.allValues)
        if (!s.background && s.window && !s.window.hidden) return s;
    return self.sessions.allValues.firstObject;
}
- (void)onMinimize:(UIButton *)btn {
    RYAppSession *s = [self frontSession];
    if (s) [self minimizeApp:s.info.key];
}
- (void)onClose:(UIButton *)btn {
    RYAppSession *s = [self frontSession];
    if (s) [self closeApp:s.info.key];
}

#pragma mark - 窗口构建（中性灰顶栏 + 标题 + 右上角红绿灯）
- (UIViewController *)buildContainerFor:(RYAppSession *)s {
    UIViewController *container = [UIViewController new];
    container.view.backgroundColor = [UIColor systemBackgroundColor];
    UIViewController *hosting = s.createVC();
    // CoreMedia PoC 源码自带 .preferredColorScheme(.dark) + 硬编码黑底，强制 dark 保证面板/文字配色正确
    if ([s.info.key isEqualToString:@"coremedia"]) {
        container.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        hosting.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    }
    [container addChildViewController:hosting];
    hosting.view.translatesAutoresizingMaskIntoConstraints = NO;
    [container.view addSubview:hosting.view];
    [NSLayoutConstraint activateConstraints:@[
        [hosting.view.topAnchor constraintEqualToAnchor:container.view.topAnchor constant:50],
        [hosting.view.leadingAnchor constraintEqualToAnchor:container.view.leadingAnchor],
        [hosting.view.trailingAnchor constraintEqualToAnchor:container.view.trailingAnchor],
        [hosting.view.bottomAnchor constraintEqualToAnchor:container.view.bottomAnchor],
    ]];
    [hosting didMoveToParentViewController:container];

    // 顶栏：中性灰（固定深灰半透明 + Dark blur，浅色/深色系统下都适用，不与黑底撞色）
    UIView *bar = [UIView new];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleDark];
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:blur];
    glass.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:glass];
    UIView *tint = [UIView new];
    tint.translatesAutoresizingMaskIntoConstraints = NO;
    tint.backgroundColor = [UIColor colorWithWhite:0.32 alpha:0.42];   // 中性灰
    [bar addSubview:tint];
    [NSLayoutConstraint activateConstraints:@[
        [glass.topAnchor constraintEqualToAnchor:bar.topAnchor], [glass.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [glass.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor], [glass.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
        [tint.topAnchor constraintEqualToAnchor:bar.topAnchor], [tint.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
        [tint.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor], [tint.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor],
    ]];

    // App 标题居中
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = s.info.name; title.textAlignment = NSTextAlignmentCenter;
    title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    title.textColor = [UIColor whiteColor];
    [bar addSubview:title];
    [NSLayoutConstraint activateConstraints:@[
        [title.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor],
        [title.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [title.leadingAnchor constraintGreaterThanOrEqualToAnchor:bar.leadingAnchor constant:90],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:bar.trailingAnchor constant:-90],
    ]];

    // 红绿灯：右上角，直接放顶栏（无胶囊包裹），颜色不变：黄=最小化 红=关闭
    NSArray *colors = @[[UIColor systemYellowColor], [UIColor systemRedColor]];
    SEL acts[] = {@selector(onMinimize:), @selector(onClose:)};
    for (int i = 0; i < 2; i++) {
        UIButton *dot = [UIButton buttonWithType:UIButtonTypeCustom];
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        dot.tag = 100 + i;
        dot.layer.cornerRadius = 10;
        dot.backgroundColor = colors[i];
        [dot addTarget:self action:acts[i] forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:dot];
        [NSLayoutConstraint activateConstraints:@[
            [dot.widthAnchor constraintEqualToConstant:20],
            [dot.heightAnchor constraintEqualToConstant:20],
            [dot.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
            [dot.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-(14 + (1 - i) * 30)],
        ]];
    }
    [container.view addSubview:bar];
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:container.view.topAnchor],
        [bar.leadingAnchor constraintEqualToAnchor:container.view.leadingAnchor],
        [bar.trailingAnchor constraintEqualToAnchor:container.view.trailingAnchor],
        [bar.heightAnchor constraintEqualToConstant:50],
    ]];
    return container;
}

#pragma mark - 打开 / 恢复（后台点击=恢复不重启）
- (NSString *)openApp:(NSString *)key from:(UIViewController *)from {
    RYAppInfo *info = [self appByKey:key];
    if (!info) return @"未知 App";
    if (from) self.presenter = from;
    RYAppSession *s = self.sessions[key];
    if (s && s.background && s.window) {
        s.window.hidden = NO; s.background = NO;
        [s.window makeKeyAndVisible];
        [self animateRestore:s.window];
        [self refreshSwitcherBar]; [self hideSwitcher];
        return nil;
    }
    if (s && s.window && !s.window.hidden) {
        // ★ 已前台但可能被别的窗口压住：置于顶端
        [s.window makeKeyAndVisible];
        [self hideSwitcher];
        return nil;
    }
    if (!s) { s = [RYAppSession new]; s.info = info; self.sessions[key] = s; }
    NSString *err = nil;
    if (![self loadSession:s info:info err:&err]) return err;
    UIViewController *container = [self buildContainerFor:s];
    s.container = container;
    UIWindow *w = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    w.tag = 8899;   // 标记：内嵌 App 窗口（hostFrame 定位时排除）
    if ([key isEqualToString:@"coremedia"]) w.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    w.rootViewController = container;
    s.window = w; s.background = NO;
    w.hidden = NO; [w makeKeyAndVisible];
    [self animateOpen:w];
    [self refreshSwitcherBar];
    return nil;
}
- (void)minimizeApp:(NSString *)key {
    RYAppSession *s = self.sessions[key];
    if (!s || !s.window) return;
    [self animateMinimize:s.window completion:^{
        s.window.hidden = YES; s.background = YES;
        [self refreshSwitcherBar];
    }];
}
- (void)closeApp:(NSString *)key {
    RYAppSession *s = self.sessions[key];
    if (!s) return;
    [self animateClose:s.window completion:^{
        s.window.rootViewController = nil; s.window = nil; s.container = nil; s.background = NO;
        // ★ 不 dlclose：SwiftUI/@State 对象可能仍被闭包引用，dlclose 会野指针闪退。
        //   handle 常驻内存（几百 KB），下次 open 直接复用，稳定优先。
        [self.sessions removeObjectForKey:key];
        [self refreshSwitcherBar];
    }];
}
- (NSArray<NSString *> *)backgroundedKeys {
    NSMutableArray *a = [NSMutableArray array];
    for (RYAppSession *s in self.sessions.allValues) if (s.background) [a addObject:s.info.key];
    return a;
}
- (BOOL)isAppOpened:(NSString *)key { return self.sessions[key] != nil; }
- (NSString *)dataForApp:(NSString *)key {
    RYAppSession *s = self.sessions[key];
    NSString *err = nil;
    if (!s) { s = [RYAppSession new]; s.info = [self appByKey:key]; self.sessions[key] = s; }
    if (!s.dataFn) {
        if (![self loadSession:s info:s.info err:&err]) return err;
        if (!s.dataFn) return @"{\"ok\":false,\"error\":\"该 App 无数据命令\"}";
    }
    const char *c = s.dataFn();
    return c ? [NSString stringWithUTF8String:c] : @"{\"ok\":false,\"error\":\"null-json\"}";
}

- (NSString *)runCoreMediaPoCAtPath:(NSString *)path {
    RYAppSession *s = self.sessions[@"coremedia"];
    NSString *err = nil;
    if (!s) { s = [RYAppSession new]; s.info = [self appByKey:@"coremedia"]; self.sessions[@"coremedia"] = s; }
    if (![self loadSession:s info:s.info err:&err]) return err;
    typedef const char *(*RYRunFn)(const char *);
    RYRunFn run = (RYRunFn)dlsym(s.handle, "CoreMediaPoCRun");
    if (!run) return @"{\"ok\":false,\"error\":\"CoreMediaPoCRun 符号缺失（dylib 版本旧）\"}";
    const char *c = run([path UTF8String]);
    return c ? [NSString stringWithUTF8String:c] : @"{\"ok\":false,\"error\":\"null-json\"}";
}

#pragma mark - 宿主窗口 frame（非全屏/Stage Manager 下白条要贴在窗口内，不是屏幕边缘）
- (CGRect)hostFrame {
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:[UIWindowScene class]]) continue;
        UIWindow *best = nil;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) {
            if (w.hidden || !w.rootViewController) continue;
            if (w == self.barWindow || w == self.switcherWindow) continue;
            if (w.tag == 8899) continue;                       // 内嵌 App 窗口
            if (w.windowLevel != UIWindowLevelNormal) continue; // 只取普通层级（宿主主窗口）
            if (!best || w.frame.size.width * w.frame.size.height > best.frame.size.width * best.frame.size.height)
                best = w;
        }
        if (best) return best.frame;
    }
    return [UIScreen mainScreen].bounds;   // 兜底
}

#pragma mark - 动画（0.6s 非线性）
// 白条中心点（打开/最小化动画的起止位置）
- (CGPoint)barCenter {
    CGRect b = [self hostFrame];
    return CGPointMake(CGRectGetMaxX(b) - 14, CGRectGetMidY(b));
}
- (void)animateOpen:(UIWindow *)w {
    // 从小白条位置飞出 → 全屏（0.6s 非线性 spring）
    CGPoint bc = [self barCenter];
    CGPoint sc = CGPointMake(w.bounds.size.width / 2, w.bounds.size.height / 2);
    CGFloat tx = bc.x - sc.x, ty = bc.y - sc.y;
    w.alpha = 0;
    w.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.04, 0.04),
                                          CGAffineTransformMakeTranslation(tx, ty));
    [UIView animateWithDuration:0.6 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.5
                        options:UIViewAnimationOptionCurveEaseOut animations:^{
        w.alpha = 1; w.transform = CGAffineTransformIdentity;
    } completion:nil];
}
- (void)animateRestore:(UIWindow *)w {
    // 恢复：同打开，从白条飞出（0.6s）
    [self animateOpen:w];
}
- (void)animateMinimize:(UIWindow *)w completion:(void (^)(void))done {
    // 从全屏飞入小白条（0.6s 非线性 easeIn）
    CGPoint bc = [self barCenter];
    CGPoint sc = CGPointMake(w.bounds.size.width / 2, w.bounds.size.height / 2);
    CGFloat tx = bc.x - sc.x, ty = bc.y - sc.y;
    [UIView animateWithDuration:0.6 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.3
                        options:UIViewAnimationOptionCurveEaseIn animations:^{
        w.alpha = 0;
        w.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.04, 0.04),
                                              CGAffineTransformMakeTranslation(tx, ty));
    } completion:^(BOOL f) { w.transform = CGAffineTransformIdentity; if (done) done(); }];
}
- (void)animateClose:(UIWindow *)w completion:(void (^)(void))done {
    // 向中间收紧渐隐（0.6s 非线性）
    [UIView animateWithDuration:0.6 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0.4
                        options:UIViewAnimationOptionCurveEaseInOut animations:^{
        w.alpha = 0; w.transform = CGAffineTransformMakeScale(0.45, 0.45);
    } completion:^(BOOL f) { if (done) done(); }];
}

#pragma mark - 右侧小白条（有 App 打开时显示；iPhone 隐藏）
- (CGRect)barFrameForHost:(CGRect)sb {
    CGFloat touchW = 28, h = 160;   // 触发区加宽 28pt，肉眼白条仍 8pt
    return CGRectMake(CGRectGetMaxX(sb) - touchW, CGRectGetMidY(sb) - h / 2, touchW, h);
}
// 轻量监测：白条显示期间每 0.25s 检查宿主窗口 frame，变化就更新（覆盖分屏/Stage Manager resize）
- (void)startBarMonitor {
    if (self.barCheckTimer) return;
    self.lastBarFrame = [self barFrameForHost:[self hostFrame]];
    self.barCheckTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self
        selector:@selector(tickBarFrame:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.barCheckTimer forMode:UITrackingRunLoopMode];
}
- (void)stopBarMonitor {
    [self.barCheckTimer invalidate]; self.barCheckTimer = nil;
}
- (void)tickBarFrame:(NSTimer *)t {
    if (!self.barWindow) { [self stopBarMonitor]; return; }
    CGRect f = [self barFrameForHost:[self hostFrame]];
    if (!CGRectEqualToRect(f, self.lastBarFrame)) {
        self.lastBarFrame = f;
        self.barWindow.frame = f;   // 子 view 用相对 bounds，无需改
    }
}
- (void)refreshSwitcherBar {
    // ★ 有前台或后台 App 就显示（除了 RyConsole 本身——sessions 只含内嵌 App）
    if (self.sessions.count == 0) { [self hideSwitcherBar]; return; }
    CGRect sb = [self hostFrame];   // ★ 贴宿主窗口，不是整屏
    CGRect bf = [self barFrameForHost:sb];
    // 已存在：实时重算 frame（窗口变化后不再错位）
    if (self.barWindow) {
        self.lastBarFrame = bf;
        self.barWindow.frame = bf;
        [self startBarMonitor];
        return;
    }
    // 触发区加宽到 28pt（肉眼白条仍 8pt，居中），高度 160
    CGFloat touchW = 28, h = 160;
    UIWindow *bw = [[UIWindow alloc] initWithFrame:bf];
    bw.windowLevel = UIWindowLevelAlert + 1;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = [UIColor clearColor];
    // 视觉白条：8pt 宽，贴在触发区右缘
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(touchW - 8, 20, 8, h - 40)];
    v.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.75];
    v.layer.cornerRadius = 4;
    v.layer.shadowColor = [UIColor blackColor].CGColor; v.layer.shadowOpacity = 0.3; v.layer.shadowRadius = 6;
    [vc.view addSubview:v];
    // 整块触发区都可点（透明 view 覆盖）
    UIView *hit = [[UIView alloc] initWithFrame:bw.bounds];
    hit.backgroundColor = [UIColor clearColor];
    [hit addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onBarTap)]];
    [vc.view addSubview:hit];
    bw.rootViewController = vc; bw.hidden = NO;
    self.barWindow = bw;
    [self startBarMonitor];
}
- (void)hideSwitcherBar {
    [self stopBarMonitor];
    self.barWindow.hidden = YES; self.barWindow.rootViewController = nil; self.barWindow = nil;
}
- (void)onBarTap { [self showTaskSwitcherFrom:self.presenter]; }

#pragma mark - 多任务菜单（纵向、贴近白条）
- (void)showTaskSwitcherFrom:(UIViewController *)from {
    if (from) self.presenter = from;
    if (self.switcherWindow && !self.switcherWindow.hidden) return;
    CGRect sb = [self hostFrame];   // ★ 菜单在宿主窗口内，贴近白条
    UIWindow *w = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    w.windowLevel = UIWindowLevelAlert + 2;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.35];
    [vc.view addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hideSwitcher)]];

    // 条目：RyConsole + 已打开的 App（未打开不显示）
    NSMutableArray *items = [NSMutableArray array];
    [items addObject:@{@"key":@"__ryconsole__", @"name":@"RyConsole", @"icon":@"terminal", @"color":[UIColor systemBlueColor]}];
    for (RYAppSession *s in self.sessions.allValues) {
        [items addObject:@{@"key":s.info.key, @"name":s.info.name, @"icon":s.info.iconName,
                           @"color":[UIColor systemIndigoColor]}];
    }
    CGFloat cw = 132, ch = 74, gap = 10;
    CGFloat panelW = cw + 24;
    CGFloat panelH = items.count * ch + (items.count - 1) * gap + 46;
    // 贴近右侧白条：面板右缘距屏右 44（白条触发区右侧），垂直居中
    CGFloat px = CGRectGetMaxX(sb) - 44 - panelW;
    CGFloat py = CGRectGetMidY(sb) - panelH / 2;
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(px, py, panelW, panelH)];
    panel.backgroundColor = [UIColor secondarySystemBackgroundColor];
    panel.layer.cornerRadius = 22;
    panel.layer.shadowColor = [UIColor blackColor].CGColor; panel.layer.shadowOpacity = 0.35; panel.layer.shadowRadius = 18;
    [panel addGestureRecognizer:[[UIGestureRecognizer alloc] initWithTarget:self action:nil]]; // 吞掉点击，避免误关
    [vc.view addSubview:panel];
    UILabel *h = [[UILabel alloc] initWithFrame:CGRectMake(12, 12, panelW - 24, 22)];
    h.text = @"多任务"; h.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    h.textAlignment = NSTextAlignmentCenter; h.textColor = [UIColor labelColor];
    [panel addSubview:h];
    CGFloat y = 44;
    for (NSDictionary *it in items) {
        NSString *k = it[@"key"];
        NSInteger appIdx = 0;
        NSArray *allApps = [self allApps];
        for (NSInteger ai = 0; ai < (NSInteger)allApps.count; ai++) {
            if ([((RYAppInfo *)allApps[ai]).key isEqualToString:k]) { appIdx = ai; break; }
        }
        UIView *cell = [[UIView alloc] initWithFrame:CGRectMake(12, y, cw, ch)];
        cell.tag = [k isEqualToString:@"__ryconsole__"] ? 999 : 1000 + appIdx;
        cell.backgroundColor = [UIColor tertiarySystemBackgroundColor];
        cell.layer.cornerRadius = 14;
        [cell addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTaskTap:)]];
        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(10, 12, 32, 32)];
        iv.image = [UIImage systemImageNamed:it[@"icon"]]; iv.tintColor = it[@"color"];
        [cell addSubview:iv];
        UILabel *n = [[UILabel alloc] initWithFrame:CGRectMake(50, 12, cw - 60, 50)];
        n.text = it[@"name"]; n.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        n.textColor = [UIColor labelColor]; n.numberOfLines = 2;
        [cell addSubview:n];
        [panel addSubview:cell];
        y += ch + gap;
    }
    w.rootViewController = vc; w.hidden = NO; [w makeKeyAndVisible];
    self.switcherWindow = w;
}
- (void)hideSwitcher {
    self.switcherWindow.hidden = YES; self.switcherWindow.rootViewController = nil; self.switcherWindow = nil;
}
- (void)onTaskTap:(UITapGestureRecognizer *)g {
    NSInteger tag = g.view.tag;
    if (tag == 999) {
        // ★ 最小化所有窗口（保留后台，不杀进程）
        for (RYAppSession *s in self.sessions.allValues) {
            if (s.window) {
                s.window.hidden = YES;
                s.background = YES;   // 保留后台，白条仍在
            }
        }
        [self refreshSwitcherBar];
    } else {
        NSInteger idx = tag - 1000;
        NSArray *all = [self allApps];
        if (idx >= 0 && idx < (NSInteger)all.count) {
            RYAppInfo *chosen = all[idx];
            [self openApp:chosen.key from:self.presenter];
        }
    }
    [self hideSwitcher];
}
@end
