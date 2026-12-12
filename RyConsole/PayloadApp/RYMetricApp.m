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
    if (self) { _sessions = [NSMutableDictionary dictionary]; }
    return self;
}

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

#pragma mark - 窗口构建（红绿灯右上角 + 液态玻璃 + 标题居中）
- (UIViewController *)buildContainerFor:(RYAppSession *)s {
    UIViewController *container = [UIViewController new];
    container.view.backgroundColor = [UIColor systemBackgroundColor];
    UIViewController *hosting = s.createVC();
    [container addChildViewController:hosting];
    hosting.view.frame = CGRectMake(0, 50, container.view.bounds.size.width, container.view.bounds.size.height - 50);
    hosting.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [container.view addSubview:hosting.view];
    [hosting didMoveToParentViewController:container];

    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, container.view.bounds.size.width, 50)];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    bar.backgroundColor = [UIColor clearColor];
    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:blur];
    glass.frame = bar.bounds; glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [bar addSubview:glass];

    // 标题居中（约束，不用 center 赋值——修 iPhone 下不可见）
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = s.info.name; title.textAlignment = NSTextAlignmentCenter;
    title.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    title.textColor = [UIColor labelColor];
    [bar addSubview:title];
    [NSLayoutConstraint activateConstraints:@[
        [title.centerXAnchor constraintEqualToAnchor:bar.centerXAnchor],
        [title.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [title.leadingAnchor constraintGreaterThanOrEqualToAnchor:bar.leadingAnchor constant:90],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:bar.trailingAnchor constant:-90],
    ]];

    // 红绿灯：右上角，颜色不变（黄/红），底为液态玻璃
    NSArray *colors = @[[UIColor systemYellowColor], [UIColor systemRedColor]];
    SEL acts[] = {@selector(onMinimize:), @selector(onClose:)};
    for (int i = 0; i < 2; i++) {
        UIButton *dot = [UIButton buttonWithType:UIButtonTypeCustom];
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        dot.tag = 100 + i;
        dot.layer.cornerRadius = 11;
        dot.backgroundColor = colors[i];
        dot.layer.shadowColor = [UIColor blackColor].CGColor;
        dot.layer.shadowOpacity = 0.25; dot.layer.shadowRadius = 4; dot.layer.shadowOffset = CGSizeMake(0, 1);
        [dot addTarget:self action:acts[i] forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:dot];
        [NSLayoutConstraint activateConstraints:@[
            [dot.widthAnchor constraintEqualToConstant:22],
            [dot.heightAnchor constraintEqualToConstant:22],
            [dot.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
            [dot.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-(14 + (1 - i) * 32)],
        ]];
    }
    [container.view addSubview:bar];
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
    if (s && s.window && !s.window.hidden) return nil;
    if (!s) { s = [RYAppSession new]; s.info = info; self.sessions[key] = s; }
    NSString *err = nil;
    if (![self loadSession:s info:info err:&err]) return err;
    UIViewController *container = [self buildContainerFor:s];
    s.container = container;
    UIWindow *w = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    w.rootViewController = container;
    s.window = w; s.background = NO;
    w.hidden = NO; [w makeKeyAndVisible];
    [self animateOpen:w];
    [self refreshSwitcherBar];
    return nil;
}
- (void)onMinimize:(UIButton *)btn {
    RYAppSession *found = nil;
    for (RYAppSession *s in self.sessions.allValues) if (s.container.view == btn.superview.superview) { found = s; break; }
    if (!found) found = self.sessions.allValues.firstObject;
    [self minimizeApp:found.info.key];
}
- (void)onClose:(UIButton *)btn {
    RYAppSession *found = nil;
    for (RYAppSession *s in self.sessions.allValues) if (s.container.view == btn.superview.superview) { found = s; break; }
    if (!found) found = self.sessions.allValues.firstObject;
    [self closeApp:found.info.key];
}
- (void)minimizeApp:(NSString *)key {
    RYAppSession *s = self.sessions[key];
    if (!s || !s.window) return;
    [self animateMinimize:s.window completion:^{
        s.window.hidden = YES; s.background = YES;
        [self refreshSwitcherBar];
        [self toast:@"点屏幕右侧小白条打开多任务菜单"];
    }];
}
- (void)closeApp:(NSString *)key {
    RYAppSession *s = self.sessions[key];
    if (!s) return;
    [self animateClose:s.window completion:^{
        s.window.rootViewController = nil; s.window = nil; s.container = nil; s.background = NO;
        if (s.handle) { dlclose(s.handle); s.handle = NULL; s.createVC = NULL; s.dataFn = NULL; }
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

#pragma mark - 动画
- (void)animateOpen:(UIWindow *)w {
    w.alpha = 0; w.transform = CGAffineTransformMakeTranslation(0, 40);
    [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.6
                        options:UIViewAnimationOptionCurveEaseOut animations:^{
        w.alpha = 1; w.transform = CGAffineTransformIdentity;
    } completion:nil];
}
- (void)animateRestore:(UIWindow *)w {
    w.alpha = 0.4; w.transform = CGAffineTransformMakeScale(0.96, 0.96);
    [UIView animateWithDuration:0.28 animations:^{ w.alpha = 1; w.transform = CGAffineTransformIdentity; }];
}
- (void)animateMinimize:(UIWindow *)w completion:(void (^)(void))done {
    [UIView animateWithDuration:0.28 animations:^{
        w.alpha = 0; w.transform = CGAffineTransformMakeScale(0.82, 0.82);
    } completion:^(BOOL f) { w.transform = CGAffineTransformIdentity; if (done) done(); }];
}
- (void)animateClose:(UIWindow *)w completion:(void (^)(void))done {
    [UIView animateWithDuration:0.24 animations:^{
        w.alpha = 0; w.transform = CGAffineTransformMakeTranslation(0, 60);
    } completion:^(BOOL f) { if (done) done(); }];
}

#pragma mark - 右侧小白条（仅后台时显示）
- (void)refreshSwitcherBar {
    if ([self backgroundedKeys].count == 0) { [self hideSwitcherBar]; return; }
    if (self.barWindow) return;
    CGFloat w = 8, h = 120;
    UIWindow *bw = [[UIWindow alloc] initWithFrame:CGRectMake([UIScreen mainScreen].bounds.size.width - w,
        [UIScreen mainScreen].bounds.size.height / 2 - h / 2, w, h)];
    bw.windowLevel = UIWindowLevelAlert + 1;
    UIViewController *vc = [UIViewController new];
    UIView *v = [[UIView alloc] initWithFrame:bw.bounds];
    v.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.75];
    v.layer.cornerRadius = 4;
    v.layer.shadowColor = [UIColor blackColor].CGColor; v.layer.shadowOpacity = 0.3; v.layer.shadowRadius = 6;
    [vc.view addSubview:v];
    [v addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onBarTap)]];
    bw.rootViewController = vc; bw.hidden = NO;
    self.barWindow = bw;
}
- (void)hideSwitcherBar {
    self.barWindow.hidden = YES; self.barWindow.rootViewController = nil; self.barWindow = nil;
}
- (void)onBarTap { [self showTaskSwitcherFrom:self.presenter]; }

#pragma mark - 多任务菜单（居中横向，图标+名称）
- (void)showTaskSwitcherFrom:(UIViewController *)from {
    if (from) self.presenter = from;
    if (self.switcherWindow && !self.switcherWindow.hidden) return;
    UIWindow *w = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    w.windowLevel = UIWindowLevelAlert + 2;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    CGFloat sw = [UIScreen mainScreen].bounds.size.width;
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MIN(sw - 40, 560), 220)];
    panel.center = vc.view.center;
    panel.backgroundColor = [UIColor secondarySystemBackgroundColor];
    panel.layer.cornerRadius = 24;
    panel.layer.shadowColor = [UIColor blackColor].CGColor; panel.layer.shadowOpacity = 0.35; panel.layer.shadowRadius = 20;
    [vc.view addSubview:panel];
    UILabel *h = [[UILabel alloc] initWithFrame:CGRectMake(20, 14, panel.bounds.size.width - 40, 24)];
    h.text = @"多任务"; h.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]; h.textAlignment = NSTextAlignmentCenter;
    [panel addSubview:h];

    NSMutableArray *items = [NSMutableArray array];
    [items addObject:@{@"key":@"__ryconsole__", @"name":@"RyConsole", @"icon":@"terminal", @"color":[UIColor systemBlueColor]}];
    for (RYAppSession *s in self.sessions.allValues) {
        // 真图标（bundle 根的 <key>.png，由资源包提供）；没有则用系统 SF Symbol 占位
        UIImage *real = [UIImage imageNamed:s.info.key] ?: [UIImage imageNamed:[NSString stringWithFormat:@"AppIcons/%@", s.info.key]];
        [items addObject:@{@"key":s.info.key, @"name":s.info.name, @"icon":s.info.iconName,
                           @"color":[UIColor systemIndigoColor], @"real":real ?: [NSNull null]}];
    }
    CGFloat iw = 92, gap = 12;
    CGFloat x = (panel.bounds.size.width - (items.count * iw + (items.count - 1) * gap)) / 2;
    for (NSDictionary *it in items) {
        UIView *cell = [[UIView alloc] initWithFrame:CGRectMake(x, 56, iw, 140)];
        NSString *k = it[@"key"];
        NSInteger appIdx = 0;
        NSArray *allApps = [self allApps];
        for (NSInteger ai = 0; ai < (NSInteger)allApps.count; ai++) {
            RYAppInfo *cand = allApps[ai];
            if ([cand.key isEqualToString:k]) { appIdx = ai; break; }
        }
        cell.tag = [k isEqualToString:@"__ryconsole__"] ? 999 : 1000 + appIdx;
        [cell addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onTaskTap:)]];
        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake((iw - 56)/2, 8, 56, 56)];
        iv.contentMode = UIViewContentModeScaleAspectFit; iv.layer.cornerRadius = 13; iv.clipsToBounds = YES;
        UIImage *real = it[@"real"];
        if ([real isKindOfClass:[UIImage class]]) iv.image = real;
        else { iv.image = [UIImage systemImageNamed:it[@"icon"]]; iv.tintColor = it[@"color"]; }
        [cell addSubview:iv];
        UILabel *n = [[UILabel alloc] initWithFrame:CGRectMake(0, 74, iw, 40)];
        n.text = it[@"name"]; n.font = [UIFont systemFontOfSize:11]; n.textAlignment = NSTextAlignmentCenter;
        n.numberOfLines = 2; n.textColor = [UIColor labelColor];
        [cell addSubview:n];
        [panel addSubview:cell];
        x += iw + gap;
    }
    [vc.view addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hideSwitcher)]];
    w.rootViewController = vc; w.hidden = NO; [w makeKeyAndVisible];
    self.switcherWindow = w;
}
- (void)hideSwitcher {
    self.switcherWindow.hidden = YES; self.switcherWindow.rootViewController = nil; self.switcherWindow = nil;
}
- (void)onTaskTap:(UITapGestureRecognizer *)g {
    NSInteger tag = g.view.tag;
    if (tag == 999) {
        for (RYAppSession *s in self.sessions.allValues) if (s.window) { s.window.hidden = YES; s.background = NO; }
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

#pragma mark - 底部飘字
- (void)toast:(NSString *)msg {
    UIWindow *w = [[UIWindow alloc] initWithFrame:CGRectMake(0, [UIScreen mainScreen].bounds.size.height - 90,
        [UIScreen mainScreen].bounds.size.width, 40)];
    w.windowLevel = UIWindowLevelAlert + 3;
    UIViewController *vc = [UIViewController new]; vc.view.backgroundColor = [UIColor clearColor];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(20, 0, w.bounds.size.width - 40, 40)];
    l.text = msg; l.textAlignment = NSTextAlignmentCenter; l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    l.textColor = [UIColor whiteColor]; l.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.7];
    l.layer.cornerRadius = 20; l.clipsToBounds = YES;
    [vc.view addSubview:l];
    w.rootViewController = vc; w.hidden = NO;
    [UIView animateWithDuration:0.3 animations:^{ l.alpha = 1; } completion:^(BOOL f) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2.5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [UIView animateWithDuration:0.3 animations:^{ l.alpha = 0; } completion:^(BOOL f2) {
                w.hidden = YES; w.rootViewController = nil;
            }];
        });
    }];
}
@end
