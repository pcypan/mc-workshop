/// 内存分配建议：按实例的模组数量给出一个「够用但不浪费」的 -Xmx。
///
/// 纯函数、不读磁盘/不读系统信息，便于单测。设计依据：
/// - 原版 1.20+ 在 2GB 内可稳定运行，但留余量给资源包/光影 → 底 2048；
/// - 每个 mod 平均常驻 15–30MB（含 mixin/注册表/贴图），按 40MB 粗算；
/// - 分档取整、对齐到 512MB，避免给玩家一个「6016」这种怪数字；
/// - 上限 16384（再高对客户端收益递减，且大堆 GC 停顿变长）。
/// 调用方拿到值后仍应结合物理内存限制（见 [clampToPhysical]）。
library;

/// 按模组数推荐最大内存（MB）。[modCount] ≤ 0 视作原版。
int recommendMemoryMb({required int modCount}) {
  final n = modCount < 0 ? 0 : modCount;
  int raw;
  if (n == 0) {
    raw = 2048;
  } else if (n <= 20) {
    raw = 3072;
  } else if (n <= 80) {
    raw = 4096;
  } else if (n <= 150) {
    raw = 6144;
  } else if (n <= 250) {
    raw = 8192;
  } else if (n <= 400) {
    raw = 10240;
  } else {
    raw = 12288;
  }
  return _align512(raw).clamp(2048, 16384);
}

/// 已知物理内存时收一下上限：给系统和其它程序留 30%，且至少留 2GB。
/// [physicalMb] ≤ 0 表示未知，原样返回。
int clampToPhysical(int wantMb, int physicalMb) {
  if (physicalMb <= 0) return wantMb;
  final byRatio = (physicalMb * 0.7).round();
  final byHeadroom = physicalMb - 2048;
  final cap = byRatio < byHeadroom ? byRatio : byHeadroom;
  if (cap <= 0) return wantMb;
  return wantMb > cap ? _align512(cap) : wantMb;
}

int _align512(int mb) => ((mb + 511) ~/ 512) * 512;
