# Novrin Journal

A calm, private diary on your Mac: words, photos and moods, encrypted on the disk.

> **No outside security expert has checked this app yet.** It uses only Apple's own encryption, and its rules are written down for everybody to read. Still: make a safe copy now and then.

- **Open it and write.** The cursor waits on an empty page, and everything is saved by itself. A title if you like, bold, italic, headings, lists and quotes.
- **Photos** are copied in and encrypted, without the place, camera and time that are hidden in them.
- **Moods** in five steps, and small things you choose yourself, such as sleep, sport or the weather. All of it is optional. Quiet charts show averages, and claim nothing.
- **Several journals**, tags, favourites, and a search in everything.
- **A calendar**, and what you wrote on this day in earlier years.
- **A question to begin with**, if you want one. You can add your own, or switch them off.
- **No streaks**, no reminders, no blame for days left out.
- **Opens with a password** or a recovery key on paper. It locks by itself, on sleep, when the screen locks, and with ⌘L.
- **Your words stay yours:** export as PDF, Markdown with photos or plain text; bring in Markdown, text files, or a Day One export (JSON, unpacked).

## If you lose the password

Without the password or the recovery key **nobody** can open the journal, also not the makers of the app. There is no other way in. Make the recovery key, and keep it on paper, away from the Mac.

## What it does not protect against

- **A harmful program on your Mac** while the journal is open. It can read everything you can read. No app can prevent that.
- **Somebody at your open Mac** before the journal locks.
- **A weak password.** Guessing is slow, not impossible. The app can suggest a good one.
- **The photos and files you brought in.** The journal holds copies. The originals still lie where they were, unprotected.
- **What you export, copy or print.** macOS can keep a printed page on the disk for a while, also the recovery key. If the Mac stops in the middle of an export, a file called “Unfinished export” may be left beside the chosen place. It is not encrypted; delete it.
- **Screenshots, for certain.** The window asks macOS to keep it out of screenshots and screen sharing. Newer programs can ignore that, and a camera always can.
- **Losing the disk.** Make a safe copy and keep it somewhere else.

macOS itself may write memory to its swap file, which it encrypts. FileVault should be on. The app does not check spelling, because the spelling helper of macOS would see your words. Dictation and some input methods work outside the app.

Somebody who has the files, but not the password, can see that it is a Novrin journal, how many entries and photos there are, their rough sizes, and when they were saved. The days, titles, tags and moods cannot be seen.

## Your words are not lost by accident

- Each entry is a file of its own. A change is written to a new file first, checked, and then put in place.
- Up to five earlier states of each entry are kept, encrypted.
- Every changed or damaged byte is noticed. A damaged file, or one from a newer version, is set aside or left alone, never overwritten. One damaged entry does not cost the others.
- Deleted entries stay in the trash for 30 days. After a long time away, they go one opening later.
- If saving fails, your text stays on the screen, and the app says so and tries again.
- When you bring a safe copy back, the journal that was there is kept beside it, still encrypted, as `Diary before …`.

The rules and the file format are in [docs/design.md](docs/design.md).

## Keys

| Key | Does |
|---|---|
| ⌘N | new entry |
| ⌘O | add photos |
| ⌘B, ⌘I | bold, italic |
| ⌥⌘1 to ⌥⌘4 | heading, list, numbered list, quote |
| ⌘D | favourite |
| ⌘F | search |
| ⌘E | export this entry |
| ⌘L | lock now |
| ⌘1 to ⌘5, ⌘, | the pages, Settings |

## Limits

- For one person on one Mac. No syncing. No Touch ID yet.
- Pictures only, no films or sound. A photo above 50 megapixels is made smaller.
- It has been tried on one Mac with Apple silicon. It has not been tried on Intel, on other Macs or with a real printer yet, and the download is for Apple silicon only.
- The Day One import was tried with invented files in the form of a real export, not with a large real one.

## Privacy

It never uses the internet, needs no account, and writes no log. Everything is in `~/Library/Application Support/Novrin Journal`.

## Install

Needs macOS 14 or later and Apple silicon. The app is not signed with a paid Apple account, so macOS blocks it the first time. Try to open it once, then choose **Open Anyway** in System Settings, Privacy & Security.

## Build

- `macos/Sources/JournalCore`: encryption, the files, saving, import and export. No window.
- `macos/Sources/NovrinJournal`: the app. It uses `novrin-kit`, which must be in the folder next to this one.
- `cd macos && swift test` runs the tests, `NOVRIN_SELFTEST=<empty folder> .build/debug/NovrinJournal` drives the real window, and `./package.sh` makes the app and the disk image.
- `.build/debug/JournalHammer <empty folder> measure 20000 10000` measures a large diary.
- A debug build refuses to start without `NOVRIN_DEMO=1` or another folder of its own, so it never opens your real journal.

MIT licence.
