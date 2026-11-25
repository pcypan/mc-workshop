/// 下载失败原因归类：把 PCL 下载引擎抛出的原文异常翻译成「人话 + 建议」。
///
/// 纯 Dart、无 IO/网络，便于单测。只做字符串识别，宁可归到「其他」也不误报。
library;

/// 失败大类（供 UI 选颜色/图标/是否值得重试）。
enum DownloadFailureKind {
  notFound, // 404 / 资源不存在
  checksum, // 校验不匹配（SHA1/MD5/大小）
  timeout, // 超时
  network, // 断网 / DNS / 连接被拒
  cancelled, // 用户取消
  noSource, // 没有可用源 / 所有源失败
  quota, // 限流 / 403 / 429
  other, // 其他
}

class DownloadFailure {
  final DownloadFailureKind kind;
  final String reason; // 人话原因
  final String suggestion; // 可执行建议
  final String raw; // 原始异常文本
  final bool worthRetry;

  const DownloadFailure({
    required this.kind,
    required this.reason,
    required this.suggestion,
    required this.raw,
    required this.worthRetry,
  });
}

/// 把异常文本归类为结构化失败信息。
DownloadFailure classifyDownloadError(Object error) {
  final raw = error.toString();
  final s = raw.toLowerCase();

  DownloadFailureKind kind;
  if (s.contains('取消') ||
      s.contains('cancel') ||
      s.contains('netcancelled') ||
      s.contains('downloadcancelled')) {
    kind = DownloadFailureKind.cancelled;
  } else if (s.contains('404') ||
      s.contains('not found') ||
      s.contains('不存在') ||
      s.contains('空文件名')) {
    kind = DownloadFailureKind.notFound;
  } else if (s.contains('校验失败') ||
      s.contains('大小不符') ||
      s.contains('checksum') ||
      s.contains('hash') ||
      s.contains('sha1') ||
      s.contains('md5') ||
      s.contains('merge')) {
    kind = DownloadFailureKind.checksum;
  } else if (s.contains('timeout') ||
      s.contains('超时') ||
      s.contains('timed out')) {
    kind = DownloadFailureKind.timeout;
  } else if (s.contains('403') ||
      s.contains('429') ||
      s.contains('quota') ||
      s.contains('rate limit') ||
      s.contains('限流')) {
    kind = DownloadFailureKind.quota;
  } else if (s.contains('没有可用下载源') ||
      s.contains('所有源均失败') ||
      s.contains('no source')) {
    kind = DownloadFailureKind.noSource;
  } else if (s.contains('socketexception') ||
      s.contains('failed host') ||
      s.contains('connection refused') ||
      s.contains('network is unreachable') ||
      s.contains('连接') ||
      s.contains('网络')) {
    kind = DownloadFailureKind.network;
  } else if (s.contains('http 5') || s.contains('server error')) {
    kind = DownloadFailureKind.network;
  } else {
    kind = DownloadFailureKind.other;
  }

  return switch (kind) {
    DownloadFailureKind.cancelled => const DownloadFailure(
        kind: DownloadFailureKind.cancelled,
        reason: '已取消下载',
        suggestion: '是你主动取消的，不算失败。',
        raw: '',
        worthRetry: false,
      ),
    DownloadFailureKind.notFound => DownloadFailure(
        kind: kind,
        reason: '资源不存在（404）或返回了无效文件名',
        suggestion: '该文件可能已被作者下架，换一个版本或搜索其他来源。',
        raw: raw,
        worthRetry: false,
      ),
    DownloadFailureKind.checksum => DownloadFailure(
        kind: kind,
        reason: '文件校验不通过（SHA1/MD5 或大小对不上）',
        suggestion: '下载内容可能被镜像污染或不完整，重试会自动换源并删除坏档。',
        raw: raw,
        worthRetry: true,
      ),
    DownloadFailureKind.timeout => DownloadFailure(
        kind: kind,
        reason: '网络连接超时',
        suggestion: '检查网络后重试；大文件建议在网络空闲时段下载。',
        raw: raw,
        worthRetry: true,
      ),
    DownloadFailureKind.quota => DownloadFailure(
        kind: kind,
        reason: '源站限流或拒绝访问（403/429）',
        suggestion: '稍等几分钟再重试，或换一个下载平台。',
        raw: raw,
        worthRetry: true,
      ),
    DownloadFailureKind.noSource => DownloadFailure(
        kind: kind,
        reason: '没有可用的下载镜像',
        suggestion: '可能是离线或所有镜像都不可达，联网后重试。',
        raw: raw,
        worthRetry: true,
      ),
    DownloadFailureKind.network => DownloadFailure(
        kind: kind,
        reason: '网络不可用或连接被拒绝',
        suggestion: '确认已联网、代理/防火墙未拦截，然后重试。',
        raw: raw,
        worthRetry: true,
      ),
    DownloadFailureKind.other => DownloadFailure(
        kind: kind,
        reason: '其他错误',
        suggestion: '可展开原始错误查看细节，或换个版本重试。',
        raw: raw,
        worthRetry: true,
      ),
  };
}

/// 失败原因的简短展示（一行），供任务列表条目显示。
String oneLineFailure(DownloadFailure f) => '${f.reason}（${f.kind.name}）';
