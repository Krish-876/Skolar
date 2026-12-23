import 'package:Skolar/features/streak_lines/domain/streak_line.dart';

// The lines shipped with the app. New and topical lines can also come from
// the streak_lines table, without a release.
//
// Rules for every line (checked by test/features/streak_lines):
// - at most 80 characters, ids never change or get reused;
// - tease the habit, never the person: nothing about marks, CGPA,
//   intelligence, body, mental health, religion, caste, politics or
//   tragedies, and no swearing;
// - never say "day streak": it is already on the screen above the line.

StreakLine _g(String id, String text) => StreakLine(id, 'general', text);

StreakLine _m(int milestone, String id, String text) =>
    StreakLine(id, 'milestone_$milestone', text);

StreakLine _c(String id, String text) => StreakLine(id, 'comeback', text);

StreakLine _e(String id, String text) => StreakLine(id, 'exam', text);

StreakLine _t(String id, MonthDay from, MonthDay to, String text) =>
    StreakLine(id, 'topical', text, yearlyFrom: from, yearlyTo: to);

StreakLine _time(String tag, String id, String text) =>
    StreakLine(id, tag, text);

const _newYear = (MonthDay(12, 31), MonthDay(1, 3));
const _valentine = (MonthDay(2, 7), MonthDay(2, 14));
const _aprilFools = (MonthDay(4, 1), MonthDay(4, 1));
const _ipl = (MonthDay(3, 22), MonthDay(5, 31));
const _summer = (MonthDay(4, 15), MonthDay(6, 15));
const _monsoon = (MonthDay(7, 1), MonthDay(8, 31));
const _friendship = (MonthDay(8, 1), MonthDay(8, 7));
const _teachers = (MonthDay(9, 5), MonthDay(9, 5));
const _halloween = (MonthDay(10, 31), MonthDay(10, 31));
const _childrens = (MonthDay(11, 14), MonthDay(11, 14));
const _yearEnd = (MonthDay(12, 24), MonthDay(12, 30));

final List<StreakLine> bundledStreakLines = [
  // ── Milestones ─────────────────────────────────────────────────────────────
  _m(1, 'ms1_01', 'Every legend has an origin story. This is yours.'),
  _m(1, 'ms1_02', 'First order placed. Your streak is being prepared.'),
  _m(1, 'ms1_03', 'A streak is born. Mom is already showing it to relatives.'),
  _m(1, 'ms1_04', 'Day one done. Your streak has entered the chat.'),
  _m(3, 'ms3_01', 'Three days in. This is officially more than a phase.'),
  _m(3, 'ms3_02', 'The streak has unpacked its bags. It is staying.'),
  _m(3, 'ms3_03', 'Three days. That is a pattern. The court recognises it.'),
  _m(3, 'ms3_04', 'Three in a row. Your habits have started gossiping.'),
  _m(7, 'ms7_01', 'One whole week! Your streak just got its first fan club.'),
  _m(
    7,
    'ms7_02',
    'Seven days. The streak has stopped asking if you are serious.',
  ),
  _m(7, 'ms7_03', 'Week one delivered, zero delays. Five stars.'),
  _m(7, 'ms7_04', 'A full week. Mom wants to frame this.'),
  _m(
    14,
    'ms14_01',
    "Two weeks. This isn't a fling anymore, it's a relationship.",
  ),
  _m(
    14,
    'ms14_02',
    'Fourteen days. Your streak keeps a toothbrush at your place.',
  ),
  _m(
    14,
    'ms14_03',
    'Fortnight complete. News anchors are running out of words.',
  ),
  _m(
    14,
    'ms14_04',
    'Two weeks strong. The snooze button has filed a complaint.',
  ),
  _m(30, 'ms30_01', 'Thirty days. A whole month. Your streak wants a party.'),
  _m(30, 'ms30_02', 'One month in. This habit now pays rent in your routine.'),
  _m(
    30,
    'ms30_03',
    'A month! The delivery app calls you its most loyal customer.',
  ),
  _m(
    30,
    'ms30_04',
    "Month one done. Even the mess menu isn't this consistent.",
  ),
  _m(50, 'ms50_01', 'Fifty days. Half a century. The crowd is on its feet.'),
  _m(
    50,
    'ms50_02',
    'Fifty! Raise the bat, take a bow, then come back tomorrow.',
  ),
  _m(
    50,
    'ms50_03',
    'Fifty days in. The court declares you a habitual offender.',
  ),
  _m(
    50,
    'ms50_04',
    'Half-century up. The commentators have lost their voices.',
  ),
  _m(
    100,
    'ms100_01',
    'Triple digits. Your streak deserves a press conference.',
  ),
  _m(100, 'ms100_02', 'A century! Breaking news on every channel tonight.'),
  _m(100, 'ms100_03', 'A hundred days. Mom forwarded this to fourteen groups.'),
  _m(
    100,
    'ms100_04',
    "Hundred not out. The scoreboard can't believe it either.",
  ),
  _m(365, 'ms365_01', 'A whole year. Your streak deserves a birthday cake.'),
  _m(365, 'ms365_02', 'One full year, every single day. Standing ovation.'),
  _m(365, 'ms365_03', 'A year of showing up. This is now official lore.'),
  _m(
    365,
    'ms365_04',
    'Your streak just finished a lap around the sun with you.',
  ),

  // ── Comeback ───────────────────────────────────────────────────────────────
  _c('cb_01', "Look who's back. Your streak pretended not to care. It cared."),
  _c('cb_02', 'Breaking: comeback of the year. The crowd goes wild.'),
  _c('cb_03', 'Your streak saw you return and un-archived the chat.'),
  _c('cb_04', 'Second innings begins. The pitch is ready.'),
  _c('cb_05', 'Order placed again. Same customer, stronger intentions.'),
  _c('cb_06', "Mom says 'I knew you'd come back.' She always knows."),
  _c('cb_07', "The court grants a fresh start. Don't make it regret it."),
  _c('cb_08', 'Comeback arc loading. Main character energy detected.'),
  _c('cb_09', "You're back! Your streak got a haircut and a new attitude."),
  _c('cb_10', 'You came back. Unlike an ex, this one is good for you.'),
  _c('cb_11', 'New streak, who dis? Day {days} and counting.'),
  _c('cb_12', 'Reboot successful. All systems go.'),
  _c('cb_13', 'The old streak sends regards. This one plans to outlive it.'),
  _c('cb_14', 'Plot twist: the hero returns. Season 2 starts now.'),
  _c('cb_15', 'Restart button pressed. Respect for coming back.'),
  _c(
    'cb_16',
    "Every comeback starts somewhere. You're here. That's the hard part.",
  ),

  // ── Exam within a week ─────────────────────────────────────────────────────
  _e('ex_01', 'Exam soon. Your streak is your calmest friend right now.'),
  _e('ex_02', 'Exam week loading. Your streak is the hype squad.'),
  _e('ex_03', 'Countdown on. Your streak packed snacks for revision.'),
  _e('ex_04', 'Exam incoming. This is when the streak earns its keep.'),
  _e('ex_05', 'Breaking: exam spotted on the calendar. Student stays calm.'),
  _e('ex_06', 'Exam in a few days. Every session now is a small deposit.'),
  _e('ex_07', 'The exam is near. Your streak brought backup: you.'),
  _e('ex_08', "Exam week. The library called, it wants you. You're here."),
  _e('ex_09', 'Revision season. Your streak is out for express delivery.'),
  _e('ex_10', 'Court notice: exam scheduled. Defence: {days} days of prep.'),
  _e('ex_11', 'Exam soon. Highlighters ready, streak ready, you ready.'),
  _e('ex_12', 'The exam is coming. So are you, every day. Love that.'),
  _e('ex_13', 'Exam week. Even the mess uncle knows. Keep showing up.'),
  _e('ex_14', 'Exam countdown on. One day at a time, like always.'),
  _e('ex_15', "Exam near. Your streak says: 'we've trained for this.'"),
  _e('ex_16', 'Final stretch before the exam. Your streak is cheering loudly.'),
  _e('ex_17', 'Exam this week. The streak is doing warm-up stretches.'),

  // ── Topical, live on the same days every year ──────────────────────────────
  _t(
    'tp_newyear_01',
    _newYear.$1,
    _newYear.$2,
    'New year, same streak. Some resolutions do survive.',
  ),
  _t(
    'tp_newyear_02',
    _newYear.$1,
    _newYear.$2,
    'Your resolution is still alive. Historians are taking notes.',
  ),
  _t(
    'tp_valentine_01',
    _valentine.$1,
    _valentine.$2,
    "Valentine's week. Your streak is the most loyal date you've got.",
  ),
  _t(
    'tp_valentine_02',
    _valentine.$1,
    _valentine.$2,
    "Roses are red, your streak is still fed. Happy Valentine's week.",
  ),
  _t(
    'tp_aprilfools_01',
    _aprilFools.$1,
    _aprilFools.$2,
    'April Fools! Kidding. Your streak is real. Very real.',
  ),
  _t(
    'tp_aprilfools_02',
    _aprilFools.$1,
    _aprilFools.$2,
    'No prank today: your streak genuinely exists.',
  ),
  _t(
    'tp_ipl_01',
    _ipl.$1,
    _ipl.$2,
    'Cricket season. Your streak is batting through the powerplay.',
  ),
  _t(
    'tp_ipl_02',
    _ipl.$1,
    _ipl.$2,
    'Strategic timeout over. Your streak is back at the crease.',
  ),
  _t(
    'tp_ipl_03',
    _ipl.$1,
    _ipl.$2,
    'The only innings this season with no rain delay: your streak.',
  ),
  _t(
    'tp_summer_01',
    _summer.$1,
    _summer.$2,
    'Peak summer. Your streak is the only thing not melting.',
  ),
  _t(
    'tp_summer_02',
    _summer.$1,
    _summer.$2,
    'Mango season, and your streak is just as sweet.',
  ),
  _t(
    'tp_monsoon_01',
    _monsoon.$1,
    _monsoon.$2,
    "Monsoon's here. Rain can't wash this streak away.",
  ),
  _t(
    'tp_monsoon_02',
    _monsoon.$1,
    _monsoon.$2,
    'Rainy day vibes: chai, pakoras and an unbroken streak.',
  ),
  _t(
    'tp_friendship_01',
    _friendship.$1,
    _friendship.$2,
    'Friendship week. Your streak is the friend who never cancels.',
  ),
  _t(
    'tp_friendship_02',
    _friendship.$1,
    _friendship.$2,
    'Happy Friendship week to the one who always shows up: you.',
  ),
  _t(
    'tp_teachers_01',
    _teachers.$1,
    _teachers.$2,
    "Teachers' Day. Your profs would love this attendance.",
  ),
  _t(
    'tp_halloween_01',
    _halloween.$1,
    _halloween.$2,
    'Halloween. The scariest thing here is how consistent you are.',
  ),
  _t(
    'tp_childrens_01',
    _childrens.$1,
    _childrens.$2,
    "Children's Day. Your inner kid says: one more day, please!",
  ),
  _t(
    'tp_yearend_01',
    _yearEnd.$1,
    _yearEnd.$2,
    'Year-end mode on. Your streak is wrapping the year in style.',
  ),
  _t(
    'tp_yearend_02',
    _yearEnd.$1,
    _yearEnd.$2,
    'Last week of the year. Your streak refuses to go on holiday.',
  ),

  // ── Late night (11 PM to 4 AM) ─────────────────────────────────────────────
  _time(
    'late_night',
    'ln_01',
    "It's late. Your streak is proud, but your pillow misses you.",
  ),
  _time(
    'late_night',
    'ln_02',
    'Midnight study? The streak sees you. The bed is jealous.',
  ),
  _time(
    'late_night',
    'ln_03',
    'Night owl mode on. Streak saved. Now go to sleep.',
  ),
  _time(
    'late_night',
    'ln_04',
    'Breaking: student studies at night. Hostel corridor unsurprised.',
  ),
  _time(
    'late_night',
    'ln_05',
    'Late-night order delivered. Kitchen is closing, so should your eyes.',
  ),
  _time(
    'late_night',
    'ln_06',
    "Mom is asleep, so we'll say it: go to bed after this.",
  ),
  _time('late_night', 'ln_07', 'The moon clocked in. So did you. Respect.'),
  _time(
    'late_night',
    'ln_08',
    "Late-night thought: 'did I save my streak?' Yes. Sleep now.",
  ),
  _time(
    'late_night',
    'ln_09',
    'Your streak is a night owl too. But even owls rest.',
  ),
  _time(
    'late_night',
    'ln_10',
    'Night shift complete. Your streak says goodnight.',
  ),
  _time(
    'late_night',
    'ln_11',
    'Lights out in the hostel, but the streak is still on.',
  ),
  _time('late_night', 'ln_12', 'Midnight delivery: one streak, extra fresh.'),
  _time(
    'late_night',
    'ln_13',
    'Court adjourned for the night. Verdict: you showed up.',
  ),
  _time(
    'late_night',
    'ln_14',
    'The wifi is fast at night, and so is your progress.',
  ),
  _time(
    'late_night',
    'ln_15',
    "Clingy streak at night: 'stay up with me?' No. Sleep.",
  ),
  _time(
    'late_night',
    'ln_16',
    'After hours and still here. The streak is blushing.',
  ),

  // ── Early morning (4 AM to 8 AM) ───────────────────────────────────────────
  _time(
    'early_morning',
    'em_01',
    'Up before the sun? Your streak is impressed.',
  ),
  _time(
    'early_morning',
    'em_02',
    'Early bird gets the streak. Also the hot water in the hostel.',
  ),
  _time(
    'early_morning',
    'em_03',
    "Morning! The mess hasn't even opened and you're here.",
  ),
  _time(
    'early_morning',
    'em_04',
    'Sunrise delivery: one streak, freshly brewed.',
  ),
  _time(
    'early_morning',
    'em_05',
    'Breaking: student awake before 8 AM. Campus confused.',
  ),
  _time(
    'early_morning',
    'em_06',
    "Mom woke up and found you studying. She's telling everyone.",
  ),
  _time(
    'early_morning',
    'em_07',
    'The roosters are taking notes from you today.',
  ),
  _time(
    'early_morning',
    'em_08',
    'Morning chai and an unbroken streak. Perfect combo.',
  ),
  _time(
    'early_morning',
    'em_09',
    'You beat the alarm today. Snooze button in shambles.',
  ),
  _time(
    'early_morning',
    'em_10',
    'Early start. Your streak is still in its pyjamas.',
  ),
  _time(
    'early_morning',
    'em_11',
    'Dawn patrol complete. The streak salutes you.',
  ),
  _time(
    'early_morning',
    'em_12',
    'Good morning! Your streak was up waiting for you.',
  ),
  _time(
    'early_morning',
    'em_13',
    'First in line today. The streak loves an early customer.',
  ),
  _time(
    'early_morning',
    'em_14',
    'Court opens early for you: case dismissed, streak upheld.',
  ),
  _time(
    'early_morning',
    'em_15',
    "The campus is asleep. You're winning quietly.",
  ),
  _time(
    'early_morning',
    'em_16',
    'Morning person era unlocked. Who even are you?',
  ),

  // ── Monday ─────────────────────────────────────────────────────────────────
  _time(
    'monday',
    'mo_01',
    "Monday? Your streak doesn't believe in Monday blues.",
  ),
  _time('monday', 'mo_02', 'Mondays are hard. You showed up anyway. Legend.'),
  _time('monday', 'mo_03', 'New week, same loyal streak. Monday handled.'),
  _time('monday', 'mo_04', 'Breaking: student defeats Monday. More at eleven.'),
  _time('monday', 'mo_05', 'Monday delivery: one fresh week, streak included.'),
  _time(
    'monday',
    'mo_06',
    'Your streak survived the weekend. Monday is easy now.',
  ),
  _time(
    'monday',
    'mo_07',
    "Monday motivation: it's you. You're the motivation.",
  ),
  _time(
    'monday',
    'mo_08',
    'Mom says Mondays build character. You have plenty today.',
  ),
  _time('monday', 'mo_09', 'Monday court ruling: motion to slack denied.'),
  _time(
    'monday',
    'mo_10',
    'The week starts now. Your streak is already a step ahead.',
  ),
  _time('monday', 'mo_11', 'Monday lecture energy, but make it consistent.'),
  _time('monday', 'mo_12', 'Monday mood: shaky. Your streak: rock solid.'),
  _time('monday', 'mo_13', 'Monday came for your habits. Your habits won.'),
  _time('monday', 'mo_14', "Monday's here, and so are you. Good team."),
  _time(
    'monday',
    'mo_15',
    'First day of the week, {days} days on the streak. Easy math.',
  ),

  // ── Friday ─────────────────────────────────────────────────────────────────
  _time(
    'friday',
    'fr_01',
    'Friday! Weekend plans can wait for one more session.',
  ),
  _time('friday', 'fr_02', "TGIF: Thank goodness I'm focused."),
  _time(
    'friday',
    'fr_03',
    'Friday night plans: save the streak, then celebrate.',
  ),
  _time(
    'friday',
    'fr_04',
    'Breaking: student studies on a Friday. Friends demand answers.',
  ),
  _time(
    'friday',
    'fr_05',
    'Friday delivery: streak dropped off before the weekend rush.',
  ),
  _time(
    'friday',
    'fr_06',
    "It's Friday. Your streak is wearing its party clothes.",
  ),
  _time(
    'friday',
    'fr_07',
    'The weekend is almost here. Your streak is coming along.',
  ),
  _time(
    'friday',
    'fr_08',
    'Friday verdict: the week was yours. Court adjourned.',
  ),
  _time(
    'friday',
    'fr_09',
    'Friday feeling: your streak survived another week.',
  ),
  _time(
    'friday',
    'fr_10',
    'Mom says go out, but come back and save the streak tomorrow.',
  ),
  _time('friday', 'fr_11', 'End of the week, not the end of the streak.'),
  _time(
    'friday',
    'fr_12',
    "Friday flex: a streak that didn't take a single day off.",
  ),
  _time(
    'friday',
    'fr_13',
    'Fridays are for chilling, after the streak is safe.',
  ),
  _time(
    'friday',
    'fr_14',
    'Last lecture of the week? Your streak is still in class.',
  ),
  _time(
    'friday',
    'fr_15',
    "Friday's here. Your streak clocked in before the fun began.",
  ),

  // ── Weekend ────────────────────────────────────────────────────────────────
  _time(
    'weekend',
    'we_01',
    "Weekend? Your streak didn't get the memo, and that's great.",
  ),
  _time(
    'weekend',
    'we_02',
    'Saturday or Sunday, your streak never takes the day off.',
  ),
  _time(
    'weekend',
    'we_03',
    "Weekend study? The hostel is shocked. Your streak isn't.",
  ),
  _time('weekend', 'we_04', 'Lazy weekend, active streak. Balance.'),
  _time(
    'weekend',
    'we_05',
    'Breaking: student opens app on a weekend. Viral moment.',
  ),
  _time(
    'weekend',
    'we_06',
    'Weekend delivery: no extra charges for consistency.',
  ),
  _time(
    'weekend',
    'we_07',
    "Mom called. You said you were studying. This time it's true.",
  ),
  _time(
    'weekend',
    'we_08',
    'The weekend tried to tempt you. The streak held strong.',
  ),
  _time(
    'weekend',
    'we_09',
    'Sundays are for rest. And also for saving streaks.',
  ),
  _time(
    'weekend',
    'we_10',
    'Weekend court session: defendant found extremely consistent.',
  ),
  _time('weekend', 'we_11', "Brunch can wait. Your streak couldn't."),
  _time('weekend', 'we_12', 'Weekend mode: pyjamas on, streak on.'),
  _time(
    'weekend',
    'we_13',
    'Your friends are sleeping in. Your streak is winning.',
  ),
  _time(
    'weekend',
    'we_14',
    'No lectures today, but the streak still took attendance.',
  ),
  _time(
    'weekend',
    'we_15',
    'Two days off from classes. Zero days off from the streak.',
  ),

  // ── General ────────────────────────────────────────────────────────────────
  _g(
    'gen_001',
    'Your streak is out for delivery. Arriving tomorrow, same time.',
  ),
  _g('gen_002', 'Breaking: local student opens app again. Neighbours shocked.'),
  _g('gen_003', 'Order update: {days} days of consistency, packed with care.'),
  _g(
    'gen_004',
    "Your streak texted 'u up?' Of course you are. You always are.",
  ),
  _g('gen_005', "Sharma ji's son has competition now. It's you."),
  _g('gen_006', 'Court is in session. Verdict: guilty of showing up. Again.'),
  _g(
    'gen_007',
    "Your streak isn't clingy. It just needs you every single day.",
  ),
  _g('gen_008', 'Next stop: {next} days. Track your order daily.'),
  _g('gen_009', 'Attendance marked. Proxy not needed. Respect.'),
  _g('gen_010', 'This streak has better attendance than any 8 AM lecture.'),
  _g('gen_011', "Your streak changed its relationship status to 'committed'."),
  _g('gen_012', "Mom update: 'Beta, at least you're consistent.' High praise."),
  _g('gen_013', "Exclusive: streak refuses to break, credits 'loyal owner'."),
  _g('gen_014', 'Hot and fresh: {days} days, straight out of the oven.'),
  _g(
    'gen_015',
    "Your streak left you on read. Kidding. It's obsessed with you.",
  ),
  _g('gen_016', 'Objection overruled. The streak stays.'),
  _g('gen_017', "The mess menu changes daily. You, apparently, don't."),
  _g('gen_018', 'Your streak wants to meet your parents. Things are serious.'),
  _g('gen_019', "Rider is on the way with day {next}. Don't cancel the order."),
  _g('gen_020', "BREAKING: habit spotted in the wild. Experts say it's yours."),
  _g('gen_021', 'Your future self sent a thank-you note. Delivery: tomorrow.'),
  _g('gen_022', "Chai is optional. Showing up isn't. You get it."),
  _g('gen_023', 'Your streak cooked. You ate. Same time tomorrow?'),
  _g('gen_024', 'Plot twist: the main character keeps showing up.'),
  _g('gen_025', "Your streak misses you already. It's been two minutes."),
  _g('gen_026', 'Order confirmed: one more day. Please rate your experience.'),
  _g('gen_027', 'Hostel wifi: unreliable. You: suspiciously reliable.'),
  _g('gen_028', 'The jury has seen the evidence: {days} days. Case closed.'),
  _g('gen_029', 'Mom told the whole family group about this. No pressure.'),
  _g('gen_030', 'Streak: thriving. Snooze button: losing badly.'),
  _g(
    'gen_031',
    "The only thing in the hostel that's always on time: your streak.",
  ),
  _g('gen_032', "New message from your streak: 'see you tomorrow?'"),
  _g('gen_033', 'Breaking news: consistency is trending, and you started it.'),
  _g(
    'gen_034',
    "Your streak asked if you're free tomorrow. And the day after.",
  ),
  _g('gen_035', 'Package delivered: {days} days. Signed by: you.'),
  _g('gen_036', 'Mom asked what you did today. Finally, a good answer.'),
  _g(
    'gen_037',
    'The prosecution rests. The defendant is simply too consistent.',
  ),
  _g(
    'gen_038',
    'Your streak is like mess dal: always there, weirdly comforting.',
  ),
  _g('gen_039', "Your streak, like an ex: 'you always come back.' True."),
  _g(
    'gen_040',
    'Live update: student continues to show up. More updates daily.',
  ),
  _g('gen_041', "Your order of 'one more day' is being prepared."),
  _g('gen_042', 'Your professor would sign your attendance for this alone.'),
  _g('gen_043', 'Your streak is screenshotting this to show its friends.'),
  _g('gen_044', "Today's special: {days} days, with a side of discipline."),
  _g('gen_045', 'Breaking: snooze button files for unemployment.'),
  _g(
    'gen_046',
    'Your streak doodles your initials in its notebook. With hearts.',
  ),
  _g('gen_047', 'Mom compared you to no one today. Historic.'),
  _g('gen_048', 'Your Honour, the evidence speaks for itself: {days} days.'),
  _g('gen_049', "Delivery note: 'please leave the streak at the door. Daily.'"),
  _g('gen_050', 'Group project partners wish they were this reliable.'),
  _g('gen_051', "Your streak just liked your old photos. It's that attached."),
  _g('gen_052', 'Flash news: routine achieved. Chaos reportedly in decline.'),
  _g('gen_053', 'Streak update: still yours, still growing, still loyal.'),
  _g('gen_054', 'Running late? Not you. Not today. Not this streak.'),
  _g('gen_055', "Your streak has started calling you 'bestie'."),
  _g('gen_056', 'Mom made your favourite food. Coincidence? We think not.'),
  _g(
    'gen_057',
    "Court reporter's note: defendant smiled while being consistent.",
  ),
  _g('gen_058', 'Your next milestone is {next} days. Hang tight.'),
  _g('gen_059', 'Canteen samosas run out. Your streak never does.'),
  _g('gen_060', 'Your streak just put you on its close friends list.'),
  _g('gen_061', 'Ticker: STREAK +1. Market sentiment: very bullish.'),
  _g('gen_062', "Out for delivery: one tiny habit that's becoming a big one."),
  _g('gen_063', "Your streak asked us to remind you it's proud of you."),
  _g('gen_064', "Seniors talk about 'consistency'. You're actually doing it."),
  _g('gen_065', 'Objection! On the grounds that this streak is too strong.'),
  _g('gen_066', "Mom: 'Did you eat?' You: 'Yes, and I saved my streak.'"),
  _g('gen_067', 'This just in: tomorrow also wants to be part of the streak.'),
  _g(
    'gen_068',
    "Your streak got jealous when you opened another app. You're back.",
  ),
  _g('gen_069', 'Breaking: streak survives yet another day. Analysts stunned.'),
  _g('gen_070', 'Delivery partner rated you five stars for showing up.'),
  _g('gen_071', 'Your streak is the friend who never forgets to text back.'),
  _g('gen_072', "Mom has started calling you 'disciplined'. Write this down."),
  _g('gen_073', "Bail denied. This streak isn't going anywhere."),
  _g('gen_074', 'Attendance shortage? Never heard of her.'),
  _g('gen_075', 'Your streak just made you its lock screen.'),
  _g('gen_076', 'Headline: student does the thing, again. Readers delighted.'),
  _g('gen_077', 'Order status: {days} days delivered, zero cancellations.'),
  _g('gen_078', "If consistency had a fan club, you'd be president."),
  _g('gen_079', 'Your streak has a playlist named after you.'),
  _g('gen_080', "Mom: 'Who taught you this discipline?' You did. Take credit."),
  _g('gen_081', 'The judge wants an autograph. Unprofessional, but fair.'),
  _g('gen_082', 'Roommate still asleep. Your streak? Wide awake.'),
  _g('gen_083', 'Weather report: high chance of you showing up tomorrow.'),
  _g(
    'gen_084',
    "Your streak wrote a song about you. It's mostly the word 'stay'.",
  ),
  _g('gen_085', 'Live from campus: habit continues to dominate.'),
  _g('gen_086', 'Next milestone: {next} days. The rider has your location.'),
  _g('gen_087', "Your streak doesn't do 'it's complicated'. It does 'daily'."),
  _g('gen_088', "Mom's WhatsApp status is about your streak now. Probably."),
  _g('gen_089', 'Ruling: tomorrow is mandatory. No appeals.'),
  _g('gen_090', "Lab partners can't commit. Your streak can."),
  _g('gen_091', 'Your streak thinks about you a lot. Like, a lot a lot.'),
  _g('gen_092', "Breaking: 'just five minutes' turns into an actual habit."),
  _g('gen_093', 'Hot delivery: one more day, no extra charges.'),
  _g(
    'gen_094',
    "The canteen uncle would be proud. He doesn't know, but still.",
  ),
  _g('gen_095', 'Your streak is your most loyal follower. No bots.'),
  _g('gen_096', "Mom says you've changed. In a good way, for once."),
  _g('gen_097', "Witness testimony: 'they show up every single day.'"),
  _g('gen_098', "Your streak packed a lunch. It's here for the long haul."),
  _g('gen_099', "Exclusive interview: your streak says you're 'the one'."),
  _g('gen_100', 'Daily dose of discipline: delivered.'),
  _g('gen_101', 'Your streak just got a tattoo of the number {days}.'),
  _g('gen_102', 'The mess bell rang. The streak bell rang louder.'),
  _g('gen_103', 'Final verdict pending: it depends on tomorrow. No pressure.'),
  _g('gen_104', 'Your streak keeps your number on speed dial.'),
  _g('gen_105', "News flash: small steps still count. You're the proof."),
  _g('gen_106', 'Tracking: {days} days in transit. Next stop: {next}.'),
  _g('gen_107', "Mom called. She didn't even nag. Something's working."),
  _g('gen_108', "Your streak said 'I love you' first. Say it back tomorrow."),
  _g('gen_109', "Hostel noticeboard: 'Lost: excuses. Found: a streak.'"),
  _g('gen_110', 'The court thanks you for your continued cooperation.'),
  _g('gen_111', 'Your streak is now taller than your excuses.'),
  _g(
    'gen_112',
    'Breaking: procrastination reported missing. Nobody is looking.',
  ),
  _g('gen_113', 'Out for delivery: day {next}. Please keep the door open.'),
  _g('gen_114', 'Your streak is basically your hype person now.'),
  _g('gen_115', "Mom told aunty you're 'very focused these days'."),
  _g('gen_116', 'Committed relationship with a habit. Rare. Beautiful.'),
  _g('gen_117', 'Fact check: you showed up. Rating: true.'),
  _g('gen_118', 'Your streak booked a table for tomorrow. Party of one.'),
  _g('gen_119', 'Some people collect stamps. You collect days.'),
  _g('gen_120', 'This streak has seen things. Mostly you showing up.'),
  _g('gen_121', "Kitchen update: 'this customer again? We love them.'"),
  _g('gen_122', "Your streak brought flowers. It's that kind of day."),
  _g('gen_123', "Mom's verdict: 'Good. Now drink some water.'"),
  _g('gen_124', 'Case file updated: {days} days of evidence and counting.'),
  _g('gen_125', "Campus rumour: someone here is super consistent. It's you."),
  _g(
    'gen_126',
    "Your streak won't stop talking about you. It's a little much.",
  ),
  _g('gen_127', 'Breaking: tomorrow is already booked. By you.'),
  _g('gen_128', 'Your consistency just got a promotion.'),
  _g('gen_129', 'Delivery delayed? Not this one. On time, as always.'),
  _g(
    'gen_130',
    "Your streak and your alarm have a group chat. You're the topic.",
  ),
  _g('gen_131', "Mom asked 'what's a streak?' You explained for an hour."),
  _g('gen_132', 'Appeal rejected: you are, in fact, very consistent.'),
  _g(
    'gen_133',
    "{name}, your streak just called. It says you're its favourite.",
  ),
  _g('gen_134', '{name}, breaking news: you did it again.'),
  _g('gen_135', 'Order for {name}: one more day, extra consistency.'),
  _g('gen_136', '{name}, the court finds you guilty of being reliable.'),
  _g('gen_137', 'Mom says hi, {name}. She also says keep going.'),
  _g('gen_138', 'Your streak called dibs on tomorrow.'),
  _g('gen_139', 'Lecture notes: missing. Streak: present.'),
  _g('gen_140', "Flash sale on excuses today. You didn't buy any."),
  _g('gen_141', 'Your streak just ordered matching hoodies for you both.'),
  _g('gen_142', 'Bulletin: student keeps promise to self. Rare footage.'),
  _g('gen_143', 'Streak delivered fresh. Tip your future self.'),
  _g('gen_144', 'Every main character needs a sidekick. Meet your streak.'),
  _g(
    'gen_145',
    "Mom: 'Proud of you.' Screenshot it before she changes her mind.",
  ),
  _g('gen_146', 'The verdict is in: tomorrow, same time, same place.'),
  _g('gen_147', 'Your streak keeps showing up in your dreams. Romantic.'),
  _g('gen_148', 'Consistency unlocked: one more day in the bag.'),
  _g('gen_149', 'Breaking: excuses lose again. Streak remains undefeated.'),
  _g('gen_150', "One day at a time, and somehow it's {days} now."),
];
