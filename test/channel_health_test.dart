/// 批次级通道健康：连续失败熔断、成功清零、探测归并。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/launcher/channel_health.dart';

void main() {
  tearDown(resetHttpClientFactory);

  test('URL 归并到同一条通道', () {
    expect(
      ChannelHealth.channelOf('https://bmclapi2.bangbang93.com/maven/x.jar'),
      'bmclapi',
    );
    expect(
      ChannelHealth.channelOf('https://edge.forgecdn.net/files/1/2.jar'),
      'forgecdn',
    );
    expect(
      ChannelHealth.channelOf('https://api.curseforge.com/v1/mods/1'),
      'cf-api',
    );
    expect(
      ChannelHealth.channelOf('https://piston-meta.mojang.com/v.json'),
      'mojang',
    );
  });

  test('同一通道连续三次失败才禁用', () {
    final h = ChannelHealth();
    const url = 'https://edge.forgecdn.net/files/1/2.jar';
    h.fail(url);
    h.fail(url);
    expect(h.isDisabled(url), isFalse);
    h.fail(url);
    expect(h.isDisabled(url), isTrue);
    expect(h.disabledChannels, contains('forgecdn'));
  });

  test('中间成功一次就清零，不会误熔断', () {
    final h = ChannelHealth();
    const url = 'https://edge.forgecdn.net/files/1/2.jar';
    h.fail(url);
    h.fail(url);
    h.ok(url);
    h.fail(url);
    h.fail(url);
    expect(h.isDisabled(url), isFalse);
  });

  test('probe 把 200 记为成功、429 记为失败', () async {
    setHttpClientFactoryForTesting(
      () => MockClient((req) async {
        if (req.url.host.contains('bad')) {
          return http.Response('', 429);
        }
        return http.Response('', 200);
      }),
    );
    final h = ChannelHealth();
    await h.probe(['https://good.test/a.jar', 'https://bad.test/a.jar']);
    expect(h.successes['good.test'], 1);
    expect(h.consecutiveFailures['bad.test'], 1);
    expect(h.isDisabled('https://bad.test/a.jar'), isFalse);
  });

  test('describe 在有禁用通道时给出可读文案', () {
    final h = ChannelHealth();
    const url = 'https://edge.forgecdn.net/files/1/2.jar';
    h.fail(url);
    h.fail(url);
    expect(h.describe(), '通道正常');
    h.fail(url);
    expect(h.describe(), contains('forgecdn'));
  });
}
