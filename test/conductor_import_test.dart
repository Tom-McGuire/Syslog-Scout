import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:provider/provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:syslog_scout/data/repositories/syslog_repository.dart';
import 'package:syslog_scout/data/services/database/syslog_database_service.dart';
import 'package:syslog_scout/data/services/import/conductor_log_service.dart';
import 'package:syslog_scout/domain/models/network_adapter_info.dart';
import 'package:syslog_scout/domain/models/syslog_facility.dart';
import 'package:syslog_scout/domain/models/syslog_severity.dart';
import 'package:syslog_scout/ui/features/server/view_models/syslog_view_model.dart';
import 'package:syslog_scout/ui/features/server/views/conductor_import_dialog.dart';

class _FakeConductorClient implements ConductorQueryClient {
  _FakeConductorClient({
    required this.minDate,
    required this.maxDate,
    required this.rowsPerChunk,
  });

  final DateTime minDate;
  final DateTime maxDate;
  final List<List<dynamic>> rowsPerChunk;

  final List<String> executedSql = [];
  final List<Map<String, dynamic>?> executedParams = [];
  bool closed = false;

  @override
  Future<List<List<dynamic>>> query(
    String sql, {
    Map<String, dynamic>? parameters,
  }) async {
    executedSql.add(sql);
    executedParams.add(parameters);
    if (sql.contains('MIN(msg_rcv_time)')) {
      return [
        [minDate, maxDate],
      ];
    }
    return rowsPerChunk;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  group('ConductorLogService Unit Tests', () {
    test('computeDurationWindow handles Before, After, and Around modes', () {
      final anchor = DateTime(2026, 12, 3, 12, 0);
      const dur = Duration(hours: 2);

      final before = ConductorLogService.computeDurationWindow(
        anchor: anchor,
        duration: dur,
        mode: ConductorDurationMode.before,
      );
      expect(before.$1, DateTime(2026, 12, 3, 10, 0));
      expect(before.$2, DateTime(2026, 12, 3, 12, 0));

      final after = ConductorLogService.computeDurationWindow(
        anchor: anchor,
        duration: dur,
        mode: ConductorDurationMode.after,
      );
      expect(after.$1, DateTime(2026, 12, 3, 12, 0));
      expect(after.$2, DateTime(2026, 12, 3, 14, 0));

      final around = ConductorLogService.computeDurationWindow(
        anchor: anchor,
        duration: dur,
        mode: ConductorDurationMode.around,
      );
      expect(around.$1, DateTime(2026, 12, 3, 11, 0));
      expect(around.$2, DateTime(2026, 12, 3, 13, 0));
    });

    test('connect discovers min/max bounds and fetchLogs queries in 10-minute chunks', () async {
      final minDt = DateTime(2026, 12, 1, 8, 0);
      final maxDt = DateTime(2026, 12, 3, 18, 0);
      final fakeClient = _FakeConductorClient(
        minDate: minDt,
        maxDate: maxDt,
        rowsPerChunk: [
          [
            DateTime(2026, 12, 3, 17, 35),
            '10.101.50.12',
            'local7',
            'err',
            'eos-console',
            'sACN universe 4 source lost',
          ],
        ],
      );

      final service = ConductorLogService(
        clientFactory: (_) async => fakeClient,
      );

      final range = await service.connect(const ConductorConnectionConfig());
      expect(service.isConnected, isTrue);
      expect(range.minDate, minDt);
      expect(range.maxDate, maxDt);

      final progressUpdates = <ConductorFetchProgress>[];
      final res = await service.fetchLogs(
        start: DateTime(2026, 12, 3, 17, 30),
        end: DateTime(2026, 12, 3, 18, 0), // 30 minutes = 3 x 10-minute chunks
        excludeConductorNoise: true,
        onProgress: progressUpdates.add,
      );

      expect(res.cancelled, isFalse);
      expect(res.totalChunks, 3);
      expect(res.chunksCompleted, 3);
      expect(res.records.length, 3);
      expect(progressUpdates.length, greaterThanOrEqualTo(3));

      // Verify noise filter SQL and parameterized bounds were sent
      final fetchSqls = fakeClient.executedSql
          .where((s) => s.contains('FROM msg_extended') && !s.contains('MIN('))
          .toList();
      expect(fetchSqls.length, 3);
      expect(fetchSqls.first, contains("hostname LIKE 'conductor'"));
      expect(fetchSqls.first, contains('@startTime'));
      expect(fetchSqls.first, contains('@endTime'));

      // Verify mapped record fields
      final rec = res.records.first;
      expect(rec.remoteIp, '10.101.50.12');
      expect(rec.hostname, '10.101.50.12');
      expect(rec.facility, SyslogFacility.local7);
      expect(rec.severity, SyslogSeverity.error);
      expect(rec.appName, 'eos-console');
      expect(rec.transport, 'PGSQL');
      expect(rec.message, 'sACN universe 4 source lost');

      await service.disconnect();
      expect(fakeClient.closed, isTrue);
      expect(service.isConnected, isFalse);
    });

    test('fetchLogs supports cancellation mid-query', () async {
      final fakeClient = _FakeConductorClient(
        minDate: DateTime(2026, 12, 1),
        maxDate: DateTime(2026, 12, 3),
        rowsPerChunk: [
          [DateTime(2026, 12, 3, 12, 5), '10.101.50.10', 'user', 'warning', 'app', 'msg'],
        ],
      );
      final service = ConductorLogService(clientFactory: (_) async => fakeClient);
      await service.connect(const ConductorConnectionConfig());

      var cancelAfter = 0;
      final res = await service.fetchLogs(
        start: DateTime(2026, 12, 3, 12, 0),
        end: DateTime(2026, 12, 3, 13, 0), // 6 chunks
        isCancelled: () => cancelAfter++ >= 2,
      );

      expect(res.cancelled, isTrue);
      expect(res.chunksCompleted, 2);
      expect(res.records.length, 2);
      await service.disconnect();
    });
  });

  group('ConductorImportDialog & ViewModel Integration', () {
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

    testWidgets('Connects, switches modes, and pulls logs into SyslogViewModel', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final fakeClient = _FakeConductorClient(
        minDate: DateTime(2026, 12, 3, 10, 0),
        maxDate: DateTime(2026, 12, 3, 10, 20),
        rowsPerChunk: [
          [
            DateTime(2026, 12, 3, 10, 5),
            '10.101.50.77',
            'daemon',
            'crit',
            'Net3Gateway',
            'DMX output port 2 offline',
          ],
        ],
      );
      final service = ConductorLogService(clientFactory: (_) async => fakeClient);

      await tester.pumpWidget(
        ChangeNotifierProvider<SyslogViewModel>.value(
          value: viewModel,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => ConductorImportDialog.show(ctx, service: service),
                  child: const Text('Open Conductor'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Conductor'));
      await tester.pumpAndSettle();

      expect(find.text('Pull Logs from ETC Conductor'), findsOneWidget);
      expect(find.text('Connect'), findsOneWidget);

      // Connect
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();

      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('Time Range'), findsOneWidget);
      expect(find.text('Duration'), findsOneWidget);
      expect(find.textContaining('Available logs:'), findsOneWidget);

      // Pull Logs
      await tester.tap(find.text('Pull Logs'));
      await tester.pumpAndSettle();

      // Dialog closed and logs imported + deduplicated into session
      expect(find.text('Pull Logs from ETC Conductor'), findsNothing);
      expect(viewModel.totalLogCount, 1);
      expect(viewModel.logs.first.remoteIp, '10.101.50.77');
      expect(viewModel.ipCounts['10.101.50.77'], 1);
      expect(viewModel.loadedFileName, 'Conductor (10.101.50.60)');

      await service.disconnect();
    });
  });
}
