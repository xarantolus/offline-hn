import 'dart:async';

import 'package:offline_hn/data/api/endpoints.dart';
import 'package:offline_hn/data/api/hn_http.dart';
import 'package:offline_hn/data/model/item_ids.dart';

/// Remembers, across processes, until when a site asked not to be called.
abstract interface class RequestHold {
  Future<DateTime?> until();

  Future<void> holdUntil(DateTime time);
}

/// Lobsters is a small site run by volunteers: one request at a time with a
/// pause between them, and none at all after it says "too many requests"
/// until the time it names.
class LobstersClient {
  LobstersClient(
    this._http,
    this._hold, {
    this.pause = const Duration(seconds: 3),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const _headers = {
    'User-Agent': 'OfflineHN (+https://github.com/xarantolus/offline-hn)',
  };
  static const _defaultHold = Duration(minutes: 10);
  static const _longestHold = Duration(days: 1);

  final HnHttp _http;
  final RequestHold _hold;
  final Duration pause;
  final DateTime Function() _clock;
  Future<void> _turn = Future.value();

  Future<Object?> frontPage(int page) =>
      _get(HnEndpoints.lobstersFrontPage(page));

  /// Null when the story does not exist (any more).
  Future<Object?> story(LobstersStoryId id) async {
    try {
      return await _get(HnEndpoints.lobstersStory(id));
    } on HnApiException catch (e) {
      if (e.isNotFound) return null;
      rethrow;
    }
  }

  Future<Object?> _get(Uri uri) async {
    final previous = _turn;
    final done = Completer<void>();
    _turn = done.future;
    await previous;
    var asked = false;
    try {
      final held = await _hold.until();
      if (held != null && _clock().isBefore(held)) {
        throw HnApiException(uri, statusCode: 429, cause: 'asked to wait');
      }
      asked = true;
      return await _http.getJson(uri, headers: _headers);
    } on HnApiException catch (e) {
      if (asked && e.statusCode == 429) {
        await _hold.holdUntil(holdEnd(e.headers, _clock()));
      }
      rethrow;
    } finally {
      if (asked) {
        Timer(pause, done.complete);
      } else {
        done.complete();
      }
    }
  }

  /// When requests may start again. `RateLimit-Reset` is documented as
  /// seconds to wait but sent as a time since 1970, so both are read.
  static DateTime holdEnd(Map<String, String> headers, DateTime now) {
    final value = int.tryParse(
      headers['ratelimit-reset'] ?? headers['retry-after'] ?? '',
    );
    final end = switch (value) {
      null || <= 0 => now.add(_defaultHold),
      > 1000000000 => DateTime.fromMillisecondsSinceEpoch(value * 1000),
      _ => now.add(Duration(seconds: value)),
    };
    final latest = now.add(_longestHold);
    if (!end.isAfter(now)) return now.add(_defaultHold);
    return end.isAfter(latest) ? latest : end;
  }
}
