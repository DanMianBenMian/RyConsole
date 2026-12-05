//
//  RYResourcePackVC.m — 资源包详情面板 / 官方源页面 / 添加入口（V2.6.1）
//
#import "RYResourcePackVC.h"
#import "RYResourcePack.h"

#define RP_BG      [UIColor systemBackgroundColor]
#define RP_PANEL   [UIColor secondarySystemBackgroundColor]
#define RP_TEXT    [UIColor labelColor]
#define RP_MUTED   [UIColor secondaryLabelColor]
#define RP_ACCENT  [UIColor systemBlueColor]

#pragma mark - 通用工具
static void rpAddCloseButton(UIViewController *vc, SEL action) {
    UIBarButtonItem *b = [[UIBarButtonItem alloc] initWithTitle:@"关闭" style:UIBarButtonItemStylePlain target:vc action:action];
    vc.navigationItem.leftBarButtonItem = b;
}

#pragma mark - 添加资源包入口
void RYPresentAddPackPicker(UIViewController *viewer, void (^onImport)(void)) {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"添加资源包"
        message:@"从官方源安装，或导入本地 .rct 文件。" preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"官方源" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        RYOfficialPacksVC *vc = [RYOfficialPacksVC new];
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationFullScreen;
        [viewer presentViewController:nav animated:YES completion:nil];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"导入 .rct" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        if (onImport) onImport();
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [viewer presentViewController:a animated:YES completion:nil];
}

#pragma mark - 资源包详情面板
@interface RYResourcePackDetailVC () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) RYResourcePackInfo *pack;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, strong) NSArray *items;      // 当前列表（脚本/桥）
@property (nonatomic, assign) NSInteger mode;      // 0=详情, 1=桥, 2=脚本
@end

@implementation RYResourcePackDetailVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = RP_BG;
    self.title = @"资源包";
    rpAddCloseButton(self, @selector(close));
    self.pack = [[RYResourcePackManager shared] packForKey:self.packKey];
    self.mode = 0;
    [self buildDetail];
}

- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)buildDetail {
    for (UIView *v in self.view.subviews) [v removeFromSuperview];
    self.navigationItem.title = self.pack.name ?: @"资源包";
    UIScrollView *sv = [[UIScrollView alloc] init];
    sv.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:sv];

    UIView *content = [[UIView alloc] init];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [sv addSubview:content];

    // 介绍卡
    UIView *intro = [[UIView alloc] init];
    intro.translatesAutoresizingMaskIntoConstraints = NO;
    intro.backgroundColor = RP_PANEL;
    intro.layer.cornerRadius = 12;
    [content addSubview:intro];
    UILabel *name = [[UILabel alloc] init];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.text = self.pack.name ?: @"?";
    name.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    name.textColor = RP_TEXT;
    [intro addSubview:name];
    UILabel *desc = [[UILabel alloc] init];
    desc.translatesAutoresizingMaskIntoConstraints = NO;
    desc.text = self.pack.desc ?: @"(无简介)";
    desc.font = [UIFont systemFontOfSize:13];
    desc.textColor = RP_MUTED;
    desc.numberOfLines = 0;
    [intro addSubview:desc];
    UILabel *meta = [[UILabel alloc] init];
    meta.translatesAutoresizingMaskIntoConstraints = NO;
    meta.text = [NSString stringWithFormat:@"%@ · v%@ · %lu 桥 / %lu 脚本",
                 self.pack.builtin ? @"内置包（可禁用/删除）" : @"用户包", self.pack.version ?: @"?",
                 (unsigned long)self.pack.bridges.count, (unsigned long)self.pack.scripts.count];
    meta.font = [UIFont systemFontOfSize:11];
    meta.textColor = RP_MUTED;
    [intro addSubview:meta];

    // 启用开关（像桥那样）
    UILabel *enLbl = [[UILabel alloc] init];
    enLbl.translatesAutoresizingMaskIntoConstraints = NO;
    enLbl.text = @"启用此资源包";
    enLbl.font = [UIFont systemFontOfSize:14];
    enLbl.textColor = RP_TEXT;
    [content addSubview:enLbl];
    self.enableSwitch = [[UISwitch alloc] init];
    self.enableSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    self.enableSwitch.on = self.pack.enabled;
    [self.enableSwitch addTarget:self action:@selector(togglePack:) forControlEvents:UIControlEventValueChanged];
    [content addSubview:self.enableSwitch];

    // 渐进式披露按钮
    UIButton *brBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    brBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [brBtn setTitle:[NSString stringWithFormat:@"桥（%lu）›", (unsigned long)self.pack.bridges.count] forState:UIControlStateNormal];
    brBtn.titleLabel.font = [UIFont systemFontOfSize:15];
    brBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [brBtn addTarget:self action:@selector(showBridges) forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:brBtn];
    UIButton *scBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    scBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [scBtn setTitle:[NSString stringWithFormat:@"脚本（%lu）›", (unsigned long)self.pack.scripts.count] forState:UIControlStateNormal];
    scBtn.titleLabel.font = [UIFont systemFontOfSize:15];
    scBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    [scBtn addTarget:self action:@selector(showScripts) forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:scBtn];

    // 打开文件 App
    UIButton *filesBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    filesBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [filesBtn setTitle:@"在文件 App 中打开资源包目录" forState:UIControlStateNormal];
    filesBtn.titleLabel.font = [UIFont systemFontOfSize:14];
    [filesBtn addTarget:self action:@selector(openFiles) forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:filesBtn];

    // 底部删除
    UIButton *delBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    delBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [delBtn setTitle:@"删除此包" forState:UIControlStateNormal];
    [delBtn setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
    delBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [delBtn addTarget:self action:@selector(deletePack) forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:delBtn];

    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [sv.topAnchor constraintEqualToAnchor:g.topAnchor], [sv.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [sv.trailingAnchor constraintEqualToAnchor:g.trailingAnchor], [sv.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
        [content.topAnchor constraintEqualToAnchor:sv.topAnchor constant:16],
        [content.leadingAnchor constraintEqualToAnchor:sv.leadingAnchor constant:20],
        [content.trailingAnchor constraintEqualToAnchor:sv.trailingAnchor constant:-20],
        [content.bottomAnchor constraintEqualToAnchor:sv.bottomAnchor constant:-24],
        [content.widthAnchor constraintEqualToAnchor:sv.widthAnchor constant:-40],
        [intro.topAnchor constraintEqualToAnchor:content.topAnchor],
        [intro.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [intro.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [name.topAnchor constraintEqualToAnchor:intro.topAnchor constant:14],
        [name.leadingAnchor constraintEqualToAnchor:intro.leadingAnchor constant:14],
        [name.trailingAnchor constraintEqualToAnchor:intro.trailingAnchor constant:-14],
        [desc.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:8],
        [desc.leadingAnchor constraintEqualToAnchor:intro.leadingAnchor constant:14],
        [desc.trailingAnchor constraintEqualToAnchor:intro.trailingAnchor constant:-14],
        [meta.topAnchor constraintEqualToAnchor:desc.bottomAnchor constant:8],
        [meta.leadingAnchor constraintEqualToAnchor:intro.leadingAnchor constant:14],
        [meta.trailingAnchor constraintEqualToAnchor:intro.trailingAnchor constant:-14],
        [meta.bottomAnchor constraintEqualToAnchor:intro.bottomAnchor constant:-12],
        [enLbl.topAnchor constraintEqualToAnchor:intro.bottomAnchor constant:20],
        [enLbl.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [self.enableSwitch.centerYAnchor constraintEqualToAnchor:enLbl.centerYAnchor],
        [self.enableSwitch.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [brBtn.topAnchor constraintEqualToAnchor:enLbl.bottomAnchor constant:20],
        [brBtn.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [brBtn.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [scBtn.topAnchor constraintEqualToAnchor:brBtn.bottomAnchor constant:12],
        [scBtn.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [scBtn.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [filesBtn.topAnchor constraintEqualToAnchor:scBtn.bottomAnchor constant:24],
        [filesBtn.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [delBtn.topAnchor constraintEqualToAnchor:filesBtn.bottomAnchor constant:32],
        [delBtn.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [delBtn.bottomAnchor constraintEqualToAnchor:content.bottomAnchor]
    ]];
}

- (void)togglePack:(UISwitch *)sw {
    [[RYResourcePackManager shared] setPack:self.packKey enabled:sw.on];
    self.pack = [[RYResourcePackManager shared] packForKey:self.packKey];
}
- (void)showBridges { [self showList:1]; }
- (void)showScripts { [self showList:2]; }

- (void)showList:(NSInteger)mode {
    self.mode = mode;
    self.items = (mode == 1) ? self.pack.bridges : self.pack.scripts;
    for (UIView *v in self.view.subviews) [v removeFromSuperview];
    self.navigationItem.title = (mode == 1) ? @"桥" : @"脚本";
    UITableView *tv = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    tv.backgroundColor = RP_BG;
    tv.dataSource = self; tv.delegate = self;
    [self.view addSubview:tv];
    UIButton *back = [UIButton buttonWithType:UIButtonTypeSystem];
    [back setTitle:@"‹ 返回资源包" forState:UIControlStateNormal];
    back.titleLabel.font = [UIFont systemFontOfSize:14];
    [back addTarget:self action:@selector(backToDetail) forControlEvents:UIControlEventTouchUpInside];
    tv.tableHeaderView = back;
    [back sizeToFit];
    CGRect f = tv.tableHeaderView.frame; f.size.height = 40; tv.tableHeaderView.frame = f;
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [tv.topAnchor constraintEqualToAnchor:g.topAnchor], [tv.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [tv.trailingAnchor constraintEqualToAnchor:g.trailingAnchor], [tv.bottomAnchor constraintEqualToAnchor:g.bottomAnchor]
    ]];
}
- (void)backToDetail { [self buildDetail]; }

- (void)openFiles {
    NSString *dir = [[[RYResourcePackManager shared] rootDir] stringByAppendingPathComponent:self.packKey];
    NSURL *u = [NSURL fileURLWithPath:dir isDirectory:YES];
    if ([[UIApplication sharedApplication] canOpenURL:u]) {
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    } else {
        UIAlertController *a = [UIAlertController alertControllerWithTitle:@"无法打开"
            message:[NSString stringWithFormat:@"文件 App 不支持直接跳转目录。\\n路径: %@", dir]
            preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:a animated:YES completion:nil];
    }
}
- (void)deletePack {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"删除资源包"
        message:[NSString stringWithFormat:@"确认删除「%@」？此操作不可撤销。", self.pack.name]
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *_) {
        [[RYResourcePackManager shared] deletePack:self.packKey];
        [self close];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - table
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.items.count ?: 1; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"c"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
    c.backgroundColor = RP_PANEL;
    if (self.items.count == 0) {
        c.textLabel.text = self.mode == 1 ? @"（无桥）" : @"（无脚本）";
        c.detailTextLabel.text = @""; c.accessoryView = nil; return c;
    }
    NSString *n = self.items[ip.row];
    c.textLabel.text = n;
    if (self.mode == 1) {
        BOOL on = [self.pack.bridgeStates[n] boolValue];
        UISwitch *sw = [[UISwitch alloc] init]; sw.on = on; sw.tag = ip.row;
        [sw addTarget:self action:@selector(toggleBridge:) forControlEvents:UIControlEventValueChanged];
        c.accessoryView = sw;
        c.detailTextLabel.text = on ? @"已启用" : @"已禁用";
    } else {
        c.detailTextLabel.text = @"脚本（点击运行）";
        c.accessoryView = nil;
    }
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:NO];
    if (self.mode == 2 && self.items.count) {
        // 脚本：用通知交给主引擎执行（避免耦合）
        NSString *script = [[[RYResourcePackManager shared] scriptSourcesForPack:self.packKey] objectAtIndex:ip.row];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"RYRunScriptSource" object:script];
    }
}
- (void)toggleBridge:(UISwitch *)sw {
    NSString *n = self.items[sw.tag];
    [[RYResourcePackManager shared] setBridge:n enabled:sw.on inPack:self.packKey];
    self.pack = [[RYResourcePackManager shared] packForKey:self.packKey];
    [[self.view.subviews firstObject] reloadData];
}
@end

#pragma mark - 官方源页面
#pragma mark - 环形进度（App Store 风格：蓝色环 + 中间蓝色方块，点击取消）
@interface RPDownloadRing : UIView
@property (nonatomic, strong) CAShapeLayer *trackLayer;
@property (nonatomic, strong) CAShapeLayer *progressLayer;
@property (nonatomic, strong) UIView *square;
@property (nonatomic, copy) void (^onCancel)(void);
- (void)setProgressValue:(CGFloat)p;
@end

@implementation RPDownloadRing
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        _trackLayer = [CAShapeLayer layer];
        _trackLayer.fillColor = [UIColor clearColor].CGColor;
        _trackLayer.strokeColor = [UIColor systemGray4Color].CGColor;
        _trackLayer.lineWidth = 5;
        _trackLayer.lineCap = kCALineCapRound;
        [self.layer addSublayer:_trackLayer];

        _progressLayer = [CAShapeLayer layer];
        _progressLayer.fillColor = [UIColor clearColor].CGColor;
        _progressLayer.strokeColor = [UIColor systemBlueColor].CGColor;
        _progressLayer.lineWidth = 5;
        _progressLayer.lineCap = kCALineCapRound;
        _progressLayer.strokeEnd = 0;
        [self.layer addSublayer:_progressLayer];

        // 中间蓝色圆角方块（App Store 图标风格），点击取消
        CGFloat sq = 34;
        _square = [[UIView alloc] initWithFrame:CGRectMake((frame.size.width - sq)/2, (frame.size.height - sq)/2, sq, sq)];
        _square.backgroundColor = [UIColor systemBlueColor];
        _square.layer.cornerRadius = 8;
        _square.userInteractionEnabled = YES;
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cancelTapped)];
        [_square addGestureRecognizer:tap];
        [self addSubview:_square];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat r = self.bounds.size.width / 2 - 6;
    UIBezierPath *p = [UIBezierPath bezierPathWithArcCenter:CGPointMake(self.bounds.size.width/2, self.bounds.size.height/2)
                                                     radius:r startAngle:-M_PI_2 endAngle:M_PI_2*3 clockwise:YES];
    _trackLayer.path = p.CGPath;
    _progressLayer.path = p.CGPath;
    _trackLayer.frame = self.bounds;
    _progressLayer.frame = self.bounds;
    CGFloat sq = 34;
    _square.frame = CGRectMake((self.bounds.size.width - sq)/2, (self.bounds.size.height - sq)/2, sq, sq);
}
- (void)setProgressValue:(CGFloat)p { _progressLayer.strokeEnd = MAX(0, MIN(1, p)); }
- (void)cancelTapped { if (self.onCancel) self.onCancel(); }
@end

@interface RYOfficialPacksVC () <UITableViewDataSource, UITableViewDelegate, NSURLSessionDownloadDelegate>
@property (nonatomic, strong) NSArray<NSDictionary *> *remote;
@property (nonatomic, strong) UITableView *tv;
@property (nonatomic, strong) UIActivityIndicatorView *spin;
@property (nonatomic, strong) UIView *downloadMask;
@property (nonatomic, strong) RPDownloadRing *ring;
@property (nonatomic, strong) NSURLSessionDownloadTask *downloadTask;
@property (nonatomic, assign) BOOL downloading;
@property (nonatomic, copy) NSString *pendingPackName;
@property (nonatomic, assign) NSInteger pendingRow;
@end

// 版本号比较：v1 < v2 返回 YES（简单 x.y 数值比较）
static BOOL rpVersionOlder(NSString *a, NSString *b) {
    NSArray *x = [a componentsSeparatedByString:@"."], *y = [b componentsSeparatedByString:@"."];
    NSInteger xi = [x.firstObject integerValue], yi = [y.firstObject integerValue];
    if (xi != yi) return xi < yi;
    NSInteger xj = x.count > 1 ? [x[1] integerValue] : 0;
    NSInteger yj = y.count > 1 ? [y[1] integerValue] : 0;
    return xj < yj;
}

@implementation RYOfficialPacksVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = RP_BG;
    self.title = @"官方资源包";
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"返回"
        style:UIBarButtonItemStylePlain target:self action:@selector(back)];
    self.tv = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tv.translatesAutoresizingMaskIntoConstraints = NO;
    self.tv.backgroundColor = RP_BG; self.tv.dataSource = self; self.tv.delegate = self;
    [self.view addSubview:self.tv];
    self.spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spin.translatesAutoresizingMaskIntoConstraints = NO; self.spin.hidesWhenStopped = YES;
    [self.view addSubview:self.spin];
    UILayoutGuide *g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.tv.topAnchor constraintEqualToAnchor:g.topAnchor constant:8],
        [self.tv.leadingAnchor constraintEqualToAnchor:g.leadingAnchor],
        [self.tv.trailingAnchor constraintEqualToAnchor:g.trailingAnchor],
        [self.tv.bottomAnchor constraintEqualToAnchor:g.bottomAnchor],
        [self.spin.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.spin.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor]
    ]];
    [self.spin startAnimating];
    [[RYResourcePackManager shared] fetchOfficialPacks:^(NSArray *packs, NSString *error) {
        [self.spin stopAnimating];
        if (error) {
            UIAlertController *a = [UIAlertController alertControllerWithTitle:@"获取官方源失败" message:error preferredStyle:UIAlertControllerStyleAlert];
            [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:a animated:YES completion:nil];
            return;
        }
        self.remote = packs;
        [self.tv reloadData];
    }];
}
- (void)back {
    if (self.downloading) {
        // 下载中禁止退出官方源页面（点击方块可取消下载）
        return;
    }
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.remote.count ?: 1; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"o"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"o"];
    c.backgroundColor = RP_PANEL;
    if (self.remote.count == 0) {
        c.textLabel.text = @"（官方源暂无资源包）"; c.detailTextLabel.text = @""; c.accessoryView = nil; return c;
    }
    NSDictionary *item = self.remote[ip.row];
    NSString *name = item[@"name"] ?: @"?";
    NSString *key = [name stringByDeletingPathExtension];
    RYResourcePackInfo *local = [[RYResourcePackManager shared] packForKey:key];
    NSString *remoteVer = item[@"version"] ?: @"?";
    c.textLabel.text = name;
    c.detailTextLabel.text = local ? [NSString stringWithFormat:@"本地 v%@ · 官方 v%@", local.version ?: @"?", remoteVer]
                                   : [NSString stringWithFormat:@"官方 v%@", remoteVer];
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    NSString *label; UIColor *color;
    if (!local) { label = @"安装"; color = [UIColor systemGreenColor]; }
    else if (rpVersionOlder(local.version ?: @"0", remoteVer)) { label = @"更新"; color = [UIColor systemBlueColor]; }
    else { label = @"已安装"; color = [UIColor systemGrayColor]; }
    [btn setTitle:label forState:UIControlStateNormal];
    [btn setTitleColor:color forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [btn sizeToFit]; CGRect f = btn.frame; f.size.width = MAX(f.size.width + 16, 64); btn.frame = f;
    btn.tag = ip.row;
    [btn addTarget:self action:@selector(install:) forControlEvents:UIControlEventTouchUpInside];
    c.accessoryView = btn;
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:NO];
    if (!self.remote.count) return;
    NSDictionary *item = self.remote[ip.row];
    NSString *key = [[item[@"name"] ?: @"" stringByDeletingPathExtension] copy];
    RYResourcePackInfo *local = [[RYResourcePackManager shared] packForKey:key];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:item[@"name"] ?: @"资源包"
        message:local ? [NSString stringWithFormat:@"%@\\n本地已安装 v%@", local.desc ?: @"", local.version ?: @"?"] : @"仓库官方资源包，点击右侧安装。"
        preferredStyle:UIAlertControllerStyleAlert];
    if (local) {
        [a addAction:[UIAlertAction actionWithTitle:@"查看已装包" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
            RYResourcePackDetailVC *d = [RYResourcePackDetailVC new]; d.packKey = key;
            UINavigationController *n = [[UINavigationController alloc] initWithRootViewController:d];
            n.modalPresentationStyle = UIModalPresentationFullScreen;
            [self presentViewController:n animated:YES completion:nil];
        }]];
    }
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
- (void)install:(UIButton *)sender {
    if (self.downloading) return;
    NSDictionary *item = self.remote[sender.tag];
    NSString *urlStr = item[@"download"] ?: @"";
    if (!urlStr.length) return;

    self.downloading = YES;
    self.pendingPackName = item[@"name"] ?: @"资源包";
    self.pendingRow = sender.tag;
    self.navigationItem.leftBarButtonItem.enabled = NO;

    // 全屏遮罩 + 环形进度（点击中间方块取消）
    UIView *mask = [[UIView alloc] initWithFrame:self.view.bounds];
    mask.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.45];
    mask.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:mask];
    self.downloadMask = mask;

    CGFloat R = 110;
    RPDownloadRing *ring = [[RPDownloadRing alloc] initWithFrame:CGRectMake((self.view.bounds.size.width-R)/2, (self.view.bounds.size.height-R)/2-30, R, R)];
    ring.autoresizingMask = (UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                             UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin);
    [mask addSubview:ring];
    self.ring = ring;
    __weak typeof(self) ws = self;
    ring.onCancel = ^{ [ws cancelDownload]; };

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(0, CGRectGetMaxY(ring.frame)+14, self.view.bounds.size.width, 20)];
    lbl.text = [NSString stringWithFormat:@"正在下载 %@", ws.pendingPackName];
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [mask addSubview:lbl];

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:[NSOperationQueue mainQueue]];
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:urlStr]
                                        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:60];
    self.downloadTask = [session downloadTaskWithRequest:req];
    [self.downloadTask resume];
}

- (void)cancelDownload {
    [self.downloadTask cancel];
    // didCompleteWithError 会清理 UI
}

#pragma mark - NSURLSessionDownloadDelegate
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten totalBytesWritten:(int64_t)totalBytesWritten totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (totalBytesExpectedToWrite > 0) [self.ring setProgressValue:(CGFloat)totalBytesWritten / (CGFloat)totalBytesExpectedToWrite];
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask
 didFinishDownloadingToURL:(NSURL *)location {
    NSData *data = [NSData dataWithContentsOfURL:location];
    if (data) {
        NSDictionary *res = [[RYResourcePackManager shared] installOfficialPack:self.pendingPackName data:data];
        BOOL ok = [res[@"ok"] boolValue];
        NSString *title = ok ? @"安装成功" : @"安装失败";
        NSString *msg = ok ? [NSString stringWithFormat:@"%@ v%@", res[@"name"], res[@"version"]] : (res[@"error"] ?: @"");
        dispatch_async(dispatch_get_main_queue(), ^{ [self alert:title msg:msg]; });
    }
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    [session finishTasksAndInvalidate];
    [self.downloadMask removeFromSuperview];
    self.downloadMask = nil;
    self.ring = nil;
    self.downloading = NO;
    self.downloadTask = nil;
    self.navigationItem.leftBarButtonItem.enabled = YES;
    [self.tv reloadData];
    if (error && error.code != NSURLErrorCancelled) {
        [self alert:@"下载失败" msg:error.localizedDescription ?: @""];
    }
}
- (void)alert:(NSString *)title msg:(NSString *)msg {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}
@end
