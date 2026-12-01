import 'syslog_facility.dart';
import 'syslog_severity.dart';

class SyslogFilterCriteria {
  const SyslogFilterCriteria({
    this.searchQuery = '',
    this.selectedSeverities = const {},
    this.isSeverityNot = false,
    this.selectedFacilities = const {},
    this.selectedDeviceKeys = const {},
    this.isDeviceNot = false,
    this.selectedIps = const {},
    this.isIpNot = false,
    this.remoteIp = '',
    this.hostname = '',
    this.appName = '',
    this.timeStartMs,
    this.timeEndMs,
    this.sortColumn = 'id',
    this.sortAscending = false,
  });

  final String searchQuery;
  final Set<SyslogSeverity> selectedSeverities;
  final bool isSeverityNot;
  final Set<SyslogFacility> selectedFacilities;
  final Set<String> selectedDeviceKeys;
  final bool isDeviceNot;
  final Set<String> selectedIps;
  final bool isIpNot;
  final String remoteIp;
  final String hostname;
  final String appName;
  final int? timeStartMs;
  final int? timeEndMs;
  final String sortColumn;
  final bool sortAscending;

  bool get hasActiveFilter =>
      searchQuery.trim().isNotEmpty ||
      selectedSeverities.isNotEmpty ||
      selectedFacilities.isNotEmpty ||
      selectedDeviceKeys.isNotEmpty ||
      selectedIps.isNotEmpty ||
      remoteIp.trim().isNotEmpty ||
      hostname.trim().isNotEmpty ||
      appName.trim().isNotEmpty ||
      timeStartMs != null ||
      timeEndMs != null;

  SyslogFilterCriteria copyWith({
    String? searchQuery,
    Set<SyslogSeverity>? selectedSeverities,
    bool? isSeverityNot,
    Set<SyslogFacility>? selectedFacilities,
    Set<String>? selectedDeviceKeys,
    bool? isDeviceNot,
    Set<String>? selectedIps,
    bool? isIpNot,
    String? remoteIp,
    String? hostname,
    String? appName,
    int? timeStartMs,
    int? timeEndMs,
    bool clearTimeFilter = false,
    String? sortColumn,
    bool? sortAscending,
  }) {
    return SyslogFilterCriteria(
      searchQuery: searchQuery ?? this.searchQuery,
      selectedSeverities: selectedSeverities ?? this.selectedSeverities,
      isSeverityNot: isSeverityNot ?? this.isSeverityNot,
      selectedFacilities: selectedFacilities ?? this.selectedFacilities,
      selectedDeviceKeys: selectedDeviceKeys ?? this.selectedDeviceKeys,
      isDeviceNot: isDeviceNot ?? this.isDeviceNot,
      selectedIps: selectedIps ?? this.selectedIps,
      isIpNot: isIpNot ?? this.isIpNot,
      remoteIp: remoteIp ?? this.remoteIp,
      hostname: hostname ?? this.hostname,
      appName: appName ?? this.appName,
      timeStartMs: clearTimeFilter ? null : (timeStartMs ?? this.timeStartMs),
      timeEndMs: clearTimeFilter ? null : (timeEndMs ?? this.timeEndMs),
      sortColumn: sortColumn ?? this.sortColumn,
      sortAscending: sortAscending ?? this.sortAscending,
    );
  }
}
