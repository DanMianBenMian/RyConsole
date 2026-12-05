//
//  RYZSignBridge.h — zsign iOS 静态库的 C 函数声明（extern "C" 符号）
//
#ifndef RYZSignBridge_h
#define RYZSignBridge_h

#ifdef __cplusplus
extern "C" {
#endif

const char *RYZSignVersion(void);
int RYZSignDylib(const char *srcPath, const char *dstPath,
                 const char *p12Path, const char *password, const char *provPath,
                 char *errBuf, int errBufSize);
int RYZSignAdhoc(const char *srcPath, const char *dstPath, char *errBuf, int errBufSize);

#ifdef __cplusplus
}
#endif
#endif
