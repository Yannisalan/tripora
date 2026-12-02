import 'dart:convert';

/// What part of a stored itinerary the app cannot display.
///
/// Only entries that are present in the itinerary but in a shape the
/// screens cannot read are counted. Nothing is guessed:
/// - The expected number of days is NOT inferred from the trip dates. The
///   backend enforces "one day per date" only when it generates. Stored
///   trips (older ones, for example) are not re-validated, so a date-based
///   count could raise false warnings.
/// - Optional fields (title, date, time, description, category, location)
///   are never counted. The screens already have fallbacks for them.
/// - A day without an `activities` key is an empty day, not a broken one.
class ItineraryIntegrity {
  const ItineraryIntegrity({
    this.unreadableDays = 0,
    this.unreadableActivities = 0,
    this.unreadableItinerary = false,
  });

  /// Day entries that are not readable objects.
  final int unreadableDays;

  /// Activity entries (inside readable days) that are not readable objects,
  /// or an `activities` value that is present but not a list.
  final int unreadableActivities;

  /// The whole itinerary value was present but could not be read at all
  /// (e.g. a non-empty string that is not a JSON list).
  final bool unreadableItinerary;

  bool get hasProblems =>
      unreadableItinerary || unreadableDays > 0 || unreadableActivities > 0;

  /// Inspects an itinerary as stored on the trip: a list, a JSON string of
  /// a list, null or empty.
  static ItineraryIntegrity inspect(Object? raw) {
    if (raw == null) return const ItineraryIntegrity();

    if (raw is String) {
      if (raw.trim().isEmpty) return const ItineraryIntegrity();
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) return _inspectList(decoded);
      } catch (_) {
        // Falls through: present but unreadable.
      }
      return const ItineraryIntegrity(unreadableItinerary: true);
    }

    if (raw is List) return _inspectList(raw);

    return const ItineraryIntegrity(unreadableItinerary: true);
  }

  static ItineraryIntegrity _inspectList(List<dynamic> days) {
    var badDays = 0;
    var badActivities = 0;

    for (final day in days) {
      final map = _asStringMap(day);
      if (map == null) {
        badDays++;
        continue;
      }

      if (!map.containsKey('activities') || map['activities'] == null) {
        continue;
      }

      final activities = map['activities'];
      if (activities is! List) {
        // Present but not a list: this day's activities cannot be shown.
        badActivities++;
        continue;
      }

      for (final activity in activities) {
        if (_asStringMap(activity) == null) badActivities++;
      }
    }

    return ItineraryIntegrity(
      unreadableDays: badDays,
      unreadableActivities: badActivities,
    );
  }

  /// Same conversion the screens use (`Map<String, dynamic>.from`).
  static Map<String, dynamic>? _asStringMap(Object? value) {
    if (value is! Map) return null;
    try {
      return Map<String, dynamic>.from(value);
    } catch (_) {
      return null;
    }
  }
}
