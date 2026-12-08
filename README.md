# Dotbelt

100 small tools for the Mac in one app. Free and open source.

**[Download Dotbelt](https://github.com/ysrdevs/dotbelt/releases/latest)** · [dotbelt.app](https://dotbelt.app)

![The first page](docs/home.png)

![Organise Pages](docs/organise-pages.png)

![Keyboard Test](docs/keyboard-test.png)

![Focus Timer](docs/focus-timer.png)

![Camera & Mic](docs/camera-mic.png)

- Everything happens on your Mac. Your files are never uploaded. There is no account, no tracking and no licence key. Two tools use the internet, and only for what they are named after: Web Page to PDF loads the page you ask for, and Speed Test runs the network test that comes with macOS. The app itself asks GitHub once a day which version is the newest, and that is all it asks.
- Your originals are not changed. New files go into a folder you choose (`Downloads/Dotbelt` to begin with). The few tools that move or rename things say so on their page, and what they remove goes to the Trash.
- The tools download and install nothing. Nearly everything is done with what macOS already has; MP3 and WebP, which macOS cannot write, are written by LAME and libwebp, which are built into the app.

Needs macOS 14 or later, on a Mac with Apple silicon. Open the download, drag Dotbelt to Applications, and open it. It is signed and notarized.

## The tools

**Images (14):** Compress Images, Convert Images, Resize Images, Images to GIF, Crop Images, Remove Background, Rotate & Flip, Watermark, Beautify Screenshot, Blur Faces, Redact Image, Remove Metadata, Make Icons, Colour Picker

**PDF (18):** Merge PDFs, Compress PDF, Split PDF, Images to PDF, Documents to PDF, Web Page to PDF, PDF to Images, Extract Pages, Rotate PDF, Crop PDF, Make Searchable, Redact PDF, Page Numbers, Watermark PDF, Add Password, Remove Password, Organise Pages, Sign PDF

**Video & Audio (20):** Compress Video, Convert Video, Trim Video, Video to GIF, Crop Video, Rotate Video, Merge Videos, Mute Video, Replace Audio, Extract Audio, Transcribe, Burn In Subtitles, Change Speed, Grab Frames, GIF to Video, Convert Audio, Trim Audio, Media Info, Record Screen, Record Audio

**Text (10):** Extract Text, Translate, Summarize, Ask a Document, Word Counter, Find & Replace, Case Converter, Sort Lines, Markdown, Text to Speech

**Files (8):** Zip, Unzip, Lock Folder, File Checksum, QR Code, Batch Rename, Find Duplicates, Large Files

**Mac (11):** App Icons, Keep Awake, Focus Timer, Speed Test, Disk Speed Test, Eject Disks, Keyboard Test, Display Test, Camera & Mic, Uninstall Apps, Login Items

**Developer (19):** JSON Formatter, XML Formatter, Diff Checker, Base64, URL Encode, Regex Tester, JWT Decoder, Timestamp Converter, Hash Generator, Password Generator, UUID Generator, CSV to JSON, YAML to JSON, Plist to JSON, Number Bases, Cron Explainer, Clean Links, Lorem Ipsum, Unicode Inspector

Translate, Summarize and Ask a Document use the language models that come with macOS (Apple Intelligence, macOS 26 or later). They run on your Mac, and say so plainly where the Mac has no such model.

Keep Awake holds the Mac awake for a set time, until you stop it, or for as long as an app you choose is running. Nothing in System Settings is changed, and it ends when Dotbelt quits. Focus Timer counts down and carries on while you use other tools.

Camera & Mic also shows who else is using them, before you press Start. macOS names the apps that have a microphone open; for a camera it only says that one is on, not which app has it, and the page says so.

## Using it

Pick a shelf from the tabs, or type to search. Drop files on a tool, or drop them anywhere on the first page and pick from the tools that take them. Return opens the first match, Esc goes back, and ⌘1 to ⌘8 switch shelves. A tool keeps your files and settings while you use another, works on several files at once, and shows each result as soon as that file is done.

Press ⌃⌥B (Control-Option-B) anywhere to bring Dotbelt up, type a tool's name and press Return. Dotbelt also sits in the menu bar, where its icon lists the tools you used last and takes files dropped on it. The shortcut, the menu bar icon and opening at login are in Settings (⌘,).

### From Terminal

The app's own program is also a command. 77 of the tools work this way:

```bash
/Applications/Dotbelt.app/Contents/MacOS/Dotbelt list
```

```bash
/Applications/Dotbelt.app/Contents/MacOS/Dotbelt help compress-images
```

```bash
/Applications/Dotbelt.app/Contents/MacOS/Dotbelt compress-images --quality=small --into ~/Desktop photo.jpg
```

```bash
echo '*/15 9-17 * * 1-5' | /Applications/Dotbelt.app/Contents/MacOS/Dotbelt cron-explainer
```

### From AI apps

Dotbelt can serve the same 77 tools to apps that speak the Model Context Protocol, such as Claude, Cursor and VS Code. Add this to the app's MCP settings:

```json
{
  "mcpServers": {
    "dotbelt": {
      "command": "/Applications/Dotbelt.app/Contents/MacOS/Dotbelt",
      "args": ["mcp"]
    }
  }
}
```

Then ask in plain words: "compress the videos on my Desktop", "merge these PDFs". The work is done on your Mac. The tools that rename or remove things are not offered this way.

## Updates

Once a day Dotbelt asks GitHub for the latest release of this repository. That is one request, and it carries the app's name and version and nothing about you or your Mac. A newer version is shown on the first page with what is new in it, and nothing is downloaded until you press Install and Relaunch.

The download is then checked before it is used: it has to be Dotbelt, signed by its developer, notarized by Apple and newer than the copy you have. Anything else is refused and your copy stays as it is. If a tool is in the middle of a job, the new version goes in when the job ends or when you quit.

Looking can be switched off in Settings. Check for Updates is in the app's menu and in the menu bar icon's.

## What macOS will ask you

- **Downloads folder:** the first time a tool saves a file.
- **Screen recording:** when you pick what Record Screen should record.
- **Camera and microphone:** when you press Start in Camera & Mic or Record Audio, or record your voice with the screen.
- **Speech recognition:** for Transcribe on macOS 14 and 15. Later versions do not ask.

## Build

Xcode 26 or later.

```bash
xcodebuild -project Dotbelt.xcodeproj -scheme Dotbelt -configuration Release build
```

To make the signed, notarized install image (needs a Developer ID certificate and a saved notarytool profile; the script says how):

```bash
Tools/package/package.sh
```

## Check

Every tool is run with no app on files made up for the purpose, and what comes out is read back. Nothing outside the folder you give is written, and nothing goes to the Trash.

```bash
Vendor/build.sh build/codecs
```

```bash
swiftc -O -j16 $(find Dotbelt/Core -name '*.swift') Tools/check/*.swift -o /tmp/dotbelt-check && /tmp/dotbelt-check /tmp/dotbelt-check-files
```

The first command builds the MP3 and WebP libraries where the checks look for them. Without it everything else is still checked, and the run says those two were not.

The app can also take a picture of itself with a tool open and files in it. The switches are listed in `Dotbelt/App/AppDelegate.swift`.

## Adding a tool

A tool is one file. It says what it is called, what it takes and what settings it has, and has one function that does the work. The window, the command and the AI server all read that.

1. Write the file in the right folder of `Dotbelt/Core`. `Images/CompressImages.swift` is a short example for files, `Developer/JSONFormatter.swift` for text.
2. Add it to that folder's shelf file.
3. Add checks for it in `Tools/check`.
4. Work out its icon: `swiftc -O -j16 $(find Dotbelt/Core -name '*.swift') Tools/bake/main.swift -o /tmp/dotbelt-bake && /tmp/dotbelt-bake`

## Where things are

- `Dotbelt/Core/Kit`: what a tool is (`Tool.swift`), and how the dots are drawn (`DotArt.swift`, `DotFont.swift`)
- `Dotbelt/Core/<shelf>`: the tools
- `Dotbelt/Core/Update`: looking for a new version, checking the download and putting it in place
- `Dotbelt/UI`: the window: first page, the two kinds of tool page, and the tools with a page of their own
- `Dotbelt/App`: the app, the command (`Command.swift`) and the AI server (`Agents.swift`)
- `Tools`: checks, a sheet of every icon, the icon bake, the app icon and packaging
- `Vendor`: the sources of LAME and libwebp, unchanged, and the script that builds them

## What it does not do

- Download videos from websites, or write WebM.
- Keep everything in a Word file when making a PDF: footnotes, comments, columns and merged table cells are lost.
- Open a packed RAR for certain: only ones made by hand could be tried, as nothing on a Mac makes them.
- Lock a PDF with an accent or an emoji in its password while printing or copying is switched off. The Mac's own PDF reader would not open it.
- Write out speech in a language your Mac has no speech model for.
- Record the screen on macOS 14. That needs macOS 15.
- Say which app is using the camera. macOS tells an app only that a camera is on.

## Licence

Dotbelt is MIT. See `LICENSE`.

Two libraries come inside the app, each under its own licence, with their sources in `Vendor`:

- LAME 3.100, which writes MP3: LGPL. It is a separate library in the app, `libmp3lame.dylib`, so you can put your own build in its place (sign the app again afterwards: `codesign --force --deep -s - Dotbelt.app`).
- libwebp 1.6.0, which writes WebP: BSD.
