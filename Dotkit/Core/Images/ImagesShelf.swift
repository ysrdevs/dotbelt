import Foundation

/// The tools on this shelf, in the order they are shown. To add one, write its file in this folder and
/// add it here.
enum ImagesShelf {
    static let tools: [Tool] = [
        CompressImages(),
        ConvertImages(),
        ResizeImages(),
        ImagesToGIF(),
        CropImages(),
        RemoveBackground(),
        RotateImages(),
        WatermarkImages(),
        BeautifyScreenshot(),
        BlurFaces(),
        RemoveMetadata(),
        MakeIcons(),
    ]
}
