import 'package:http/http.dart' as http;

/// Tells the services the app reads from who is asking and where to reach us.
class NamedClient extends http.BaseClient {
  NamedClient([http.Client? inner]) : _inner = inner ?? http.Client();

  static const userAgent =
      'OfflineHN (+https://github.com/xarantolus/offline-hn)';

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['User-Agent'] = userAgent;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
