# AirControl

[![GitHub stars](https://img.shields.io/github/stars/Jishan97/aircontrol?style=flat&logo=github)](https://github.com/Jishan97/aircontrol/stargazers)
[![Latest release](https://img.shields.io/github/v/release/Jishan97/aircontrol?label=release)](https://github.com/Jishan97/aircontrol/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
![macOS 26+, Apple Silicon](https://img.shields.io/badge/macOS-26%2B%20%C2%B7%20Apple%20Silicon-black?logo=apple)

[Website](https://aircontrol.tinychaos.lol) · [Download](https://github.com/Jishan97/aircontrol/releases/latest) · [Privacy](https://aircontrol.tinychaos.lol/privacy/)

Control your Mac's cursor with hand gestures through the built-in webcam. No extra hardware.

> **AirControl is in beta.** Expect a few bugs. Found one? [Open an issue](https://github.com/Jishan97/aircontrol/issues) or send a pull request.

Hand tracking runs entirely on your Mac. Camera frames are processed by Apple Vision in memory and are
never saved or uploaded. There are no accounts and no analytics. The only network request is an update
check, which asks your permission first and can be turned off in Settings.

## Gestures

- **Move** your open hand to steer the pointer.
- **Dip your index finger** to click. Dip twice for a double-click.
- **Pinch thumb and index and hold** to open the shortcut wheel (Mission Control, Dictate, Spaces, switch app, show desktop, back, app windows).
- **Two fingers up** to scroll.
- **Make a fist** to pause. **Hold a fist** to lock or unlock hand control.
- **⌃⌥Esc** stops hand control at any time.

It pauses while you type, steps aside when you use your real mouse or trackpad, zooms in on your hand
when you stand back, warns you in low light, and works across multiple displays.

## Requirements

- Apple Silicon Mac (M1 or newer)
- macOS 26 or later
- Camera permission (to see your hand) and Accessibility permission (to move the pointer and click).
  macOS may also ask for Input Monitoring, which AirControl uses only to notice when you pick up your
  real mouse or trackpad.

## Build from source

```bash
swift test                 # run the tests
./scripts/build-app.sh     # builds build/AirControl.app (development signing)
open build/AirControl.app
```

`./scripts/release.sh` builds a signed, notarized release; see the comments at the top of the script.

## Contributing

Issues and pull requests are welcome. If you find a bug, [open an issue](https://github.com/Jishan97/aircontrol/issues) and say which Mac and macOS version you have. Please report security problems privately through [GitHub's private vulnerability reporting](https://github.com/Jishan97/aircontrol/security/advisories/new), not in a public issue.

## License

MIT. See [LICENSE](LICENSE).
