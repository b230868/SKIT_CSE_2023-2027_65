import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:prashikshan/models/notification_models.dart';
import 'package:prashikshan/screens/student/notification_screen.dart';

AppNotification _n(String id, {required bool read}) => AppNotification(
      id: id,
      title: 'Title $id',
      body: 'Body',
      type: 'application',
      isRead: read,
      createdAt: DateTime(2026, 11, 20),
    );

Widget _app(Stream<List<AppNotification>> stream) => MaterialApp(
      home: Scaffold(appBar: AppBar(actions: [NotificationBell(stream: stream)])),
    );

void main() {
  testWidgets('the bell shows the unread count and hides the badge at zero', (tester) async {
    final controller = StreamController<List<AppNotification>>.broadcast();
    addTearDown(controller.close);

    await tester.pumpWidget(_app(controller.stream));
    controller.add([_n('1', read: false), _n('2', read: false), _n('3', read: true)]);
    await tester.pump();
    expect(find.text('2'), findsOneWidget);

    controller.add([_n('1', read: true), _n('2', read: true)]);
    await tester.pump();
    await tester.pump();
    expect(find.text('2'), findsNothing);
    expect(find.text('0'), findsNothing);
  });

  testWidgets('rebuilding the parent does not subscribe to the stream again', (tester) async {
    var listens = 0;
    final controller = StreamController<List<AppNotification>>.broadcast(onListen: () => listens++);
    addTearDown(controller.close);

    await tester.pumpWidget(_app(controller.stream));
    await tester.pumpWidget(_app(controller.stream));
    await tester.pumpWidget(_app(controller.stream));

    expect(listens, 1);
  });
}
