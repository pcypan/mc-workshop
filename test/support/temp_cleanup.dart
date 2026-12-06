import 'dart:io';

/// 删临时目录，但容忍 Windows 上的瞬时占用。
///
/// Defender 与搜索索引器会在文件刚写完时短暂持有句柄，此时 `deleteSync`
/// 抛 `PathAccessException … errno = 32`，整个用例就被判失败——CI 上尤其常见。
/// 这里退避重试若干次；仍失败就静默放过，临时目录留在 %TEMP% 不影响任何结论。
void deleteTempDirQuietly(Directory dir, {int attempts = 10}) {
  for (var i = 0; i < attempts; i++) {
    if (!dir.existsSync()) return;
    try {
      dir.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      sleep(Duration(milliseconds: 30 * (i + 1)));
    }
  }
}

/// 同上，接受路径字符串，方便 `addTearDown` 里直接调用。
void deleteTempPathQuietly(String path, {int attempts = 10}) =>
    deleteTempDirQuietly(Directory(path), attempts: attempts);
