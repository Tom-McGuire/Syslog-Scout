import 'dart:convert';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import '../../../domain/models/syslog_record.dart';
import 'syslog_export_formatter.dart';

class ExportService {
  /// Sanitizes text according to OWASP CSV Injection guidelines.
  /// If a field begins with =, +, -, @, \t, or \r, it is prefixed with a single quote.
  static String sanitizeForCsv(String? value) =>
      SyslogExportFormatter.sanitizeForCsv(value);

  static String logsToCsv(List<SyslogRecord> logs) =>
      SyslogExportFormatter.logsToCsv(logs);

  static String logsToJson(List<SyslogRecord> logs) =>
      SyslogExportFormatter.logsToJson(logs);

  static Future<String?> saveToFile({
    required String content,
    required String defaultFileName,
    required String dialogTitle,
  }) async {
    final bytes = Uint8List.fromList(utf8.encode(content));
    final uri = await FilePicker.saveFile(
      dialogTitle: dialogTitle,
      fileName: defaultFileName,
      bytes: bytes,
    );
    if (uri == null) return null;
    try {
      return uri.toFilePath();
    } catch (_) {
      return uri.path;
    }
  }
}
