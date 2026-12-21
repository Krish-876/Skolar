import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:Skolar/core/theme/app_theme.dart';
import 'package:Skolar/features/dashboard/domain/usecases/dashboard_usecases.dart';
import 'package:Skolar/features/dashboard/presentation/providers/dashboard_provider.dart';

/// Opens the add-task form as a bottom sheet. Each open is a new form, so it
/// gets a new idempotency key.
Future<void> showAddTaskSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surface,
    builder: (_) => const AddTaskSheet(),
  );
}

class AddTaskSheet extends ConsumerStatefulWidget {
  const AddTaskSheet({super.key});

  @override
  ConsumerState<AddTaskSheet> createState() => _AddTaskSheetState();
}

class _AddTaskSheetState extends ConsumerState<AddTaskSheet> {
  // Generated once per form open and reused on every retry, so a submit that
  // succeeded but lost its response cannot create a second task.
  final String _clientId = const Uuid().v4();
  final _title = TextEditingController();
  final _topic = TextEditingController();
  final _minutes = TextEditingController(text: '25');
  late DateTime _plannedFor = _today();
  String? _subjectId;
  String? _error;
  bool _saving = false;

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  @override
  void dispose() {
    _title.dispose();
    _topic.dispose();
    _minutes.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = _today();
    final picked = await showDatePicker(
      context: context,
      initialDate: _plannedFor,
      firstDate: today.subtract(const Duration(days: 14)),
      lastDate: today.add(const Duration(days: 365)),
    );
    if (picked != null) {
      setState(
        () => _plannedFor = DateTime(picked.year, picked.month, picked.day),
      );
    }
  }

  Future<void> _submit() async {
    final mins = int.tryParse(_minutes.text.trim());
    if (mins == null) {
      setState(() => _error = 'Enter the timer length in whole minutes.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await ref
        .read(dashboardPlanProvider.notifier)
        .addTask(
          AddTaskParams(
            title: _title.text,
            topic: _topic.text,
            plannedFor: _plannedFor,
            timerSeconds: mins * 60,
            clientId: _clientId,
            userSubjectId: _subjectId,
          ),
        );
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final subjects = ref.watch(userSubjectOptionsProvider);
    final d = _plannedFor;
    final dateLabel =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        20,
        20,
        20 + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Add task',
              style: TextStyle(
                fontFamily: 'GoogleSans',
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppTheme.onBackground,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _title,
              enabled: !_saving,
              decoration: const InputDecoration(labelText: 'Title'),
            ),
            TextField(
              controller: _topic,
              enabled: !_saving,
              decoration: const InputDecoration(labelText: 'Topic'),
            ),
            TextField(
              controller: _minutes,
              enabled: !_saving,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Timer (minutes)'),
            ),
            const SizedBox(height: 8),
            subjects.maybeWhen(
              data: (list) => list.isEmpty
                  ? const SizedBox.shrink()
                  : DropdownButtonFormField<String?>(
                      initialValue: _subjectId,
                      decoration: const InputDecoration(
                        labelText: 'Subject (optional)',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('None'),
                        ),
                        for (final s in list)
                          DropdownMenuItem<String?>(
                            value: s.id,
                            child: Text(s.name),
                          ),
                      ],
                      onChanged: _saving
                          ? null
                          : (v) => setState(() => _subjectId = v),
                    ),
              orElse: () => const SizedBox.shrink(),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Planned for'),
              subtitle: Text(dateLabel),
              trailing: const Icon(Icons.calendar_today_outlined),
              onTap: _saving ? null : _pickDate,
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _error!,
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ),
            FilledButton(
              onPressed: _saving ? null : _submit,
              child: _saving
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Add task'),
            ),
          ],
        ),
      ),
    );
  }
}
