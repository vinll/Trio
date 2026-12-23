import AppKit
import Vision

final class OCRService {
    /// One at a time: a request made while the model is still being prepared waits for it.
    private static let queue = DispatchQueue(label: "app.volumemixer.ocr", qos: .userInitiated)

    /// False until the recognition model has been used once since launch. Main thread only.
    private(set) static var isReady = false

    /// The first recognition after installing the app or updating macOS makes the system compile
    /// the model for this Mac, which takes about 25 seconds. Do that ahead of time.
    /// Afterwards the compiled model is cached and this takes a fraction of a second.
    static func prepare() {
        // Needs real text: on an empty image only the text detector would be loaded.
        let size = CGSize(width: 320, height: 80)
        let sample = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("文字识别 Text" as NSString).draw(at: CGPoint(x: 16, y: 20), withAttributes: [
                .font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.black])
            return true
        }
        guard let image = sample.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        recognizeDocument(in: image, selectionLocalRect: CGRect(origin: .zero, size: size)) { _ in }
    }

    static func recognizeDocument(
        in cgImage: CGImage,
        selectionLocalRect: CGRect,
        completion: @escaping (Result<OCRDocument, Error>) -> Void
    ) {
        queue.async {
            let request = VNRecognizeTextRequest { request, error in
                if let error = error {
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }

                let observations = (request.results as? [VNRecognizedTextObservation]) ?? []

                struct RawLine {
                    let text: String
                    let lineRect: CGRect
                    let charRects: [(Character, CGRect)]
                }

                var rawLines: [RawLine] = []

                for obs in observations {
                    guard let top = obs.topCandidates(1).first else { continue }
                    let rawStr = top.string
                    let trimmed = rawStr.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }

                    let lineBB = obs.boundingBox
                    let lineLocalRect = CGRect(
                        x: selectionLocalRect.origin.x + lineBB.origin.x * selectionLocalRect.width,
                        y: selectionLocalRect.origin.y + lineBB.origin.y * selectionLocalRect.height,
                        width: lineBB.width * selectionLocalRect.width,
                        height: lineBB.height * selectionLocalRect.height
                    )

                    let charCount = rawStr.count
                    var pairs: [(Character, CGRect)] = []
                    pairs.reserveCapacity(charCount)

                    var idx = rawStr.startIndex
                    var pos = 0
                    while idx < rawStr.endIndex {
                        let next = rawStr.index(after: idx)
                        let ch = rawStr[idx]
                        var charRect: CGRect?

                        if let rectObs = try? top.boundingBox(for: idx..<next) {
                            let bb = rectObs.boundingBox
                            let r = CGRect(
                                x: selectionLocalRect.origin.x + bb.origin.x * selectionLocalRect.width,
                                y: selectionLocalRect.origin.y + bb.origin.y * selectionLocalRect.height,
                                width: bb.width * selectionLocalRect.width,
                                height: bb.height * selectionLocalRect.height
                            )
                            if r.width > 0.5 && r.height > 0.5 {
                                charRect = r
                            }
                        }

                        // Fallback proportional slice for spaces or empty glyph boxes
                        if charRect == nil {
                            let avgW = lineLocalRect.width / CGFloat(max(1, charCount))
                            let x = lineLocalRect.minX + avgW * CGFloat(pos)
                            charRect = CGRect(x: x, y: lineLocalRect.minY, width: max(3, avgW), height: lineLocalRect.height)
                        }

                        pairs.append((ch, charRect!))
                        idx = next
                        pos += 1
                    }

                    rawLines.append(RawLine(text: rawStr, lineRect: lineLocalRect, charRects: pairs))
                }

                // Sort reading order: top-to-bottom (higher midY first in Cocoa), left-to-right on same row
                rawLines.sort { a, b in
                    let minH = min(a.lineRect.height, b.lineRect.height)
                    let rowTolerance = max(8, minH * 0.55)
                    if abs(a.lineRect.midY - b.lineRect.midY) > rowTolerance {
                        return a.lineRect.midY > b.lineRect.midY
                    }
                    return a.lineRect.minX < b.lineRect.minX
                }

                var finalLines: [OCRLine] = []
                var finalChars: [OCRChar] = []
                finalLines.reserveCapacity(rawLines.count)

                for (lineIdx, raw) in rawLines.enumerated() {
                    let start = finalChars.count
                    for (ch, rect) in raw.charRects {
                        finalChars.append(OCRChar(character: ch, lineIndex: lineIdx, localRect: rect))
                    }
                    let end = finalChars.count - 1
                    if end >= start {
                        finalLines.append(OCRLine(
                            lineIndex: lineIdx,
                            text: raw.text,
                            localRect: raw.lineRect,
                            charStartIndex: start,
                            charEndIndex: end
                        ))
                    }
                }

                let doc = OCRDocument(lines: finalLines, chars: finalChars)
                DispatchQueue.main.async {
                    isReady = true
                    completion(.success(doc))
                }
            }

            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }
}
