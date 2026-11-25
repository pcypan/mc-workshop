/// 可靠地在系统默认浏览器打开网页。
///
/// 背景：Windows 上 `Process.start('explorer', [url])` 并不总能打开浏览器——
/// 当 url 带 `?a=1&b=2` 这类查询串、或 shell 关联异常时，explorer 会把它
/// 当成**本地路径**，结果弹出文件资源管理器而不是网页。用户因此反馈
/// 「点 MC百科结果跳到文件夹」。
///
/// 安全约束（2026-11-25 命令注入修复）：
/// 早期用 `cmd /c start "" <url>`，`cmd.exe` 会解析 URL 里的 `& | ^ %`
/// 等元字符。Dart 的 Process.start 只在参数含空格时自动加引号，不含空格
/// 的 URL（如 `https://x/?a=1&calc`）被原样交给 cmd，`&` 变成命令分隔符，
/// 实测可执行任意命令。外部 API 返回的 pageUrl / version.json 的 url 都是
/// 攻击者可控输入，因此改为直接调用 Win32 `ShellExecuteW`：URL 作为独立
/// 字符串参数传给系统 shell，完全不经过命令行解析，元字符无任何意义。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

/// 是否为可交给浏览器打开的 http(s) 地址。
///
/// 大小写不敏感，避免 `HTTPS://...` 被误判而"点击没反应"。
bool isHttpUrl(String url) {
  final lower = url.trim().toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

/// Windows：用 ShellExecuteW("open", url, ...) 交给系统关联程序打开。
/// URL 是独立的 UTF-16 字符串参数，不经过 cmd 解析，天然免疫命令注入。
void _openWindows(String url) {
  final op = 'open'.toNativeUtf16();
  final file = url.toNativeUtf16();
  try {
    // hwnd=0, lpOperation=open, lpFile=url, lpParameters=null, lpDirectory=null
    win32.ShellExecute(0, op, file, nullptr, nullptr, win32.SW_SHOWNORMAL);
  } finally {
    malloc.free(op);
    malloc.free(file);
  }
}

/// 在系统默认浏览器打开 [url]；非 http(s) 地址静默忽略。
///
/// Windows：`ShellExecuteW(open, url)`；macOS：`open <url>`；
/// 其他平台：`xdg-open <url>`（这两个平台也是结构化参数，不经 shell）。
/// 打开失败只吞掉异常，不影响调用方状态。
Future<void> openWebUrl(String url) async {
  final u = url.trim();
  if (!isHttpUrl(u)) return;
  try {
    if (Platform.isWindows) {
      _openWindows(u);
    } else if (Platform.isMacOS) {
      await Process.start('open', [u]);
    } else {
      await Process.start('xdg-open', [u]);
    }
  } catch (_) {
    // 打开浏览器失败不影响面板状态。
  }
}
