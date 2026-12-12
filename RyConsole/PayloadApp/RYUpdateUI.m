//
//  RYUpdateUI.m — 软件更新检查 / 更新日志 / 软件更新浮窗 / 启动横幅（V2.6.8）
//
#import "RYUpdateUI.h"

static NSString * const RYReleaseAPI = @"https://api.github.com/repos/DanMianBenMian/RyConsole/releases/latest";
static NSString * const RYSoftwareHome = @"https://danmianbenmian.github.io/ryconsole-autorun.html";

// 本次版本更新内容（离线内置，供「更新日志」显示）
static NSString * const RYChangelog =
    @"V2.6.8 (build 91) — 2026-12-12\n\n"
    "• 新增：内嵌 MetricMeasurement（非越狱全进程 CPU/内存监控），资源页「App」段打开\n"
    "• 新增：全屏窗口类 Mac 红绿灯（最小化/关闭）+ 诊断悬浮球可再开\n"
    "• 新增 CLI：mmProcesses({search,sort,limit}) 只回数据；mmOpen() 开 GUI\n"
    "• 能力：V2.6.4–V2.6.7 桥修复链（PAC 对象句柄 / 回调 trampoline + callbackPop / callPtr 保活 / void opts）\n"
    "• 文档：bridge_help v2.0；检查更新显示 Release 说明，离线时用本内置日志\n\n"
    "—— Ryan ⚡";

@implementation RYUpdateInfo
@end

#pragma mark - 版本比较（x.y.z 数值）
static BOOL ryVerOlder(NSString *a, NSString *b) {
    NSArray *x = [a componentsSeparatedByString:@"."], *y = [b componentsSeparatedByString:@"."];
    for (NSUInteger i = 0; i < 3; i++) {
        NSInteger xi = i < x.count ? [x[i] integerValue] : 0;
        NSInteger yi = i < y.count ? [y[i] integerValue] : 0;
        if (xi != yi) return xi < yi;
    }
    return NO;
}
static NSString *ryLocalVersion(void) {
    return [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"0.0.0";
}
static NSString *ryLocalBuild(void) {
    return [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"0";
}

#pragma mark - 检查更新
@implementation RYUpdateChecker
+ (void)checkWithCompletion:(void (^)(RYUpdateInfo *, NSString *))done {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:RYReleaseAPI]
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:15];
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [req setValue:@"RyConsole" forHTTPHeaderField:@"User-Agent"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        if (!d || e) {
            dispatch_async(dispatch_get_main_queue(), ^{ done(nil, e.localizedDescription ?: @"网络失败"); });
            return;
        }
        NSDictionary *j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        NSString *tag = j[@"tag_name"] ?: @"";          // RyConsole-iPad-v263
        NSString *name = j[@"name"] ?: @"";             // RyConsole V2.6.3 (build 86)
        NSString *notes = j[@"body"] ?: @"";
        // 从 tag 提取版本号：找最后一个 v 后面的数字串
        NSString *ver = @"";
        NSRange vr = [tag rangeOfString:@"v" options:NSBackwardsSearch];
        if (vr.location != NSNotFound) {
            NSString *tail = [tag substringFromIndex:vr.location + 1];
            NSArray *parts = [tail componentsSeparatedByString:@"."];
            if (parts.count >= 2) ver = tail;
            else if (tail.length >= 3) {  // v263 → 2.6.3
                ver = [NSString stringWithFormat:@"%c.%c.%c", [tail characterAtIndex:0],
                       [tail characterAtIndex:1], [tail characterAtIndex:2]];
            }
        }
        if (!ver.length) {  // 从 name 里 V2.6.3 兜底
            NSRange vv = [name rangeOfString:@"V"];
            if (vv.location != NSNotFound) {
                NSString *tail = [name substringFromIndex:vv.location + 1];
                NSRange sp = [tail rangeOfString:@" "];
                ver = sp.location != NSNotFound ? [tail substringToIndex:sp.location] : tail;
            }
        }
        NSString *build = @"?";
        NSRange br = [name rangeOfString:@"build "];
        if (br.location != NSNotFound) {
            NSString *tail = [name substringFromIndex:br.location + 6];
            NSRange cp = [tail rangeOfString:@")"];
            build = cp.location != NSNotFound ? [tail substringToIndex:cp.location] : tail;
        }
        RYUpdateInfo *info = [RYUpdateInfo new];
        info.version = ver.length ? ver : @"?";
        info.build = build;
        info.notes = notes;
        info.hasUpdate = ver.length > 0 && ryVerOlder(ryLocalVersion(), ver);
        dispatch_async(dispatch_get_main_queue(), ^{ done(info, nil); });
    }] resume];
}
@end

#pragma mark - 通用工具
static void ryOpenHome(UIViewController *from) {
    NSURL *u = [NSURL URLWithString:RYSoftwareHome];
    if ([[UIApplication sharedApplication] canOpenURL:u])
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
}
static UIViewController *ryTopVC(void) {
    UIViewController *vc = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) { vc = w.rootViewController; break; }
        if (vc) break;
    }
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

#pragma mark - 软件更新浮窗
@interface RYSoftwareUpdateVC : UIViewController
@property (nonatomic, strong) UIActivityIndicatorView *spin;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) UITextView *notes;
@property (nonatomic, strong) UIButton *goBtn;
@end
@implementation RYSoftwareUpdateVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"软件更新";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭"
        style:UIBarButtonItemStylePlain target:self action:@selector(close)];

    self.spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spin.translatesAutoresizingMaskIntoConstraints = NO;
    self.status = [[UILabel alloc] init];
    self.status.translatesAutoresizingMaskIntoConstraints = NO;
    self.status.text = @"正在检查更新…";
    self.status.font = [UIFont systemFontOfSize:14];
    self.status.textColor = [UIColor secondaryLabelColor];
    self.status.textAlignment = NSTextAlignmentCenter;
    self.notes = [[UITextView alloc] init];
    self.notes.translatesAutoresizingMaskIntoConstraints = NO;
    self.notes.font = [UIFont systemFontOfSize:13];
    self.notes.textColor = [UIColor labelColor];
    self.notes.backgroundColor = [UIColor secondarySystemBackgroundColor];
    self.notes.layer.cornerRadius = 10;
    self.notes.editable = NO;
    self.notes.hidden = YES;
    self.goBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.goBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.goBtn setTitle:@"前往查看" forState:UIControlStateNormal];
    self.goBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    self.goBtn.backgroundColor = [UIColor systemBlueColor];
    [self.goBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.goBtn.layer.cornerRadius = 12;
    self.goBtn.hidden = YES;
    [self.goBtn addTarget:self action:@selector(go) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.spin]; [self.view addSubview:self.status];
    [self.view addSubview:self.notes]; [self.view addSubview:self.goBtn];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.spin.topAnchor constraintEqualToAnchor:g.topAnchor constant:40],
        [self.spin.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.status.topAnchor constraintEqualToAnchor:self.spin.bottomAnchor constant:14],
        [self.status.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:20],
        [self.status.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-20],
        [self.notes.topAnchor constraintEqualToAnchor:self.status.bottomAnchor constant:20],
        [self.notes.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:20],
        [self.notes.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-20],
        [self.notes.bottomAnchor constraintEqualToAnchor:self.goBtn.topAnchor constant:-20],
        [self.goBtn.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:20],
        [self.goBtn.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-20],
        [self.goBtn.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-30],
        [self.goBtn.heightAnchor constraintEqualToConstant:44],
    ]];
    [self.spin startAnimating];
    __weak typeof(self) ws = self;
    [RYUpdateChecker checkWithCompletion:^(RYUpdateInfo *info, NSString *error) {
        [ws.spin stopAnimating]; ws.spin.hidden = YES;
        if (!info) {
            ws.status.text = [NSString stringWithFormat:@"检查失败：%@", error ?: @"未知错误"];
            return;
        }
        if (info.hasUpdate) {
            ws.status.text = [NSString stringWithFormat:@"有更新可用 · v%@ (build %@)", info.version, info.build];
            ws.notes.text = info.notes.length ? info.notes : RYChangelog;
            ws.notes.hidden = NO;
            ws.goBtn.hidden = NO;
        } else {
            ws.status.text = [NSString stringWithFormat:@"已是最新版本 · v%@", ryLocalVersion()];
            ws.notes.text = RYChangelog;
            ws.notes.hidden = NO;
        }
    }];
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)go { ryOpenHome(self); }
@end

void RYPresentSoftwareUpdate(UIViewController *from) {
    UIViewController *base = from ?: ryTopVC();
    RYSoftwareUpdateVC *vc = [RYSoftwareUpdateVC new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [base presentViewController:nav animated:YES completion:nil];
}

#pragma mark - 更新日志
@interface RYChangelogVC : UIViewController
@end
@implementation RYChangelogVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"更新日志";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭"
        style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    UITextView *tv = [[UITextView alloc] initWithFrame:self.view.bounds];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.font = [UIFont systemFontOfSize:14];
    tv.textColor = [UIColor labelColor];
    tv.backgroundColor = [UIColor systemBackgroundColor];
    tv.editable = NO;
    tv.text = RYChangelog;
    [self.view addSubview:tv];
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
@end
void RYPresentChangelog(UIViewController *from) {
    UIViewController *base = from ?: ryTopVC();
    RYChangelogVC *vc = [RYChangelogVC new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    [base presentViewController:nav animated:YES completion:nil];
}

#pragma mark - 启动更新横幅（液态玻璃 + 5s 渐隐）
@interface RYUpdateBanner : UIView
@property (nonatomic, strong) UIView *glass;
@property (nonatomic, copy) void (^onView)(void);
@end
@implementation RYUpdateBanner
- (instancetype)initWithInfo:(RYUpdateInfo *)info {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
        UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:blur];
        glass.translatesAutoresizingMaskIntoConstraints = NO;
        glass.layer.cornerRadius = 16;
        glass.clipsToBounds = YES;
        glass.layer.shadowColor = [UIColor blackColor].CGColor;
        glass.layer.shadowOpacity = 0.18;
        glass.layer.shadowRadius = 12;
        glass.layer.shadowOffset = CGSizeMake(0, 4);
        self.glass = glass;
        [self addSubview:glass];

        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.up.circle.fill"]];
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        icon.tintColor = [UIColor systemBlueColor];
        icon.contentMode = UIViewContentModeScaleAspectFit;
        [glass.contentView addSubview:icon];

        UILabel *title = [[UILabel alloc] init];
        title.translatesAutoresizingMaskIntoConstraints = NO;
        title.text = @"有软件更新可用";
        title.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        title.textColor = [UIColor labelColor];
        [glass.contentView addSubview:title];

        UILabel *sub = [[UILabel alloc] init];
        sub.translatesAutoresizingMaskIntoConstraints = NO;
        sub.text = [NSString stringWithFormat:@"v%@ (build %@) 可更新", info.version, info.build];
        sub.font = [UIFont systemFontOfSize:11];
        sub.textColor = [UIColor secondaryLabelColor];
        [glass.contentView addSubview:sub];

        UIButton *view = [UIButton buttonWithType:UIButtonTypeSystem];
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [view setTitle:@"查看" forState:UIControlStateNormal];
        view.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        [view setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        view.backgroundColor = [UIColor systemBlueColor];
        view.layer.cornerRadius = 12;
        [view addTarget:self action:@selector(viewTap) forControlEvents:UIControlEventTouchUpInside];
        [glass.contentView addSubview:view];

        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        close.translatesAutoresizingMaskIntoConstraints = NO;
        [close setTitle:@"关闭" forState:UIControlStateNormal];
        close.titleLabel.font = [UIFont systemFontOfSize:13];
        [close addTarget:self action:@selector(fadeOut) forControlEvents:UIControlEventTouchUpInside];
        [glass.contentView addSubview:close];

        [NSLayoutConstraint activateConstraints:@[
            [glass.topAnchor constraintEqualToAnchor:self.topAnchor],
            [glass.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [glass.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [glass.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [icon.leadingAnchor constraintEqualToAnchor:glass.contentView.leadingAnchor constant:14],
            [icon.centerYAnchor constraintEqualToAnchor:glass.contentView.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:28], [icon.heightAnchor constraintEqualToConstant:28],
            [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:10],
            [title.topAnchor constraintEqualToAnchor:glass.contentView.topAnchor constant:10],
            [sub.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
            [sub.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
            [view.trailingAnchor constraintEqualToAnchor:close.leadingAnchor constant:-8],
            [view.centerYAnchor constraintEqualToAnchor:glass.contentView.centerYAnchor],
            [view.widthAnchor constraintEqualToConstant:56], [view.heightAnchor constraintEqualToConstant:30],
            [close.trailingAnchor constraintEqualToAnchor:glass.contentView.trailingAnchor constant:-12],
            [close.centerYAnchor constraintEqualToAnchor:glass.contentView.centerYAnchor],
        ]];
        self.alpha = 0;
        self.transform = CGAffineTransformMakeTranslation(0, -30);
    }
    return self;
}
- (void)viewTap {
    void (^cb)(void) = self.onView;
    [self fadeOutThen:^{ if (cb) cb(); }];
}
- (void)fadeOut { [self fadeOutThen:nil]; }
- (void)fadeOutThen:(void (^)(void))after {
    [UIView animateWithDuration:0.35 animations:^{
        self.alpha = 0;
        self.transform = CGAffineTransformMakeTranslation(0, -30);
    } completion:^(BOOL f) {
        [self removeFromSuperview];
        if (after) after();
    }];
}
@end

void RYShowUpdateBannerIfNeeded(UIViewController *from, RYUpdateInfo *info) {
    if (!info || !info.hasUpdate) return;
    UIWindow *key = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) { key = w; break; }
        if (key) break;
    }
    if (!key) return;
    CGFloat w = MIN(key.bounds.size.width - 32, 520);
    RYUpdateBanner *b = [[RYUpdateBanner alloc] initWithInfo:info];
    b.frame = CGRectMake((key.bounds.size.width - w)/2, (key.safeAreaInsets.top > 0 ? key.safeAreaInsets.top : 8) + 8, w, 62);
    UIViewController *base = from ?: ryTopVC();
    __weak UIViewController *wbase = base;
    b.onView = ^{ RYPresentSoftwareUpdate(wbase); };
    [key addSubview:b];
    [UIView animateWithDuration:0.5 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        b.alpha = 1; b.transform = CGAffineTransformIdentity;
    } completion:nil];
    // 5s 无响应静默渐隐
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (b.superview) [b fadeOut];
    });
}
