import 'dart:async';
import 'dart:io';

import 'package:network_suite_shared/network_suite_shared_core.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../domain/models/syslog_record.dart';

/// Snapshot of `shared_logs.db` storage metrics for the UI status dialog.
class SharedLogDbStats {
  const SharedLogDbStats({
    required this.isInitialized,
    this.databasePath,
    this.fileSizeBytes,
    this.rowCount,
  });

  final bool isInitialized;
  final String? databasePath;
  final int? fileSizeBytes;
  final int? rowCount;

  String get formattedSize {
    final bytes = fileSizeBytes;
    if (bytes == null) {
      return databasePath == ':memory:' ? 'In-Memory' : 'Unavailable';
    }
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

/// Batched, high-throughput writer that mirrors live incoming [SyslogRecord]s
/// into the Network Suite's shared WAL-mode `shared_logs.db` ([SharedLogDatabase]).
///
/// Flushes buffered events either after [flushInterval] (default 200ms) or
/// immediately once [maxBatchSize] (default 50) events have accumulated, and
/// periodically enforces retention limits via `pruneOldEvents()`.
class SharedLogWriterService {
  SharedLogWriterService({
    SharedLogDatabase? sharedLogDatabase,
    this.flushInterval = const Duration(milliseconds: 200),
    this.maxBatchSize = 50,
    this.pruneInterval = const Duration(minutes: 15),
    this.pruneWriteThreshold = 10000,
    this.ingestedBy = 'syslog-scout',
    bool enabled = true,
    bool? enablePeriodicPruneTimer,
  })  : _sharedLogDb = sharedLogDatabase,
        _isEnabled = enabled {
    final shouldStartTimer =
        enablePeriodicPruneTimer ?? !Platform.environment.containsKey('FLUTTER_TEST');
    if (shouldStartTimer && pruneInterval > Duration.zero) {
      _pruneTimer = Timer.periodic(pruneInterval, (_) {
        if (!_isDisposed && _db.isInitialized) {
          unawaited(pruneNow());
        }
      });
    }
  }

  final SharedLogDatabase? _sharedLogDb;
  final Duration flushInterval;
  final int maxBatchSize;
  final Duration pruneInterval;
  final int pruneWriteThreshold;
  final String ingestedBy;

  final List<SharedSyslogEvent> _buffer = [];
  Timer? _flushTimer;
  Timer? _pruneTimer;
  bool _isEnabled;
  bool _isDisposed = false;
  int _eventsWrittenSincePrune = 0;

  SharedLogDatabase get _db => _sharedLogDb ?? SharedLogDatabase.instance;

  /// Whether mirroring to `shared_logs.db` is enabled by user/app configuration.
  bool get isEnabled => _isEnabled;

  /// Whether mirroring is currently enabled, not disposed, and backed by an
  /// initialized [SharedLogDatabase].
  bool get isActive => _isEnabled && !_isDisposed && _db.isInitialized;

  /// Number of events currently buffered awaiting the next batch flush.
  int get bufferedCount => _buffer.length;

  /// Enables or disables mirroring to [SharedLogDatabase].
  ///
  /// When disabled, any already-buffered live events are flushed cleanly.
  void setEnabled(bool enabled) {
    if (_isEnabled == enabled) return;
    _isEnabled = enabled;
    if (!enabled && _buffer.isNotEmpty) {
      unawaited(flush());
    }
  }

  /// Maps a live [SyslogRecord] into a [SharedSyslogEvent] indexed by local PC
  /// UTC epoch milliseconds.
  SharedSyslogEvent mapRecord(SyslogRecord record) {
    final receivedAtUtcMs = record.receivedAtMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            record.receivedAtMs,
            isUtc: true,
          ).millisecondsSinceEpoch
        : DateTime.now().toUtc().millisecondsSinceEpoch;

    final detectedMacs = record.detectedMacs;
    final primaryMac = detectedMacs.isNotEmpty ? detectedMacs.first : null;

    return SharedSyslogEvent(
      receivedAtMs: receivedAtUtcMs,
      deviceTimestamp: record.timestampStr,
      sourceIp: record.remoteIp,
      sourceMac: primaryMac,
      hostname: record.hostname,
      appName: record.appName,
      facility: record.facility.code,
      severity: record.severity.code,
      message: record.message,
      rawPayload: record.rawPayload,
      ingestedBy: ingestedBy,
    );
  }

  /// Enqueues live incoming [SyslogRecord]s for batched insertion into
  /// [SharedLogDatabase].
  ///
  /// Callers MUST only invoke this for real live network-received logs — never
  /// for Demo Mode or simulated traffic.
  void enqueue(List<SyslogRecord> records) {
    if (!_isEnabled || _isDisposed || records.isEmpty || !_db.isInitialized) {
      return;
    }

    for (final record in records) {
      _buffer.add(mapRecord(record));
    }

    if (_buffer.length >= maxBatchSize) {
      unawaited(flush());
    } else {
      _flushTimer ??= Timer(flushInterval, () => unawaited(flush()));
    }
  }

  /// Flushes all currently buffered events to [SharedLogDatabase] in a single
  /// transaction, triggering retention pruning once [pruneWriteThreshold] is reached.
  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;

    if (_buffer.isEmpty || !_db.isInitialized) {
      _buffer.clear();
      return;
    }

    final batch = List<SharedSyslogEvent>.from(_buffer);
    _buffer.clear();

    try {
      await _db.insertBatch(batch);
      _eventsWrittenSincePrune += batch.length;
      if (pruneWriteThreshold > 0 &&
          _eventsWrittenSincePrune >= pruneWriteThreshold) {
        _eventsWrittenSincePrune = 0;
        unawaited(pruneNow());
      }
    } catch (_) {
      // Standalone resilient: never crash live log ingestion if shared_logs.db
      // is unavailable or locked.
    }
  }

  /// Runs retention pruning (7-day max age / 250k max rows) on `shared_logs.db`.
  Future<int> pruneNow({
    Duration maxAge = const Duration(days: 7),
    int maxRows = 250000,
  }) async {
    if (!_db.isInitialized) return 0;
    try {
      _eventsWrittenSincePrune = 0;
      return await _db.pruneOldEvents(maxAge: maxAge, maxRows: maxRows);
    } catch (_) {
      return 0;
    }
  }

  /// Clears all events from `shared_logs.db` and returns the number of rows removed.
  Future<int> clearSharedLogDb() async {
    if (!_db.isInitialized) return 0;
    try {
      _buffer.clear();
      _eventsWrittenSincePrune = 0;
      return await _db.pruneOldEvents(maxAge: Duration.zero, maxRows: 0);
    } catch (_) {
      return 0;
    }
  }

  /// Reads current disk size (including `-wal` / `-shm`) and stored row count
  /// for `shared_logs.db`.
  Future<SharedLogDbStats> getStats() async {
    if (!_db.isInitialized) {
      return const SharedLogDbStats(isInitialized: false);
    }

    final dbPath = _db.databasePath;
    int? totalBytes;
    int? rowCount;

    if (dbPath != null && dbPath != ':memory:') {
      try {
        var bytes = 0;
        for (final path in [dbPath, '$dbPath-wal', '$dbPath-shm']) {
          final file = File(path);
          if (file.existsSync()) {
            bytes += file.lengthSync();
          }
        }
        totalBytes = bytes;
      } catch (_) {}

      Database? readOnlyDb;
      try {
        readOnlyDb = sqlite3.open(dbPath, mode: OpenMode.readOnly);
        final rows = readOnlyDb.select('SELECT COUNT(*) AS cnt FROM syslog_events;');
        rowCount = (rows.first['cnt'] as int?) ?? 0;
      } catch (_) {
        // Fallback if file is temporarily inaccessible.
      } finally {
        readOnlyDb?.close();
      }
    } else {
      try {
        final events = await _db.getEventsAfterId(0, limit: 250001);
        rowCount = events.length;
      } catch (_) {}
    }

    return SharedLogDbStats(
      isInitialized: true,
      databasePath: dbPath,
      fileSizeBytes: totalBytes,
      rowCount: rowCount,
    );
  }

  /// Cancels pending timers and flushes remaining buffered events.
  Future<void> dispose() async {
    _isDisposed = true;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    await flush();
  }
}
