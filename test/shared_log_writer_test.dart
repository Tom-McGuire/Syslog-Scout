import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:syslog_scout/data/repositories/syslog_repository.dart';
import 'package:syslog_scout/data/services/database/shared_log_writer_service.dart';
import 'package:syslog_scout/data/services/database/syslog_database_service.dart';
import 'package:syslog_scout/domain/models/network_adapter_info.dart';
import 'package:syslog_scout/domain/models/syslog_facility.dart';
import 'package:syslog_scout/domain/models/syslog_filter.dart';
import 'package:syslog_scout/domain/models/syslog_record.dart';
import 'package:syslog_scout/domain/models/syslog_severity.dart';
import 'package:syslog_scout/ui/features/server/view_models/syslog_view_model.dart';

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
  final msg = message ?? 'Interface Gi1/0/$index changed state to down (00:1a:2b:3c:4d:5e)';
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

      // Still buffered immediately before timer fires
      expect(writer.bufferedCount, 2);
      expect(await sharedLogDb.getRecentEvents(), isEmpty);

      // Wait for flushInterval timer
      await Future<void>.delayed(const Duration(milliseconds: 220));

      expect(writer.bufferedCount, 0);
      final events = await sharedLogDb.getRecentEvents(limit: 10);
      expect(events.length, 2);
      expect(events.every((e) => e.ingestedBy == 'syslog-scout'), isTrue);
    });

    test('flushes immediately when buffer reaches maxBatchSize (50 events)', () async {
      final batch = List.generate(50, (i) => _makeRecord(index: i));
      writer.enqueue(batch);

      // Buffer drains immediately and schedules insertBatch without waiting for 150ms timer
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

      // Subsequent events while disabled are ignored
      writer.enqueue([_makeRecord(index: 2)]);
      await writer.flush();
      expect((await sharedLogDb.getRecentEvents()).length, 1);

      // Re-enable and verify dispose flushes buffered events
      writer.setEnabled(true);
      writer.enqueue([_makeRecord(index: 3)]);
      expect(writer.bufferedCount, 1);
      await writer.dispose();
      expect((await sharedLogDb.getRecentEvents()).length, 2);
    });
  });

  group('SyslogRepository & Demo Mode SharedLogDatabase Isolation', () {
    late SyslogDatabaseService localDbService;
    late SharedLogDatabase sharedLogDb;
    late SharedLogWriterService writer;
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
      repository = SyslogRepository(
        databaseService: localDbService,
        adapterProvider: () async => [NetworkAdapterInfo.all],
        sharedLogWriter: writer,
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

        // Wait for listener 50ms flush + shared writer 150ms flush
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
  });
}
