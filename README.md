# Dotkit

48 small tools for the Mac in one app. Free and open source.

![The first page](docs/home.png)

![Compress PDF after a run](docs/compress-pdf.png)

- Everything happens on your Mac. Nothing is uploaded. There is no account, no tracking and no licence key.
- Your originals are not changed. New files go into a folder you choose (`Downloads/Dotkit` to begin with). Two tools are the exception and say so on their page: Batch Rename, which can be undone, and Find Duplicates, which moves copies to the Trash when you tell it to.
- Only what macOS already has is used. Nothing is downloaded or installed.

Needs macOS 14 or later.

## The tools

**Images:** Compress Images, Convert Images, Resize Images, Remove Background, Rotate & Flip, Remove Metadata, Colour Picker

**PDF:** Merge PDFs, Compress PDF, Split PDF, Images to PDF, PDF to Images, Extract Pages, Rotate PDF, Add Password, Remove Password

**Video & Audio:** Compress Video, Convert Video, Video to GIF, Merge Videos, Mute Video, Extract Audio, Change Speed, Convert Audio

**Text:** Extract Text (from pictures, scans and PDFs), Word Counter, Case Converter, Sort Lines

**Files:** Zip, Unzip, File Checksum, QR Code, Batch Rename, Find Duplicates

**Mac:** Keep Awake, Speed Test

**Developer:** JSON Formatter, Diff Checker, Base64, URL Encode, Regex Tester, JWT Decoder, Timestamp Converter, Hash Generator, Password Generator, UUID Generator, CSV to JSON, Clean Links

## Using it

Drop files on a tool. Or drop them anywhere on the first page and pick from the tools that take them. Type to search, press Return to open the first match, and Esc to go back. A tool keeps your files and settings while you use another.

### From Terminal

The app's own program is also a command:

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
echo '{"a":1}' | /Applications/Dotkit.app/Contents/MacOS/Dotkit json-formatter --indent=4
```

### From AI apps

Dotkit can serve its tools to apps that speak the Model Context Protocol, such as Claude, Cursor and VS Code. Add this to the app's MCP settings:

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

Then ask in plain words: "compress the videos on my Desktop", "merge these PDFs". The work is done on your Mac. The tools that rename or remove files are not offered this way.

## Build

Xcode 16 or later.

```bash
xcodebuild -project Dotkit.xcodeproj -scheme Dotkit -configuration Release build
```

## Check

Every tool is run with no app on files made up for the purpose, and what comes out is read back. Nothing outside the folder you give is touched.

```bash
swiftc -O -j16 $(find Dotkit/Core -name '*.swift') Tools/check/*.swift -o /tmp/dotkit-check && /tmp/dotkit-check /tmp/dotkit-check-files
```

The app can also take a picture of itself with a tool open and files in it. The switches are listed in `Dotkit/App/AppDelegate.swift`.

## Adding a tool

A tool is one file. It says what it is called, what it takes and what settings it has, and has one function that does the work. The window, the command and the AI server all read that.

1. Write the file in the right folder of `Dotkit/Core`. `Images/CompressImages.swift` is a short example for files, `Developer/JSONFormatter.swift` for text.
2. Add it to that folder's shelf file.
3. Add checks for it in `Tools/check`.

## Where things are

- `Dotkit/Core/Kit`: what a tool is (`Tool.swift`), and how the dots are drawn (`DotArt.swift`, `DotFont.swift`)
- `Dotkit/Core/<shelf>`: the tools
- `Dotkit/UI`: the window: home page, the two kinds of tool page, and the tools with a page of their own
- `Dotkit/App`: the app, the command (`Command.swift`) and the AI server (`Agents.swift`)
- `Tools`: checks, a sheet of every icon, and the app icon

## What it does not do

- Write MP3 or WebP files. macOS can read them but not write them.
- Download videos from websites.
- Open a packed RAR for certain: only ones made by hand could be tried, as nothing on a Mac makes them.
- Lock a PDF with an accent or an emoji in its password while printing or copying is switched off. The Mac's own PDF reader would not open it.

## Licence

MIT. See `LICENSE`.
