/// API Key 安全存储测试：明文迁移、内存实现读写、占位符不误判。
///
/// 契约已收敛为「一个 Key 打穿所有模型」：写入只走主槽位，`apiKeys` 恒为 0/1 个，
/// 老槽位只保留读取兼容（不无声删掉用户以前存的东西）。
library;

import 'package:mc_localizer_flutter/core/api_key_store.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:test/test.dart';

void main() {
  test('内存实现读写与清空', () async {
    final store = MemoryApiKeyStore();
    await store.write(kPrefPrimary, 'sk-1');
    await store.write(kPrefExtra, 'sk-2,sk-3');
    expect(store.peek(kPrefPrimary), 'sk-1');
    expect(store.peek(kPrefExtra), 'sk-2,sk-3');
    await store.write(kPrefPrimary, ''); // 空值等于删除
    expect(store.peek(kPrefPrimary), isNull);
    await store.write(kPrefExtra, 'x');
    await store.clear();
    expect(store.peek(kPrefExtra), isNull);
  });

  test('老配置明文 Key 迁移到凭据库并清空内存', () async {
    final store = MemoryApiKeyStore();
    final cfg = AppConfig(dataDir: '.');
    cfg.engine.apiKey = 'sk-LEGACY';
    cfg.extraApiKeys = 'sk-A,sk-B';
    cfg.verifyApiKey = 'sk-V';

    final moved = await store.migrateLegacy(cfg);
    expect(moved, isTrue);
    expect(store.peek(kPrefPrimary), 'sk-LEGACY');
    expect(store.peek(kPrefExtra), 'sk-A,sk-B');
    expect(store.peek(kPrefVerify), 'sk-V');
    expect(cfg.engine.apiKey, isEmpty);
    expect(cfg.extraApiKeys, isEmpty);
    expect(cfg.verifyApiKey, isEmpty);
  });

  test('明文图像 Key 也必须迁移：漏迁会被占位符覆盖成永久丢失', () async {
    final store = MemoryApiKeyStore();
    final cfg = AppConfig(dataDir: '.');
    cfg.engine.apiKey = 'sk-LEGACY';
    cfg.imageApiKey = 'sk-IMG';

    final moved = await store.migrateLegacy(cfg);
    expect(moved, isTrue);
    expect(store.peek(kPrefPrimary), 'sk-LEGACY');
    expect(store.peek(kPrefImageApi), 'sk-IMG', reason: '图像槽不能漏迁移');
    expect(cfg.imageApiKey, isEmpty);
  });

  test('已是占位符的配置不被重复迁移', () async {
    final store = MemoryApiKeyStore();
    final cfg = AppConfig(dataDir: '.');
    cfg.engine.apiKey = kKeyPlaceholder;
    expect(await store.migrateLegacy(cfg), isFalse);
    expect(store.peek(kPrefPrimary), isNull);
  });

  test('load 从凭据库注入到内存 cfg', () async {
    final store = MemoryApiKeyStore();
    await store.write(kPrefPrimary, 'sk-LOADED');
    await store.write(kPrefExtra, 'sk-X');
    final cfg = AppConfig(dataDir: '.');
    await store.load(cfg);
    expect(cfg.engine.apiKey, 'sk-LOADED');
    // 老字段仍注入（兼容），但轮询池已下线：只剩一把。
    expect(cfg.extraApiKeys, 'sk-X');
    expect(cfg.apiKeys, ['sk-LOADED']);
  });

  test('saveApiKeys 只写主槽位（一个 Key 全系统共用）', () async {
    final previous = ApiKeyStore.instance;
    final store = MemoryApiKeyStore();
    ApiKeyStore.instance = store;
    addTearDown(() => ApiKeyStore.instance = previous);
    final cfg = AppConfig(dataDir: '.');
    cfg.engine.apiKey = 'sk-P';
    cfg.extraApiKeys = 'sk-E';
    cfg.verifyApiKey = 'sk-V';
    cfg.imageApiKey = 'sk-I';
    await saveApiKeys(cfg);
    expect(store.peek(kPrefPrimary), 'sk-P');
    expect(store.peek(kPrefExtra), isNull);
    expect(store.peek(kPrefVerify), isNull);
    expect(store.peek(kPrefImageApi), isNull);
  });

  test('apiKeys 恒为 0 或 1 个：不会因为老配置里的轮询池变长', () async {
    final cfg = AppConfig(dataDir: '.');
    expect(cfg.apiKeys, isEmpty);
    cfg.engine.apiKey = '  sk-SOLO  ';
    cfg.extraApiKeys = 'a,b,c';
    expect(cfg.apiKeys, ['sk-SOLO']);
  });
}
