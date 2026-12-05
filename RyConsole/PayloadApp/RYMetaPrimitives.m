//
//  RYMetaPrimitives.m — 系统级元原语（POSIX / 跨进程 / 信号 / 网络 / 时间 / 文件元数据）
//
//  全部 compiled in main，不走 dylib。
//  约定：失败返回 @{@"ok":@NO, @"error":..., @"errno":@(errno)}；成功返回 @{@"ok":@YES, ...}。
//
#import "RYMetaPrimitives.h"
#import <JavaScriptCore/JavaScriptCore.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach/task_info.h>
#import <mach/thread_act.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/xattr.h>
#import <sys/time.h>
#import <sys/select.h>
#import <sys/ioctl.h>
#import <poll.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <netdb.h>
#import <ifaddrs.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <dlfcn.h>
#import <string.h>
#import <signal.h>
#import <sched.h>
#import <pthread.h>
#import <sys/mman.h>
#import <sys/sysctl.h>
#import <sys/mount.h>

static NSDictionary *rymErr(NSString *what) {
    return @{@"ok":@NO, @"error":what, @"errno":@(errno)};
}
static NSDictionary *rymOK(NSDictionary *extra) {
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:extra ?: @{}];
    d[@"ok"] = @YES;
    return d;
}
static NSString *rymStr(const char *s) { return s ? [NSString stringWithUTF8String:s] : @""; }
static NSNumber *rymNum(uint64_t v) { return @(v); }

// ===== A. POSIX fd 级 =====
static NSDictionary *rym_open(NSString *path, NSNumber *flags, NSNumber *mode) {
    int fd = open([path UTF8String], flags ? [flags intValue] : O_RDONLY, mode ? [mode intValue] : 0644);
    return fd < 0 ? rymErr(@"open failed") : rymOK(@{@"fd":@(fd)});
}
static NSDictionary *rym_close(NSNumber *fd) {
    int r = close([fd intValue]);
    return r < 0 ? rymErr(@"close failed") : rymOK(@{});
}
static NSDictionary *rym_read(NSNumber *fd, NSNumber *len) {
    NSUInteger n = MIN([len unsignedIntegerValue], 1<<20);
    NSMutableData *buf = [NSMutableData dataWithLength:n];
    ssize_t got = read([fd intValue], [buf mutableBytes], n);
    if (got < 0) return rymErr(@"read failed");
    NSData *out = [buf subdataWithRange:NSMakeRange(0, (NSUInteger)got)];
    return rymOK(@{@"count":@(got), @"b64":[out base64EncodedStringWithOptions:0]});
}
static NSDictionary *rym_write(NSNumber *fd, NSString *b64) {
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!d) return rymErr(@"bad base64");
    ssize_t w = write([fd intValue], d.bytes, d.length);
    return w < 0 ? rymErr(@"write failed") : rymOK(@{@"written":@(w)});
}
static NSDictionary *rym_lseek(NSNumber *fd, NSNumber *off, NSNumber *whence) {
    off_t r = lseek([fd intValue], [off longLongValue], whence ? [whence intValue] : SEEK_SET);
    return r == (off_t)-1 ? rymErr(@"lseek failed") : rymOK(@{@"offset":@(r)});
}
static NSDictionary *rym_stat(NSString *path, NSNumber *follow) {
    struct stat st; memset(&st, 0, sizeof(st));
    int r = [follow boolValue] ? stat([path UTF8String], &st) : lstat([path UTF8String], &st);
    if (r != 0) return rymErr(@"stat failed");
    return rymOK(@{@"size":@(st.st_size), @"mode":@(st.st_mode), @"uid":@(st.st_uid), @"gid":@(st.st_gid),
                   @"dev":@(st.st_dev), @"ino":@(st.st_ino), @"nlink":@(st.st_nlink),
                   @"mtime":@(st.st_mtimespec.tv_sec), @"ctime":@(st.st_ctimespec.tv_sec),
                   @"isDir":@(S_ISDIR(st.st_mode)), @"isLink":@(S_ISLNK(st.st_mode)), @"isReg":@(S_ISREG(st.st_mode))});
}
static NSDictionary *rym_fstat(NSNumber *fd) {
    struct stat st; memset(&st, 0, sizeof(st));
    if (fstat([fd intValue], &st) != 0) return rymErr(@"fstat failed");
    return rymOK(@{@"size":@(st.st_size), @"mode":@(st.st_mode), @"uid":@(st.st_uid), @"gid":@(st.st_gid),
                   @"dev":@(st.st_dev), @"ino":@(st.st_ino), @"isDir":@(S_ISDIR(st.st_mode))});
}
static NSDictionary *rym_mkdir(NSString *path, NSNumber *mode) {
    int r = mkdir([path UTF8String], mode ? [mode intValue] : 0755);
    return r != 0 ? rymErr(@"mkdir failed") : rymOK(@{});
}
static NSDictionary *rym_rmdir(NSString *path) {
    return rmdir([path UTF8String]) != 0 ? rymErr(@"rmdir failed") : rymOK(@{});
}
static NSDictionary *rym_unlink(NSString *path) {
    return unlink([path UTF8String]) != 0 ? rymErr(@"unlink failed") : rymOK(@{});
}
static NSDictionary *rym_rename(NSString *from, NSString *to) {
    return rename([from UTF8String], [to UTF8String]) != 0 ? rymErr(@"rename failed") : rymOK(@{});
}
static NSDictionary *rym_fcntl(NSNumber *fd, NSNumber *cmd, NSNumber *arg) {
    int r = fcntl([fd intValue], [cmd intValue], arg ? [arg intValue] : 0);
    return r < 0 ? rymErr(@"fcntl failed") : rymOK(@{@"result":@(r)});
}
static NSDictionary *rym_ioctl(NSNumber *fd, NSNumber *req, NSNumber *arg) {
    int r = ioctl([fd intValue], [req unsignedLongValue], arg ? [arg unsignedLongLongValue] : 0);
    return r < 0 ? rymErr(@"ioctl failed") : rymOK(@{@"result":@(r)});
}
static NSDictionary *rym_dup(NSNumber *fd, NSNumber *target) {
    int r = target ? dup2([fd intValue], [target intValue]) : dup([fd intValue]);
    return r < 0 ? rymErr(@"dup failed") : rymOK(@{@"fd":@(r)});
}
static NSDictionary *rym_pipe(void) {
    int fds[2]; if (pipe(fds) != 0) return rymErr(@"pipe failed");
    return rymOK(@{@"read":@(fds[0]), @"write":@(fds[1])});
}
static NSDictionary *rym_poll(NSArray *fds, NSNumber *timeout) {
    if (![fds isKindOfClass:[NSArray class]]) return rymErr(@"fds must be array");
    NSUInteger n = fds.count; if (n == 0 || n > 1024) return rymErr(@"fds count 1..1024");
    struct pollfd *pf = calloc(n, sizeof(struct pollfd));
    for (NSUInteger i = 0; i < n; i++) pf[i].fd = [fds[i] intValue];
    int r = poll(pf, (nfds_t)n, timeout ? [timeout intValue] : -1);
    if (r < 0) { free(pf); return rymErr(@"poll failed"); }
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < n; i++) [out addObject:@{@"fd":@(pf[i].fd), @"revents":@(pf[i].revents)}];
    free(pf);
    return rymOK(@{@"count":@(r), @"events":out});
}
static NSDictionary *rym_mmap(NSNumber *addr, NSNumber *len, NSNumber *prot, NSNumber *flags, NSNumber *fd, NSNumber *off) {
    void *p = mmap((void*)[addr unsignedLongLongValue], [len unsignedIntegerValue], [prot intValue],
                   [flags intValue], fd ? [fd intValue] : -1, (off_t)[off longLongValue]);
    return p == MAP_FAILED ? rymErr(@"mmap failed") : rymOK(@{@"addr":rymNum((uint64_t)(uintptr_t)p), @"size":len});
}
static NSDictionary *rym_mprotect(NSNumber *addr, NSNumber *len, NSNumber *prot) {
    int r = mprotect((void*)[addr unsignedLongLongValue], [len unsignedIntegerValue], [prot intValue]);
    return r != 0 ? rymErr(@"mprotect failed") : rymOK(@{});
}
static NSDictionary *rym_msync(NSNumber *addr, NSNumber *len, NSNumber *flags) {
    return msync((void*)[addr unsignedLongLongValue], [len unsignedIntegerValue], [flags intValue]) != 0 ? rymErr(@"msync failed") : rymOK(@{});
}
static NSDictionary *rym_madvise(NSNumber *addr, NSNumber *len, NSNumber *advice) {
    return madvise((void*)[addr unsignedLongLongValue], [len unsignedIntegerValue], [advice intValue]) != 0 ? rymErr(@"madvise failed") : rymOK(@{});
}
static NSDictionary *rym_access(NSString *path, NSNumber *mode) {
    return access([path UTF8String], mode ? [mode intValue] : F_OK) != 0 ? rymErr(@"access denied") : rymOK(@{});
}
static NSDictionary *rym_chmod(NSString *path, NSNumber *mode) {
    return chmod([path UTF8String], (mode_t)[mode unsignedIntegerValue]) != 0 ? rymErr(@"chmod failed") : rymOK(@{});
}
static NSDictionary *rym_readlink(NSString *path) {
    char buf[4096]; ssize_t n = readlink([path UTF8String], buf, sizeof(buf)-1);
    if (n < 0) return rymErr(@"readlink failed");
    buf[n] = 0; return rymOK(@{@"target":rymStr(buf)});
}
static NSDictionary *rym_realpath(NSString *path) {
    char *p = realpath([path UTF8String], NULL);
    if (!p) return rymErr(@"realpath failed");
    NSString *s = rymStr(p); free(p); return rymOK(@{@"path":s});
}
static NSDictionary *rym_truncate(NSString *path, NSNumber *len) {
    return truncate([path UTF8String], [len longLongValue]) != 0 ? rymErr(@"truncate failed") : rymOK(@{});
}
static NSDictionary *rym_ftruncate(NSNumber *fd, NSNumber *len) {
    return ftruncate([fd intValue], [len longLongValue]) != 0 ? rymErr(@"ftruncate failed") : rymOK(@{});
}
static NSDictionary *rym_fsync(NSNumber *fd) {
    return fsync([fd intValue]) != 0 ? rymErr(@"fsync failed") : rymOK(@{});
}
static NSDictionary *rym_fdPreadEx(NSNumber *fd, NSNumber *off, NSNumber *len) {
    NSUInteger n = MIN([len unsignedIntegerValue], 1<<20);
    NSMutableData *buf = [NSMutableData dataWithLength:n];
    ssize_t got = pread([fd intValue], [buf mutableBytes], n, (off_t)[off longLongValue]);
    if (got < 0) return rymErr(@"pread failed");
    return rymOK(@{@"count":@(got), @"b64":[[buf subdataWithRange:NSMakeRange(0,(NSUInteger)got)] base64EncodedStringWithOptions:0]});
}

// ===== B. 跨进程 =====
static NSDictionary *rym_taskForPid(NSNumber *pid) {
    task_t t = MACH_PORT_NULL;
    kern_return_t kr = task_for_pid(mach_task_self(), [pid intValue], &t);
    return kr != KERN_SUCCESS ? rymErr([NSString stringWithFormat:@"task_for_pid kr=0x%x", kr])
                              : rymOK(@{@"port":@(t)});
}
static NSDictionary *rym_taskRead(NSNumber *port, NSNumber *addr, NSNumber *len) {
    vm_address_t data = 0; vm_size_t out = 0;
    NSUInteger want = MIN([len unsignedIntegerValue], 1<<20);
    kern_return_t kr = vm_read((task_t)[port unsignedIntValue], (vm_address_t)[addr unsignedLongLongValue],
                                (vm_size_t)want, &data, &out);
    if (kr != KERN_SUCCESS || !data) return rymErr([NSString stringWithFormat:@"vm_read kr=0x%x", kr]);
    NSData *d = [NSData dataWithBytes:(void*)(uintptr_t)data length:(NSUInteger)out];
    vm_deallocate(mach_task_self(), data, out);
    return rymOK(@{@"count":@(out), @"b64":[d base64EncodedStringWithOptions:0]});
}
static NSDictionary *rym_taskWrite(NSNumber *port, NSNumber *addr, NSString *b64) {
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!d) return rymErr(@"bad base64");
    kern_return_t kr = vm_write((task_t)[port unsignedIntValue], (vm_address_t)[addr unsignedLongLongValue],
                             (vm_offset_t)(uintptr_t)d.bytes, (mach_msg_type_number_t)d.length);
    return kr != KERN_SUCCESS ? rymErr([NSString stringWithFormat:@"vm_write kr=0x%x", kr]) : rymOK(@{@"written":@(d.length)});
}
static NSDictionary *rym_taskInfo(NSNumber *port, NSNumber *flavor) {
    task_basic_info_data_t info; mach_msg_type_number_t count = TASK_BASIC_INFO_COUNT;
    kern_return_t kr = task_info((task_t)[port unsignedIntValue], flavor ? [flavor intValue] : TASK_BASIC_INFO,
                                 (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS) return rymErr([NSString stringWithFormat:@"task_info kr=0x%x", kr]);
    return rymOK(@{@"virtual_size":@(info.virtual_size), @"resident_size":@(info.resident_size),
                   @"user_time":@(info.user_time.seconds), @"system_time":@(info.system_time.seconds),
                   @"suspend_count":@(info.suspend_count)});
}
static NSDictionary *rym_taskThreads(NSNumber *port) {
    thread_act_array_t threads = NULL; mach_msg_type_number_t count = 0;
    kern_return_t kr = task_threads((task_t)[port unsignedIntValue], &threads, &count);
    if (kr != KERN_SUCCESS) return rymErr([NSString stringWithFormat:@"task_threads kr=0x%x", kr]);
    NSMutableArray *a = [NSMutableArray array];
    for (mach_msg_type_number_t i = 0; i < count; i++) [a addObject:@(threads[i])];
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(thread_t));
    return rymOK(@{@"threads":a, @"count":@(count)});
}
static NSDictionary *rym_taskSuspend(NSNumber *port, NSNumber *resume) {
    kern_return_t kr = [resume boolValue] ? task_resume((task_t)[port unsignedIntValue]) : task_suspend((task_t)[port unsignedIntValue]);
    return kr != KERN_SUCCESS ? rymErr([NSString stringWithFormat:@"task suspend kr=0x%x", kr]) : rymOK(@{});
}
static NSDictionary *rym_threadSuspend(NSNumber *port, NSNumber *resume) {
    kern_return_t kr = [resume boolValue] ? thread_resume((thread_act_t)[port unsignedIntValue]) : thread_suspend((thread_act_t)[port unsignedIntValue]);
    return kr != KERN_SUCCESS ? rymErr([NSString stringWithFormat:@"thread suspend kr=0x%x", kr]) : rymOK(@{});
}
static NSDictionary *rym_threadState(NSNumber *port, NSNumber *set, NSString *b64) {
    mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    arm_thread_state64_t state; memset(&state, 0, sizeof(state));
    if ([set boolValue]) {
        NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
        if (!d || d.length < sizeof(state)) return rymErr(@"state data too short");
        memcpy(&state, d.bytes, sizeof(state));
        kern_return_t kr = thread_set_state((thread_act_t)[port unsignedIntValue], ARM_THREAD_STATE64,
                                            (thread_state_t)&state, count);
        return kr != KERN_SUCCESS ? rymErr([NSString stringWithFormat:@"thread_set_state kr=0x%x", kr]) : rymOK(@{});
    }
    kern_return_t kr = thread_get_state((thread_act_t)[port unsignedIntValue], ARM_THREAD_STATE64,
                                        (thread_state_t)&state, &count);
    if (kr != KERN_SUCCESS) return rymErr([NSString stringWithFormat:@"thread_get_state kr=0x%x", kr]);
    NSData *d = [NSData dataWithBytes:&state length:sizeof(state)];
    return rymOK(@{@"b64":[d base64EncodedStringWithOptions:0], @"pc":rymNum(state.__pc), @"sp":rymNum(state.__sp), @"fp":rymNum(state.__fp)});
}
static NSDictionary *rym_portInfo(NSNumber *port) {
    mach_port_t p = (mach_port_t)[port unsignedIntValue];
    // 用 mach_port_get_attributes 的 MACH_PORT_LIMITS_INFO（成员稳定）
    mach_port_limits_t lim; mach_msg_type_number_t count = MACH_PORT_LIMITS_INFO_COUNT;
    kern_return_t kr = mach_port_get_attributes(mach_task_self(), p, MACH_PORT_LIMITS_INFO,
                                                (mach_port_info_t)&lim, &count);
    if (kr != KERN_SUCCESS) return rymErr([NSString stringWithFormat:@"mach_port_get_attributes kr=0x%x", kr]);
    return rymOK(@{@"maxqlen":@(lim.mpl_qlimit)});
}
static NSDictionary *rym_procInfo(NSNumber *pid) {
    int mib[3] = {CTL_KERN, KERN_PROC, KERN_PROC_PID}; size_t len = sizeof(struct kinfo_proc);
    struct kinfo_proc kp; memset(&kp, 0, sizeof(kp)); mib[2] = [pid intValue];
    if (sysctl(mib, 3, &kp, &len, NULL, 0) != 0 || len == 0) return rymErr(@"sysctl proc failed");
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < MAXCOMLEN && kp.kp_proc.p_comm[i]; i++) {}
    return rymOK(@{@"pid":@(kp.kp_proc.p_pid), @"ppid":@(kp.kp_eproc.e_ppid), @"uid":@(kp.kp_eproc.e_pcred.p_ruid),
                   @"comm":rymStr(kp.kp_proc.p_comm), @"stat":@(kp.kp_proc.p_stat), @"flag":@(kp.kp_proc.p_flag)});
}

// ===== C. 信号 =====
static NSDictionary *rym_sigRaise(NSNumber *sig, NSNumber *pid) {
    int r = [pid intValue] > 0 ? kill([pid intValue], [sig intValue]) : raise([sig intValue]);
    return r != 0 ? rymErr(@"signal failed") : rymOK(@{});
}
static NSDictionary *rym_sigMask(NSArray *sigs, NSNumber *how) {
    sigset_t set; sigemptyset(&set);
    if ([sigs isKindOfClass:[NSArray class]])
        for (NSNumber *n in sigs) sigaddset(&set, [n intValue]);
    return sigprocmask([how intValue], &set, NULL) != 0 ? rymErr(@"sigprocmask failed") : rymOK(@{});
}
static NSDictionary *rym_sigPending(void) {
    sigset_t set; sigemptyset(&set);
    if (sigpending(&set) != 0) return rymErr(@"sigpending failed");
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 1; i < NSIG; i++) if (sigismember(&set, i)) [a addObject:@(i)];
    return rymOK(@{@"signals":a});
}
static NSDictionary *rym_pthreadSelf(void) {
    pthread_t t = pthread_self(); uint64_t addr = 0;
    memcpy(&addr, &t, sizeof(addr));
    return rymOK(@{@"thread":@(addr), @"machPort":@(pthread_mach_thread_np(t))});
}

// ===== D. 文件元数据扩展 =====
static NSDictionary *rym_xattrList(NSString *path) {
    ssize_t n = listxattr([path UTF8String], NULL, 0, 0);
    if (n < 0) return rymErr(@"listxattr failed");
    char *buf = calloc(1, (NSUInteger)n + 1);
    listxattr([path UTF8String], buf, (size_t)n, 0);
    NSMutableArray *a = [NSMutableArray array];
    char *p = buf;
    while (p < buf + n) { [a addObject:rymStr(p)]; p += strlen(p) + 1; }
    free(buf);
    return rymOK(@{@"names":a});
}
static NSDictionary *rym_xattrGet(NSString *path, NSString *name) {
    ssize_t n = getxattr([path UTF8String], [name UTF8String], NULL, 0, 0, 0);
    if (n < 0) return rymErr(@"getxattr failed");
    NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)n];
    getxattr([path UTF8String], [name UTF8String], [d mutableBytes], (size_t)n, 0, 0);
    return rymOK(@{@"size":@(n), @"b64":[d base64EncodedStringWithOptions:0]});
}
static NSDictionary *rym_xattrSet(NSString *path, NSString *name, NSString *b64, NSNumber *flags) {
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!d) return rymErr(@"bad base64");
    return setxattr([path UTF8String], [name UTF8String], d.bytes, d.length, 0, [flags intValue]) != 0
        ? rymErr(@"setxattr failed") : rymOK(@{});
}
static NSDictionary *rym_statfs(NSString *path) {
    struct statfs s; memset(&s, 0, sizeof(s));
    if (statfs([path UTF8String], &s) != 0) return rymErr(@"statfs failed");
    return rymOK(@{@"bsize":@(s.f_bsize), @"blocks":@(s.f_blocks), @"bfree":@(s.f_bfree),
                   @"bavail":@(s.f_bavail), @"files":@(s.f_files), @"ffree":@(s.f_ffree),
                   @"type":@(s.f_type), @"fstype":rymStr(s.f_fstypename)});
}
static NSDictionary *rym_flock(NSNumber *fd, NSNumber *op) {
    return flock([fd intValue], [op intValue]) != 0 ? rymErr(@"flock failed") : rymOK(@{});
}

// ===== E. 网络扩展 =====
static NSDictionary *rym_socket(NSNumber *domain, NSNumber *type, NSNumber *proto) {
    int fd = socket([domain intValue], [type intValue], [proto intValue]);
    return fd < 0 ? rymErr(@"socket failed") : rymOK(@{@"fd":@(fd)});
}
static NSDictionary *rym_connectFd(NSNumber *fd, NSString *host, NSNumber *port) {
    struct sockaddr_in sa; memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET; sa.sin_port = htons([port unsignedShortValue]);
    if (inet_pton(AF_INET, [host UTF8String], &sa.sin_addr) != 1) return rymErr(@"bad IPv4");
    return connect([fd intValue], (struct sockaddr*)&sa, sizeof(sa)) != 0 ? rymErr(@"connect failed") : rymOK(@{});
}
static NSDictionary *rym_sendFd(NSNumber *fd, NSString *b64, NSNumber *flags) {
    NSData *d = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    ssize_t n = send([fd intValue], d.bytes, d.length, [flags intValue]);
    return n < 0 ? rymErr(@"send failed") : rymOK(@{@"sent":@(n)});
}
static NSDictionary *rym_recvFd(NSNumber *fd, NSNumber *len, NSNumber *flags) {
    NSUInteger n = MIN([len unsignedIntegerValue], 1<<20);
    NSMutableData *d = [NSMutableData dataWithLength:n];
    ssize_t got = recv([fd intValue], [d mutableBytes], n, [flags intValue]);
    if (got < 0) return rymErr(@"recv failed");
    return rymOK(@{@"count":@(got), @"b64":[[d subdataWithRange:NSMakeRange(0,(NSUInteger)got)] base64EncodedStringWithOptions:0]});
}
static NSDictionary *rym_sockopt(NSNumber *fd, NSNumber *level, NSNumber *opt, NSNumber *set, NSNumber *value) {
    int v = [value intValue]; socklen_t len = sizeof(v);
    if ([set boolValue]) return setsockopt([fd intValue], [level intValue], [opt intValue], &v, len) != 0 ? rymErr(@"setsockopt failed") : rymOK(@{});
    if (getsockopt([fd intValue], [level intValue], [opt intValue], &v, &len) != 0) return rymErr(@"getsockopt failed");
    return rymOK(@{@"value":@(v)});
}
static NSDictionary *rym_getifaddrs(void) {
    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0) return rymErr(@"getifaddrs failed");
    NSMutableArray *a = [NSMutableArray array];
    for (struct ifaddrs *p = ifap; p; p = p->ifa_next) {
        if (!p->ifa_addr) continue;
        NSString *addr = @"";
        if (p->ifa_addr->sa_family == AF_INET)
            addr = rymStr(inet_ntoa(((struct sockaddr_in*)p->ifa_addr)->sin_addr));
        else if (p->ifa_addr->sa_family == AF_INET6) {
            char b[INET6_ADDRSTRLEN];
            addr = rymStr(inet_ntop(AF_INET6, &((struct sockaddr_in6*)p->ifa_addr)->sin6_addr, b, sizeof(b)));
        }
        [a addObject:@{@"name":rymStr(p->ifa_name), @"addr":addr, @"family":@(p->ifa_addr->sa_family), @"flags":@(p->ifa_flags)}];
    }
    freeifaddrs(ifap);
    return rymOK(@{@"interfaces":a});
}
static NSDictionary *rym_dnsResolve(NSString *host) {
    struct addrinfo *res = NULL;
    int r = getaddrinfo([host UTF8String], NULL, NULL, &res);
    if (r != 0) return rymErr([NSString stringWithFormat:@"getaddrinfo err=%d", r]);
    NSMutableArray *a = [NSMutableArray array];
    for (struct addrinfo *p = res; p; p = p->ai_next) {
        char b[INET6_ADDRSTRLEN] = {0};
        if (p->ai_family == AF_INET) inet_ntop(AF_INET, &((struct sockaddr_in*)p->ai_addr)->sin_addr, b, sizeof(b));
        else if (p->ai_family == AF_INET6) inet_ntop(AF_INET6, &((struct sockaddr_in6*)p->ai_addr)->sin6_addr, b, sizeof(b));
        [a addObject:rymStr(b)];
    }
    freeaddrinfo(res);
    return rymOK(@{@"addresses":a});
}

// ===== F. 时间/调度 =====
static NSDictionary *rym_clock(NSNumber *clk) {
    struct timespec ts;
    if (clock_gettime([clk intValue], &ts) != 0) return rymErr(@"clock_gettime failed");
    return rymOK(@{@"sec":@(ts.tv_sec), @"nsec":@(ts.tv_nsec)});
}
static NSDictionary *rym_machTime(void) { return rymOK(@{@"t":@(mach_absolute_time())}); }
static NSDictionary *rym_nanosleep(NSNumber *sec, NSNumber *nsec) {
    struct timespec ts = { [sec longLongValue], [nsec longLongValue] };
    return nanosleep(&ts, NULL) != 0 ? rymErr(@"nanosleep failed") : rymOK(@{});
}
static NSDictionary *rym_sched(NSNumber *set, NSNumber *policy) {
    int (*setter)(int, int, const void*) = (int (*)(int,int,const void*))dlsym(RTLD_DEFAULT, "sched_setscheduler");
    int (*getter)(int) = (int (*)(int))dlsym(RTLD_DEFAULT, "sched_getscheduler");
    if ([set boolValue]) return (!setter || setter(0, [policy intValue], NULL) != 0) ? rymErr(@"sched_setscheduler failed") : rymOK(@{});
    return rymOK(@{@"policy":@(getter ? getter(0) : -1)});
}
static NSDictionary *rym_yield(void) { sched_yield(); return rymOK(@{}); }

// ===== 注册 =====
void RYInstallMetaPrimitives(JSContext *ctx) {
    if (!ctx) return;
    // A. POSIX
    ctx[@"posixOpen"] = ^(NSString *p, NSNumber *f, NSNumber *m){ return rym_open(p,f,m); };
    ctx[@"posixClose"] = ^(NSNumber *fd){ return rym_close(fd); };
    ctx[@"posixRead"] = ^(NSNumber *fd, NSNumber *len){ return rym_read(fd,len); };
    ctx[@"posixWrite"] = ^(NSNumber *fd, NSString *b64){ return rym_write(fd,b64); };
    ctx[@"posixLseek"] = ^(NSNumber *fd, NSNumber *o, NSNumber *w){ return rym_lseek(fd,o,w); };
    ctx[@"posixStat"] = ^(NSString *p, NSNumber *follow){ return rym_stat(p,follow); };
    ctx[@"posixFstat"] = ^(NSNumber *fd){ return rym_fstat(fd); };
    ctx[@"posixMkdir"] = ^(NSString *p, NSNumber *m){ return rym_mkdir(p,m); };
    ctx[@"posixRmdir"] = ^(NSString *p){ return rym_rmdir(p); };
    ctx[@"posixUnlink"] = ^(NSString *p){ return rym_unlink(p); };
    ctx[@"posixRename"] = ^(NSString *f, NSString *t){ return rym_rename(f,t); };
    ctx[@"posixFcntl"] = ^(NSNumber *fd, NSNumber *c, NSNumber *a){ return rym_fcntl(fd,c,a); };
    ctx[@"posixIoctl"] = ^(NSNumber *fd, NSNumber *r, NSNumber *a){ return rym_ioctl(fd,r,a); };
    ctx[@"posixDup"] = ^(NSNumber *fd, NSNumber *t){ return rym_dup(fd,t); };
    ctx[@"posixPipe"] = ^NSDictionary *{ return rym_pipe(); };
    ctx[@"posixPoll"] = ^(NSArray *fds, NSNumber *t){ return rym_poll(fds,t); };
    ctx[@"posixMmap"] = ^(NSNumber *a, NSNumber *l, NSNumber *p, NSNumber *f, NSNumber *fd, NSNumber *o){ return rym_mmap(a,l,p,f,fd,o); };
    ctx[@"posixMprotect"] = ^(NSNumber *a, NSNumber *l, NSNumber *p){ return rym_mprotect(a,l,p); };
    ctx[@"posixMsync"] = ^(NSNumber *a, NSNumber *l, NSNumber *f){ return rym_msync(a,l,f); };
    ctx[@"posixMadvise"] = ^(NSNumber *a, NSNumber *l, NSNumber *v){ return rym_madvise(a,l,v); };
    ctx[@"posixAccess"] = ^(NSString *p, NSNumber *m){ return rym_access(p,m); };
    ctx[@"posixChmod"] = ^(NSString *p, NSNumber *m){ return rym_chmod(p,m); };
    ctx[@"posixReadlink"] = ^(NSString *p){ return rym_readlink(p); };
    ctx[@"posixRealpath"] = ^(NSString *p){ return rym_realpath(p); };
    ctx[@"posixTruncate"] = ^(NSString *p, NSNumber *l){ return rym_truncate(p,l); };
    ctx[@"posixFtruncate"] = ^(NSNumber *fd, NSNumber *l){ return rym_ftruncate(fd,l); };
    ctx[@"posixFsync"] = ^(NSNumber *fd){ return rym_fsync(fd); };
    ctx[@"posixPread"] = ^(NSNumber *fd, NSNumber *o, NSNumber *l){ return rym_fdPreadEx(fd,o,l); };
    // B. 跨进程
    ctx[@"taskForPid"] = ^(NSNumber *pid){ return rym_taskForPid(pid); };
    ctx[@"taskRead"] = ^(NSNumber *p, NSNumber *a, NSNumber *l){ return rym_taskRead(p,a,l); };
    ctx[@"taskWrite"] = ^(NSNumber *p, NSNumber *a, NSString *b64){ return rym_taskWrite(p,a,b64); };
    ctx[@"taskInfo"] = ^(NSNumber *p, NSNumber *f){ return rym_taskInfo(p,f); };
    ctx[@"taskThreads"] = ^(NSNumber *p){ return rym_taskThreads(p); };
    ctx[@"taskSuspend"] = ^(NSNumber *p, NSNumber *resume){ return rym_taskSuspend(p,resume); };
    ctx[@"threadSuspend"] = ^(NSNumber *p, NSNumber *resume){ return rym_threadSuspend(p,resume); };
    ctx[@"threadState"] = ^(NSNumber *p, NSNumber *set, NSString *b64){ return rym_threadState(p,set,b64); };
    ctx[@"machPortInfo"] = ^(NSNumber *p){ return rym_portInfo(p); };
    ctx[@"procInfo"] = ^(NSNumber *pid){ return rym_procInfo(pid); };
    // C. 信号
    ctx[@"sigRaise"] = ^(NSNumber *sig, NSNumber *pid){ return rym_sigRaise(sig,pid); };
    ctx[@"sigMask"] = ^(NSArray *sigs, NSNumber *how){ return rym_sigMask(sigs,how); };
    ctx[@"sigPending"] = ^NSDictionary *{ return rym_sigPending(); };
    ctx[@"pthreadSelf"] = ^NSDictionary *{ return rym_pthreadSelf(); };
    // D. 元数据
    ctx[@"xattrList"] = ^(NSString *p){ return rym_xattrList(p); };
    ctx[@"xattrGet"] = ^(NSString *p, NSString *n){ return rym_xattrGet(p,n); };
    ctx[@"xattrSet"] = ^(NSString *p, NSString *n, NSString *b64, NSNumber *f){ return rym_xattrSet(p,n,b64,f); };
    ctx[@"statfs"] = ^(NSString *p){ return rym_statfs(p); };
    ctx[@"flock"] = ^(NSNumber *fd, NSNumber *op){ return rym_flock(fd,op); };
    // E. 网络
    ctx[@"socketOpen"] = ^(NSNumber *d, NSNumber *t, NSNumber *p){ return rym_socket(d,t,p); };
    ctx[@"socketConnect"] = ^(NSNumber *fd, NSString *h, NSNumber *p){ return rym_connectFd(fd,h,p); };
    ctx[@"socketSend"] = ^(NSNumber *fd, NSString *b64, NSNumber *f){ return rym_sendFd(fd,b64,f); };
    ctx[@"socketRecv"] = ^(NSNumber *fd, NSNumber *l, NSNumber *f){ return rym_recvFd(fd,l,f); };
    ctx[@"socketOpt"] = ^(NSNumber *fd, NSNumber *l, NSNumber *o, NSNumber *s, NSNumber *v){ return rym_sockopt(fd,l,o,s,v); };
    ctx[@"getifaddrs"] = ^NSDictionary *{ return rym_getifaddrs(); };
    ctx[@"dnsResolve"] = ^(NSString *h){ return rym_dnsResolve(h); };
    // F. 时间/调度
    ctx[@"clockGetTime"] = ^(NSNumber *c){ return rym_clock(c); };
    ctx[@"machAbsoluteTime"] = ^NSDictionary *{ return rym_machTime(); };
    ctx[@"nanosleepNative"] = ^(NSNumber *s, NSNumber *ns){ return rym_nanosleep(s,ns); };
    ctx[@"schedControl"] = ^(NSNumber *set, NSNumber *policy){ return rym_sched(set,policy); };
    ctx[@"schedYield"] = ^NSDictionary *{ return rym_yield(); };
}

NSDictionary<NSString *, NSNumber *> *RYMetaRiskMap(void) {
    // 高危：跨进程内存/线程控制、信号、mprotect（可执行内存）
    NSArray *high = @[@"taskForPid",@"taskRead",@"taskWrite",@"taskSuspend",@"threadSuspend",@"threadState",
                      @"sigRaise",@"sigMask",@"posixMprotect",@"posixMmap",@"posixIoctl",@"posixDup"];
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    for (NSString *n in high) m[n] = @(1);
    return m;
}
NSDictionary<NSString *, NSString *> *RYMetaDomainMap(void) {
    return @{@"posixOpen":@"POSIX", @"posixClose":@"POSIX", @"posixRead":@"POSIX", @"posixWrite":@"POSIX",
             @"posixLseek":@"POSIX", @"posixStat":@"POSIX", @"posixFstat":@"POSIX", @"posixMkdir":@"POSIX",
             @"posixRmdir":@"POSIX", @"posixUnlink":@"POSIX", @"posixRename":@"POSIX", @"posixFcntl":@"POSIX",
             @"posixIoctl":@"POSIX", @"posixDup":@"POSIX", @"posixPipe":@"POSIX", @"posixPoll":@"POSIX",
             @"posixMmap":@"POSIX", @"posixMprotect":@"POSIX", @"posixMsync":@"POSIX", @"posixMadvise":@"POSIX",
             @"posixAccess":@"POSIX", @"posixChmod":@"POSIX", @"posixReadlink":@"POSIX", @"posixRealpath":@"POSIX",
             @"posixTruncate":@"POSIX", @"posixFtruncate":@"POSIX", @"posixFsync":@"POSIX", @"posixPread":@"POSIX",
             @"taskForPid":@"跨进程", @"taskRead":@"跨进程", @"taskWrite":@"跨进程", @"taskInfo":@"跨进程",
             @"taskThreads":@"跨进程", @"taskSuspend":@"跨进程", @"threadSuspend":@"跨进程", @"threadState":@"跨进程",
             @"machPortInfo":@"跨进程", @"procInfo":@"跨进程",
             @"sigRaise":@"信号", @"sigMask":@"信号", @"sigPending":@"信号", @"pthreadSelf":@"信号",
             @"xattrList":@"元数据", @"xattrGet":@"元数据", @"xattrSet":@"元数据", @"statfs":@"元数据", @"flock":@"元数据",
             @"socketOpen":@"网络", @"socketConnect":@"网络", @"socketSend":@"网络", @"socketRecv":@"网络",
             @"socketOpt":@"网络", @"getifaddrs":@"网络", @"dnsResolve":@"网络",
             @"clockGetTime":@"时间调度", @"machAbsoluteTime":@"时间调度", @"nanosleepNative":@"时间调度",
             @"schedControl":@"时间调度", @"schedYield":@"时间调度"};
}
