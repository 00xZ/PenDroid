# PenDroid

**Your Android APK security-testing lab on Kali Linux.**

DroidPal is a Bash helper for building and operating a graphical Android Emulator on a Kali Linux workstation. It installs the Android SDK command-line tools and host dependencies, creates a configurable Android Virtual Device (AVD), and provides shortcuts for common APK security-testing tasks.

> **Status:** Early-stage helper script. It has not been tested on every Kali release, Android Emulator build, or hardware configuration. Review the script before running it and expect to troubleshoot environment-specific issues.

## Features

- Creates a graphical Android 15 (API 35) AVD using the Google APIs x86_64 system image by default
- Configures the virtual device for a workstation with multiple CPU cores and ample RAM
- Starts and stops the emulator and checks its status
- Checks common SDK, ADB, display, and KVM setup issues
- Configures the emulator to use Burp Suite running on the Kali host
- Installs a Burp CA certificate into the emulator's system certificate store when the image supports root and writable-system remounting
- Downloads and starts a Frida server matching the emulator's detected CPU architecture
- Installs APK files, launches apps, and opens an ADB shell

## Requirements

- Kali Linux running as the host operating system, with a working desktop session
- A CPU with hardware virtualization support (Intel VT-x or AMD-V)
- KVM available to the Kali host and accessible by your normal user
- Internet access for downloading Android SDK components and Frida releases
- Enough free disk space for the Android SDK, system image, AVD, and APKs

A physical Android phone is **not required**.

This project is intended for a native Kali installation. If Kali is running inside another virtual machine, nested virtualization and KVM passthrough must be configured by the outer hypervisor; performance and compatibility may vary.

## Default configuration

| Setting | Default |
|---|---|
| AVD name | `Pentest_API_35` |
| Android version | Android 15 |
| API level | `35` |
| System image | `google_apis;x86_64` |
| Device profile | Pixel 5 |
| Emulator serial | `emulator-5554` |
| RAM | `6144` MB |
| CPU cores | `4` |
| Data partition | `8G` |
| Display | `1080 × 1920`, 420 dpi |
| Burp proxy | `10.0.2.2:8080` from the emulator |

The defaults are starting points, not universal performance recommendations. Adjust them to suit your host.

## Installation

Clone the repository and enter its directory:

```bash
git clone https://github.com/YOUR-USERNAME/DroidPal.git
cd DroidPal
```

Make the script executable:

```bash
chmod +x android-pentest.sh
```

Install host dependencies and Android SDK tools, then create the AVD:

```bash
./android-pentest.sh setup
```

The setup process uses `sudo` for package installation and adds your user to the `kvm` group. **Do not run the script itself with `sudo`.** Log out and back in (or reboot) after installation so the new group membership takes effect.

Then start the emulator:

```bash
./android-pentest.sh start
```

The Android Emulator opens as a normal graphical window. The first boot can take several minutes.

## Quick start

```bash
# Install host dependencies and create the AVD (one-time setup)
./android-pentest.sh setup

# Start the graphical Android emulator
./android-pentest.sh start

# Check connected devices and Android build details
./android-pentest.sh status

# Point Android's global HTTP proxy at Burp on the Kali host
./android-pentest.sh proxy on

# Install an APK
./android-pentest.sh install-apk ./app.apk

# Launch an installed app by package name
./android-pentest.sh launch com.example.app

# Open an ADB shell
./android-pentest.sh shell

# Stop the emulator
./android-pentest.sh stop
```

## Commands

| Command | Description |
|---|---|
| `install` | Install Kali host packages, Android command-line tools, SDK components, Frida tools, and Objection |
| `create` | Create and configure the Android Virtual Device |
| `setup` | Run `install` followed by `create` |
| `start` | Start the graphical emulator and wait for Android to finish booting |
| `stop` | Shut down the selected emulator |
| `status` | Show ADB devices and selected-device details |
| `doctor` | Print diagnostic information for KVM, SDK tools, AVDs, ADB, and the emulator log |
| `proxy on` | Set the emulator's global HTTP proxy to the Kali host at the configured port |
| `proxy off` | Disable the emulator's global HTTP proxy |
| `cert [burp.der]` | Install a Burp CA certificate as a system certificate, if the image permits it |
| `frida` | Download and start a Frida server matching the emulator ABI |
| `install-apk path.apk` | Install or replace an APK on the selected emulator |
| `launch package.name` | Launch an app by its Android package name |
| `shell` | Open an interactive ADB shell |

Run the script without arguments to display its built-in usage.

## Burp Suite setup

1. Start Burp Suite on Kali.
2. Configure a Burp Proxy listener on port `8080`. For the emulator's `10.0.2.2` host-gateway route, the listener should accept connections on the host interface reachable from the emulator. If you bind only to `127.0.0.1`, verify that your emulator can reach that listener in your setup; otherwise bind to an appropriate host interface and restrict access with your firewall.
3. Start the emulator and run:

   ```bash
   ./android-pentest.sh proxy on
   ```

4. Confirm the proxy is set to `10.0.2.2:8080` in Android's global proxy settings.
5. Install the Burp CA certificate if required for your test:

   ```bash
   ./android-pentest.sh cert
   ```

By default, `cert` tries to fetch Burp's certificate from `http://127.0.0.1:8080/cert`. You can instead provide a locally saved DER or PEM certificate:

```bash
./android-pentest.sh cert ./burp.der
```

### Certificate and Android-version limitations

The certificate command requires an emulator image that allows `adb root` and a successful `adb remount`. It may not work on Google Play images or on builds that restrict system partition modification. Android apps can also use certificate pinning or their own trust configuration; installing a CA does not automatically bypass those protections.

The emulator is started with `-writable-system`, but writable system changes and certificate persistence can vary with emulator snapshots and image behavior. Verify the certificate after reboot and reinstall it if necessary. Use only test certificates and test environments you control.

## Frida

Run:

```bash
./android-pentest.sh frida
```

The script reads the emulator's reported ABI and downloads the corresponding Frida server for the installed Frida CLI version. It then attempts to start the server as root inside the emulator.

The emulator image must permit `adb root`. Keep the Frida client and server versions aligned. If startup fails, check:

```bash
frida --version
adb devices -l
adb shell getprop ro.product.cpu.abi
```

## Configuration

The script supports environment-variable overrides:

| Variable | Default | Purpose |
|---|---|---|
| `API_LEVEL` | `35` | Android API level |
| `AVD_NAME` | `Pentest_API_35` | AVD name |
| `ADB_SERIAL` | `emulator-5554` | ADB device serial to target |
| `RAM_MB` | `6144` | Emulator RAM in MB |
| `CORES` | `4` | Number of virtual CPU cores |
| `PROXY_PORT` | `8080` | Burp listener port |
| `BOOT_TIMEOUT` | `360` | Boot wait timeout in seconds |
| `ANDROID_HOME` | `$HOME/Android` | Android SDK directory |
| `SYSTEM_IMAGE` | API-specific Google APIs x86_64 image | SDK system image package |

Example: create and start a differently named AVD with 8 GB RAM and 6 cores:

```bash
RAM_MB=8192 CORES=6 AVD_NAME=Pentest_Workstation ./android-pentest.sh create
RAM_MB=8192 CORES=6 AVD_NAME=Pentest_Workstation ./android-pentest.sh start
```

Use the same `AVD_NAME` and `ADB_SERIAL` values consistently for commands operating on that emulator. If you change `ADB_SERIAL`, ensure its port matches the emulator instance you intend to use.

## Troubleshooting

### KVM permission or acceleration errors

Check:

```bash
ls -l /dev/kvm
id
kvm-ok
emulator -accel-check
```

If needed, add your normal user to the KVM group:

```bash
sudo usermod -aG kvm "$USER"
```

Log out and back in, then retry. Also verify that hardware virtualization is enabled in your system firmware.

### Emulator does not boot

Run:

```bash
./android-pentest.sh doctor
```

Review the log at:

```text
/tmp/android-pentest-Pentest_API_35.log
```

The log filename changes with `AVD_NAME`. Check that the desktop session is available and that the SDK image and emulator packages installed successfully.

### `adb root` or certificate installation fails

The selected image may not permit root access or system partition remounting. Use a suitable rootable Google APIs/AOSP emulator image for workflows that require system-level changes. Do not assume every Google APIs image or build has identical root behavior.

### APK installation fails

Confirm the APK is valid and compatible with the emulator's Android version and ABI:

```bash
adb devices -l
adb install -r ./app.apk
```

For split APK packages, a single `install-apk` invocation may not be sufficient; use the appropriate ADB install-multiple workflow.

## Safety and responsible use

DroidPal is intended for authorized Android application security testing, education, and research.

- Test only applications, devices, accounts, and systems you own or are explicitly authorized to assess.
- Follow the rules and scope of the applicable bug bounty or security testing program.
- Treat APKs, certificates, test credentials, proxy captures, and Frida output as potentially sensitive.
- Use a dedicated test environment and avoid logging into personal accounts inside a research emulator.
- Do not use this project to access data or systems without permission.

## Known limitations

- This is a helper script, not a complete automated pentesting framework.
- Android image rootability, certificate trust behavior, and Frida compatibility depend on the selected image and tool versions.
- Some apps detect emulators, block proxying, use certificate pinning, or require hardware-backed services unavailable in an emulator.
- The script targets one configured ADB serial per invocation.
- The script has not been validated across all Kali releases and host configurations.

## Contributing

Issues and pull requests are welcome. When reporting a problem, include:

- Kali version and host architecture
- CPU and RAM configuration
- Android Emulator version
- Output from `./android-pentest.sh doctor`
- Relevant emulator log excerpts

Remove tokens, passwords, personal data, and other sensitive information before sharing logs.

## License

No license has been specified yet. Until a license is added to this repository, all rights remain with the copyright holder; do not assume the code is available for reuse, modification, or redistribution.
