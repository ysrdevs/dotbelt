import AVFoundation
import ImageIO

/// What a sound file says about itself: its title, who made it, the cover picture and the rest. It is
/// read from any kind of sound file macOS understands, and written as the note an MP3 opens with (an
/// ID3 tag, version 2.3, the kind that players old and new all read).
struct SongDetails: Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var albumArtist: String?
    var composer: String?
    var genre: String?
    /// Four figures.
    var year: String?
    /// "3", or "3/12" for the third of twelve.
    var track: String?
    var disc: String?
    var comment: String?
    var lyrics: String?
    var copyright: String?
    /// The cover, as a JPEG or a PNG.
    var cover: Data?

    var isEmpty: Bool { self == SongDetails() }

    // MARK: Reading

    /// The details of a sound or video file. Whatever is not there is left out.
    static func read(_ asset: AVAsset) async -> SongDetails {
        let all = (try? await asset.load(.metadata)) ?? []
        func items(_ names: [AVMetadataIdentifier]) -> [AVMetadataItem] {
            names.flatMap { AVMetadataItem.metadataItems(from: all, filteredByIdentifier: $0) }
        }
        func words(_ names: [AVMetadataIdentifier]) async -> String? {
            for item in items(names) {
                if let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
            }
            return nil
        }
        /// "3/12" from the way an M4A keeps it (a few bytes) or an MP3 does (already those words).
        func place(_ names: [AVMetadataIdentifier]) async -> String? {
            for item in items(names) {
                if let text = try? await item.load(.stringValue), text.first?.isNumber == true {
                    return text.trimmingCharacters(in: .whitespaces)
                }
                if let bytes = try? await item.load(.dataValue), bytes.count >= 4 {
                    let raw = [UInt8](bytes)
                    let which = Int(raw[2]) << 8 | Int(raw[3]), of = raw.count >= 6 ? Int(raw[4]) << 8 | Int(raw[5]) : 0
                    if which > 0 { return of > 0 ? "\(which)/\(of)" : "\(which)" }
                }
                if let number = try? await item.load(.numberValue), number.intValue > 0 { return "\(number.intValue)" }
            }
            return nil
        }

        /// A detail of a FLAC or Ogg file, which name theirs in words.
        func named(_ name: String) -> AVMetadataIdentifier { AVMetadataIdentifier("vorb/" + name) }

        var found = SongDetails()
        found.title = await words([.commonIdentifierTitle])
        found.artist = await words([.commonIdentifierArtist])
        found.album = await words([.commonIdentifierAlbumName])
        found.albumArtist = await words([.iTunesMetadataAlbumArtist, .id3MetadataBand, named("ALBUMARTIST"), named("ALBUM ARTIST")])
        found.composer = await words([.iTunesMetadataComposer, .id3MetadataComposer, named("COMPOSER")])
        found.genre = await words([.iTunesMetadataUserGenre, .id3MetadataContentType, .quickTimeMetadataGenre, named("GENRE"), .commonIdentifierType])
        if found.genre == nil {
            // An M4A can name its kind of music by a number from the old list every player knows.
            for item in items([.iTunesMetadataPredefinedGenre]) {
                var number = (try? await item.load(.numberValue))?.intValue ?? 0
                if number == 0, let bytes = try? await item.load(.dataValue), bytes.count >= 2 {
                    number = Int(bytes[bytes.startIndex]) << 8 | Int(bytes[bytes.startIndex + 1])
                }
                if number >= 1, number <= SongDetails.kinds.count { found.genre = SongDetails.kinds[number - 1] }
            }
        } else if let named = found.genre, let number = Int(named.trimmingCharacters(in: CharacterSet(charactersIn: "()"))),
                  number >= 0, number < SongDetails.kinds.count {
            // An MP3 can too: "(17)" or "17".
            found.genre = SongDetails.kinds[number]
        }
        if let date = await words([.commonIdentifierCreationDate, .iTunesMetadataReleaseDate, .id3MetadataYear, .id3MetadataRecordingTime, .id3MetadataDate, named("DATE"), named("YEAR")]),
           let figures = date.range(of: "[0-9]{4}", options: .regularExpression) {
            found.year = String(date[figures])
        }
        found.track = await place([.iTunesMetadataTrackNumber, .id3MetadataTrackNumber, named("TRACKNUMBER")])
        found.disc = await place([.iTunesMetadataDiscNumber, .id3MetadataPartOfASet, named("DISCNUMBER")])
        // A FLAC keeps "the third" and "of twelve" apart.
        if let track = found.track, !track.contains("/"), let of = await words([named("TRACKTOTAL"), named("TOTALTRACKS")]), Int(of) ?? 0 > 0 {
            found.track = track + "/" + of
        }
        if let disc = found.disc, !disc.contains("/"), let of = await words([named("DISCTOTAL"), named("TOTALDISCS")]), Int(of) ?? 0 > 0 {
            found.disc = disc + "/" + of
        }
        found.comment = await words([.iTunesMetadataUserComment, .id3MetadataComments, named("COMMENT"), named("DESCRIPTION"), .commonIdentifierDescription])
        found.lyrics = await words([.iTunesMetadataLyrics, .id3MetadataUnsynchronizedLyric, named("LYRICS")])
        found.copyright = await words([.commonIdentifierCopyrights, named("COPYRIGHT")])
        for item in items([.commonIdentifierArtwork]) {
            if let bytes = try? await item.load(.dataValue), let picture = SongDetails.cover(from: bytes) {
                found.cover = picture
                break
            }
        }
        return found
    }

    /// A cover picture as a JPEG or PNG, which is what an MP3 can hold. Any other kind of picture is
    /// saved again as a JPEG. Nil if it is no picture at all.
    private static func cover(from bytes: Data) -> Data? {
        let start = [UInt8](bytes.prefix(4))
        if start.starts(with: [0xFF, 0xD8]) || start == [0x89, 0x50, 0x4E, 0x47] { return bytes }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let made = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(made, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(target) ? made as Data : nil
    }

    // MARK: Writing

    /// The details of `asset` ready to go into an M4A. Those already in the form an M4A or a video
    /// keeps them go across as they are. Those of an MP3 or a FLAC are in forms an M4A cannot hold,
    /// so they are put into its own. Call it from a background thread.
    static func forM4A(_ asset: AVAsset) -> [AVMetadataItem] {
        (try? Wait.on {
            let forms = try await asset.load(.availableMetadataFormats)
            if forms.isEmpty || forms.contains(where: { [.iTunesMetadata, .quickTimeMetadata, .quickTimeUserData, .isoUserData].contains($0) }) {
                return try await asset.load(.metadata)
            }
            return await SongDetails.read(asset).items
        }) ?? []
    }

    /// The details in the form an M4A keeps them, for a sound that came from another kind of file.
    var items: [AVMetadataItem] {
        var made: [AVMetadataItem] = []
        func add(_ name: AVMetadataIdentifier, _ value: (NSCopying & NSObjectProtocol)?, kind: CFString? = nil) {
            guard let value else { return }
            let item = AVMutableMetadataItem()
            item.identifier = name
            item.value = value
            if let kind { item.dataType = kind as String }
            made.append(item)
        }
        /// "3/12" as the few bytes an M4A keeps it in.
        func place(_ text: String?, long: Bool) -> NSData? {
            guard let text else { return nil }
            let parts = text.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            guard let which = parts.first, which > 0, which < 65536 else { return nil }
            let of = parts.count > 1 ? min(max(parts[1], 0), 65535) : 0
            let bytes = [0, 0, UInt8(which >> 8), UInt8(which & 0xFF), UInt8(of >> 8), UInt8(of & 0xFF)] + (long ? [0, 0] : [])
            return Data(bytes) as NSData
        }
        add(.iTunesMetadataSongName, title as NSString?)
        add(.iTunesMetadataArtist, artist as NSString?)
        add(.iTunesMetadataAlbum, album as NSString?)
        add(.iTunesMetadataAlbumArtist, albumArtist as NSString?)
        add(.iTunesMetadataComposer, composer as NSString?)
        add(.iTunesMetadataUserGenre, genre as NSString?)
        add(.iTunesMetadataReleaseDate, year as NSString?)
        add(.iTunesMetadataTrackNumber, place(track, long: true))
        add(.iTunesMetadataDiscNumber, place(disc, long: false))
        add(.iTunesMetadataUserComment, comment as NSString?)
        add(.iTunesMetadataLyrics, lyrics as NSString?)
        add(.iTunesMetadataCopyright, copyright as NSString?)
        if let cover {
            add(.iTunesMetadataCoverArt, cover as NSData, kind: cover.starts(with: [0x89, 0x50]) ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG)
        }
        return made
    }

    /// The details as the note that goes at the very start of an MP3. Empty when there are none.
    var tag: Data {
        var frames = Data()

        /// Words, as plain letters when they all are, and otherwise in the wide letters every player reads.
        func coded(_ text: String, ending: Bool = false) -> (kind: UInt8, bytes: Data) {
            if text.unicodeScalars.allSatisfy({ $0.value < 0x80 }) {
                return (0, Data(text.utf8) + (ending ? Data([0]) : Data()))
            }
            return (1, Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data()) + (ending ? Data([0, 0]) : Data()))
        }
        func frame(_ name: String, _ body: Data) {
            var size = UInt32(body.count).bigEndian
            frames.append(Data(name.utf8))
            frames.append(Data(bytes: &size, count: 4))
            frames.append(Data([0, 0]))
            frames.append(body)
        }
        func words(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            let text = coded(value)
            frame(name, Data([text.kind]) + text.bytes)
        }
        /// Longer writing, which says its language and has room for a heading that is left empty.
        func writing(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            let text = coded(value)
            let heading = text.kind == 0 ? Data([0]) : Data([0xFF, 0xFE, 0, 0])
            frame(name, Data([text.kind]) + Data("eng".utf8) + heading + text.bytes)
        }

        words("TIT2", title)
        words("TPE1", artist)
        words("TALB", album)
        words("TPE2", albumArtist)
        words("TCOM", composer)
        words("TCON", genre)
        words("TYER", year)
        words("TRCK", track)
        words("TPOS", disc)
        words("TCOP", copyright)
        writing("COMM", comment)
        writing("USLT", lyrics)
        if let cover, !cover.isEmpty {
            let kind = cover.starts(with: [0x89, 0x50]) ? "image/png" : "image/jpeg"
            // Plain letters, the kind of picture, "front cover", no caption, then the picture.
            frame("APIC", Data([0]) + Data(kind.utf8) + Data([0, 3, 0]) + cover)
        }
        // The note says how long it is in sevens of bits, which caps it at 256 MB.
        guard !frames.isEmpty, frames.count < 1 << 28 else { return Data() }
        let size = frames.count
        return Data("ID3".utf8) + Data([3, 0, 0, UInt8((size >> 21) & 0x7F), UInt8((size >> 14) & 0x7F), UInt8((size >> 7) & 0x7F), UInt8(size & 0x7F)]) + frames
    }

    /// The kinds of music the first MP3 players knew by number.
    static let kinds = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal", "New Age", "Oldies", "Other",
        "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack",
        "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game",
        "Sound Clip", "Gospel", "Noise", "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop",
        "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream",
        "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret",
        "New Wave", "Psychadelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical",
        "Rock & Roll", "Hard Rock",
    ]
}
