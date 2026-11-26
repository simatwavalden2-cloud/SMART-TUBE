# SmartTube on Windows

One-click script that runs [SmartTube](https://github.com/yuliskov/SmartTube) (an open-source
YouTube client for Android TV) on Windows using the official Android emulator.

> **Unofficial.** This project is not affiliated with or endorsed by the SmartTube authors,
> Google, or YouTube. It only automates installing the official SmartTube release in an
> Android emulator. It contains no SmartTube code or binaries.

## What it does

1. Installs Android command-line tools, emulator, platform-tools, build-tools and an x86 system
   image into `%LOCALAPPDATA%\SmartTubeAndroid` (no Android Studio needed).
2. Downloads the official **x86** SmartTube APK from the same release manifest the app uses to
   self-update.
3. Verifies the APK's signing certificate against the pinned SmartTube certificate and refuses
   to install on a mismatch.
4. Creates a TV-profile virtual device, boots it, installs and launches SmartTube.
5. Writes `Launch-SmartTube.cmd` for next time.

## Requirements

- Windows 10/11, 64-bit
- CPU virtualization enabled in BIOS/UEFI
- Windows Hypervisor Platform feature (admin, then reboot):
  `Enable-WindowsOptionalFeature -Online -FeatureName HypervisorPlatform -All`
- Several GB of disk space and a stable connection (the system image is large)

## Usage

```powershell
powershell -ExecutionPolicy Bypass -File .\SmartTube-Windows.ps1
```

| Parameter | Default | Meaning |
|---|---|---|
| `-Channel` | `beta` | `beta` or `stable` |
| `-ImageKind` | `tv` | `tv` (Android TV image) or `phone` (Google APIs image) |
| `-ApiLevel` | `34` | Android API level of the system image |
| `-RamMB` | `3072` | Emulator RAM |
| `-ApkPath` | | Use a local APK instead of downloading |
| `-LaunchOnly` | | Boot the existing emulator and start the app |
| `-SkipSignatureCheck` | | Skip the certificate pin (not recommended) |

Controls in the emulator: arrow keys = D-pad, Enter = select, Esc = Back.
Sign in via Settings > Accounts, then enter the code at `youtube.com/activate`.

## Notes

- Arm64-only APKs need an ARM-translating image (API 30+ x86_64, `-ImageKind phone`). The
  default x86 build avoids this.
- If the TV system image is unavailable, the script falls back to the phone image.
- The pinned certificate hash is in the script (`$PinnedCertSha256`). If upstream rotates its
  signing key, update it or open an issue.
- Technical notes from analyzing the app: [docs/ANALYSIS.md](docs/ANALYSIS.md).

## Status

The script passes a PowerShell syntax check, but end-to-end testing on Windows is still needed.
Please open an issue with the output if something fails.

## License

MIT for the contents of this repository. SmartTube itself is a separate project under its own license.
