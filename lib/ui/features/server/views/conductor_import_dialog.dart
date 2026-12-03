// Derived from ETCLabs/ConductorLogFoo (https://github.com/ETCLabs/ConductorLogFoo)
// Licensed under the Apache License, Version 2.0.
// See THIRD_PARTY_LICENSES.md for full license and attribution details.

import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../../data/services/import/conductor_log_service.dart';
import '../../../theme/app_theme.dart';
import '../view_models/syslog_view_model.dart';

/// Dialog for connecting directly to an ETC Conductor PostgreSQL database
/// (`etcsyslog.msg_extended`) and pulling logs by Time Range or Duration.
class ConductorImportDialog extends StatefulWidget {
  const ConductorImportDialog({
    super.key,
    this.service,
  });

  final ConductorLogService? service;

  static Future<void> show(
    BuildContext context, {
    ConductorLogService? service,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ConductorImportDialog(service: service),
    );
  }

  @override
  State<ConductorImportDialog> createState() => _ConductorImportDialogState();
}

class _ConductorImportDialogState extends State<ConductorImportDialog> {
  late final ConductorLogService _service;
  late final bool _ownsService;

  final _hostController = TextEditingController();
  final _portController = TextEditingController();
  final _dbController = TextEditingController();
  final _userController = TextEditingController();
  final _passController = TextEditingController();
  final _durationHoursController = TextEditingController(text: '1');
  final _durationMinutesController = TextEditingController(text: '0');

  bool _obscurePassword = true;
  bool _isConnecting = false;
  bool _isFetching = false;
  bool _cancelRequested = false;
  bool _excludeConductorNoise = true;
  bool _replaceExisting = true;
  int _modeTabIndex = 0; // 0 = Time Range, 1 = Duration

  ConductorDateRange? _dateRange;
  String? _errorText;
  ConductorFetchProgress? _progress;

  late DateTime _rangeStart;
  late DateTime _rangeEnd;
  late DateTime _durationAnchor;
  ConductorDurationMode _durationMode = ConductorDurationMode.around;

  static final DateFormat _dtFmt = DateFormat('yyyy-MM-dd HH:mm');

  @override
  void initState() {
    super.initState();
    _ownsService = widget.service == null;
    _service = widget.service ?? ConductorLogService();

    final vm = context.read<SyslogViewModel>();
    final saved = vm.loadSavedConductorConfig();
    _hostController.text = saved.host;
    _portController.text = saved.port.toString();
    _dbController.text = saved.database;
    _userController.text = saved.username;
    _passController.text = saved.password;
    _replaceExisting = vm.logs.isEmpty;

    final now = DateTime.now();
    _rangeEnd = DateTime(now.year, now.month, now.day, now.hour, now.minute);
    _rangeStart = _rangeEnd.subtract(const Duration(days: 7));
    _durationAnchor = _rangeEnd;
  }

  @override
  void dispose() {
    _cancelRequested = true;
    if (_ownsService) {
      _service.disconnect();
    }
    _hostController.dispose();
    _portController.dispose();
    _dbController.dispose();
    _userController.dispose();
    _passController.dispose();
    _durationHoursController.dispose();
    _durationMinutesController.dispose();
    super.dispose();
  }

  ConductorConnectionConfig _buildConfig() {
    return ConductorConnectionConfig(
      host: _hostController.text.trim(),
      port: int.tryParse(_portController.text.trim()) ?? 5432,
      database: _dbController.text.trim().isEmpty
          ? 'etcsyslog'
          : _dbController.text.trim(),
      username: _userController.text.trim(),
      password: _passController.text,
    );
  }

  Future<void> _handleConnect() async {
    final config = _buildConfig();
    if (config.host.isEmpty) {
      setState(() => _errorText = 'Please enter a Conductor host or IP address.');
      return;
    }

    setState(() {
      _isConnecting = true;
      _errorText = null;
    });

    final vm = context.read<SyslogViewModel>();
    vm.saveConductorConfig(config);

    try {
      final range = await _service.connect(config);
      if (!mounted) return;
      setState(() {
        _dateRange = range;
        _isConnecting = false;
        if (range.maxDate != null) {
          _rangeEnd = range.maxDate!;
          _durationAnchor = range.maxDate!;
          final weekBefore = _rangeEnd.subtract(const Duration(days: 7));
          _rangeStart =
              (range.minDate != null && weekBefore.isBefore(range.minDate!))
                  ? range.minDate!
                  : weekBefore;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnecting = false;
        _errorText = 'Connection failed: $e';
      });
    }
  }

  Future<void> _handleDisconnect() async {
    await _service.disconnect();
    if (!mounted) return;
    setState(() {
      _dateRange = null;
      _progress = null;
      _errorText = null;
    });
  }

  Future<DateTime?> _pickDateTime(DateTime initial) async {
    final firstDate = _dateRange?.minDate != null
        ? DateTime(
            _dateRange!.minDate!.year,
            _dateRange!.minDate!.month,
            _dateRange!.minDate!.day,
          )
        : DateTime(2015);
    final lastDate = _dateRange?.maxDate != null
        ? DateTime(
            _dateRange!.maxDate!.year,
            _dateRange!.maxDate!.month,
            _dateRange!.maxDate!.day,
          )
        : DateTime.now().add(const Duration(days: 1));

    var clampedInitial = initial;
    if (clampedInitial.isBefore(firstDate)) clampedInitial = firstDate;
    if (clampedInitial.isAfter(lastDate)) clampedInitial = lastDate;

    final pickedDate = await showDatePicker(
      context: context,
      initialDate: clampedInitial,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (pickedDate == null || !mounted) return null;

    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (pickedTime == null || !mounted) return null;

    return DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );
  }

  void _applyRangePreset(Duration span) {
    final end = _dateRange?.maxDate ?? DateTime.now();
    var start = end.subtract(span);
    if (_dateRange?.minDate != null && start.isBefore(_dateRange!.minDate!)) {
      start = _dateRange!.minDate!;
    }
    setState(() {
      _rangeStart = start;
      _rangeEnd = end;
    });
  }

  (DateTime, DateTime) _resolveQueryWindow() {
    if (_modeTabIndex == 0) {
      return (_rangeStart, _rangeEnd);
    }
    final hours = int.tryParse(_durationHoursController.text.trim()) ?? 0;
    final minutes = int.tryParse(_durationMinutesController.text.trim()) ?? 0;
    final dur = Duration(
      hours: hours.clamp(0, 24 * 365),
      minutes: minutes.clamp(0, 59),
    );
    return ConductorLogService.computeDurationWindow(
      anchor: _durationAnchor,
      duration: dur,
      mode: _durationMode,
    );
  }

  Future<void> _handleFetchLogs() async {
    final (start, end) = _resolveQueryWindow();
    if (!end.isAfter(start)) {
      setState(() {
        _errorText = 'End time must be after start time (or enter a non-zero duration).';
      });
      return;
    }

    setState(() {
      _isFetching = true;
      _cancelRequested = false;
      _errorText = null;
      _progress = const ConductorFetchProgress(
        completedChunks: 0,
        totalChunks: 1,
        fetchedRows: 0,
        statusText: 'Starting query...',
      );
    });

    try {
      final result = await _service.fetchLogs(
        start: start,
        end: end,
        excludeConductorNoise: _excludeConductorNoise,
        inclusiveStart: _modeTabIndex == 1,
        onProgress: (p) {
          if (mounted) {
            setState(() => _progress = p);
          }
        },
        isCancelled: () => _cancelRequested,
      );

      if (!mounted) return;

      if (result.cancelled) {
        setState(() {
          _isFetching = false;
          _errorText =
              'Cancelled after ${result.chunksCompleted}/${result.totalChunks} chunks (${result.records.length} rows fetched).';
        });
        return;
      }

      final vm = context.read<SyslogViewModel>();
      final hostLabel = _service.activeConfig?.host ?? _hostController.text.trim();
      final imported = vm.importConductorRecords(
        result.records,
        sourceLabel: 'Conductor ($hostLabel)',
        replaceExisting: _replaceExisting,
      );

      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Imported ${imported.importedCount} logs from ETC Conductor ($hostLabel)'
            '${imported.duplicateCount > 0 ? ' [${imported.duplicateCount} duplicates skipped]' : ''}',
          ),
          duration: const Duration(seconds: 4),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isFetching = false;
        _errorText = 'Query failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isConnected = _service.isConnected;
    final hasExistingLogs = context.read<SyslogViewModel>().logs.isNotEmpty;

    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Row(
        children: [
          Icon(Icons.dns_outlined, size: 20, color: AppTheme.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Pull Logs from ETC Conductor',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          if (isConnected)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppTheme.success.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppTheme.success.withValues(alpha: 0.4),
                ),
              ),
              child: Text(
                'Connected',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: AppTheme.success,
                ),
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 1. Connection Settings Card
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.surfaceHigh,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTheme.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: _buildTextField(
                            controller: _hostController,
                            label: 'Conductor IP / Host',
                            enabled: !isConnected && !_isConnecting,
                            monospace: true,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 1,
                          child: _buildTextField(
                            controller: _portController,
                            label: 'Port',
                            enabled: !isConnected && !_isConnecting,
                            monospace: true,
                            keyboardType: TextInputType.number,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: _buildTextField(
                            controller: _dbController,
                            label: 'Database',
                            enabled: !isConnected && !_isConnecting,
                            monospace: true,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildTextField(
                            controller: _userController,
                            label: 'Username',
                            enabled: !isConnected && !_isConnecting,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _buildTextField(
                            controller: _passController,
                            label: 'Password',
                            enabled: !isConnected && !_isConnecting,
                            obscureText: _obscurePassword,
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                                size: 16,
                              ),
                              onPressed: () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (!isConnected)
                          FilledButton.icon(
                            onPressed: _isConnecting ? null : _handleConnect,
                            icon: _isConnecting
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.link, size: 16),
                            label: Text(
                              _isConnecting ? 'Connecting...' : 'Connect',
                              style: const TextStyle(fontSize: 12),
                            ),
                          )
                        else
                          OutlinedButton.icon(
                            onPressed: _isFetching ? null : _handleDisconnect,
                            icon: const Icon(Icons.link_off, size: 16),
                            label: const Text(
                              'Disconnect',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                    if (_dateRange != null) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Icon(
                            Icons.date_range,
                            size: 14,
                            color: AppTheme.accent,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _dateRange!.hasData
                                  ? 'Available logs: ${_dtFmt.format(_dateRange!.minDate!)} → ${_dtFmt.format(_dateRange!.maxDate!)}'
                                  : 'Connected (no rows currently in msg_extended)',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              if (isConnected) ...[
                const SizedBox(height: 12),

                // 2. Query Mode Switcher (Time Range vs Duration)
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('Time Range', style: TextStyle(fontSize: 12)),
                      selected: _modeTabIndex == 0,
                      onSelected: _isFetching
                          ? null
                          : (_) => setState(() => _modeTabIndex = 0),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('Duration', style: TextStyle(fontSize: 12)),
                      selected: _modeTabIndex == 1,
                      onSelected: _isFetching
                          ? null
                          : (_) => setState(() => _modeTabIndex = 1),
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // 3. Query Parameters Panel
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.surfaceHigh,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: _modeTabIndex == 0
                      ? _buildTimeRangePanel()
                      : _buildDurationPanel(),
                ),

                const SizedBox(height: 10),

                // 4. Filter & Import Mode Options
                CheckboxListTile(
                  value: _excludeConductorNoise,
                  onChanged: _isFetching
                      ? null
                      : (v) => setState(() => _excludeConductorNoise = v ?? true),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    'Exclude Conductor internal noise (info / notice / monit)',
                    style: TextStyle(fontSize: 12, color: AppTheme.textPrimary),
                  ),
                ),
                if (hasExistingLogs)
                  CheckboxListTile(
                    value: _replaceExisting,
                    onChanged: _isFetching
                        ? null
                        : (v) => setState(() => _replaceExisting = v ?? true),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      'Replace existing session logs (uncheck to append with deduplication)',
                      style: TextStyle(fontSize: 12, color: AppTheme.textPrimary),
                    ),
                  ),
              ],

              if (_progress != null && _isFetching) ...[
                const SizedBox(height: 10),
                LinearProgressIndicator(value: _progress!.fraction),
                const SizedBox(height: 4),
                Text(
                  _progress!.statusText,
                  style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                ),
              ],

              if (_errorText != null) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppTheme.error.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: AppTheme.error.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    _errorText!,
                    style: TextStyle(fontSize: 11, color: AppTheme.error),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (_isFetching)
          OutlinedButton(
            onPressed: () => setState(() => _cancelRequested = true),
            child: const Text('Cancel Query', style: TextStyle(fontSize: 12)),
          )
        else
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close', style: TextStyle(fontSize: 12)),
          ),
        FilledButton.icon(
          onPressed: (isConnected && !_isFetching) ? _handleFetchLogs : null,
          icon: const Icon(Icons.download_rounded, size: 16),
          label: const Text('Pull Logs', style: TextStyle(fontSize: 12)),
        ),
      ],
    );
  }

  Widget _buildTimeRangePanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _DateTimeTile(
                label: 'From',
                value: _dtFmt.format(_rangeStart),
                onTap: _isFetching
                    ? null
                    : () async {
                        final picked = await _pickDateTime(_rangeStart);
                        if (picked != null) {
                          setState(() {
                            _rangeStart = picked;
                            if (_rangeEnd.isBefore(_rangeStart)) {
                              _rangeEnd = _rangeStart.add(const Duration(hours: 1));
                            }
                          });
                        }
                      },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _DateTimeTile(
                label: 'To',
                value: _dtFmt.format(_rangeEnd),
                onTap: _isFetching
                    ? null
                    : () async {
                        final picked = await _pickDateTime(_rangeEnd);
                        if (picked != null) {
                          setState(() => _rangeEnd = picked);
                        }
                      },
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            _presetChip('Last 1h', const Duration(hours: 1)),
            _presetChip('Last 6h', const Duration(hours: 6)),
            _presetChip('Last 24h', const Duration(hours: 24)),
            _presetChip('Last 7d', const Duration(days: 7)),
            if (_dateRange?.hasData == true)
              ActionChip(
                label: const Text('All Available', style: TextStyle(fontSize: 11)),
                visualDensity: VisualDensity.compact,
                onPressed: _isFetching
                    ? null
                    : () => setState(() {
                          _rangeStart = _dateRange!.minDate!;
                          _rangeEnd = _dateRange!.maxDate!;
                        }),
              ),
          ],
        ),
      ],
    );
  }

  Widget _presetChip(String label, Duration span) {
    return ActionChip(
      label: Text(label, style: const TextStyle(fontSize: 11)),
      visualDensity: VisualDensity.compact,
      onPressed: _isFetching ? null : () => _applyRangePreset(span),
    );
  }

  Widget _buildDurationPanel() {
    final (previewStart, previewEnd) = _resolveQueryWindow();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DateTimeTile(
          label: 'Target Date & Time',
          value: _dtFmt.format(_durationAnchor),
          onTap: _isFetching
              ? null
              : () async {
                  final picked = await _pickDateTime(_durationAnchor);
                  if (picked != null) {
                    setState(() => _durationAnchor = picked);
                  }
                },
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            SizedBox(
              width: 90,
              child: _buildTextField(
                controller: _durationHoursController,
                label: 'Hours',
                enabled: !_isFetching,
                keyboardType: TextInputType.number,
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 90,
              child: _buildTextField(
                controller: _durationMinutesController,
                label: 'Minutes',
                enabled: !_isFetching,
                keyboardType: TextInputType.number,
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Wrap(
                spacing: 6,
                children: ConductorDurationMode.values.map((m) {
                  return ChoiceChip(
                    label: Text(m.label, style: const TextStyle(fontSize: 11)),
                    visualDensity: VisualDensity.compact,
                    selected: _durationMode == m,
                    onSelected: _isFetching
                        ? null
                        : (_) => setState(() => _durationMode = m),
                  );
                }).toList(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Window: ${_dtFmt.format(previewStart)} → ${_dtFmt.format(previewEnd)}',
          style: TextStyle(
            fontSize: 11,
            fontFamily: 'monospace',
            color: AppTheme.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    bool enabled = true,
    bool obscureText = false,
    bool monospace = false,
    TextInputType? keyboardType,
    Widget? suffixIcon,
    ValueChanged<String>? onChanged,
  }) {
    return TextField(
      controller: controller,
      enabled: enabled,
      obscureText: obscureText,
      keyboardType: keyboardType,
      onChanged: onChanged,
      style: TextStyle(
        fontSize: 12,
        fontFamily: monospace ? 'monospace' : null,
      ),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontSize: 11),
        isDense: true,
        suffixIcon: suffixIcon,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
    );
  }
}

class _DateTimeTile extends StatelessWidget {
  const _DateTimeTile({
    required this.label,
    required this.value,
    required this.onTap,
  });

  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppTheme.inputBorder),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(fontSize: 10, color: AppTheme.textSecondary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 12,
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w600,
                      color: AppTheme.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.calendar_today, size: 15, color: AppTheme.accent),
          ],
        ),
      ),
    );
  }
}
