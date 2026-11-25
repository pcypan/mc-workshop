/// config.json 里 apiKey 类字段的占位值——表示"真实值存放在系统凭据库"。
/// 云同步/配置备份/诊断包看到这个字符串时不会误以为拿到了密钥。
///
/// 单独成文件是为了让 AppConfig 不依赖 flutter_secure_storage：
/// 大量纯 Dart 测试直接 new AppConfig()，不能拉进 platform channel。
const String kKeyPlaceholder = '@secure-store';
