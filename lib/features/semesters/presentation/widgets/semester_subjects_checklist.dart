import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/core/widgets/app_loader.dart';
import 'package:Skolar/features/subjects/presentation/widgets/subjects_widgets.dart'
    show ChunkyButton;

import '../../domain/student_semester.dart';
import '../providers/semester_providers.dart';
import '../semester_refresh.dart';

const _body = TextStyle(
  fontFamily: 'GoogleSans',
  fontSize: 14,
  color: AppTheme.onBackground,
  height: 1.35,
);

final _catalogProvider = FutureProvider.autoDispose
    .family<List<CatalogSubject>, (int, int)>(
      (ref, k) => ref
          .watch(semesterRepositoryProvider)
          .getCatalog(yearOfStudy: k.$1, semester: k.$2),
    );

/// Shown on the Subjects page while the open semester has no subjects: the
/// catalog subjects of its year and semester, all ticked, to add in one go.
/// Only ticked ones are added; the student may add none.
class SemesterSubjectsChecklist extends ConsumerStatefulWidget {
  final StudentSemester semester;

  const SemesterSubjectsChecklist({super.key, required this.semester});

  @override
  ConsumerState<SemesterSubjectsChecklist> createState() =>
      _SemesterSubjectsChecklistState();
}

class _SemesterSubjectsChecklistState
    extends ConsumerState<SemesterSubjectsChecklist> {
  Set<String>? _ticked;
  bool _busy = false;
  String? _error;

  Future<void> _add(List<String> ids) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(semesterRepositoryProvider)
          .addSubjects(widget.semester.label, ids);
      await refreshAfterSemesterChange(ref);
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Could not add them. Check your connection.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.semester;
    final catalog = ref.watch(_catalogProvider((s.yearOfStudy, s.semester)));
    return catalog.when(
      loading: () => const Center(child: AppLoader(size: 64)),
      error: (_, _) => Center(
        child: Text(
          'No subjects yet.\nTap Add Subject below.',
          textAlign: TextAlign.center,
          style: _body.copyWith(color: Colors.white54),
        ),
      ),
      data: (items) {
        if (items.isEmpty) {
          return Center(
            child: Text(
              'No subjects in ${s.name} yet.\nTap Add Subject below.',
              textAlign: TextAlign.center,
              style: _body.copyWith(color: Colors.white54),
            ),
          );
        }
        final ticked = _ticked ??= {for (final c in items) c.id};
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Tick your ${s.name} subjects. You can add electives with Add Subject.',
              style: _body.copyWith(color: Colors.white70),
            ),
            const SizedBox(height: 8),
            for (final c in items)
              CheckboxListTile(
                key: Key('checklist-${c.id}'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: ticked.contains(c.id),
                onChanged: _busy
                    ? null
                    : (v) => setState(
                        () =>
                            v == true ? ticked.add(c.id) : ticked.remove(c.id),
                      ),
                title: Text(c.name, style: _body),
                subtitle: c.credits == null
                    ? null
                    : Text(
                        '${c.credits} credits',
                        style: _body.copyWith(
                          fontSize: 12,
                          color: Colors.white54,
                        ),
                      ),
              ),
            if (_error != null)
              Text(_error!, style: _body.copyWith(color: AppTheme.wishlist)),
            const SizedBox(height: 8),
            ChunkyButton(
              key: const Key('checklist-add'),
              label: _busy
                  ? 'Adding…'
                  : 'Add ${ticked.length} subject${ticked.length == 1 ? '' : 's'}',
              enabled: !_busy && ticked.isNotEmpty,
              onTap: _busy || ticked.isEmpty
                  ? null
                  : () => _add([
                      for (final c in items)
                        if (ticked.contains(c.id)) c.id,
                    ]),
            ),
          ],
        );
      },
    );
  }
}
