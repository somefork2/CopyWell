import Vision
import AppKit
import Foundation

actor OCRService {
    static let shared = OCRService()

    /// Vision's request handler is synchronous by nature. A macOS Service has to
    /// answer on the spot, so this path exists for it; everything else uses the
    /// async wrapper below and stays off the main thread.
    nonisolated static func recognizeSynchronously(in imageData: Data, languages: [String]? = nil) -> String? {
        guard let image = NSImage(data: imageData),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let cgImage = bitmap.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if let languages { request.recognitionLanguages = languages }
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let results = request.results else { return nil }

        let text = results
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    /// Runs on the actor, so off the main thread, and without a completion
    /// handler. When `perform` fails, Vision also reports the failure to the
    /// handler — a continuation resumed from both places was resumed twice,
    /// and Swift ends the process for that. Reading the results after
    /// `perform` leaves one way out.
    func recognizeText(in imageData: Data) async -> String? {
        Self.recognizeSynchronously(in: imageData, languages: Self.languages)
    }

    private static let languages = ["en-US", "ru-RU", "uk-UA", "de-DE", "fr-FR", "es-ES", "ja-JP", "zh-Hans", "ko-KR"]
}
