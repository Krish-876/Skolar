import 'package:Skolar/features/profile/data/datasources/cgpa_target_datasource.dart';
import 'package:Skolar/features/profile/domain/cgpa_target.dart';

/// An in-memory CGPA repository that records every call.
class FakeCgpaRepository implements CgpaTargetRepository {
  StudentCgpa? target;
  int? semesterCredits;
  bool failLoad = false;
  bool failSave = false;
  final calls = <String>[];

  FakeCgpaRepository({this.target, this.semesterCredits});

  @override
  Future<StudentCgpa?> getTarget() async {
    if (failLoad) throw Exception('offline');
    return target;
  }

  @override
  Future<int?> getSemesterCredits() async {
    if (failLoad) throw Exception('offline');
    return semesterCredits;
  }

  @override
  Future<void> saveTarget(StudentCgpa cgpa) async {
    calls.add('saveTarget');
    if (failSave) throw Exception('offline');
    target = cgpa;
  }

  @override
  Future<void> setSemesterCredits(int value) async {
    calls.add('setSemesterCredits');
    if (failSave) throw Exception('offline');
    semesterCredits = value;
  }

  @override
  Future<void> deleteTarget() async {
    calls.add('deleteTarget');
    if (failSave) throw Exception('offline');
    target = null;
  }
}
