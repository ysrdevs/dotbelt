import AVFoundation
import UniformTypeIdentifiers

/// Saves the sound of a video as a sound file of its own.
struct ExtractAudio: EachFileTool {
    let info = ToolInfo(
        id: "extract-audio", name: "Extract Audio", summary: "Save the sound of a video as a sound file.",
        group: .media, symbol: "music.note", words: ["sound", "music", "soundtrack", "m4a", "wav", "rip", "audio only"]
    )
    let accepts: [UTType] = [.movie]
    let verb = "Extract"
    let link = "from"
    /// Mostly reading and writing the disk.
    let lanes = 4
    let doing = "Extracting"
    let options = [
        Option(
            key: "format", label: "Save as",
            kind: .pick([("m4a", "M4A")] + (MP3File.available ? [("mp3", "MP3")] : []) + [("wav", "WAV")]), start: "m4a",
            hint: "M4A is small, and loses nothing when the video's sound is already AAC. WAV is large and plays anywhere."
        ),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let sound = try Soundtrack.open(input, unreadable: Movie.unreadable, silent: "This video has no sound.")
        var work = Recode(asset: sound.asset, length: sound.range.end)
        if job.settings["format"] == "mp3", MP3File.available {
            let place = job.place(like: input, "mp3")
            try SoundCut(sound: sound, range: sound.range).saveMP3(to: place, kbps: sound.channels > 1 ? 192 : 128, job)
            return Output(source: input, file: place)
        }
        if job.settings["format"] == "wav" {
            work.audio = .mix([sound.track], form: Recode.Form.wav(for: sound))
            let place = job.place(like: input, "wav")
            try work.save(to: place, as: .wav, job)
            return Output(source: input, file: place)
        }
        let place = job.place(like: input, "m4a")
        if sound.isAAC, Recode.holds(.m4a, sound.format, .audio, at: place) {
            work.audio = .copy(sound.track, sound.format)
        } else {
            work.audio = .mix([sound.track], form: Recode.Form.aac(
                rate: sound.rate, channels: sound.channels, bits: sound.channels > 1 ? 256_000 : 128_000
            ))
        }
        try work.save(to: place, as: .m4a, job)
        return Output(source: input, file: place)
    }
}
