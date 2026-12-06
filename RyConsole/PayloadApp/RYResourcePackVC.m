//
//  RYResourcePackVC.m — 资源包 UI（V2.6.2）
//  详情=浮窗(formSheet) + 设置风格分组表 + push 二级页(系统返回)
//  官方源=列表 + 椭圆形按钮 + 按钮内环形进度(可点取消) + 安全安装
//
#import "RYResourcePackVC.h"
#import "RYResourcePack.h"

#define RP_PANEL  [UIColor secondarySystemBackgroundColor]
#define RP_TEXT   [UIColor labelColor]
#define RP_MUTED  [UIColor secondaryLabelColor]

#pragma mark - 设置风格行（圆角方形图标 + 标题，参考设置页）
static NSString * const RYPacksChangedNotification = @"RYPacksChangedNotification";

static UITableViewCell *rpMenuCell(UITableView *tv, NSString *title, NSString *icon, UIColor *tint) {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"menu"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"menu"];
    UIImage *img = [[UIImage systemImageNamed:icon] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    c.imageView.image = img;
    c.imageView.tintColor = tint;
    c.textLabel.text = title;
    c.textLabel.font = [UIFont systemFontOfSize:15];
    c.textLabel.textColor = RP_TEXT;
    c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return c;
}

#pragma mark - 添加资源包入口
void RYPresentAddPackPicker(UIViewController *viewer, void (^onImport)(void)) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"添加资源包"
        message:@"从官方源安装，或导入本地 .rct 文件。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"官方源" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        RYOfficialPacksVC *vc = [RYOfficialPacksVC new];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        [viewer presentViewController:nav animated:YES completion:nil];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"导入 .rct" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        if (onImport) onImport();
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [viewer presentViewController:a animated:YES completion:nil];
}

#pragma mark - 资源包二级列表（桥 / 脚本）
@interface RYPackListVC : UIViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *packKey;
@property (nonatomic, assign) NSInteger mode;   // 1=桥 2=脚本
@property (nonatomic, strong) RYResourcePackInfo *pack;
@property (nonatomic, strong) UITableView *tv;
@end
@implementation RYPackListVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.mode == 1 ? @"桥" : @"脚本";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.pack = [[RYResourcePackManager shared] packForKey:self.packKey];
    self.tv = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tv.dataSource = self; self.tv.delegate = self;
    [self.view addSubview:self.tv];
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    return (self.mode == 1 ? self.pack.bridges.count : self.pack.scripts.count) ?: 1;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"l"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"l"];
    NSArray *items = self.mode == 1 ? self.pack.bridges : self.pack.scripts;
    if (items.count == 0) {
        c.textLabel.text = @"（空）"; c.detailTextLabel.text = @""; c.accessoryView = nil; return c;
    }
    NSString *n = items[ip.row];
    c.textLabel.text = n;
    if (self.mode == 1) {
        BOOL on = [self.pack.bridgeStates[n] boolValue];
        UISwitch *sw = [[UISwitch alloc] init]; sw.on = on; sw.tag = ip.row;
        [sw addTarget:self action:@selector(toggleBridge:) forControlEvents:UIControlEventValueChanged];
        c.accessoryView = sw;
        c.detailTextLabel.text = on ? @"已启用" : @"已禁用";
    } else {
        c.detailTextLabel.text = @"点击运行"; c.accessoryView = nil;
    }
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:NO];
    if (self.mode != 2 || ip.row >= self.pack.scripts.count) return;
    // 按文件名直接读源码（不用 scriptSourcesForPack——那个会跳过空文件导致行号错位）
    NSString *fname = self.pack.scripts[ip.row];
    NSString *path = [[[[[RYResourcePackManager shared] rootDir] stringByAppendingPathComponent:self.packKey]
                       stringByAppendingPathComponent:@"script"] stringByAppendingPathComponent:fname];
    NSString *src = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!src.length) {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"脚本为空或不可读"
            message:fname preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
        return;
    }
    // ★ 先关掉浮窗再发通知：否则 ResourceManagerVC 正在 present 浮窗，
    //   RunCode 里再 present 输出页会被系统拒绝（Attempt to present while presentation in progress）。
    NSString *runSrc = [src copy];
    if (self.navigationController && self.navigationController.presentingViewController) {
        [self.navigationController dismissViewControllerAnimated:YES completion:^{
            [[NSNotificationCenter defaultCenter] postNotificationName:@"RYRunScriptSource" object:runSrc];
        }];
    } else {
        [[NSNotificationCenter defaultCenter] postNotificationName:@"RYRunScriptSource" object:runSrc];
    }
}
- (void)toggleBridge:(UISwitch *)sw {
    NSString *n = self.pack.bridges[sw.tag];
    [[RYResourcePackManager shared] setBridge:n enabled:sw.on inPack:self.packKey];
    self.pack = [[RYResourcePackManager shared] packForKey:self.packKey];
    [self.tv reloadData];
    [[NSNotificationCenter defaultCenter] postNotificationName:RYPacksChangedNotification object:nil];
}
@end

#pragma mark - 资源包详情（浮窗）
@interface RYResourcePackDetailVC () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) RYResourcePackInfo *pack;
@property (nonatomic, strong) UISwitch *enableSwitch;
@end
@implementation RYResourcePackDetailVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.pack = [[RYResourcePackManager shared] packForKey:self.packKey];
    self.title = self.pack.name ?: @"资源包";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"关闭"
        style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    UITableView *tv = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.dataSource = self; tv.delegate = self;
    [self.view addSubview:tv];
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 3; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    if (s == 0) return 1;
    if (s == 1) return 3;
    return 1;
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    return s == 0 ? self.pack.name : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 0) {
        UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"intro"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"intro"];
        c.textLabel.text = [NSString stringWithFormat:@"v%@", self.pack.version ?: @"?"];
        c.detailTextLabel.text = self.pack.desc ?: @"(无简介)";
        c.detailTextLabel.numberOfLines = 0;
        c.accessoryType = UITableViewCellAccessoryNone;
        return c;
    }
    if (ip.section == 1) {
        if (ip.row == 0) {
            UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"en"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"en"];
            c.textLabel.text = @"启用此资源包"; c.textLabel.textColor = RP_TEXT;
            self.enableSwitch = [[UISwitch alloc] init]; self.enableSwitch.on = self.pack.enabled;
            [self.enableSwitch addTarget:self action:@selector(togglePack:) forControlEvents:UIControlEventValueChanged];
            c.accessoryView = self.enableSwitch;
            return c;
        }
        if (ip.row == 1) return rpMenuCell(tv, [NSString stringWithFormat:@"桥（%lu）", (unsigned long)self.pack.bridges.count], @"doc.text.fill", [UIColor systemBlueColor]);
        return rpMenuCell(tv, [NSString stringWithFormat:@"脚本（%lu）", (unsigned long)self.pack.scripts.count], @"chevron.left.forwardslash.chevron.right", [UIColor systemIndigoColor]);
    }
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"del"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"del"];
    c.textLabel.text = @"删除此包"; c.textLabel.textColor = [UIColor systemRedColor]; c.accessoryType = UITableViewCellAccessoryNone;
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:NO];
    if (ip.section == 1 && (ip.row == 1 || ip.row == 2)) {
        RYPackListVC *l = [RYPackListVC new]; l.packKey = self.packKey; l.mode = (ip.row == 1) ? 1 : 2;
        [self.navigationController pushViewController:l animated:YES];   // 系统返回箭头
    } else if (ip.section == 2) {
        [self deletePack];
    }
}
- (void)togglePack:(UISwitch *)sw {
    [[RYResourcePackManager shared] setPack:self.packKey enabled:sw.on];
    self.pack = [[RYResourcePackManager shared] packForKey:self.packKey];
    [[NSNotificationCenter defaultCenter] postNotificationName:RYPacksChangedNotification object:nil];
}
- (void)deletePack {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"删除资源包"
        message:[NSString stringWithFormat:@"确认删除「%@」？", self.pack.name] preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *_) {
        [[RYResourcePackManager shared] deletePack:self.packKey];
        [[NSNotificationCenter defaultCenter] postNotificationName:RYPacksChangedNotification object:nil];
        [self close];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
@end

#pragma mark - 环形进度按钮（替换 accessoryView，点击取消）
@interface RPRingButton : UIView
@property (nonatomic, strong) CAShapeLayer *trackLayer, *progressLayer;
@property (nonatomic, copy) void (^onCancel)(void);
- (void)setProgressValue:(CGFloat)p;
@end
@implementation RPRingButton
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _trackLayer = [CAShapeLayer layer]; _trackLayer.fillColor = [UIColor clearColor].CGColor;
        _trackLayer.strokeColor = [UIColor systemGray4Color].CGColor; _trackLayer.lineWidth = 3;
        [self.layer addSublayer:_trackLayer];
        _progressLayer = [CAShapeLayer layer]; _progressLayer.fillColor = [UIColor clearColor].CGColor;
        _progressLayer.strokeColor = [UIColor systemBlueColor].CGColor; _progressLayer.lineWidth = 3;
        _progressLayer.lineCap = kCALineCapRound; _progressLayer.strokeEnd = 0;
        [self.layer addSublayer:_progressLayer];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cancel:)];
        [self addGestureRecognizer:tap];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat r = self.bounds.size.width/2 - 3;
    UIBezierPath *p = [UIBezierPath bezierPathWithArcCenter:CGPointMake(self.bounds.size.width/2, self.bounds.size.height/2)
        radius:r startAngle:-M_PI_2 endAngle:M_PI_2*3 clockwise:YES];
    _trackLayer.path = p.CGPath; _progressLayer.path = p.CGPath;
    _trackLayer.frame = self.bounds; _progressLayer.frame = self.bounds;
}
- (void)setProgressValue:(CGFloat)p { _progressLayer.strokeEnd = MAX(0, MIN(1, p)); }
- (void)cancel:(UITapGestureRecognizer *)g { if (self.onCancel) self.onCancel(); }
@end

#pragma mark - 官方源
static BOOL rpVersionOlder(NSString *a, NSString *b) {
    NSArray *x = [a componentsSeparatedByString:@"."], *y = [b componentsSeparatedByString:@"."];
    NSInteger xi = [x.firstObject integerValue], yi = [y.firstObject integerValue];
    if (xi != yi) return xi < yi;
    return (x.count>1?[x[1] integerValue]:0) < (y.count>1?[y[1] integerValue]:0);
}

@interface RYOfficialPacksVC () <UITableViewDataSource, UITableViewDelegate, NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSArray<NSDictionary *> *remote;
@property (nonatomic, strong) UITableView *tv;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSURLSessionDownloadTask *> *tasks;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSURLSession *> *sessions;
@property (nonatomic, strong) NSMutableDictionary<NSString *, RPRingButton *> *rings;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *names;   // key -> rct name
@property (nonatomic, copy) NSString *versionError;
@end
@implementation RYOfficialPacksVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.title = @"官方资源包";
    self.tasks = [NSMutableDictionary dictionary];
    self.sessions = [NSMutableDictionary dictionary];
    self.rings = [NSMutableDictionary dictionary];
    self.names = [NSMutableDictionary dictionary];
    self.tv = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    self.tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tv.dataSource = self; self.tv.delegate = self;
    [self.view addSubview:self.tv];
    [[RYResourcePackManager shared] fetchOfficialPacks:^(NSArray *packs, NSString *error, NSString *versionError) {
        if (error) {
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"获取失败" message:error preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:a animated:YES completion:nil];
            return;
        }
        self.remote = packs;
        self.versionError = versionError;
        [self.tv reloadData];
        if (versionError) {
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"版本清单不可用"
                message:[NSString stringWithFormat:@"%@\n包列表正常，但版本可能显示不准确。", versionError]
                preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:a animated:YES completion:nil];
        }
    }];
}
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; for (NSURLSessionDownloadTask *t in self.tasks.allValues) [t cancel]; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.remote.count ?: 1; }
// 椭圆形按钮：白字 + 状态底色
- (UIButton *)pillButton:(NSString *)title color:(UIColor *)color tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    b.backgroundColor = color; b.layer.cornerRadius = 14; b.clipsToBounds = YES;
    b.frame = CGRectMake(0, 0, MAX(64, title.length*16+24), 28);
    b.tag = tag;
    [b addTarget:self action:@selector(install:) forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"o"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"o"];
    if (!self.remote.count) { c.textLabel.text = @"（暂无官方包）"; c.detailTextLabel.text = @""; c.accessoryView = nil; return c; }
    NSDictionary *item = self.remote[ip.row];
    NSString *key = [[item[@"name"] ?: @"" stringByDeletingPathExtension] copy];
    RYResourcePackInfo *local = [[RYResourcePackManager shared] packForKey:key];
    NSString *ver = item[@"version"];
    c.textLabel.text = key;   // 统一用包标识名，不区分内置/用户
    if (self.versionError) {
        c.detailTextLabel.text = @"官方版本未知（清单不可用）";
    } else if (local) {
        c.detailTextLabel.text = [NSString stringWithFormat:@"本地 v%@ · 官方 v%@", local.version ?: @"?", ver ?: @"?"];
    } else {
        c.detailTextLabel.text = [NSString stringWithFormat:@"官方 v%@", ver ?: @"?"];
    }
    if (self.tasks[key]) {
        RPRingButton *ring = self.rings[key] ?: [[RPRingButton alloc] initWithFrame:CGRectMake(0, 0, 28, 28)];
        self.rings[key] = ring;
        __weak typeof(self) ws = self; __weak NSString *wk = key;
        ring.onCancel = ^{ [ws.tasks[wk] cancel]; };
        c.accessoryView = ring;
    } else {
        UIColor *col; NSString *lab;
        if (!local) { col = [UIColor systemGreenColor]; lab = @"安装"; }
        else if (rpVersionOlder(local.version ?: @"0", ver)) { col = [UIColor systemBlueColor]; lab = @"更新"; }
        else { col = [UIColor systemGrayColor]; lab = @"已安装"; }
        c.accessoryView = [self pillButton:lab color:col tag:ip.row];
    }
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:NO];
    if (!self.remote.count) return;
    NSString *key = [[self.remote[ip.row][@"name"] ?: @"" stringByDeletingPathExtension] copy];
    RYResourcePackInfo *local = [[RYResourcePackManager shared] packForKey:key];
    if (local) {
        RYResourcePackDetailVC *d = [RYResourcePackDetailVC new]; d.packKey = key;
        [self.navigationController pushViewController:d animated:YES];
    }
}
- (void)install:(UIButton *)sender {
    NSDictionary *item = self.remote[sender.tag];
    NSString *url = item[@"download"] ?: @"";
    if (!url.length) return;
    NSString *key = [[item[@"name"] ?: @"" stringByDeletingPathExtension] copy];
    if (self.tasks[key]) return;   // 同包不重复下载（不同包可并发）

    self.names[key] = item[@"name"] ?: key;
    [self.tasks setObject:[NSNull null] forKey:key];   // 占位，cell 立刻显示环
    [self.tv reloadData];

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    NSURLSession *sess = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    self.sessions[key] = sess;
    NSURLSessionDownloadTask *t = [sess downloadTaskWithRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:url]]];
    self.tasks[key] = t;
    [t resume];
}

- (NSString *)keyForTask:(NSURLSessionTask *)t session:(NSURLSession *)s {
    for (NSString *k in self.tasks.allKeys) if (self.tasks[k] == t || self.sessions[k] == s) return k;
    return nil;
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)bw totalBytesWritten:(int64_t)tw totalBytesExpectedToWrite:(int64_t)te {
    NSString *k = [self keyForTask:t session:s];
    if (k && te > 0) [self.rings[k] setProgressValue:(CGFloat)tw/(CGFloat)te];
}
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)loc {
    NSString *k = [self keyForTask:t session:s];
    if (!k) return;
    NSData *raw = [NSData dataWithContentsOfURL:loc];
    if (!raw) return;
    // download 现在指向 api.github.com 的 contents JSON → 从 base64 content 解码出真正的 .rct
    NSDictionary *j = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
    NSString *b64 = j[@"content"];
    NSData *data = [b64 isKindOfClass:[NSString class]]
        ? [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters]
        : raw;   // 兼容旧直链（若 download_url 仍在）
    if (!data) return;
    NSDictionary *res = [[RYResourcePackManager shared] installOfficialPack:self.names[k] data:data];
    BOOL ok = [res[@"ok"] boolValue];
    NSString *title = ok ? @"安装成功" : @"安装失败";
    NSString *msg = ok ? [NSString stringWithFormat:@"%@ v%@", res[@"name"], res[@"version"]] : (res[@"error"] ?: @"");
    if (ok) [[NSNotificationCenter defaultCenter] postNotificationName:RYPacksChangedNotification object:nil];
    dispatch_async(dispatch_get_main_queue(), ^{ [self alert:title msg:msg]; });
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e {
    [s finishTasksAndInvalidate];
    NSString *k = [self keyForTask:t session:s];
    if (k) {
        [self.tasks removeObjectForKey:k]; [self.sessions removeObjectForKey:k];
        [self.rings removeObjectForKey:k]; [self.names removeObjectForKey:k];
        [self.tv reloadData];

    }
    if (e && e.code != NSURLErrorCancelled) [self alert:@"下载失败" msg:e.localizedDescription ?: @""];
}
- (void)alert:(NSString *)title msg:(NSString *)msg {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
@end
