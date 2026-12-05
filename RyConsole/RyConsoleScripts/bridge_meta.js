// bridge_meta.js — RyConsole 标准原语包（V2.6.1）
// 元原语是 compiled in main 的 native 能力；本桥提供分组查询与帮助，
// 让 primHelp('meta') 等能按能力域检索新补齐的 110+ 原语。
(function () {
  if (typeof primHelp === "undefined") return;

  var META_GROUPS = {
    "POSIX": ["posixOpen","posixClose","posixRead","posixWrite","posixLseek","posixStat","posixFstat","posixMkdir","posixRmdir","posixUnlink","posixRename","posixFcntl","posixIoctl","posixDup","posixPipe","posixPoll","posixMmap","posixMprotect","posixMsync","posixMadvise","posixAccess","posixChmod","posixReadlink","posixRealpath","posixTruncate","posixFtruncate","posixFsync","posixPread"],
    "跨进程": ["taskForPid","taskRead","taskWrite","taskInfo","taskThreads","taskSuspend","threadSuspend","threadState","machPortInfo","procInfo"],
    "信号": ["sigRaise","sigMask","sigPending","pthreadSelf"],
    "元数据": ["xattrList","xattrGet","xattrSet","statfs","flock"],
    "网络": ["socketOpen","socketConnect","socketSend","socketRecv","socketOpt","getifaddrs","dnsResolve"],
    "时间调度": ["clockGetTime","machAbsoluteTime","nanosleepNative","schedControl","schedYield"],
    "运行时": ["dyldImages","dyldSymbol","dladdr","objcClassList","objcMethods","objcIvars","objcProps","objcSetImpl","objcNewClass"],
    "JIT": ["jitProtect","jitSupported","mmapJIT"],
    "编码": ["hexDecode","cryptoHash","hmac","randomBytes","plistRead","plistWrite"],
    "系统信息": ["sysctlByName","hostInfo","vmStat"],
    "自动化": ["watchFile","captureState"]
  };

  // metaHelp() —— 按能力域列出元原语；无参列全部域
  function metaHelp(domain) {
    if (domain) {
      var names = META_GROUPS[domain];
      if (!names) return "[metaHelp] 未知域: " + domain + "。可用: " + Object.keys(META_GROUPS).join(" / ");
      return "【" + domain + "】(" + names.length + ")\n" + names.join("  ");
    }
    var out = "[metaHelp] 元原语能力域（compiled in main，无需重编 IPA）\n";
    for (var d in META_GROUPS) out += "  " + d + ": " + META_GROUPS[d].length + " 个\n";
    out += "用法: metaHelp('域') 看某域全部原语；primHelp('名字') 看单个详细文档";
    return out;
  }

  // metaList() —— 返回 {domain: [names...]} 对象，供脚本遍历
  function metaList() { return META_GROUPS; }

  // metaFind(kw) —— 按关键字跨域搜索原语名
  function metaFind(kw) {
    var hits = [];
    for (var d in META_GROUPS) {
      for (var i = 0; i < META_GROUPS[d].length; i++) {
        var n = META_GROUPS[d][i];
        if (n.toLowerCase().indexOf(String(kw).toLowerCase()) >= 0) hits.push(d + "/" + n);
      }
    }
    return hits;
  }

  globalThis.metaHelp = metaHelp;
  globalThis.metaList = metaList;
  globalThis.metaFind = metaFind;
  if (typeof installGuards === "function") {
    try { installGuards({ metaHelp: 0, metaList: 0, metaFind: 1 }); } catch (e) {}
  }
})();
