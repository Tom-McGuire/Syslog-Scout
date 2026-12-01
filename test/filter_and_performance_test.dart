import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:provider/provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:syslog_scout/data/repositories/syslog_repository.dart';
import 'package:syslog_scout/data/services/database/syslog_database_service.dart';
import 'package:syslog_scout/domain/models/network_adapter_info.dart';
import 'package:syslog_scout/domain/models/syslog_facility.dart';
import 'package:syslog_scout/domain/models/syslog_record.dart';
import 'package:syslog_scout/domain/models/syslog_severity.dart';
import 'package:syslog_scout/ui/features/server/view_models/syslog_view_model.dart';
import 'package:syslog_scout/ui/features/server/views/syslog_filter_bar.dart';

SyslogRecord _rec({
  required int idOffset,
  required String ip,
  required SyslogSeverity sev,
  String? hostname,
  String message = 'Normal event without MAC',
}) {
  return SyslogRecord(
    receivedAtMs: 1700000000000 + idOffset * 1000,
    remoteIp: ip,
    remotePort: 514,
    transport: 'UDP',
    facility: SyslogFacility.local7,
    severity: sev,
    hostname: hostname,
    message: message,
    rawPayload: message,
  );
}

void main() {
  late SyslogDatabaseService dbService;
  late SyslogRepository repository;
  late SyslogViewModel viewModel;

  setUp(() async {
    await SharedDeviceDatabase.instance.init(dbPath: ':memory:');
    dbService = SyslogDatabaseService(db: sqlite3.openInMemory());
    repository = SyslogRepository(
      databaseService: dbService,
      adapterProvider: () async => [NetworkAdapterInfo.all],
    );
    viewModel = SyslogViewModel(repository: repository);
  });

  tearDown(() {
    viewModel.dispose();
    repository.dispose();
    dbService.close();
  });

  group('Source IP Pills & AND/NOT Filters', () {
    test('Source IP pills filter include (AND) and exclude (NOT) without MACs', () {
      dbService.insertBatch([
        _rec(idOffset: 1, ip: '10.0.0.1', sev: SyslogSeverity.error),
        _rec(idOffset: 2, ip: '10.0.0.1', sev: SyslogSeverity.warning),
        _rec(idOffset: 3, ip: '10.0.0.2', sev: SyslogSeverity.informational),
        _rec(idOffset: 4, ip: '10.0.0.3', sev: SyslogSeverity.critical),
      ]);
      viewModel.resetFilters();

      // Dynamic IP counts populated from DB
      expect(viewModel.ipCounts['10.0.0.1'], 2);
      expect(viewModel.ipCounts['10.0.0.2'], 1);
      expect(viewModel.ipCounts['10.0.0.3'], 1);

      // Include 10.0.0.1 (AND)
      viewModel.toggleIpFilter('10.0.0.1');
      expect(viewModel.totalLogCount, 2);
      expect(viewModel.logs.every((r) => r.remoteIp == '10.0.0.1'), isTrue);

      // Switch to NOT -> excludes 10.0.0.1, keeping 10.0.0.2 & 10.0.0.3
      viewModel.setIpNot(true);
      expect(viewModel.totalLogCount, 2);
      expect(viewModel.logs.any((r) => r.remoteIp == '10.0.0.1'), isFalse);
      // All IP pills remain visible in ipCounts even while filtering
      expect(viewModel.ipCounts.keys, containsAll(['10.0.0.1', '10.0.0.2', '10.0.0.3']));
    });

    test('Triage NOT excludes selected severities cleanly', () {
      dbService.insertBatch([
        _rec(idOffset: 1, ip: '10.0.0.1', sev: SyslogSeverity.error),
        _rec(idOffset: 2, ip: '10.0.0.2', sev: SyslogSeverity.warning),
        _rec(idOffset: 3, ip: '10.0.0.3', sev: SyslogSeverity.informational),
      ]);
      viewModel.resetFilters();

      viewModel.toggleSeverity(SyslogSeverity.error);
      expect(viewModel.totalLogCount, 1);

      viewModel.setSeverityNot(true);
      expect(viewModel.totalLogCount, 2);
      expect(viewModel.logs.any((r) => r.severity == SyslogSeverity.error), isFalse);
    });

    test('Devices NOT excludes MAC and handles NULL hostnames safely', () {
      const targetMac = '00:1A:2B:3C:4D:5E';
      dbService.insertBatch([
        _rec(
          idOffset: 1,
          ip: '10.0.0.1',
          sev: SyslogSeverity.error,
          hostname: 'sw-01',
          message: 'Port down for $targetMac',
        ),
        _rec(
          idOffset: 2,
          ip: '10.0.0.2',
          sev: SyslogSeverity.informational,
          hostname: null, // NULL hostname must not be dropped by NOT clause
          message: 'Unrelated event',
        ),
      ]);
      viewModel.resetFilters();

      viewModel.toggleDeviceFilter(targetMac);
      expect(viewModel.totalLogCount, 1);
      expect(viewModel.logs.first.remoteIp, '10.0.0.1');

      viewModel.setDeviceNot(true);
      expect(viewModel.totalLogCount, 1);
      expect(viewModel.logs.first.remoteIp, '10.0.0.2');
    });

    testWidgets('SyslogFilterBar renders 3 AND/NOT rows including Source IPs pills', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      dbService.insertBatch([
        _rec(idOffset: 1, ip: '192.168.50.10', sev: SyslogSeverity.error),
        _rec(idOffset: 2, ip: '192.168.50.20', sev: SyslogSeverity.informational),
      ]);
      viewModel.resetFilters();

      await tester.pumpWidget(
        ChangeNotifierProvider<SyslogViewModel>.value(
          value: viewModel,
          child: const MaterialApp(
            home: Scaffold(body: SyslogFilterBar()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Old Source IP text box is replaced by Source IPs pill row
      expect(find.text('Filter Source IP...'), findsNothing);
      expect(find.text('Source IPs'), findsOneWidget);
      expect(find.byType(AndNotToggle), findsNWidgets(3));
      expect(find.text('192.168.50.10 (1)'), findsOneWidget);
      expect(find.text('192.168.50.20 (1)'), findsOneWidget);

      // Tap IP pill -> includes only 192.168.50.10
      await tester.tap(find.text('192.168.50.10 (1)'));
      await tester.pumpAndSettle();
      expect(viewModel.selectedIps, contains('192.168.50.10'));
      expect(viewModel.totalLogCount, 1);

      // Tap NOT on the 3rd AndNotToggle (Source IPs row)
      await tester.tap(find.text('NOT').at(2));
      await tester.pumpAndSettle();
      expect(viewModel.isIpNot, isTrue);
      expect(viewModel.totalLogCount, 1);
      expect(viewModel.logs.first.remoteIp, '192.168.50.20');
    });
  });

  group('Large CSV Import & Filter Performance', () {
    test('Imports 25,000-line MAC-free CSV via Isolate & O(N) dedup quickly', () async {
      final buf = StringBuffer('Timestamp,Severity,Facility,Source IP,Hostname,App,Message\n');
      for (var i = 0; i < 25000; i++) {
        final ip = '10.20.${(i ~/ 250) % 10}.${(i % 250) + 1}';
        buf.writeln(
          '2026-12-01T10:${(i ~/ 3600) % 60}:${(i ~/ 60) % 60}.${(i % 1000).toString().padLeft(3, '0')}Z,'
          'Info,local7,$ip,sw-${i % 20},daemon,Link check #$i ok',
        );
      }
      final csv = buf.toString();

      final sw = Stopwatch()..start();
      final result = await repository.importCsvContent(csv, replaceExisting: true);
      sw.stop();

      expect(result.importedCount, 25000);
      expect(result.duplicateCount, 0);
      // Should complete well within a few seconds even in debug/test mode
      expect(sw.elapsedMilliseconds, lessThan(8000));

      // Filtering & IP facet refresh on 25,000 rows should be fast
      final filterSw = Stopwatch()..start();
      viewModel.toggleIpFilter('10.20.0.1');
      filterSw.stop();
      expect(viewModel.totalLogCount, greaterThan(0));
      expect(filterSw.elapsedMilliseconds, lessThan(500));
    });
  });
}
