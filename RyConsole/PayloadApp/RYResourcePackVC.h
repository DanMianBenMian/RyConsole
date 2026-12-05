//
//  RYResourcePackVC.h — 资源包 UI（V2.6.1）
//
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface RYResourcePackDetailVC : UIViewController
@property (nonatomic, copy) NSString *packKey;
@end

@interface RYOfficialPacksVC : UIViewController
@end

// 添加资源包入口（官方源 / 导入.rct 二选一）；viewer 用来 present
void RYPresentAddPackPicker(UIViewController *viewer, void (^onImport)(void));
