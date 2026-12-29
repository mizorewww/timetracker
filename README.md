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

- **Timers**: starting another ends the previous one; press and hold to run timers alongside each other. Restart a task within a minute of stopping it and the last record continues. Forgot to start one? Add the time later.
- **Tasks**: sort them into categories and nest them. Each can have a checklist, notes, an estimate, a due date and a quantity goal, and can repeat every day.
- **Focus**: a Pomodoro timer with your own focus length, breaks and number of rounds.
- **Analytics**: time, focus rounds and heatmaps by day, week or month. When timers overlap, Gross Time adds them all up and Wall Time counts each minute once.
- **Forecast**: estimates how much longer a task will take, from its estimate or its checklist progress.
- **Inbox**: write it down now, sort it out later.
- **System integration**: widgets, Live Activities and the Dynamic Island, an Apple Watch app, and Shortcuts.
- **Export**: all your records as JSON.

## Installation

### Nightly build

Every push to `main` replaces the [nightly release](https://github.com/mizorewww/timetracker/releases/tag/nightly).

- **Mac**: download [Timetracker.dmg](https://github.com/mizorewww/timetracker/releases/download/nightly/Timetracker.dmg), and drag the app to Applications. It is signed and notarized, and syncs with iCloud.
- **iPhone and iPad**: download [Timetracker.ipa](https://github.com/mizorewww/timetracker/releases/download/nightly/Timetracker.ipa) and sign it with your own Apple account, for example with AltStore or Sideloadly. It is not signed and has no iCloud sync.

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

On the Mac, the `tt` command reads and edits the whole Time Tracker database. Turn on **Settings → Advanced → Command Line Access** (off by default) and run the install command shown there.

```sh
tt list
tt add Abstract --parent "Work / Paper" --estimate 90m --due 2026-12-31
tt start Abstract
tt history --from 2026-12-28 --to 2026-12-29
tt undo
tt help                    # every command
```

AI agents are better off writing JavaScript with `tt js`. Every business table is exposed as plain arrays in `db` (with deleted rows in `trash`), alongside views like `tasks`, `history()`, and `quickStart`. Everything a script changes—including stopping and starting timers—is saved in a single transaction, or not at all. `tt skill` prints the instructions for agents; to install it as a skill:

```sh
mkdir -p ~/.claude/skills/tt && tt skill > ~/.claude/skills/tt/SKILL.md
```

[`skills/day-planner`](skills/day-planner/SKILL.md) is a skill built on `tt`: it writes today's page in the morning, compares plan and record and sorts the inbox in the evening, and looks for recurring problems every week. To install it:

```sh
ln -s "$PWD/skills/day-planner" ~/.claude/skills/day-planner
```

`--dry-run` checks everything and shows what would change without writing, `--read-only` refuses any modification, and `tt undo` reverts the last write made by `tt`. The app does the work, and opens in the background if it is not running.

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
| `make nightly` | Build the nightly IPA and DMG |
| `make testflight` | Upload the iOS app to TestFlight |

`make help` lists every command. To run only some of the tests: `make test TEST_ONLY=timetrackerTests/<TestClass>`.

The main app is written in UIKit, and the Mac version is Mac Catalyst. Widgets, Live Activities and the Watch app use SwiftUI. Data is stored with SwiftData. Rules for coding agents are in [AGENTS.md](AGENTS.md).

## Support and contributing

This is a personal project with one maintainer. If you find a problem, open an [issue](https://github.com/mizorewww/timetracker/issues).

## Acknowledgments

- [SnapKit](https://github.com/SnapKit/SnapKit)
- [FlowDown](https://github.com/Lakr233/FlowDown), the design reference for the interface and animations

## License

[MIT](LICENSE)
