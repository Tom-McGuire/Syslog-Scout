import 'dart:async';
import '../../domain/models/network_adapter_info.dart';
import '../../domain/models/server_status.dart';
import '../../domain/models/syslog_filter.dart';
import '../../domain/models/syslog_record.dart';
import '../../domain/models/syslog_severity.dart';
import '../services/database/shared_log_reader_service.dart';
import '../services/database/shared_log_writer_service.dart';
import '../services/database/syslog_database_service.dart';
import '../services/device/mac_address_helper.dart';
import '../services/generator/demo_syslog_generator.dart';
import '../services/import/csv_import_service.dart';
import '../services/listener/syslog_listener_service.dart';
import '../services/network/network_adapter_service.dart';

class SyslogRepository {
  SyslogRepository({
    SyslogDatabaseService? databaseService,
    Future<List<NetworkAdapterInfo>> Function()? adapterProvider,
    SharedLogWriterService? sharedLogWriter,
    SharedLogReaderService? sharedLogReader,
  })  : _db = databaseService ?? SyslogDatabaseService(),
        _adapterProvider =
            adapterProvider ?? NetworkAdapterService.getAvailableAdapters,
        _sharedLogWriter = sharedLogWriter ?? SharedLogWriterService() {
    _listener = SyslogListenerService(
      onBatchReceived: _handleBatchReceived,
      onStatusChanged: _handleStatusChanged,
    );
    _sharedLogReader = sharedLogReader ??
        SharedLogReaderService(
          onExternalEventsReceived: _handleExternalSharedEvents,
          enabled: _sharedLogWriter.isEnabled,
        );
    unawaited(_sharedLogReader.start());
  }

  final SyslogDatabaseService _db;
  final Future<List<NetworkAdapterInfo>> Function() _adapterProvider;
  final SharedLogWriterService _sharedLogWriter;
  late final SharedLogReaderService _sharedLogReader;
  late final SyslogListenerService _listener;
  String? _loadedFileName;

  bool get isSharedLogDbEnabled => _sharedLogWriter.isEnabled;
  bool get isSharedLogDbActive => _sharedLogWriter.isActive;

  void setSharedLogDbEnabled(bool enabled) {
    _sharedLogWriter.setEnabled(enabled);
    _sharedLogReader.setEnabled(enabled);
  }

  Future<void> flushSharedLogWriter() => _sharedLogWriter.flush();

  Future<SharedLogDbStats> getSharedLogDbStats() => _sharedLogWriter.getStats();

  Future<int> pruneSharedLogDb() => _sharedLogWriter.pruneNow();

  Future<int> clearSharedLogDb() => _sharedLogWriter.clearSharedLogDb();

  /// On-demand backfill of recent external events from `shared_logs.db`
  /// (e.g. Multicast Scout urgent errors from the last hour), deduplicated
  /// against the local session DB.
  Future<int> backfillExternalSharedLogs({
    Duration window = const Duration(hours: 1),
    int limit = 200,
  }) async {
    final records = await _sharedLogReader.fetchRecentExternalEvents(
      window: window,
      limit: limit,
    );
    if (records.isEmpty) return 0;

    final result = _db.insertBatchDeduplicated(records);
    if (result.inserted.isNotEmpty && !_batchStreamController.isClosed) {
      _batchStreamController.add(result.inserted);
    }
    return result.inserted.length;
  }

  final StreamController<List<SyslogRecord>> _batchStreamController =
      StreamController<List<SyslogRecord>>.broadcast();
  Stream<List<SyslogRecord>> get onBatchInserted => _batchStreamController.stream;

  final StreamController<ServerStatus> _statusStreamController =
      StreamController<ServerStatus>.broadcast();
  Stream<ServerStatus> get onStatusChanged => _statusStreamController.stream;

  ServerStatus get currentStatus => _listener.status;
  String? get loadedFileName => _loadedFileName;

  Future<List<NetworkAdapterInfo>> getNetworkAdapters() {
    return _adapterProvider();
  }

  void _handleBatchReceived(List<SyslogRecord> rawBatch) {
    if (rawBatch.isEmpty || _batchStreamController.isClosed) return;
    try {
      final inserted = _db.insertBatch(rawBatch);
      // Mirror only live network-received logs to shared_logs.db (never demo/simulated traffic).
      _sharedLogWriter.enqueue(inserted);
      if (!_batchStreamController.isClosed) {
        _batchStreamController.add(inserted);
      }
    } catch (e) {
      _handleStatusChanged(_listener.status.copyWith(lastError: 'Database insert error: $e'));
    }
  }

  void _handleExternalSharedEvents(List<SyslogRecord> externalBatch) {
    if (externalBatch.isEmpty || _batchStreamController.isClosed) return;
    try {
      final inserted = _db.insertBatch(externalBatch);
      if (!_batchStreamController.isClosed) {
        _batchStreamController.add(inserted);
      }
    } catch (_) {
      // Standalone resilient: ignore external tail insert failures.
    }
  }

  void _handleStatusChanged(ServerStatus status) {
    if (!_statusStreamController.isClosed) {
      _statusStreamController.add(status);
    }
  }

  Future<void> startServer({
    int port = 514,
    String bindAddress = '0.0.0.0',
    bool enableUdp = true,
    bool enableTcp = true,
  }) async {
    await _listener.start(
      port: port,
      bindAddress: bindAddress,
      enableUdp: enableUdp,
      enableTcp: enableTcp,
    );
  }

  Future<void> stopServer() async {
    await _listener.stop();
  }

  List<SyslogRecord> getLogsPaged({
    int offset = 0,
    int limit = 1000,
    required SyslogFilterCriteria filter,
  }) {
    return _db.queryLogs(offset: offset, limit: limit, filter: filter);
  }

  int getLogCount(SyslogFilterCriteria filter) {
    return _db.countLogs(filter);
  }

  Map<SyslogSeverity, int> getSeverityCounts([SyslogFilterCriteria? filter]) {
    return _db.getSeverityCounts(filter);
  }

  Map<String, bool> getDevicePreferences() => _db.getDevicePreferences();
  Set<String> getHiddenDeviceKeys() => _db.getHiddenDeviceKeys();
  void setDeviceHidden(String deviceKey, bool isHidden) => _db.setDeviceHidden(deviceKey, isHidden);
  void clearDevicePreference(String deviceKey) => _db.clearDevicePreference(deviceKey);
  void unhideAllDevices() => _db.unhideAllDevices();
  String? getAppState(String key) => _db.getAppState(key);
  void setAppState(String key, String value) => _db.setAppState(key, value);
  void removeAppState(String key) => _db.removeAppState(key);
  Map<String, int> getRemoteIpCounts([SyslogFilterCriteria? filter]) => _db.getRemoteIpCounts(filter);
  Map<String, int> getHostnameCounts([SyslogFilterCriteria? filter]) => _db.getHostnameCounts(filter);
  int getCountForDeviceKey(String key, [SyslogFilterCriteria? filter]) => _db.getCountForDeviceKey(key, filter);

  void loadDemoLogs() {
    final demoLogs = DemoSyslogGenerator.generateDemoLogs();
    final inserted = _db.insertBatch(demoLogs);
    _loadedFileName = 'demo_traffic.csv';
    if (!_batchStreamController.isClosed) {
      _batchStreamController.add(inserted);
    }
  }

  Future<CsvImportResult> importCsvContent(
    String csvContent, {
    String? fileName,
    bool replaceExisting = false,
  }) async {
    if (replaceExisting) {
      clearLogs();
    }

    final result = CsvImportService.parseCsv(csvContent);
    final insertedRecords = <SyslogRecord>[];
    int duplicateCount = 0;

    if (result.records.isNotEmpty) {
      const chunkSize = 500;
      for (int i = 0; i < result.records.length; i += chunkSize) {
        final end = (i + chunkSize < result.records.length) ? i + chunkSize : result.records.length;
        final chunk = result.records.sublist(i, end);
        final batchResult = _db.insertBatchDeduplicated(chunk);
        duplicateCount += batchResult.duplicateCount;
        if (batchResult.inserted.isNotEmpty) {
          insertedRecords.addAll(batchResult.inserted);
          if (!_batchStreamController.isClosed) {
            _batchStreamController.add(batchResult.inserted);
          }
        }
      }
    }

    // Update shared devices database with imported device name mappings
    int updatedDevices = 0;
    if (result.deviceMappings.isNotEmpty) {
      for (final entry in result.deviceMappings.entries) {
        final mac = entry.key;
        final name = entry.value;
        final existing = MacAddressHelper.getDevice(mac);
        if (existing == null || existing.name != name) {
          MacAddressHelper.updateDeviceName(mac, name);
          updatedDevices++;
        }
      }
    }

    _loadedFileName = fileName ?? 'imported_logs.csv';
    return CsvImportResult(
      records: insertedRecords,
      totalLines: result.totalLines,
      importedCount: insertedRecords.length,
      skippedCount: result.skippedCount,
      duplicateCount: duplicateCount,
      detectedFormat: result.detectedFormat,
      updatedDevicesCount: updatedDevices,
      deviceMappings: result.deviceMappings,
    );
  }

  void closeLoadedFile() {
    _loadedFileName = null;
  }

  void clearLogs() {
    _db.clearAll();
    _listener.resetStats();
    _loadedFileName = null;
  }

  void dispose() {
    _listener.stop();
    _sharedLogReader.dispose();
    unawaited(_sharedLogWriter.dispose());
    _batchStreamController.close();
    _statusStreamController.close();
    _db.close();
  }
}
