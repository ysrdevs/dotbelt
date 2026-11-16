import Foundation

/// The tools on this shelf, in the order they are shown. To add one, write its file in this folder and
/// add it here.
enum PDFShelf {
    static let tools: [Tool] = [
        MergePDF(),
        CompressPDF(),
        SplitPDF(),
        ImagesToPDF(),
        DocumentsToPDF(),
        PDFToImages(),
        ExtractPages(),
        RotatePDF(),
        CropPDF(),
        MakeSearchable(),
        RedactPDF(),
        NumberPages(),
        WatermarkPDF(),
        ProtectPDF(),
        UnlockPDF(),
    ]
}
