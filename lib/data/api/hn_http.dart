import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:offline_hn/data/api/named_client.dart';

class HnApiException implements Exception {
  const HnApiException(
    this.uri, {
    this.statusCode,
    this.cause,
    this.headers = const {},
  });

  final Uri uri;
  final int? statusCode;
  final Object? cause;

  /// Of the response, names in lower case.
  final Map<String, String> headers;

  bool get isNotFound => statusCode == 404;

  @override
  String toString() => 'HnApiException($uri, status: $statusCode, $cause)';
}

class HnHttp {
  HnHttp({http.Client? client, this.timeout = const Duration(seconds: 15)})
    : _client = NamedClient(client);

  final http.Client _client;
  final Duration timeout;

  Future<Object?> getJson(Uri uri) async {
    final http.Response response;
    try {
      response = await _client.get(uri).timeout(timeout);
    } on Exception catch (e) {
      throw HnApiException(uri, cause: e);
    }
    if (response.statusCode != 200) {
      throw HnApiException(
        uri,
        statusCode: response.statusCode,
        headers: response.headers,
      );
    }
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException catch (e) {
      throw HnApiException(uri, statusCode: response.statusCode, cause: e);
    }
  }

  void close() => _client.close();
}
