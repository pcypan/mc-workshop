/// 质量检查（QC）与 HTML 报告生成。
///
/// 移植自 Python 版 mc_localizer_core.py 的 check_quality /
/// build_report_html / export_comparison_html。
library;

import 'dart:io';

import 'mixed_lang.dart';
import 'placeholders.dart';

/// 一条质检问题
class QcIssue {
  final String key;
  final String en;
  final String zh;
  final String
  type; // empty / placeholder_missing / mixed_language / untranslated / no_cjk / too_long
  final String severity; // error / warn / info
  final String detail;
  QcIssue({
    required this.key,
    required this.en,
    required this.zh,
    required this.type,
    required this.severity,
    required this.detail,
  });
}

/// 质检汇总
class QcSummary {
  final int total;
  final int translated;
  final int untranslated;
  final double coverage; // 0~100
  final Map<String, int> counts = {'error': 0, 'warn': 0, 'info': 0};
  final int issueTotal;
  QcSummary({
    required this.total,
    required this.translated,
    required this.untranslated,
    required this.coverage,
    required this.issueTotal,
  });
}

/// 质检报告
class QualityReport {
  final List<QcIssue> issues;
  final QcSummary summary;
  QualityReport({required this.issues, required this.summary});
}

/// 是否含中文字符（复用 placeholders.hasCjk 语义，本地重实现避免循环依赖）
bool _hasCjk(String text) {
  for (final rune in text.runes) {
    if (rune >= 0x3400 && rune <= 0x9fff) return true;
  }
  return false;
}

String _htmlEscape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

const Map<String, String> _sevClass = {
  'error': 'sev-error',
  'warn': 'sev-warn',
  'info': 'sev-info',
};

const Map<String, String> _sevLabel = {
  'error': '错误',
  'warn': '警告',
  'info': '提示',
};

const Map<String, String> _typeLabel = {
  'empty': '译文为空',
  'placeholder_missing': '占位符缺失',
  'mixed_language': '疑似半翻',
  'untranslated': '疑似未翻译',
  'no_cjk': '无中文',
  'too_long': '译文偏长',
};

/// 对 {键: 英文} 与 {键: 中文} 做质检，返回报告。
QualityReport checkQuality(
  Map<String, String> flat,
  Map<String, String> translations,
) {
  final issues = <QcIssue>[];
  final counts = <String, int>{'error': 0, 'warn': 0, 'info': 0};
  final total = flat.length;
  var translated = 0;

  flat.forEach((k, en) {
    final enS = en.trim();
    final zh = translations[k];
    final zhS = (zh ?? '').trim();

    if (zhS.isEmpty) {
      issues.add(
        QcIssue(
          key: k,
          en: enS,
          zh: zhS,
          type: 'empty',
          severity: 'warn',
          detail: '译文为空，将保留原文',
        ),
      );
      counts['warn'] = counts['warn']! + 1;
      return;
    }

    final missing = checkTranslationKeepsPlaceholders(enS, zhS);
    if (missing.isNotEmpty) {
      issues.add(
        QcIssue(
          key: k,
          en: enS,
          zh: zhS,
          type: 'placeholder_missing',
          severity: 'error',
          detail: '缺失占位符/颜色码：${missing.join(', ')}',
        ),
      );
      counts['error'] = counts['error']! + 1;
      return;
    }

    // 半翻：中文里夹着成句英文。旧实现只看「含不含中文」，
    // 含一个汉字即视为已翻译，半成品因此完全静默。
    final residual = findResidualEnglish(enS, zhS);
    if (residual.isNotEmpty) {
      issues.add(
        QcIssue(
          key: k,
          en: enS,
          zh: zhS,
          type: 'mixed_language',
          severity: 'error',
          detail: '疑似半翻，残留英文：${residual.join(' / ')}',
        ),
      );
      counts['error'] = counts['error']! + 1;
      return; // 不计入「已翻译」，覆盖率如实反映未完成
    }

    translated++;

    if (!_hasCjk(zhS)) {
      if (zhS == enS) {
        issues.add(
          QcIssue(
            key: k,
            en: enS,
            zh: zhS,
            type: 'untranslated',
            severity: 'warn',
            detail: '译文与原文相同且非中文，疑似未翻译',
          ),
        );
        counts['warn'] = counts['warn']! + 1;
      } else {
        issues.add(
          QcIssue(
            key: k,
            en: enS,
            zh: zhS,
            type: 'no_cjk',
            severity: 'info',
            detail: '译文不含中文，请确认是否为专有名词',
          ),
        );
        counts['info'] = counts['info']! + 1;
      }
    }

    if (zhS.length > 50 && zhS.length > 2 * (enS.isNotEmpty ? enS.length : 1)) {
      issues.add(
        QcIssue(
          key: k,
          en: enS,
          zh: zhS,
          type: 'too_long',
          severity: 'info',
          detail: '译文明显偏长，可能溢出游戏界面',
        ),
      );
      counts['info'] = counts['info']! + 1;
    }
  });

  final coverage = total == 0 ? 0.0 : (translated / total * 100);
  final summary = QcSummary(
    total: total,
    translated: translated,
    untranslated: total - translated,
    coverage: coverage,
    issueTotal: issues.length,
  )..counts.addAll(counts);
  return QualityReport(issues: issues, summary: summary);
}

/// 生成单个 mod 的中英对照 + 质检报告 HTML 字符串（自包含样式）。
String buildReportHtml(
  String title,
  Map<String, String> flat,
  Map<String, String> translations, {
  QualityReport? qc,
}) {
  final r = qc ?? checkQuality(flat, translations);
  final s = r.summary;
  final issues = r.issues;
  final cov = s.coverage;
  final covInt = cov.toStringAsFixed(1);
  final barColor = cov >= 90 ? '#2e7d32' : (cov >= 60 ? '#f9a825' : '#c62828');

  final summaryHtml =
      '''
<div class="cards">
<div class="card"><div class="num">${s.total}</div><div>总词条</div></div>
<div class="card"><div class="num">${s.translated}</div><div>已翻译</div></div>
<div class="card"><div class="num" style="color:$barColor">$covInt%</div><div>覆盖率</div></div>
<div class="card"><div class="num" style="color:#c62828">${s.counts['error']}</div><div>错误</div></div>
<div class="card"><div class="num" style="color:#f9a825">${s.counts['warn']}</div><div>警告</div></div>
<div class="card"><div class="num" style="color:#1565c0">${s.counts['info']}</div><div>提示</div></div>
</div>
<div class="barwrap"><div class="bar" style="width:${cov.toStringAsFixed(1)}%;background:$barColor"></div></div>''';

  String issuesHtml;
  if (issues.isNotEmpty) {
    final rows = issues.map((it) {
      final cls = _sevClass[it.severity] ?? '';
      final sev = _sevLabel[it.severity] ?? it.severity;
      final type = _typeLabel[it.type] ?? it.type;
      return '<tr><td class="$cls">$sev</td><td>$type</td>'
          '<td class="k">${_htmlEscape(it.key)}</td>'
          '<td>${_htmlEscape(it.en)}</td>'
          '<td>${_htmlEscape(it.zh)}</td>'
          '<td>${_htmlEscape(it.detail)}</td></tr>';
    }).join();
    issuesHtml =
        '<h2>质检问题（${issues.length} 项）</h2>'
        '<table><thead><tr><th>级别</th><th>类型</th><th>键</th>'
        '<th>英文</th><th>译文</th><th>说明</th></tr></thead><tbody>'
        '$rows</tbody></table>';
  } else {
    issuesHtml = '<h2>质检问题</h2><p class="ok">✅ 未发现明显问题。</p>';
  }

  final issueKeys = {for (final it in issues) it.key};
  final allRows = flat.entries.map((e) {
    final k = e.key;
    final en = e.value;
    final zh = translations[k] ?? '';
    final flag = issueKeys.contains(k) ? '<span class="flag">⚠</span>' : '';
    return '<tr><td class="k">${_htmlEscape(k)}</td>'
        '<td>${_htmlEscape(en)}</td>'
        '<td>${_htmlEscape(zh)}</td><td>$flag</td></tr>';
  }).join();
  final tableHtml =
      '<h2>完整中英对照表（${flat.length} 条）</h2>'
      '<table><thead><tr><th>键</th><th>英文</th><th>中文</th><th>标记</th></tr></thead><tbody>'
      '$allRows</tbody></table>';

  return _reportTemplate
      .replaceAll('{title}', _htmlEscape(title))
      .replaceAll('{summary}', summaryHtml)
      .replaceAll('{issues}', issuesHtml)
      .replaceAll('{table}', tableHtml);
}

/// 把对照表 HTML 写入文件，返回路径。
String exportComparisonHtml(
  String outPath,
  String title,
  Map<String, String> flat,
  Map<String, String> translations, {
  QualityReport? qc,
}) {
  final html = buildReportHtml(title, flat, translations, qc: qc);
  File(outPath).writeAsStringSync(html);
  return outPath;
}

const String _reportTemplate = '''<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title} - 汉化质检报告</title>
<style>
* { box-sizing: border-box; }
body { font-family: "Microsoft YaHei", "PingFang SC", sans-serif; margin: 0; padding: 24px; background:#f5f7fa; color:#222; }
h1 { font-size: 22px; margin: 0 0 4px; }
.sub { color:#666; margin-bottom: 18px; font-size: 13px; }
.cards { display:flex; flex-wrap:wrap; gap:12px; margin-bottom: 14px; }
.card { background:#fff; border:1px solid #e3e8ef; border-radius:10px; padding:14px 18px; min-width:96px; text-align:center; box-shadow:0 1px 3px rgba(0,0,0,.04); }
.card .num { font-size:24px; font-weight:700; }
.barwrap { background:#e3e8ef; border-radius:8px; height:14px; overflow:hidden; margin-bottom: 22px; }
.bar { height:100%; }
h2 { font-size:17px; margin: 22px 0 10px; border-left:4px solid #4a90d9; padding-left:10px; }
table { width:100%; border-collapse:collapse; background:#fff; border-radius:8px; overflow:hidden; box-shadow:0 1px 3px rgba(0,0,0,.04); }
th, td { border-bottom:1px solid #eef1f5; padding:7px 10px; text-align:left; font-size:13px; vertical-align:top; }
th { background:#f0f4f9; font-weight:600; }
td.k { font-family: Consolas, monospace; color:#555; word-break:break-all; }
.sev-error { color:#c62828; font-weight:700; }
.sev-warn { color:#f9a825; font-weight:700; }
.sev-info { color:#1565c0; font-weight:700; }
.flag { color:#c62828; }
.ok { color:#2e7d32; font-weight:600; }
</style></head><body>
<h1>{title}</h1>
<div class="sub">Minecraft Mod 汉化质检报告 · 由 MCModLocalizer 生成</div>
{summary}
{issues}
{table}
</body></html>''';
