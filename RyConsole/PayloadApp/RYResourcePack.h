//
//  RYResourcePack.h — RyConsole 资源包系统（V2.6.0）
//
//  资源包 = .rct 文件（本质 zip），解压到 Documents/ResourcePacks/<包名>/，结构：
//    system.json   { name, description, version, builtin }
//    bridge/*.js   桥脚本（可单独禁用）
//    script/*.js   普通脚本
//
//  所有包（含内置）都可禁用/删除；状态持久化到 Documents/.ryc_resourcepack_states.json
//
#import <Foundation/Foundation.h>

@interface RYResourcePackInfo : NSObject
@property (nonatomic, copy) NSString *key;          // 目录名（唯一标识）
@property (nonatomic, copy) NSString *name;         // system.json 的 name
@property (nonatomic, copy) NSString *desc;         // system.json 的 description
@property (nonatomic, copy) NSString *version;
@property (nonatomic, assign) BOOL builtin;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, strong) NSArray<NSString *> *bridges;   // bridge/ 下的 .js 文件名
@property (nonatomic, strong) NSArray<NSString *> *scripts;   // script/ 下的 .js 文件名
@property (nonatomic, strong) NSDictionary *bridgeStates;     // {bridge文件名: BOOL enabled}
@end

@interface RYResourcePackManager : NSObject
+ (instancetype)shared;
- (NSString *)rootDir;                       // Documents/ResourcePacks
- (NSArray<RYResourcePackInfo *> *)allPacks;
- (RYResourcePackInfo *)packForKey:(NSString *)key;
- (BOOL)setPack:(NSString *)key enabled:(BOOL)enabled;
- (BOOL)deletePack:(NSString *)key;
- (BOOL)setBridge:(NSString *)bridgeName enabled:(BOOL)enabled inPack:(NSString *)key;
- (NSDictionary *)importRCT:(NSURL *)url;    // 导入 .rct → 解压 → 返回 {ok,key,name,...}
- (NSArray<NSString *> *)enabledBridgeSources;  // 所有启用包的启用桥源码（按包名排序）
- (NSArray<NSString *> *)scriptSourcesForPack:(NSString *)key;
- (void)ensureBuiltinPacks;                  // 首次启动生成三个内置包
// 官方源（GitHub ResourcePack 目录）
- (void)fetchOfficialPacks:(void (^)(NSArray<NSDictionary *> *packs, NSString *error, NSString *versionError))done;
// 从官方源安装/更新某个包：下载 .rct 数据 → 导入
- (NSDictionary *)installOfficialPack:(NSString *)rctName data:(NSData *)data;
// JS 命令接口（供 RYConsole 原语注册）
- (NSArray *)cmdPackList;
- (NSDictionary *)cmdPackInfo:(NSString *)key;
- (NSDictionary *)cmdPackSet:(NSString *)key enabled:(BOOL)enabled;
- (NSDictionary *)cmdPackRemove:(NSString *)key;
- (NSDictionary *)cmdPackBridge:(NSString *)key bridge:(NSString *)bridge enabled:(BOOL)enabled;
- (NSDictionary *)cmdPackImport:(NSString *)path;
@end
