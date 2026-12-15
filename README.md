# CI Watcher

[![Latest release](https://img.shields.io/github/v/release/sjcsoftware/ci-watcher?label=release)](https://github.com/sjcsoftware/ci-watcher/releases/latest)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-2d405e)](#requirements)
[![License: MIT](https://img.shields.io/badge/license-MIT-5fe0b8)](LICENSE)

See your GitHub Actions runs in the macOS menu bar. Each repository and head commit gets one GitHub mark, even if several workflows or events ran against it. Hover for details or click to jump back to GitHub.

<img src="docs/images/hover-card.png" alt="CI Watcher hover card for an active pull request with Build and Lint workflows" width="252">

## Requirements

- macOS 14 Sonoma or later on Apple Silicon or Intel
- [GitHub CLI](https://cli.github.com/) signed in to `github.com`

## Install and sign in

```sh
brew install gh
gh auth login --hostname github.com --web
curl -fsSL https://raw.githubusercontent.com/sjcsoftware/ci-watcher/main/install.sh | bash
export PATH="$HOME/.local/bin:$PATH"
ci-watcher
```

The installer places `CIWatcher.app` in `~/Applications` and links `ci-watcher` in `~/.local/bin`. Add the export to your shell profile if that directory is new to your PATH. Open the app from Finder or run `ci-watcher`. The release bundle is ad-hoc signed.

| Command | Action |
| --- | --- |
| `ci-watcher` | Start the menu bar app |
| `ci-watcher stop` | Quit the installed app |
| `ci-watcher always-on on` | Start CI Watcher now and at every login |
| `ci-watcher always-on off` | Turn off automatic startup and quit the app |
| `ci-watcher always-on status` | Show whether automatic startup is enabled |
| `ci-watcher ignore OWNER/REPO` | Suppress all workflow marks for a repository. `blacklist` is an alias. |
| `ci-watcher allow OWNER/REPO` | Resume watching an ignored repository |
| `ci-watcher update` | Install the latest GitHub release and restart the app if it was running |
| `ci-watcher --version` | Print the installed version |

Always-on runs CI Watcher as a macOS login agent. It stays active after you close Terminal and restarts if it crashes. The login agent uses the GitHub CLI credential stored in your Keychain. Use `ci-watcher stop` to quit for the current session while keeping automatic startup enabled.

CI Watcher watches eligible repositories by default. To silence a fork, run `ci-watcher ignore chaseungjoon/pytorch`. Repository names are case-insensitive. Changes take effect on the next poll and persist across restarts and updates.

## Use the menu bar

| Mark | Meaning |
| --- | --- |
| 🟡 Yellow | At least one workflow run is queued or working |
| 🟢 Mint | All included runs finished. The card shows success, failure, or cancellation. |

Hover to see the repository, time, branch, trigger, and names of the included workflows in a translucent card. The card uses Inter when available and otherwise uses the macOS system font. Left-click to open the group in your browser and dismiss it if finished. Right-click or Control-click to dismiss it in either state. A rerun or a new run on the commit can bring the mark back.

Finished groups disappear five minutes after their last GitHub update, even between polls. The menu bar space disappears when there are no groups to show.

### Browser tabs

CI Watcher looks for a matching tab across Safari, Chrome, Chromium, Brave, Edge, Vivaldi, and Chrome Beta when the running browser exposes compatible scripting commands. On the first relevant click, macOS may ask for Automation access. Manage approvals in **System Settings → Privacy & Security → Automation**. When a matching tab is unavailable or macOS blocks selection, the default browser opens the run or checks page.

### GitHub access

CI Watcher reads the GitHub CLI credential using `gh auth token` and keeps it in memory. It polls eight seconds after each successful active poll and twenty seconds after each successful idle poll. Run lists come from recently pushed repositories and repositories with retained groups. The watcher includes runs attributed to you, including reruns you triggered.

## Build from source

Install Xcode 16 or later or its Command Line Tools, then run:

```sh
git clone https://github.com/sjcsoftware/ci-watcher.git
cd ci-watcher
scripts/test.sh
scripts/build.sh
open dist/CIWatcher.app
```

`scripts/build.sh --universal` packages the Apple Silicon and Intel binaries together. The build produces `dist/CIWatcher.app` and `dist/CIWatcher.zip`. To run from the IDE, open `CIWatcher.xcodeproj` and select the **CIWatcher** scheme.

The tests use fixture responses and a test clock. Poll errors can be viewed in Console by filtering for the `com.sjcsoftware.ci-watcher` subsystem.

The first release was built as a universal bundle and launched on Apple Silicon. An AppKit smoke test used sample runs to exercise the native strip, hover card, local timer, and right-click dismissal. Safari and Chrome scripts compiled against the installed dictionaries. Browser permission and live tab selection, physical multi-display hover, and an Xcode IDE build remain unverified.

## License

[MIT](LICENSE). The Invertocat is a GitHub mark.
