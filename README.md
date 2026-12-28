# Display Warmth

A small macOS menu bar app that controls the brightness and warmth (color temperature) of external monitors, plus the brightness of the built-in display.

## Features

- **Brightness** slider for the built-in display and for each external monitor
- **Warmth** slider (4000K to 6500K) and presets for each external monitor
- **Brightness keys** control the external monitor under the pointer (optional)
- Settings are kept per monitor, and the app can open at login

## Requirements

- A Mac with Apple silicon, macOS 13 or later
- Xcode Command Line Tools (`xcode-select --install`)

Developed and used on macOS 27. Earlier versions are not tested.

## Install

```bash
./build.sh --install
```

This builds the app, copies it to `~/Applications` (replacing an existing copy) and starts it. Run `./build.sh` without the option to only build it into `build/`.

## Brightness keys

Turn on **Use Brightness Keys on External Monitor** in the menu, then allow Display Warmth in System Settings → Privacy & Security → Accessibility.

The app is signed locally (ad hoc), so macOS may ask for this permission again after each rebuild.

## How it works

- **Warmth:** reads the monitor's factory color profile, builds a new ICC profile with the chosen white point, and applies it through ColorSync. The profiles are saved in `~/Library/ColorSync/Profiles`.
- **Hardware brightness:** sends DDC/CI commands over the display cable, which changes the real backlight.
- **Software dimming:** scales the display's gamma table on top of the warmth profile. It is used when a monitor does not answer DDC/CI, or when **Use Software Dimming** is on.

## Limitations

- Hardware brightness has not been tested on a real monitor yet. Software dimming has.
- Software dimming makes the picture darker, not the backlight, and it stops when the app quits.
- The app uses private macOS interfaces for DDC/CI and built-in brightness, so a macOS update can break them.

## Files

| File | Contents |
|---|---|
| `main.swift` | Color math, ICC profiles, display list, menu |
| `Brightness.swift` | DDC/CI, software dimming, built-in display, brightness keys |
| `MenuViews.swift` | Menu sliders |
| `build.sh` | Build and install script |

## License

[MIT](LICENSE)
