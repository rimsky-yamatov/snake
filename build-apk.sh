#!/usr/bin/env bash
# PocketBasic プロジェクトから Android の APK を作る(GitHub Codespaces / Ubuntu 用)
#
#   ./build-apk.sh           道具をそろえて APK を作る → dist/<名前>-debug.apk
#   ./build-apk.sh --setup   道具(Android SDK / NDK / Gradle / pocbc)をそろえるだけ
#
# 環境変数(任意):
#   POCBC_REPO  pocbc のリポジトリ(既定 https://github.com/rimsky-yamatov/pocbc)
#   POCBC_REF   使うブランチ・タグ(既定 main)
#   ABIS        作る CPU 種別(既定 "arm64-v8a armeabi-v7a x86_64")
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TOOLS="${TOOLS:-$HOME/.pocbc-tools}"
POCBC_REPO="${POCBC_REPO:-https://github.com/rimsky-yamatov/pocbc}"
POCBC_REF="${POCBC_REF:-main}"
ABIS="${ABIS:-arm64-v8a armeabi-v7a x86_64}"
NDK_VER="27.2.12479018"
GRADLE_VER="8.9"
CMDLINE_ZIP="commandlinetools-linux-11076708_latest.zip"

export ANDROID_HOME="$TOOLS/android-sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/$NDK_VER"
export PATH="$TOOLS/gradle-$GRADLE_VER/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$TOOLS/pocbc/target/release:$HOME/.cargo/bin:$PATH"

step() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mエラー: %s\033[0m\n' "$*" >&2; exit 1; }
mkdir -p "$TOOLS"

# 同時に 2 つ動くと rustup / sdkmanager のダウンロードがぶつかるので、ロックで順番待ちにする
# (Codespace 作成直後は postCreateCommand の --setup が裏で動いていることがある)
exec 9>"$TOOLS/.lock"
if ! flock -n 9; then
  echo "別の build-apk.sh(初回セットアップ)が動いています。終わるまで待ちます…"
  flock 9
fi

# ---- 1. 基本のコマンド ----
need_apt=()
for c in curl unzip git cc; do command -v "$c" >/dev/null || need_apt+=("$c"); done
if [ ${#need_apt[@]} -gt 0 ]; then
  step "apt で足りないものを入れる: ${need_apt[*]}"
  sudo apt-get update -q
  sudo apt-get install -y -q curl unzip git build-essential
fi

# ---- 2. JDK 17 ----
jv="$(java -version 2>&1 | sed -nE 's/.*version "([0-9]+).*/\1/p' | head -1 || true)"
if [ "${jv:-0}" != "17" ]; then
  step "JDK 17 を入れる(いまは ${jv:-なし})"
  sudo apt-get install -y -q openjdk-17-jdk-headless
  export JAVA_HOME="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
fi

# ---- 3. Rust ----
if ! command -v rustup >/dev/null; then
  step "Rust(rustup)を入れる"
  curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
  export PATH="$HOME/.cargo/bin:$PATH"
fi

# ---- 4. Android SDK / NDK ----
if [ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then
  step "Android コマンドラインツールを入れる"
  tmp="$(mktemp -d)"
  curl -sSL "https://dl.google.com/android/repository/$CMDLINE_ZIP" -o "$tmp/cl.zip"
  unzip -q "$tmp/cl.zip" -d "$tmp"
  mkdir -p "$ANDROID_HOME/cmdline-tools"
  rm -rf "$ANDROID_HOME/cmdline-tools/latest"
  mv "$tmp/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
  rm -rf "$tmp"
fi
ndk_ok() { [ -f "$ANDROID_NDK_HOME/source.properties" ] && find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -name libunwind.a 2>/dev/null | grep -q .; }
if [ -d "$ANDROID_NDK_HOME" ] && ! ndk_ok; then
  step "NDK が壊れている(途中までしか入っていない)ので消して入れ直す"
  rm -rf "$ANDROID_NDK_HOME" "$TOOLS/jniLibs"   # 壊れた NDK で作りかけたものも捨てる
fi
sdk_ok() { [ -f "$ANDROID_HOME/platforms/android-34/android.jar" ] && [ -f "$ANDROID_HOME/platforms/android-34/source.properties" ] \
  && [ -x "$ANDROID_HOME/build-tools/34.0.0/aapt2" ] && [ -f "$ANDROID_HOME/build-tools/34.0.0/source.properties" ]; }
# sdkmanager が同時に 2 つ動くと platforms/android-34-2 のような重複ができ、正しい場所に入らなくなる
rm -rf "$ANDROID_HOME"/platforms/android-34-* "$ANDROID_HOME"/build-tools/34.0.0-* "$ANDROID_HOME"/platform-tools-* "$ANDROID_HOME"/ndk/*-[0-9]
if ! sdk_ok; then
  rm -rf "$ANDROID_HOME/platforms/android-34" "$ANDROID_HOME/build-tools/34.0.0"   # 途中までのものは消す
fi
if ! ndk_ok || ! sdk_ok; then
  step "SDK Platform 34 / Build-Tools 34 / NDK $NDK_VER を入れる(数分かかります)"
  avail_gb="$(df -Pk "$TOOLS" | awk 'NR==2 {print int($4/1024/1024)}')"
  [ "$avail_gb" -ge 6 ] || die "ディスクの空きが ${avail_gb}GB しかありません(6GB 以上必要)。df -h で確認してください"
  yes | sdkmanager --licenses >/dev/null || true
  sdkmanager "platform-tools" "platforms;android-34" "build-tools;34.0.0" "ndk;$NDK_VER"
  ndk_ok || die "NDK のインストールに失敗しました(上の sdkmanager の出力を確認してください)"
  sdk_ok || die "SDK Platform / Build-Tools のインストールに失敗しました(上の sdkmanager の出力を確認してください)"
fi

# ---- 5. Gradle ----
if [ ! -x "$TOOLS/gradle-$GRADLE_VER/bin/gradle" ]; then
  step "Gradle $GRADLE_VER を入れる"
  curl -sSL "https://services.gradle.org/distributions/gradle-$GRADLE_VER-bin.zip" -o "$TOOLS/gradle.zip"
  unzip -q -o "$TOOLS/gradle.zip" -d "$TOOLS"
  rm -f "$TOOLS/gradle.zip"
fi

# ---- 6. pocbc(PC 用の本体と、Android 用のランタイム libpocbc_core.so) ----
if [ ! -d "$TOOLS/pocbc/.git" ]; then
  step "pocbc を取得: $POCBC_REPO ($POCBC_REF)"
  git clone -q --depth 1 -b "$POCBC_REF" "$POCBC_REPO" "$TOOLS/pocbc"
fi
if [ ! -x "$TOOLS/pocbc/target/release/pocbc" ]; then
  step "pocbc をビルド"
  (cd "$TOOLS/pocbc" && cargo build --release --locked)
fi
abi_target() {
  case "$1" in
    arm64-v8a) echo aarch64-linux-android ;;
    armeabi-v7a) echo armv7-linux-androideabi ;;
    x86_64) echo x86_64-linux-android ;;
    x86) echo i686-linux-android ;;
    *) die "未対応の ABI: $1" ;;
  esac
}
targets_ok() {
  local inst; inst="$(rustup target list --installed)"
  for t in "$@"; do grep -qx "$t" <<<"$inst" || return 1; done
}
JNI="$TOOLS/jniLibs"
missing=0
for a in $ABIS; do [ -f "$JNI/$a/libpocbc_core.so" ] || missing=1; done
if [ "$missing" = 1 ]; then
  step "Android 用ランタイムをビルド ($ABIS)"
  targets=(); ndk_args=()
  for a in $ABIS; do targets+=("$(abi_target "$a")"); ndk_args+=(-t "$a"); done
  cd "$TOOLS/pocbc"   # cargo が使うのと同じツールチェーンに入れる
  echo "rustup: $(command -v rustup) / cargo: $(command -v cargo) / $(rustc --version)"
  for i in 1 2 3; do
    if rustup target add "${targets[@]}" && targets_ok "${targets[@]}"; then break; fi
    [ "$i" = 3 ] && die "rustup target add に失敗しました"
    echo "rustup のダウンロードに失敗。やり直します ($i/3)"
    rm -f "${RUSTUP_HOME:-$HOME/.rustup}"/downloads/*.partial 2>/dev/null || true
    sleep 3
  done
  command -v cargo-ndk >/dev/null || cargo install cargo-ndk --locked
  # Rust の std は Android で -lunwind をリンクするが、NDK の libunwind.a は clang の
  # リソースディレクトリ(lib/clang/<版>/lib/linux/<arch>/)にあって探索パスに入らないことがある。
  # ABI ごとに場所を探して -L で渡す。
  for a in $ABIS; do
    case "$a" in
      arm64-v8a) arch=aarch64 ;; armeabi-v7a) arch=arm ;; x86_64) arch=x86_64 ;; x86) arch=i386 ;;
    esac
    lib="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -path "*/lib/linux/$arch/libunwind.a" 2>/dev/null | head -1)"
    [ -n "$lib" ] || die "NDK に $arch 用の libunwind.a が見つかりません($ANDROID_NDK_HOME)"
    var="CARGO_TARGET_$(abi_target "$a" | tr 'a-z-' 'A-Z_')_RUSTFLAGS"
    export "$var=-L $(dirname "$lib")"
    echo "$var=-L $(dirname "$lib")"
  done
  (cd "$TOOLS/pocbc" && cargo ndk "${ndk_args[@]}" -o "$JNI" build --release --lib --locked)
fi

if [ "${1:-}" = "--setup" ]; then
  step "準備完了。./build-apk.sh で APK を作れます"
  exit 0
fi

# ---- 7. APK を作る ----
cd "$ROOT"
NAME="$(sed -nE 's/^name *= *"([^"]+)".*/\1/p' pocketbasic.toml | head -1 | tr 'A-Z ' 'a-z-')"
step "文法チェック(PC で 30 フレームだけ動かす)"
pocbc run --fast --frames 30 > /dev/null
step "Gradle プロジェクトを生成"
rm -rf build/android
pocbc android --jnilibs "$JNI" -o build/android
step "gradle assembleDebug"
(cd build/android && gradle --no-daemon -q assembleDebug)
mkdir -p dist
cp build/android/app/build/outputs/apk/debug/app-debug.apk "dist/$NAME-debug.apk"
step "できました: dist/$NAME-debug.apk"
ls -lh "dist/$NAME-debug.apk"
