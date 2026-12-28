
<img width="1258" height="706" alt="image" src="https://github.com/user-attachments/assets/3114c930-194c-4ca2-bb33-bcbe4265891e" />

# ShutdownBuddy

A simple Windows desktop application that makes managing your PC's shutdown easier.

ShutdownBuddy provides a convenient interface for managing Windows shutdown commands without having to manually use the Command Prompt.

## Features

- **Easy to Use:** A simple graphical interface for managing shutdown operations.
- **Windows Shutdown:** Initiate a PC shutdown through the application.
- **No Command Prompt Required:** Manage shutdown commands without manually typing terminal commands.
- **Standalone Installer:** Install the application using a Windows `.exe` installer.
- **Desktop Shortcut:** Quickly access ShutdownBuddy from your desktop.

## Screenshots

<!-- Add application screenshots here -->

## Download & Installation

1. Visit the [Releases](../../releases) section.
2. Download the latest `ShutdownBuddy-Setup.exe`.
3. Run the installer.
4. Follow the installation instructions.
5. Launch ShutdownBuddy from your desktop shortcut.

**Note:** Windows may display a security warning because the installer is not digitally signed. Only download it from this repository.

## Built With

- [Flutter](https://flutter.dev/) – Cross-platform application framework.
- [Dart](https://dart.dev/) – Programming language.
- [Inno Setup](https://jrsoftware.org/isinfo.php) – Windows installer creation.

## Project Structure

```text
ShutdownBuddy/
├── lib/                  # Application source code
├── android/              # Android project configuration
├── windows/              # Windows desktop configuration
├── web/                  # Web project configuration
├── pubspec.yaml          # Dependencies and project settings
└── README.md
```

## Running from Source

If you want to build the project yourself:

1. Install [Flutter](https://docs.flutter.dev/get-started/install).
2. Clone this repository:

```bash
git clone YOUR_GITHUB_REPOSITORY_URL
```

3. Enter the project directory:

```bash
cd ShutdownBuddy
```

4. Install dependencies:

```bash
flutter pub get
```

5. Run the application:

```bash
flutter run -d windows
```

6. Build a Windows release:

```bash
flutter build windows --release
```

## Future Improvements

- Additional shutdown scheduling options.
- Restart and sleep controls.
- Improved user interface.
- More customization options.

## Developer

Designed and developed as a personal software development project while learning Flutter and Windows desktop application development.

## License

This project is currently available for personal and educational use. A formal open-source license may be added later.
