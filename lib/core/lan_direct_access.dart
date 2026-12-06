/// 检测当前实例是否会挡住工坊伪造的 LAN 世界条目。
///
/// 工坊的「加入房主世界」走两步：EasyTier 端口映射 + 伪造 224.0.2.60:4445
/// 的 LAN 广播，让 MC 多人列表里出现「MC汉化启动器 · 房主世界」。原版客户端
/// 一定能看到，但 FancyMenu 等 Mod 会接管 JoinMultiplayerScreen 与服务器
/// 列表渲染，广播收到了却不一定显示出来。
///
/// 这里只做**只读检测**，不改整合包任何文件：命中时给一条「用直连地址」
/// 的提示，让用户自己决定要不要绕过去。
library;

import 'dart:io';

class LanDirectHint {
  const LanDirectHint({required this.fancyMenuMultiplayerOverride});

  /// 实例带 FancyMenu，且配置里明确接管了多人游戏界面。
  final bool fancyMenuMultiplayerOverride;

  bool get shouldSuggestDirect => fancyMenuMultiplayerOverride;
}

const LanDirectHint kNoLanDirectHint =
    LanDirectHint(fancyMenuMultiplayerOverride: false);

/// [modsDir] 是实例的 mods 目录；配置文件在其同级的 config/fancymenu/ 下。
LanDirectHint detectLanDirectHint(String modsDir) {
  if (modsDir.isEmpty) return kNoLanDirectHint;
  final mods = Directory(modsDir);
  if (!mods.existsSync()) return kNoLanDirectHint;

  var hasFancyMenu = false;
  try {
    for (final entity in mods.listSync()) {
      final name = entity.uri.pathSegments.last.toLowerCase();
      if (entity is File && name.startsWith('fancymenu') && name.endsWith('.jar')) {
        hasFancyMenu = true;
        break;
      }
    }
  } catch (_) {
    return kNoLanDirectHint;
  }
  if (!hasFancyMenu) return kNoLanDirectHint;

  final config = File(
    '${mods.parent.path}${Platform.pathSeparator}config'
    '${Platform.pathSeparator}fancymenu'
    '${Platform.pathSeparator}customizablemenus.txt',
  );
  if (!config.existsSync()) return kNoLanDirectHint;
  String text;
  try {
    text = config.readAsStringSync();
  } catch (_) {
    return kNoLanDirectHint;
  }
  return LanDirectHint(
    fancyMenuMultiplayerOverride:
        text.contains('net.minecraft.client.gui.screens.multiplayer.JoinMultiplayerScreen'),
  );
}
