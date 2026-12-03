// Derived from ETCLabs/ConductorLogFoo (https://github.com/ETCLabs/ConductorLogFoo)
// Licensed under the Apache License, Version 2.0.
// See THIRD_PARTY_LICENSES.md for full license and attribution details.

import 'dart:async';

import 'package:postgres/postgres.dart';

import '../../../domain/models/syslog_facility.dart';
import '../../../domain/models/syslog_record.dart';
import '../../../domain/models/syslog_severity.dart';

/// Connection parameters for an ETC Conductor PostgreSQL database.
class ConductorConnectionConfig {
  const ConductorConnectionConfig({
    this.host = '10.101.50.60',
    this.port = 5432,
    this.database = 'etcsyslog',
    this.username = 'etcuser',
    this.password = 'lights',
    this.sslMode = SslMode.disable,
  });

  final String host;
  final int port;
  final String database;
  final String username;
  final String password;
  final SslMode sslMode;

  ConductorConnectionConfig copyWith({
    String? host,
    int? port,
    String? database,
    String? username,
    String? password,
    SslMode? sslMode,
  }) {
    return ConductorConnectionConfig(
      host: host ?? this.host,
      port: port ?? this.port,
      database: database ?? this.database,
      username: username ?? this.username,
      password: password ?? this.password,
      sslMode: sslMode ?? this.sslMode,
    );
  }
}

/// Direction of the window when querying Conductor logs by Duration.
enum ConductorDurationMode {
  before('Before'),
  after('After'),
  around('Around');

  const ConductorDurationMode(this.label);
  final String label;
}

/// Available log timestamp bounds discovered from `msg_extended`.
class ConductorDateRange {
  const ConductorDateRange({
    required this.minDate,
    required this.maxDate,
  });

  final DateTime? minDate;
  final DateTime? maxDate;

  bool get hasData => minDate != null && maxDate != null;
}

/// Result summary returned after pulling logs from ETC Conductor.
class ConductorFetchResult {
  const ConductorFetchResult({
    required this.records,
    required this.chunksCompleted,
    required this.totalChunks,
    this.cancelled = false,
  });

  final List<SyslogRecord> records;
  final int chunksCompleted;
  final int totalChunks;
  final bool cancelled;
}

/// Progress update emitted during chunked Conductor log extraction.
class ConductorFetchProgress {
  const ConductorFetchProgress({
    required this.completedChunks,
    required this.totalChunks,
    required this.fetchedRows,
    required this.statusText,
  });

  final int completedChunks;
  final int totalChunks;
  final int fetchedRows;
  final String statusText;

  double get fraction =>
      totalChunks <= 0 ? 0.0 : (completedChunks / totalChunks).clamp(0.0, 1.0);
}

/// Minimal abstraction over a PostgreSQL query runner so [ConductorLogService]
/// can be cleanly unit tested without a live Conductor appliance.
abstract class ConductorQueryClient {
  Future<List<List<dynamic>>> query(
    String sql, {
    Map<String, dynamic>? parameters,
  });

  Future<void> close();
}

class _PostgresConductorClient implements ConductorQueryClient {
  _PostgresConductorClient(this._connection);

  final Connection _connection;

  @override
  Future<List<List<dynamic>>> query(
    String sql, {
    Map<String, dynamic>? parameters,
  }) async {
    final result = parameters == null || parameters.isEmpty
        ? await _connection.execute(sql)
        : await _connection.execute(
            Sql.named(sql),
            parameters: parameters,
          );
    return result.map((row) => row.toList()).toList();
  }

  @override
  Future<void> close() => _connection.close();
}

typedef ConductorClientFactory = Future<ConductorQueryClient> Function(
  ConductorConnectionConfig config,
);

/// Pure-Dart PostgreSQL client for extracting syslog records from an
/// ETC Conductor appliance (`etcsyslog.msg_extended`).
class ConductorLogService {
  ConductorLogService({ConductorClientFactory? clientFactory})
      : _clientFactory = clientFactory ?? _defaultClientFactory;

  final ConductorClientFactory _clientFactory;
  ConductorQueryClient? _client;
  ConductorConnectionConfig? _activeConfig;

  bool get isConnected => _client != null;
  ConductorConnectionConfig? get activeConfig => _activeConfig;

  static Future<ConductorQueryClient> _defaultClientFactory(
    ConductorConnectionConfig config,
  ) async {
    final conn = await Connection.open(
      Endpoint(
        host: config.host.trim(),
        port: config.port,
        database: config.database.trim(),
        username: config.username.trim(),
        password: config.password,
      ),
      settings: ConnectionSettings(
        sslMode: config.sslMode,
        connectTimeout: const Duration(seconds: 10),
        queryTimeout: const Duration(seconds: 60),
      ),
    );
    return _PostgresConductorClient(conn);
  }

  /// Opens a PostgreSQL connection to the Conductor appliance and returns the
  /// min/max `msg_rcv_time` bounds present in `msg_extended`.
  Future<ConductorDateRange> connect(ConductorConnectionConfig config) async {
    await disconnect();

    final client = await _clientFactory(config);
    _client = client;
    _activeConfig = config;

    try {
      final rows = await client.query(
        'SELECT MIN(msg_rcv_time), MAX(msg_rcv_time) FROM msg_extended',
      );
      if (rows.isEmpty || rows.first.length < 2) {
        return const ConductorDateRange(minDate: null, maxDate: null);
      }
      final minDt = _parsePgDateTime(rows.first[0]);
      final maxDt = _parsePgDateTime(rows.first[1]);
      return ConductorDateRange(minDate: minDt, maxDate: maxDt);
    } catch (_) {
      await disconnect();
      rethrow;
    }
  }

  /// Closes the active Conductor PostgreSQL connection, if any.
  Future<void> disconnect() async {
    final c = _client;
    _client = null;
    _activeConfig = null;
    if (c != null) {
      try {
        await c.close();
      } catch (_) {}
    }
  }

  /// Computes a `(start, end)` query window from a target timestamp, duration,
  /// and [ConductorDurationMode].
  static (DateTime start, DateTime end) computeDurationWindow({
    required DateTime anchor,
    required Duration duration,
    required ConductorDurationMode mode,
  }) {
    final safeDuration = duration.isNegative ? Duration.zero : duration;
    switch (mode) {
      case ConductorDurationMode.before:
        return (anchor.subtract(safeDuration), anchor);
      case ConductorDurationMode.after:
        return (anchor, anchor.add(safeDuration));
      case ConductorDurationMode.around:
        final half = Duration(milliseconds: safeDuration.inMilliseconds ~/ 2);
        return (anchor.subtract(half), anchor.add(safeDuration - half));
    }
  }

  /// Fetches syslog rows from `msg_extended` between [start] and [end] in
  /// 10-minute chunks (matching ConductorLogFoo's chunked extraction strategy)
  /// so large queries report live progress and can be cancelled cleanly.
  Future<ConductorFetchResult> fetchLogs({
    required DateTime start,
    required DateTime end,
    bool excludeConductorNoise = true,
    bool inclusiveStart = false,
    Duration chunkDuration = const Duration(minutes: 10),
    void Function(ConductorFetchProgress progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final client = _client;
    if (client == null) {
      throw StateError('Not connected to a Conductor database.');
    }
    if (!end.isAfter(start)) {
      return const ConductorFetchResult(
        records: [],
        chunksCompleted: 0,
        totalChunks: 0,
      );
    }

    final totalMs = end.difference(start).inMilliseconds;
    final chunkMs = chunkDuration.inMilliseconds;
    final totalChunks = (totalMs / chunkMs).ceil().clamp(1, 1000000);

    final records = <SyslogRecord>[];
    var chunkStart = start;
    var chunkIndex = 0;

    final noiseFilter = excludeConductorNoise
        ? "NOT (hostname LIKE 'conductor' AND (msg_priority LIKE 'info' OR msg_priority LIKE 'notice' OR msg_program LIKE 'monit')) AND "
        : '';

    while (chunkStart.isBefore(end)) {
      if (isCancelled?.call() == true) {
        return ConductorFetchResult(
          records: records,
          chunksCompleted: chunkIndex,
          totalChunks: totalChunks,
          cancelled: true,
        );
      }

      var chunkEnd = chunkStart.add(chunkDuration);
      if (chunkEnd.isAfter(end)) {
        chunkEnd = end;
      }

      final startOp = (inclusiveStart && chunkIndex == 0) ? '>=' : '>';
      final sql = '''
SELECT msg_rcv_time, hostname, msg_facility, msg_priority, msg_program, msg_text
FROM msg_extended
WHERE ${noiseFilter}msg_rcv_time $startOp @startTime AND msg_rcv_time <= @endTime
ORDER BY msg_id ASC
''';

      onProgress?.call(
        ConductorFetchProgress(
          completedChunks: chunkIndex,
          totalChunks: totalChunks,
          fetchedRows: records.length,
          statusText:
              'Fetching chunk ${chunkIndex + 1} of $totalChunks (${records.length} logs)...',
        ),
      );

      final rows = await client.query(
        sql,
        parameters: {
          'startTime': chunkStart,
          'endTime': chunkEnd,
        },
      );

      for (final row in rows) {
        records.add(mapRowToRecord(row));
      }

      chunkIndex++;
      chunkStart = chunkEnd;
    }

    onProgress?.call(
      ConductorFetchProgress(
        completedChunks: totalChunks,
        totalChunks: totalChunks,
        fetchedRows: records.length,
        statusText: 'Fetched ${records.length} logs from Conductor.',
      ),
    );

    return ConductorFetchResult(
      records: records,
      chunksCompleted: chunkIndex,
      totalChunks: totalChunks,
    );
  }

  /// Maps a 6-column `msg_extended` result row
  /// `[msg_rcv_time, hostname, msg_facility, msg_priority, msg_program, msg_text]`
  /// into a [SyslogRecord].
  static SyslogRecord mapRowToRecord(List<dynamic> row) {
    final rcvTime = row.isNotEmpty ? _parsePgDateTime(row[0]) : null;
    final rawHost = (row.length > 1 ? row[1]?.toString().trim() : null) ?? '';
    final rawFacility = (row.length > 2 ? row[2]?.toString().trim() : null) ?? '';
    final rawPriority = (row.length > 3 ? row[3]?.toString().trim() : null) ?? '';
    final rawProgram = (row.length > 4 ? row[4]?.toString().trim() : null) ?? '';
    final rawText = (row.length > 5 ? row[5]?.toString() : null) ?? '';

    final receivedAtMs = (rcvTime ?? DateTime.now()).millisecondsSinceEpoch;
    final timestampStr = rcvTime?.toIso8601String() ??
        (row.isNotEmpty ? row[0]?.toString() : null);

    final facility = _parseFacility(rawFacility);
    final severity = _parseSeverity(rawPriority);
    final source = rawHost.isNotEmpty ? rawHost : 'conductor';
    final appName = rawProgram.isNotEmpty ? rawProgram : null;

    return SyslogRecord(
      receivedAtMs: receivedAtMs,
      remoteIp: source,
      remotePort: 514,
      transport: 'PGSQL',
      facility: facility,
      severity: severity,
      timestampStr: timestampStr,
      hostname: source,
      appName: appName,
      message: rawText,
      rawPayload:
          '${timestampStr ?? ''} $source ${facility.nameStr}.${severity.label} ${appName ?? '-'}: $rawText'
              .trim(),
    );
  }

  static DateTime? _parsePgDateTime(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value;
    return DateTime.tryParse(value.toString().trim());
  }

  static SyslogSeverity _parseSeverity(String value) {
    final clean = value.trim().toLowerCase();
    if (clean.isEmpty) return SyslogSeverity.informational;
    final code = int.tryParse(clean);
    if (code != null) return SyslogSeverity.fromCode(code);
    if (clean.contains('emerg')) return SyslogSeverity.emergency;
    if (clean.contains('alert')) return SyslogSeverity.alert;
    if (clean.contains('crit')) return SyslogSeverity.critical;
    if (clean.contains('err')) return SyslogSeverity.error;
    if (clean.contains('warn')) return SyslogSeverity.warning;
    if (clean.contains('notice')) return SyslogSeverity.notice;
    if (clean.contains('info')) return SyslogSeverity.informational;
    if (clean.contains('debug')) return SyslogSeverity.debug;
    return SyslogSeverity.informational;
  }

  static SyslogFacility _parseFacility(String value) {
    final clean = value.trim().toLowerCase();
    if (clean.isEmpty) return SyslogFacility.user;
    final code = int.tryParse(clean);
    if (code != null) return SyslogFacility.fromCode(code);
    for (final fac in SyslogFacility.values) {
      if (clean == fac.nameStr.toLowerCase() ||
          clean == fac.name.toLowerCase()) {
        return fac;
      }
    }
    return SyslogFacility.user;
  }
}
