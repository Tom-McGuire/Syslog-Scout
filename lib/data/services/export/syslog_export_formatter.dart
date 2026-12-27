import 'dart:convert';
import 'package:csv/csv.dart';
import '../../../domain/models/syslog_record.dart';

/// Pure-Dart CSV and JSON formatter for [SyslogRecord] collections.
///
/// Separated from `ExportService.saveToFile` so pure-Dart CLI workers can
/// format exports without importing `file_picker` or Flutter UI plugins.
class SyslogExportFormatter {
  /// Sanitizes text according to OWASP CSV Injection guidelines.
  /// If a field begins with =, +, -, @, \t, or \r, it is prefixed with a single quote.
  static String sanitizeForCsv(String? value) {
    if (value == null || value.isEmpty) return '';
    final firstChar = value[0];
    if (firstChar == '=' ||
        firstChar == '+' ||
        firstChar == '-' ||
        firstChar == '@' ||
        firstChar == '\t' ||
        firstChar == '\r') {
      return "'$value";
    }
    return value;
  }

  static String logsToCsv(List<SyslogRecord> logs) {
    final rows = <List<dynamic>>[
      [
        'ID',
        'Received At',
        'Remote IP',
        'Remote Port',
        'Transport',
        'Severity',
        'Facility',
        'Hostname',
        'Device Name',
        'MAC Address',
        'App / Tag',
        'PID',
        'Message',
        'Raw Payload',
      ],
      ...logs.map((r) {
        final customName = r.customDeviceName;
        final macStr = r.detectedMacs.join('; ');
        return [
          r.id ?? '',
          r.receivedAt.toIso8601String(),
          sanitizeForCsv(r.remoteIp),
          r.remotePort,
          sanitizeForCsv(r.transport),
          sanitizeForCsv(r.severity.label),
          sanitizeForCsv(r.facility.nameStr),
          sanitizeForCsv(r.hostname),
          sanitizeForCsv(customName),
          sanitizeForCsv(macStr),
          sanitizeForCsv(r.appName),
          sanitizeForCsv(r.procId),
          sanitizeForCsv(r.message),
          sanitizeForCsv(r.rawPayload),
        ];
      }),
    ];

    return Csv().encode(rows);
  }

  static String logsToJson(List<SyslogRecord> logs) {
    final list = logs.map((r) => r.toMap()).toList();
    return const JsonEncoder.withIndent('  ').convert(list);
  }
}
