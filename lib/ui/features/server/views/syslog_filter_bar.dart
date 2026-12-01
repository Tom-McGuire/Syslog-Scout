import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:provider/provider.dart';
import '../../../../domain/models/syslog_facility.dart';
import '../../../../domain/models/syslog_filter.dart';
import '../../../../domain/models/syslog_severity.dart';
import '../../../theme/app_theme.dart';
import '../view_models/syslog_view_model.dart';
import 'edit_device_dialog.dart';

class SyslogFilterBar extends StatefulWidget {
  const SyslogFilterBar({super.key});

  @override
  State<SyslogFilterBar> createState() => _SyslogFilterBarState();
}

class _SyslogFilterBarState extends State<SyslogFilterBar> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  bool _isExpanded = true;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String val, SyslogViewModel vm) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      vm.setSearchQuery(val);
    });
  }

  Future<void> _showDeviceContextMenu(
    SyslogViewModel vm,
    String key,
    String displayName,
    Offset position,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;

    final isMac = SharedDevice.isValidMac(key);
    final messenger = ScaffoldMessenger.of(context);

    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(position.dx, position.dy, 0, 0),
        Rect.fromLTWH(0, 0, overlay.size.width, overlay.size.height),
      ),
      items: [
        PopupMenuItem(
          value: 'filter',
          child: Row(
            children: [
              const Icon(Icons.filter_alt, size: 16),
              const SizedBox(width: 8),
              Expanded(child: Text('Filter by $displayName', overflow: TextOverflow.ellipsis)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'edit',
          child: Row(
            children: [
              const Icon(Icons.edit, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isMac ? 'Edit Device in Shared Library' : 'Save & Name in Shared Library',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        const PopupMenuItem(
          value: 'hide',
          child: Row(
            children: [
              Icon(Icons.visibility_off, size: 16),
              SizedBox(width: 8),
              Expanded(child: Text('Hide from Device Filters', overflow: TextOverflow.ellipsis)),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'copy',
          child: Row(
            children: [
              const Icon(Icons.copy, size: 16),
              const SizedBox(width: 8),
              Expanded(child: Text('Copy "$key"', overflow: TextOverflow.ellipsis)),
            ],
          ),
        ),
      ],
    );

    if (choice == null || !mounted) return;
    switch (choice) {
      case 'filter':
        vm.toggleDeviceFilter(key);
        break;
      case 'edit':
        if (!mounted) return;
        SharedDevice? device;
        if (isMac && SharedDeviceDatabase.instance.isInitialized) {
          device = SharedDeviceDatabase.instance.getDeviceByMac(key);
        }
        await EditDeviceDialog.show(
          context,
          macAddress: isMac ? key : '',
          initialName: device?.name ?? (isMac ? null : displayName),
          initialCategory: device?.deviceType,
          initialVendor: device?.vendor,
          initialNotes: device?.notes ?? (isMac ? null : 'Syslog sender source: $key'),
        );
        break;
      case 'hide':
        vm.setDeviceHidden(key, true);
        break;
      case 'copy':
        await Clipboard.setData(ClipboardData(text: key));
        messenger.showSnackBar(
          SnackBar(
            content: Text('Copied $key to clipboard'),
            duration: const Duration(seconds: 2),
          ),
        );
        break;
    }
  }

  Widget _buildRowHeader({
    required IconData icon,
    required Color iconColor,
    required String title,
    required bool isNot,
    required ValueChanged<bool> onNotChanged,
  }) {
    return SizedBox(
      width: 175,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          AndNotToggle(
            isNot: isNot,
            onChanged: onNotChanged,
          ),
          const SizedBox(width: 8),
          Icon(icon, size: 14, color: iconColor),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<SyslogViewModel>();
    final filter = vm.filter;
    final severityCounts = vm.severityCounts;
    final hasActiveQuickFilters = filter.hasActiveFilter;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Row 1: Search text, Facility, Auto-Detected Switch, Clear Filters & Expand/Collapse
          Row(
            children: [
              // Search Query with 250ms debounce
              Expanded(
                flex: 4,
                child: SizedBox(
                  height: 34,
                  child: TextField(
                    controller: _searchController,
                    onChanged: (val) => _onSearchChanged(val, vm),
                    style: const TextStyle(fontSize: 12),
                    decoration: InputDecoration(
                      hintText: 'Search message, host, app, IP...',
                      prefixIcon: const Icon(Icons.search, size: 16),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 14),
                              onPressed: () {
                                _searchDebounce?.cancel();
                                _searchController.clear();
                                vm.setSearchQuery('');
                              },
                            )
                          : null,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),

              // Facility Multi-Select Dropdown
              PopupMenuButton<SyslogFacility>(
                tooltip: 'Filter by Facility',
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: AppTheme.inputBorder),
                    color: AppTheme.surfaceHigh,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.category_outlined, size: 16, color: AppTheme.textSecondary),
                      const SizedBox(width: 6),
                      Text(
                        filter.selectedFacilities.isEmpty
                            ? 'All Facilities'
                            : '${filter.selectedFacilities.length} Facilities',
                        style: const TextStyle(fontSize: 12),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.arrow_drop_down, size: 18),
                    ],
                  ),
                ),
                itemBuilder: (context) {
                  return SyslogFacility.values.map((fac) {
                    final isChecked = filter.selectedFacilities.contains(fac);
                    return CheckedPopupMenuItem<SyslogFacility>(
                      value: fac,
                      checked: isChecked,
                      child: Text('${fac.nameStr} (${fac.description})', style: const TextStyle(fontSize: 12)),
                    );
                  }).toList();
                },
                onSelected: (fac) {
                  vm.toggleFacility(fac);
                },
              ),
              const SizedBox(width: 10),

              // Auto-Detected Switch Container (Consistent with Packet Scout)
              Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: vm.showAutoDetected
                        ? Theme.of(context).colorScheme.primary
                        : AppTheme.inputBorder,
                  ),
                  color: AppTheme.surfaceHigh,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.sensors,
                      size: 16,
                      color: vm.showAutoDetected
                          ? Theme.of(context).colorScheme.primary
                          : AppTheme.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    const Text(
                      'Auto-Detected',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 4),
                    Switch(
                      value: vm.showAutoDetected,
                      onChanged: (val) => vm.setShowAutoDetected(val),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ],
                ),
              ),

              if (hasActiveQuickFilters) ...[
                const SizedBox(width: 8),
                ActionChip(
                  avatar: const Icon(Icons.filter_alt_off, size: 14),
                  label: const Text('Clear Filters', style: TextStyle(fontSize: 11)),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onPressed: () {
                    _searchDebounce?.cancel();
                    _searchController.clear();
                    vm.resetFilters();
                  },
                ),
              ],

              const SizedBox(width: 8),

              // Collapse / Expand Toggle
              Tooltip(
                message: _isExpanded ? 'Collapse filter rows' : 'Expand filter rows',
                child: IconButton(
                  icon: Icon(_isExpanded ? Icons.unfold_less : Icons.unfold_more, size: 18),
                  onPressed: () => setState(() => _isExpanded = !_isExpanded),
                ),
              ),
            ],
          ),

          if (_isExpanded) ...[
            const SizedBox(height: 8),
            // Pill Row 1: Triage Severity Filter Row (with AND/NOT toggle)
            _buildTriageFilterRow(context, vm, filter, severityCounts),

            const SizedBox(height: 6),
            // Pill Row 2: Shared Device Library & Auto-Detected Filter Row (with AND/NOT toggle)
            _buildDeviceFilterRow(context, vm),

            const SizedBox(height: 6),
            // Pill Row 3: Dynamic Source IP Filter Row from active logs/CSV (with AND/NOT toggle)
            _buildIpFilterRow(context, vm),
          ],
        ],
      ),
    );
  }

  Widget _buildTriageFilterRow(
    BuildContext context,
    SyslogViewModel vm,
    SyslogFilterCriteria filter,
    Map<SyslogSeverity, int> severityCounts,
  ) {
    final isNot = filter.isSeverityNot;
    return Row(
      children: [
        _buildRowHeader(
          icon: Icons.shield_outlined,
          iconColor: Colors.orangeAccent,
          title: 'Triage',
          isNot: isNot,
          onNotChanged: vm.setSeverityNot,
        ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: SyslogSeverity.values.map((sev) {
                final isSelected = filter.selectedSeverities.contains(sev);
                final count = severityCounts[sev] ?? 0;
                final activeColor = isNot ? Colors.redAccent : sev.color;

                return Padding(
                  padding: const EdgeInsets.only(right: 6.0),
                  child: FilterChip(
                    selected: isSelected,
                    showCheckmark: false,
                    labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    avatar: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: sev.color,
                      ),
                    ),
                    label: Text(
                      '${sev.label} ($count)',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                        decoration: (isSelected && isNot) ? TextDecoration.lineThrough : null,
                        color: isSelected
                            ? (AppTheme.isDark ? Colors.white : AppTheme.textPrimary)
                            : AppTheme.textSecondary,
                      ),
                    ),
                    selectedColor: activeColor.withValues(alpha: 0.30),
                    backgroundColor: AppTheme.surfaceHigh,
                    side: BorderSide(
                      color: isSelected ? activeColor : AppTheme.inputBorder,
                      width: 1,
                    ),
                    onSelected: (_) => vm.toggleSeverity(sev),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDeviceFilterRow(BuildContext context, SyslogViewModel vm) {
    final knownDevices = vm.knownLabeledDevices;
    final autoDetected = vm.showAutoDetected ? vm.autoDetectedSources : const <String>[];
    final deviceCounts = vm.deviceCounts;
    final isNot = vm.isDeviceNot;

    return Row(
      children: [
        _buildRowHeader(
          icon: Icons.devices,
          iconColor: Colors.blueAccent,
          title: 'Devices',
          isNot: isNot,
          onNotChanged: vm.setDeviceNot,
        ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                // 1. Known Labeled Devices from Shared Library
                ...knownDevices.map((device) {
                  final isSelected = vm.selectedDeviceKeys.contains(device.macAddress);
                  final count = deviceCounts[device.macAddress] ?? 0;
                  final activeColor =
                      isNot ? Colors.redAccent : Theme.of(context).colorScheme.primary;

                  return Padding(
                    padding: const EdgeInsets.only(right: 6.0),
                    child: GestureDetector(
                      onSecondaryTapUp: (details) {
                        _showDeviceContextMenu(vm, device.macAddress, device.name, details.globalPosition);
                      },
                      child: FilterChip(
                        selected: isSelected,
                        showCheckmark: false,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        avatar: CircleAvatar(
                          radius: 7,
                          backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                          child: Icon(device.category.icon, size: 9, color: Theme.of(context).colorScheme.primary),
                        ),
                        label: Text(
                          '${device.name} ($count)',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                            decoration: (isSelected && isNot) ? TextDecoration.lineThrough : null,
                            color: isSelected
                                ? (AppTheme.isDark ? Colors.white : AppTheme.textPrimary)
                                : AppTheme.textPrimary,
                          ),
                        ),
                        tooltip: 'Device: ${device.name}\nMAC: ${device.macAddress}${device.vendor != null ? '\nVendor: ${device.vendor}' : ''}\n(Right-click for options)',
                        selectedColor: activeColor.withValues(alpha: 0.30),
                        backgroundColor: AppTheme.surfaceHigh,
                        side: BorderSide(
                          color: isSelected ? activeColor : AppTheme.inputBorder,
                          width: 1,
                        ),
                        onSelected: (_) => vm.toggleDeviceFilter(device.macAddress),
                      ),
                    ),
                  );
                }),

                // 2. Add Device Chip Button
                Padding(
                  padding: const EdgeInsets.only(right: 6.0),
                  child: ActionChip(
                    avatar: const Icon(Icons.add, size: 14),
                    label: const Text('Add Device', style: TextStyle(fontSize: 11)),
                    tooltip: 'Add new device to Shared Device Library',
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    backgroundColor: AppTheme.surfaceHigh,
                    side: BorderSide(color: AppTheme.inputBorder),
                    onPressed: () {
                      EditDeviceDialog.show(context, macAddress: '');
                    },
                  ),
                ),

                if (knownDevices.isNotEmpty && autoDetected.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Container(
                    height: 18,
                    width: 1,
                    color: Theme.of(context).dividerColor.withValues(alpha: 0.3),
                  ),
                  const SizedBox(width: 8),
                ],

                // 3. Auto-Detected Sources
                ...autoDetected.map((src) {
                  final isSelected = vm.selectedDeviceKeys.contains(src);
                  final count = deviceCounts[src] ?? 0;
                  final activeColor = isNot ? Colors.redAccent : Colors.blueAccent;

                  return Padding(
                    padding: const EdgeInsets.only(right: 6.0),
                    child: GestureDetector(
                      onSecondaryTapUp: (details) {
                        _showDeviceContextMenu(vm, src, src, details.globalPosition);
                      },
                      child: FilterChip(
                        selected: isSelected,
                        showCheckmark: false,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        avatar: CircleAvatar(
                          radius: 7,
                          backgroundColor: Colors.blueGrey.withValues(alpha: 0.2),
                          child: const Icon(Icons.sensors, size: 9, color: Colors.blueAccent),
                        ),
                        label: Text(
                          '$src ($count)',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                            decoration: (isSelected && isNot) ? TextDecoration.lineThrough : null,
                            color: isSelected
                                ? (AppTheme.isDark ? Colors.white : AppTheme.textPrimary)
                                : AppTheme.textPrimary,
                          ),
                        ),
                        tooltip: 'Auto-Detected Source: $src\n(Right-click for options)',
                        selectedColor: activeColor.withValues(alpha: 0.30),
                        backgroundColor: AppTheme.surfaceHigh,
                        side: BorderSide(
                          color: isSelected ? activeColor : AppTheme.inputBorder,
                          width: 1,
                        ),
                        onSelected: (_) => vm.toggleDeviceFilter(src),
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildIpFilterRow(BuildContext context, SyslogViewModel vm) {
    final ipEntries = vm.ipCounts.entries.toList(growable: false);
    final isNot = vm.isIpNot;

    return Row(
      children: [
        _buildRowHeader(
          icon: Icons.router_outlined,
          iconColor: AppTheme.teal,
          title: 'Source IPs',
          isNot: isNot,
          onNotChanged: vm.setIpNot,
        ),
        Expanded(
          child: ipEntries.isEmpty
              ? Text(
                  'No source IPs in current logs',
                  style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: ipEntries.map((entry) {
                      final ip = entry.key;
                      final count = entry.value;
                      final isSelected = vm.selectedIps.contains(ip);
                      final activeColor = isNot ? Colors.redAccent : AppTheme.teal;

                      return Padding(
                        padding: const EdgeInsets.only(right: 6.0),
                        child: GestureDetector(
                          onSecondaryTapUp: (_) async {
                            await Clipboard.setData(ClipboardData(text: ip));
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Copied $ip to clipboard'),
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                            }
                          },
                          child: FilterChip(
                            selected: isSelected,
                            showCheckmark: false,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(
                              Icons.lan_outlined,
                              size: 12,
                              color: isSelected ? activeColor : AppTheme.textSecondary,
                            ),
                            label: Text(
                              '$ip ($count)',
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11,
                                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                                decoration:
                                    (isSelected && isNot) ? TextDecoration.lineThrough : null,
                                color: isSelected
                                    ? (AppTheme.isDark ? Colors.white : AppTheme.textPrimary)
                                    : AppTheme.textPrimary,
                              ),
                            ),
                            tooltip: isNot
                                ? 'Exclude Source IP: $ip ($count logs) — Right-click to copy'
                                : 'Filter Source IP: $ip ($count logs) — Right-click to copy',
                            selectedColor: activeColor.withValues(alpha: 0.25),
                            backgroundColor: AppTheme.surfaceHigh,
                            side: BorderSide(
                              color: isSelected ? activeColor : AppTheme.inputBorder,
                              width: 1,
                            ),
                            onSelected: (_) => vm.toggleIpFilter(ip),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
        ),
      ],
    );
  }
}

/// Segmented `AND | NOT` filter polarity toggle modeled after Packet Scout.
class AndNotToggle extends StatelessWidget {
  const AndNotToggle({
    super.key,
    required this.isNot,
    required this.onChanged,
  });

  final bool isNot;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: isNot
          ? 'Inverted (excludes selected pills)'
          : 'Normal (includes selected pills)',
      child: Container(
        height: 28,
        decoration: BoxDecoration(
          color: AppTheme.surfaceHigh,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: isNot
                ? Colors.redAccent.withValues(alpha: 0.85)
                : AppTheme.inputBorder,
            width: isNot ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            InkWell(
              onTap: () => onChanged(false),
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(6)),
              child: Container(
                height: 28,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: !isNot
                      ? theme.colorScheme.primaryContainer
                      : Colors.transparent,
                  borderRadius: const BorderRadius.horizontal(left: Radius.circular(6)),
                ),
                child: Text(
                  'AND',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                    color: !isNot
                        ? theme.colorScheme.onPrimaryContainer
                        : AppTheme.textSecondary,
                  ),
                ),
              ),
            ),
            InkWell(
              onTap: () => onChanged(true),
              borderRadius: const BorderRadius.horizontal(right: Radius.circular(6)),
              child: Container(
                height: 28,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: isNot
                      ? Colors.redAccent.withValues(alpha: 0.25)
                      : Colors.transparent,
                  borderRadius: const BorderRadius.horizontal(right: Radius.circular(6)),
                ),
                child: Text(
                  'NOT',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                    color: isNot ? Colors.redAccent : AppTheme.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
