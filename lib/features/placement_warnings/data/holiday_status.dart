import 'package:supabase_flutter/supabase_flutter.dart';

/// Whether [userId] is on a holiday without placement prep now: their open
/// `student_holidays` row (ended_on null) has keep_prep false. Throws when it
/// cannot be read.
Future<bool> loadHolidayWithoutPrep(
  SupabaseClient client,
  String userId,
) async {
  final row = await client
      .from('student_holidays')
      .select('keep_prep')
      .eq('user_id', userId)
      .isFilter('ended_on', null)
      .maybeSingle();
  return row != null && row['keep_prep'] == false;
}
