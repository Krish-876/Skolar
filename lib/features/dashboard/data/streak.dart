/// Consecutive active days ending today, or yesterday while today has no
/// session yet, so a streak ends only after a full missed day.
///
/// [activeDays] are local calendar dates at midnight, and [from] is the oldest
/// day that was loaded. A weekday with a 0-minute target in [weekMinutes]
/// (keyed like [DateTime.weekday]) is a rest day: it neither breaks the streak
/// nor adds to it. With no [weekMinutes], every day is a normal day.
int currentStreak({
  required Set<DateTime> activeDays,
  required DateTime today,
  required DateTime from,
  Map<int, int>? weekMinutes,
}) {
  var streak = 0;
  for (
    var day = today;
    !day.isBefore(from);
    day = DateTime(day.year, day.month, day.day - 1)
  ) {
    if (weekMinutes?[day.weekday] == 0) continue;
    if (activeDays.contains(day)) {
      streak++;
    } else if (day != today) {
      break;
    }
  }
  return streak;
}
