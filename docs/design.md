# Novrin Journal: design

A private diary on one Mac: words, photos, moods. A calm place, encrypted on the disk.

**No outside security expert has checked it.** Nothing here is a new cipher. Every building block is Apple's CryptoKit or CommonCrypto, put together as in Novrin Vault, which had two independent reviews inside the project.

In this text "the diary" is everything together. A "journal" is one of the several journals in it.

## 1. What it protects against, and what not

It protects the contents when somebody gets the *files*: a stolen or sold Mac or disk, a backup, another account on this Mac, a safe copy on a lost stick. Without the password or the recovery key they see only what is listed at the end of this section.

It notices changed bytes, parts swapped between entries or diaries, entries that are missing, and entries that are older than they were when the diary was last closed.

It does **not** protect against:

- **A program that runs as you while the diary is open.** It can read the memory, the screen and the keys. No app can prevent that.
- **Somebody at the unlocked Mac** while the diary is open. It locks by itself, but not at once.
- **A weak or known password.** Guessing is slow, not impossible.
- **An old password together with old files.** Changing the password does not change the key inside. Whoever had the files *and* the old password can read what was in those files, and also later files that they get with the old key file. (A new key for everything comes later, section 10.)
- **Originals.** Photos and texts that were brought in still lie where they were. The app says so and never deletes them.
- **What was exported, copied or printed**, also the recovery key: macOS can keep a printed page on the disk for a while.
- **Putting back the whole folder as it was earlier.** An old but complete diary is a right diary.
- **Loss.** Whoever can write to the disk can delete it. Safe copies help.

**What macOS itself can still see.** Memory can be written to the swap file and, when a Mac sleeps for long, to the sleep image. macOS encrypts swap; for the sleep image FileVault should be on. The window asks to be left out of screenshots and screen sharing, but newer programs can ignore that, and a camera always can. The keyboard, input methods that learn (Japanese and Chinese ones, for example) and dictation work outside the app: whoever dictates gives the voice to macOS. Swift cannot promise to wipe every copy of a text from memory.

Somebody who has the files can see: that it is a Novrin diary, how many entries and photos there are, their rough sizes (rounded up to 4 KB and 64 KB), when each file was written, how often each was saved, which entries have earlier states, and whether there is a recovery key. The dates *of* the entries, journals, titles, tags and moods are not visible.

## 2. Files

`~/Library/Application Support/Novrin Journal/` (only the user may read it):

```
.lock                       held by the running app, so two of them never write
Diary/keys.njk              the diary key, encrypted for the password and the recovery key
Diary/keys-2.njk            the same bytes once more, written after it
Diary/shelf.nje             names of journals, own things to note, own questions, settings
Diary/shelf-2.nje           the same once more
Diary/list.nje              which entries there are, and how often each was saved
Diary/entries/<id>.nje      one entry
Diary/older/<id>-<n>.nje    up to 5 earlier states of an entry
Diary/photos/<id>.njp       one photo, written once and never changed
Diary/aside/                damaged or strange files that were set aside; the app never deletes them
```

`<id>` is 16 random bytes in small hex digits. **There is no search index on the disk.** On opening, all entries are read into memory, and the search works there.

One file for each entry is the main decision. One damaged file costs one entry. Saving writes a few kilobytes however large the diary is. The price is that opening reads every entry; section 9 says how long that takes.

All numbers are unsigned and big-endian. All random bytes come from the system. `AES-GCM` is AES-256-GCM with a 12-byte random nonce and a 16-byte tag; `AAD` is its additional authenticated data.

### 2.1 Key file

| Offset | Bytes | |
|---|---|---|
| 0 | 8 | `NOVRINJK` |
| 8 | 4 | format version, 1 |
| 12 | 16 | diary id |
| 28 | 8 | revision: 1 at first, then one more each time |
| 36 | 1 | number of slots, 1 or 2 |
| 37 | 97 each | slots |
| | 32 | HMAC-SHA256 of everything before, under the *seal key* |
| | 32 | SHA-256 of everything before |

A slot holds the diary key for one way of opening. The password slot comes first; a recovery slot may follow.

| Offset in slot | Bytes | |
|---|---|---|
| 0 | 1 | kind: 1 password, 2 recovery key |
| 1 | 4 | rounds of PBKDF2, 10,000 to 50,000,000 |
| 5 | 32 | salt |
| 37 | 12 | nonce |
| 49 | 32 | encrypted diary key |
| 81 | 16 | tag |

- *Slot key* = PBKDF2-HMAC-SHA512(secret, salt, rounds), 32 bytes. The secret is the password as UTF-8 after Unicode normalisation NFC, or the 32 letters of the recovery key in capitals.
- *Diary key* = 32 random bytes. In the slot: AES-GCM under the slot key, AAD = bytes 0 to 27 of the file, then bytes 0 to 36 of the slot.
- *Seal key* = HKDF-SHA256(diary key, no salt, info `novrin-journal 1 keys`), 32 bytes. The HMAC ties slots and revision together: an old slot cannot be put into a new file.
- The SHA-256 protects nothing. It tells a file damaged by accident from a wrong password.

### 2.2 Entry, shelf and list files

| Offset | Bytes | |
|---|---|---|
| 0 | 8 | `NOVRINJE` |
| 8 | 4 | format version, 1 |
| 12 | 1 | kind: 1 entry, 2 shelf, 3 list |
| 13 | 16 | diary id |
| 29 | 16 | file id; all zeros for shelf and list |
| 45 | 8 | revision |
| 53 | 12 | nonce |
| 65 | *n* | encrypted content |
| 65 + *n* | 16 | tag |

Key = HKDF-SHA256(diary key, no salt, info `novrin-journal 1 file`, then the kind (1 byte), then the file id (16 bytes)), 32 bytes. Every file has a key of its own, so the few random nonces used with one key cannot meet in practice. AES-GCM, AAD = bytes 0 to 52. The content is UTF-8 JSON, packed (2.4) to a multiple of 4,096 bytes.

### 2.3 Photo files

| Offset | Bytes | |
|---|---|---|
| 0 | 8 | `NOVRINJP` |
| 8 | 4 | format version, 1 |
| 12 | 16 | diary id |
| 28 | 16 | photo id |
| 44 | 1 | number of parts, 2 or 3 |
| 45 | 8 each | length of each encrypted part |
| | 12, *n*, 16 each | nonce, encrypted part, tag |

Parts: 0 a small preview (JPEG), 1 the photo (JPEG), 2 the original file, only when the user keeps it. Key of a part = HKDF-SHA256(diary key, no salt, info `novrin-journal 1 photo`, then the part number (1 byte), then the photo id), 32 bytes. AAD = all bytes before the first nonce, then the part number (1 byte). Parts are packed (2.4) to multiples of 16,384 (part 0) and 65,536 bytes.

### 2.4 Packing

8 bytes with the length of the content, the content, then zeros until the size is a multiple; none if it is one already. A reader checks the length, that there is less than one whole multiple of zeros, and that they are zeros.

### 2.5 What an entry holds

```
{ "format": 1, "id", "journal": id, "day": "YYYY-MM-DD", "minute": 0…1439, "title", 
  "text": words, "kinds": one letter for each paragraph, "marks": [ [from, length, style] ],
  "photos": [ { "id", "width", "height", "caption", "hasOriginal" } ],
  "removed": [ { "photo": {…}, "time" } ],
  "mood"?: 1…5, "things": { thing id: text }, "tags": [ text ], "isFavourite": bool,
  "created": time, "changed": time, "deleted"?: time }
```

Day and minute are the clock on the wall where it was written, without a time zone: an entry of the 3rd of May stays there wherever the Mac travels. `text` is the plain words. The formatting stands beside it and not in it: when `kinds` or `marks` do not fit, the formatting is dropped and never a word. Paragraph kinds: `p` text, `h` heading, `b` bullet, `n` number, `q` quote. Styles: 1 bold, 2 italic. Positions count UTF-16 units.

The list file holds `{ "format": 1, "keys": revision of the key file, "entries": { id: revision }, "lost"?: [ id ] }`; `lost` names entries that went missing and that the user was told about once. The shelf holds journals, things, questions and settings.

### 2.6 Safe copy

One file, `.novrinjournal`. Everything in it is encrypted already. It opens with the password or recovery key that was right on the day of the copy.

| Bytes | |
|---|---|
| 8 | `NOVRINJC` |
| 4 | format version, 1 |
| 8, … | length and bytes of the key file |
| each: 1, 16, 8, … | kind (1 entry, 2 shelf, 4 photo), file id, length, the file byte for byte |
| 1, 8, … | kind 3, length, a list file (2.2), made new for this copy, whose entries are exactly those in the copy |
| 32 | SHA-256 of everything before |

Order: shelf, entries, photos, list. The list also has `"photos"`, the ids of all photos in the copy. A reader opens every part and compares both lists, so nothing can be left out unnoticed. Earlier states are not in a safe copy. A damaged entry or photo does not stop a copy: the good ones are copied, and the app says how many are not in it.

### 2.7 Versions

Every kind of file starts with its magic and version. A reader refuses a version it does not know and leaves the file untouched; it says so, except for the list, which is only a witness. Every later version of the key file must also end with the SHA-256 of everything before, because that is looked at first. Any change of what is stored gets a new number.

## 3. Secrets

- **Password**: at least 10 characters, not a well-known or very uniform one. The app can suggest one with 80 random bits.
- **Rounds**: 2,000,000 of PBKDF2-HMAC-SHA512, about 0.8 s on an M1 Max. Apple offers no memory-hard function, so a good password matters more. The upper limit keeps a strange file from holding the Mac for hours.
- **Recovery key**: 160 random bits as 32 letters from `0123456789ABCDEFGHJKMNPQRSTVWXYZ`, and 4 letters that find typing mistakes. Offered before the first entry, shown once, never stored. It is valid when the user says that it is on paper; an earlier one stays good until then.
- **Without the password or the recovery key nobody can open the diary.** The app says this before a diary is made and wants it confirmed.
- **Changing the password** writes a new key file with a new slot and a new salt. Nothing else is written again, so there is nothing that could be half done: `keys.njk` is replaced in one step, then `keys-2.njk` in one step. Stopped between the two, the new password fits the newer file, and the next opening finishes the second. The new slot is opened with the new password once before it replaces anything.
- No older key files are kept on purpose: they would keep old passwords alive.

## 4. Writing without losing anything

Each step is finished on the disk (`F_FULLFSYNC`) before the next.

**An entry:** the new bytes are made and opened again in memory. If the file on the disk is not the one that the app last wrote or read, it is moved to `aside`. At the first save after opening, and then every half hour of writing, the present file also gets a second name in `older`; the oldest beyond 5 go. Then a file with a hidden name is written, read back, compared and renamed over the old one. **This is the moment of saving.** Stopping anywhere leaves the old or the new entry, whole.

**A photo** is written whole, read back and opened before any entry names it.

**The trash** is emptied on opening, of what lay there for 30 days. When the diary was not opened for more than 25 days, that waits for at least a day, and the app says so: the clock of the Mac may be wrong, and this cannot be undone.

**Deleting for ever:** first the list is written without the entry, then the entry, its earlier states and its photos are removed. Stopped in between, the entry is still in the trash.

**The list** is written on opening, locking and deleting for ever. It is only a witness: a missing or damaged list costs nothing but the ability to notice missing or old files. A damaged one goes to `aside`.

**When it saves:** one second after the last key, and at least every five seconds while somebody types without a pause.

**If saving fails**, the text stays on the screen, the app says so and tries again every five seconds. If it must lock before that works, the entry stays *encrypted* in memory and is written as soon as the disk takes it. Quitting asks first.

### Opening

| Found | What happens |
|---|---|
| both key files good, the second older or equal | normal; the second is written again |
| one key file damaged or missing | the other is used, the damaged one goes to `aside`, the app says so |
| the password fits only the older key file | the app says so and asks before going on |
| both damaged or missing, but there are entries | nothing is written; the app shows how to bring back a safe copy |
| any key file from a newer version | nothing is written |
| a damaged entry | it goes to `aside`; its newest good earlier state takes its place if there is one; the app says how many |
| an entry that cannot be read now, or from a newer version | it is left alone; the app says how many |
| entries missing or older than the list says | the app says how many |
| both shelf files damaged | set aside; entries stay in their journals, whose names are lost |

Photos that no entry names are removed on opening, but only when every entry was read, none is missing, and nothing lies in `aside`.

A new diary, and one brought back, is built in a folder of its own and put in place in one step. One that was there is set aside whole as `Diary before <time>`.

## 5. Photos

The user's photos come from anywhere, so the app itself never opens a picture file. A helper does: the same program, started a second time and locked in by macOS (`sandbox-exec`): no network, no writing, no reading of the user's files. It gets the bytes through a pipe and gives back only dots of colour. It is ended when it takes too long or too much memory. Built as in Novrin Photos.

From those dots the app makes a new JPEG. So nothing hidden can come along: no place, no camera, no time, no film of a "live" photo. Photos above 50 megapixels are made smaller. When the user switches on "Keep the original file", the original bytes are stored too, encrypted, with all that is hidden in them. An export then asks nothing new: it uses the clean photo.

A photo taken out of an entry stays 30 days with the entry before it is removed.

## 6. In the window

- It locks after the chosen time without a key or click (5 minutes), on sleep, when the screen locks, the screen saver starts or another user comes to the front, and with ⌘L. Everything is saved first. Opened again within the hour, it goes back to the entry that was open.
- Window title, Dock picture and menus name nothing from the diary. macOS keeps no state of the window, no recent files, no undo after locking.
- Text fields and the page have no spell checker, no completion, no writing tools, no services and no look-up, because those hand words to other programs of macOS, and some can learn them. So there is no marking of spelling mistakes in this version.
- The keys that delete to an end or a word (⌃K and others) only delete. In other apps macOS keeps those words for ⌃Y, also for other fields, and here that would last beyond locking.
- Copied text is marked as private for clipboard managers, stays on this Mac, and is taken off the clipboard on locking and quitting if nothing else was copied since.
- No network, no Keychain, no log, no temporary files with contents.
- **Moods** are five steps, always optional. The charts show averages of what was noted, and how many notes are behind them. They compare nothing, explain nothing and give no advice.
- **No streaks**, no counts of missed days, no reminders.

## 7. In and out

- **Export** of this entry, of the entries in the list, or of everything, as PDF, Markdown with photos, or plain text. A warning comes first: the copy is not encrypted. It is written beside the chosen place as `Unfinished export …`, read back where that can be checked, and renamed when whole. The name can be seen on purpose: after a crash or a power cut the plain copy that is left must not lie there hidden.
- **Import** of Markdown and text files: one entry each. The day comes from the head of the file (`date:`), from a name that begins with `YYYY-MM-DD`, or from the file. Pictures that a Markdown file names are taken only from the same folder or below. No words are dropped: what the head of a file says and an entry has no place for is put at the end of the text, or to the small things to note if one has that name. Only the name of the journal there is not taken over.
- **Import from Day One**: see section 8.
- An import first reads and shows what it found. Nothing that is there is changed: everything comes in as new entries in a journal of its own.
- Limits: section 9. All reading takes time in proportion to the size.

## 8. Day One

The form was compared with a real `Journal.json` that Day One wrote (public, in the project `dayone2latex`) and with the field types that another importer uses. Taken over: `text` (Markdown; the backslashes that Day One puts before full stops are removed), `creationDate` with `timeZone` (as the clock on the wall there), `modifiedDate`, `tags`, `starred`, and photos.

No source describes officially how photo files are named. So nothing is assumed: a photo is taken only when a file in the folder `photos` beside the JSON has exactly the MD5 that the entry states. Everything else (places, weather, sound, films, drawings) is not taken over, and the app says how many photos were not found. The zip has to be unpacked first; the app reads the folder or the JSON file.

## 9. Limits and speed

20,000 entries were the aim; 100,000 are allowed. An entry has up to 1,000,000 UTF-16 units and 200 photos. A photo file has up to 200 MB and 200 megapixels. A text file for import has up to 10 MB, a JSON file up to 300 MB, one import up to 20,000 files.

Measured with the debug build on an M1 Max, with 20,000 entries of about 1,200 letters and 10,000 photos of 300 KB, while other work ran: opening 2.0 s, of which 0.8 s are the slow key; first search 46 ms, the next ones 20 ms; saving an entry 6 ms; a safe copy of everything, read back, 17 s; 133 MB of memory at most. `JournalHammer <folder> measure 20000 10000` does it again. In the window a search took about 0.1 s and turning a page 0.08 s.

Longer text than one entry can hold is refused on the page at once, because it could never be saved.

## 10. Later

Touch ID (it needs the Keychain or the Secure Enclave), a new diary key for everything after a known password, spell checking that provably keeps words to itself, a memory-hard key derivation, videos and sound, other systems (nothing in the format is Apple's own), and before all of that an outside review.

## 11. How it is tested

Wrong passwords. Every byte of the key file, of an entry and of a photo changed; files cut at every length. A stop at each step of saving, deleting, changing the password, making and bringing back. A real program killed at random. A search of the whole data folder and of the places of macOS for known words. The window's own self-test. An independent review of design and code.
