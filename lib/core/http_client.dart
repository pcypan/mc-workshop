/// 可注入的 HTTP 客户端工厂。
///
/// 生产路径：[newHttpClient] 返回一个普通的 [http.Client]，行为与原貌一致。
/// 测试路径：[setHttpClientFactoryForTesting] 注入一个返回假 client（如 MockClient）
/// 的工厂，使网络解析逻辑无需真实联网即可测试。
///
/// 这是一个进程级全局变量，只应在测试环境（setUp）中替换，并在 tearDown 中
/// 通过 [resetHttpClientFactory] 还原，避免测试间相互污染。
library;

import 'package:http/http.dart' as http;

/// 当前使用的 client 工厂。默认每次新建一个独立 client。
http.Client Function() _factory = () => http.Client();

/// 新建一个 HTTP client（走当前工厂）。
http.Client newHttpClient() => _factory();

/// 仅供测试：替换 client 工厂。
void setHttpClientFactoryForTesting(http.Client Function() factory) {
  _factory = factory;
}

/// 仅供测试：还原为默认工厂。
void resetHttpClientFactory() {
  _factory = () => http.Client();
}
