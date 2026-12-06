//
//  RYUpdateUI.h — 软件更新检查 / 更新日志 / 软件更新浮窗 / 启动横幅（V2.6.3）
//
#import <UIKit/UIKit.h>

// 更新信息（从 GitHub Releases latest 解析）
@interface RYUpdateInfo : NSObject
@property (nonatomic, copy) NSString *version;   // "2.6.3"
@property (nonatomic, copy) NSString *build;     // "86"
@property (nonatomic, copy) NSString *notes;     // release body（更新内容）
@property (nonatomic, assign) BOOL hasUpdate;
@end

@interface RYUpdateChecker : NSObject
// 异步检查；结果回主线程。无更新时 hasUpdate=NO。失败 info=nil。
+ (void)checkWithCompletion:(void (^)(RYUpdateInfo *info, NSString *error))done;
@end

// 软件更新页（浮窗）：先显示「正在检查更新」，检查后显示版本+更新内容+前往查看
// from: 用来 present 的 VC
void RYPresentSoftwareUpdate(UIViewController *from);

// 更新日志页：显示当前版本 + 内置更新内容（本地 changelog，离线可用）
void RYPresentChangelog(UIViewController *from);

// 启动更新提示横幅：有更新时顶部渐显液态玻璃消息，5s 无响应渐隐
// 点击查看 → 横幅消失并 present 软件更新页
void RYShowUpdateBannerIfNeeded(UIViewController *from, RYUpdateInfo *info);
