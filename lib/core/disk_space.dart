// 磁盘空间探测与打包所需空间估算。
//
// 为什么需要：一次「补充为完整包」或「一键汉化」会同时存在三份数据——
// 解包工作目录、汉化包、完整包，一个大包能吃掉 3 GB 以上。旧实现只在
// 压缩到一半时抛 FileSystemException，用户白等几分钟还看不懂原始报错。
//
// 设计原则：
// 1. 探测失败一律返回 null（未知），调用方**不得**因此阻断流程——
//    宁可让用户试，也不能因为查不到空间就把功能锁死。
// 2. 判定逻辑做成纯函数，便于在没有真实磁盘的测试里覆盖。
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

/// 指定目录所在卷的**当前用户可用**字节数；非 Windows 或调用失败返回 null。
///
/// 用 `GetDiskFreeSpaceExW` 而不是总容量：配额、压缩盘、网络盘上两者可能
/// 差很多，能写多少才是有意义的那个数。
int? freeBytesAvailable(String dir) {
  if (!Platform.isWindows) return null;
  final target = dir.trim().isEmpty ? Directory.current.path : dir.trim();
  // 目录本身不必存在，GetDiskFreeSpaceEx 接受任意路径按卷解析；
  // 但空路径/非法字符会失败，这里交给调用结果判定。
  final pathPtr = target.toNativeUtf16();
  final freeToCaller = calloc<Uint64>();
  final total = calloc<Uint64>();
  final totalFree = calloc<Uint64>();
  try {
    final ok = win32.GetDiskFreeSpaceEx(
      pathPtr,
      freeToCaller,
      total,
      totalFree,
    );
    if (ok == 0) return null;
    return freeToCaller.value;
  } catch (_) {
    return null;
  } finally {
    calloc.free(pathPtr);
    calloc.free(freeToCaller);
    calloc.free(total);
    calloc.free(totalFree);
  }
}

/// 目录下所有文件的总字节数；目录不存在或读取失败按 0 计。
///
/// 同步实现：调用点都在打包前的一次性检查里，且已有进度提示，
/// 不必为几百毫秒再引一层 isolate（isolate 反而拿不到列表长度）。
int dirSizeBytes(String path) {
  final d = Directory(path);
  if (!d.existsSync()) return 0;
  var sum = 0;
  try {
    for (final ent in d.listSync(recursive: true, followLinks: false)) {
      if (ent is! File) continue;
      try {
        sum += ent.lengthSync();
      } catch (_) {
        // 单个文件被占用/无权限：跳过，不要因为一个文件让整次估算失败。
      }
    }
  } catch (_) {
    // 目录级失败：返回已累计的部分，宁可低估也不抛。
  }
  return sum;
}

/// 把 [workDirBytes] 压缩成 zip 大概还要多少可用空间。
///
/// 估算口径：zip 输出 ≈ 源体积（jar 本身已压缩，几乎压不动，偶尔还会因为
/// 重新压缩略大），再留 10% 浮动与 64 MB 固定余量（.part 临时文件、目录项）。
/// 这是**保守上限**，估多了只会多让用户清一点空间，估少了才会打到一半失败。
int estimatePackNeedBytes(int workDirBytes) {
  final src = workDirBytes < 0 ? 0 : workDirBytes;
  return src + (src ~/ 10) + (64 << 20);
}

/// 空间是否够用。[freeBytes] 为 null（探测不到）时一律放行。
bool hasEnoughDiskSpace({int? freeBytes, required int needBytes}) {
  if (freeBytes == null) return true;
  return freeBytes >= needBytes;
}

/// 给人看的体积文案：`1.26 GB` / `783 MB` / `512 KB`。
String formatBytes(int bytes) {
  if (bytes < 0) bytes = 0;
  const kb = 1024;
  const mb = kb * 1024;
  const gb = mb * 1024;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(0)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}
