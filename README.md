# AirControl

Control your Mac's cursor with hand gestures through the built-in webcam. No extra hardware.

Everything runs on your Mac. Camera frames are processed by Apple Vision in memory and are never saved
or uploaded. There are no accounts and no analytics.

## Gestures

- **Move** your hand (or just your index finger) to steer the pointer.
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
- Camera permission (to see your hand) and Accessibility permission (to move the pointer and click)

## Build from source

```bash
swift test                 # run the tests
./scripts/build-app.sh     # builds build/AirControl.app (development signing)
open build/AirControl.app
```

`./scripts/release.sh` builds a signed, notarized release; see the comments at the top of the script.

## License

MIT. See [LICENSE](LICENSE).
