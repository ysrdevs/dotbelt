import Foundation

/// The tools on this shelf, in the order they are shown. To add one, write its file in this folder and
/// add it here.
enum MediaShelf {
    static let tools: [Tool] = [
        CompressVideo(),
        ConvertVideo(),
        TrimVideo(),
        VideoToGIF(),
        CropVideo(),
        RotateVideo(),
        MergeVideos(),
        MuteVideo(),
        ExtractAudio(),
        Transcribe(),
        ChangeSpeed(),
        VideoFrames(),
        GIFToVideo(),
        ConvertAudio(),
        TrimAudio(),
    ]
}
