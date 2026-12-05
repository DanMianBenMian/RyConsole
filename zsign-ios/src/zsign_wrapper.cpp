//
//  zsign_wrapper.cpp — 给 RyConsole 内嵌签名引擎用的 thin C wrapper
//  调用 zsign 的 ZSignAsset + ZMachO 签名 dylib，不依赖 CLI 的 getopt/sys/wait。
//  编译进 libzsignios.a，由 RYDylibLoader.m 通过 C 函数调用。
//
//  导出：
//    const char *RYZSignVersion(void);
//    int  RYZSignDylib(const char *srcPath, const char *dstPath,
//                      const char *p12Path, const char *password, const char *provPath,
//                      char *errBuf, int errBufSize);
//    int  RYZSignAdhoc(const char *srcPath, const char *dstPath,
//                      char *errBuf, int errBufSize);
//
// zsign 的 macho.h/archo.h/mach-o.h 都依赖 common.h 先引入的标准头（set/string/stdint），
// 原工程靠 .cpp 的 include 顺序兜底；wrapper 单独编译必须先 include common.h。
#include "common.h"
#include "macho.h"
#include "openssl.h"
#include <string>
#include <cstring>

extern "C" {

const char *RYZSignVersion(void) {
    return "zsign-ios-1.0 (OpenSSL3)";
}

static void setErr(char *buf, int size, const char *msg) {
    if (!buf || size <= 0) return;
    std::strncpy(buf, msg ? msg : "unknown error", size - 1);
    buf[size - 1] = '\0';
}

// 用 p12 + provision 签名 Mach-O（dylib / 可执行文件通用）
// 返回 0=成功，非 0=失败（errBuf 带原因）
int RYZSignDylib(const char *srcPath, const char *dstPath,
                 const char *p12Path, const char *password, const char *provPath,
                 char *errBuf, int errBufSize) {
    if (!srcPath || !dstPath || !p12Path || !provPath) {
        setErr(errBuf, errBufSize, "missing argument");
        return -1;
    }
    // 复制到目标路径再签（zsign 原地改 Mach-O）
    std::string src(srcPath), dst(dstPath);
    if (src != dst) {
        FILE *rf = fopen(src.c_str(), "rb");
        if (!rf) { setErr(errBuf, errBufSize, "cannot open source dylib"); return -2; }
        FILE *wf = fopen(dst.c_str(), "wb");
        if (!wf) { fclose(rf); setErr(errBuf, errBufSize, "cannot create output dylib"); return -3; }
        char tmp[65536]; size_t n;
        while ((n = fread(tmp, 1, sizeof(tmp), rf)) > 0) fwrite(tmp, 1, n, wf);
        fclose(rf); fclose(wf);
    }

    ZSignAsset zsa;
    // Init(certFile, pkeyFile, provFile, entitleFile, password, adhoc, sha256only, singleBinary)
    // cert/pkey 都传 p12 路径；prov 传描述文件；无 entitlements；sha256only=true；singleBinary=true
    if (!zsa.Init(p12Path, p12Path, provPath, "", password ? password : "", false, true, true)) {
        setErr(errBuf, errBufSize, "ZSignAsset::Init failed (bad p12 / password / provision?)");
        return -4;
    }

    ZMachO macho;
    if (!macho.Init(dst.c_str())) {
        setErr(errBuf, errBufSize, "ZMachO::Init failed (not a valid arm64 Mach-O?)");
        return -5;
    }
    // Sign(asset, force, bundleId, infoSHA1, infoSHA256, codeResources)
    bool ok = macho.Sign(&zsa, true, "com.research.ryconsole.dylib", "", "", "");
    macho.Free();
    if (!ok) { setErr(errBuf, errBufSize, "ZMachO::Sign failed"); return -6; }
    return 0;
}

// ad-hoc 签名（不需要证书，仅用于测试签名流程；装载仍受 library validation 限制）
int RYZSignAdhoc(const char *srcPath, const char *dstPath, char *errBuf, int errBufSize) {
    if (!srcPath || !dstPath) { setErr(errBuf, errBufSize, "missing argument"); return -1; }
    std::string src(srcPath), dst(dstPath);
    FILE *rf = fopen(src.c_str(), "rb");
    if (!rf) { setErr(errBuf, errBufSize, "cannot open source"); return -2; }
    FILE *wf = fopen(dst.c_str(), "wb");
    if (!wf) { fclose(rf); setErr(errBuf, errBufSize, "cannot create output"); return -3; }
    char tmp[65536]; size_t n;
    while ((n = fread(tmp, 1, sizeof(tmp), rf)) > 0) fwrite(tmp, 1, n, wf);
    fclose(rf); fclose(wf);

    ZSignAsset zsa;
    if (!zsa.Init("", "", "", "", "", true, true, true)) {
        setErr(errBuf, errBufSize, "ZSignAsset::Init adhoc failed"); return -4;
    }
    ZMachO macho;
    if (!macho.Init(dst.c_str())) { setErr(errBuf, errBufSize, "ZMachO::Init failed"); return -5; }
    bool ok = macho.Sign(&zsa, true, "com.research.ryconsole.dylib", "", "", "");
    macho.Free();
    if (!ok) { setErr(errBuf, errBufSize, "ZMachO::Sign adhoc failed"); return -6; }
    return 0;
}

} // extern "C"
