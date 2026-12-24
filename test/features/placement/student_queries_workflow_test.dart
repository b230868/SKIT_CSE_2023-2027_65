import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:prashikshan/features/placement/data/models/placement_models.dart';

void main() {
  group('StudentQuery 15-day retention & staff reply roles', () {
    test('treats faculty_mentor, tp_officer, and admin replies as staff', () {
      for (final role in [
        'faculty',
        'faculty_mentor',
        'tp_officer',
        'tnp',
        'admin',
      ]) {
        final reply = StudentQueryReply.fromMap({
          'id': 'r1',
          'query_id': 'q1',
          'sender_id': 'u1',
          'sender_role': role,
          'message': 'You can apply after faculty verification.',
          'created_at': '2026-12-10T10:00:00.000Z',
        });
        expect(reply.isFromStaff, isTrue, reason: 'Expected $role to be staff');
      }

      final studentReply = StudentQueryReply.fromMap({
        'id': 'r2',
        'query_id': 'q1',
        'sender_id': 's1',
        'sender_role': 'student',
        'message': 'Thank you!',
        'created_at': '2026-12-10T10:05:00.000Z',
      });
      expect(studentReply.isFromStaff, isFalse);
    });

    test('open and closed queries never expire from 15-day answered rule', () {
      final now = DateTime.utc(2026, 12, 21, 12);
      final oldCreated = now.subtract(const Duration(days: 40));

      final openQuery = StudentQuery.fromMap({
        'id': 'q-open',
        'student_id': 's1',
        'category': 'Application Process',
        'question': 'Can I apply for non-tech internship?',
        'status': 'open',
        'created_at': oldCreated.toIso8601String(),
      });
      expect(openQuery.effectiveAnsweredAt, isNull);
      expect(openQuery.isExpiredAnswered(now: now), isFalse);
      expect(openQuery.daysUntilAutoDelete(now: now), isNull);

      final closedQuery = StudentQuery.fromMap({
        'id': 'q-closed',
        'student_id': 's1',
        'category': 'General',
        'question': 'Resolved question',
        'status': 'closed',
        'answered_at': oldCreated.toIso8601String(),
        'created_at': oldCreated.toIso8601String(),
      });
      expect(closedQuery.effectiveAnsweredAt, isNull);
      expect(closedQuery.isExpiredAnswered(now: now), isFalse);
    });

    test('answered queries expire at 15 days from answered_at or last_reply_at', () {
      final now = DateTime.utc(2026, 12, 21, 12);

      final recentAnswered = StudentQuery.fromMap({
        'id': 'q-recent',
        'student_id': 's1',
        'category': 'Application Process',
        'question': 'Can I apply for an internship which is not of technical domain?',
        'status': 'answered',
        'answered_at': now.subtract(const Duration(days: 5)).toIso8601String(),
        'created_at': now.subtract(const Duration(days: 14)).toIso8601String(),
      });
      expect(recentAnswered.isExpiredAnswered(now: now), isFalse);
      expect(recentAnswered.daysUntilAutoDelete(now: now), 10);

      final expiredAt15Days = StudentQuery.fromMap({
        'id': 'q-expired',
        'student_id': 's1',
        'category': 'Application Process',
        'question': 'Expired answered query',
        'status': 'answered',
        'answered_at': now.subtract(const Duration(days: 15)).toIso8601String(),
        'created_at': now.subtract(const Duration(days: 20)).toIso8601String(),
      });
      expect(expiredAt15Days.isExpiredAnswered(now: now), isTrue);
      expect(expiredAt15Days.daysUntilAutoDelete(now: now), 0);

      final fallbackLastReply = StudentQuery.fromMap({
        'id': 'q-fallback',
        'student_id': 's1',
        'category': 'General',
        'question': 'Legacy row without answered_at',
        'status': 'answered',
        'last_reply_at': now.subtract(const Duration(days: 16)).toIso8601String(),
        'created_at': now.subtract(const Duration(days: 20)).toIso8601String(),
      });
      expect(fallbackLastReply.isExpiredAnswered(now: now), isTrue);
      expect(fallbackLastReply.daysUntilAutoDelete(now: now), 0);
    });

    test('migration grants faculty & TP query visibility and schedules 15-day cleanup', () {
      final sql = File(
        'supabase/migrations/20270227000000_faculty_tp_queries_and_15day_cleanup.sql',
      ).readAsStringSync();

      expect(sql, contains('cleanup_expired_answered_queries'));
      expect(sql, contains("interval '15 days'"));
      expect(sql, contains('notify_on_student_query_created'));
      expect(sql, contains("'faculty_mentor'"));
      expect(sql, contains('student_queries_delete_staff_or_expired'));
    });
  });
}
