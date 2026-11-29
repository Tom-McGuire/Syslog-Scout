import 'dart:async';

import 'package:network_suite_shared/network_suite_shared.dart';

import '../../../domain/models/syslog_record.dart';

/// Batched, high-throughput writer that mirrors live incoming [SyslogRecord]s
/// into the Network Suite's shared WAL-mode `shared_logs.db` ([SharedLogDatabase]).
///
/// Flushes buffered events either after [flushInterval] (default 200ms) or
/// immediately once [maxBatchSize] (default 50) events have accumulated.
class SharedLogWriterService {
  SharedLogWriterService({
    SharedLogDatabase? sharedLogDatabase,
    this.flushInterval = const Duration(milliseconds: 200),
    this.maxBatchSize = 50,
    this.ingestedBy = 'syslog-scout',
    bool enabled = true,
  })  : _sharedLogDb = sharedLogDatabase,
        _isEnabled = enabled;

  final SharedLogDatabase? _sharedLogDb;
  final Duration flushInterval;
  final int maxBatchSize;
  final String ingestedBy;

  final List<SharedSyslogEvent> _buffer = [];
  Timer? _flushTimer;
  bool _isEnabled;
  bool _isDisposed = false;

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
  /// transaction.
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
    } catch (_) {
      // Standalone resilient: never crash live log ingestion if shared_logs.db
      // is unavailable or locked.
    }
  }

  /// Cancels any pending timer and flushes remaining buffered events.
  Future<void> dispose() async {
    _isDisposed = true;
    await flush();
  }
}
