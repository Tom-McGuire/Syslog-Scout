# Specification: Full Clean Rename — `Syslog-Server` $\rightarrow$ `Syslog-Scout` (Option 2)

> **Prerequisite:** Rename the GitHub repository in GitHub Settings (`Settings -> General -> Repository name`) from `Syslog-Server` to `Syslog-Scout`, and update the local git remote:
> ```bash
> git remote set-url origin git@github.com:Tom-McGuire/Syslog-Scout.git
> ```

---

## 1. Naming Mapping

| Item | Old Value | New Value |
| :--- | :--- | :--- |
| **Display Name** | `Syslog Server` | `Syslog Scout` |
| **Top Bar Title** | `SYSLOG SERVER` | `SYSLOG SCOUT` |
| **GitHub Repo** | `Tom-McGuire/Syslog-Server` | `Tom-McGuire/Syslog-Scout` |
| **Dart Package (`pubspec.yaml`)** | `syslog_server` | `syslog_scout` |
| **Executable / Binary Name** | `syslog_server` | `syslog_scout` |
| **App / Bundle ID** | `...syslog_server` | `com.tommcguire.syslog_scout` (match existing prefix) |
| **User Manual URL** | `.../Syslog-Server/blob/main/USER_MANUAL.pdf` | `.../Syslog-Scout/blob/main/USER_MANUAL.pdf` |

---

## 2. Implementation Checklist

1. **Dart Package & Imports**:
   - Update `name: syslog_scout` in `pubspec.yaml` and update the description.
   - Replace all `package:syslog_server/` imports across `lib/` and `test/` with `package:syslog_scout/`.
   - Run `flutter pub get`.
2. **UI Branding & Documentation**:
   - Update `MaterialApp.title`, Top Control Bar title/subtitle, Demo Walkthrough copy, Help/About dialogs, and `USER_MANUAL.pdf` URL (`https://github.com/Tom-McGuire/Syslog-Scout/blob/main/USER_MANUAL.pdf`).
   - Update `README.md` and `USER_MANUAL.pdf` (if already generated).
3. **Desktop Platform Packaging**:
   - **Linux**: `linux/CMakeLists.txt` (`BINARY_NAME`, `APPLICATION_ID`), `linux/my_application.cc` (window title), and any `.desktop` packaging scripts.
   - **Windows**: `windows/CMakeLists.txt`, `windows/runner/main.cpp` (window title), `windows/runner/Runner.rc` (`FileDescription`, `ProductName`, `InternalName`, `OriginalFilename`), and `windows/installer/*.iss` (Inno Setup app name, output filename, executable name).
   - **macOS**: `macos/Runner/Configs/AppInfo.xcconfig` (`PRODUCT_NAME`, `PRODUCT_BUNDLE_IDENTIFIER`).
4. **CI / Release Workflows**:
   - Update `.github/workflows/release.yml` (and `ci.yml` if applicable) so built Windows/Linux/macOS zip, `.deb`, and Inno Setup installer filenames use `syslog_scout` / `Syslog-Scout`.
5. **Verification**:
   - Search codebase for remaining `syslog_server` / `Syslog Server` strings (keep protocol terminology like "Start Syslog Listener/Server" where it describes the UDP/TCP collector function).
   - Run `flutter analyze` and `flutter test` with zero errors.
