import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:network_suite_shared/network_suite_shared_core.dart';
import 'package:path/path.dart' as p;
import 'package:syslog_scout/cli/syslog_scout_cli_runner.dart';

Future<int> _pickFreeUdpPort() async {
  final sock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = sock.port;
  sock.close();
  return port;
}

Future<int> _pickFreeTcpPort() async {
  final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = srv.port;
  await srv.close();
  return port;
}

Future<void> _sendUdp(int port, String message) async {
  final sender = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
  try {
    sender.send(
      utf8.encode(message),
      InternetAddress.loopbackIPv4,
      port,
    );
  } finally {
    sender.close();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('syslog_scout_cli_test_');
  });

  tearDown(() async {
    SuitePaths.resetOverrides();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<({int code, String stdout, String stderr, Map<String, dynamic>? json})>
  runCli(List<String> args) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final runner = SyslogScoutCliRunner(
      outSink: out,
      errSink: err,
      hasTerminal: false,
    );
    final code = await runner.run(['--data-dir', tempDir.path, ...args]);
    Map<String, dynamic>? decoded;
    final outText = out.toString().trim();
    if (outText.startsWith('{')) {
      decoded = jsonDecode(outText) as Map<String, dynamic>;
    }
    return (code: code, stdout: outText, stderr: err.toString(), json: decoded);
  }

  group('SyslogScoutCliRunner built-in commands', () {
    test('version returns syslog-scout metadata and port 44104', () async {
      final res = await runCli(['version']);
      expect(res.code, SuiteExitCode.ok);
      expect(res.json, isNotNull);
      expect(res.json!['ok'], isTrue);
      final data = res.json!['data'] as Map<String, dynamic>;
      expect(data['appId'], 'syslog-scout');
      expect(data['defaultControlPort'], 44104);
      expect(data['isSandboxed'], isTrue);
    });

    test('capabilities lists all required subcommands and modes', () async {
      final res = await runCli(['capabilities']);
      expect(res.code, SuiteExitCode.ok);
      final data = res.json!['data'] as Map<String, dynamic>;
      expect(data['supportedModes'], containsAll(['headless', 'serve', 'connect']));
      final cmds = (data['commands'] as List)
          .cast<Map<String, dynamic>>()
          .map((c) => c['name'])
          .toSet();
      expect(
        cmds,
        containsAll([
          'version',
          'capabilities',
          'listen',
          'serve',
          'query',
          'export',
          'clear',
          'adapters',
          'gui',
        ]),
      );
    });

    test('adapters returns at least All Interfaces entry', () async {
      final res = await runCli(['adapters']);
      expect(res.code, SuiteExitCode.ok);
      final data = res.json!['data'] as Map<String, dynamic>;
      expect(data['count'], greaterThanOrEqualTo(1));
      expect(data['adapters'], isList);
    });
  });

  group('SyslogScoutCliRunner listen, query, export, and clear', () {
    test(
      'listen ingests live UDP syslog into local & shared_logs.db, then query/export/clear work',
      () async {
        final udpPort = await _pickFreeUdpPort();

        // Start headless listen waiting for 2 events with shared_logs.db enabled
        final listenFuture = runCli([
          'listen',
          '--port',
          '$udpPort',
          '--protocol',
          'udp',
          '--bind',
          '127.0.0.1',
          '--max-events',
          '2',
          '--duration',
          '5',
          '--write-shared-db',
        ]);

        // Give the listener a brief moment to bind
        await Future<void>.delayed(const Duration(milliseconds: 150));

        // Send 2 realistic switch syslog messages (Error sev 3 & Info sev 6)
        await _sendUdp(
          udpPort,
          '<131>Dec 27 14:00:01 CoreSwitch %LINK-3-UPDOWN: Interface Gi1/0/4 changed state to down',
        );
        await _sendUdp(
          udpPort,
          '<134>Dec 27 14:00:02 CoreSwitch %SYS-6-LOGGINGHOST: Routine status heartbeat',
        );

        final listenRes = await listenFuture;
        expect(listenRes.code, SuiteExitCode.ok, reason: listenRes.stdout);
        final listenData = listenRes.json!['data'] as Map<String, dynamic>;
        expect(listenData['eventsReceived'], 2);
        expect(listenData['sharedDbWritten'], 2);

        // Verify query --db shared with --min-severity 3 returns only the Error event
        final queryShared = await runCli([
          'query',
          '--db',
          'shared',
          '--source-ip',
          '127.0.0.1',
          '--min-severity',
          '3',
          '--search',
          'Gi1/0/4',
        ]);
        expect(queryShared.code, SuiteExitCode.ok);
        final sharedData = queryShared.json!['data'] as Map<String, dynamic>;
        expect(sharedData['totalMatched'], 1);
        final matchedEvent =
            (sharedData['events'] as List).first as Map<String, dynamic>;
        expect(matchedEvent['severity'], 3);
        expect(matchedEvent['message'], contains('Gi1/0/4'));

        // Verify query --db local returns both events
        final queryLocal = await runCli(['query', '--db', 'local']);
        expect(queryLocal.code, SuiteExitCode.ok);
        expect(
          (queryLocal.json!['data'] as Map<String, dynamic>)['totalMatched'],
          2,
        );

        // Verify export CSV and JSON
        final csvPath = p.join(tempDir.path, 'out.csv');
        final jsonPath = p.join(tempDir.path, 'out.json');

        final expCsv = await runCli([
          'export',
          '--format',
          'csv',
          '--db',
          'shared',
          '--out',
          csvPath,
        ]);
        expect(expCsv.code, SuiteExitCode.ok);
        expect(File(csvPath).existsSync(), isTrue);
        expect(File(csvPath).readAsStringSync(), contains('Gi1/0/4'));

        final expJson = await runCli([
          'export',
          '--format',
          'json',
          '--db',
          'shared',
          '--min-severity',
          '3',
          '--out',
          jsonPath,
        ]);
        expect(expJson.code, SuiteExitCode.ok);
        final exportedList = jsonDecode(File(jsonPath).readAsStringSync()) as List;
        expect(exportedList.length, 1);

        // Verify clear without --yes fails with exit code 4 (permissionDenied)
        final clearNoYes = await runCli(['clear', '--db', 'local']);
        expect(clearNoYes.code, SuiteExitCode.permissionDenied);
        expect(clearNoYes.json!['ok'], isFalse);

        // Verify clear --yes purges both local and shared DBs
        final clearLocal = await runCli(['clear', '--db', 'local', '--yes']);
        expect(clearLocal.code, SuiteExitCode.ok);
        expect(
          (clearLocal.json!['data'] as Map<String, dynamic>)['deletedCount'],
          2,
        );

        final clearShared = await runCli(['clear', '--db', 'shared', '--yes']);
        expect(clearShared.code, SuiteExitCode.ok);
        expect(
          (clearShared.json!['data'] as Map<String, dynamic>)['deletedCount'],
          2,
        );
      },
    );
  });

  group('SyslogScoutCliRunner serve daemon & SuiteControlServer E2E', () {
    test(
      'serve writes run/syslog-scout.json, ingests UDP into shared_logs.db, serves gui status/results, and exits cleanly on POST /shutdown',
      () async {
        final syslogPort = await _pickFreeUdpPort();
        final controlPort = await _pickFreeTcpPort();

        final serveOut = StringBuffer();
        final serveErr = StringBuffer();
        final serveRunner = SyslogScoutCliRunner(
          outSink: serveOut,
          errSink: serveErr,
          hasTerminal: false,
        );

        final serveFuture = serveRunner.run([
          '--data-dir',
          tempDir.path,
          '--control-port',
          '$controlPort',
          'serve',
          '--port',
          '$syslogPort',
          '--protocol',
          'udp',
          '--bind',
          '127.0.0.1',
          '--write-shared-db',
        ]);

        // Wait for run/syslog-scout.json to be written (signals bound readiness)
        final runFile = File(
          SuitePaths.runtimeFilePath(
            'syslog-scout',
            dataDirOverride: tempDir.path,
          ),
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!runFile.existsSync() && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(
          runFile.existsSync(),
          isTrue,
          reason: 'Expected run/syslog-scout.json to exist. stderr: $serveErr',
        );

        // Send a live UDP syslog packet to the serve daemon
        await _sendUdp(
          syslogPort,
          '<132>Dec 27 14:10:00 StageSwitch Link Down: 0/4 PoE overload',
        );
        await Future<void>.delayed(const Duration(milliseconds: 150));

        // Flush shared_logs.db via SuiteControlClient action
        final client = SuiteControlClient(
          host: '127.0.0.1',
          port: controlPort,
        );
        final flushRes = await client.invokeAction('flush');
        expect(flushRes.ok, isTrue);

        // Inspect via `gui status` and `gui results` CLI subcommands
        final statusRes = await runCli([
          '--control-port',
          '$controlPort',
          'gui',
          'status',
        ]);
        expect(statusRes.code, SuiteExitCode.ok);
        final statusData = statusRes.json!['data'] as Map<String, dynamic>;
        expect(statusData['listening'], isTrue);
        expect(statusData['eventsReceived'], greaterThanOrEqualTo(1));

        final resultsRes = await runCli([
          '--control-port',
          '$controlPort',
          'gui',
          'results',
        ]);
        expect(resultsRes.code, SuiteExitCode.ok);
        final resultsData = resultsRes.json!['data'] as Map<String, dynamic>;
        expect(resultsData['totalCount'], greaterThanOrEqualTo(1));

        // Verify shared_logs.db received the live event
        final queryRes = await runCli([
          'query',
          '--db',
          'shared',
          '--search',
          'PoE overload',
        ]);
        expect(queryRes.code, SuiteExitCode.ok);
        expect(
          (queryRes.json!['data'] as Map<String, dynamic>)['totalMatched'],
          1,
        );

        // Shut down cleanly via `gui shutdown` (POST /shutdown)
        final shutdownRes = await runCli([
          '--control-port',
          '$controlPort',
          'gui',
          'shutdown',
        ]);
        expect(shutdownRes.code, SuiteExitCode.ok);

        final serveExitCode = await serveFuture.timeout(
          const Duration(seconds: 5),
        );
        expect(serveExitCode, SuiteExitCode.ok);
        expect(runFile.existsSync(), isFalse);
      },
    );
  });
}
