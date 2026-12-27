import 'dart:io';

import 'package:syslog_scout/cli/syslog_scout_cli_runner.dart';

Future<void> main(List<String> args) async {
  final runner = SyslogScoutCliRunner();
  runner.installSignalHandlers();
  try {
    exitCode = await runner.run(args);
  } finally {
    await runner.disposeSignalHandlers();
  }
}
