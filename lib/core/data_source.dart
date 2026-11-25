/// 数据源适配层的公共契约与失效信号。
///
/// 三个来源（Modrinth / CurseForge / MC百科）各自的数据格式不同，但搜索层
/// 需要一种统一的方式来表达「这个源没结果」与「这个源的页面结构变了、
/// 解析不出来」——后者不能静默当成没结果，否则用户只看到空白列表，
/// 无从判断是资源真不存在还是解析失效（历史上出现过这类 bug）。
library;

/// 来源标识。
enum SourceId { modrinth, curseforge, mcmod }

extension SourceIdX on SourceId {
  String get label => switch (this) {
        SourceId.modrinth => 'Modrinth',
        SourceId.curseforge => 'CurseForge',
        SourceId.mcmod => 'MC百科',
      };
}

/// 数据源解析失败：HTTP 成功但返回的内容结构不符合预期（如站点改版、
/// 反爬页面、接口字段变更）。与「搜索无结果」区分开。
class DataSourceParseException implements Exception {
  final SourceId source;
  final String detail;

  /// 可选的自定义 UI 提示。限流等"结构正常但临时不可用"的场景用它给出
  /// 准确指引（稍后重试），避免误报成"页面改版"。
  final String? messageOverride;

  const DataSourceParseException(
    this.source,
    this.detail, {
    this.messageOverride,
  });

  @override
  String toString() => '${source.label}解析失败：$detail';

  /// 供 UI 展示的友好提示，明确告诉用户可以切换来源。
  String get uiMessage =>
      messageOverride ??
      '$label页面结构可能已变化，暂时无法解析。可尝试切换到其它来源，或稍后重试。';

  String get label => source.label;
}

/// 判断一段 HTML 是否具备 MC百科搜索页的基本结构。
///
/// 只做结构性探测，不解析具体条目：只要能看到结果容器或搜索结果列表中的
/// 任一种标记，就认为页面结构仍可识别；连这些都没有，多半是改版/拦截页。
bool looksLikeMcmodSearchPage(String html) {
  return html.contains('result-item') ||
      html.contains('search-result-list') ||
      html.contains('搜索结果') ||
      html.contains('mcmod.cn');
}

/// MC百科返回 HTTP 200 的限流提示页（"搜索太频繁，请稍后再试"）。
///
/// 这种页面结构完整、域名正常，[looksLikeMcmodSearchPage] 会误判为正常页，
/// 但里面没有任何结果。识别出来后走退避重试，而不是当成"无结果"静默吞掉
/// ——否则用户看到的中文检索会随机把资源"变少"甚至清空。
bool isMcmodRateLimited(String html) =>
    html.contains('搜索太频繁') ||
    html.contains('请稍后再试') ||
    html.contains('操作过于频繁');

/// 判断 Modrinth 搜索响应是否具备预期结构。
bool looksLikeModrinthSearch(dynamic data) =>
    data is Map<String, dynamic> && data['hits'] is List;
