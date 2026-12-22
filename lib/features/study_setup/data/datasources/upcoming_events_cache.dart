import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/entities/study_setup.dart';
import '../../domain/entities/upcoming_event.dart';

const _prefix = 'upcoming_events_';

typedef SavedEvents = ({UpcomingEvents data, DateTime savedAt});

/// The last successfully loaded events, per user, so the dashboard can still
/// show them when a refresh fails. Storage problems are never fatal.
class UpcomingEventsCache {
  const UpcomingEventsCache();

  /// [stillSignedIn] is checked right before writing, so a load that finishes
  /// after sign-out cannot put the events back.
  Future<void> save(
    String userId,
    UpcomingEvents data,
    DateTime savedAt, {
    required bool Function() stillSignedIn,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!stillSignedIn()) return;
      await prefs.setString(
        '$_prefix$userId',
        jsonEncode({
          'savedAt': savedAt.toIso8601String(),
          'hasPast': data.hasPast,
          'events': [
            for (final e in data.events)
              {
                'title': e.title,
                'subtitle': e.subtitle,
                'date': plainDate(e.date),
                'type': e.type.name,
                'sourceId': e.sourceId,
              },
          ],
        }),
      );
    } catch (e) {
      debugPrint('could not save upcoming events: $e');
    }
  }

  /// Null when nothing usable has been saved.
  Future<SavedEvents?> load(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefix$userId');
      if (raw == null) return null;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return (
        data: (
          hasPast: json['hasPast'] as bool,
          events: [
            for (final e in json['events'] as List)
              UpcomingEvent(
                title: e['title'] as String,
                subtitle: e['subtitle'] as String,
                date: DateTime.parse(e['date'] as String),
                type: UpcomingEventType.values.byName(e['type'] as String),
                sourceId: e['sourceId'] as String,
              ),
          ],
        ),
        savedAt: DateTime.parse(json['savedAt'] as String),
      );
    } catch (e) {
      debugPrint('could not read saved upcoming events: $e');
      return null;
    }
  }

  Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys().toList()) {
        if (key.startsWith(_prefix)) await prefs.remove(key);
      }
    } catch (e) {
      debugPrint('could not clear saved upcoming events: $e');
    }
  }
}

/// Removes the saved events on any sign-out, including an expired session.
StreamSubscription<AuthState> clearSavedEventsOnSignOut(
  Stream<AuthState> changes, [
  UpcomingEventsCache cache = const UpcomingEventsCache(),
]) => changes.listen((state) {
  if (state.event == AuthChangeEvent.signedOut) cache.clear();
}, onError: (_) {});
