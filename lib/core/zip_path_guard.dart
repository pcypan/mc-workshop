/// ZIP entry 路径安全校验（纯 Dart，集中口径）。
///
/// 历史上有多处各自写 `contains('..')` / `startsWith(prefix)`，口径不一：
/// 有的漏掉反斜杠、有的漏掉盘符、有的允许子目录。统一到这里，任何从
/// 用户提供的 zip 里取文件路径的地方都应先过本函数，防 zip-slip。
library;

/// 把 zip entry 名归一为 POSIX 风格斜杠；不修改输入。
String normalizeZipEntryName(String name) => name.replaceAll('\\', '/');

/// 判断 entry 是否是「[prefix] 下的一个普通文件，且文件名在白名单内」。
///
/// 返回归一后的文件名（不含 prefix），不安全或不在白名单时返回 null。
/// 拒绝：路径穿越 `..`、绝对路径、盘符、子目录、空名、目录条目。
String? safeZipEntryName(
  String raw, {
  required String prefix,
  required Set<String> allowedNames,
}) {
  final n = normalizeZipEntryName(raw);
  if (n.isEmpty) return null;
  if (n.contains('..') || n.startsWith('/') || n.contains(':')) return null;
  final canonicalPrefix = normalizeZipEntryName(prefix);
  if (!n.startsWith(canonicalPrefix)) return null;
  final base = n.substring(canonicalPrefix.length);
  if (base.isEmpty || base.contains('/')) return null;
  if (!allowedNames.contains(base)) return null;
  return base;
}

/// 相对路径是否安全：不含 `..`、不是绝对路径、不带盘符。
/// 用于从 zip 里取 `overrides/...` 这类需要保留子目录的路径。
bool isSafeRelativeZipPath(String raw) {
  final n = normalizeZipEntryName(raw);
  if (n.isEmpty) return false;
  return !n.contains('..') && !n.startsWith('/') && !n.contains(':');
}
