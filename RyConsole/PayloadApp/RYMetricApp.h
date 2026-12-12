//
//  RYMetricApp.h — MetricMeasurement dylib 宿主集成（V2.6.8）
//  dlopen 内嵌 dylib；全屏窗口 + 类 Mac 红绿灯（最小化/关闭）+ 诊断悬浮球；CLI 数据命令。
//
#import <UIKit/UIKit.h>

@interface RYMetricApp : NSObject
+ (instancetype)shared;
/// 打开全屏窗口（从 from VC present）。dylib 加载失败返回错误串，成功返回 nil。
- (NSString *)openFrom:(UIViewController *)from;
/// 最小化：窗口消失但宿主保活，顶层显示悬浮球
- (void)minimize;
/// 彻底关闭：窗口 + 悬浮球都移除，释放 VC
- (void)closeApp;
/// 悬浮球点击 → 重新打开窗口
- (void)restoreFromBall;
/// CLI：跑一次 trace，返回进程列表 JSON（不开 GUI）。blocking（内部等 semaphore），请在后台线程调。
- (NSString *)processesJSON;
/// dylib 是否已加载
- (BOOL)isLoaded;
@end
