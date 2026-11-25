import 'package:mc_localizer_flutter/core/term_display.dart';
import 'package:test/test.dart';

/// 优化前的实现，用作「去正则 + fast path」改动的逐字等价参照。
String _legacyFlatten(String text) {
  final buf = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x09 || c == 0x0A || c == 0x0B || c == 0x0C || c == 0x0D) {
      buf.write(' ');
    } else {
      buf.writeCharCode(c);
    }
  }
  return buf.toString().replaceAllMapped(RegExp(r'\\[nrt]'), (_) => '  ');
}

void main() {
  group('flattenTermForDisplay', () {
    test('真实控制字符折叠成等长空格', () {
      const raw = '第一行\n第二行\t第三行\r第四行';
      final out = flattenTermForDisplay(raw);
      expect(out.length, raw.length, reason: '等长才能保证高亮下标不串位');
      expect(out.contains('\n'), isFalse);
      expect(out.contains('\t'), isFalse);
      expect(out.contains('\r'), isFalse);
      expect(out.startsWith('第一行 '), isTrue);
    });

    test('词库里的字面量 \\n / \\t 折叠成等长空格', () {
      // 词库 JSON 里存的是「反斜杠 + n」两个字符，不是换行符
      const raw = r'A\n\nB\tC';
      final out = flattenTermForDisplay(raw);
      expect(out.length, raw.length);
      expect(out.contains(r'\n'), isFalse);
      expect(out, 'A    B  C');
    });

    test('普通文本原样返回', () {
      const raw = 'Advancement Plaques / 进度展示牌 %s \${SHOW_OVERLAY}';
      expect(flattenTermForDisplay(raw), raw);
    });

    test('去正则优化与旧实现逐字等价（含控制字符 / 字面转义 / 中文 / emoji）', () {
      final samples = <String>[
        '',
        'Copper Ingot',
        '铜锭 = Copper Ingot',
        '😀\u{1F600}A',
        'a\nb\tc\rd\u000Be\u000Cf',
        r'A\nB\rC\tD',
        r'\\n', // 两个反斜杠 + n
        r'\\\n', // 三个反斜杠 + n
        '\\\n', // 反斜杠 + 真实换行（旧实现先折叠，不应再匹配）
        '\\\tn',
        r'a\nb' '\n' r'c\td',
        '中文\n中文' r'\n中文',
        '\u{1F600}' * 3 + r'\t' + '\t',
        '  spaces  and  \\x  not-a-sequence  ',
      ];
      for (final s in samples) {
        final legacy = _legacyFlatten(s);
        final now = flattenTermForDisplay(s);
        expect(now, legacy, reason: '输入=[$s]');
        expect(now.length, s.length, reason: '等长：[$s] ');
      }
      // 组合遍历：覆盖更多反斜杠/控制字符相邻情况
      const atoms = ['A', '\\', 'n', 'r', 't', '\n', '\t', '中', '\u{1F600}'];
      for (final a in atoms) {
        for (final b in atoms) {
          for (final c in atoms) {
            final s = a + b + c;
            expect(flattenTermForDisplay(s), _legacyFlatten(s),
                reason: '组合=[$s]');
          }
        }
      }
    });
  });

  group('elideTermMiddle', () {
    test('未超阈值时原样显示', () {
      const raw = 'Copper Ingot';
      expect(elideTermMiddle(raw), raw);
    });

    test('长英文保留开头和结尾，中间只有一个省略号', () {
      const raw =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghijklmnopqrstuvwxyz';
      final out = elideTermMiddle(raw);
      expect(out.startsWith(raw.substring(0, kTermDisplayHeadRunes)), isTrue);
      expect(
        out.endsWith(raw.substring(raw.length - kTermDisplayTailRunes)),
        isTrue,
      );
      expect(out, 'ABCDEFGHIJKLMNOPQRSTUVWX…mnopqrstuvwxyz');
      expect(out.runes.length,
          kTermDisplayHeadRunes + 1 + kTermDisplayTailRunes);
      expect(kTermEllipsis.allMatches(out).length, 1);
      expect(out.runes.length < raw.runes.length, isTrue);
    });

    test('真实词库里的引号整句：引号和句尾都还能看见', () {
      const raw = '"I had the strangest dream last night. In the dream, '
          'I took three of those strange crystals."';
      final out = elideTermMiddle(raw);
      expect(out.startsWith('"'), isTrue);
      expect(out.endsWith('."'), isTrue);
      expect(out.contains(kTermEllipsis), isTrue);
    });

    test('中文按码点切分，不产生乱码', () {
      final raw = '铜锭' * 40;
      final out = elideTermMiddle(raw);
      expect(out.runes.length, 39);
      expect(out.runes.every((r) => r < 0xD800 || r > 0xDFFF), isTrue);
      expect(out.startsWith('铜锭' * 12), isTrue);
      expect(out.endsWith('铜锭' * 7), isTrue);
    });

    test('emoji 的 UTF-16 代理对不会被从中间切断', () {
      final raw = '😀' * 60 + 'END';
      final out = elideTermMiddle(raw);
      expect(out.runes.every((r) => r < 0xD800 || r > 0xDFFF), isTrue);
      expect(out.contains(kTermEllipsis), isTrue);
    });

    test('带换行的超长词条先折叠再省略，且原文不变', () {
      final head = 'A' * 60;
      final middle = 'B' * 20;
      final tail = 'C' * 10;
      final raw = '$head\n$middle\\n$tail';
      final before = raw; // 记录原值（Dart 字符串不可变，纯函数不可能改它）
      final out = elideTermMiddle(raw);
      expect(raw, before, reason: '纯显示函数不得改动传入的原始词条');
      expect(out.contains('\n'), isFalse);
      expect(out.contains(r'\n'), isFalse);
      expect(out.contains(kTermEllipsis), isTrue);
    });

    test('首尾保留数之和不小于长度时不省略', () {
      const raw = '1234567890';
      expect(
        elideTermMiddle(raw, maxRunes: 5, headRunes: 8, tailRunes: 6),
        raw,
      );
    });

    test('自定义阈值', () {
      expect(
        elideTermMiddle('abcdefghij',
            maxRunes: 8, headRunes: 3, tailRunes: 2),
        'abc…ij',
      );
    });
  });

  group('termDisplayText / termFullPreview', () {
    test('compact=false 只折叠换行，不省略', () {
      final raw = 'A' * 100 + '\n' + 'B';
      final out = termDisplayText(raw, compact: false);
      expect(out.length, raw.length);
      expect(out.contains(kTermEllipsis), isFalse);
      expect(termDisplayText(raw, compact: true).contains(kTermEllipsis),
          isTrue);
    });

    test('悬停预览：短词条显示全文', () {
      expect(termFullPreview('铜锭', label: '英文'), '英文：铜锭');
    });

    test('悬停预览：超长词条截断并标注总字数', () {
      final out = termFullPreview('X' * 500, label: '中文', maxRunes: 20);
      final head = 'X' * 20;
      expect(out.startsWith('中文：$head…'), isTrue);
      expect(out.contains('共 500 字'), isTrue);
    });
  });

  group('elideTermMiddleForWidth', () {
    test('宽度足够时原样显示', () {
      const raw = 'Copper Ingot';
      expect(elideTermMiddleForWidth(raw, availableWidth: 800), raw);
    });

    test('窗口越宽显示越多、越窄显示越少，且只用一个省略号', () {
      final raw = 'A' * 200;
      final wide = elideTermMiddleForWidth(raw, availableWidth: 900);
      final narrow = elideTermMiddleForWidth(raw, availableWidth: 300);
      expect(wide.runes.length > narrow.runes.length, isTrue);
      expect(wide.startsWith('AAAA'), isTrue);
      expect(wide.endsWith('AAAA'), isTrue);
      expect(kTermEllipsis.allMatches(wide).length, 1);
      expect(kTermEllipsis.allMatches(narrow).length, 1);
      expect(wide.runes.length < raw.runes.length, isTrue);
    });

    test('中文按 2 倍字宽折算，比同长度英文更早省略', () {
      final en = 'A' * 60;
      final zh = '铜' * 60;
      expect(elideTermMiddleForWidth(en, availableWidth: 600), en);
      expect(
        elideTermMiddleForWidth(zh, availableWidth: 600)
            .contains(kTermEllipsis),
        isTrue,
      );
    });

    test('极窄窗口也不产生空串或首尾重叠', () {
      final out = elideTermMiddleForWidth('A' * 100, availableWidth: 1);
      expect(out.isNotEmpty, isTrue);
      expect(out.contains(kTermEllipsis), isTrue);
      expect(out.runes.every((r) => r < 0xD800 || r > 0xDFFF), isTrue);
    });
  });

  group('termSearchSnippet', () {
    test('命中在中间时两端补省略号且一定保留查询词', () {
      final lead = '0' * 30;
      final trail = '0' * 50;
      final raw = '${lead}TARGET$trail';
      final out = termSearchSnippet(raw, query: 'TARGET', regex: false);
      expect(out.contains('TARGET'), isTrue);
      expect(out.startsWith(kTermEllipsis), isTrue);
      expect(out.endsWith(kTermEllipsis), isTrue);
      expect(out.runes.length < raw.runes.length, isTrue);
    });

    test('命中在开头 / 结尾时只补一侧省略号', () {
      final bs = 'B' * 100;
      final head = termSearchSnippet(
        'TARGET$bs',
        query: 'TARGET',
        regex: false,
      );
      expect(head.startsWith('TARGET'), isTrue);
      expect(head.startsWith(kTermEllipsis), isFalse);
      expect(head.endsWith(kTermEllipsis), isTrue);
      final as = 'A' * 100;
      final tail = termSearchSnippet(
        '${as}TARGET',
        query: 'TARGET',
        regex: false,
      );
      expect(tail.endsWith('TARGET'), isTrue);
      expect(tail.startsWith(kTermEllipsis), isTrue);
      expect(tail.endsWith(kTermEllipsis), isFalse);
    });

    test('这一侧未命中时退回首尾省略，不会把整句铺开', () {
      final out = termSearchSnippet(
        'A' * 100,
        query: 'ZZZ',
        regex: false,
        availableWidth: 400,
      );
      expect(out.contains(kTermEllipsis), isTrue);
      expect(out.runes.length < 100, isTrue);
    });

    test('正则模式能定位命中位置', () {
      final a = 'A' * 40;
      final b = 'B' * 40;
      final text = '${a}123X$b';
      final out = termSearchSnippet(text, query: r'\d{3}X', regex: true);
      expect(out.contains('123X'), isTrue);
      expect(out.contains(kTermEllipsis), isTrue);
    });

    test('含中文 / emoji 时按 rune 切片，不产生孤立代理项', () {
      final a = '铜' * 40;
      final b = '😀' * 20;
      final text = '${a}TARGET$b';
      final out = termSearchSnippet(text, query: 'TARGET', regex: false);
      expect(out.contains('TARGET'), isTrue);
      expect(out.runes.every((r) => r < 0xD800 || r > 0xDFFF), isTrue);
    });

    test('换行被等长折叠后仍能定位命中', () {
      final a = 'A' * 30;
      final b = 'B' * 30;
      final text = '$a\nTARGET\\n$b';
      final out = termSearchSnippet(text, query: 'TARGET', regex: false);
      expect(out.contains('TARGET'), isTrue);
      expect(out.contains('\n'), isFalse);
    });
  });
}
