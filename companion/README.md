# writewake menu bar companion

An optional native app that answers the same questions as the `writewake` command, from the menu bar.

- **The panel** shows SSD health, today against your usual day, the last week, who wrote most and recent busy periods.
- **The window** explains any day, busy period, app or period you choose: when, who, evidence, similar periods, what stays unexplained and what to do.
- **Settings** choose the menu bar text, opening at login, optional notifications, and starting or stopping the Homebrew watcher.

It reads the history that `writewake watch` records. It collects nothing, runs no background service and makes no network requests. Without the watcher it has nothing new to show. Removing it changes nothing for the command.

## Look

The colours, light headings with leaning key words and `///` labels follow [writewake.com](https://writewake.com). Everything is drawn in SwiftUI: the water is a still `MeshGradient` in `Sea.swift`, and the type is the system's. The site's theme and fonts have licences that do not allow sharing them here, so do not copy files from it. The site is light only. The dark colours are the app's own.

## Build

On an Apple silicon Mac with macOS 15 or later and Xcode (tested with 27.3). The Command Line Tools alone cannot build it, because they lack SwiftUI's macros:

```sh
bash tools/build-companion.sh 0.2.1
```

The script prints the path of `writewake.app`. Move it to Applications and open it. The window appears the first time, and the wave icon stays in the menu bar. When the menu bar is full, macOS hides icons. Open the app again from Applications to get the window. The build is signed for your Mac only. Sharing it needs a Developer ID and notarization.

To remove it, turn off **Open at login** in Settings, quit the app and move it to the Trash.

## Develop

```sh
swift test --package-path companion
WRITEWAKE_DEMO=/tmp/writewake-demo swift test --filter demoHistory    # made-up history
WRITEWAKE_STATE=/tmp/writewake-demo swift run --package-path companion WritewakeMenu
```

With `WRITEWAKE_STATE` set, the app never touches the installed watcher. Conclusions belong in `WritewakeCore`, so the app and the command always agree. Views only present them.
