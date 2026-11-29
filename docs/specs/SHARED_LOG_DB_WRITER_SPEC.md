# Specification: Write Incoming Syslog Events to Shared Log DB (`shared_logs.db`)

> **Prerequisite:** `network_suite_shared` must first implement `SharedLogDatabase` and `SharedSyslogEvent` (see `network-suite-shared/docs/specs/SHARED_LOG_DB_SPEC.md`).

---

## 1. Overview & Goal
Update **Syslog-Server** to stream live incoming RFC 3164 / RFC 5424 syslog messages into the Network Suite's shared WAL-mode SQLite database (`shared_logs.db` via `network_suite_shared`).

This allows companion tools like **Show-Scout** (and future timeline overlays in **Packet-Scout** / **TShark-Interface**) to read live switch logs simultaneously without competing for UDP/TCP port 514.

---

## 2. Implementation Requirements

1. **Upgrade `network_suite_shared`**:
   - Run `flutter pub upgrade network_suite_shared` to pull `SharedLogDatabase` and `SharedSyslogEvent`.
   - Initialize `await SharedLogDatabase.instance.init()` on startup (in `main.dart` alongside `SharedDeviceDatabase.instance.init()`), calling `pruneOldEvents()` non-blockingly on startup to keep disk usage bounded.
   - Cleanly close `SharedLogDatabase.instance.dispose()` in `didRequestAppExit`.

2. **Batched High-Throughput Writer**:
   - Create or extend the log ingestion pipeline (`SyslogRepository` / `SyslogViewModel`) with a lightweight write buffer (`List<SharedSyslogEvent>`):
     - Flush via `SharedLogDatabase.instance.insertBatch(...)` every **150–250ms** OR immediately when the buffer reaches **50 events**, whichever comes first.
   - Map each incoming live syslog message to `SharedSyslogEvent`:
     - `receivedAtMs`: `DateTime.now().toUtc().millisecondsSinceEpoch` (local PC UTC epoch ms so timestamps align across tools even if switch clocks drift).
     - `deviceTimestamp`: parsed RFC 3164/5424 timestamp string from the message.
     - `sourceIp`, `sourceMac` (if resolved), `hostname`, `appName`, `facility`, `severity`, `message`, `rawPayload`.
     - `ingestedBy`: `'syslog-server'` (or `'syslog-scout'` after rename).

3. **Strict Demo Mode Isolation**:
   - **Never** write Demo Mode / simulated logs (`loadDemoLogs()`) into `SharedLogDatabase`! Only real live network-received logs should be mirrored to `shared_logs.db`.

4. **Optional UI Status Indicator**:
   - Show a subtle status pill or toggle in Settings/Status Bar (enabled by default): **`Shared Log DB: Active`** so users know logs are being shared with companion tools like Show-Scout.

5. **Testing & Verification**:
   - Add unit tests verifying live events are batched into `SharedLogDatabase`, timestamps are UTC epoch ms, and Demo Mode logs are **not** written to `SharedLogDatabase`.
   - Run `flutter analyze` and `flutter test` with zero errors.
