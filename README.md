<p align="center">
  <img src="docs/icon.png" alt="Display Warmth app icon" width="128">
</p>

<p align="center">
  <img src="docs/banner.jpg" alt="Display Warmth: brightness and warmth for your external monitor, from the menu bar" width="100%">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-13%2B-black?logo=apple" alt="macOS 13 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-required-555" alt="Apple silicon required">
  <img src="https://img.shields.io/badge/Swift-AppKit-F05138?logo=swift&logoColor=white" alt="Swift and AppKit">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#how-to-use-it">How to use it</a> ·
  <a href="#questions">Questions</a> ·
  <a href="#how-it-works">How it works</a>
</p>

Your Mac's brightness keys often do nothing on an external monitor, and the monitor's own menu is slow to use. **Display Warmth** puts brightness and color temperature for every monitor in one small menu.

## What it does

<table>
<tr>
<td width="50%" valign="top">

**☀️ Brightness**<br>
A slider for your Mac's screen and one for each external monitor.

**🌅 Warmth**<br>
Make a monitor warmer for the evening or neutral for design work, from 4000K to 6500K.

**⌨️ Brightness keys**<br>
Use the keys you already have. They change the external monitor your pointer is on.

**🖥️ Separate settings**<br>
Each external monitor has its own brightness and warmth.

**🔒 Private**<br>
No account, no tracking, no internet connection.

</td>
<td width="50%" align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/menu-dark.png">
  <img src="docs/menu-light.png" alt="The Display Warmth menu with brightness and warmth sliders" width="320">
</picture>
</td>
</tr>
</table>

## Install

You need a Mac with Apple silicon (M1 or newer) and macOS 13 or later.

### Option 1: Download the app

<p>
  <a href="https://github.com/mynameyoyoo/display-warmth/releases/latest/download/Display-Warmth.zip"><img src="https://img.shields.io/badge/Download-Display%20Warmth%20for%20Mac-E8713C?style=for-the-badge&logo=apple&logoColor=white" alt="Download Display Warmth for Mac"></a>
</p>

1. Download the file and double-click it to unzip it.
2. Drag **Display Warmth** to your **Applications** folder.
3. Open it. macOS blocks it the first time, so close the message.
4. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to Display Warmth.

You only need to allow it once for each version you download. Then look for the thermometer icon in your menu bar.

> [!NOTE]
> macOS shows this warning because the app is not notarized by Apple, which needs a paid developer account. If you prefer not to allow it, build the app yourself with option 2.

### Option 2: Build it yourself

This needs Apple's command line tools. If you do not have them, run this first:

```bash
xcode-select --install
```

Download the code:

```bash
git clone https://github.com/mynameyoyoo/display-warmth.git
```

Build, install and start the app:

```bash
cd display-warmth && ./build.sh --install
```

This installs the app in the `Applications` folder inside your home folder.

> [!TIP]
> Turn on **Open at Login** in the menu to start the app automatically.

## How to use it

| To do this | Do this |
|---|---|
| Change brightness | Drag the brightness slider under the monitor's name |
| Change warmth | Drag the warmth slider, or pick a preset |
| Go back to the monitor's own colors | Choose **Original (monitor default)** |
| Use the brightness keys | Turn on **Use Brightness Keys on External Monitor** (see below) |

### Turn on the brightness keys

1. Click the thermometer icon and choose **Use Brightness Keys on External Monitor**.
2. When macOS asks, allow **Display Warmth** in **System Settings → Privacy & Security → Accessibility**.
3. Move your pointer to the external monitor and press the brightness keys.

When the pointer is on your Mac's own screen, the keys work as usual.

### Warmth presets

| Preset | Good for |
|---|---|
| 6500K | Design and color checks |
| 6000K | All-day work |
| 5500K | Long sessions |
| 5000K | Late afternoon |
| 4500K | Evening and low light |

## Questions

<details>
<summary><b>What does "Software" next to the percentage mean?</b></summary>

Some monitors do not accept brightness commands from a Mac. For those, the app makes the picture darker instead of the backlight. This works while the app is running.
</details>

<details>
<summary><b>The brightness slider does nothing on my monitor</b></summary>

Turn on **Use Software Dimming** for that monitor. If you use another brightness app, such as MonitorControl, quit it first, because the two can conflict.
</details>

<details>
<summary><b>The brightness keys stopped working after an update</b></summary>

The app has no Apple developer signature, so macOS can ask for permission again after each new version. Turn Display Warmth off and on again under **Accessibility**.
</details>

<details>
<summary><b>How do I uninstall it?</b></summary>

1. Choose **Original (monitor default)** for each monitor.
2. Turn off **Open at Login**, then quit the app from its menu.
3. Delete `Display Warmth.app` from your Applications folder. If you built it yourself, it is in the `Applications` folder inside your home folder.
4. Optional: delete the `… - Work …K` files in `~/Library/ColorSync/Profiles`.
</details>

## How it works

- **Warmth:** the app reads the monitor's factory color profile, builds a new ICC profile with the white point you chose, and applies it through ColorSync.
- **Hardware brightness:** the app sends DDC/CI commands over the display cable, which changes the real backlight.
- **Software dimming:** the app scales the display's gamma table on top of the warmth profile, so warmth stays the same while you dim.

| File | Contents |
|---|---|
| [`main.swift`](main.swift) | Color math, ICC profiles, display list, menu |
| [`Brightness.swift`](Brightness.swift) | DDC/CI, software dimming, built-in display, brightness keys |
| [`MenuViews.swift`](MenuViews.swift) | Menu sliders |
| [`icon/`](icon) | App icon and the script that draws it |
| [`build.sh`](build.sh) | Build and install script |

To build without installing, run `./build.sh`. The app is saved in `build/`.

## Known limits

- Hardware brightness has not been confirmed on a real monitor yet. Software dimming has. If you try it, please [open an issue](https://github.com/mynameyoyoo/display-warmth/issues) with your monitor model.
- The app is used on macOS 27. Older versions are not tested.
- It uses private macOS interfaces for brightness, so a macOS update can break them.

## License

[MIT](LICENSE)
