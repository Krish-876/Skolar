import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/placement_warning_plan.dart';

/// What the phone remembers between app opens, for one student.
class PlacementWarningState {
  final String userId;
  final SavedForecast? forecast;

  /// The last answer to "on a holiday without prep?"; null if never read.
  final bool? holidayWithoutPrep;

  /// When each scheduled notification rings, by notification id.
  final Map<int, DateTime> planned;

  const PlacementWarningState({
    required this.userId,
    this.forecast,
    this.holidayWithoutPrep,
    this.planned = const {},
  });

  PlacementWarningState withPlanned(Map<int, DateTime> planned) =>
      PlacementWarningState(
        userId: userId,
        forecast: forecast,
        holidayWithoutPrep: holidayWithoutPrep,
        planned: planned,
      );
}

/// Keeps [PlacementWarningState] on this device. When the last notification
/// rang is kept apart from it and outlives a sign-out: it says nothing about
/// the account, and signing out and in again must not allow a second one in
/// the same week. Everything may throw.
class PlacementWarningStore {
  const PlacementWarningStore();

  static const _stateKey = 'placement_warnings_state';
  static const _lastShownKey = 'placement_warnings_last_shown';

  /// Null when nothing usable is saved.
  Future<PlacementWarningState?> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_stateKey);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return PlacementWarningState(
        userId: json['userId'] as String,
        forecast: SavedForecast.fromJson(json['forecast']),
        holidayWithoutPrep: json['holidayWithoutPrep'] as bool?,
        planned: {
          for (final e in (json['planned'] as Map<String, dynamic>).entries)
            int.parse(e.key): DateTime.fromMillisecondsSinceEpoch(
              e.value as int,
            ),
        },
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> save(PlacementWarningState state) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
      _stateKey,
      jsonEncode({
        'userId': state.userId,
        'forecast': state.forecast?.toJson(),
        'holidayWithoutPrep': state.holidayWithoutPrep,
        'planned': {
          for (final e in state.planned.entries)
            '${e.key}': e.value.millisecondsSinceEpoch,
        },
      }),
    );
    if (!saved) throw StateError('could not save placement warnings');
  }

  Future<void> clear() async =>
      (await SharedPreferences.getInstance()).remove(_stateKey);

  Future<DateTime?> lastShownAt() async {
    final at = (await SharedPreferences.getInstance()).getInt(_lastShownKey);
    return at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
  }

  Future<void> saveLastShownAt(DateTime at) async =>
      (await SharedPreferences.getInstance()).setInt(
        _lastShownKey,
        at.millisecondsSinceEpoch,
      );
}
