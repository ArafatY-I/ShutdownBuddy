# Shutdown Buddy

A Flutter Windows desktop app to schedule and control PC power actions (`shutdown`, `restart`, `sleep`) using either **AI chat (Gemini API or offline mode)** or **manual controls**.

## Features

- **Talk-Back AI Chat:** Understands plain-English and multi-layer (`AND` / `OR`) commands and replies naturally. Stays focused as a PC power assistant (ignores unrelated questions without changing your active rule).
- **Offline Mode (Free):** Works immediately without an API key for common commands like `"shut down in 2 hours"`, `"sleep in 30m"`, `"when done.flag appears"`, `"when vlc closes"`, and `"cancel"`.
- **Optional Gemini AI Mode:** Click the **Settings** gear icon in the app and paste a free Gemini API key for smarter multi-layer command parsing.
- **Manual Controls:** Quick timer buttons (`30m`, `1h`, `2h`), action dropdown, signal file watcher, app/process watcher, and a **Dry Run (Safe Test Mode)** toggle.

## How to Run (Tomorrow's Lesson!)

```powershell
cd c:\Users\User\Desktop\ShutdownBuddy
flutter run -d windows
```

## Build Windows `.exe`

```powershell
flutter build windows --release
```

The built app will be inside `build\windows\x64\runner\Release\`. Zip that folder to share it on **GitHub Releases**.
