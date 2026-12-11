import ExcerptExport
import Foundation

extension VisionTextRecognizer {
    /// The app's recognizer, used by Capture Text and the editor alike: it falls back to a child
    /// process when this process's Vision model handles break.
    static let app = VisionTextRecognizer(child: Bundle.main.executableURL)
}
