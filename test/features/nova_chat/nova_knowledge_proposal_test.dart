import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:Skolar/features/nova_chat/data/models/proposal_dto.dart';
import 'package:Skolar/features/nova_chat/domain/entities/proposal_entity.dart';
import 'package:Skolar/features/nova_chat/presentation/widgets/nova_proposal_card.dart';

Future<void> _pumpCard(WidgetTester tester, ProposalSummaryEntity p) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: NovaProposalCard(
          turnId: p.turnId,
          proposals: [p],
          status: ProposalTurnStatus.pending,
          onConfirm: () {},
          onReject: () {},
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  test('knowledge_level and unknown kinds parse to their own kinds', () {
    expect(
      proposalKindFromWire('knowledge_level'),
      ProposalKind.knowledgeLevel,
    );
    expect(proposalKindFromWire('standing_flag'), ProposalKind.standingFlag);
    expect(proposalKindFromWire('something_new'), ProposalKind.unknown);
    expect(proposalKindFromWire(null), ProposalKind.unknown);
  });

  test('a kept newer level comes back as superseded', () {
    final r = ProposalResolutionDto.fromJson({
      'id': 'p1',
      'kind': 'knowledge_level',
      'status': 'rejected',
      'superseded': true,
    }).toEntity();
    expect(r.confirmed, isFalse);
    expect(r.superseded, isTrue);
  });

  testWidgets('knowledge level shows its own icon and a plain summary', (
    tester,
  ) async {
    await _pumpCard(
      tester,
      const ProposalSummaryEntity(
        id: 'p1',
        turnId: 't1',
        kind: ProposalKind.knowledgeLevel,
        summary: 'Operating Systems: never learnt',
      ),
    );
    expect(find.text('Operating Systems: never learnt'), findsOneWidget);
    expect(find.byIcon(Icons.school_rounded), findsOneWidget);
    expect(find.byIcon(Icons.push_pin_rounded), findsNothing);
  });

  testWidgets('an unknown kind is never shown as a standing flag', (
    tester,
  ) async {
    await _pumpCard(
      tester,
      ProposalSummaryDto.fromJson({
        'id': 'p2',
        'turn_id': 't2',
        'kind': 'future_kind',
        'summary': 'Something new',
      }).toEntity(),
    );
    expect(find.text('Something new'), findsOneWidget);
    expect(find.byIcon(Icons.push_pin_rounded), findsNothing);
    expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);
  });
}
