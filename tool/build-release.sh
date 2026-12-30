#!/usr/bin/env bash
# OmniPass Android release 构建入口。
#
# 签名凭据通过 Gradle 项目属性注入（ORG_GRADLE_PROJECT_*），
# build.gradle.kts 不读磁盘、不读进程环境，debug 构建与凭据完全解耦。
set -euo pipefail
cd "$(dirname "$0")/.."

# Keep the distributed build floor if a future version change resets the counter.
historical_minimum_build=95
minimum_build=$(sed -nE 's/^version: [^+]+\+([0-9]+)$/\1/p' pubspec.yaml)
if [[ ! "$minimum_build" =~ ^[1-9][0-9]{0,8}$ ]] ||
   (( minimum_build < historical_minimum_build )); then
  echo "❌ pubspec.yaml 构建号必须至少为 ${historical_minimum_build}，以覆盖历史 Android 版本" >&2
  exit 1
fi
build_number="$minimum_build"
take_build_number=false
for argument in "$@"; do
  if "$take_build_number"; then
    build_number="$argument"
    take_build_number=false
  else
    case "$argument" in
      --build-number) take_build_number=true ;;
      --build-number=*) build_number="${argument#*=}" ;;
    esac
  fi
done
if "$take_build_number" ||
   [[ ! "$build_number" =~ ^[1-9][0-9]{0,8}$ ]] ||
   (( build_number < minimum_build )); then
  echo "❌ Android build number 必须为不低于 pubspec.yaml 的正整数（当前 ${minimum_build}）" >&2
  exit 1
fi

PW_FILE="_keystore/keystore-password.txt"
KEYSTORE="android/app/upload-keystore.jks"
ALIAS="omnipass"

if [ ! -f "$PW_FILE" ]; then
  echo "❌ 缺少签名密码文件: $PW_FILE" >&2
  exit 1
fi
if [ ! -f "$KEYSTORE" ]; then
  echo "❌ 缺少签名密钥: $KEYSTORE" >&2
  exit 1
fi

PW=$(tr -d '\r\n' <"$PW_FILE")
if [ -z "$PW" ]; then
  echo "❌ 密码文件为空: $PW_FILE" >&2
  exit 1
fi

export ORG_GRADLE_PROJECT_omnipassStorePassword="$PW"
export ORG_GRADLE_PROJECT_omnipassKeyPassword="$PW"
export ORG_GRADLE_PROJECT_omnipassKeyAlias="$ALIAS"
unset PW

exec flutter build apk --release --split-per-abi "$@" --dart-define="OMNIPASS_BUILD_NUMBER=$build_number"
