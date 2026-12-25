#!/bin/bash
set -e

HKZ_EGG_NAME="HkzSCPSLEGG"
HKZ_EGG_AUTHOR="hakyz"
HKZ_EGG_VERSION="1.1.15"

hkz_msg() { echo "[${HKZ_EGG_NAME}] $*"; }
hkz_step() { echo "[${HKZ_EGG_NAME}] >> $*"; }
hkz_err() { echo "[${HKZ_EGG_NAME}] ERROR: $*" >&2; }

hkz_curl() {
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 "$@"
}

hkz_fix_dns() {
  printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\nnameserver 9.9.9.9\noptions timeout:2 attempts:3\n' >/etc/resolv.conf
  getent hosts github.com >/dev/null 2>&1 \
    || curl -fsS --connect-timeout 10 -o /dev/null https://github.com \
    || { hkz_err "DNS broken"; exit 1; }
}

hkz_banner() {
  cat <<'EOF'

  ╔══════════════════════════════════════════════════╗
  ║                                                  ║
  ║              HkzSCPSLEGG  v1.1.15                ║
  ║                                                  ║
  ║        SCP: Secret Laboratory + EXILED           ║
  ║              Pterodactyl · hakyz                 ║
  ║                                                  ║
  ╚══════════════════════════════════════════════════╝

EOF
  hkz_msg "v${HKZ_EGG_VERSION} | ${HKZ_EGG_AUTHOR}"
}

hkz_update_game() {
  local root="$1" branch="${BETA_TAG:-none}" app="${SRCDS_APPID:-996560}"
  local manifest="$root/steamapps/appmanifest_$app.acf" actual current
  branch="${branch//[[:space:]]/}"
  case "${branch,,}" in
    none|"") branch=public ;;
  esac
  if [[ ! "$branch" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,63}$ || ! "$app" =~ ^[0-9]+$ ]]; then
    hkz_err "Invalid Steam branch or app ID"
    return 1
  fi
  shift
  current=$(awk -F'"' 'tolower($2) == "betakey" {print $4; exit}' "$manifest" 2>/dev/null) || current=""
  current=${current:-public}
  if [[ -f "$manifest" && "$current" != "$branch" ]]; then
    rm -f "$manifest"
  fi
  hkz_step "SteamCMD app_update $app (branch: $branch)"
  "$root/steamcmd/steamcmd.sh" +force_install_dir "$root" +login anonymous +app_update "$app" -beta "$branch" "$@" +quit || return 1
  if [[ ! -s "$manifest" || ! -s "$root/LocalAdmin" || ! -s "$root/SCPSL.x86_64" ]]; then
    hkz_err "Missing manifest or game files"
    return 1
  fi
  actual=$(awk -F'"' 'tolower($2) == "betakey" {print $4; exit}' "$manifest") || return 1
  actual=${actual:-public}
  if [[ "$actual" != "$branch" ]]; then
    hkz_err "Requested $branch, installed $actual"
    return 1
  fi
  hkz_msg "SteamCMD branch: $actual"
}

hkz_steamcmd_install() {
  hkz_step "Installing SteamCMD"
  cd /tmp
  mkdir -p /mnt/server/steamcmd
  rm -f steamcmd.tar.gz

  if ! hkz_curl -o steamcmd.tar.gz https://github.com/hakyzmain/steamcmd/releases/download/v1/steamcmd_linux.tar.gz; then
    hkz_msg "Mirror failed, using Valve CDN"
    hkz_curl -o steamcmd.tar.gz https://steamcdn-a.akamaihd.net/client/installer/steamcmd_linux.tar.gz
  fi
  [ -s steamcmd.tar.gz ] || { hkz_err "steamcmd.tar.gz empty"; exit 1; }

  tar -xzf steamcmd.tar.gz -C /mnt/server/steamcmd
  rm -f steamcmd.tar.gz
  cd /mnt/server/steamcmd
  [ -x ./steamcmd.sh ] || { hkz_err "steamcmd.sh missing"; exit 1; }

  chown -R root:root /mnt/server 2>/dev/null || true
  export HOME=/mnt/server

  hkz_step "SteamCMD self-update"
  ./steamcmd.sh +login anonymous +quit || true
  hkz_update_game /mnt/server validate
}

hkz_check_version() {
  local version="${HKZ_EGG_VERSION:-unknown}" latest
  if ! command -v curl >/dev/null 2>&1; then
    echo "Не удалось проверить версию, остаемся на текущей (попробуйте позже перепроверить версию)!"
    return 0
  fi
  latest=$(curl -fsSL --connect-timeout 3 --max-time 5 https://raw.githubusercontent.com/hakyzmain/HkzSCPSLEGG/main/install.sh 2>/dev/null | sed -n 's/^HKZ_EGG_VERSION="\([^"]*\)".*/\1/p' | head -n1) || latest=""
  if [ -z "$latest" ]; then
    echo "Не удалось проверить версию, остаемся на текущей (попробуйте позже перепроверить версию)!"
    return 0
  fi
  if [ "$latest" = "$version" ] || [ "$(printf '%s\n' "$version" "$latest" | sort -V | tail -n1)" = "$version" ]; then
    echo "Версия v${version} самая новая, делать ничего не нужно."
  else
    echo "Вышла более новая версия яйца! v${latest} (https://github.com/hakyzmain/HkzSCPSLEGG)"
  fi
}

hkz_write_start_sh() {
  hkz_step "Writing start.sh"
  mkdir -p /mnt/server/.egg
  {
    echo '#!/bin/bash'
    echo "HKZ_EGG_VERSION=\"${HKZ_EGG_VERSION}\""
    declare -f hkz_check_version
    echo 'hkz_check_version'
    echo 'chmod +x ./LocalAdmin ./SCPSL.x86_64 || exit 1'
    if [ "${INSTALL_DIBOT:-false}" = "true" ]; then
      echo './.egg/DIBot/DiscordIntegration.Bot > /dev/null &'
    elif [ "${INSTALL_SCPBOT:-false}" = "true" ]; then
      echo './.egg/SCPDBot/scpdiscord &'
    fi
    echo 'exec ./LocalAdmin "${SERVER_PORT}"'
  } >/mnt/server/.egg/start.sh
  chmod +x /mnt/server/.egg/start.sh
}

hkz_install_dibot() {
  [ "${INSTALL_DIBOT:-false}" = "true" ] || { hkz_msg "Discord Integration: skipped"; return 0; }

  hkz_step "Installing Discord Integration"
  mkdir -p /mnt/server/.egg/DIBot
  mkdir -p /mnt/server/.config/EXILED/Plugins

  rm -f /mnt/server/.egg/DIBot/DiscordIntegration.Bot
  if ! hkz_curl -o /mnt/server/.egg/DIBot/DiscordIntegration.Bot \
    https://github.com/ExMod-Team/DiscordIntegration/releases/latest/download/DiscordIntegration.Bot; then
    hkz_err "Discord Integration bot download failed (404/network) — skipped"
    return 0
  fi
  chmod +x /mnt/server/.egg/DIBot/DiscordIntegration.Bot

  rm -f /mnt/server/.config/EXILED/Plugins/DiscordIntegration.dll
  if ! hkz_curl -o /mnt/server/.config/EXILED/Plugins/Plugin.tar.gz \
    https://github.com/ExMod-Team/DiscordIntegration/releases/latest/download/Plugin.tar.gz; then
    hkz_err "Discord Integration plugin download failed — skipped"
    return 0
  fi
  tar -xzf /mnt/server/.config/EXILED/Plugins/Plugin.tar.gz -C /mnt/server/.config/EXILED/Plugins
  rm -f /mnt/server/.config/EXILED/Plugins/Plugin.tar.gz
  hkz_msg "Discord Integration: done"
}

hkz_install_scpbot() {
  [ "${INSTALL_SCPBOT:-false}" = "true" ] || { hkz_msg "SCPDiscord: skipped"; return 0; }

  hkz_step "Installing SCPDiscord"
  local plugdir="/mnt/server/.config/SCP Secret Laboratory/LabAPI/plugins/global"
  local depdir="/mnt/server/.config/SCP Secret Laboratory/LabAPI/dependencies/global"
  mkdir -p /mnt/server/.egg/SCPDBot "${plugdir}" "${depdir}"

  rm -f /mnt/server/.egg/SCPDBot/scpdiscord /mnt/server/.egg/SCPDBot/SCPDiscordBot_Linux
  if ! hkz_curl -o /mnt/server/.egg/SCPDBot/scpdiscord \
    https://github.com/KarlOfDuty/SCPDiscord/releases/latest/download/scpdiscord; then
    hkz_err "SCPDiscord bot download failed (asset renamed to scpdiscord) — skipped"
    return 0
  fi
  chmod +x /mnt/server/.egg/SCPDBot/scpdiscord

  rm -f "${plugdir}/SCPDiscord.dll" "${depdir}/dependencies.zip"
  if ! hkz_curl -o "${depdir}/dependencies.zip" \
    https://github.com/KarlOfDuty/SCPDiscord/releases/latest/download/dependencies.zip; then
    hkz_err "SCPDiscord dependencies download failed — skipped"
    return 0
  fi
  if ! hkz_curl -o "${plugdir}/SCPDiscord.dll" \
    https://github.com/KarlOfDuty/SCPDiscord/releases/latest/download/SCPDiscord.dll; then
    hkz_err "SCPDiscord.dll download failed — skipped"
    return 0
  fi
  unzip -oq "${depdir}/dependencies.zip" -d "${depdir}/"
  rm -f "${depdir}/dependencies.zip"
  hkz_msg "SCPDiscord: done"
}

hkz_install_exiled() {
  [ "${INSTALL_EXILED:-true}" = "true" ] || { hkz_msg "EXILED: skipped"; return 0; }

  hkz_step "Installing EXILED (latest stable)"
  mkdir -p /mnt/server/.config/EXILED/Configs/Plugins
  mkdir -p "/mnt/server/.config/SCP Secret Laboratory/PluginAPI/plugins/global"
  mkdir -p "/mnt/server/.config/SCP Secret Laboratory/LabAPI/plugins/global"

  if ! hkz_curl -o /tmp/Exiled.Installer-Linux \
    https://github.com/ExMod-Team/EXILED/releases/latest/download/Exiled.Installer-Linux; then
    hkz_msg "ExMod-Team failed, trying Exiled-Team"
    hkz_curl -o /tmp/Exiled.Installer-Linux \
      https://github.com/Exiled-Team/EXILED/releases/latest/download/Exiled.Installer-Linux
  fi
  chmod +x /tmp/Exiled.Installer-Linux

  local args="--path /mnt/server --appdata /mnt/server/.config --exiled /mnt/server/.config/EXILED --skip-version-select --exit"

  if [ "${EXILED_PRE:-false}" = "true" ]; then
    hkz_msg "EXILED channel: pre-release"
    /tmp/Exiled.Installer-Linux ${args} --pre-releases

  elif [ "${EXILED_PRE:-false}" = "false" ] || [ -z "${EXILED_PRE:-}" ]; then
    hkz_msg "EXILED channel: stable (latest)"
    /tmp/Exiled.Installer-Linux ${args}

  else
    hkz_msg "EXILED channel: version ${EXILED_PRE}"
    /tmp/Exiled.Installer-Linux ${args} --target-version "${EXILED_PRE}"
  fi

  rm -f /tmp/Exiled.Installer-Linux
  hkz_msg "EXILED: done"
}

hkz_remove_updater() {
  if [ "${REMOVE_UPDATER:-false}" = "true" ]; then
    hkz_step "Removing Exiled.Updater"
    rm -f /mnt/server/.config/EXILED/Plugins/Exiled.Updater.dll
  fi
}

hkz_install_custom_plugin() {
  local url="$1"
  local plugin_json="/tmp/hkz-plugin.json"

  if [ "${GITHUB_TOKEN:-none}" = "none" ]; then
    hkz_curl "$url" -o "${plugin_json}" || return 1
  else
    curl -fsSL --retry 3 -u "${GITHUB_USERNAME:-}:${GITHUB_TOKEN}" "$url" -o "${plugin_json}" || return 1
  fi

  local dl name
  dl=$(jq -r '.assets[0].browser_download_url // empty' "${plugin_json}")
  name=$(jq -r '.assets[0].name // empty' "${plugin_json}")

  if [ -z "$dl" ] || [ "$dl" = "null" ]; then
    hkz_err "Bad plugin URL or GitHub rate limit: $url"
    rm -f "${plugin_json}"
    return 1
  fi

  hkz_msg "Custom plugin: ${name}"
  rm -f "/mnt/server/.config/EXILED/Plugins/${name}"

  if [ "${GITHUB_TOKEN:-none}" = "none" ]; then
    hkz_curl -o "/mnt/server/.config/EXILED/Plugins/${name}" "$dl" || return 1
  else
    local api_url
    api_url=$(jq -r '.assets[0].url' "${plugin_json}" | sed "s|https://|https://${GITHUB_TOKEN}:@|")
    curl -fsSL --retry 3 --header 'Accept: application/octet-stream' "$api_url" \
      -o "/mnt/server/.config/EXILED/Plugins/${name}" || return 1
  fi

  rm -f "${plugin_json}"
}

hkz_install_custom_plugins() {
  [ "${INSTALL_CUSTOM:-false}" = "true" ] || return 0

  hkz_step "Installing custom plugins from .egg/customplugins.txt"
  touch /mnt/server/.egg/customplugins.txt
  mkdir -p /mnt/server/.config/EXILED/Plugins

  grep -v '^[[:space:]]*#' /mnt/server/.egg/customplugins.txt | while IFS= read -r line; do
    [ -n "$line" ] || continue
    hkz_install_custom_plugin "$line" || true
  done
}

hkz_fix_permissions() {
  hkz_step "Fixing file ownership for Pterodactyl (uid 998)"
  chown -R 998:998 /mnt/server
  chmod +x /mnt/server/LocalAdmin /mnt/server/SCPSL.x86_64 2>/dev/null || true
  chmod -R u+rwX,g+rwX /mnt/server/.config 2>/dev/null || true
}

hkz_banner
hkz_check_version
hkz_fix_dns

cd /mnt/server 2>/dev/null || true
hkz_steamcmd_install

cd /mnt/server || { hkz_err "Cannot cd to /mnt/server"; exit 1; }

hkz_write_start_sh
hkz_install_dibot
hkz_install_scpbot
hkz_install_exiled
hkz_remove_updater
hkz_install_custom_plugins
hkz_fix_permissions

hkz_msg "Install complete — ${HKZ_EGG_NAME} by ${HKZ_EGG_AUTHOR}"
