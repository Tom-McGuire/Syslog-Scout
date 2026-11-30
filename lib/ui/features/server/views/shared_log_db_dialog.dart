import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../../../data/services/database/shared_log_writer_service.dart';
import '../../../theme/app_theme.dart';
import '../view_models/syslog_view_model.dart';

/// Dialog triggered from the bottom status bar `Shared Log DB` pill, displaying
/// current `shared_logs.db` disk usage / row count and providing live sync
/// toggle, manual retention prune, and clear controls.
class SharedLogDbDialog extends StatefulWidget {
  const SharedLogDbDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (_) => const SharedLogDbDialog(),
    );
  }

  @override
  State<SharedLogDbDialog> createState() => _SharedLogDbDialogState();
}

class _SharedLogDbDialogState extends State<SharedLogDbDialog> {
  SharedLogDbStats? _stats;
  bool _isLoading = true;
  bool _isBusy = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  Future<void> _loadStats() async {
    final vm = context.read<SyslogViewModel>();
    final stats = await vm.getSharedLogDbStats();
    if (!mounted) return;
    setState(() {
      _stats = stats;
      _isLoading = false;
    });
  }

  Future<void> _handlePrune() async {
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    final vm = context.read<SyslogViewModel>();
    final removed = await vm.pruneSharedLogDb();
    await _loadStats();
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _statusMessage = removed > 0
          ? 'Pruned $removed expired/excess event(s).'
          : 'Retention check complete (0 rows removed).';
    });
  }

  Future<void> _handleClear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Shared Log DB?'),
        content: const Text(
          'This removes all stored events from shared_logs.db for all Network Suite apps. '
          'Your current local Syslog Scout session table will remain intact.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.error,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Clear Shared DB'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    final vm = context.read<SyslogViewModel>();
    final removed = await vm.clearSharedLogDb();
    await _loadStats();
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _statusMessage = 'Cleared $removed event(s) from shared_logs.db.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<SyslogViewModel>();
    final stats = _stats;

    return AlertDialog(
      backgroundColor: AppTheme.surface,
      title: Row(
        children: [
          Icon(
            Icons.storage_rounded,
            size: 20,
            color: vm.isSharedLogDbActive ? AppTheme.success : AppTheme.textSecondary,
          ),
          const SizedBox(width: 8),
          Text(
            'Shared Log Database (shared_logs.db)',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: AppTheme.textPrimary,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Cross-process WAL-mode SQLite log store shared with companion Network Suite tools (e.g. Show Scout, Multicast Scout). Automatic retention keeps up to 7 days / 250,000 rows.',
              style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.surfaceHigh,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: AppTheme.border),
              ),
              child: _isLoading
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _StatRow(
                          label: 'Status',
                          value: vm.isSharedLogDbActive ? 'Active (Read & Write)' : 'Paused',
                          valueColor: vm.isSharedLogDbActive
                              ? AppTheme.success
                              : AppTheme.textSecondary,
                        ),
                        const SizedBox(height: 4),
                        _StatRow(
                          label: 'Disk Size',
                          value: stats?.formattedSize ?? 'Unavailable',
                        ),
                        const SizedBox(height: 4),
                        _StatRow(
                          label: 'Stored Events',
                          value: stats?.rowCount?.toString() ?? 'Unknown',
                        ),
                        if (stats?.databasePath != null) ...[
                          const SizedBox(height: 4),
                          _StatRow(
                            label: 'Path',
                            value: stats!.databasePath!,
                            monospace: true,
                          ),
                        ],
                      ],
                    ),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                'Enable Shared Log DB Sync',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textPrimary,
                ),
              ),
              subtitle: Text(
                'Stream live syslog packets out and tail urgent events from other suite apps',
                style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
              ),
              value: vm.isSharedLogDbEnabled,
              onChanged: (val) => vm.setSharedLogDbEnabled(val),
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _statusMessage!,
                style: TextStyle(
                  fontSize: 11,
                  color: AppTheme.accent,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        OutlinedButton.icon(
          onPressed: _isBusy ? null : _handlePrune,
          icon: const Icon(Icons.cleaning_services_outlined, size: 15),
          label: const Text('Prune Now', style: TextStyle(fontSize: 12)),
        ),
        OutlinedButton.icon(
          onPressed: _isBusy ? null : _handleClear,
          style: OutlinedButton.styleFrom(
            foregroundColor: AppTheme.isDark ? Colors.red.shade300 : AppTheme.error,
          ),
          icon: const Icon(Icons.delete_forever_outlined, size: 15),
          label: const Text('Clear Shared DB', style: TextStyle(fontSize: 12)),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close', style: TextStyle(fontSize: 12)),
        ),
      ],
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({
    required this.label,
    required this.value,
    this.valueColor,
    this.monospace = false,
  });

  final String label;
  final String value;
  final Color? valueColor;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(
            label,
            style: TextStyle(fontSize: 11, color: AppTheme.textSecondary),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 11,
              fontFamily: monospace ? 'monospace' : null,
              fontWeight: FontWeight.w600,
              color: valueColor ?? AppTheme.textPrimary,
            ),
            overflow: TextOverflow.ellipsis,
            maxLines: 2,
          ),
        ),
      ],
    );
  }
}
