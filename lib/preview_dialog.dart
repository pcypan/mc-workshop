import 'package:material_ui/material_ui.dart';

import '../core/placeholders.dart';
import 'ui/theme.dart';

/// 翻译结果预览对话框：原文→译文 对比列表，可逐条修改，确认后回调。
///
/// [entries] 需要展示的词条（键 → 译文）。[onConfirm] 用户在界面点「确认打包」
/// 时回调，传入用户修改后的最终 {键: 译文}。
class PreviewDialog extends StatefulWidget {
  final String title;
  final Map<String, String> source; // 键 → 原文
  final Map<String, String> translation; // 键 → 译文（可改）
  final Map<String, String> glossary; // 术语表（供参考）
  final void Function(Map<String, String> finalTranslations) onConfirm;
  final String Function(int, int)? progressText;

  /// 确认按钮文案（单文件打包用「确认并打包」，硬编码写回用「确认并写回」）
  final String confirmLabel;

  /// 可选单条重译：传入后每条译文旁出现重译按钮，点击只翻译这一条。
  /// 返回新译文（null 表示失败/取消，保持现状）。用于译后校对工作台。
  final Future<String?> Function(String key, String source)? onRetranslate;

  /// 人工编辑过的键在确认时回传，供调用方写入缓存/术语库，
  /// 避免后续重跑时被机翻覆盖（改后保留）。
  final void Function(Map<String, String> edited)? onEdited;

  const PreviewDialog({
    super.key,
    required this.title,
    required this.source,
    required this.translation,
    required this.glossary,
    required this.onConfirm,
    this.progressText,
    this.confirmLabel = '确认并打包',
    this.onRetranslate,
    this.onEdited,
  });

  @override
  State<PreviewDialog> createState() => _PreviewDialogState();
}

class _PreviewDialogState extends State<PreviewDialog> {
  late final Map<String, String> _translations;
  final Map<String, TextEditingController> _ctls = {};
  /// 被用户改过的键（初始译文 != 编辑框内容），确认时回传给调用方持久化。
  final Set<String> _editedKeys = {};
  /// 正在单条重译的键（显示进度、防重复点击）。
  final Set<String> _retranslating = {};
  String _filter = '';

  @override
  void initState() {
    super.initState();
    _translations = {...widget.translation};
  }

  @override
  void dispose() {
    for (final c in _ctls.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _keys {
    final keys = _translations.keys.where((k) {
      if (_filter.isEmpty) return true;
      final f = _filter.toLowerCase();
      return k.toLowerCase().contains(f) ||
          (_translations[k] ?? '').toLowerCase().contains(f) ||
          (widget.source[k] ?? '').toLowerCase().contains(f);
    }).toList();
    keys.sort();
    return keys;
  }

  void _confirm() {
    // 收集当前编辑框内容
    _ctls.forEach((k, c) {
      _translations[k] = c.text.trim();
    });
    if (widget.onEdited != null && _editedKeys.isNotEmpty) {
      widget.onEdited!({
        for (final k in _editedKeys) k: _translations[k] ?? '',
      });
    }
    widget.onConfirm(_translations);
  }

  /// 单条重译：只调用一次后端翻译当前条目，成功后写回编辑框并标记为人工确认，
  /// 避免整批重跑。失败保持原译文不变。
  Future<void> _retranslate(String k) async {
    final cb = widget.onRetranslate;
    if (cb == null || _retranslating.contains(k)) return;
    setState(() => _retranslating.add(k));
    try {
      final zh = await cb(k, widget.source[k] ?? '');
      if (zh != null && zh.trim().isNotEmpty && mounted) {
        final ctl = _ctls[k];
        if (ctl != null) ctl.text = zh.trim();
        _translations[k] = zh.trim();
        _editedKeys.add(k);
      }
    } catch (_) {
      // 重译失败保持原译文；不打扰用户，确认时仍保留旧值。
    } finally {
      if (mounted) setState(() => _retranslating.remove(k));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    // 统计仍是英文/为空的条目数
    final untranslatedCount = _translations.entries.where((e) {
      final v = e.value.trim();
      if (v.isEmpty) return true;
      return !hasCjk(v);
    }).length;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 640,
        height: 480,
        child: Column(
          children: [
            if (untranslatedCount > 0)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: c.gold.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.gold.withValues(alpha: 0.45)),
                ),
                child: Text(
                  '⚠ 有 $untranslatedCount 个条目仍是英文/为空（可在下方编辑补充）',
                  style: TextStyle(
                    fontSize: 12,
                    color: c.gold,
                  ),
                ),
              ),
            TextField(
              decoration: const InputDecoration(
                labelText: '筛选词条',
                hintText: '搜索键 / 原文 / 译文…',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _filter = v),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: _keys.length,
                itemBuilder: (context, i) {
                  final k = _keys[i];
                  final en = widget.source[k] ?? '';
                  final ctl = _ctls.putIfAbsent(
                    k,
                    () => TextEditingController(text: _translations[k]),
                  );
                  final gl = widget.glossary[en];
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          k,
                          style: TextStyle(
                            fontSize: 12,
                            color: McColors.of(context).muted,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '原文: $en',
                          style: const TextStyle(fontSize: 12),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (gl != null)
                          Text(
                            '术语表: $gl',
                            style: TextStyle(
                              fontSize: 12,
                              color: c.diamond,
                            ),
                          ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: TextField(
                                controller: ctl,
                                minLines: 1,
                                maxLines: 3,
                                decoration: const InputDecoration(
                                  isDense: true,
                                  border: OutlineInputBorder(),
                                ),
                                onChanged: (v) {
                                  if (v.trim() != widget.translation[k]) {
                                    _editedKeys.add(k);
                                  } else {
                                    _editedKeys.remove(k);
                                  }
                                },
                              ),
                            ),
                            if (widget.onRetranslate != null) ...[
                              const SizedBox(width: 6),
                              SizedBox(
                                height: 40,
                                child: IconButton(
                                  tooltip: '只重译这一条',
                                  icon: _retranslating.contains(k)
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.replay, size: 18),
                                  onPressed: _retranslating.contains(k)
                                      ? null
                                      : () => _retranslate(k),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _confirm,
          icon: const Icon(Icons.check),
          label: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
