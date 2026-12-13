//
//  RYMetricApp.h — 内嵌 dylib App 宿主（V2.6.9）
//  管理多个内嵌 App（MetricMeasurement / CoreMedia PoC）：
//   • 全屏窗口（右上角液态玻璃红绿灯：最小化/关闭）
//   • 后台恢复（不再重启）；右侧小白条（仅后台时出现）→ 居中多任务菜单
//   • CLI：App 列表 / 进程数据 / PoC 产物导出
//
#import <UIKit/UIKit.h>

@interface RYAppInfo : NSObject
@property (nonatomic, copy) NSString *key;           // "metric" / "coremedia"
@property (nonatomic, copy) NSString *name;          // 显示名
@property (nonatomic, copy) NSString *dylibName;     // bundle 内 dylib 文件名（不含扩展）
@property (nonatomic, copy) NSString *createSymbol;  // C 导出：创建 VC
@property (nonatomic, copy) NSString *dataSymbol;    // C 导出：返回 JSON 数据（可 nil）
@property (nonatomic, copy) NSString *iconName;      // 系统图标 SF Symbol（无真图标时用）
@property (nonatomic, copy) NSString *minOS;         // 最低可用系统版本
@property (nonatomic, copy) NSString *maxOS;         // 最高可用系统版本（修复版本前）；nil=无上限
@property (nonatomic, copy) NSString *detail;        // 简介
@end

@interface RYMetricApp : NSObject
+ (instancetype)shared;
/// 所有内置 App 的元数据（数据驱动，CLI/appList 与选项卡共用）
- (NSArray<RYAppInfo *> *)allApps;
/// 当前系统版本适用的 App
- (NSArray<RYAppInfo *> *)applicableApps;
- (RYAppInfo *)appByKey:(NSString *)key;
/// 打开（若已后台则恢复，不重启）。err 非空=失败
- (NSString *)openApp:(NSString *)key from:(UIViewController *)from;
- (void)minimizeApp:(NSString *)key;
- (void)closeApp:(NSString *)key;
/// 当前处于后台（已打开但未显示）的 App key 列表
- (NSArray<NSString *> *)backgroundedKeys;
/// 是否有任何 App 已打开（前台或后台）
- (BOOL)isAppOpened:(NSString *)key;
/// App 数据（CLI 用，不开 GUI）：返回 JSON 字符串
- (NSString *)dataForApp:(NSString *)key;
/// CLI：指定路径跑 CoreMedia PoC（同步阻塞，不开 GUI）；返回 JSON
- (NSString *)runCoreMediaPoCAtPath:(NSString *)path;
/// 显示多任务菜单（白条点击 / CLI 触发）
- (void)showTaskSwitcherFrom:(UIViewController *)from;
/// 刷新白条可见性（有后台 App 才显示）
- (void)refreshSwitcherBar;
@end
