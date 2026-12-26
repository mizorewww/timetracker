<p align="center">
  <img src="DesignAssets/AppIcon.svg" width="96" alt="">
</p>

# Timetracker

A time tracker for iPhone, iPad, Mac and Apple Watch. Time your tasks, then see where the hours went.

Your data stays on your devices and can sync through your own iCloud. There is no account and no server. The app is available in English, Simplified Chinese and Traditional Chinese.

![The Today page on the Mac](DesignAssets/Screenshots/mac-today.png)

<p align="center">
  <img src="DesignAssets/Screenshots/iphone-today.png" width="24%" alt="Today on the iPhone">
  <img src="DesignAssets/Screenshots/iphone-tasks.png" width="24%" alt="Tasks on the iPhone">
  <img src="DesignAssets/Screenshots/iphone-focus.png" width="24%" alt="Focus on the iPhone">
  <img src="DesignAssets/Screenshots/iphone-analytics.png" width="24%" alt="Analytics on the iPhone">
</p>

The screenshots show demo data.

## Features

- **Timers**: run several at once. Restart a task within a minute of stopping it and the last record continues. Forgot to start one? Add the time later.
- **Tasks**: sort them into categories and nest them. Each can have a checklist, notes, an estimate, a due date and a quantity goal, and can repeat every day.
- **Focus**: a Pomodoro timer with your own focus length, breaks and number of rounds.
- **Analytics**: time, focus rounds and heatmaps by day, week or month. When timers overlap, Gross Time adds them all up and Wall Time counts each minute once.
- **Forecast**: estimates how much longer a task will take, from its estimate or its checklist progress.
- **Inbox**: write it down now, sort it out later.
- **AI Assistant** (optional): suggests where an inbox item belongs, or turns a sentence into a task plan. Nothing in a plan is saved until you confirm it. You bring your own OpenAI-compatible endpoint and API key; the key is stored only in the Keychain of that device.
- **System integration**: widgets, Live Activities and the Dynamic Island, an Apple Watch app, and Shortcuts.
- **Export**: all your records as JSON.

## Installation

### Nightly build

Every push to `main` replaces the [nightly release](https://github.com/mizorewww/timetracker/releases/tag/nightly). It is not signed with a developer certificate and has no iCloud sync.

- **Mac**: download [Timetracker.dmg](https://github.com/mizorewww/timetracker/releases/download/nightly/Timetracker.dmg), drag the app to Applications and open it once. macOS blocks it; allow it in System Settings → Privacy & Security. It is a separate app with its own data and settings, and it cannot store an API key, so the AI Assistant does not work in it.
- **iPhone and iPad**: download [Timetracker.ipa](https://github.com/mizorewww/timetracker/releases/download/nightly/Timetracker.ipa) and sign it with your own Apple account, for example with AltStore or Sideloadly.

### Build it yourself

You need:

- Xcode with the iOS 26.2 and watchOS 26.2 SDKs or later
- iOS / iPadOS 26.2, macOS 26.2 or watchOS 26.2, or later
- An Apple developer account (iCloud, App Groups and push notifications need signing)

```sh
git clone https://github.com/mizorewww/timetracker.git
cd timetracker
open timetracker.xcodeproj
```

In Xcode, choose the `timetracker` scheme and a destination, then run. Swift Package Manager downloads the dependencies.

The team, bundle IDs, App Group and iCloud container in the project belong to the maintainer. To build with another account, replace them with your own, including the identifiers in the `*.entitlements` files, `AppCloudSync.swift` and `WidgetSnapshotStore.swift`.

The maintainer can install to every connected iPhone and iPad and to this Mac with one command:

```sh
make build-install-all
```

## Usage

1. Create a task on the **Tasks** page.
2. Press ▶ next to it to start the timer, and press again to stop. Widgets, the Watch app and Shortcuts can do the same.
3. See the day's timeline in **Today**, and longer periods in **Analytics**.

To look around with data already in place, add this launch argument to a Debug build (Scheme → Run → Arguments):

```
-TimeTrackerAutomaticDemoDataModeOverride replaceOnLaunch
```

Demo data lives in a separate file. It never touches your real records and never syncs.

Shortcuts offers these actions: Start Timer, Stop Timer, Stop All Timers, Get Running Timers, Add Inbox Item and Open Time Tracker.

### Command line

On the Mac, the `tt` command works with your tasks and timers. Turn on **Settings → Advanced → Command Line Access** (off by default) and run the install command shown there.

```sh
tt list
tt add Abstract --parent "Work / Paper" --estimate 90m --due 2026-12-31
tt start Abstract
tt help                    # every command
```

AI agents are better off writing JavaScript. Tasks are plain objects, and what a script changes is saved together or, if anything fails, not at all. `tt js --help` lists the fields.

```sh
tt js 'for (const t of task("Work / Paper").children) t.estimatedMinutes ??= 60'
```

`--dry-run` only shows what would change. The app does the work, and opens in the background if it is not running. The command cannot delete tasks or change past records.

iCloud sync is on by default. You can turn it off in **Settings → Data & Sync**; the change takes effect at the next launch.

## Development

```sh
brew install swiftformat
make install-hooks   # once after cloning: checks translations and formatting before each commit
```

| Command | What it does |
| --- | --- |
| `make test` | Unit tests, on the Mac |
| `make test-ui-ios` | UI tests, on a temporary simulator |
| `make test-ui-macos` | UI tests on the Mac; they take over the mouse and keyboard |
| `make build-ios` / `make build-macos` | Build |
| `make format` | Format the code |
| `make localization-check` | Check that all three languages are complete |
| `make export-artifacts` | Export a signed IPA and Mac app |
| `make nightly` | Build the unsigned nightly IPA and DMG |

`make help` lists every command. To run only some of the tests: `make test TEST_ONLY=timetrackerTests/<TestClass>`.

The main app is written in UIKit, and the Mac version is Mac Catalyst. Widgets, Live Activities and the Watch app use SwiftUI. Data is stored with SwiftData. Rules for coding agents are in [AGENTS.md](AGENTS.md).

## Support and contributing

This is a personal project with one maintainer. If you find a problem, open an [issue](https://github.com/mizorewww/timetracker/issues).

## Acknowledgments

- [SnapKit](https://github.com/SnapKit/SnapKit), [MarkdownView](https://github.com/Lakr233/MarkdownView) and [OpenAI](https://github.com/MacPaw/OpenAI)
- [FlowDown](https://github.com/Lakr233/FlowDown), the design reference for the interface and animations

## License

[MIT](LICENSE)
