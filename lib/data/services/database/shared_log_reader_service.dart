import 'dart:async';

import 'package:network_suite_shared/network_suite_shared_core.dart';

import '../../../domain/models/syslog_facility.dart';
import '../../../domain/models/syslog_record.dart';
import '../../../domain/models/syslog_severity.dart';

/// Tails external events written to `shared_logs.db` ([SharedLogDatabase]) by
/// companion Network Suite applications (e.g. `multicast-scout`, `show-scout`)
/// and converts them into [SyslogRecord]s for display in Syslog Scout.
///
/// By default, [start] positions its cursor at the latest existing event ID so
/// only **new live events** arriving while Syslog Scout is open are ingested.
/// Historical external events can be pulled on demand via
/// [fetchRecentExternalEvents].
class SharedLogReaderService {
  SharedLogReaderService({
    SharedLogDatabase? sharedLogDatabase,
    required this.onExternalEventsReceived,
    Set<String>? excludedIngestedBy,
    bool enabled = true,
  })  : _sharedLogDb = sharedLogDatabase,
        _excludedIngestedBy = excludedIngestedBy ??
            const {'syslog-scout', 'syslog-server'},
        _isEnabled = enabled;

  final SharedLogDatabase? _sharedLogDb;
  final void Function(List<SyslogRecord> records) onExternalEventsReceived;
  final Set<String> _excludedIngestedBy;

  StreamSubscription<void>? _changeSubscription;
  int _lastSeenId = 0;
  bool _isEnabled;
  bool _isStarted = false;
  bool _isFetching = false;
  bool _pendingFetch = false;
  bool _isDisposed = false;

  SharedLogDatabase get _db => _sharedLogDb ?? SharedLogDatabase.instance;

  bool get isEnabled => _isEnabled;
  int get lastSeenId => _lastSeenId;

  bool _isExternalEvent(SharedSyslogEvent event) {
    final source = event.ingestedBy.trim().toLowerCase();
    return !_excludedIngestedBy.contains(source);
  }

  /// Maps a [SharedSyslogEvent] from another Network Suite app into a local
  /// [SyslogRecord].
  SyslogRecord mapEvent(SharedSyslogEvent event) {
    final appLabel = (event.appName != null && event.appName!.trim().isNotEmpty)
        ? event.appName!.trim()
        : event.ingestedBy;
    final hostLabel =
        (event.hostname != null && event.hostname!.trim().isNotEmpty)
            ? event.hostname!.trim()
            : event.ingestedBy;

    return SyslogRecord(
      receivedAtMs: event.receivedAtMs,
      remoteIp: event.sourceIp,
      remotePort: 0,
      transport: 'IPC',
      facility: SyslogFacility.fromCode(event.facility),
      severity: SyslogSeverity.fromCode(event.severity),
      timestampStr: event.deviceTimestamp,
      hostname: hostLabel,
      appName: appLabel,
      message: event.message,
      rawPayload: event.rawPayload ?? '[${event.ingestedBy}] ${event.message}',
    );
  }

  /// Starts live tailing from the current tip of `shared_logs.db`.
  Future<void> start() async {
    if (_isDisposed || _isStarted || !_db.isInitialized) return;
    _isStarted = true;

    try {
      _lastSeenId = await _db.getLatestEventId();
    } catch (_) {
      _lastSeenId = 0;
    }

    _changeSubscription = _db.onLogsChanged.listen((_) {
      if (_isEnabled && !_isDisposed) {
        unawaited(pollNow());
      }
    });
  }

  /// Enables or disables live tailing. When re-enabled, advances cursor to the
  /// current tip so paused backlog is not unexpectedly replayed.
  void setEnabled(bool enabled) {
    if (_isEnabled == enabled) return;
    _isEnabled = enabled;
    if (enabled && _isStarted && _db.isInitialized && !_isDisposed) {
      unawaited(_advanceCursorToLatest());
    }
  }

  Future<void> _advanceCursorToLatest() async {
    try {
      _lastSeenId = await _db.getLatestEventId();
    } catch (_) {}
  }

  /// Polls `shared_logs.db` for any events inserted after [_lastSeenId],
  /// forwarding non-self events to [onExternalEventsReceived].
  Future<void> pollNow() async {
    if (!_isEnabled || _isDisposed || !_db.isInitialized) return;
    if (_isFetching) {
      _pendingFetch = true;
      return;
    }

    _isFetching = true;
    try {
      while (!_isDisposed && _isEnabled && _db.isInitialized) {
        final events = await _db.getEventsAfterId(_lastSeenId, limit: 500);
        if (events.isEmpty) break;

        for (final event in events) {
          if (event.id != null && event.id! > _lastSeenId) {
            _lastSeenId = event.id!;
          }
        }

        final externalRecords = events
            .where(_isExternalEvent)
            .map(mapEvent)
            .toList(growable: false);

        if (externalRecords.isNotEmpty && !_isDisposed) {
          onExternalEventsReceived(externalRecords);
        }

        if (events.length < 500) break;
      }
    } catch (_) {
      // Standalone resilient: never crash live UI if shared_logs.db is busy.
    } finally {
      _isFetching = false;
      if (_pendingFetch && !_isDisposed && _isEnabled) {
        _pendingFetch = false;
        unawaited(pollNow());
      }
    }
  }

  /// On-demand backfill of recent external events written by other suite apps
  /// within [window] (default 1 hour, capped at [limit] events).
  Future<List<SyslogRecord>> fetchRecentExternalEvents({
    Duration window = const Duration(hours: 1),
    int limit = 200,
  }) async {
    if (_isDisposed || !_db.isInitialized) return const [];

    try {
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final startMs = nowMs - window.inMilliseconds;
      // Fetch extra headroom in case syslog-scout rows dominate the window.
      final rawEvents = await _db.getEventsInRange(
        startMs,
        nowMs,
        limit: limit * 5,
      );

      final external = rawEvents.where(_isExternalEvent).toList();
      final trimmed = external.length > limit
          ? external.sublist(external.length - limit)
          : external;

      return trimmed.map(mapEvent).toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  void dispose() {
    _isDisposed = true;
    _changeSubscription?.cancel();
    _changeSubscription = null;
  }
}
