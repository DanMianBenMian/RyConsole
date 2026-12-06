//
//  RYBridgeExtras.h — V2.6.4 新增桥能力
//  #27 通用 C 回调 trampoline（callbackAddr/callbackState/callbackReset）
//  #26 PAC 签名指针对象句柄（objHandle/objResolve/objHandleDrop）——绕开 hex 往返丢签名
//
#import <JavaScriptCore/JavaScriptCore.h>

void RYInstallBridgeExtras(JSContext *ctx);
