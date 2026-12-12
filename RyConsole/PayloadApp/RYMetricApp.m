//
//  RYMetricApp.m — MetricMeasurement dylib 宿主集成（V2.6.8）
//
#import "RYMetricApp.h"
#import <dlfcn.h>
#import <objc/runtime.h>

typedef id (*RYCreateVCFn)(void);
typedef const char *(*RYProcessesJSONFn)(void);

@interface RYMetricApp ()
@property (nonatomic, assign) void *handle;
@property (nonatomic, assign) RYCreateVCFn createVC;
@property (nonatomic, assign) RYProcessesJSONFn processesJSONFn;
@property (nonatomic, strong) UIWindow *window;          // 全屏 app 窗口
@property (nonatomic, strong) UIViewController *hostVC;  // SwiftUI hosting VC
@property (nonatomic, strong) UIWindow *ballWindow;      // 悬浮球独立 window
@property (nonatomic, weak) UIViewController *presenter;
@end

@implementation RYMetricApp

+ (instancetype)shared {
    static RYMetricApp *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[RYMetricApp alloc] init]; });
    return s;
}

- (BOOL)isLoaded { return self.handle != NULL; }

#pragma mark - dylib 加载
- (BOOL)loadDylib:(NSString **)err {
    if (self.handle) return YES;
    NSString *path = [[NSBundle mainBundle] pathForResource:@"MetricMeasurementDylib" ofType:@"dylib"];
    if (!path) {
        // 也试 Frameworks/ 子目录（标准 embed 位置）
        path = [[NSBundle mainBundle] pathForResource:@"MetricMeasurementDylib"
                                              ofType:@"dylib" inDirectory:@"Frameworks"];
    }
    if (!path) { if (err) *err = @"dylib 未找到（MetricMeasurementDylib.dylib 不在 bundle）"; return NO; }
    void *h = dlopen([path fileSystemRepresentation], RTLD_NOW | RTLD_LOCAL);
    if (!h) { if (err) *err = [NSString stringWithUTF8String:dlerror()]; return NO; }
    RYCreateVCFn create = (RYCreateVCFn)dlsym(h, "MetricMeasurementCreateViewController");
    RYProcessesJSONFn pjson = (RYProcessesJSONFn)dlsym(h, "MetricMeasurementProcessesJSON");
    if (!create || !pjson) {
        dlclose(h);
        if (err) *err = @"dylib 符号缺失（CreateViewController / ProcessesJSON）";
        return NO;
    }
    self.handle = h; self.createVC = create; self.processesJSONFn = pjson;
    return YES;
}

#pragma mark - 全屏窗口 + 红绿灯
- (NSString *)openFrom:(UIViewController *)from {
    NSString *err = nil;
    if (![self loadDylib:&err]) return err;
    self.presenter = from;
    if (self.window && !self.window.hidden) return nil;   // 已开着

    // 宿主容器：顶栏（红绿灯）+ SwiftUI hosting VC
    UIViewController *container = [UIViewController new];
    container.view.backgroundColor = [UIColor systemBackgroundColor];

    UIViewController *hosting = self.createVC();
    [container addChildViewController:hosting];
    hosting.view.frame = CGRectMake(0, 44, container.view.bounds.size.width, container.view.bounds.size.height - 44);
    hosting.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [container.view addSubview:hosting.view];
    [hosting didMoveToParentViewController:container];

    // 类 Mac 红绿灯：黄（最小化）、红（关闭）
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, container.view.bounds.size.width, 44)];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    bar.backgroundColor = [UIColor secondarySystemBackgroundColor];
    [container.view addSubview:bar];
    NSArray *colors = @[[UIColor systemYellowColor], [UIColor systemRedColor]];
    SEL actions[] = {@selector(minimize), @selector(closeApp)};
    for (int i = 0; i < 2; i++) {
        UIButton *dot = [UIButton buttonWithType:UIButtonTypeCustom];
        dot.frame = CGRectMake(14 + i * 30, 12, 20, 20);
        dot.layer.cornerRadius = 10;
        dot.backgroundColor = colors[i];
        dot.tag = 100 + i;
        [dot addTarget:self action:actions[i] forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:dot];
    }
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, container.view.bounds.size.width - 120, 44)];
    title.center = CGPointMake(container.view.bounds.size.width / 2, 22);
    title.text = @"MetricMeasurement"; title.textAlignment = NSTextAlignmentCenter;
    title.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [bar addSubview:title];
    self.hostVC = container;

    UIWindow *w = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    w.rootViewController = container;
    w.hidden = NO;
    [w makeKeyAndVisible];
    self.window = w;
    [self hideBall];
    return nil;
}

#pragma mark - 最小化 / 关闭 / 悬浮球
- (void)minimize {
    self.window.hidden = YES;
    [self showBall];
}
- (void)closeApp {
    [self hideBall];
    self.window.hidden = YES;
    self.window.rootViewController = nil;
    self.window = nil;
    self.hostVC = nil;
}
- (void)restoreFromBall {
    if (!self.window) {
        // 窗口已释放（close 后不会走这条），从 presenter 重建
        NSString *err = nil;
        [self openFrom:self.presenter ?: [self topVC]];
        if (err) NSLog(@"[MetricApp] restore failed: %@", err);
    } else {
        self.window.hidden = NO;
        [self.window makeKeyAndVisible];
        [self hideBall];
    }
}
- (UIViewController *)topVC {
    UIViewController *vc = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) { vc = w.rootViewController; break; }
        if (vc) break;
    }
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}
- (void)showBall {
    if (self.ballWindow) return;
    CGFloat sz = 56;
    UIWindow *bw = [[UIWindow alloc] initWithFrame:CGRectMake([UIScreen mainScreen].bounds.size.width - sz - 16,
                                                              [UIScreen mainScreen].bounds.size.height - sz - 90, sz, sz)];
    bw.windowLevel = UIWindowLevelAlert + 1;
    UIButton *ball = [UIButton buttonWithType:UIButtonTypeCustom];
    ball.frame = bw.bounds;
    ball.layer.cornerRadius = sz / 2;
    ball.backgroundColor = [UIColor systemBlueColor];
    ball.layer.shadowColor = [UIColor blackColor].CGColor;
    ball.layer.shadowOpacity = 0.3; ball.layer.shadowRadius = 8; ball.layer.shadowOffset = CGSizeMake(0, 3);
    [ball setImage:[UIImage systemImageNamed:@"stethoscope"] forState:UIControlStateNormal];
    ball.tintColor = [UIColor whiteColor];
    [ball addTarget:self action:@selector(restoreFromBall) forControlEvents:UIControlEventTouchUpInside];
    // 拖拽
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragBall:)];
    [ball addGestureRecognizer:pan];
    bw.rootViewController = [UIViewController new];
    [bw.rootViewController.view addSubview:ball];
    bw.hidden = NO;
    self.ballWindow = bw;
}
- (void)dragBall:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:self.ballWindow];
    CGPoint c = self.ballWindow.center;
    c.x += t.x; c.y += t.y;
    self.ballWindow.center = c;
    [g setTranslation:CGPointZero inView:self.ballWindow];
}
- (void)hideBall {
    self.ballWindow.hidden = YES;
    self.ballWindow.rootViewController = nil;
    self.ballWindow = nil;
}

#pragma mark - CLI 数据
- (NSString *)processesJSON {
    NSString *err = nil;
    if (![self loadDylib:&err]) return err;
    const char *c = self.processesJSONFn();
    return c ? [NSString stringWithUTF8String:c] : @"{\"ok\":false,\"error\":\"null-json\"}";
}
@end
