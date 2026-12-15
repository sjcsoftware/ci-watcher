#!/bin/bash
set -euo pipefail

app_dir="${CI_WATCHER_APP_DIR:-$HOME/Applications}"
bin_dir="${CI_WATCHER_BIN_DIR:-$HOME/.local/bin}"
app="$app_dir/CIWatcher.app"
executable="$app/Contents/MacOS/CIWatcher"
tool="$bin_dir/ci-watcher"
bundle_id=com.sjcsoftware.ci-watcher
asset_url=https://github.com/sjcsoftware/ci-watcher/releases/latest/download/CIWatcher.zip
startup_label="$bundle_id.startup"
startup_dir="$HOME/Library/LaunchAgents"
startup_plist="$startup_dir/$startup_label.plist"
startup_domain="gui/$(id -u)"
startup_job="$startup_domain/$startup_label"

plist() {
    /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null
}

app_pids() {
    local pid process
    while IFS= read -r pid; do
        process="$(ps -p "$pid" -o comm= 2>/dev/null || true)"
        if [[ "$process" == "$executable" ]]; then printf '%s\n' "$pid"; fi
    done < <(pgrep -x CIWatcher || true)
}

stop_app() {
    local pid attempt
    while IFS= read -r pid; do
        kill "$pid" 2>/dev/null || true
        for ((attempt = 0; attempt < 30; attempt++)); do
            if ! kill -0 "$pid" 2>/dev/null; then break; fi
            sleep 0.1
        done
        if kill -0 "$pid" 2>/dev/null; then
            printf 'CI Watcher did not quit. Try again after it closes.\n' >&2
            return 1
        fi
    done < <(app_pids)
}

startup_configured() {
    [[ -f "$startup_plist" ]] &&
        [[ "$(plutil -extract ProgramArguments.5 raw "$startup_plist" 2>/dev/null || true)" == "$executable" ]]
}

startup_loaded() {
    launchctl print "$startup_job" >/dev/null 2>&1
}

startup_running() {
    launchctl print "$startup_job" 2>/dev/null | awk '$1 == "pid" && $2 == "=" { running = 1 } END { exit !running }'
}

start_app() {
    if [[ -n "$(app_pids)" ]]; then return; fi
    if startup_configured; then
        if startup_loaded; then
            launchctl kickstart "$startup_job"
        else
            launchctl bootstrap "$startup_domain" "$startup_plist"
        fi
    else
        open "$app"
    fi
}

with_app_lock() (
    mkdir -p "$app_dir"
    lock="$app_dir/.ci-watcher-install-lock"
    stage=""
    restart=no
    new_startup=no
    if ! mkdir "$lock" 2>/dev/null; then
        printf 'Another CI Watcher setup command is in progress (%s).\n' "$lock" >&2
        exit 1
    fi
    cleanup() {
        if [[ -n "$stage" ]]; then
            if [[ -e "$stage/previous.app" && ! -e "$app" ]] && ! mv "$stage/previous.app" "$app"; then
                printf 'Previous app preserved at %s\n' "$stage/previous.app" >&2
            else
                rm -rf "$stage"
            fi
        fi
        if [[ "$new_startup" == yes && -e "$startup_plist" ]]; then rm "$startup_plist"; fi
        if [[ "$restart" == yes && -x "$executable" ]]; then start_app || true; fi
        rmdir "$lock"
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    "$@"
)

install_latest() {
    mkdir -p "$bin_dir"
    if [[ -e "$app" && "$(plist "$app" CFBundleIdentifier || true)" != "$bundle_id" ]]; then
        printf 'Another app already exists at %s\n' "$app" >&2
        exit 1
    fi
    if [[ -e "$tool" || -L "$tool" ]] && [[ "$(readlink "$tool" || true)" != "$app/Contents/Resources/ci-watcher" ]]; then
        printf 'Another command already exists at %s\n' "$tool" >&2
        exit 1
    fi

    stage="$(mktemp -d "$app_dir/.ci-watcher.XXXXXX")"
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --max-time 180 --retry 2 "$asset_url" -o "$stage/CIWatcher.zip"
    ditto -x -k "$stage/CIWatcher.zip" "$stage"
    candidate="$stage/CIWatcher.app"
    version="$(plist "$candidate" CFBundleShortVersionString)"
    if [[ "$(plist "$candidate" CFBundleIdentifier)" != "$bundle_id" || ! -x "$candidate/Contents/Resources/ci-watcher" ]]; then
        printf 'The release did not contain a valid CI Watcher bundle.\n' >&2
        exit 1
    fi
    codesign --verify --strict --all-architectures "$candidate"
    current="$(plist "$app" CFBundleShortVersionString || true)"
    if [[ "$version" != "$current" || ! -x "$executable" ]]; then
        if [[ -n "$(app_pids)" ]]; then
            restart=yes
            if startup_configured && startup_loaded; then launchctl bootout "$startup_job"; fi
            stop_app
        fi
        if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
        mv "$candidate" "$app"
        printf 'Installed CI Watcher %s at %s\n' "$version" "$app"
        if [[ "$restart" == yes ]]; then
            start_app
            restart=no
        fi
    else
        printf 'CI Watcher %s is up to date.\n' "$version"
    fi
    ln -sfn "$app/Contents/Resources/ci-watcher" "$tool"
}

set_always_on() {
    if [[ -e "$startup_plist" ]] && ! startup_configured; then
        printf 'The startup setting belongs to a different CI Watcher installation at %s.\n' "$startup_plist" >&2
        return 1
    fi
    if [[ "$1" == off ]]; then
        if startup_configured; then
            if startup_loaded; then launchctl bootout "$startup_job"; fi
            rm "$startup_plist"
        fi
        stop_app
        printf 'Always-on is off.\n'
        return
    fi

    if [[ ! -x "$executable" ]]; then
        printf 'Install CI Watcher before enabling always-on.\n' >&2
        return 1
    fi
    if startup_running && startup_configured; then
        printf 'Always-on is on.\n'
        return
    fi
    launchctl enable "$startup_job"
    if ! startup_configured; then
        mkdir -p "$startup_dir"
        stage="$(mktemp -d "$app_dir/.ci-watcher.XXXXXX")"
        local candidate="$stage/$startup_label.plist"
        plutil -create xml1 "$candidate"
        plutil -insert Label -string "$startup_label" "$candidate"
        plutil -insert ProgramArguments -json '["/usr/bin/env","-u","GH_TOKEN","-u","GITHUB_TOKEN"]' "$candidate"
        plutil -insert ProgramArguments.5 -string "$executable" "$candidate"
        plutil -insert LimitLoadToSessionType -string Aqua "$candidate"
        plutil -insert RunAtLoad -bool true "$candidate"
        plutil -insert KeepAlive -json '{"Crashed":true}' "$candidate"
        if [[ -n "$(app_pids)" ]]; then restart=yes; fi
        mv "$candidate" "$startup_plist"
        new_startup=yes
    fi
    stop_app
    start_app
    new_startup=no
    restart=no
    printf 'Always-on is on. CI Watcher starts at login.\n'
}

case "${1:-}" in
    install|update) with_app_lock install_latest ;;
    stop) stop_app ;;
    --version) plist "$app" CFBundleShortVersionString ;;
    start) start_app ;;
    ignore|blacklist|allow)
        if [[ ! -x "$executable" ]]; then
            printf 'Install CI Watcher before changing ignored repositories.\n' >&2
            exit 1
        fi
        exec "$executable" "$@"
        ;;
    always-on)
        case "${2:-status}" in
            on|off) with_app_lock set_always_on "$2" ;;
            status)
                if startup_configured; then printf 'Always-on is on.\n'; else printf 'Always-on is off.\n'; fi ;;
            *) printf 'Usage: ci-watcher always-on [on|off|status]\n' >&2; exit 2 ;;
        esac
        ;;
    "")
        if [[ "$(basename "$0")" == ci-watcher ]]; then start_app; else with_app_lock install_latest; fi
        ;;
    *) printf 'Usage: ci-watcher [start|stop|update|always-on [on|off|status]|ignore OWNER/REPO|blacklist OWNER/REPO|allow OWNER/REPO|--version]\n' >&2; exit 2 ;;
esac
