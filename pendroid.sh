#!/usr/bin/env bash
#
# android-pentest.sh - Android emulator setup for bug bounty on Kali Linux
#
# Usage:
#   ./android-pentest.sh install            Install everything (run once, as your normal user)
#   ./android-pentest.sh start              Launch the emulator (writable system)
#   ./android-pentest.sh cert [burp.der]    Install Burp CA as a system cert (fetches from Burp if no file given)
#   ./android-pentest.sh proxy on|off       Enable/disable the emulator proxy (default 10.0.2.2:8080)
#   ./android-pentest.sh frida              Download + push + start frida-server on the emulator
#   ./android-pentest.sh install-apk f.apk  Install an APK
#   ./android-pentest.sh doctor             Run diagnostics (KVM, display, adb, AVD, log tail)
#
# Env overrides:
#   API_LEVEL=30  AVD_NAME=pentest  PROXY_PORT=8080  HEADLESS=1  RAM_MB=4096
#   DEBUG=1 (bash -x + emulator -verbose)  BOOT_TIMEOUT=300 (seconds)

set -euo pipefail
[[ "${DEBUG:-0}" == "1" ]] && set -x

API_LEVEL="${API_LEVEL:-30}"
AVD_NAME="${AVD_NAME:-pentest}"
PROXY_PORT="${PROXY_PORT:-8080}"
RAM_MB="${RAM_MB:-4096}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-300}"
LOG="/tmp/emulator-${AVD_NAME:-pentest}.log"
CMDLINE_TOOLS_URL="${CMDLINE_TOOLS_URL:-https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip}"
SYSTEM_IMAGE="system-images;android-${API_LEVEL};google_apis;x86_64"

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PATH="$PATH:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$HOME/.local/bin"

c_green=$'\e[32m'; c_yellow=$'\e[33m'; c_red=$'\e[31m'; c_off=$'\e[0m'
info()  { echo "${c_green}[+]${c_off} $*"; }
warn()  { echo "${c_yellow}[!]${c_off} $*"; }
die()   { echo "${c_red}[x]${c_off} $*" >&2; exit 1; }
need()  { command -v "$1" >/dev/null 2>&1 || die "Missing '$1'. Run: $0 install"; }

# ---------------------------------------------------------------- install
do_install() {
  [[ $EUID -eq 0 ]] && die "Run as your normal user (not root). sudo is used where needed."

  info "Installing system packages..."
  sudo apt-get update
  # Java: prefer 17, fall back to whatever default JDK Kali ships
  sudo apt-get install -y openjdk-17-jdk 2>/dev/null || sudo apt-get install -y default-jdk
  sudo apt-get install -y adb qemu-system-x86 cpu-checker unzip wget curl xz-utils \
    openssl python3-pip pipx libpulse0 libnss3 libxcomposite1 libxcursor1 libgl1 libxcb-cursor0 libxkbcommon-x11-0 libxcb-xinerama0
  sudo apt-get install -y jadx apktool 2>/dev/null || warn "jadx/apktool not installed via apt; install manually later."

  info "Adding $USER to the kvm group..."
  sudo usermod -aG kvm "$USER"

  if [[ -e /dev/kvm ]]; then
    info "/dev/kvm present - hardware acceleration should work."
  else
    warn "/dev/kvm not found. If Kali is a VM, enable nested virtualization (VT-x/AMD-V) in your hypervisor,"
    warn "or the emulator will be extremely slow."
  fi

  info "Installing Android command-line tools..."
  if [[ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]]; then
    mkdir -p "$ANDROID_HOME/cmdline-tools"
    tmp="$(mktemp -d)"
    wget -q --show-progress -O "$tmp/cmdtools.zip" "$CMDLINE_TOOLS_URL"
    unzip -q "$tmp/cmdtools.zip" -d "$tmp"
    rm -rf "$ANDROID_HOME/cmdline-tools/latest"
    mv "$tmp/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
    rm -rf "$tmp"
  else
    info "Command-line tools already installed."
  fi

  info "Persisting environment variables..."
  for rc in "$HOME/.zshrc" "$HOME/.bashrc"; do
    [[ -f "$rc" ]] || continue
    if ! grep -q "# android-pentest" "$rc"; then
      cat >> "$rc" <<'EOF'

# android-pentest
export ANDROID_HOME=$HOME/Android
export ANDROID_SDK_ROOT=$ANDROID_HOME
export PATH=$PATH:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$HOME/.local/bin
EOF
    fi
  done

  info "Accepting SDK licenses and installing SDK packages (this downloads ~1-2 GB)..."
  yes | sdkmanager --licenses >/dev/null 2>&1 || true
  sdkmanager "platform-tools" "emulator" "platforms;android-${API_LEVEL}" "$SYSTEM_IMAGE"

  info "Creating AVD '$AVD_NAME' ($SYSTEM_IMAGE)..."
  echo "no" | avdmanager create avd -n "$AVD_NAME" -k "$SYSTEM_IMAGE" --device "pixel_5" --force

  info "Installing Frida and Objection via pipx..."
  pipx ensurepath >/dev/null 2>&1 || true
  pipx install frida-tools 2>/dev/null || pipx upgrade frida-tools || true
  pipx install objection 2>/dev/null || pipx upgrade objection || true

  cat <<EOF

${c_green}Setup complete.${c_off}

IMPORTANT: log out and back in (or reboot) so the kvm group applies, then:

  $0 start          # boots the emulator (first boot is slow)
  $0 cert           # with Burp running on 127.0.0.1:${PROXY_PORT}, installs its CA as a system cert
  $0 proxy on       # routes emulator traffic through Burp
  $0 frida          # pushes + starts frida-server for SSL pinning bypass etc.

Burp tip: Proxy > Options > add a listener on 127.0.0.1:${PROXY_PORT}
(the emulator reaches the host at 10.0.2.2).
Also: check the program's scope and rules before testing.
EOF
}

# ---------------------------------------------------------------- start
diagnose_log() {
  warn "Last lines of $LOG:"
  tail -n 15 "$LOG" | sed 's/^/    /'
  if grep -q "permissions to use KVM" "$LOG"; then
    die "No KVM permission. Fix: sudo usermod -aG kvm $USER, then 'wsl --shutdown' (WSL) or re-login. Quick test: sg kvm -c \"$0 start\""
  elif grep -q "requires hardware acceleration" "$LOG"; then
    die "KVM unavailable. On WSL2 enable nestedVirtualization=true in .wslconfig, then 'wsl --shutdown'."
  elif grep -qE "Qt platform plugin|could not connect to display" "$LOG"; then
    return 42   # display problem; caller may retry headless
  fi
  die "Emulator exited unexpectedly. Re-run with DEBUG=1 for more detail."
}

launch_emulator() {
  local headless="$1"
  local args=(-avd "$AVD_NAME" -writable-system -no-snapshot -memory "$RAM_MB" -partition-size 4096 -gpu swiftshader_indirect)
  [[ "$headless" == "1" ]] && args+=(-no-window -no-audio)
  [[ "${DEBUG:-0}" == "1" ]] && args+=(-verbose)
  info "Launching emulator (headless=$headless). Log: $LOG"
  nohup emulator "${args[@]}" >"$LOG" 2>&1 &
  EMU_PID=$!
  local waited=0
  while (( waited < BOOT_TIMEOUT )); do
    if ! kill -0 "$EMU_PID" 2>/dev/null; then
      return 1   # process died
    fi
    if adb devices 2>/dev/null | grep -qw "device"; then
      if [[ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == "1" ]]; then
        info "Booted after ~${waited}s."
        return 0
      fi
    fi
    sleep 3; waited=$((waited+3))
    (( waited % 30 == 0 )) && info "Still waiting for boot... (${waited}s)"
  done
  warn "Timed out after ${BOOT_TIMEOUT}s waiting for boot."
  diagnose_log || true
  die "Boot timeout. Check '$0 doctor'."
}

do_start() {
  need emulator; need adb
  if pgrep -f "qemu-system-x86_64.*-avd $AVD_NAME|emulator.*-avd $AVD_NAME" >/dev/null; then
    warn "An emulator for '$AVD_NAME' is already running. Use: pkill -f emulator  to stop it."
    return 0
  fi
  if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
    die "No read/write access to /dev/kvm. Run: id  (is 'kvm' listed?). On WSL: 'wsl --shutdown' after adding yourself to kvm."
  fi
  adb start-server >/dev/null 2>&1 || true

  local headless="${HEADLESS:-0}"
  if [[ "$headless" != "1" && -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
    warn "No DISPLAY/WAYLAND_DISPLAY set; starting headless."
    headless=1
  fi

  if launch_emulator "$headless"; then return 0; fi

  # Process died: diagnose. Return code 42 means a display/Qt problem.
  local rc=0
  diagnose_log || rc=$?
  if [[ $rc -eq 42 && "$headless" != "1" ]]; then
    warn "Display/Qt plugin problem. Fix for windowed mode: sudo apt install libxcb-cursor0"
    warn "Retrying headless (use 'scrcpy' to view the screen)..."
    if launch_emulator 1; then return 0; fi
    diagnose_log || true
  fi
  die "Emulator failed to start."
}

do_doctor() {
  echo "--- user/groups";  id
  echo "--- /dev/kvm";     ls -l /dev/kvm 2>&1 || true
  [[ -r /dev/kvm && -w /dev/kvm ]] && info "KVM access OK" || warn "No KVM access for this shell"
  echo "--- display";      echo "DISPLAY=${DISPLAY:-<unset>} WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-<unset>}"
  dpkg -s libxcb-cursor0 >/dev/null 2>&1 && info "libxcb-cursor0 installed" || warn "libxcb-cursor0 missing: sudo apt install libxcb-cursor0"
  grep -qi microsoft /proc/version && info "Running under WSL" || true
  echo "--- tools";        for t in adb emulator sdkmanager avdmanager frida objection openssl; do
                              command -v "$t" >/dev/null && echo "ok  $t" || echo "MISS $t"; done
  echo "--- AVDs";         avdmanager list avd 2>/dev/null | grep -E "Name:|Path:" || echo "none"
  echo "--- adb devices";  adb devices 2>&1 || true
  echo "--- emulator procs"; pgrep -a emulator || echo "none"
  echo "--- log tail ($LOG)"; [[ -f "$LOG" ]] && tail -n 20 "$LOG" || echo "no log yet"
}

# ---------------------------------------------------------------- cert
make_writable_system() {
  adb root >/dev/null; adb wait-for-device
  if adb remount 2>&1 | grep -qi "succeeded"; then
    return 0
  fi
  warn "Remount failed; disabling verity and rebooting (one-time)..."
  adb shell avbctl disable-verification >/dev/null 2>&1 || true
  adb disable-verity >/dev/null 2>&1 || true
  adb reboot
  adb wait-for-device
  until [[ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == "1" ]]; do sleep 2; done
  adb root >/dev/null; adb wait-for-device
  adb remount 2>&1 | grep -qi "succeeded"
}

do_cert() {
  need adb; need openssl
  local in="${1:-}"
  local work; work="$(mktemp -d)"

  if [[ -z "$in" ]]; then
    info "No cert file given; trying to fetch from Burp at http://127.0.0.1:${PROXY_PORT}/cert ..."
    curl -sf -o "$work/burp.der" "http://127.0.0.1:${PROXY_PORT}/cert" \
      || die "Couldn't fetch cert. Is Burp running? Or pass a file: $0 cert cacert.der"
    in="$work/burp.der"
  fi

  # Accept DER or PEM
  if openssl x509 -inform DER -in "$in" -out "$work/cert.pem" 2>/dev/null; then :;
  elif openssl x509 -inform PEM -in "$in" -out "$work/cert.pem" 2>/dev/null; then :;
  else die "Could not parse '$in' as a DER or PEM certificate."; fi

  local hash; hash="$(openssl x509 -inform PEM -subject_hash_old -in "$work/cert.pem" | head -1)"
  cp "$work/cert.pem" "$work/$hash.0"
  info "Cert hash: $hash"

  adb wait-for-device
  if make_writable_system; then
    info "Installing cert to /system/etc/security/cacerts (persistent)..."
    adb push "$work/$hash.0" /system/etc/security/cacerts/ >/dev/null
    adb shell chmod 644 "/system/etc/security/cacerts/$hash.0"
  else
    warn "System partition not writable; using tmpfs overlay (lost on reboot)."
    adb root >/dev/null; adb wait-for-device
    adb push "$work/$hash.0" /data/local/tmp/ >/dev/null
    adb shell "mkdir -p /data/local/tmp/certs && cp /system/etc/security/cacerts/* /data/local/tmp/certs/ && \
      mount -t tmpfs tmpfs /system/etc/security/cacerts && \
      cp /data/local/tmp/certs/* /system/etc/security/cacerts/ && \
      cp /data/local/tmp/$hash.0 /system/etc/security/cacerts/ && \
      chown root:root /system/etc/security/cacerts/* && chmod 644 /system/etc/security/cacerts/* && \
      chcon u:object_r:system_file:s0 /system/etc/security/cacerts/*"
  fi
  rm -rf "$work"
  info "Done. Verify under Settings > Security > Encryption & credentials > Trusted credentials > System."
}

# ---------------------------------------------------------------- proxy
do_proxy() {
  need adb
  case "${1:-}" in
    on)  adb shell settings put global http_proxy "10.0.2.2:${PROXY_PORT}"; info "Proxy set to 10.0.2.2:${PROXY_PORT}" ;;
    off) adb shell settings put global http_proxy :0; info "Proxy cleared (reboot or toggle airplane mode if it lingers)" ;;
    *)   die "Usage: $0 proxy on|off" ;;
  esac
}

# ---------------------------------------------------------------- frida
do_frida() {
  need adb; need frida; need curl; need unxz
  local ver; ver="$(frida --version)"
  local name="frida-server-${ver}-android-x86_64"
  local out="$HOME/.cache/android-pentest"
  mkdir -p "$out"

  if [[ ! -f "$out/$name" ]]; then
    info "Downloading frida-server $ver (x86_64)..."
    curl -fL -o "$out/$name.xz" "https://github.com/frida/frida/releases/download/${ver}/${name}.xz"
    unxz -f "$out/$name.xz"
  fi

  adb root >/dev/null; adb wait-for-device
  adb shell "pkill frida-server" >/dev/null 2>&1 || true
  adb push "$out/$name" /data/local/tmp/frida-server >/dev/null
  adb shell chmod 755 /data/local/tmp/frida-server
  adb shell "nohup /data/local/tmp/frida-server >/dev/null 2>&1 &"
  sleep 2
  info "frida-server started. Test with: frida-ps -U"
}

# ---------------------------------------------------------------- apk
do_install_apk() {
  need adb
  [[ -f "${1:-}" ]] || die "Usage: $0 install-apk app.apk"
  adb install -r "$1"
}

# ---------------------------------------------------------------- main
case "${1:-}" in
  install)      do_install ;;
  start)        do_start ;;
  cert)         shift; do_cert "${1:-}" ;;
  proxy)        shift; do_proxy "${1:-}" ;;
  frida)        do_frida ;;
  install-apk)  shift; do_install_apk "${1:-}" ;;
  doctor)       do_doctor ;;
  *) sed -n '3,/^set -euo/{/^set -euo/!p}' "$0" ;;
esac
