#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# 1. System packages via apt-get (only if missing)
REQUIRED_PKGS=(
  just
  device-tree-compiler
  gperf
  protobuf-compiler
  cmake
  ninja-build
  ccache
  xz-utils
  yq
  python3-venv
  bsdextrautils
)

missing_pkgs=()
for pkg in "${REQUIRED_PKGS[@]}"; do
  if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
    missing_pkgs+=("$pkg")
  fi
done

if [ "${#missing_pkgs[@]}" -gt 0 ]; then
  echo "Installing missing system packages: ${missing_pkgs[*]}"
  export DEBIAN_FRONTEND=noninteractive
  sudo apt-get update -qq
  sudo apt-get install -y --no-install-recommends "${missing_pkgs[@]}"
else
  echo "All required system packages are already installed."
fi

# 2. Zephyr SDK 0.16.8 (arm-zephyr-eabi)
ZEPHYR_SDK_VERSION="0.16.8"
SDK_DIR="$HOME/.local/opt/zephyr-sdk-${ZEPHYR_SDK_VERSION}"
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|aarch64) ;;
  *)
    echo "Unsupported architecture for Zephyr SDK: $ARCH" >&2
    exit 1
    ;;
esac

if [ ! -x "$SDK_DIR/arm-zephyr-eabi/bin/arm-zephyr-eabi-gcc" ] || [ ! -x "$SDK_DIR/setup.sh" ]; then
  echo "Installing Zephyr SDK ${ZEPHYR_SDK_VERSION} (${ARCH}, arm-zephyr-eabi)..."
  (
    tmp_dir="$(mktemp -d)"
    trap 'rm -rf "$tmp_dir"' EXIT
    base_url="https://github.com/zephyrproject-rtos/sdk-ng/releases/download/v${ZEPHYR_SDK_VERSION}"
    minimal_tar="zephyr-sdk-${ZEPHYR_SDK_VERSION}_linux-${ARCH}_minimal.tar.xz"
    toolchain_tar="toolchain_linux-${ARCH}_arm-zephyr-eabi.tar.xz"

    curl -fsSL -o "$tmp_dir/$minimal_tar" "$base_url/$minimal_tar"
    curl -fsSL -o "$tmp_dir/$toolchain_tar" "$base_url/$toolchain_tar"

    mkdir -p "$HOME/.local/opt"
    tar -xf "$tmp_dir/$minimal_tar" -C "$HOME/.local/opt"
    tar -xf "$tmp_dir/$toolchain_tar" -C "$SDK_DIR"
  )
else
  echo "Zephyr SDK ${ZEPHYR_SDK_VERSION} is already installed at $SDK_DIR."
fi

"$SDK_DIR/setup.sh" -c

# 3. Isolated Python virtual environments
mkdir -p "$HOME/.local/bin" "$HOME/.local/venv"

ensure_venv() {
  local venv_dir="$1"
  if [ ! -x "$venv_dir/bin/python" ]; then
    if command -v uv >/dev/null 2>&1; then
      uv venv "$venv_dir"
    else
      python3 -m venv "$venv_dir"
    fi
  fi
}

pip_install() {
  local venv_dir="$1"
  shift
  if command -v uv >/dev/null 2>&1; then
    uv pip install --python "$venv_dir/bin/python" "$@"
  else
    "$venv_dir/bin/pip" install --no-input "$@"
  fi
}

ZMK_VENV="$HOME/.local/venv/zmk"
ensure_venv "$ZMK_VENV"
pip_install "$ZMK_VENV" "west>=0.14.0" "protobuf>=4.21.6,<5" "setuptools>=66.1.0,<81"

KD_VENV="$HOME/.local/venv/keymap-drawer"
ensure_venv "$KD_VENV"
pip_install "$KD_VENV" "keymap-drawer==0.23.0"
ln -sfn "$KD_VENV/bin/keymap" "$HOME/.local/bin/keymap"

# 4. Persist environment variables in ~/.bashrc
touch "$HOME/.bashrc"
sed -i '/case \$- in/,/esac/d' "$HOME/.bashrc" 2>/dev/null || true

for line in \
  'export ZEPHYR_SDK_INSTALL_DIR="$HOME/.local/opt/zephyr-sdk-0.16.8"' \
  'export ZEPHYR_TOOLCHAIN_VARIANT="zephyr"' \
  'export PATH="$HOME/.local/bin:$HOME/.local/venv/zmk/bin:$PATH"'; do
  grep -qxF "$line" "$HOME/.bashrc" || echo "$line" >> "$HOME/.bashrc"
done

export ZEPHYR_SDK_INSTALL_DIR="$HOME/.local/opt/zephyr-sdk-${ZEPHYR_SDK_VERSION}"
export ZEPHYR_TOOLCHAIN_VARIANT="zephyr"
export PATH="$HOME/.local/bin:$HOME/.local/venv/zmk/bin:$PATH"

# 5. Initialize/update West workspace and Zephyr Python requirements
if [ ! -d "$REPO_ROOT/.west" ]; then
  west init -l config
fi
west update --fetch-opt=--filter=blob:none
west zephyr-export
pip_install "$ZMK_VENV" -r "$REPO_ROOT/zephyr/scripts/requirements-base.txt" "protobuf>=4.21.6,<5"

echo "Environment setup complete."
