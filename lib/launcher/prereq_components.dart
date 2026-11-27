/// 游戏启动前置组件检测：根据退出码 / 日志里的 DLL 名，判断是不是缺运行库。
///
/// 纯 Dart、无 IO，便于单测。只匹配明确特征，宁可漏报也不误报。
/// 识别到后给出组件名 + 官方下载页，让启动器引导玩家自行安装。
library;

/// 一个可检测的前置组件。
class PrereqComponent {
  final String id; // 稳定标识
  final String name; // 展示名（中文）
  final String reason; // 为什么会触发
  final String url; // 官方下载/说明页
  final String fileName; // 下载后的文件名（若有直链）
  final List<String> dllHints; // 日志里出现的 DLL 名（小写）

  const PrereqComponent({
    required this.id,
    required this.name,
    required this.reason,
    required this.url,
    this.fileName = '',
    this.dllHints = const [],
  });
}

/// 官方下载页。用 aka.ms / microsoft 官方域名，避免第三方捆绑软件。
const List<PrereqComponent> kPrereqComponents = [
  PrereqComponent(
    id: 'vc_redist_x64',
    name: 'Microsoft Visual C++ 2015-2022 运行库（64 位）',
    reason: '绝大多数 MC 启动器与 Mod 依赖它；缺失时游戏会直接闪退。',
    url: 'https://aka.ms/vs/17/release/vc_redist.x64.exe',
    fileName: 'vc_redist.x64.exe',
    dllHints: [
      'msvcp140.dll',
      'vcruntime140.dll',
      'vcruntime140_1.dll',
      'msvcp140_1.dll',
      'concrt140.dll',
      'api-ms-win-crt',
    ],
  ),
  PrereqComponent(
    id: 'vc_redist_x86',
    name: 'Microsoft Visual C++ 2015-2022 运行库（32 位）',
    reason: '32 位 Java 或旧版启动器需要；与 64 位可同时安装。',
    url: 'https://aka.ms/vs/17/release/vc_redist.x86.exe',
    fileName: 'vc_redist.x86.exe',
    dllHints: [
      'msvcp140.dll',
      'vcruntime140.dll',
      'api-ms-win-crt-runtime',
    ],
  ),
  PrereqComponent(
    id: 'directx',
    name: 'DirectX 最终用户运行时',
    reason: '提供 xinput / d3dx 等游戏常用库，老版本 MC 与 Mod 常用。',
    url: 'https://www.microsoft.com/download/details.aspx?id=35',
    dllHints: [
      'xinput1_3.dll',
      'xinput9_1_0.dll',
      'd3dx9_43.dll',
      'd3dx11_43.dll',
      'dxgi.dll',
    ],
  ),
  PrereqComponent(
    id: 'dotnet48',
    name: '.NET Framework 4.8',
    reason: '部分启动器 / Mod 加载器用它做安装与更新。',
    url: 'https://dotnet.microsoft.com/download/dotnet-framework/net48',
    dllHints: [
      'mscoree.dll',
      'clr.dll',
      'system.runtime.dll',
    ],
  ),
];

/// 检测结论。
class PrereqHint {
  final PrereqComponent component;
  final String evidence; // 命中的特征（退出码或 DLL 名），用于说明

  /// 日志里实际命中的 DLL 文件名；空表示只靠退出码推断，没有具体文件证据。
  final List<String> matchedDlls;

  const PrereqHint(
    this.component,
    this.evidence, {
    this.matchedDlls = const [],
  });

  /// 需要在下载页获取的文件：命中的 DLL + 该组件的运行库安装包。
  ///
  /// UI 直接把这些文件列成可点击条目，用户不必自己判断该下哪个。
  List<String> get missingFiles {
    final out = <String>[...matchedDlls];
    final installer = component.fileName;
    if (installer.isNotEmpty && !out.contains(installer)) {
      out.add(installer);
    }
    return out;
  }
}

/// Windows 下「缺 DLL / DLL 位数不对」的典型退出码（按无符号值比较）。
const int statusDllNotFound = 0xC0000135;
const int statusInvalidImageFormat = 0xC000007B;
const int statusDllInitFailed = 0xC0000142;

/// 把 Dart 进程可能给出的有符号退出码转成无符号 32 位。
int _u32(int code) => code & 0xFFFFFFFF;

/// 根据退出码 + 日志文本推断缺失的前置组件；没有明确证据返回 null。
///
/// [exitCode] 是 [GameResult.exitCode]，[log] 是启动日志尾部。
PrereqHint? detectMissingPrereq(int exitCode, String log) {
  final lower = log.toLowerCase();
  final u = _u32(exitCode);

  // 1) 日志里出现明确的 DLL 名 → 直接定位组件。
  for (final comp in kPrereqComponents) {
    for (final dll in comp.dllHints) {
      if (lower.contains(dll)) {
        return PrereqHint(comp, '日志中出现 $dll', matchedDlls: [dll]);
      }
    }
  }

  // 2) 退出码 0xC0000135（缺 DLL）但日志没写 DLL 名 → 最常见是 VC++ 运行库。
  if (u == statusDllNotFound) {
    return PrereqHint(
      kPrereqComponents[0],
      '退出码 0xC0000135（找不到必要的 DLL）',
    );
  }
  // 3) 0xC000007B（映像格式错误）→ 32/64 位混用，优先提示 VC++ 两版都装。
  if (u == statusInvalidImageFormat) {
    return PrereqHint(
      kPrereqComponents[0],
      '退出码 0xC000007B（32/64 位组件混用）',
    );
  }

  return null;
}

/// 退出码是否属于「前置组件缺失」类（用于崩溃原因归类）。
bool isPrereqExitCode(int exitCode) {
  final u = _u32(exitCode);
  return u == statusDllNotFound ||
      u == statusInvalidImageFormat ||
      u == statusDllInitFailed;
}
