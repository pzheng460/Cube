# Cube

English · [简体中文](README.zh-CN.md)

Cube is a native macOS terminal written in C++23 and Objective-C++. Split an SSH session, browse files alongside your shell, or look up a command by describing what you want to do. The app uses AppKit, Metal and the system OpenSSH client.

## Build and run

Use macOS 14 or later, a Metal-capable Mac, Apple Clang with C++23 support and CMake 3.25 or newer. Omit `-G Ninja` if you use the default build tool.

```sh
git clone https://github.com/pzheng460/Cube.git
cd Cube
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build --parallel
open build/Cube.app
```

Cube starts a login shell. To run a specific program, try `./build/cube -e /bin/zsh -f -i`. The build signs the app locally with an ad hoc signature.

## Start here

| Action | Shortcut |
| --- | --- |
| Find a shell command or learn a Vim operation | ⇧⌘L |
| Search actions and SSH hosts | ⇧⌘P |
| Connect to an SSH host | ⇧⌘K |
| Split right or down | ⌘D or ⇧⌘D |
| New tab in the current workspace | ⌘T |
| New local tab | ⌥⌘T |
| Toggle the file sidebar | ⇧⌘E |
| Search shortcuts | ⌘/ |
| Open settings | ⌘, |

**Change languages** in **Cube → Language / 语言** or at the top of Settings. Choose English, 简体中文 or Follow System. The default uses Simplified Chinese when Chinese is the first preferred language and English otherwise. Changes apply to all windows immediately and persist even if you cancel a theme preview. Your shell locale, remote environment and program output stay unchanged. macOS controls the language of system dialogs.

To try a language for one process, run `CUBE_LANGUAGE=zh-Hans ./build/cube`. The values `en` and `system` also work. Language changes during that run are temporary.

<details>
<summary>Show the language and appearance controls</summary>

<img src="docs/settings.png" width="450" alt="Cube settings with the System, English and Simplified Chinese options">

</details>

### Learn a command as you type

Press **⇧⌘L** and search for “create a folder” or “退出 Vim”. The offline guide covers 124 shell commands and 28 Vim operations. Search in either language and pin the guide while you practice. Choosing a command inserts text for review. Press Return in the terminal to execute it. Vim lessons only show the key sequence.

<img src="docs/command-guide.png" width="626" alt="Cube command guide showing starter tasks, pwd and a short explanation">

At a supported shell prompt, type `git ` and browse suggestions with **⌥↑** and **⌥↓**. Use **⌥Return** to complete the selected text or **Esc** to dismiss.

### Keep your remote context

Type `ssh dev` in a local zsh or Bash session started by Cube, replacing `dev` with your SSH alias. You can also choose a host with **⇧⌘K**. In a managed workspace, tabs and splits reuse the SSH connection and start from the focused pane’s remote directory. Each pane has its own shell. When the server has tmux, Cube uses it to reattach surviving sessions after a disconnect. Plain SSH cannot restore remote processes.

Open **⇧⌘E** to browse files and preview images. Drag local files into an SSH terminal to upload, or drag remote files to Finder to download. The transfer queue tracks progress. In Settings, assign themes to hosts and preview solid colors, glass or a background image.

## Development

```sh
ctest --test-dir build --output-on-failure
cmake -S . -B build-asan -G Ninja -DCMAKE_BUILD_TYPE=Debug -DCUBE_SANITIZE=ON
cmake --build build-asan --parallel
ctest --test-dir build-asan --output-on-failure
```

Install tmux, pkg-config and libssh 0.11+ before configuring to include the optional integration tests. They use local fixtures. Some tests need a GUI session and Metal. The app itself does not link libssh.

The portable [terminal core](src) handles parsing and scrollback. The [macOS frontend](app) handles input, sessions and rendering. The [Chinese manual](README.zh-CN.md) covers configuration, SSH integration, file transfer limits and known limitations.

Historical measurements include [core benchmarks](BENCHMARKS.md), [presentation and SSH latency](VISIBLE_PERFORMANCE.md), [themes](THEME_PERFORMANCE.md) and [power modes](MODE_PERFORMANCE.md). Each report describes its hardware and measurement method. See [third-party notices](docs/third-party.md) for the Alacritty benchmark patch.
