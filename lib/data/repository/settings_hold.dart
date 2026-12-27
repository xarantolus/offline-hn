import 'package:offline_hn/data/api/lobsters_client.dart';
import 'package:offline_hn/data/model/settings.dart';
import 'package:offline_hn/data/repository/settings_store.dart';

/// Kept with the settings, so the app and its background updates share it.
class SettingsHold implements RequestHold {
  const SettingsHold(this._settings);

  final SettingsStore _settings;

  @override
  Future<DateTime?> until() => _settings.read(Settings.lobstersHoldUntil);

  @override
  Future<void> holdUntil(DateTime time) =>
      _settings.set(Settings.lobstersHoldUntil, time);
}
