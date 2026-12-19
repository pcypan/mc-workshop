import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/api_key_store.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';

void main() {
  late MemoryApiKeyStore store;
  late AppConfig cfg;

  setUp(() {
    store = MemoryApiKeyStore();
    ApiKeyStore.instance = store;
    cfg = AppConfig(dataDir: 'build/api_key_save_test');
    cfg.engine.apiKey = 'sk-primary';
    // 老配置里可能还残留这三个字段：保存时必须忽略它们。
    cfg.extraApiKeys = 'sk-extra1\nsk-extra2';
    cfg.verifyApiKey = 'sk-verify';
    cfg.imageApiKey = 'sk-image';
  });

  group('API Key 保存必须回读确认', () {
    test('只有一把 Key：保存只写主槽位，其余三个老槽位不再写入', () async {
      final ok = await saveApiKeys(cfg);
      expect(ok, isTrue);
      expect(store.peek(kPrefPrimary), 'sk-primary');
      expect(store.peek(kPrefExtra), isNull);
      expect(store.peek(kPrefVerify), isNull);
      expect(store.peek(kPrefImageApi), isNull);
    });

    test('老槽位仍可读回（迁移兼容），但不影响统一入口', () async {
      await store.write(kPrefImageApi, 'sk-image-loaded');
      await store.write(kPrefPrimary, 'sk-main');
      final fresh = AppConfig(dataDir: 'build/api_key_save_test');
      await store.load(fresh);
      // 字段被注入，只是为了「不无声删掉用户以前存的东西」。
      expect(fresh.imageApiKey, 'sk-image-loaded');
      // 真正发请求用的仍然是唯一那把 Key。
      expect(fresh.effectiveImageApiKey, 'sk-main');
      expect(fresh.effectiveVerifyApiKey, 'sk-main');
      expect(fresh.apiKeys, ['sk-main']);
    });

    test('凭据库失败时返回 false，调用方据此不写占位符（不丢 Key）', () async {
      store.failWrites = true;
      final ok = await saveApiKeys(cfg);
      expect(ok, isFalse);
      // 关键：返回 false 让调用方跳过 saveConfig，
      // 内存里的 Key 仍在，用户可重试；config.json 不会被占位符覆盖。
      expect(cfg.engine.apiKey, 'sk-primary');
    });

    test('严格写入单槽位：空值删除也算成功', () async {
      expect(await store.writeStrict(kPrefPrimary, ''), isTrue);
      expect(store.peek(kPrefPrimary), isNull);
    });
  });
}
