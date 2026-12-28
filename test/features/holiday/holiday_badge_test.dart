import 'package:Skolar/features/holiday/domain/holiday.dart';
import 'package:Skolar/features/holiday/presentation/providers/holiday_providers.dart';
import 'package:Skolar/features/holiday/presentation/widgets/holiday_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(
  WidgetTester tester,
  Future<Holiday?> Function() load,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [currentHolidayProvider.overrideWith((ref) => load())],
      child: const MaterialApp(home: Scaffold(body: HolidayBadge())),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('"Holiday" shows while holiday mode is on', (tester) async {
    await _pump(
      tester,
      () async =>
          Holiday(id: 'h', startedOn: DateTime(2026, 12, 20), keepPrep: false),
    );
    expect(find.text('Holiday'), findsOneWidget);
  });

  testWidgets('nothing without a holiday, or when it fails to load', (
    tester,
  ) async {
    await _pump(tester, () async => null);
    expect(find.byKey(const Key('holiday-badge')), findsNothing);
    await _pump(tester, () async => throw Exception('offline'));
    expect(find.byKey(const Key('holiday-badge')), findsNothing);
  });
}
