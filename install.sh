#!/bin/bash
set -euo pipefail

app_dir="${CI_WATCHER_APP_DIR:-$HOME/Applications}"
bin_dir="${CI_WATCHER_BIN_DIR:-$HOME/.local/bin}"
app="$app_dir/CIWatcher.app"
tool="$bin_dir/ci-watcher"
bundle_id=com.sjcsoftware.ci-watcher
asset_url=https://github.com/sjcsoftware/ci-watcher/releases/latest/download/CIWatcher.zip

plist() {
    /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null
}

app_pids() {
    local pid process
    while IFS= read -r pid; do
        process="$(ps -p "$pid" -o comm= 2>/dev/null || true)"
        if [[ "$process" == "$app/Contents/MacOS/CIWatcher" ]]; then printf '%s\n' "$pid"; fi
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

install_latest() (
    mkdir -p "$app_dir" "$bin_dir"
    lock="$app_dir/.ci-watcher-install-lock"
    stage=""
    if ! mkdir "$lock" 2>/dev/null; then
        printf 'Another CI Watcher installation is already in progress (%s).\n' "$lock" >&2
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
        rmdir "$lock"
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if [[ -e "$app" && "$(plist "$app" CFBundleIdentifier || true)" != "$bundle_id" ]]; then
        printf 'Another app already exists at %s\n' "$app" >&2
        exit 1
    fi
    if [[ -e "$tool" || -L "$tool" ]] && [[ "$(readlink "$tool" || true)" != "$app/Contents/Resources/ci-watcher" ]]; then
        printf 'Another command already exists at %s\n' "$tool" >&2
        exit 1
    fi

    restart=no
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
    if [[ "$version" != "$current" || ! -x "$app/Contents/MacOS/CIWatcher" ]]; then
        if [[ -n "$(app_pids)" ]]; then
            restart=yes
            stop_app
        fi
        if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
        mv "$candidate" "$app"
        printf 'Installed CI Watcher %s at %s\n' "$version" "$app"
        if [[ "$restart" == yes ]]; then open "$app"; fi
    else
        printf 'CI Watcher %s is up to date.\n' "$version"
    fi
    ln -sfn "$app/Contents/Resources/ci-watcher" "$tool"
)

case "${1:-}" in
    install|update) install_latest ;;
    stop) stop_app ;;
    --version) plist "$app" CFBundleShortVersionString ;;
    start) open "$app" ;;
    "")
        if [[ "$(basename "$0")" == ci-watcher ]]; then open "$app"; else install_latest; fi
        ;;
    *) printf 'Usage: ci-watcher [start|stop|update|--version]\n' >&2; exit 2 ;;
esac
