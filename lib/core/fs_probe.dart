/// 目录可写性探测。
///
/// Windows 上「建目录成功」不等于「能写文件」：只读卷、组策略、安全软件的
/// 文件保护都可能允许前者而拒绝后者，最终表现是写入时抛 errno = 5
/// （拒绝访问）。这里落一个探针文件再删掉，拿真实结果。
library;

import 'dart:io';

/// 目录是否真的可写（不存在时会尝试创建）。
///
/// 返回 false 表示后续任何写入都可能失败，调用方应换目录或明确告警，
/// 而不是等到写的时候才抛裸的 `PathAccessException`。
bool isWritableDir(String path) {
  final p = path.trim();
  if (p.isEmpty) return false;
  try {
    final d = Directory(p);
    d.createSync(recursive: true);
    final probe = File('$p${Platform.pathSeparator}.write_probe_$pid');
    probe.writeAsStringSync('ok', flush: true);
    probe.deleteSync();
    return true;
  } catch (_) {
    return false;
  }
}
