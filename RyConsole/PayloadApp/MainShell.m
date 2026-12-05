//
//  MainShell.m
//  RyConsole —— 新外壳实现（深色科技风；左侧栏三板块）
//
//  终端   ：输入 JS → 流式执行（与 Autorun 共用 RYExecStream 这条执行路径）
//  Autorun：显示端口监听状态 / 来源 / 收到的代码 / 输出结果 / 回传状态
//  设置   ：端口、超时、清空日志、免责声明、经典界面入口
//

#import "MainShell.h"
#import "RySecurityPane.h"
#import "AutorunServer.h"
#import "RYPermLog.h"        // V2.4.17：复制地址弹窗要用分类端点 RYNetworkEndpointsJSON
#import "RyExec.h"
#import "RyShellBridge.h"
#import "RYDylibLoader.h"   // V2.5.0：证书配置（设置页）+ dylib 状态
#import <stdlib.h>
#import <math.h>
@import UniformTypeIdentifiers;   // V2.5.0：dylib / 证书文件选择器

// build61：远程连接查询函数原型（main.m 导出，供本文件调用；与 RYAutorunRunning 同机制）
NSString *RYRemoteLastCode(void);
BOOL RYRemoteIsActive(void);

// 取当前可 present 的顶层 VC（文件级，供各个 Pane 共用）
static UIViewController *RYTopVCForPresent(void) {
    UIWindow *key = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        for (UIWindow *w in ws.windows) { if (w.isKeyWindow) { key = w; break; } }
        if (key) break;
    }
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

#pragma mark - 配色（GitHub dark 风格）

#define RY_BG      [UIColor colorWithRed:0.051f green:0.067f blue:0.090f alpha:1.0f]  // #0d1117
#define RY_PANEL   [UIColor colorWithRed:0.086f green:0.106f blue:0.133f alpha:1.0f]  // #161b22
#define RY_PANEL2  [UIColor colorWithRed:0.055f green:0.071f blue:0.094f alpha:1.0f]  // #0e1318
#define RY_BORDER  [UIColor colorWithRed:0.188f green:0.212f blue:0.239f alpha:1.0f]  // #30363d
#define RY_TEXT    [UIColor colorWithRed:0.788f green:0.820f blue:0.851f alpha:1.0f]  // #c9d1d9
#define RY_MUTED   [UIColor colorWithRed:0.545f green:0.580f blue:0.620f alpha:1.0f]  // #8b949e
#define RY_ACCENT  [UIColor colorWithRed:0.184f green:0.506f blue:0.969f alpha:1.0f]  // #2f81f7
#define RY_GREEN   [UIColor colorWithRed:0.247f green:0.725f blue:0.314f alpha:1.0f]  // #3fb950
#define RY_RED     [UIColor colorWithRed:0.973f green:0.318f blue:0.286f alpha:1.0f]  // #f85149
#define RY_AMBER   [UIColor colorWithRed:0.824f green:0.600f blue:0.133f alpha:1.0f]  // #d29922

static const CGFloat kSidebarW = 168.0f;
static const CGFloat kSidebarCompactW = 58.0f;   // iPhone/紧凑宽度（<500pt）：纯图标侧栏
static const CGFloat kPad      = 12.0f;

#pragma mark - 液态玻璃底衬

// iOS 26 SDK 出包即渲染液态玻璃；旧 SDK / iOS<26 自动回退毛玻璃（保证可编译、可降级不崩）
static UIVisualEffect *RYGlassEffect(void) {
    if (@available(iOS 26.0, *)) {
        Class glassCls = NSClassFromString(@"UIGlassEffect");
        if (glassCls) return (UIVisualEffect *)[[glassCls alloc] init];
    }
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleRegular];
}

#pragma mark - 小工具

static UIFont *ryMono(CGFloat s) {
    UIFont *f = [UIFont fontWithName:@"Menlo" size:s];
    if (f) return f;
    return [UIFont monospacedSystemFontOfSize:s weight:UIFontWeightRegular];
}

static UIFont *ryUI(CGFloat s, UIFontWeight w) {
    return [UIFont systemFontOfSize:s weight:w];
}

static UILabel *ryLabel(NSString *text, CGFloat size, UIColor *color, BOOL mono) {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = mono ? ryMono(size) : ryUI(size, UIFontWeightRegular);
    l.textColor = color;
    l.numberOfLines = 1;
    l.backgroundColor = [UIColor clearColor];
    return l;
}

static UIView *ryPanel(UIView *parent) {
    UIView *v = [[UIView alloc] init];
    v.backgroundColor = RY_PANEL;
    v.layer.borderColor = RY_BORDER.CGColor;
    v.layer.borderWidth = 0.5f;
    v.layer.cornerRadius = 8.0f;
    v.clipsToBounds = YES;
    if (parent) [parent addSubview:v];
    return v;
}

static UIButton *ryButton(NSString *title, id target, SEL action) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.titleLabel.font = ryUI(13.0f, UIFontWeightMedium);
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:RY_TEXT forState:UIControlStateNormal];
    b.backgroundColor = [UIColor colorWithWhite:1.0f alpha:0.06f];
    b.layer.cornerRadius = 6.0f;
    b.layer.borderColor = RY_BORDER.CGColor;
    b.layer.borderWidth = 0.5f;
    [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

static UITextView *ryTextView(BOOL editable) {
    UITextView *tv = [[UITextView alloc] init];
    tv.backgroundColor = RY_PANEL2;
    tv.textColor = RY_TEXT;
    tv.font = ryMono(11.5f);
    tv.editable = editable;
    tv.selectable = YES;
    tv.textContainerInset = UIEdgeInsetsMake(8.0f, 8.0f, 8.0f, 8.0f);
    tv.layer.cornerRadius = 6.0f;
    tv.layer.borderColor = RY_BORDER.CGColor;
    tv.layer.borderWidth = 0.5f;
    tv.keyboardAppearance = UIKeyboardAppearanceDark;
    tv.autocorrectionType = UITextAutocorrectionTypeNo;
    tv.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tv.spellCheckingType = UITextSpellCheckingTypeNo;
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    return tv;
}

static void ryScrollToBottom(UITextView *tv) {
    if (tv.text.length == 0) return;
    NSRange r = NSMakeRange(tv.text.length - 1, 1);
    [tv scrollRangeToVisible:r];
}

#pragma mark - 终端

@interface RYTerminalPane : UIView
@property (nonatomic, strong) UITextView *codeView;
@property (nonatomic, strong) UITextView *outView;
@property (nonatomic, strong) UILabel *stateLabel;
// 先声明再调用：ObjC 未先声明时 clang 会把参数当 id，
// ARC 下传 NSInteger/BOOL 等标量会直接 error（本文件已因此失败过一次）
- (void)append:(NSString *)line;
@end

@implementation RYTerminalPane

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = RY_BG;

        UILabel *h = ryLabel(@"终端", 15.0f, RY_TEXT, NO);
        h.font = ryUI(15.0f, UIFontWeightMedium);
        h.tag = 9001;
        [self addSubview:h];

        self.stateLabel = ryLabel(@"就绪", 11.0f, RY_MUTED, NO);
        self.stateLabel.tag = 9002;
        self.stateLabel.textAlignment = NSTextAlignmentRight;
        [self addSubview:self.stateLabel];

        UIView *codePanel = ryPanel(self);
        codePanel.tag = 9010;

        UILabel *cl = ryLabel(@"// 输入 JS（print 输出在下方）", 11.0f, RY_MUTED, YES);
        cl.tag = 9011;
        [codePanel addSubview:cl];

        self.codeView = ryTextView(YES);
        self.codeView.text = @"print(\"hello\");\nreturn JSON.stringify(autorunStatus());";
        self.codeView.tag = 9012;
        [codePanel addSubview:self.codeView];

        UIButton *runBtn = ryButton(@"执行", self, @selector(onRun));
        runBtn.tag = 9013;
        runBtn.backgroundColor = [UIColor colorWithRed:0.11f green:0.31f blue:0.60f alpha:1.0f];
        [codePanel addSubview:runBtn];

        UIButton *clrBtn = ryButton(@"清空", self, @selector(onClear));
        clrBtn.tag = 9014;
        [codePanel addSubview:clrBtn];

        UIView *outPanel = ryPanel(self);
        outPanel.tag = 9020;

        UILabel *ol = ryLabel(@"输出", 11.0f, RY_MUTED, YES);
        ol.tag = 9021;
        [outPanel addSubview:ol];

        self.outView = ryTextView(NO);
        self.outView.tag = 9022;
        [outPanel addSubview:self.outView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    [[self viewWithTag:9001] setFrame:CGRectMake(kPad, 10.0f, 120.0f, 20.0f)];
    [[self viewWithTag:9002] setFrame:CGRectMake(w - kPad - 180.0f, 12.0f, 180.0f, 16.0f)];

    CGFloat codeH = floorf(h * 0.36f);
    UIView *codePanel = [self viewWithTag:9010];
    codePanel.frame = CGRectMake(kPad, 36.0f, w - kPad * 2, codeH);

    [[codePanel viewWithTag:9011] setFrame:CGRectMake(10.0f, 6.0f, codePanel.bounds.size.width - 150.0f, 14.0f)];
    CGFloat btnW = 54.0f;
    [[codePanel viewWithTag:9013] setFrame:CGRectMake(codePanel.bounds.size.width - btnW * 2 - 18.0f, 5.0f, btnW, 24.0f)];
    [[codePanel viewWithTag:9014] setFrame:CGRectMake(codePanel.bounds.size.width - btnW - 10.0f, 5.0f, btnW, 24.0f)];
    [[codePanel viewWithTag:9012] setFrame:CGRectMake(8.0f, 24.0f, codePanel.bounds.size.width - 16.0f, codePanel.bounds.size.height - 32.0f)];

    CGFloat outY = 36.0f + codeH + 10.0f;
    UIView *outPanel = [self viewWithTag:9020];
    outPanel.frame = CGRectMake(kPad, outY, w - kPad * 2, h - outY - kPad);
    [[outPanel viewWithTag:9021] setFrame:CGRectMake(10.0f, 4.0f, 200.0f, 14.0f)];
    [[outPanel viewWithTag:9022] setFrame:CGRectMake(8.0f, 20.0f, outPanel.bounds.size.width - 16.0f, outPanel.bounds.size.height - 28.0f)];
}

- (void)append:(NSString *)line {
    NSString *cur = self.outView.text ? self.outView.text : @"";
    self.outView.text = [cur stringByAppendingFormat:@"%@\n", line ? line : @""];
    ryScrollToBottom(self.outView);
}

- (void)onClear {
    self.outView.text = @"";
    self.stateLabel.text = @"就绪";
    self.stateLabel.textColor = RY_MUTED;
}

- (void)onRun {
    NSString *code = self.codeView.text ?: @"";
    if (code.length == 0) return;
    [self.codeView resignFirstResponder];
    self.outView.text = @"";
    self.stateLabel.text = @"执行中…";
    self.stateLabel.textColor = RY_AMBER;

    __weak RYTerminalPane *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        RYExecStream(code, ^(NSString *line) {
            dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf append:line]; });
        }, ^(NSString *result, NSString *error, double ms) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (result) [weakSelf append:[@"=> " stringByAppendingString:result]];
                if (error) [weakSelf append:[@"[错误] " stringByAppendingString:error]];
                [weakSelf append:[NSString stringWithFormat:@"--- 完成 %.0f ms ---", ms]];
                weakSelf.stateLabel.text = error ? @"有错误" : [NSString stringWithFormat:@"完成 %.0fms", ms];
                weakSelf.stateLabel.textColor = error ? RY_RED : RY_GREEN;
            });
        });
    });
}

@end

#pragma mark - Autorun

// ---- V2.4.24 远程连接分页（核心在 main.m rmt* 静态区，跨文件导出三个 C 函数）----
extern NSString *RYRemoteStart(NSString *url, NSString *token);
extern NSString *RYRemoteStop(void);
extern NSString *RYRemoteStatus(void);
extern NSString *RYRemoteDrainLogs(void);   // build66：远程核心事件日志（[探针]/[输出]/[回传]），取走即清空

@interface RYRemotePane : UIView
@property (nonatomic, strong) UITextField *urlField;
@property (nonatomic, strong) UITextField *tokField;
@property (nonatomic, strong) UIButton *connBtn;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *modeDot;       // build61：远程保活图标（☁️），区别于监听 ●
@property (nonatomic, strong) UITextView *codeView;   // build61：收到的代码（上半区）
@property (nonatomic, strong) UITextView *logView;    // 连接日志（下半区）
@property (nonatomic, strong) NSTimer *timer;
- (void)appendLog:(NSString *)line;
- (void)pollStatus;
- (void)doStartRemote;                                // build61：互斥确认后的真正启动
@end

@implementation RYRemotePane

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = RY_BG;

        UILabel *l1 = ryLabel(@"服务端地址", 11.0f, RY_MUTED, NO);
        l1.tag = 9200;
        [self addSubview:l1];

        self.urlField = [[UITextField alloc] init];
        self.urlField.tag = 9201;
        self.urlField.borderStyle = UITextBorderStyleRoundedRect;
        self.urlField.font = ryMono(11.0f);
        self.urlField.placeholder = @"https://xxxx.trycloudflare.com 或 http://192.168.x.x:8765";
        self.urlField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        self.urlField.autocorrectionType = UITextAutocorrectionTypeNo;
        self.urlField.keyboardType = UIKeyboardTypeURL;
        self.urlField.backgroundColor = RY_PANEL2;
        self.urlField.textColor = RY_TEXT;
        [self addSubview:self.urlField];

        UILabel *l2 = ryLabel(@"访问口令 token", 11.0f, RY_MUTED, NO);
        l2.tag = 9202;
        [self addSubview:l2];

        self.tokField = [[UITextField alloc] init];
        self.tokField.tag = 9203;
        self.tokField.borderStyle = UITextBorderStyleRoundedRect;
        self.tokField.font = ryMono(11.0f);
        self.tokField.placeholder = @"server config.json 里的 token";
        self.tokField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        self.tokField.autocorrectionType = UITextAutocorrectionTypeNo;
        self.tokField.secureTextEntry = YES;
        self.tokField.backgroundColor = RY_PANEL2;
        self.tokField.textColor = RY_TEXT;
        [self addSubview:self.tokField];

        NSString *sa = [[NSUserDefaults standardUserDefaults] stringForKey:@"ryc_remote_addr"];
        NSString *st = [[NSUserDefaults standardUserDefaults] stringForKey:@"ryc_remote_token"];
        if (sa.length) self.urlField.text = sa;
        if (st.length) self.tokField.text = st;

        self.connBtn = ryButton(@"连接", self, @selector(onToggle));
        self.connBtn.tag = 9204;
        [self addSubview:self.connBtn];

        self.statusLabel = ryLabel(@"状态：未连接", 11.0f, RY_MUTED, YES);
        self.statusLabel.tag = 9205;
        [self addSubview:self.statusLabel];

        // build61：远程保活图标（☁️），与监听页 ● 区分
        self.modeDot = ryLabel(@"☁️", 13.0f, RY_MUTED, NO);
        self.modeDot.tag = 9206;
        [self addSubview:self.modeDot];

        // build61：收到的代码（上半区）
        UIView *codePanel = ryPanel(self);
        codePanel.tag = 9220;
        UILabel *cl = ryLabel(@"收到的代码", 11.0f, RY_MUTED, NO);
        cl.tag = 9221;
        [codePanel addSubview:cl];
        self.codeView = ryTextView(NO);
        self.codeView.tag = 9222;
        self.codeView.text = @"（等待 PC 端下发代码…）";
        [codePanel addSubview:self.codeView];

        UIView *logPanel = ryPanel(self);
        logPanel.tag = 9210;
        UILabel *ll = ryLabel(@"连接日志 / 执行输出", 11.0f, RY_MUTED, NO);
        ll.tag = 9211;
        [logPanel addSubview:ll];
        self.logView = ryTextView(NO);
        self.logView.tag = 9212;
        self.logView.text = @"iPad 主动出站连接电脑端 RyConsoleServer。\n地址每次重启服务可能变化（quick tunnel）。\n";
        [logPanel addSubview:self.logView];

        __weak RYRemotePane *weakSelf = self;
        self.timer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
            [weakSelf pollStatus];
        }];
        [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;

    [[self viewWithTag:9200] setFrame:CGRectMake(10.0f, 6.0f, 140.0f, 14.0f)];
    [[self viewWithTag:9201] setFrame:CGRectMake(kPad, 22.0f, w - kPad * 2, 30.0f)];
    [[self viewWithTag:9202] setFrame:CGRectMake(10.0f, 58.0f, 140.0f, 14.0f)];
    [[self viewWithTag:9203] setFrame:CGRectMake(kPad, 74.0f, w - kPad * 2, 30.0f)];
    [[self viewWithTag:9204] setFrame:CGRectMake(kPad, 110.0f, 96.0f, 30.0f)];
    [[self viewWithTag:9206] setFrame:CGRectMake(kPad + 104.0f, 116.0f, 18.0f, 18.0f)];  // ☁️ 保活图标
    [[self viewWithTag:9205] setFrame:CGRectMake(kPad + 126.0f, 117.0f, w - kPad * 2 - 126.0f, 16.0f)];

    // build61：下方拆成上下两块 —— 上=收到的代码，下=连接日志
    CGFloat ly = 148.0f;
    CGFloat codeH = floorf((h - ly - kPad) * 0.40f);
    if (codeH < 80.0f) codeH = 80.0f;
    UIView *codePanel = [self viewWithTag:9220];
    codePanel.frame = CGRectMake(kPad, ly, w - kPad * 2, codeH);
    [[codePanel viewWithTag:9221] setFrame:CGRectMake(10.0f, 5.0f, 120.0f, 14.0f)];
    [[codePanel viewWithTag:9222] setFrame:CGRectMake(8.0f, 22.0f, codePanel.bounds.size.width - 16.0f, codePanel.bounds.size.height - 30.0f)];

    CGFloat ly2 = ly + codeH + 8.0f;
    UIView *logPanel = [self viewWithTag:9210];
    logPanel.frame = CGRectMake(kPad, ly2, w - kPad * 2, h - ly2 - kPad);
    [[logPanel viewWithTag:9211] setFrame:CGRectMake(10.0f, 5.0f, 120.0f, 14.0f)];
    [[logPanel viewWithTag:9212] setFrame:CGRectMake(8.0f, 22.0f, logPanel.bounds.size.width - 16.0f, logPanel.bounds.size.height - 30.0f)];
}

- (void)appendLog:(NSString *)line {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_logView.text = [self->_logView.text stringByAppendingString:[line stringByAppendingString:@"\n"]];
        NSRange r = NSMakeRange(self->_logView.text.length, 0);
        [self->_logView scrollRangeToVisible:r];
    });
}

- (void)pollStatus {
    NSString *pending = RYRemoteDrainLogs();   // build66：探针收到 / print 输出 / 结果回传 落到连接日志面板
    if (pending.length) [self appendLog:pending];
    NSString *s = RYRemoteStatus();
    static NSString *last = nil;
    if (![s isEqualToString:last ?: @""]) {
        last = [s copy];
        [self appendLog:[NSString stringWithFormat:@"[status] %@", s]];
    }
    id o = [NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
    NSString *state = [o isKindOfClass:[NSDictionary class]] ? (NSString *)((NSDictionary *)o[@"state"] ?: @"?") : @"?";
    NSString *lastErr = [o isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)o[@"lastError"] ?: @"") : @"";

    // V2.4.24 build57：按钮状态与真实状态强同步（自动断开后不再残留「断开」）
    NSString *want = [state isEqualToString:@"idle"] ? @"连接" : @"断开";
    if (![self.connBtn.currentTitle isEqualToString:want]) {
        [self.connBtn setTitle:want forState:UIControlStateNormal];
        [self appendLog:[NSString stringWithFormat:@"[local] 已自动断开（%@）", lastErr.length ? lastErr : state]];
    }

    if ([state isEqualToString:@"idle"]) {
        if (lastErr.length) {
            self.statusLabel.text = [NSString stringWithFormat:@"断开：%@", lastErr];
            self.statusLabel.textColor = RY_RED;
        } else {
            self.statusLabel.text = @"状态：未连接";
            self.statusLabel.textColor = RY_MUTED;
        }
        self.modeDot.textColor = RY_MUTED;
    } else if ([state isEqualToString:@"connected"]) {
        self.statusLabel.text = @"状态：已连接 ✓";
        self.statusLabel.textColor = RY_GREEN;
        self.modeDot.textColor = RY_GREEN;   // 远程保活图标亮绿
    } else {
        self.statusLabel.text = [NSString stringWithFormat:@"状态：%@…", state];
        self.statusLabel.textColor = RY_AMBER;
        self.modeDot.textColor = RY_AMBER;
    }

    // build61：收到的代码（PC 推来的 push_js）同步到上半区
    NSString *rc = RYRemoteLastCode();
    self.codeView.text = rc.length > 0 ? rc : @"（等待 PC 端下发代码…）";
}

- (void)onToggle {
    [self.urlField resignFirstResponder];
    [self.tokField resignFirstResponder];
    NSString *s = RYRemoteStatus();
    if (![s containsString:@"\"state\":\"idle\""]) {
        RYRemoteStop();
        [self.connBtn setTitle:@"连接" forState:UIControlStateNormal];
        [self appendLog:@"[local] 已断开"];
        return;
    }
    // V2.4.34：监听与远程不再互斥，可同时跑（保活已改引用计数，二者各持一份互不拆台）。
    // 若监听已在跑，远程连接照常启动；两者各自独立 stop，互不影响。
    [self doStartRemote];
}

- (void)doStartRemote {
    NSString *addr = [self.urlField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *tok = [self.tokField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (addr.length == 0) { [self alert:@"请输入服务端地址"]; return; }
    if (tok.length == 0)  { [self alert:@"请输入访问口令 token"]; return; }
    [[NSUserDefaults standardUserDefaults] setObject:addr forKey:@"ryc_remote_addr"];
    [[NSUserDefaults standardUserDefaults] setObject:tok forKey:@"ryc_remote_token"];
    [self.connBtn setTitle:@"断开" forState:UIControlStateNormal];
    NSString *res = RYRemoteStart(addr, tok);
    [self appendLog:[NSString stringWithFormat:@"[local] %@", res]];
    [self appendLog:@"[local] 若 10 秒后状态仍非 connected，检查地址与 token（服务端日志会显示设备上线）"];
}

- (void)alert:(NSString *)msg {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [RYTopVCForPresent() presentViewController:a animated:YES completion:nil];
}

@end

@interface RYAutorunPane : UIView
@property (nonatomic, strong) UILabel *dot;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *ipLabel;
@property (nonatomic, strong) UILabel *peerLabel;
@property (nonatomic, strong) UILabel *pill;
@property (nonatomic, strong) UITextView *codeView;
@property (nonatomic, strong) UITextView *outView;
@property (nonatomic, strong) UIButton *toggleBtn;
@property (nonatomic, strong) UISegmentedControl *seg;      // V2.4.24：监听 | 远程 分页
@property (nonatomic, strong) RYRemotePane *remotePane;
- (void)refresh;
- (void)copyPicked:(NSDictionary *)item;   // V2.4.17：弹窗选中后落到剪贴板
@end

@implementation RYAutorunPane

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = RY_BG;

        // ---- 状态条 ----
        UIView *strip = ryPanel(self);
        strip.tag = 9100;

        self.dot = ryLabel(@"●", 13.0f, RY_MUTED, NO);
        self.dot.tag = 9101;
        [strip addSubview:self.dot];

        self.statusLabel = ryLabel(@"未启动", 13.0f, RY_TEXT, NO);
        self.statusLabel.font = ryUI(13.0f, UIFontWeightMedium);
        self.statusLabel.tag = 9102;
        [strip addSubview:self.statusLabel];

        self.ipLabel = ryLabel(@"", 11.0f, RY_MUTED, YES);
        self.ipLabel.tag = 9103;
        [strip addSubview:self.ipLabel];

        self.pill = ryLabel(@"待命", 11.0f, RY_MUTED, NO);
        self.pill.tag = 9104;
        self.pill.textAlignment = NSTextAlignmentCenter;
        self.pill.layer.cornerRadius = 9.0f;
        self.pill.layer.borderWidth = 0.5f;
        self.pill.clipsToBounds = YES;
        [strip addSubview:self.pill];

        self.peerLabel = ryLabel(@"来源：—", 10.5f, RY_MUTED, YES);
        self.peerLabel.tag = 9105;
        [strip addSubview:self.peerLabel];

        // ---- 工具条 ----
        self.toggleBtn = ryButton(@"启动监听", self, @selector(onToggle));
        self.toggleBtn.tag = 9110;
        [self addSubview:self.toggleBtn];

        UIButton *clr = ryButton(@"清空", self, @selector(onClear));
        clr.tag = 9111;
        [self addSubview:clr];

        // V2.4.17：文案改「复制地址」（复制的是 http://… 且现在可选哪一条）
        UIButton *copy = ryButton(@"复制地址", self, @selector(onCopyIP));
        copy.tag = 9112;
        [self addSubview:copy];

        // ---- 代码面板 ----
        UIView *codePanel = ryPanel(self);
        codePanel.tag = 9120;
        UILabel *cl = ryLabel(@"收到的代码", 11.0f, RY_MUTED, NO);
        cl.tag = 9121;
        [codePanel addSubview:cl];
        UILabel *cpath = ryLabel(@"(电脑端 POST /submit 发来的原文)", 10.5f, RY_MUTED, YES);
        cpath.tag = 9122;
        cpath.textAlignment = NSTextAlignmentRight;
        [codePanel addSubview:cpath];
        self.codeView = ryTextView(NO);
        self.codeView.tag = 9123;
        self.codeView.text = @"（等待电脑端下发代码…）";
        [codePanel addSubview:self.codeView];

        // ---- 输出面板 ----
        UIView *outPanel = ryPanel(self);
        outPanel.tag = 9130;
        UILabel *ol = ryLabel(@"输出 / 结果", 11.0f, RY_MUTED, NO);
        ol.tag = 9131;
        [outPanel addSubview:ol];
        UILabel *ostat = ryLabel(@"", 10.5f, RY_MUTED, YES);
        ostat.tag = 9132;
        ostat.textAlignment = NSTextAlignmentRight;
        [outPanel addSubview:ostat];
        self.outView = ryTextView(NO);
        self.outView.tag = 9133;
        [outPanel addSubview:self.outView];

        // ---- V2.4.24：分页（监听 | 远程）—— 不加侧栏新栏目，Autorun 内部切页 ----
        self.seg = [[UISegmentedControl alloc] initWithItems:@[@"监听", @"远程"]];
        self.seg.translatesAutoresizingMaskIntoConstraints = NO;
        self.seg.selectedSegmentIndex = 0;
        [self.seg addTarget:self action:@selector(segChanged) forControlEvents:UIControlEventValueChanged];
        self.seg.selectedSegmentTintColor = RY_ACCENT;
        self.seg.backgroundColor = RY_PANEL;
        [self.seg setTitleTextAttributes:@{NSForegroundColorAttributeName: RY_TEXT} forState:UIControlStateNormal];
        [self.seg setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor]} forState:UIControlStateSelected];
        [self addSubview:self.seg];

        self.remotePane = [[RYRemotePane alloc] init];
        self.remotePane.hidden = YES;
        [self addSubview:self.remotePane];

        __weak RYAutorunPane *weakSelf = self;
        RYAutorunObserve(^{ [weakSelf refresh]; });
        [self refresh];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    BOOL compact = (w < 500.0f);   // iPhone 竖屏 / 紧凑宽度

    // V2.4.24：顶部 seg 占一行，监听页整体下移；远程页覆盖 seg 以下区域
    self.seg.frame = CGRectMake(kPad, 10.0f, w - kPad * 2, 32.0f);
    CGFloat top = 10.0f + 32.0f + 8.0f;
    self.remotePane.frame = CGRectMake(kPad, top, w - kPad * 2, h - top - kPad);

    UIView *strip = [self viewWithTag:9100];
    strip.frame = CGRectMake(kPad, top, w - kPad * 2, 56.0f);
    CGFloat sw = strip.bounds.size.width;
    [self.dot setFrame:CGRectMake(12.0f, 8.0f, 14.0f, 18.0f)];
    [self.pill setFrame:CGRectMake(sw - 12.0f - 78.0f, 8.0f, 78.0f, 19.0f)];
    if (compact) {
        // 紧凑：状态 + 地址分两行；隐藏来源行；右侧信息标签放不下就藏
        [self.statusLabel setFrame:CGRectMake(28.0f, 9.0f, sw - 28.0f - 90.0f, 18.0f)];
        [self.ipLabel setFrame:CGRectMake(12.0f, 31.0f, sw - 24.0f, 15.0f)];
        [self.peerLabel setHidden:YES];
    } else {
        [self.statusLabel setFrame:CGRectMake(28.0f, 9.0f, 150.0f, 18.0f)];
        [self.ipLabel setFrame:CGRectMake(192.0f, 10.0f, sw - 192.0f - 96.0f, 16.0f)];
        [self.peerLabel setHidden:NO];
        [self.peerLabel setFrame:CGRectMake(12.0f, 31.0f, sw - 24.0f, 15.0f)];
    }

    CGFloat ty = top + 56.0f + 8.0f;
    [self.toggleBtn setFrame:CGRectMake(kPad, ty, 96.0f, 30.0f)];
    [[self viewWithTag:9111] setFrame:CGRectMake(kPad + 104.0f, ty, 60.0f, 30.0f)];
    [[self viewWithTag:9112] setFrame:CGRectMake(kPad + 172.0f, ty, 76.0f, 30.0f)];

    CGFloat cy = ty + 30.0f + 10.0f;
    CGFloat codeH = floorf((h - cy - kPad) * 0.42f);
    if (codeH < 90.0f) codeH = 90.0f;
    UIView *codePanel = [self viewWithTag:9120];
    codePanel.frame = CGRectMake(kPad, cy, w - kPad * 2, codeH);
    [[codePanel viewWithTag:9121] setFrame:CGRectMake(10.0f, 5.0f, 120.0f, 14.0f)];
    UIView *cpPath = [codePanel viewWithTag:9122];
    if (compact) {
        [cpPath setHidden:YES];
    } else {
        [cpPath setHidden:NO];
        [cpPath setFrame:CGRectMake(codePanel.bounds.size.width - 250.0f, 5.0f, 240.0f, 14.0f)];
    }
    [[codePanel viewWithTag:9123] setFrame:CGRectMake(8.0f, 22.0f, codePanel.bounds.size.width - 16.0f, codePanel.bounds.size.height - 30.0f)];

    CGFloat oy = cy + codeH + 10.0f;
    UIView *outPanel = [self viewWithTag:9130];
    outPanel.frame = CGRectMake(kPad, oy, w - kPad * 2, h - oy - kPad);
    [[outPanel viewWithTag:9131] setFrame:CGRectMake(10.0f, 5.0f, 140.0f, 14.0f)];
    UIView *outPath = [outPanel viewWithTag:9132];
    if (compact) {
        [outPath setHidden:YES];
    } else {
        [outPath setHidden:NO];
        [outPath setFrame:CGRectMake(outPanel.bounds.size.width - 250.0f, 5.0f, 240.0f, 14.0f)];
    }
    [[outPanel viewWithTag:9133] setFrame:CGRectMake(8.0f, 22.0f, outPanel.bounds.size.width - 16.0f, outPanel.bounds.size.height - 30.0f)];
}

- (void)segChanged {
    BOOL remote = (self.seg.selectedSegmentIndex == 1);
    self.remotePane.hidden = !remote;
    for (NSInteger t = 9100; t <= 9133; t++) {     // 监听页全部子视图（含面板内子项）
        UIView *v = [self viewWithTag:t];
        if (v) v.hidden = remote;
    }
}

- (void)refresh {
    NSString *st = RYAutorunStatus();
    NSDictionary *sd = nil;
    id o = [NSJSONSerialization JSONObjectWithData:[st dataUsingEncoding:NSUTF8StringEncoding]
                                          options:0 error:NULL];
    if ([o isKindOfClass:[NSDictionary class]]) sd = (NSDictionary *)o;

    BOOL running = [sd[@"running"] boolValue];
    NSNumber *port = sd[@"port"];
    NSString *ip = sd[@"lanIP"] ?: @"?";

    self.dot.textColor = running ? RY_GREEN : RY_MUTED;
    self.statusLabel.text = running
        ? [NSString stringWithFormat:@"监听中 :%d", [port intValue]]
        : @"未启动";
    self.statusLabel.textColor = running ? RY_GREEN : RY_MUTED;
    // 只在**真正监听中**才显示可用地址；否则给明确提示。
    // （曾经无条件显示 http://ip:8899，导致用户复制到一个"还没生效"的地址去连 → 端口拒绝）
    if (running) {
        self.ipLabel.text = [NSString stringWithFormat:@"http://%@:%d", ip, [port intValue]];
        self.ipLabel.textColor = RY_ACCENT;
    } else {
        self.ipLabel.text = @"未监听 · 点「启动监听」后地址才可用";
        self.ipLabel.textColor = RY_AMBER;
    }
    [self.toggleBtn setTitle:(running ? @"停止监听" : @"启动监听") forState:UIControlStateNormal];

    NSString *peer = RYAutorunPeer();
    self.peerLabel.text = peer.length > 0 ? [@"来源：" stringByAppendingString:peer] : @"来源：—";

    // ---- 回传状态 pill ----
    NSDictionary *rd = nil;
    id o2 = [NSJSONSerialization JSONObjectWithData:[RYAutorunLastResultJSON() dataUsingEncoding:NSUTF8StringEncoding]
                                            options:0 error:NULL];
    if ([o2 isKindOfClass:[NSDictionary class]]) rd = (NSDictionary *)o2;
    NSString *phase = rd[@"status"] ?: @"idle";
    BOOL ok = [rd[@"ok"] boolValue];
    if ([phase isEqualToString:@"running"]) {
        self.pill.text = @"执行中";
        self.pill.textColor = RY_AMBER;
        self.pill.layer.borderColor = RY_AMBER.CGColor;
    } else if ([phase isEqualToString:@"done"]) {
        self.pill.text = ok ? @"已回传" : @"回传失败";
        self.pill.textColor = ok ? RY_GREEN : RY_RED;
        self.pill.layer.borderColor = (ok ? RY_GREEN : RY_RED).CGColor;
    } else {
        self.pill.text = @"待命";
        self.pill.textColor = RY_MUTED;
        self.pill.layer.borderColor = RY_BORDER.CGColor;
    }

    // ---- 代码 ----
    NSString *code = RYAutorunLastCode();
    self.codeView.text = code.length > 0 ? code : @"（等待电脑端下发代码…）";

    // ---- 输出 ----
    NSMutableString *s = [NSMutableString string];
    if (rd[@"ms"]) [s appendFormat:@"耗时 %@ ms\n", rd[@"ms"]];
    if (rd[@"output"] && ![rd[@"output"] isKindOfClass:[NSNull class]]) {
        [s appendFormat:@"--- print ---\n%@\n", rd[@"output"]];
    }
    if (rd[@"result"] && ![rd[@"result"] isKindOfClass:[NSNull class]]) {
        [s appendFormat:@"--- return ---\n%@\n", rd[@"result"]];
    }
    if (rd[@"error"] && ![rd[@"error"] isKindOfClass:[NSNull class]]) {
        [s appendFormat:@"--- error ---\n%@\n", rd[@"error"]];
    }
    NSString *log = RYAutorunLogText();
    if (log.length > 0) [s appendFormat:@"\n[事件日志]\n%@\n", log];
    self.outView.text = s.length > 0 ? s : @"（暂无）";
    [(UILabel *)[self viewWithTag:9132] setText:phase];

    // ---- 工具条 ----
    [(UIButton *)[self viewWithTag:9111] setEnabled:YES];
    [(UIButton *)[self viewWithTag:9112] setEnabled:running];
}

- (void)onToggle {
    NSInteger port = [[NSUserDefaults standardUserDefaults] integerForKey:@"ryc_port"];
    if (port <= 0) port = 8899;
    NSDictionary *sd = nil;
    id o = [NSJSONSerialization JSONObjectWithData:[RYAutorunStatus() dataUsingEncoding:NSUTF8StringEncoding]
                                          options:0 error:NULL];
    if ([o isKindOfClass:[NSDictionary class]]) sd = (NSDictionary *)o;
    if ([sd[@"running"] boolValue]) {
        RYAutorunStop();
    } else {
        // V2.4.34：监听与远程不再互斥，可同时跑。监听照常启动；远程若已连也保留，互不影响。
        RYAutorunStart((int)port, nil, nil);
    }
    [self refresh];
}

- (void)onClear {
    RYAutorunClear();
    [self refresh];
}

// V2.4.17：弹窗让你选要复制哪条地址（Wi-Fi / 个人热点 / 蜂窝各一条，电脑在哪个网就选哪条）。
//   旧版只复制主地址一个，电脑若连的是热点就会复制到对不上的那条。
- (void)onCopyIP {
    NSDictionary *sd = nil;
    id o = [NSJSONSerialization JSONObjectWithData:[RYAutorunStatus() dataUsingEncoding:NSUTF8StringEncoding]
                                          options:0 error:NULL];
    if ([o isKindOfClass:[NSDictionary class]]) sd = (NSDictionary *)o;
    if (![sd[@"running"] boolValue]) {
        // 没在监听就不给地址：否则用户会拿一个连不上的 URL 到处试
        self.ipLabel.text = @"还没启动监听，地址不可用";
        self.ipLabel.textColor = RY_AMBER;
        return;
    }
    NSInteger port = [sd[@"port"] integerValue];
    if (port <= 0) port = 8899;

    // 分类端点（wifi / hotspot / cellular，没有的那一类不出现）
    id ne = [NSJSONSerialization JSONObjectWithData:[RYNetworkEndpointsJSON() dataUsingEncoding:NSUTF8StringEncoding]
                                           options:0 error:NULL];
    NSDictionary *net = [ne isKindOfClass:[NSDictionary class]] ? (NSDictionary *)ne : @{};
    NSArray *order = @[@"wifi", @"hotspot", @"cellular"];
    NSMutableArray *items = [NSMutableArray array];   // @{@"label":…, @"url":…}
    for (NSString *k in order) {
        NSDictionary *e = net[k];
        if (![e isKindOfClass:[NSDictionary class]]) continue;
        NSString *label = [k isEqualToString:@"wifi"]    ? @"Wi-Fi"
                        : [k isEqualToString:@"hotspot"] ? @"个人热点"
                        : @"蜂窝移动数据";
        [items addObject:@{@"label": label,
                           @"url": [NSString stringWithFormat:@"http://%@:%d", e[@"ip"], (int)port]}];
    }
    // 兜底：分类端点拿不到时仍给主地址
    if (!items.count) {
        [items addObject:@{@"label": @"主地址",
                           @"url": [NSString stringWithFormat:@"http://%@:%d", sd[@"lanIP"] ?: @"?", (int)port]}];
    }
    // 只有一条 → 不用弹，直接复制（少点一步）
    if (items.count == 1) { [self copyPicked:items[0]]; return; }

    UIViewController *top = RYTopVCForPresent();
    if (!top) { [self copyPicked:items[0]]; return; }   // 取不到 VC 就退回复制主地址

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"复制哪个地址？"
                                                               message:@"电脑在哪个网，就选哪一条"
                                                        preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSDictionary *it in items) {
        UIAlertAction *a = [UIAlertAction actionWithTitle:[NSString stringWithFormat:@"%@  %@", it[@"label"], it[@"url"]]
                                                    style:UIAlertActionStyleDefault
                                                  handler:^(UIAlertAction *_) { [self copyPicked:it]; }];
        [ac addAction:a];
    }
    UIAlertAction *cancel = [UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil];
    [ac addAction:cancel];

    // iPad 必须给 popover 锚点，否则直接崩
    UIPopoverPresentationController *pop = ac.popoverPresentationController;
    if (pop) {
        UIView *anchor = [self viewWithTag:9112];       // 「复制地址」按钮
        pop.sourceView = anchor ?: self;
        pop.sourceRect = anchor ? anchor.bounds : self.bounds;
        pop.permittedArrowDirections = UIPopoverArrowDirectionAny;
    }
    [top presentViewController:ac animated:YES completion:nil];
}

- (void)copyPicked:(NSDictionary *)item {
    NSString *url = item[@"url"] ?: @"";
    [UIPasteboard generalPasteboard].string = url;
    self.ipLabel.text = [NSString stringWithFormat:@"已复制 %@：%@", item[@"label"] ?: @"地址", url];
    self.ipLabel.textColor = RY_GREEN;
}

@end

#pragma mark - 设置

// ===== V2.6.0 设置页：图标选项卡 → 二级页面（左上角返回）=====
@interface RYSubPaneVC : UIViewController
@property (nonatomic, copy) NSString *paneKey;
@property (nonatomic, weak) id host;   // RYSettingsPane，供事件回传
@end

@interface RYSettingsPane : UIView <UITextFieldDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) UITextField *portField;
@property (nonatomic, strong) UITextField *timeoutField;
@property (nonatomic, assign) NSInteger certPickKind;   // 0=p12, 1=provision
// 二级页面上的控件引用（present 期间有效）
@property (nonatomic, strong) UIButton *certP12Btn;
@property (nonatomic, strong) UIButton *certProvBtn;
@property (nonatomic, strong) UILabel *certDetailLabel;
- (UIViewController *)ry_topVC;
@end

// ---------- 二级页面容器 ----------
@implementation RYSubPaneVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = RY_BG;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"chevron.left"]
        style:UIBarButtonItemStylePlain target:self action:@selector(back)];
    self.navigationItem.leftBarButtonItem.tintColor = RY_ACCENT;
}
// push 场景：pop + 恢复主设置页隐藏 nav bar；present 场景：dismiss
- (void)back {
    UINavigationController *nav = self.navigationController;
    if (nav && nav.viewControllers.count > 1) {
        nav.navigationBarHidden = YES;   // 回主设置页时重新隐藏
        [nav popViewControllerAnimated:YES];
    } else {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}
@end

@implementation RYSettingsPane

// ---------- 主设置页：4 个图标选项卡（iOS 设置风格圆角方形图标）----------
- (UIButton *)menuRow:(NSString *)title icon:(NSString *)icon tag:(NSInteger)tag tint:(UIColor *)tint {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = tag;
    b.backgroundColor = RY_PANEL;
    b.layer.cornerRadius = 12.0f;
    b.layer.borderWidth = 0.5f;
    b.layer.borderColor = RY_BORDER.CGColor;
    b.clipsToBounds = YES;

    // 圆角方形图标底（系统设置 App 风格）：29×29、圆角 7、不变形
    CGFloat boxSz = 29.0f, boxX = 12.0f, boxY = (48.0f - boxSz) / 2.0f;
    UIView *iconBox = [[UIView alloc] initWithFrame:CGRectMake(boxX, boxY, boxSz, boxSz)];
    iconBox.backgroundColor = [tint colorWithAlphaComponent:0.20f];
    iconBox.layer.cornerRadius = 7.0f;
    iconBox.userInteractionEnabled = NO;
    // SF Symbol 用 imageWithConfiguration + contentMode=center，绝不拉伸成椭圆
    UIImageSymbolConfiguration *sc = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium];
    UIImage *sym = [[UIImage systemImageNamed:icon] imageWithConfiguration:sc];
    UIImageView *iv = [[UIImageView alloc] initWithImage:sym];
    iv.tintColor = tint;
    iv.contentMode = UIViewContentModeCenter;
    iv.frame = iconBox.bounds;
    [iconBox addSubview:iv];
    [b addSubview:iconBox];

    // 标题：左侧避开图标，右侧留出箭头位（右侧 inset 34）
    UILabel *t = ryLabel(title, 13.5f, RY_TEXT, NO);
    t.frame = CGRectMake(boxX + boxSz + 12, 12, 240, 24);
    t.userInteractionEnabled = NO;
    t.translatesAutoresizingMaskIntoConstraints = NO;
    [b addSubview:t];

    // 右箭头：固定贴右边距 14，绝不越界
    UIImageView *chev = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    chev.tintColor = RY_MUTED;
    CGFloat cw = 12.0f;
    chev.frame = CGRectMake(0, 0, cw, cw);
    chev.center = CGPointMake(b.bounds.size.width > 0 ? b.bounds.size.width - 14 - cw/2 : 300, 24);
    // 用约束贴右，保证任何按钮宽度都不越界
    chev.translatesAutoresizingMaskIntoConstraints = NO;
    [b addSubview:chev];
    [NSLayoutConstraint activateConstraints:@[
        [chev.trailingAnchor constraintEqualToAnchor:b.trailingAnchor constant:-14],
        [chev.centerYAnchor constraintEqualToAnchor:b.centerYAnchor],
        [chev.widthAnchor constraintEqualToConstant:cw],
        [chev.heightAnchor constraintEqualToConstant:cw],
        [t.leadingAnchor constraintEqualToAnchor:b.leadingAnchor constant:boxX + boxSz + 12],
        [t.trailingAnchor constraintEqualToAnchor:chev.leadingAnchor constant:-8],
        [t.centerYAnchor constraintEqualToAnchor:b.centerYAnchor]]];
    [b addTarget:self action:@selector(openPane:) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    return b;
}

- (id)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = RY_BG;
        UILabel *h = ryLabel(@"设置", 15.0f, RY_TEXT, NO);
        h.font = ryUI(15.0f, UIFontWeightMedium);
        h.frame = CGRectMake(kPad, 10.0f, 120.0f, 20.0f);
        [self addSubview:h];
        [self menuRow:@"通用" icon:@"gear"                   tag:9501 tint:[UIColor systemGrayColor]];
        [self menuRow:@"证书" icon:@"key.fill"               tag:9502 tint:[UIColor systemOrangeColor]];
        [self menuRow:@"维护" icon:@"wrench.and.screwdriver" tag:9503 tint:[UIColor systemGreenColor]];
        [self menuRow:@"关于" icon:@"info.circle.fill"       tag:9504 tint:[UIColor systemTealColor]];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat y = 40.0f;
    for (NSInteger t = 9501; t <= 9504; t++) {
        UIButton *b = [self viewWithTag:t];
        b.frame = CGRectMake(kPad, y, w - kPad * 2, 48.0f);
        y += 58.0f;
    }
}

// 沿 responder chain 找宿主 nav / tabBarController（RYSettingsPane 嵌在 RYPaneHostVC 里）
- (UINavigationController *)ry_settingsNav {
    UIResponder *r = self.nextResponder;
    while (r) {
        if ([r isKindOfClass:[UINavigationController class]]) return (UINavigationController *)r;
        r = r.nextResponder;
    }
    return nil;
}
- (UITabBarController *)ry_tabBar {
    UIResponder *r = self.nextResponder;
    while (r) {
        if ([r isKindOfClass:[UITabBarController class]]) return (UITabBarController *)r;
        r = r.nextResponder;
    }
    return nil;
}

- (void)openPane:(UIButton *)sender {
    RYSubPaneVC *vc = [RYSubPaneVC new];
    vc.paneKey = @{@9501:@"common", @9502:@"cert", @9503:@"maint", @9504:@"about"}[@(sender.tag)];
    vc.host = self;
    vc.title = @{@9501:@"通用", @9502:@"证书", @9503:@"维护", @9504:@"关于"}[@(sender.tag)];
    if ([vc.paneKey isEqualToString:@"common"]) [self buildCommonPane:vc];
    else if ([vc.paneKey isEqualToString:@"cert"]) [self buildCertPane:vc];
    else if ([vc.paneKey isEqualToString:@"maint"]) [self buildMaintPane:vc];
    else [self buildAboutPane:vc];

    // iPad 侧栏模式（UITabBarControllerModeTabSidebar）：保留侧栏，仅在右侧详情区 push
    BOOL sidebar = NO;
    if (@available(iOS 18.0, *)) {
        if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
            UITabBarController *tbc = [self ry_tabBar];
            sidebar = (tbc && tbc.mode == UITabBarControllerModeTabSidebar);
        }
    }
    if (sidebar) {
        UINavigationController *hostNav = [self ry_settingsNav];
        if (hostNav) {
            hostNav.navigationBarHidden = NO;
            hostNav.navigationBar.barStyle = UIBarStyleBlack;
            [hostNav pushViewController:vc animated:YES];
            return;
        }
    }
    // iPhone / iPad 非侧栏：整页切换（fullScreen，盖住 tab bar）
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    nav.navigationBar.barStyle = UIBarStyleBlack;
    [[self ry_topVC] presentViewController:nav animated:YES completion:nil];
}

// ---------- 二级页：通用（端口/超时/保存）----------
- (void)buildCommonPane:(RYSubPaneVC *)vc {
    CGFloat w = vc.view.bounds.size.width;
    UIView *p = ryPanel(vc.view);
    p.frame = CGRectMake(20, 20, w - 40, 150);
    UILabel *l1 = ryLabel(@"Autorun 端口", 12.0f, RY_TEXT, NO);
    l1.frame = CGRectMake(14, 14, 180, 20); [p addSubview:l1];
    self.portField = [[UITextField alloc] initWithFrame:CGRectMake(w - 150, 10, 100, 28)];
    self.portField.keyboardType = UIKeyboardTypeNumberPad;
    self.portField.font = ryMono(13.0f); self.portField.textColor = RY_TEXT;
    self.portField.backgroundColor = RY_PANEL2;
    self.portField.layer.borderColor = RY_BORDER.CGColor;
    self.portField.layer.borderWidth = 0.5f; self.portField.layer.cornerRadius = 6;
    self.portField.textAlignment = NSTextAlignmentCenter;
    NSInteger sp = [[NSUserDefaults standardUserDefaults] integerForKey:@"ryc_port"];
    self.portField.text = [NSString stringWithFormat:@"%d", sp > 0 ? (int)sp : 8899];
    [p addSubview:self.portField];
    UILabel *l2 = ryLabel(@"默认执行超时 (ms)", 12.0f, RY_TEXT, NO);
    l2.frame = CGRectMake(14, 62, 180, 20); [p addSubview:l2];
    self.timeoutField = [[UITextField alloc] initWithFrame:CGRectMake(w - 150, 58, 100, 28)];
    self.timeoutField.keyboardType = UIKeyboardTypeNumberPad;
    self.timeoutField.font = ryMono(13.0f); self.timeoutField.textColor = RY_TEXT;
    self.timeoutField.backgroundColor = RY_PANEL2;
    self.timeoutField.layer.borderColor = RY_BORDER.CGColor;
    self.timeoutField.layer.borderWidth = 0.5f; self.timeoutField.layer.cornerRadius = 6;
    self.timeoutField.textAlignment = NSTextAlignmentCenter;
    NSInteger st = [[NSUserDefaults standardUserDefaults] integerForKey:@"ryc_timeout_ms"];
    self.timeoutField.text = [NSString stringWithFormat:@"%d", st > 0 ? (int)st : 15000];
    [p addSubview:self.timeoutField];
    UILabel *hint = ryLabel(@"改完点「保存」；端口改动需重启监听生效", 10.5f, RY_MUTED, NO);
    hint.frame = CGRectMake(14, 110, w - 68, 24); [p addSubview:hint];
    UIButton *save = ryButton(@"保存", self, @selector(onSave));
    save.frame = CGRectMake(20, 186, 100, 34); [vc.view addSubview:save];
}

// ---------- 二级页：证书（双态按钮）----------
- (UIButton *)certButton:(NSString *)title icon:(NSString *)icon action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.backgroundColor = RY_PANEL;
    b.layer.cornerRadius = 12.0f;
    b.layer.borderWidth = 0.5f;
    b.layer.borderColor = RY_BORDER.CGColor;
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    b.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 14);
    UIImageSymbolConfiguration *sc = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium];
    UIImageView *iv = [[UIImageView alloc] initWithImage:[[UIImage systemImageNamed:icon] imageWithConfiguration:sc]];
    iv.tintColor = RY_ACCENT; iv.frame = CGRectMake(16, 14, 22, 22);
    iv.contentMode = UIViewContentModeCenter; iv.tag = 9901;   // center 保证不变扁
    [b addSubview:iv];
    UILabel *t = ryLabel(title, 13.0f, RY_TEXT, NO);
    t.tag = 9902; t.frame = CGRectMake(50, 7, 320, 36); t.numberOfLines = 2;
    t.autoresizingMask = UIViewAutoresizingFlexibleWidth;   // 跟随按钮宽，不越界
    [b addSubview:t];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)buildCertPane:(RYSubPaneVC *)vc {
    // 用 ScrollView 承载：formSheet 尺寸不确定（iPhone 竖屏可能很矮），内容可滚动不截断
    UIScrollView *sv = [[UIScrollView alloc] initWithFrame:vc.view.bounds];
    sv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    sv.alwaysBounceVertical = YES;
    [vc.view addSubview:sv];
    UIView *host = sv;   // 所有控件加到 scrollView

    CGFloat w = vc.view.bounds.size.width;
    CGFloat contentH = 400.0f;
    sv.contentSize = CGSizeMake(w, contentH);

    UILabel *intro = ryLabel(@"证书用于 dylib 重签。⚠ 必须用与主 App（全能签）相同的证书导出 p12 + provision，否则重签后 Team ID 不匹配、装载被拒。", 11.0f, RY_MUTED, NO);
    intro.numberOfLines = 3; intro.frame = CGRectMake(20, 12, w - 40, 52); [host addSubview:intro];

    self.certP12Btn = [self certButton:@"" icon:@"doc.badge.plus" action:@selector(onPickP12)];
    self.certP12Btn.frame = CGRectMake(20, 72, w - 40, 50); [host addSubview:self.certP12Btn];
    self.certProvBtn = [self certButton:@"" icon:@"doc.badge.plus" action:@selector(onPickProv)];
    self.certProvBtn.frame = CGRectMake(20, 132, w - 40, 50); [host addSubview:self.certProvBtn];

    UIButton *pass = [self certButton:@"p12 密码" icon:@"lock.fill" action:@selector(onSetPass)];
    pass.frame = CGRectMake(20, 192, w - 40, 50); [host addSubview:pass];

    self.certDetailLabel = ryLabel(@"", 11.0f, RY_MUTED, NO);
    self.certDetailLabel.numberOfLines = 4;
    self.certDetailLabel.frame = CGRectMake(20, 254, w - 40, 70);
    [host addSubview:self.certDetailLabel];

    UIButton *clear = ryButton(@"清除证书", self, @selector(onClearCert));
    clear.frame = CGRectMake(20, 334, 120, 32); [host addSubview:clear];
    [self refreshCertStatus];
}

// 证书按钮双态：未导入=虚线感（加号图标 + "点击导入"）；已导入=实色（勾图标 + 文件名/信息）
- (void)setCertButton:(UIButton *)b configured:(BOOL)configured name:(NSString *)name {
    UIImageView *iv = [b viewWithTag:9901];
    UILabel *t = [b viewWithTag:9902];
    if (configured) {
        b.backgroundColor = [RY_ACCENT colorWithAlphaComponent:0.16f];
        b.layer.borderColor = RY_ACCENT.CGColor;
        iv.image = [[UIImage systemImageNamed:@"checkmark.circle.fill"] imageWithConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium]];
        iv.tintColor = RY_ACCENT;
        t.text = [NSString stringWithFormat:@"%@\n%@", name ?: @"已配置（点按更换）", @"已导入 · 点按更换"];
        t.textColor = RY_TEXT;
    } else {
        b.backgroundColor = RY_PANEL;
        b.layer.borderColor = RY_BORDER.CGColor;
        iv.image = [[UIImage systemImageNamed:@"doc.badge.plus"] imageWithConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightMedium]];
        iv.tintColor = RY_MUTED;
        t.text = [NSString stringWithFormat:@"%@\n点击导入", name ?: @"未配置"];
        t.textColor = RY_MUTED;
    }
}

- (void)refreshCertStatus {
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    NSString *p12 = [u stringForKey:@"ryc_dylib_cert_p12"];
    NSString *prov = [u stringForKey:@"ryc_dylib_cert_prov"];
    NSString *p12Tmp = [u stringForKey:@"ryc_dylib_cert_p12_tmp"];
    NSString *provTmp = [u stringForKey:@"ryc_dylib_cert_prov_tmp"];
    BOOL hasP12 = p12.length > 0 || p12Tmp.length > 0;
    BOOL hasProv = prov.length > 0 || provTmp.length > 0;
    [self setCertButton:self.certP12Btn configured:hasP12 name:p12 ?: p12Tmp];
    [self setCertButton:self.certProvBtn configured:hasProv name:prov ?: provTmp];
    if (self.certDetailLabel) {
        BOOL has = RYDylibHasCertificate();
        self.certDetailLabel.text = has
            ? [NSString stringWithFormat:@"✅ 已配齐 · 可用于 dylib 重签\np12: %@\nprovision: %@", p12 ?: @"?", prov ?: @"?"]
            : @"⚠ 未配齐：dylib 装载必须走「不重签」。\n需同时导入 p12 与 provision。";
    }
}

- (void)onPickP12 { _certPickKind = 0; [self openCertPicker]; }
- (void)onPickProv { _certPickKind = 1; [self openCertPicker]; }
- (void)openCertPicker {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[[UTType typeWithIdentifier:@"public.data"]] asCopy:YES];
    picker.delegate = self;
    picker.modalPresentationStyle = UIModalPresentationFormSheet;
    [[self ry_topVC] presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (urls.count == 0) return;
    NSURL *url = urls[0];
    BOOL sec = [url startAccessingSecurityScopedResource];
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[url.lastPathComponent copy]];
    NSError *err = nil;
    [[NSFileManager defaultManager] copyItemAtURL:url toURL:[NSURL fileURLWithPath:tmp] error:&err];
    if (sec) [url stopAccessingSecurityScopedResource];
    if (err) { NSLog(@"[cert] copy err %@", err); return; }
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    NSString *key = _certPickKind == 0 ? @"ryc_dylib_cert_p12_tmp" : @"ryc_dylib_cert_prov_tmp";
    [u setObject:tmp forKey:key]; [u synchronize];
    [self refreshCertStatus];
    [self commitCertIfReady];
}
- (void)onSetPass {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"p12 密码"
        message:@"输入 p12 导出密码（无密码留空）" preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.secureTextEntry = YES; tf.placeholder = @"密码"; }];
    [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        NSString *p = a.textFields.firstObject.text ?: @"";
        [[NSUserDefaults standardUserDefaults] setObject:p forKey:@"ryc_dylib_cert_password"];
        [[NSUserDefaults standardUserDefaults] synchronize];
        [self commitCertIfReady];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [[self ry_topVC] presentViewController:a animated:YES completion:nil];
}
- (void)commitCertIfReady {
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    NSString *p12 = [u stringForKey:@"ryc_dylib_cert_p12_tmp"];
    NSString *prov = [u stringForKey:@"ryc_dylib_cert_prov_tmp"];
    if (!p12.length || !prov.length) return;
    NSString *pass = [u stringForKey:@"ryc_dylib_cert_password"] ?: @"";
    NSDictionary *r = RYDylibConfigureCert(p12, pass, prov);
    [self refreshCertStatus];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:[r[@"ok"] boolValue] ? @"✅ 证书已保存" : @"❌ 证书配置失败"
        message:[r[@"ok"] boolValue] ? @"已可用于 dylib 重签。" : (r[@"error"] ?: @"") preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [[self ry_topVC] presentViewController:a animated:YES completion:nil];
}
- (void)onClearCert {
    RYDylibClearCert();
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    [u removeObjectForKey:@"ryc_dylib_cert_p12_tmp"];
    [u removeObjectForKey:@"ryc_dylib_cert_prov_tmp"];
    [u synchronize];
    [self refreshCertStatus];
}

// ---------- 二级页：维护 ----------
- (void)buildMaintPane:(RYSubPaneVC *)vc {
    CGFloat w = vc.view.bounds.size.width;
    UIButton *clear = ryButton(@"清空 Autorun 日志", self, @selector(onClearLog));
    clear.frame = CGRectMake(20, 24, MIN(w - 40, 260), 38); [vc.view addSubview:clear];
    UIButton *legacy = ryButton(@"经典界面（旧版控制台）", self, @selector(onLegacy));
    legacy.frame = CGRectMake(20, 72, MIN(w - 40, 260), 38); [vc.view addSubview:legacy];
}

// ---------- 二级页：关于 ----------
- (void)buildAboutPane:(RYSubPaneVC *)vc {
    CGFloat w = vc.view.bounds.size.width;
    UIButton *disc = ryButton(@"免责声明 / 使用条款", self, @selector(onDisclaimer));
    disc.frame = CGRectMake(20, 24, MIN(w - 40, 240), 38); [vc.view addSubview:disc];
    UILabel *about = ryLabel(@"RyConsole · 个人安全研究工具\n本应用含 AI 生成内容（Ryan / Hy3）\n仅供自有设备研究使用", 11.0f, RY_MUTED, NO);
    about.numberOfLines = 3; about.frame = CGRectMake(20, 80, w - 40, 60); [vc.view addSubview:about];
    NSString *sv = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
    NSString *bv = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?";
    UILabel *ver = ryLabel([NSString stringWithFormat:@"v%@ (%@)", sv, bv], 11.0f, RY_MUTED, YES);
    ver.frame = CGRectMake(20, 148, w - 40, 20); [vc.view addSubview:ver];
}

- (void)onSave {
    [self commitCertIfReady];
    NSInteger p = [self.portField.text integerValue];
    NSInteger t = [self.timeoutField.text integerValue];
    if (p > 0 && p < 65536) [[NSUserDefaults standardUserDefaults] setInteger:p forKey:@"ryc_port"];
    if (t > 0) [[NSUserDefaults standardUserDefaults] setInteger:t forKey:@"ryc_timeout_ms"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self.portField resignFirstResponder];
    [self.timeoutField resignFirstResponder];
}
- (void)onClearLog { RYAutorunClear(); }
- (void)onDisclaimer {
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = RY_BG;
    UITextView *tv = ryTextView(NO);
    tv.frame = vc.view.bounds;
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.text = @"RyConsole 免责声明与使用条款（摘要）\n\n"
              @"1. 定位：个人安全研究工具，仅限在【你本人拥有或已获授权】的设备上使用。\n\n"
              @"2. 禁止：对他人设备使用；绕过他人激活锁 / 锁屏密码；窃取、监听、破坏他人数据；武器化 0day。发现漏洞请负责任披露给厂商。\n\n"
              @"3. 风险：对内核/驱动发起非预期调用可能导致【崩溃、重启、数据丢失】；部分接口并非只读；AI 生成的探针代码未经人工逐行审阅。强烈建议只用专用测试设备，并先做好备份。\n\n"
              @"4. 数据与隐私：本地日志可能含设备信息；启用联网 AI 时会发送探针代码、返回码与错误信息到你配置的服务；不会主动上传照片、通讯录、消息、凭据。\n\n"
              @"5. AI 参与：本应用含 AI 生成内容（Ryan / Hy3 模型），如实标注。\n\n"
              @"6. 无担保：按「现状」提供，作者不承担设备损坏、数据丢失或法律后果。\n\n"
              @"7. 商标：iOS / iPadOS / Apple 为 Apple Inc. 商标；本项目与其无关联。\n\n"
              @"完整条款见项目内 DISCLAIMER.md。继续使用即视为已阅读并接受。";
    [vc.view addSubview:tv];
    vc.title = @"免责声明";
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.navigationBar.barStyle = UIBarStyleBlack;
    [[self ry_topVC] presentViewController:nav animated:YES completion:nil];
}
- (UIViewController *)ry_topVC {
    UIWindow *key = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        for (UIWindow *w in ws.windows) { if (w.isKeyWindow) { key = w; break; } }
        if (key) break;
    }
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}
- (void)onLegacy {
    UIViewController *legacy = RYMakeLegacyConsoleVC();
    if (legacy == nil) return;
    [[self ry_topVC] presentViewController:legacy animated:YES completion:nil];
}
- (BOOL)textFieldShouldReturn:(UITextField *)textField { [textField resignFirstResponder]; return YES; }
@end

#pragma mark - 外壳

// 把现有 UIView 面板包成宿主 VC（UITabBarController 需要 VC；面板在首次显示时才构建）
@interface RYPaneHostVC : UIViewController
@property (nonatomic, copy) UIView *(^paneBuilder)(void);
@property (nonatomic, strong) UIView *pane;
@end
@implementation RYPaneHostVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = RY_BG;
    if (self.paneBuilder) {
        self.pane = self.paneBuilder();
        self.pane.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.view addSubview:self.pane];
    }
}
// 这些面板内部按 bounds 从 0 摆放、不吃 safeArea ⇒ 由宿主按安全区给面板留边
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.view setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.pane) {
        UIEdgeInsets si = self.view.safeAreaInsets;
        si.top = fmaxf(si.top, 20.0f);   // 与原外壳一致的顶部最小留白
        self.pane.frame = UIEdgeInsetsInsetRect(self.view.bounds, si);
    }
}
@end

// 把「返回 UIViewController 的工厂」包成宿主 VC（资源 / 安全两个懒加载整页面板）
@interface RYVCHostVC : UIViewController
@property (nonatomic, copy) UIViewController *(^vcBuilder)(void);
@property (nonatomic, strong) UIViewController *child;
@end
@implementation RYVCHostVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = RY_BG;
    if (self.vcBuilder) {
        self.child = self.vcBuilder();
        [self addChildViewController:self.child];
        self.child.view.frame = self.view.bounds;
        self.child.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.view addSubview:self.child.view];
        [self.child didMoveToParentViewController:self];
    }
}
// iPad 侧栏（.tabSidebar）是浮层：子面板里若有 view.leadingAnchor / trailingAnchor 起头的控件
// 就会压到侧栏底下（资源、安全两页正是如此）。所以这里也按安全区缩一次 —— 缩完之后子 VC 自身的
// safeAreaInsets 会归零，其 safeAreaLayoutGuide 不再重复留白。
- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.view setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.child.view.superview == self.view) {
        UIEdgeInsets si = self.view.safeAreaInsets;
        si.top = fmaxf(si.top, 20.0f);
        self.child.view.frame = UIEdgeInsetsInsetRect(self.view.bounds, si);
    }
}
@end

@interface RYShellVC () <UITabBarControllerDelegate>
@property (nonatomic, strong) RYTerminalPane *terminalPane;
@property (nonatomic, strong) RYAutorunPane *autorunPane;
@property (nonatomic, strong) RYSettingsPane *settingsPane;
@property (nonatomic, assign) NSInteger current;
@property (nonatomic, strong) UITabBarController *tabs;
// 全部先声明（select: 之前正是因为这个缺失导致 ARC 报错）
- (void)select:(NSInteger)idx;
- (void)firstLaunchDisclaimer;
@end

@implementation RYShellVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = RY_BG;
    __weak RYShellVC *weakSelf = self;

    // ---- 面板实例（UIView；由宿主 VC 首次显示时挂载）----
    self.terminalPane = [[RYTerminalPane alloc] init];
    self.autorunPane  = [[RYAutorunPane alloc] init];
    self.settingsPane = [[RYSettingsPane alloc] init];

    // ---- 主 Tab：原生 UITabBarController ----
    //   iPhone：系统自动「底部横向 Tab Bar」（iOS 26 液态玻璃，无需自定义 appearance）
    //   iPad  ：mode = .tabSidebar → 「左侧竖排原生边栏」
    RYPaneHostVC *terminalVC = [[RYPaneHostVC alloc] init];
    terminalVC.paneBuilder = ^UIView *{ return weakSelf.terminalPane; };
    terminalVC.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"终端"
                                                          image:[UIImage systemImageNamed:@"terminal"] tag:0];

    RYPaneHostVC *autorunVC = [[RYPaneHostVC alloc] init];
    autorunVC.paneBuilder = ^UIView *{ return weakSelf.autorunPane; };
    autorunVC.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"Autorun"
                                                         image:[UIImage systemImageNamed:@"antenna.radiowaves.left.and.right"] tag:1];

    RYPaneHostVC *settingsHost = [[RYPaneHostVC alloc] init];
    settingsHost.paneBuilder = ^UIView *{ return weakSelf.settingsPane; };
    // V2.5.5：设置 tab 包 UINavigationController —— 二级页 push 切换。
    //   iPhone：tab 内整页 push；iPad：边栏保留，仅右侧详情区 push。
    UINavigationController *settingsVC = [[UINavigationController alloc] initWithRootViewController:settingsHost];
    settingsVC.navigationBarHidden = YES;   // 主设置页不显示导航栏，保持原外观
    settingsVC.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"设置"
                                                          image:[UIImage systemImageNamed:@"gearshape"] tag:2];

    RYVCHostVC *resourceVC = [[RYVCHostVC alloc] init];
    resourceVC.vcBuilder = ^UIViewController *{
        UIViewController *vc = RYMakeResourceManagerPane();
        weakSelf.resourcePane = vc;
        return vc;
    };
    resourceVC.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"资源"
                                                          image:[UIImage systemImageNamed:@"folder"] tag:3];

    RYVCHostVC *securityVC = [[RYVCHostVC alloc] init];
    securityVC.vcBuilder = ^UIViewController *{
        UIViewController *vc = RYMakeSecurityPane();
        weakSelf.securityPane = vc;
        return vc;
    };
    securityVC.tabBarItem = [[UITabBarItem alloc] initWithTitle:@"安全"
                                                          image:[UIImage systemImageNamed:@"lock.shield"] tag:4];

    self.tabs = [[UITabBarController alloc] init];
    self.tabs.viewControllers = @[terminalVC, autorunVC, settingsVC, resourceVC, securityVC];
    self.tabs.delegate = self;
    self.tabs.tabBar.tintColor = RY_ACCENT;
    if (@available(iOS 18.0, *)) {
        // 仅 iPad 切左侧竖排边栏；iPhone 保持系统底部横条（mode 对 iPhone 无影响）
        if (UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad) {
            self.tabs.mode = UITabBarControllerModeTabSidebar;
        }
    }
    [self addChildViewController:self.tabs];
    self.tabs.view.frame = self.view.bounds;
    self.tabs.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.tabs.view];
    [self.tabs didMoveToParentViewController:self];

    // 面板已由各自的宿主 VC 承载（见上），不再需要统一 content 容器。
    // 外壳层不再有状态/版本浮标（版本号已移入「设置」页）。

    [self select:0];

    // 键盘避让
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onKeyboard:)
                                                 name:UIKeyboardWillChangeFrameNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(onKeyboardHide:)
                                                 name:UIKeyboardWillHideNotification object:nil];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.tabs.view.frame = self.view.bounds;
}

// 主 Tab 选中回调（刷新资源/安全/日志等面板）
- (void)tabBarController:(UITabBarController *)tabBarController didSelectViewController:(UIViewController *)viewController {
    NSInteger idx = [tabBarController.viewControllers indexOfObject:viewController];
    if (idx != NSNotFound) [self select:idx];
}

- (void)select:(NSInteger)idx {
    if (idx < 0 || idx > 4) idx = 0;
    self.current = idx;

    // 资源 / 安全面板由宿主 VC 懒加载创建；切到时按需刷新
    if (idx == 1) [self.autorunPane refresh];
    if (idx == 3 && self.resourcePane) RYResourceManagerRefresh(self.resourcePane);   // 每次进来重扫 Documents
    if (idx == 4 && self.securityPane) RYSecurityPaneRefresh(self.securityPane);
}

- (void)onKeyboard:(NSNotification *)n {
    // UITabBarController 自带键盘避让，这里无需手动改本层 frame。
}

- (void)onKeyboardHide:(NSNotification *)n {
    // 同上。
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self firstLaunchDisclaimer];
}

- (void)firstLaunchDisclaimer {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger ver = [d integerForKey:@"ryc_disclaimer_version"];
    if ([d boolForKey:@"ryc_disclaimer_accepted_v1"] && ver >= 1) return;
    UIAlertController *ac = [UIAlertController
        alertControllerWithTitle:@"使用前请确认"
                         message:@"RyConsole 是个人安全研究工具，仅限在【你本人拥有或已获授权】的设备上使用。\n\n"
                                 @"它会调用设备底层接口，可能导致【崩溃、重启或数据丢失】；"
                                 @"其中的 AI 生成代码【未经人工逐行审阅】。\n\n"
                                 @"请确认：\n① 设备归你所有或已获授权\n② 重要数据已备份\n"
                                 @"③ 不用于绕过他人设备的安全机制\n\n"
                                 @"发现漏洞请负责任地披露给厂商，不要武器化。"
                  preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"不同意，退出" style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction *a) { exit(0); }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"我已知悉并同意" style:UIAlertActionStyleDefault
                                         handler:^(UIAlertAction *a) {
        [d setBool:YES forKey:@"ryc_disclaimer_accepted_v1"];
        [d setInteger:1 forKey:@"ryc_disclaimer_version"];
        [d synchronize];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

@end
