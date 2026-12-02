import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:syslog_scout/data/repositories/syslog_repository.dart';
import 'package:syslog_scout/data/services/database/shared_log_reader_service.dart';
import 'package:syslog_scout/data/services/database/shared_log_writer_service.dart';
import 'package:syslog_scout/data/services/database/syslog_database_service.dart';
import 'package:syslog_scout/domain/models/network_adapter_info.dart';
import 'package:syslog_scout/domain/models/syslog_facility.dart';
import 'package:syslog_scout/domain/models/syslog_filter.dart';
import 'package:syslog_scout/domain/models/syslog_record.dart';
import 'package:syslog_scout/domain/models/syslog_severity.dart';
import 'package:syslog_scout/ui/features/server/view_models/syslog_view_model.dart';
import 'package:syslog_scout/ui/features/server/views/shared_log_db_dialog.dart';

SyslogRecord _makeRecord({
  required int index,
  int? receivedAtMs,
  String remoteIp = '192.168.10.20',
  String? hostname = 'sw-core-01',
  String? appName = 'LINK',
  String? timestampStr = 'Nov 29 23:30:01',
  SyslogFacility facility = SyslogFacility.local7,
  SyslogSeverity severity = SyslogSeverity.warning,
  String? message,
  String? rawPayload,
}) {
  final msg =
      message ?? 'Interface Gi1/0/$index changed state to down (00:1a:2b:3c:4d:5e)';
  return SyslogRecord(
    receivedAtMs: receivedAtMs ?? DateTime.now().toUtc().millisecondsSinceEpoch,
    remoteIp: remoteIp,
    remotePort: 514,
    transport: 'UDP',
    facility: facility,
    severity: severity,
    timestampStr: timestampStr,
    hostname: hostname,
    appName: appName,
    message: msg,
    rawPayload: rawPayload ?? '<188>$timestampStr $hostname $appName: $msg',
  );
}

void main() {
  group('SharedLogWriterService', () {
    late SharedLogDatabase sharedLogDb;
    late SharedLogWriterService writer;

    setUp(() async {
      sharedLogDb = SharedLogDatabase();
      await sharedLogDb.init(dbPath: ':memory:');
      writer = SharedLogWriterService(
        sharedLogDatabase: sharedLogDb,
        flushInterval: const Duration(milliseconds: 150),
        maxBatchSize: 50,
      );
    });

    tearDown(() async {
      await writer.dispose();
      sharedLogDb.dispose();
    });

    test('maps SyslogRecord fields accurately with UTC epoch milliseconds', () async {
      final beforeUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final record = _makeRecord(
        index: 1,
        receivedAtMs: 0, // force UTC fallback timestamp
      );

      final mapped = writer.mapRecord(record);
      final afterUtcMs = DateTime.now().toUtc().millisecondsSinceEpoch;

      expect(mapped.receivedAtMs, inInclusiveRange(beforeUtcMs, afterUtcMs));
      expect(mapped.receivedAtUtc.isUtc, isTrue);
      expect(mapped.deviceTimestamp, 'Nov 29 23:30:01');
      expect(mapped.sourceIp, '192.168.10.20');
      expect(mapped.sourceMac, '00:1A:2B:3C:4D:5E');
      expect(mapped.hostname, 'sw-core-01');
      expect(mapped.appName, 'LINK');
      expect(mapped.facility, SyslogFacility.local7.code);
      expect(mapped.severity, SyslogSeverity.warning.code);
      expect(mapped.message, record.message);
      expect(mapped.rawPayload, record.rawPayload);
      expect(mapped.ingestedBy, 'syslog-scout');
    });

    test('flushes buffered events automatically after flushInterval (150-250ms)', () async {
      writer.enqueue([
        _makeRecord(index: 1),
        _makeRecord(index: 2),
      ]);

      expect(writer.bufferedCount, 2);
      expect(await sharedLogDb.getRecentEvents(), isEmpty);

      await Future<void>.delayed(const Duration(milliseconds: 220));

      expect(writer.bufferedCount, 0);
      final events = await sharedLogDb.getRecentEvents(limit: 10);
      expect(events.length, 2);
      expect(events.every((e) => e.ingestedBy == 'syslog-scout'), isTrue);
    });

    test('flushes immediately when buffer reaches maxBatchSize (50 events)', () async {
      final batch = List.generate(50, (i) => _makeRecord(index: i));
      writer.enqueue(batch);

      expect(writer.bufferedCount, 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final events = await sharedLogDb.getRecentEvents(limit: 100);
      expect(events.length, 50);
    });

    test('setEnabled(false) stops mirroring new events and dispose() flushes pending', () async {
      writer.enqueue([_makeRecord(index: 1)]);
      expect(writer.bufferedCount, 1);

      writer.setEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect((await sharedLogDb.getRecentEvents()).length, 1);

      writer.enqueue([_makeRecord(index: 2)]);
      await writer.flush();
      expect((await sharedLogDb.getRecentEvents()).length, 1);

      writer.setEnabled(true);
      writer.enqueue([_makeRecord(index: 3)]);
      expect(writer.bufferedCount, 1);
      await writer.dispose();
      expect((await sharedLogDb.getRecentEvents()).length, 2);
    });

    test('getStats, pruneNow, and clearSharedLogDb report disk metrics and clear rows', () async {
      final tempDir = await Directory.systemTemp.createTemp('shared_log_stats_');
      final fileDb = SharedLogDatabase();
      SharedLogWriterService? fileWriter;
      try {
        final dbPath = p.join(tempDir.path, 'shared_logs.db');
        await fileDb.init(dbPath: dbPath);
        fileWriter = SharedLogWriterService(
          sharedLogDatabase: fileDb,
          pruneWriteThreshold: 5,
        );

        // Insert 1 expired event (10 days old) + 5 fresh events (triggers threshold prune)
        final tenDaysAgoMs = DateTime.now()
            .toUtc()
            .subtract(const Duration(days: 10))
            .millisecondsSinceEpoch;
        await fileDb.insertEvent(
          SharedSyslogEvent(
            receivedAtMs: tenDaysAgoMs,
            sourceIp: '10.0.0.1',
            severity: 3,
            message: 'Old expired event',
            ingestedBy: 'multicast-scout',
          ),
        );

        fileWriter.enqueue(List.generate(5, (i) => _makeRecord(index: i)));
        await fileWriter.flush();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        final stats = await fileWriter.getStats();
        expect(stats.isInitialized, isTrue);
        expect(stats.databasePath, dbPath);
        expect(stats.fileSizeBytes, greaterThan(0));
        expect(stats.rowCount, 5); // expired row pruned automatically by threshold

        final cleared = await fileWriter.clearSharedLogDb();
        expect(cleared, 5);
        final afterClear = await fileWriter.getStats();
        expect(afterClear.rowCount, 0);
      } finally {
        await fileWriter?.dispose();
        fileDb.dispose();
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('SharedLogReaderService — Live Tail & On-Demand Backfill', () {
    late SharedLogDatabase sharedLogDb;
    late List<SyslogRecord> received;
    late SharedLogReaderService reader;

    setUp(() async {
      sharedLogDb = SharedLogDatabase();
      await sharedLogDb.init(dbPath: ':memory:');
      received = [];
      reader = SharedLogReaderService(
        sharedLogDatabase: sharedLogDb,
        onExternalEventsReceived: received.addAll,
      );
    });

    tearDown(() {
      reader.dispose();
      sharedLogDb.dispose();
    });

    test('tails ONLY new external events arriving after start() and skips syslog-scout echoes', () async {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;

      // Pre-existing event BEFORE reader.start() should NOT be auto-tailed
      await sharedLogDb.insertEvent(
        SharedSyslogEvent(
          receivedAtMs: nowMs - 5000,
          sourceIp: '10.10.0.5',
          severity: 2,
          message: 'Historical multicast storm before Syslog Scout opened',
          ingestedBy: 'multicast-scout',
        ),
      );

      await reader.start();
      expect(received, isEmpty);

      // Own syslog-scout event should be ignored to prevent echo/duplication
      await sharedLogDb.insertEvent(
        SharedSyslogEvent(
          receivedAtMs: nowMs,
          sourceIp: '192.168.1.1',
          severity: 6,
          message: 'Self-ingested syslog message',
          ingestedBy: 'syslog-scout',
        ),
      );

      // Urgent external event from Multicast Scout should be tailed immediately
      await sharedLogDb.insertEvent(
        SharedSyslogEvent(
          receivedAtMs: nowMs + 10,
          sourceIp: '239.255.0.1',
          hostname: 'mc-core-01',
          appName: 'IGMP-Querier',
          severity: 2,
          message: 'CRITICAL: IGMP querier conflict detected on VLAN 40',
          ingestedBy: 'multicast-scout',
        ),
      );

      // Wait past SharedLogDatabase's 100ms trailing notification throttle.
      await Future<void>.delayed(const Duration(milliseconds: 160));

      expect(received.length, 1);
      expect(received.first.remoteIp, '239.255.0.1');
      expect(received.first.hostname, 'mc-core-01');
      expect(received.first.appName, 'IGMP-Querier');
      expect(received.first.severity, SyslogSeverity.critical);
      expect(received.first.transport, 'IPC');
      expect(received.first.message, contains('IGMP querier conflict'));
    });

    test('fetchRecentExternalEvents backfills last hour non-syslog-scout events on demand', () async {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;

      // Too old (2 hours ago)
      await sharedLogDb.insertEvent(
        SharedSyslogEvent(
          receivedAtMs: nowMs - const Duration(hours: 2).inMilliseconds,
          sourceIp: '10.0.0.2',
          severity: 3,
          message: 'Old multicast warning',
          ingestedBy: 'multicast-scout',
        ),
      );
      // Own event within last hour (excluded)
      await sharedLogDb.insertEvent(
        SharedSyslogEvent(
          receivedAtMs: nowMs - 10000,
          sourceIp: '192.168.1.1',
          severity: 6,
          message: 'Own syslog event',
          ingestedBy: 'syslog-scout',
        ),
      );
      // External event within last hour (included)
      await sharedLogDb.insertEvent(
        SharedSyslogEvent(
          receivedAtMs: nowMs - 5000,
          sourceIp: '239.1.2.3',
          severity: 1,
          message: 'ALERT: Multicast group flood on port 24',
          ingestedBy: 'multicast-scout',
        ),
      );

      final backfilled = await reader.fetchRecentExternalEvents(
        window: const Duration(hours: 1),
        limit: 200,
      );

      expect(backfilled.length, 1);
      expect(backfilled.first.remoteIp, '239.1.2.3');
      expect(backfilled.first.appName, 'multicast-scout');
      expect(backfilled.first.severity, SyslogSeverity.alert);
    });
  });

  group('SyslogRepository & Demo Mode SharedLogDatabase Isolation', () {
    late SyslogDatabaseService localDbService;
    late SharedLogDatabase sharedLogDb;
    late SharedLogWriterService writer;
    late SharedLogReaderService reader;
    late SyslogRepository repository;
    late SyslogViewModel viewModel;

    setUp(() async {
      localDbService = SyslogDatabaseService(db: sqlite3.openInMemory());
      sharedLogDb = SharedLogDatabase();
      await sharedLogDb.init(dbPath: ':memory:');
      writer = SharedLogWriterService(
        sharedLogDatabase: sharedLogDb,
        flushInterval: const Duration(milliseconds: 150),
        maxBatchSize: 50,
      );
      reader = SharedLogReaderService(
        sharedLogDatabase: sharedLogDb,
        onExternalEventsReceived: (records) {
          localDbService.insertBatch(records);
        },
      );
      repository = SyslogRepository(
        databaseService: localDbService,
        adapterProvider: () async => [NetworkAdapterInfo.all],
        sharedLogWriter: writer,
        sharedLogReader: reader,
      );
      viewModel = SyslogViewModel(repository: repository);
    });

    tearDown(() async {
      viewModel.dispose();
      repository.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      sharedLogDb.dispose();
      localDbService.close();
    });

    test('Demo Mode (loadDemoLogs & startDemoWalkthrough) NEVER writes to SharedLogDatabase', () async {
      repository.loadDemoLogs();
      await writer.flush();
      expect(repository.getLogCount(const SyslogFilterCriteria()), greaterThan(0));
      expect(await sharedLogDb.getRecentEvents(), isEmpty);

      viewModel.startDemoWalkthrough();
      await writer.flush();
      expect(viewModel.isDemoMode, isTrue);
      expect(viewModel.logs, isNotEmpty);
      expect(await sharedLogDb.getRecentEvents(), isEmpty);

      viewModel.endDemoWalkthrough();
      await writer.flush();
      expect(await sharedLogDb.getRecentEvents(), isEmpty);
    });

    test('Live incoming UDP syslog packets are mirrored to SharedLogDatabase', () async {
      const testPort = 15514;
      await repository.startServer(
        port: testPort,
        bindAddress: '127.0.0.1',
        enableUdp: true,
        enableTcp: false,
      );

      final sender = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        const payload =
            '<134>1 2026-11-29T23:30:05Z core-sw01 LINK 42 - - Port 24 up for 00:1A:2B:3C:4D:5E';
        sender.send(payload.codeUnits, InternetAddress.loopbackIPv4, testPort);

        await Future<void>.delayed(const Duration(milliseconds: 350));
      } finally {
        sender.close();
        await repository.stopServer();
      }

      final sharedEvents = await sharedLogDb.getRecentEvents(limit: 10);
      expect(sharedEvents.length, 1);
      final event = sharedEvents.first;
      expect(event.sourceIp, '127.0.0.1');
      expect(event.hostname, 'core-sw01');
      expect(event.appName, 'LINK');
      expect(event.sourceMac, '00:1A:2B:3C:4D:5E');
      expect(event.ingestedBy, 'syslog-scout');
      expect(event.receivedAtMs, greaterThan(0));
      expect(event.message, contains('Port 24 up'));
    });

    test('backfillExternalSharedLogs deduplicates when invoked repeatedly', () async {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      await sharedLogDb.insertEvent(
        SharedSyslogEvent(
          receivedAtMs: nowMs - 2000,
          sourceIp: '239.0.0.10',
          severity: 2,
          message: 'Multicast packet loss > 15%',
          ingestedBy: 'multicast-scout',
        ),
      );

      final firstCount = await viewModel.backfillExternalSharedLogs();
      expect(firstCount, 1);
      expect(viewModel.logs.length, 1);

      // Second backfill should deduplicate and insert 0 new rows
      final secondCount = await viewModel.backfillExternalSharedLogs();
      expect(secondCount, 0);
      expect(viewModel.logs.length, 1);
    });

    testWidgets('SharedLogDbDialog renders stats and supports toggle, prune, and clear', (tester) async {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      await sharedLogDb.insertEvent(
        SharedSyslogEvent(
          receivedAtMs: nowMs,
          sourceIp: '239.0.0.10',
          severity: 2,
          message: 'Urgent multicast error',
          ingestedBy: 'multicast-scout',
        ),
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<SyslogViewModel>.value(
          value: viewModel,
          child: const MaterialApp(
            home: Scaffold(body: SharedLogDbDialog()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Shared Log Database (shared_logs.db)'), findsOneWidget);
      expect(find.text('Active (Read & Write)'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('Prune Now'), findsOneWidget);
      expect(find.text('Clear Shared DB'), findsOneWidget);

      await tester.tap(find.text('Prune Now'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Retention check complete'), findsOneWidget);

      await tester.tap(find.text('Clear Shared DB'));
      await tester.pumpAndSettle();
      expect(find.text('Clear Shared Log DB?'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Clear Shared DB'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Cleared 1 event(s)'), findsOneWidget);
      expect(await sharedLogDb.getRecentEvents(), isEmpty);
    });
  });
}
