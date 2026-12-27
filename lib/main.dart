import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:network_suite_shared/network_suite_shared.dart';
import 'package:provider/provider.dart';

import 'cli/syslog_scout_cli_runner.dart';
import 'domain/models/launch_adapter_config.dart';
import 'domain/models/syslog_filter.dart';
import 'domain/models/syslog_severity.dart';
import 'ui/features/server/view_models/syslog_view_model.dart';
import 'ui/features/server/views/syslog_screen.dart';
import 'ui/theme/app_theme.dart';

String? _readArgValue(List<String> args, String flag) {
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == flag && i + 1 < args.length) {
      return args[i + 1].trim();
    }
    if (arg.startsWith('$flag=')) {
      return arg.substring(flag.length + 1).trim();
    }
  }
  return null;
}

Future<void> main([List<String> args = const []]) async {
  WidgetsFlutterBinding.ensureInitialized();

  final dataDir = _readArgValue(args, '--data-dir');
  if (dataDir != null && dataDir.isNotEmpty) {
    SuitePaths.setDataDirOverride(dataDir);
  }

  final launchAdapterConfig = LaunchAdapterConfig.fromArgs(args);
  final controlPortStr = _readArgValue(args, '--control-port');
  final controlPort =
      controlPortStr != null ? int.tryParse(controlPortStr) : null;
  final controlHost = _readArgValue(args, '--control-host') ?? '127.0.0.1';
  final controlToken =
      _readArgValue(args, '--control-token') ??
      Platform.environment['SCOUT_CONTROL_TOKEN'];

  // Safely initialize shared device database (standalone resilient).
  try {
    await SharedDeviceDatabase.instance.init();
    final mode = await SharedDeviceDatabase.instance.getThemeMode();
    AppTheme.applyThemeMode(mode);
  } catch (e) {
    debugPrint('Shared device database fallback: $e');
  }

  // Safely initialize shared WAL-mode syslog database (standalone resilient).
  try {
    await SharedLogDatabase.instance.init();
    unawaited(
      SharedLogDatabase.instance.pruneOldEvents().catchError((Object e) {
        debugPrint('Shared log database prune warning: $e');
        return 0;
      }),
    );
  } catch (e) {
    debugPrint('Shared log database fallback: $e');
  }

  runApp(
    SyslogServerApp(
      launchAdapterConfig: launchAdapterConfig,
      controlPort: controlPort,
      controlHost: controlHost,
      controlToken: controlToken,
    ),
  );
}

class SyslogServerApp extends StatefulWidget {
  const SyslogServerApp({
    super.key,
    this.launchAdapterConfig,
    this.viewModel,
    this.database,
    this.controlPort,
    this.controlHost = '127.0.0.1',
    this.controlToken,
  });

  final LaunchAdapterConfig? launchAdapterConfig;
  final SyslogViewModel? viewModel;
  final SharedDeviceDatabase? database;
  final int? controlPort;
  final String controlHost;
  final String? controlToken;

  @override
  State<SyslogServerApp> createState() => _SyslogServerAppState();
}

class _SyslogServerAppState extends State<SyslogServerApp>
    with WidgetsBindingObserver {
  late ThemeMode _themeMode;
  late final SyslogViewModel _viewModel;
  late final bool _ownsViewModel;
  StreamSubscription<void>? _dbSubscription;
  Timer? _pollTimer;
  SuiteControlServer? _controlServer;

  SharedDeviceDatabase get _db =>
      widget.database ?? SharedDeviceDatabase.instance;

  ThemeMode get _currentThemeMode =>
      AppTheme.isDark ? ThemeMode.dark : ThemeMode.light;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsViewModel = widget.viewModel == null;
    _viewModel = widget.viewModel ??
        SyslogViewModel(initialAdapterConfig: widget.launchAdapterConfig);
    _themeMode = _currentThemeMode;
    _syncTheme();
    _dbSubscription = _db.onDatabaseChanged.listen((_) => _syncTheme());
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      _pollTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _syncTheme(),
      );
      unawaited(_startControlServer());
    }
  }

  Future<void> _startControlServer() async {
    final server = SuiteControlServer(
      appId: 'syslog-scout',
      version: syslogScoutVersion,
      port: widget.controlPort ?? SuiteControlPorts.syslogScout,
      host: widget.controlHost,
      mode: 'gui',
      authToken: widget.controlToken,
      runtimeRegistry: SuiteRuntimeRegistry(),
      onStatus: () {
        final st = _viewModel.serverStatus;
        return {
          'listening': st.isListening,
          'bind': st.bindAddress,
          'syslogPort': st.port,
          'udpEnabled': st.udpEnabled,
          'tcpEnabled': st.tcpEnabled,
          'totalReceivedCount': st.totalReceivedCount,
          'totalBytesReceived': st.totalBytesReceived,
          'messagesPerSecond': st.messagesPerSecond,
          'totalLogCount': _viewModel.totalLogCount,
          'activeAdapter': _viewModel.selectedAdapter.ipAddress,
        };
      },
      onCapabilities: () => {
        'appId': 'syslog-scout',
        'appName': 'Syslog Scout',
        'version': syslogScoutVersion,
        'mode': 'gui',
        'defaultControlPort': SuiteControlPorts.syslogScout,
        'actions': const ['start', 'stop', 'query', 'clear', 'flush'],
      },
      onResults: () {
        final records = _viewModel.logs.take(200).toList(growable: false);
        return {
          'totalCount': _viewModel.totalLogCount,
          'events': records.map(syslogRecordToCliJson).toList(growable: false),
        };
      },
      onAction: (actionName, params) async {
        switch (actionName) {
          case 'start':
            final port = (params['port'] as num?)?.toInt() ??
                _viewModel.serverStatus.port;
            final bind = params['bind'] as String?;
            final protocol = (params['protocol'] as String?) ?? 'both';
            await _viewModel.startServer(
              port: port,
              bindAddress: bind,
              enableUdp: protocol == 'udp' || protocol == 'both',
              enableTcp: protocol == 'tcp' || protocol == 'both',
            );
            return {
              'listening': _viewModel.serverStatus.isListening,
              'syslogPort': _viewModel.serverStatus.port,
            };
          case 'stop':
            await _viewModel.stopServer();
            return {'listening': false};
          case 'flush':
            await _viewModel.repository.flushSharedLogWriter();
            return {'flushed': true};
          case 'query':
            final limit = (params['limit'] as num?)?.toInt() ?? 100;
            final sourceIp = (params['sourceIp'] as String?)?.trim() ?? '';
            final search = (params['search'] as String?)?.trim() ?? '';
            final minSev = (params['minSeverity'] as num?)?.toInt();
            final selectedSevs = minSev != null
                ? SyslogSeverity.values
                    .where((s) => s.code <= minSev)
                    .toSet()
                : const <SyslogSeverity>{};
            final records = _viewModel.repository.getLogsPaged(
              limit: limit,
              filter: SyslogFilterCriteria(
                remoteIp: sourceIp,
                searchQuery: search,
                selectedSeverities: selectedSevs,
              ),
            );
            return {
              'totalMatched': records.length,
              'events':
                  records.map(syslogRecordToCliJson).toList(growable: false),
            };
          case 'clear':
            final dbChoice = (params['db'] as String?)?.trim() ?? 'local';
            if (dbChoice == 'shared') {
              final deleted = await _viewModel.clearSharedLogDb();
              return {'db': 'shared', 'deletedCount': deleted};
            }
            final prev = _viewModel.totalLogCount;
            _viewModel.clearLogs();
            return {'db': 'local', 'deletedCount': prev};
          default:
            throw ArgumentError('Unknown action: $actionName');
        }
      },
      onShutdown: () async {
        await _teardownRuntime();
        exit(0);
      },
    );

    try {
      await server.start();
      _controlServer = server;
    } catch (e) {
      debugPrint('SuiteControlServer startup warning: $e');
    }
  }

  Future<void> _teardownRuntime() async {
    try {
      await _controlServer?.stop();
      _controlServer = null;
    } catch (_) {}
    try {
      await _viewModel.stopServer();
      await _viewModel.repository.flushSharedLogWriter();
    } catch (_) {}
    try {
      if (SharedLogDatabase.instance.isInitialized) {
        SharedLogDatabase.instance.dispose();
      }
    } catch (_) {}
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await _teardownRuntime();
    return AppExitResponse.exit;
  }

  Future<void> _syncTheme() async {
    try {
      final modeStr = await _db.getThemeMode();
      AppTheme.applyThemeMode(modeStr);
      final nextMode = _currentThemeMode;
      if (mounted && _themeMode != nextMode) {
        setState(() {
          _themeMode = nextMode;
        });
      }
    } catch (_) {
      // Ignore if shared database is unavailable during initialization.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _dbSubscription?.cancel();
    _pollTimer?.cancel();
    unawaited(_controlServer?.stop());
    if (_ownsViewModel) {
      _viewModel.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = MaterialApp(
      title: 'Syslog Scout',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: AppTheme.lightTheme(),
      darkTheme: AppTheme.darkTheme(),
      home: KeyedSubtree(
        key: ValueKey(_themeMode),
        child: const SyslogScreen(),
      ),
    );

    return ChangeNotifierProvider<SyslogViewModel>.value(
      value: _viewModel,
      child: app,
    );
  }
}
