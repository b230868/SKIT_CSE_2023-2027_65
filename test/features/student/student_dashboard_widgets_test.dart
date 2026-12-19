import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prashikshan/core/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:prashikshan/features/auth/models/app_user.dart';
import 'package:prashikshan/features/geo_progress/models/geo_progress_log.dart';
import 'package:prashikshan/features/internship/models/internship.dart';
import 'package:prashikshan/features/student/presentation/student_application_detail_screen.dart';
import 'package:prashikshan/features/student/presentation/student_applications_screen.dart';
import 'package:prashikshan/features/student/presentation/student_reports_screen.dart';
import 'package:prashikshan/features/student/student_dashboard_screen.dart';
import 'package:prashikshan/features/student/widgets/student_notification_bell.dart';
import 'package:prashikshan/models/notification_models.dart';
import 'package:prashikshan/models/student_models.dart';
import 'package:prashikshan/screens/student/notification_screen.dart';
import 'package:prashikshan/services/document_progress_service.dart';
import 'package:prashikshan/services/notification_service.dart';
import 'package:prashikshan/services/student_service.dart';

const _mockUser = AppUser(
  id: 'student-test-01',
  fullName: 'Vidhi Sharma',
  email: 'vidhi@skit.ac.in',
  role: 'student',
  enrollmentNo: 'SKIT/2023/CSE/065',
  branch: 'CSE',
);

final _mockInternship = Internship(
  id: 'intern-001',
  studentId: 'student-test-01',
  companyName: 'Infosys Ltd',
  title: 'Full Stack Engineer Intern',
  mode: 'hybrid',
  startDate: DateTime(2026, 6, 1),
  endDate: DateTime(2026, 8, 31),
  status: 'approved',
  progress: 75,
  createdAt: DateTime(2026, 5, 20),
);

class _FakeStudentDataSource implements StudentDataSource {
  final List<Application> apps;
  _FakeStudentDataSource(this.apps);

  @override
  Future<List<Application>> myApplications() async => apps;
}

class _FakeDocumentProgressDataSource implements DocumentProgressDataSource {
  @override
  Future<List<DocumentItem>> documents(String internshipId) async => [
    DocumentItem('doc-1', 'resume', 'Resume_Vidhi.pdf', DateTime(2026, 5, 22)),
    DocumentItem(
      'doc-2',
      'offer_letter',
      'OfferLetter.pdf',
      DateTime(2026, 5, 25),
    ),
  ];

  @override
  Future<List<ProgressLog>> progress(String internshipId) async => [
    const ProgressLog(
      'prog-1',
      1,
      20,
      'Set up dev environment and completed onboarding.',
    ),
    const ProgressLog(
      'prog-2',
      2,
      45,
      'Built database migrations and user auth.',
    ),
    const ProgressLog(
      'prog-3',
      3,
      75,
      'Implemented dashboard screens and API routes.',
      latitude: 26.8228,
      longitude: 75.8654,
      accuracyM: 12.0,
      isPendingSync: true,
    ),
  ];

  @override
  Future<void> upload(
    String internshipId,
    String docType,
    dynamic file,
  ) async {}

  int? lastAddedWeek;
  int? lastAddedProgress;
  String? lastAddedSummary;

  @override
  Future<void> addProgress(
    String internshipId,
    int week,
    int progress,
    String summary,
  ) async {
    lastAddedWeek = week;
    lastAddedProgress = progress;
    lastAddedSummary = summary;
  }
}

class _FakeNotificationDataSource implements NotificationDataSource {
  final List<AppNotification> items;
  _FakeNotificationDataSource(this.items);

  @override
  Future<List<AppNotification>> list() async => items;

  @override
  Stream<List<AppNotification>> watch() => Stream.value(items);

  @override
  Future<void> markRead(String id) async {}

  @override
  Future<void> markAllRead() async {}

  @override
  Future<void> delete(String id) async {}

  @override
  Future<Internship?> internshipFor(String internshipId) async =>
      _mockInternship;

  @override
  Future<Application?> applicationFor(String applicationId) async =>
      Application(_mockInternship);
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
  });

  group('Student Dashboard Tests', () {
    testWidgets(
      'renders count cards, progress ring and handles quick actions',
      (tester) async {
        int? navigatedTab;
        String? navigatedFilter;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StudentDashboardScreen(
                user: _mockUser,
                onApply: () {},
                onNavigate: (tab, {filter}) {
                  navigatedTab = tab;
                  navigatedFilter = filter;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Verify greetings and quick action titles
        expect(find.text('Hello, Vidhi'), findsOneWidget);
        expect(find.text('Pending'), findsOneWidget);
        expect(find.text('Approved'), findsWidgets);
        expect(find.text('Avg progress'), findsOneWidget);
        expect(find.text('Quick Actions'), findsOneWidget);
        expect(find.text('Placements'), findsOneWidget);
        expect(find.text('T&P Help'), findsOneWidget);
        expect(find.text('View Report'), findsOneWidget);

        // Tap 'Pending' stat card
        await tester.tap(find.text('Pending'));
        expect(navigatedTab, 2);
        expect(navigatedFilter, 'pending');

        // Tap 'Approved' stat card
        await tester.tap(find.text('Approved'));
        expect(navigatedTab, 2);
        expect(navigatedFilter, 'approved');
      },
    );
  });

  group('Student Applications Screen Tests', () {
    testWidgets(
      'renders filter chips, search bar, sort and application items',
      (tester) async {
        final fakeApps = [
          Application(_mockInternship),
          Application(
            Internship(
              id: 'intern-002',
              studentId: 'student-test-01',
              companyName: 'TCS',
              title: 'Backend Intern',
              mode: 'onsite',
              startDate: DateTime(2026, 7, 1),
              endDate: DateTime(2026, 9, 30),
              status: 'pending',
              progress: 0,
              createdAt: DateTime(2026, 5, 25),
            ),
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StudentApplicationsScreen(
                service: _FakeStudentDataSource(fakeApps),
                documentService: _FakeDocumentProgressDataSource(),
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Verify filter chips
        expect(find.text('All (2)'), findsOneWidget);
        expect(find.text('Pending (1)'), findsOneWidget);
        expect(find.text('Approved (1)'), findsOneWidget);
        expect(find.text('Rejected (0)'), findsOneWidget);

        // Both cards are visible initially
        expect(find.text('Infosys Ltd'), findsOneWidget);
        expect(find.text('TCS'), findsOneWidget);

        // Tap 'Pending' chip
        await tester.tap(find.text('Pending (1)'));
        await tester.pumpAndSettle();

        // Only TCS should be visible
        expect(find.text('TCS'), findsOneWidget);
        expect(find.text('Infosys Ltd'), findsNothing);

        // Tap 'All' chip
        await tester.tap(find.text('All (2)'));
        await tester.pumpAndSettle();
        expect(find.text('Infosys Ltd'), findsOneWidget);
        expect(find.text('TCS'), findsOneWidget);

        // Test Search bar
        await tester.enterText(find.byType(TextField), 'Full Stack');
        await tester.pumpAndSettle();
        expect(find.text('Infosys Ltd'), findsOneWidget);
        expect(find.text('TCS'), findsNothing);
      },
    );
  });

  group('Student Application Detail Screen Tests', () {
    testWidgets('renders 6-step lifecycle timeline and tabs', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: StudentApplicationDetailScreen(
            application: Application(_mockInternship),
            service: _FakeDocumentProgressDataSource(),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verify Stepper steps
      expect(find.text('Applied'), findsOneWidget);
      expect(find.text('Approved'), findsWidgets);
      expect(find.text('Documents'), findsWidgets);
      expect(find.text('Progress'), findsWidgets);
      expect(find.text('ITR'), findsOneWidget);
      expect(find.text('Certificate'), findsOneWidget);

      // Verify Tabs
      expect(find.text('Overview'), findsOneWidget);
      expect(
        find.text('Documents'),
        findsWidgets,
      ); // in timeline, tab bar, and content
      expect(
        find.text('Progress'),
        findsWidgets,
      ); // in timeline, tab bar, and content

      // Switch to Documents tab
      await tester.tap(find.byIcon(Icons.file_present_outlined).first);
      await tester.pumpAndSettle();

      // Switch to Progress tab
      await tester.tap(find.byIcon(Icons.timeline).first);
      await tester.pumpAndSettle();
    });

    testWidgets(
      'progress tab initializes slider to current progress and submits week log',
      (tester) async {
        final fakeDocSvc = _FakeDocumentProgressDataSource();
        await tester.pumpWidget(
          MaterialApp(
            home: StudentApplicationDetailScreen(
              application: Application(_mockInternship),
              service: fakeDocSvc,
              initialTabIndex: 2,
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Both overall progress and slider readout should show 75%
        expect(find.text('75%'), findsWidgets);

        await tester.enterText(
          find.byType(TextField),
          'Completed integration verification',
        );
        await tester.tap(find.text('Submit Week Log'));
        await tester.pumpAndSettle();

        expect(fakeDocSvc.lastAddedWeek, 4);
        expect(fakeDocSvc.lastAddedProgress, 75);
        expect(
          fakeDocSvc.lastAddedSummary,
          'Completed integration verification',
        );

        // Scroll down to the Week 3 log card to verify geo-tag & offline Hive sync indicators
        await tester.scrollUntilVisible(
          find.textContaining('26.8228°'),
          200,
          scrollable: find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('26.8228°'), findsOneWidget);
        expect(
          find.text('Cached offline (Hive) - pending sync'),
          findsOneWidget,
        );
        expect(find.text('Sync offline'), findsOneWidget);
      },
    );

    test('GeoProgressLog.fromJson handles missing client_ref and null note', () {
      final log = GeoProgressLog.fromJson({
        'id': 'row-1',
        'internship_id': 'intern-1',
        'percent': 50,
        'note': null,
        'created_at': '2026-10-15T10:00:00Z',
      });

      expect(log.clientRef, 'row-1');
      expect(log.progressPercent, 50);
      expect(log.taskSummary, '');
    });
  });

  group('Student Reports Screen Tests', () {
    testWidgets('renders interactive progress chart and time-window selector', (
      tester,
    ) async {
      final summary = ReportSummary(
        totalApplications: 2,
        approved: 1,
        pending: 1,
        rejected: 0,
        completed: 0,
        documentsUploaded: 3,
        latestProgress: 75,
        documentsByType: const {'resume': 1, 'offer_letter': 2},
        progressHistory: [
          ProgressPoint(
            weekNo: 1,
            progress: 20,
            recordedAt: DateTime(2026, 6, 7),
          ),
          ProgressPoint(
            weekNo: 2,
            progress: 45,
            recordedAt: DateTime(2026, 6, 14),
          ),
          ProgressPoint(
            weekNo: 3,
            progress: 75,
            recordedAt: DateTime(2026, 6, 21),
          ),
        ],
        studentName: 'Vidhi Sharma',
        unreadNotifications: 1,
        notificationsByType: const {'application': 1},
      );

      await tester.pumpWidget(
        MaterialApp(
          home: StudentReportsScreen(
            loader: ({bool force = false}) async => summary,
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.text('Performance Overview'), findsOneWidget);
      expect(find.text('Progress Analytics'), findsOneWidget);
      expect(find.text('All Weeks'), findsOneWidget);
      expect(find.text('Last 8 Wks'), findsOneWidget);
      expect(find.text('Last 4 Wks'), findsOneWidget);
      expect(find.text('Weekly Progress Trend'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Analytics Insights'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Analytics Insights'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Documents Uploaded (3)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Documents Uploaded (3)'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Copy Report Summary'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('Export as PDF Report'), findsOneWidget);
      expect(find.text('Copy Report Summary'), findsOneWidget);
    });
  });

  group('Notification Screen Tests', () {
    testWidgets('shows accurate item counts on All, Unread, and Alerts filters', (
      tester,
    ) async {
      final notifs = [
        AppNotification(
          id: 'n-1',
          title: 'Application Approved',
          body: 'Approved by faculty',
          type: 'application',
          isRead: true,
          createdAt: DateTime.now().subtract(const Duration(hours: 3)),
        ),
        AppNotification(
          id: 'n-2',
          title: 'Document Verified',
          body: 'Offer letter verified',
          type: 'document',
          isRead: false,
          createdAt: DateTime.now().subtract(const Duration(hours: 1)),
        ),
        AppNotification(
          id: 'n-3',
          title: 'Milestone Reached',
          body: 'Crossed 50% progress',
          type: 'alert',
          isRead: false,
          createdAt: DateTime.now().subtract(const Duration(minutes: 10)),
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: NotificationScreen(
            service: _FakeNotificationDataSource(notifs),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.byKey(const ValueKey('notification_filter_count_all'))).data,
        '3',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('notification_filter_count_unread'))).data,
        '2',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('notification_filter_count_alert'))).data,
        '1',
      );

      // Opening an unread notification immediately updates the Unread filter count.
      await tester.tap(find.text('Milestone Reached'));
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.byKey(const ValueKey('notification_filter_count_all'))).data,
        '3',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('notification_filter_count_unread'))).data,
        '1',
      );
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('notification_filter_count_alert'))).data,
        '1',
      );
    });

    testWidgets('supports All, Unread, and Alerts filters', (tester) async {
      final notifs = [
        AppNotification(
          id: 'n-1',
          title: 'Application Approved',
          body: 'Approved by faculty',
          type: 'application',
          isRead: true,
          createdAt: DateTime.now().subtract(const Duration(hours: 3)),
        ),
        AppNotification(
          id: 'n-2',
          title: 'Milestone Reached',
          body: 'Crossed 50% progress',
          type: 'alert',
          isRead: false,
          createdAt: DateTime.now().subtract(const Duration(minutes: 10)),
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: NotificationScreen(
            service: _FakeNotificationDataSource(notifs),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Application Approved'), findsOneWidget);
      expect(find.text('Milestone Reached'), findsOneWidget);

      await tester.tap(find.text('Alerts'));
      await tester.pumpAndSettle();
      expect(find.text('Milestone Reached'), findsOneWidget);
      expect(find.text('Application Approved'), findsNothing);

      await tester.tap(find.text('Unread'));
      await tester.pumpAndSettle();
      expect(find.text('Milestone Reached'), findsOneWidget);
      expect(find.text('Application Approved'), findsNothing);
    });
  });

  group('Student Notification Bell Tests', () {
    testWidgets('renders unread badge and opens quick preview modal', (
      tester,
    ) async {
      final notifs = [
        AppNotification(
          id: 'n-1',
          title: 'ITR Approved',
          body: 'Your weekly ITR was approved by mentor.',
          type: 'application',
          isRead: false,
          createdAt: DateTime.now().subtract(const Duration(minutes: 30)),
        ),
        AppNotification(
          id: 'n-2',
          title: 'Document Uploaded',
          body: 'Your offer letter was received.',
          type: 'document',
          isRead: true,
          createdAt: DateTime.now().subtract(const Duration(hours: 2)),
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: [
                StudentNotificationBell(
                  service: _FakeNotificationDataSource(notifs),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Verify unread badge shows '1'
      expect(find.text('1'), findsOneWidget);

      // Tap bell to open quick preview
      await tester.tap(find.byType(StudentNotificationBell));
      await tester.pumpAndSettle();

      // Verify preview content
      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('ITR Approved'), findsOneWidget);
      expect(
        find.text('Your weekly ITR was approved by mentor.'),
        findsOneWidget,
      );
      expect(find.text('See all notifications'), findsOneWidget);
    });

    testWidgets(
      'opens quick preview dialog with AppTheme.light on wide desktop screen and navigates to NotificationScreen',
      (tester) async {
        tester.view.physicalSize = const Size(1366, 768);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final notifs = [
          AppNotification(
            id: 'n-1',
            title: 'ITR Approved',
            body: 'Your ITR was approved by your Faculty Mentor.',
            type: 'itr_approved',
            isRead: false,
            createdAt: DateTime.now().subtract(const Duration(minutes: 5)),
          ),
          AppNotification(
            id: 'n-2',
            title: 'Internship Approved',
            body: 'Your internship application for Rolex has been approved.',
            type: 'application',
            isRead: false,
            createdAt: DateTime.now().subtract(const Duration(hours: 1)),
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: Scaffold(
              appBar: AppBar(
                actions: [
                  StudentNotificationBell(
                    service: _FakeNotificationDataSource(notifs),
                  ),
                ],
              ),
            ),
          ),
        );

        await tester.pumpAndSettle();
        expect(find.text('2'), findsOneWidget);

        await tester.tap(find.byType(StudentNotificationBell));
        await tester.pumpAndSettle();

        expect(find.text('Notifications'), findsOneWidget);
        expect(find.text('ITR Approved'), findsOneWidget);
        expect(find.text('Internship Approved'), findsOneWidget);
        expect(find.text('See all notifications'), findsOneWidget);

        await tester.tap(find.text('See all notifications'));
        await tester.pumpAndSettle();

        expect(find.text('All'), findsOneWidget);
        expect(find.text('ITR Approved'), findsOneWidget);
      },
    );
  });
}
