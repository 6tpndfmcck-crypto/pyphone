# PyPhone

A native Python workspace for iPhone featuring **CPython 3.15**, **NumPy**, **Pygame**, native UI controls, package installation, and an embedded terminal.

**Requires iOS 16 or later.** Local Python execution works offline.

## Screenshots

| Editor | Console | Terminal |
| :---: | :---: | :---: |
| ![PyPhone code editor with hello.py open](docs/screenshots/editor.png) | ![Console showing the result of hello.py](docs/screenshots/console.png) | ![Terminal running an echo command](docs/screenshots/terminal.png) |

| Files | Python packages | Settings |
| :---: | :---: | :---: |
| ![Workspace showing saved scripts and examples](docs/screenshots/files.png) | ![Package manager showing PyPI installation and bundled packages](docs/screenshots/packages.png) | ![Appearance, Python runtime, and version settings](docs/screenshots/settings.png) |

## Features

- **Code Editor** — High-contrast Python syntax colors in dark mode and a separate light palette, line numbers, autocomplete suggestions, find and replace, automatic indentation, undo/redo, and autosave.
- **Console** — Interactive input, ANSI colors (including errors out of the box), native UI controls, images, and animations.
- **Files** — Create, import, rename, duplicate, export, and organize Python scripts.
- **Terminal** — Embedded shell with filesystem commands, Python execution, and an interactive interpreter.
- **Pygame** — Native SDL2-powered games with touchscreen input, graphics, fonts, and audio.
- **Packages** — Install compatible pure-Python packages from PyPI or wheel files.
- **Appearance** — Dark, light, and system themes with adjustable text size.

## Installation

Download the unsigned `PyPhone.ipa` from [GitHub Releases](https://github.com/6tpndfmcck-crypto/pyphone/releases/latest). To try an unreleased build from GitHub Actions:

1. Open [GitHub Actions](https://github.com/6tpndfmcck-crypto/pyphone/actions/workflows/build.yml).
2. Select a successful **PyPhone iOS Build**.
3. Download the `pyphone` artifact.
4. Extract the archive and `PyPhone_ipa.zip` to obtain `PyPhone.ipa`.
5. Install using SideStore, LiveContainer, or another compatible setup.

GitHub Actions artifacts expire after 14 days.

**Back up your scripts and assets before reinstalling.**

## Getting Started

Open PyPhone, wait for Python to initialize, and run:

```python
name = input("What's your name? ")
print(f"Hello, {name}!")
```

Scripts automatically save and run inside the app's persistent Python interpreter.

### Native UI

```python
import ui

name = ui.entry("Your name")
label = ui.label("Hello!")

def greet():
    label.set(f"Hello, {name.get()}!")

ui.button("Greet", greet)
```

### Pygame

```python
import pygame

pygame.init()
screen = pygame.display.set_mode((400, 600))
clock = pygame.time.Clock()

running = True

while running:
    for event in pygame.event.get():
        if event.type == pygame.QUIT:
            running = False

    screen.fill((20, 20, 20))
    pygame.draw.circle(screen, (255, 255, 255), (200, 300), 50)
    pygame.display.flip()
    clock.tick(60)

pygame.quit()
```

## Python Packages

PyPhone bundles:

| Package | Version |
|---|---|
| CPython | 3.15 |
| NumPy | 2.5.2.post1 |
| Pygame | 2.6.1 |
| pip | 25.2 |
| certifi | 2025.1.31 |
| Colorama | 0.4.6 |

Install additional packages through the package manager or Terminal. Both `pip install` and `pip3 install` automatically resolve compatible pure-Python dependencies from PyPI. You can install several packages in one command or enter a space-separated list in the package manager. Quote version ranges that contain special characters. Extras such as `"requests[socks]"` are supported when their dependencies have compatible wheels.

```bash
pip install colorama "requests>=2,<3" packaging
```

### Related Projects

- [HeliOS](https://github.com/6tpndfmcck-crypto/heliOS) — Image creation, manipulation, and animation.
- [PyUI](https://github.com/6tpndfmcck-crypto/PyUI) — Higher-level native Python UI toolkit.

```bash
pip install helios-image
pip install pyui-toolkit
```

## File Storage

Files are accessible through **On My iPhone → PyPhone**.

```text
PyPhone/
├── Files/
├── Packages/
├── Installed/
└── InstalledPackages/
```

Scripts run from the `Files` directory, allowing relative paths, local imports, and access to game assets.

## Terminal

The embedded terminal supports:

```text
pwd, cd, ls, cat, echo, mkdir,
touch, cp, mv, rm, python, pip install, pip3 install
```

It also supports interactive Python, command history, and `python -c`.

## Limitations

- Compiled extensions must be bundled through an iOS-compatible build.
- PyPI installs require compatible pure-Python wheels. Native extensions must ship with PyPhone. Manually imported wheels install individually and are limited by available storage.
- The terminal is not a full system shell.
- Desktop OpenGL and unsupported desktop GUI frameworks are unavailable.
- Blocking native operations may delay interruption.
- Console output and image caches are bounded.

## Development

PyPhone is built using SwiftUI, an Objective-C Python bridge, BeeWare's Python framework, SDL2, and XcodeGen.

GitHub Actions handles automated testing, runtime preparation, and unsigned IPA builds. The IPA workflow runs automatically for changes to app files, build inputs, and the tests it runs. README-only changes skip this workflow. You can also start a build manually from the Actions tab. CI uses a pinned, checksum-verified XcodeGen release binary to avoid compiling the tool on the runner.

See [GitHub Releases](https://github.com/6tpndfmcck-crypto/pyphone/releases) for release history and [SDL2-iOS.md](SDL2-iOS.md) for native graphics integration and build details.

## License

PyPhone’s original code is licensed under the [MIT License](LICENSE). Bundled third-party components are subject to their own licenses.
