# S5 - Corrected development issues (23 - 29 Nov)

These were found by reviewing the S3-S5 code (student notifications, reports,
document upload). Add anything `flutter analyze` or testing finds in your
own project to the table.

| # | Area | Problem | Cause | Fix | File | Status |
|---|---|---|---|---|---|---|
| 1 | Notification bell | Badge flickered and extra realtime connections were opened | The live stream was created again on every rebuild | Bell is now stateful and creates the stream once | notification_screen.dart | Fixed, tested |
| 2 | Reports | App error when the session had expired or the user was signed out | `currentUser!` used on a null user | Checks for a session first; the screen shows "Your session has expired" | report_service.dart, reports_screen.dart | Fixed, tested |
| 3 | Notifications | "Mark all read" failures were ignored silently | Errors swallowed with an empty catch | Shows a message when it fails | notification_screen.dart | Fixed |
| 4 | Document upload | An orphan file stayed in storage if saving its database record failed | Upload and insert were not linked | Delete the uploaded file if the insert fails (patch below) + delete policy | document_progress_service.dart, s5_fixes.sql | Apply patch |
| 5 | Reports | Analyzer warning: unused import `package:pdf/pdf.dart` | Import left over from an earlier version | Import is now used (table header colour) | reports_screen.dart | Closed |
| 6 | Project | Two copies of a file (`lib/screens/student` and `lib/features/student/screens/student`) | Folder restructure | Keep the `features/` copy, remove the old one after checking imports | repository | Check |
| 7 | Industry reports | Analyzer warnings: unnecessary `?.`, `!` and null comparison | Values that can never be null are checked | Remove the `?.`, `!` and the always-true condition | industry_reports_analytics_screen.dart (Yashi) | Send to owner |

## Patch for issue 4 (document upload)
Open `lib/features/student/services/document_progress_service.dart`. Do not
replace the whole file, because a teammate may have added offline caching to it.
Replace only the `upload` method with:

```dart
  Future<void> upload(String applicationId, String docType, PlatformFile file) async {
    final bytes = file.bytes;
    if (bytes == null) throw StateError('File data is not available.');
    final safe = file.name.replaceAll(RegExp(r'[^\w.\-]'), '_');
    final path = '$_uid/$applicationId/${DateTime.now().millisecondsSinceEpoch}_$safe';
    await _db.storage.from('documents').uploadBinary(path, bytes);
    try {
      await _db.from('documents').insert({
        'application_id': applicationId,
        'student_id': _uid,
        'doc_type': docType,
        'file_name': file.name,
        'file_path': path,
      });
    } catch (_) {
      try {
        await _db.storage.from('documents').remove([path]);
      } catch (_) {
        // Cleanup failed; the original error is still reported below.
      }
      rethrow;
    }
  }
```

## Re-test after fixing
    flutter analyze
    flutter test
    run supabase/verification/s5_verify_report_workflows.sql (all PASS)
