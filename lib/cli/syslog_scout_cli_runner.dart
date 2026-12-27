import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:network_suite_shared/network_suite_shared_core.dart';

import '../data/services/database/shared_log_writer_service.dart';
import '../data/services/database/syslog_database_service.dart';
import '../data/services/export/syslog_export_formatter.dart';
import '../data/services/listener/syslog_listener_service.dart';
import '../data/services/network/network_adapter_service.dart';
import '../domain/models/syslog_facility.dart';
import '../domain/models/syslog_filter.dart';
import '../domain/models/syslog_record.dart';
import '../domain/models/syslog_severity.dart';

/// Canonical Syslog Scout version constant shared across CLI and Control Server.
const String syslogScoutVersion = '0.9.2+1';

/// Pure-Dart CLI runner for **Syslog Scout** (`syslog_scout_cli`), exposing
/// headless RFC 3164/5424 UDP/TCP syslog ingestion, `serve` daemon mode with
/// [SuiteControlServer] on port `44104`, SQLite query/export/clear, adapter
/// discovery, and `gui` control commands.
class SyslogScoutCliRunner extends SuiteCliRunner {
  SyslogScoutCliRunner({
    super.outSink,
    super.errSink,
    super.hasTerminal,
    super.environment,
  }) : _shutdownHook = _ShutdownHook(),
       super(
         appId: 'syslog-scout',
         appName: 'Syslog Scout',
         version: syslogScoutVersion,
         executableName: 'syslog_scout_cli',
         description:
             'Syslog Scout pure-Dart CLI worker — RFC 3164/5424 UDP/TCP collector, '
             'headless serve daemon, and shared_logs.db query/export tool.',
         defaultControlPort: SuiteControlPorts.syslogScout,
         supportedModes: const ['headless', 'serve', 'connect'],
         onShutdown: null,
       ) {
    addCommand(_ListenCommand(_shutdownHook));
    addCommand(_ServeCommand(_shutdownHook));
    addCommand(_QueryCommand());
    addCommand(_ExportCommand());
    addCommand(_ClearCommand());
    addCommand(_AdaptersCommand());
    addCommand(_GuiCommand());
  }

  final _ShutdownHook _shutdownHook;

  @override
  Future<void> Function()? get onShutdown => _shutdownHook.trigger;

  /// Triggers any active long-running command (`listen` / `serve`) to stop
  /// gracefully. Exposed for tests and OS signal handling.
  Future<void> requestGracefulShutdown() => _shutdownHook.trigger();
}

class _ShutdownHook {
  Future<void> Function()? _handler;

  void register(Future<void> Function()? handler) {
    _handler = handler;
  }

  Future<void> trigger() async {
    final fn = _handler;
    if (fn != null) {
      await fn();
    }
  }
}

/// Converts a [SyslogRecord] into the canonical CLI JSON event map.
Map<String, dynamic> syslogRecordToCliJson(SyslogRecord r) {
  return {
    if (r.id != null) 'id': r.id,
    'timestampUtc': DateTime.fromMillisecondsSinceEpoch(
      r.receivedAtMs,
      isUtc: true,
    ).toIso8601String(),
    'receivedAtMs': r.receivedAtMs,
    'sourceIp': r.remoteIp,
    'sourcePort': r.remotePort,
    'transport': r.transport,
    'facility': r.facility.code,
    'facilityName': r.facility.nameStr,
    'severity': r.severity.code,
    'severityName': r.severity.label,
    if (r.hostname != null && r.hostname!.isNotEmpty) 'hostname': r.hostname,
    if (r.appName != null && r.appName!.isNotEmpty) 'appName': r.appName,
    if (r.procId != null && r.procId!.isNotEmpty) 'procId': r.procId,
    if (r.msgId != null && r.msgId!.isNotEmpty) 'msgId': r.msgId,
    'message': r.message,
  };
}

/// Converts a [SharedSyslogEvent] into the canonical CLI JSON event map.
Map<String, dynamic> sharedEventToCliJson(SharedSyslogEvent e) {
  final fac = SyslogFacility.fromCode(e.facility);
  final sev = SyslogSeverity.fromCode(e.severity);
  return {
    if (e.id != null) 'id': e.id,
    'timestampUtc': DateTime.fromMillisecondsSinceEpoch(
      e.receivedAtMs,
      isUtc: true,
    ).toIso8601String(),
    'receivedAtMs': e.receivedAtMs,
    'sourceIp': e.sourceIp,
    if (e.sourceMac != null && e.sourceMac!.isNotEmpty) 'sourceMac': e.sourceMac,
    'facility': e.facility,
    'facilityName': fac.nameStr,
    'severity': e.severity,
    'severityName': sev.label,
    if (e.hostname != null && e.hostname!.isNotEmpty) 'hostname': e.hostname,
    if (e.appName != null && e.appName!.isNotEmpty) 'appName': e.appName,
    if (e.parsedPort != null && e.parsedPort!.isNotEmpty)
      'parsedPort': e.parsedPort,
    'ingestedBy': e.ingestedBy,
    'message': e.message,
  };
}

/// Converts a [SharedSyslogEvent] to a [SyslogRecord] for CSV/JSON export.
SyslogRecord sharedEventToSyslogRecord(SharedSyslogEvent e) {
  return SyslogRecord(
    id: e.id,
    receivedAtMs: e.receivedAtMs,
    remoteIp: e.sourceIp,
    remotePort: 0,
    transport: e.ingestedBy,
    facility: SyslogFacility.fromCode(e.facility),
    severity: SyslogSeverity.fromCode(e.severity),
    timestampStr: e.deviceTimestamp,
    hostname: e.hostname,
    appName: e.appName ?? e.ingestedBy,
    message: e.message,
    rawPayload: e.rawPayload ?? e.message,
  );
}

int? _parseOptionalInt(String? raw, String flagName, {int? min, int? max}) {
  if (raw == null || raw.trim().isEmpty) return null;
  final parsed = int.tryParse(raw.trim());
  if (parsed == null) {
    throw SuiteCliException(
      exitCode: SuiteExitCode.usageError,
      code: 'INVALID_ARGUMENT',
      message: 'Invalid integer value for --$flagName: "$raw".',
    );
  }
  if (min != null && parsed < min) {
    throw SuiteCliException(
      exitCode: SuiteExitCode.usageError,
      code: 'INVALID_ARGUMENT',
      message: '--$flagName must be >= $min (got $parsed).',
    );
  }
  if (max != null && parsed > max) {
    throw SuiteCliException(
      exitCode: SuiteExitCode.usageError,
      code: 'INVALID_ARGUMENT',
      message: '--$flagName must be <= $max (got $parsed).',
    );
  }
  return parsed;
}

double? _parseOptionalPositiveDouble(String? raw, String flagName) {
  if (raw == null || raw.trim().isEmpty) return null;
  final parsed = double.tryParse(raw.trim());
  if (parsed == null || parsed <= 0) {
    throw SuiteCliException(
      exitCode: SuiteExitCode.usageError,
      code: 'INVALID_ARGUMENT',
      message: '--$flagName must be a positive number (got "$raw").',
    );
  }
  return parsed;
}

int? _parseOptionalSinceMs(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final dt = DateTime.tryParse(raw.trim());
  if (dt == null) {
    throw SuiteCliException(
      exitCode: SuiteExitCode.usageError,
      code: 'INVALID_ARGUMENT',
      message: 'Invalid ISO-8601 timestamp for --since: "$raw".',
    );
  }
  return dt.toUtc().millisecondsSinceEpoch;
}

/// Queries either `shared_logs.db` or the local `syslog_local.db` routed through
/// [SuitePaths], returning both normalized CLI JSON maps and [SyslogRecord]s.
Future<({List<Map<String, dynamic>> jsonEvents, List<SyslogRecord> records})>
_querySyslogDb({
  required String dbChoice,
  String? sourceIp,
  int? minSeverity,
  String? search,
  int? sinceMs,
  int limit = 100,
}) async {
  if (dbChoice == 'shared') {
    final sharedDb = SharedLogDatabase();
    await sharedDb.init();
    try {
      final fetchLimit = (search != null && search.trim().isNotEmpty)
          ? (limit * 10).clamp(limit, 50000)
          : limit;
      List<SharedSyslogEvent> events;
      if (sinceMs != null) {
        final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
        events = await sharedDb.getEventsInRange(
          sinceMs,
          nowMs + 86400000,
          sourceIp: sourceIp,
          maxSeverity: minSeverity,
          limit: fetchLimit,
        );
      } else {
        events = await sharedDb.getRecentEvents(
          limit: fetchLimit,
          sourceIp: sourceIp,
          maxSeverity: minSeverity,
        );
      }

      if (search != null && search.trim().isNotEmpty) {
        final needle = search.trim().toLowerCase();
        events = events.where((e) {
          return e.message.toLowerCase().contains(needle) ||
              (e.hostname?.toLowerCase().contains(needle) ?? false) ||
              (e.appName?.toLowerCase().contains(needle) ?? false) ||
              e.sourceIp.toLowerCase().contains(needle) ||
              e.ingestedBy.toLowerCase().contains(needle);
        }).toList();
      }

      if (events.length > limit) {
        events = events.sublist(0, limit);
      }

      return (
        jsonEvents: events.map(sharedEventToCliJson).toList(growable: false),
        records: events.map(sharedEventToSyslogRecord).toList(growable: false),
      );
    } finally {
      sharedDb.dispose();
    }
  } else {
    final localDb = SyslogDatabaseService.openLocal();
    try {
      final selectedSevs = minSeverity != null
          ? SyslogSeverity.values.where((s) => s.code <= minSeverity).toSet()
          : const <SyslogSeverity>{};
      final filter = SyslogFilterCriteria(
        remoteIp: sourceIp?.trim() ?? '',
        selectedSeverities: selectedSevs,
        searchQuery: search?.trim() ?? '',
        timeStartMs: sinceMs,
      );
      final records = localDb.queryLogs(limit: limit, filter: filter);
      return (
        jsonEvents: records.map(syslogRecordToCliJson).toList(growable: false),
        records: records,
      );
    } finally {
      localDb.close();
    }
  }
}

String _renderEventsTable(List<Map<String, dynamic>> events) {
  if (events.isEmpty) return 'No syslog events matched.';
  final buf = StringBuffer();
  buf.writeln(
    '${'TIMESTAMP (UTC)'.padRight(25)} ${'SOURCE IP'.padRight(16)} '
    '${'SEV'.padRight(9)} ${'APP'.padRight(16)} MESSAGE',
  );
  buf.writeln('-' * 96);
  for (final e in events) {
    final ts = (e['timestampUtc'] as String? ?? '').padRight(25);
    final ip = (e['sourceIp'] as String? ?? '').padRight(16);
    final sev = (e['severityName'] as String? ?? '').padRight(9);
    final app = ((e['appName'] as String?) ?? (e['ingestedBy'] as String?) ?? '-')
        .padRight(16);
    final msg = e['message'] as String? ?? '';
    buf.writeln('$ts $ip $sev $app $msg');
  }
  return buf.toString().trimRight();
}

// =============================================================================
// listen
// =============================================================================

class _ListenCommand extends SuiteCliCommand {
  _ListenCommand(this._shutdownHook) {
    argParser
      ..addOption(
        'port',
        defaultsTo: '5140',
        valueHelp: 'port',
        help: 'UDP/TCP port to bind (use 0 for an ephemeral OS port).',
      )
      ..addOption(
        'protocol',
        allowed: const ['udp', 'tcp', 'both'],
        defaultsTo: 'both',
        help: 'Transport protocol to listen on.',
      )
      ..addOption(
        'bind',
        valueHelp: 'ip',
        help: 'Bind IPv4 address (defaults to --adapter-ip or 0.0.0.0).',
      )
      ..addOption(
        'duration',
        valueHelp: 'seconds',
        help: 'Stop listening after this many seconds.',
      )
      ..addOption(
        'max-events',
        valueHelp: 'n',
        help: 'Stop listening after receiving N syslog events.',
      )
      ..addFlag(
        'write-shared-db',
        negatable: true,
        defaultsTo: false,
        help: 'Mirror received live events into shared_logs.db.',
      )
      ..addFlag(
        'stream',
        negatable: false,
        help: 'Stream each received event as an NDJSON line to stdout.',
      );
  }

  final _ShutdownHook _shutdownHook;

  @override
  String get name => 'listen';

  @override
  String get description =>
      'Listen for RFC 3164/5424 UDP/TCP syslog messages headlessly.';

  @override
  Future<int> run() async {
    final res = argResults!;
    final port = _parseOptionalInt(res.option('port'), 'port', min: 0, max: 65535)!;
    final protocol = res.option('protocol')!;
    final bind = (res.option('bind')?.trim().isNotEmpty == true)
        ? res.option('bind')!.trim()
        : (suiteRunner.adapterIp ?? '0.0.0.0');
    final durationSec = _parseOptionalPositiveDouble(
      res.option('duration'),
      'duration',
    );
    final maxEvents = _parseOptionalInt(
      res.option('max-events'),
      'max-events',
      min: 1,
    );
    final writeSharedDb = res.flag('write-shared-db');
    final streamMode = res.flag('stream');

    final enableUdp = protocol == 'udp' || protocol == 'both';
    final enableTcp = protocol == 'tcp' || protocol == 'both';

    final localDb = SyslogDatabaseService.openLocal();
    SharedLogDatabase? sharedDb;
    SharedLogWriterService? sharedWriter;

    if (writeSharedDb) {
      sharedDb = SharedLogDatabase();
      await sharedDb.init();
      sharedWriter = SharedLogWriterService(
        sharedLogDatabase: sharedDb,
        enabled: true,
        enablePeriodicPruneTimer: false,
      );
    }

    final collected = <SyslogRecord>[];
    final stopCompleter = Completer<void>();
    Timer? durationTimer;
    Timer? globalTimeoutTimer;

    void requestStop() {
      if (!stopCompleter.isCompleted) {
        stopCompleter.complete();
      }
    }

    final listener = SyslogListenerService(
      onBatchReceived: (batch) {
        final inserted = localDb.insertBatch(batch);
        sharedWriter?.enqueue(inserted);

        for (final record in inserted) {
          if (maxEvents != null && collected.length >= maxEvents) {
            break;
          }
          collected.add(record);
          if (streamMode) {
            output.writePrimary(jsonEncode(syslogRecordToCliJson(record)));
          }
        }

        if (maxEvents != null && collected.length >= maxEvents) {
          requestStop();
        }
      },
      onStatusChanged: (_) {},
    );

    _shutdownHook.register(() async => requestStop());

    try {
      try {
        await listener.start(
          port: port,
          bindAddress: bind,
          enableUdp: enableUdp,
          enableTcp: enableTcp,
        );
      } catch (e) {
        final msg = e.toString();
        if (msg.contains('Permission denied') || msg.contains('10013')) {
          return emitFailure(
            exitCode: SuiteExitCode.permissionDenied,
            code: 'PERMISSION_DENIED',
            message: msg,
          );
        }
        return emitFailure(
          exitCode: SuiteExitCode.runtimeError,
          code: 'BIND_FAILED',
          message: msg,
        );
      }

      final boundPort = listener.boundPort ?? port;
      output.writeVerbose(
        'Listening on $bind:$boundPort ($protocol)'
        '${writeSharedDb ? ' [shared_logs.db enabled]' : ''}',
      );

      if (durationSec != null) {
        durationTimer = Timer(
          Duration(milliseconds: (durationSec * 1000).round()),
          requestStop,
        );
      }
      final globalTimeout = suiteRunner.timeoutDuration;
      if (globalTimeout != null) {
        globalTimeoutTimer = Timer(globalTimeout, requestStop);
      }

      await stopCompleter.future;

      await listener.stop();
      if (sharedWriter != null) {
        await sharedWriter.dispose();
      }

      final jsonEvents = collected
          .map(syslogRecordToCliJson)
          .toList(growable: false);

      if (streamMode) {
        return SuiteExitCode.ok;
      }

      return emitSuccess(
        {
          'bind': bind,
          'port': boundPort,
          'protocol': protocol,
          'eventsReceived': collected.length,
          'sharedDbWritten': writeSharedDb ? collected.length : 0,
          'events': jsonEvents,
        },
        tableRenderer: (_) => _renderEventsTable(jsonEvents),
      );
    } finally {
      _shutdownHook.register(null);
      durationTimer?.cancel();
      globalTimeoutTimer?.cancel();
      await listener.stop();
      if (sharedWriter != null) {
        await sharedWriter.dispose();
      }
      sharedDb?.dispose();
      localDb.close();
    }
  }
}

// =============================================================================
// serve
// =============================================================================

class _ServeCommand extends SuiteCliCommand {
  _ServeCommand(this._shutdownHook) {
    argParser
      ..addOption(
        'port',
        defaultsTo: '5140',
        valueHelp: 'port',
        help: 'UDP/TCP syslog listener port (use 0 for ephemeral port).',
      )
      ..addOption(
        'protocol',
        allowed: const ['udp', 'tcp', 'both'],
        defaultsTo: 'both',
        help: 'Transport protocol to listen on.',
      )
      ..addOption(
        'bind',
        valueHelp: 'ip',
        help: 'Bind IPv4 address (defaults to --adapter-ip or 0.0.0.0).',
      )
      ..addFlag(
        'write-shared-db',
        negatable: true,
        defaultsTo: true,
        help: 'Mirror received live events into shared_logs.db.',
      );
  }

  final _ShutdownHook _shutdownHook;

  @override
  String get name => 'serve';

  @override
  String get description =>
      'Run headless syslog collector daemon with SuiteControlServer (port 44104).';

  @override
  String get executionMode => 'serve';

  @override
  Future<int> run() async {
    final res = argResults!;
    final syslogPort =
        _parseOptionalInt(res.option('port'), 'port', min: 0, max: 65535)!;
    final protocol = res.option('protocol')!;
    final bind = (res.option('bind')?.trim().isNotEmpty == true)
        ? res.option('bind')!.trim()
        : (suiteRunner.adapterIp ?? '0.0.0.0');
    final writeSharedDb = res.flag('write-shared-db');

    final enableUdp = protocol == 'udp' || protocol == 'both';
    final enableTcp = protocol == 'tcp' || protocol == 'both';

    final controlPort =
        suiteRunner.controlPortOption ?? SuiteControlPorts.syslogScout;
    final controlHost = suiteRunner.controlHost;
    final controlToken = suiteRunner.controlToken;

    final localDb = SyslogDatabaseService.openLocal();
    SharedLogDatabase? sharedDb;
    SharedLogWriterService? sharedWriter;

    if (writeSharedDb) {
      sharedDb = SharedLogDatabase();
      await sharedDb.init();
      sharedWriter = SharedLogWriterService(
        sharedLogDatabase: sharedDb,
        enabled: true,
        enablePeriodicPruneTimer: false,
      );
    }

    var eventsReceived = 0;
    final shutdownCompleter = Completer<void>();

    void triggerShutdown() {
      if (!shutdownCompleter.isCompleted) {
        shutdownCompleter.complete();
      }
    }

    final listener = SyslogListenerService(
      onBatchReceived: (batch) {
        final inserted = localDb.insertBatch(batch);
        eventsReceived += inserted.length;
        sharedWriter?.enqueue(inserted);
      },
      onStatusChanged: (_) {},
    );

    SuiteControlServer? controlServer;
    _shutdownHook.register(() async => triggerShutdown());

    try {
      // 1. Bind syslog listener first so the collector is ready before
      //    run/syslog-scout.json is advertised.
      try {
        await listener.start(
          port: syslogPort,
          bindAddress: bind,
          enableUdp: enableUdp,
          enableTcp: enableTcp,
        );
      } catch (e) {
        final msg = e.toString();
        if (msg.contains('Permission denied') || msg.contains('10013')) {
          return emitFailure(
            exitCode: SuiteExitCode.permissionDenied,
            code: 'PERMISSION_DENIED',
            message: msg,
          );
        }
        return emitFailure(
          exitCode: SuiteExitCode.runtimeError,
          code: 'BIND_FAILED',
          message: msg,
        );
      }

      // 2. Start SuiteControlServer and write run/syslog-scout.json once bound.
      controlServer = SuiteControlServer(
        appId: 'syslog-scout',
        version: syslogScoutVersion,
        port: controlPort,
        host: controlHost,
        mode: 'serve',
        authToken: controlToken,
        runtimeRegistry: SuiteRuntimeRegistry(),
        onStatus: () => {
          'listening': listener.status.isListening,
          'bind': bind,
          'syslogPort': listener.boundPort ?? syslogPort,
          'udpPort': listener.boundUdpPort,
          'tcpPort': listener.boundTcpPort,
          'protocol': protocol,
          'writeSharedDb': writeSharedDb,
          'eventsReceived': eventsReceived,
          'totalBytesReceived': listener.status.totalBytesReceived,
          'messagesPerSecond': listener.status.messagesPerSecond,
          'localDbCount': localDb.countLogs(const SyslogFilterCriteria()),
        },
        onCapabilities: () => {
          ...suiteRunner.describeCapabilities(),
          'actions': const ['query', 'clear', 'flush', 'start', 'stop'],
        },
        onResults: () {
          final records = localDb.queryLogs(
            limit: 200,
            filter: const SyslogFilterCriteria(),
          );
          return {
            'totalCount': localDb.countLogs(const SyslogFilterCriteria()),
            'eventsReceived': eventsReceived,
            'events': records
                .map(syslogRecordToCliJson)
                .toList(growable: false),
          };
        },
        onAction: (actionName, params) async {
          switch (actionName) {
            case 'flush':
              await sharedWriter?.flush();
              return {
                'flushed': true,
                'eventsReceived': eventsReceived,
              };
            case 'query':
              final dbChoice = (params['db'] as String?)?.trim() ?? 'local';
              final limit = (params['limit'] as num?)?.toInt() ?? 100;
              final minSev = (params['minSeverity'] as num?)?.toInt();
              final sourceIp = params['sourceIp'] as String?;
              final search = params['search'] as String?;
              final sinceStr = params['since'] as String?;
              final sinceMs =
                  sinceStr != null ? _parseOptionalSinceMs(sinceStr) : null;
              if (dbChoice == 'local') {
                final selectedSevs = minSev != null
                    ? SyslogSeverity.values
                        .where((s) => s.code <= minSev)
                        .toSet()
                    : const <SyslogSeverity>{};
                final records = localDb.queryLogs(
                  limit: limit,
                  filter: SyslogFilterCriteria(
                    remoteIp: sourceIp?.trim() ?? '',
                    selectedSeverities: selectedSevs,
                    searchQuery: search?.trim() ?? '',
                    timeStartMs: sinceMs,
                  ),
                );
                return {
                  'db': 'local',
                  'totalMatched': records.length,
                  'events': records
                      .map(syslogRecordToCliJson)
                      .toList(growable: false),
                };
              }
              await sharedWriter?.flush();
              final queried = await _querySyslogDb(
                dbChoice: 'shared',
                sourceIp: sourceIp,
                minSeverity: minSev,
                search: search,
                sinceMs: sinceMs,
                limit: limit,
              );
              return {
                'db': 'shared',
                'totalMatched': queried.jsonEvents.length,
                'events': queried.jsonEvents,
              };
            case 'clear':
              final dbChoice = (params['db'] as String?)?.trim() ?? 'local';
              if (dbChoice == 'shared') {
                final deleted =
                    await sharedWriter?.clearSharedLogDb() ?? 0;
                return {'db': 'shared', 'deletedCount': deleted};
              }
              final count = localDb.countLogs(const SyslogFilterCriteria());
              localDb.clearAll();
              return {'db': 'local', 'deletedCount': count};
            case 'stop':
              await listener.stop();
              await sharedWriter?.flush();
              return {'listening': false};
            case 'start':
              await listener.start(
                port: (params['port'] as num?)?.toInt() ?? syslogPort,
                bindAddress: (params['bind'] as String?) ?? bind,
                enableUdp: enableUdp,
                enableTcp: enableTcp,
              );
              return {
                'listening': true,
                'syslogPort': listener.boundPort ?? syslogPort,
              };
            default:
              throw ArgumentError('Unknown action: $actionName');
          }
        },
        onShutdown: () async {
          triggerShutdown();
        },
      );

      final boundControlPort = await controlServer.start();
      output.writeDiagnostic(
        'Syslog Scout serve daemon listening on $bind:${listener.boundPort ?? syslogPort} '
        '($protocol); SuiteControlServer on http://$controlHost:$boundControlPort',
      );

      await shutdownCompleter.future;
      return SuiteExitCode.ok;
    } finally {
      _shutdownHook.register(null);
      await listener.stop();
      if (sharedWriter != null) {
        await sharedWriter.dispose();
      }
      await controlServer?.stop();
      sharedDb?.dispose();
      localDb.close();
    }
  }
}

// =============================================================================
// query
// =============================================================================

class _QueryCommand extends SuiteCliCommand {
  _QueryCommand() {
    argParser
      ..addOption('source-ip', valueHelp: 'ip', help: 'Filter by source IP.')
      ..addOption(
        'min-severity',
        valueHelp: '0-7',
        help: 'Include events at or more severe than RFC 5424 severity code (0=Emerg..7=Debug).',
      )
      ..addOption('search', valueHelp: 'text', help: 'Case-insensitive text search.')
      ..addOption('since', valueHelp: 'iso8601', help: 'Return events since ISO-8601 timestamp.')
      ..addOption('limit', defaultsTo: '100', valueHelp: 'n', help: 'Maximum events to return.')
      ..addOption(
        'db',
        allowed: const ['shared', 'local'],
        defaultsTo: 'shared',
        help: 'Database to query (shared_logs.db or local syslog_local.db).',
      );
  }

  @override
  String get name => 'query';

  @override
  String get description =>
      'Query stored syslog events from shared_logs.db or local SQLite DB.';

  @override
  Future<int> run() async {
    final res = argResults!;
    final dbChoice = res.option('db')!;
    final sourceIp = res.option('source-ip');
    final minSeverity = _parseOptionalInt(
      res.option('min-severity'),
      'min-severity',
      min: 0,
      max: 7,
    );
    final search = res.option('search');
    final sinceMs = _parseOptionalSinceMs(res.option('since'));
    final limit = _parseOptionalInt(res.option('limit'), 'limit', min: 1)!;

    final result = await _querySyslogDb(
      dbChoice: dbChoice,
      sourceIp: sourceIp,
      minSeverity: minSeverity,
      search: search,
      sinceMs: sinceMs,
      limit: limit,
    );

    return emitSuccess(
      {
        'db': dbChoice,
        'totalMatched': result.jsonEvents.length,
        'events': result.jsonEvents,
      },
      tableRenderer: (_) => _renderEventsTable(result.jsonEvents),
    );
  }
}

// =============================================================================
// export
// =============================================================================

class _ExportCommand extends SuiteCliCommand {
  _ExportCommand() {
    argParser
      ..addOption(
        'format',
        allowed: const ['csv', 'json'],
        mandatory: true,
        help: 'Export file format (csv or json).',
      )
      ..addOption('source-ip', valueHelp: 'ip', help: 'Filter by source IP.')
      ..addOption(
        'min-severity',
        valueHelp: '0-7',
        help: 'Include events at or more severe than severity code (0..7).',
      )
      ..addOption('search', valueHelp: 'text', help: 'Case-insensitive text search.')
      ..addOption('since', valueHelp: 'iso8601', help: 'Return events since ISO-8601 timestamp.')
      ..addOption('limit', defaultsTo: '10000', valueHelp: 'n', help: 'Maximum events to export.')
      ..addOption(
        'db',
        allowed: const ['shared', 'local'],
        defaultsTo: 'shared',
        help: 'Source database (shared_logs.db or local syslog_local.db).',
      )
      ..addOption(
        'out',
        valueHelp: 'file',
        help: 'Destination file path for exported CSV or JSON.',
      );
  }

  @override
  String get name => 'export';

  @override
  String get description => 'Export filtered syslog records to CSV or JSON.';

  @override
  Future<int> run() async {
    final res = argResults!;
    final fmt = res.option('format')!;
    final outPath = res.option('out')?.trim().isNotEmpty == true
        ? res.option('out')!.trim()
        : suiteRunner.globalResults?.option('out')?.trim();

    if (outPath == null || outPath.isEmpty) {
      return emitFailure(
        exitCode: SuiteExitCode.usageError,
        code: 'MISSING_OUT_FILE',
        message: 'Option --out <file> is required for export.',
      );
    }

    final dbChoice = res.option('db')!;
    final sourceIp = res.option('source-ip');
    final minSeverity = _parseOptionalInt(
      res.option('min-severity'),
      'min-severity',
      min: 0,
      max: 7,
    );
    final search = res.option('search');
    final sinceMs = _parseOptionalSinceMs(res.option('since'));
    final limit = _parseOptionalInt(res.option('limit'), 'limit', min: 1)!;

    final result = await _querySyslogDb(
      dbChoice: dbChoice,
      sourceIp: sourceIp,
      minSeverity: minSeverity,
      search: search,
      sinceMs: sinceMs,
      limit: limit,
    );

    final content = fmt == 'csv'
        ? SyslogExportFormatter.logsToCsv(result.records)
        : SyslogExportFormatter.logsToJson(result.records);

    final outFile = File(outPath);
    if (!outFile.parent.existsSync()) {
      outFile.parent.createSync(recursive: true);
    }
    await outFile.writeAsString(content);

    return emitSuccess({
      'outputFile': outPath,
      'format': fmt,
      'db': dbChoice,
      'rowCount': result.records.length,
    });
  }
}

// =============================================================================
// clear
// =============================================================================

class _ClearCommand extends SuiteCliCommand {
  _ClearCommand() {
    argParser
      ..addOption(
        'db',
        allowed: const ['local', 'shared'],
        defaultsTo: 'local',
        help: 'Database to purge (local or shared).',
      )
      ..addFlag(
        'yes',
        negatable: false,
        help: 'Required safety confirmation to purge stored syslog records.',
      );
  }

  @override
  String get name => 'clear';

  @override
  String get description =>
      'Purge stored syslog records from local or shared SQLite database.';

  @override
  Future<int> run() async {
    final res = argResults!;
    final dbChoice = res.option('db')!;
    final confirmed = res.flag('yes');

    if (!confirmed) {
      return emitFailure(
        exitCode: SuiteExitCode.permissionDenied,
        code: 'CONFIRMATION_REQUIRED',
        message:
            'Refusing to purge $dbChoice syslog database without --yes confirmation.',
      );
    }

    if (dbChoice == 'shared') {
      final sharedDb = SharedLogDatabase();
      await sharedDb.init();
      try {
        final deleted = await sharedDb.pruneOldEvents(
          maxAge: Duration.zero,
          maxRows: 0,
        );
        return emitSuccess({
          'db': 'shared',
          'deletedCount': deleted,
        });
      } finally {
        sharedDb.dispose();
      }
    } else {
      final localDb = SyslogDatabaseService.openLocal();
      try {
        final existing = localDb.countLogs(const SyslogFilterCriteria());
        localDb.clearAll();
        return emitSuccess({
          'db': 'local',
          'deletedCount': existing,
        });
      } finally {
        localDb.close();
      }
    }
  }
}

// =============================================================================
// adapters
// =============================================================================

class _AdaptersCommand extends SuiteCliCommand {
  @override
  String get name => 'adapters';

  @override
  String get description => 'List available local IPv4 network adapters.';

  @override
  Future<int> run() async {
    final adapters = await NetworkAdapterService.getAvailableAdapters();
    final rows = adapters
        .map(
          (a) => {
            'name': a.name,
            'ipv4': a.ipAddress,
            'isAll': a.isAllInterfaces,
          },
        )
        .toList(growable: false);

    return emitSuccess(
      {
        'count': rows.length,
        'adapters': rows,
      },
      tableRenderer: (_) {
        final buf = StringBuffer();
        buf.writeln('${'NAME'.padRight(28)} IPV4');
        buf.writeln('-' * 48);
        for (final row in rows) {
          buf.writeln(
            '${(row['name'] as String).padRight(28)} ${row['ipv4']}',
          );
        }
        return buf.toString().trimRight();
      },
    );
  }
}

// =============================================================================
// gui status | results | shutdown
// =============================================================================

class _GuiCommand extends SuiteCliCommand {
  _GuiCommand() {
    addSubcommand(_GuiActionSubcommand('status', 'Query GET /status on running instance.'));
    addSubcommand(_GuiActionSubcommand('results', 'Query GET /results on running instance.'));
    addSubcommand(_GuiActionSubcommand('shutdown', 'Send POST /shutdown to running instance.'));
  }

  @override
  String get name => 'gui';

  @override
  String get description =>
      'Inspect or shut down a running Syslog Scout GUI or serve instance.';
}

class _GuiActionSubcommand extends SuiteCliCommand {
  _GuiActionSubcommand(this.name, this.description);

  @override
  final String name;

  @override
  final String description;

  @override
  String get executionMode => 'connect';

  @override
  Future<int> run() async {
    final client = SuiteControlClient.resolve(
      appIdOrAlias: 'syslog-scout',
      hostOverride: suiteRunner.controlHost,
      portOverride: suiteRunner.controlPortOption,
      tokenOverride: suiteRunner.controlToken,
      timeout: suiteRunner.timeoutDuration ?? const Duration(seconds: 5),
    );

    final SuiteCliEnvelope response;
    switch (name) {
      case 'status':
        response = await client.getStatus();
      case 'results':
        response = await client.getResults();
      case 'shutdown':
        response = await client.shutdown();
      default:
        return emitFailure(
          exitCode: SuiteExitCode.usageError,
          code: 'UNKNOWN_SUBCOMMAND',
          message: 'Unknown gui subcommand: $name',
        );
    }

    if (!response.ok) {
      return emitFailure(
        exitCode: SuiteExitCode.runtimeError,
        code: response.error?.code ?? 'CONTROL_ERROR',
        message: response.error?.message ?? 'Control server returned error.',
        data: response.data,
      );
    }

    return emitSuccess(response.data);
  }
}
