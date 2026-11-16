# Dotkit

83 small tools for the Mac in one app. Free and open source.

![The first page](docs/home.png)

![Organise Pages](docs/organise-pages.png)

![Keyboard Test](docs/keyboard-test.png)

- Everything happens on your Mac. Nothing is uploaded. There is no account, no tracking and no licence key.
- Your originals are not changed. New files go into a folder you choose (`Downloads/Dotkit` to begin with). The few tools that move or rename things say so on their page, and what they remove goes to the Trash.
- Nothing is downloaded or installed when you use it. Nearly everything is done with what macOS already has; MP3 and WebP, which macOS cannot write, are written by LAME and libwebp, which are built into the app.

Needs macOS 14 or later, on a Mac with Apple silicon.

## The tools

**Images (12):** Compress Images, Convert Images, Resize Images, Images to GIF, Crop Images, Remove Background, Rotate & Flip, Watermark, Blur Faces, Remove Metadata, Make Icons, Colour Picker

**PDF (15):** Merge PDFs, Compress PDF, Split PDF, Images to PDF, Documents to PDF, PDF to Images, Extract Pages, Rotate PDF, Make Searchable, Page Numbers, Watermark PDF, Add Password, Remove Password, Organise Pages, Sign PDF

**Video & Audio (16):** Compress Video, Convert Video, Trim Video, Video to GIF, Crop Video, Rotate Video, Merge Videos, Mute Video, Extract Audio, Transcribe, Change Speed, Grab Frames, GIF to Video, Convert Audio, Trim Audio, Record Screen

**Text (7):** Extract Text, Word Counter, Find & Replace, Case Converter, Sort Lines, Markdown, Text to Speech

**Files (8):** Zip, Unzip, Lock Folder, File Checksum, QR Code, Batch Rename, Find Duplicates, Large Files

**Mac (8):** App Icons, Keep Awake, Speed Test, Keyboard Test, Display Test, Camera & Mic, Uninstall Apps, Login Items

**Developer (17):** JSON Formatter, XML Formatter, Diff Checker, Base64, URL Encode, Regex Tester, JWT Decoder, Timestamp Converter, Hash Generator, Password Generator, UUID Generator, CSV to JSON, YAML to JSON, Plist to JSON, Number Bases, Cron Explainer, Clean Links

## Using it

Pick a shelf from the tabs, or type to search. Drop files on a tool, or drop them anywhere on the first page and pick from the tools that take them. Return opens the first match, Esc goes back, and ⌘1 to ⌘8 switch shelves. A tool keeps your files and settings while you use another, and works on several files at once.

### From Terminal

The app's own program is also a command. 67 of the tools work this way:

```bash
/Applications/Dotkit.app/Contents/MacOS/Dotkit list
```

```bash
/Applications/Dotkit.app/Contents/MacOS/Dotkit help compress-images
```

```bash
/Applications/Dotkit.app/Contents/MacOS/Dotkit compress-images --quality=small --into ~/Desktop photo.jpg
```

```bash
echo '*/15 9-17 * * 1-5' | /Applications/Dotkit.app/Contents/MacOS/Dotkit cron-explainer
```

### From AI apps

Dotkit can serve the same 67 tools to apps that speak the Model Context Protocol, such as Claude, Cursor and VS Code. Add this to the app's MCP settings:

```json
{
  "mcpServers": {
    "dotkit": {
      "command": "/Applications/Dotkit.app/Contents/MacOS/Dotkit",
      "args": ["mcp"]
    }
  }
}
```

Then ask in plain words: "compress the videos on my Desktop", "merge these PDFs". The work is done on your Mac. The tools that rename or remove things are not offered this way.

## What macOS will ask you

- **Downloads folder:** the first time a tool saves a file.
- **Screen recording:** when you pick what Record Screen should record.
- **Camera and microphone:** when you press Start in Camera & Mic, or record your voice with the screen.
- **Speech recognition:** for Transcribe on macOS 14 and 15. Later versions do not ask.

## Build

Xcode 16 or later.

```bash
xcodebuild -project Dotkit.xcodeproj -scheme Dotkit -configuration Release build
```

## Check

Every tool is run with no app on files made up for the purpose, and what comes out is read back. Nothing outside the folder you give is written, and nothing goes to the Trash.

```bash
Vendor/build.sh build/codecs
```

```bash
swiftc -O -j16 $(find Dotkit/Core -name '*.swift') Tools/check/*.swift -o /tmp/dotkit-check && /tmp/dotkit-check /tmp/dotkit-check-files
```

The first command builds the MP3 and WebP libraries where the checks look for them. Without it everything else is still checked, and the run says those two were not.

The app can also take a picture of itself with a tool open and files in it. The switches are listed in `Dotkit/App/AppDelegate.swift`.

## Adding a tool

A tool is one file. It says what it is called, what it takes and what settings it has, and has one function that does the work. The window, the command and the AI server all read that.

1. Write the file in the right folder of `Dotkit/Core`. `Images/CompressImages.swift` is a short example for files, `Developer/JSONFormatter.swift` for text.
2. Add it to that folder's shelf file.
3. Add checks for it in `Tools/check`.
4. Work out its icon: `swiftc -O -j16 $(find Dotkit/Core -name '*.swift') Tools/bake/main.swift -o /tmp/dotkit-bake && /tmp/dotkit-bake`

## Where things are

- `Dotkit/Core/Kit`: what a tool is (`Tool.swift`), and how the dots are drawn (`DotArt.swift`, `DotFont.swift`)
- `Dotkit/Core/<shelf>`: the tools
- `Dotkit/UI`: the window: first page, the two kinds of tool page, and the tools with a page of their own
- `Dotkit/App`: the app, the command (`Command.swift`) and the AI server (`Agents.swift`)
- `Tools`: checks, a sheet of every icon, the icon bake and the app icon
- `Vendor`: the sources of LAME and libwebp, unchanged, and the script that builds them

## What it does not do

- Download videos from websites.
- Open a packed RAR for certain: only ones made by hand could be tried, as nothing on a Mac makes them.
- Lock a PDF with an accent or an emoji in its password while printing or copying is switched off. The Mac's own PDF reader would not open it.
- Write out speech in a language your Mac has no speech model for.
- Record the screen on macOS 14. That needs macOS 15.

## Licence

Dotkit is MIT. See `LICENSE`.

Two libraries come inside the app, each under its own licence, with their sources in `Vendor`:

- LAME 3.100, which writes MP3: LGPL. It is a separate library in the app, `libmp3lame.dylib`, so you can put your own build in its place.
- libwebp 1.6.0, which writes WebP: BSD.
