// Preserve an already-valid Home frame rather than asking AppKit to relocate it
// using the autosave string's historical display metadata. — GPT-6.1 Sol
import Foundation

enum SavedWindowFrame {
    static func exact(_ saved: String, visibleFrames: [CGRect]) -> CGRect? {
        let parts = saved.split(whereSeparator: \.isWhitespace).prefix(4).compactMap { Double($0) }
        guard parts.count == 4, parts.allSatisfy(\.isFinite), parts[2] > 0, parts[3] > 0 else { return nil }
        let frame = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
        return visibleFrames.contains(where: { $0.contains(frame) }) ? frame : nil
    }
}
