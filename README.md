# Syslog Scout

**Debugging a switch, firewall, access point, or Linux host that only emits transient syslog errors over UDP or TCP shouldn't require spinning up a full Splunk or Graylog server.** Syslog Scout lets you **receive syslog UDP on Windows, macOS, and Linux** straight on your workstation, **test firewall syslog output on a local laptop** in seconds, and **analyze RFC 5424 logs offline** from CSV, TSV, or raw log dumps — all in a fast, self-contained desktop app powered by an embedded SQLite engine.

📖 **[User Manual (PDF)](USER_MANUAL.pdf)** · 📦 **[Download via Scout Launcher](https://github.com/Tom-McGuire/Net-App-Launcher/releases)** · 🚀 **[Direct Syslog Scout Releases](https://github.com/Tom-McGuire/Syslog-Scout/releases)**

![Syslog Scout showing live color-coded severity chips with counts, virtualized log table, and bottom raw packet inspector](docs/images/syslog-scout-live.png)

---

## Download & Install

Syslog Scout is part of the **Network Suite** and requires **zero external binaries** (no Java, Docker, database server, or WinPcap/Npcap required).

- **Recommended — All-in-One Suite Installer:** Download [**Scout Launcher**](https://github.com/Tom-McGuire/Net-App-Launcher) from the [**Scout Launcher Releases page**](https://github.com/Tom-McGuire/Net-App-Launcher/releases) to install, launch, and auto-update Syslog Scout alongside companion tools like [**Packet Scout**](https://github.com/Tom-McGuire/Packet-Scout).
- **Standalone Download:** Grab the latest portable **Windows (x64)**, **macOS**, or **Linux (x64)** archive directly from [**Syslog-Scout Releases**](https://github.com/Tom-McGuire/Syslog-Scout/releases).

> **Windows / macOS First-Run Security Prompts:** These tools are free, open-source projects and are not yet code-signed with commercial certificates.
> - **Windows:** If SmartScreen appears, click **"More info"** → **"Run anyway"**.
> - **macOS:** Right-click the `.app`, select **Open**, and confirm (or run `xattr -c Syslog\ Scout.app` in Terminal).

---

## Ports, Firewall & Permissions

No third-party dependencies are required — just pick an adapter, pick a port, and click **Start Server**:

- **Windows:** Standard users can receive syslog UDP on Windows on port `514` directly. On first run, **Windows Defender Firewall** will prompt you to allow incoming traffic — approve Private/Domain networks so switches and firewalls can reach your laptop.
- **macOS & Linux:** Port `514` is privileged (`< 1024`). Either run with elevated privileges (`sudo`) or choose an unprivileged preset port (**`1514`** or **`5140`**) from the toolbar dropdown and point your sending device's syslog target to that port.

---

## Key Capabilities

### Real-Time Capture & Local Firewall / Switch Testing
- **Dual UDP & TCP Listeners:** Simultaneously receive RFC 5424, RFC 3164 (BSD), and unstructured vendor logs (Cisco ASA, Catalyst, Netgear, Luminex, ESXi, Linux `systemd`) on port `514`, `1514`, `5140`, or any custom port.
- **One-Click Adapter Copy:** Automatically detects Ethernet, Wi-Fi, Loopback, and `0.0.0.0` interfaces with a **Copy IP** button to quickly test firewall syslog output on your local laptop.
- **High-Throughput SQLite Buffering:** 50 ms micro-batch ingestion absorbs network log storms without UI stutter, with automatic retention capping.

### Fast Triage, AND/NOT Filtering & Packet Inspection
- **Virtualized High-Density Table:** Modeled after [**Packet Scout**](https://github.com/Tom-McGuire/Packet-Scout), featuring resizable columns, multi-column sorting, and 1,000-row paginated infinite scrolling.
- **3-Row AND/NOT Filter Pills:** Filter or exclude (`NOT`) by color-coded **Severity** chips with live counts (`Emergency` through `Debug`), **Known Devices**, and **Source IPs**, plus facility multi-select and instant full-text search.
- **Bottom Packet Inspector:** Inspect parsed metadata, detected hardware MAC identities, and the exact raw syslog payload.

### Analyze RFC 5424 & Vendor Logs Offline
- **CSV, TSV, TXT & JSON Import:** Open exports from Syslog Scout, Kiwi Syslog, Splunk, Graylog, tab-separated `.txt`/`.tsv` dumps, or ETC Conductor PostgreSQL logs to analyze RFC 5424 logs offline.
- **Sanitized Export:** Export filtered views to OWASP formula-injection-safe **CSV** or structured **JSON**.
- **Built-In Demo Mode:** Load realistic sample switch, firewall, and server logs to explore the UI without external hardware.

### Network Suite Integration & Headless CLI
- **Shared Device Identity & `shared_logs.db`:** Automatically extracts MAC addresses from log payloads (DHCP snooping, 802.1X, DAI), resolves IEEE OUI vendors and custom device names via `network_suite_shared`, and mirrors live logs into the suite's WAL-mode `shared_logs.db` for cross-app correlation.
- **Pure-Dart CLI Worker (`syslog_scout_cli`):** Bundled headless CLI supporting `listen`, `serve` (with `SuiteControlServer` on loopback port `44104`), `query`, `export`, and `clear` for scripting and automated E2E workflows.

---

## Building from Source

### Prerequisites
- [Flutter SDK](https://flutter.dev/docs/get-started/install) (3.24+ / Dart 3.13+)
- Platform C++ toolchain:
  - **Windows:** Visual Studio 2022 (*Desktop development with C++*)
  - **macOS:** Xcode & Command Line Tools
  - **Linux:** `clang`, `cmake`, `ninja-build`, `pkg-config`, `libgtk-3-dev`, `libsqlite3-dev`

### Run & Test
```bash
git clone https://github.com/Tom-McGuire/Syslog-Scout.git
cd Syslog-Scout
flutter pub get

# Run desktop GUI (windows, macos, or linux)
flutter run -d linux

# Run full unit, widget, and CLI test suite
flutter test

# Build pure-Dart headless CLI worker
dart build cli --target=bin/syslog_scout_cli.dart -o build/cli
```

---

## License

MIT License. See [LICENSE](LICENSE) for details.
