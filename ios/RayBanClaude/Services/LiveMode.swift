import SwiftUI
import UIKit

/// Spoken commands for live mode. Anything else goes to Claude as usual.
enum LiveCommand: Equatable {
    case start
    case stop
    case watch(String)
    case stopWatching

    private static let startPhrases = [
        "live mode on", "start live mode", "turn on live mode", "enable live mode", "go live", "live mode start",
    ]
    private static let stopPhrases = [
        "live mode off", "stop live mode", "turn off live mode", "end live mode", "exit live mode", "disable live mode", "stop live",
    ]
    private static let stopWatchingPhrases = ["stop watching", "stop looking for", "cancel the watch", "never mind the watch"]
    /// Always start watching (and live mode with it)
    private static let watchPrefixes = ["watch out for ", "watch for ", "keep an eye out for ", "keep an eye on ", "keep watching for "]
    /// Only while live mode is on – otherwise "tell me when the game is" would start the camera
    private static let livePrefixes = ["tell me when ", "tell me if ", "let me know when ", "let me know if ", "alert me when ", "warn me when "]

    static func parse(_ text: String, isLive: Bool) -> LiveCommand? {
        let spoken = text.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: "life mode", with: "live mode") // common mishearing
        if stopWatchingPhrases.contains(where: { spoken.hasPrefix($0) }) { return .stopWatching }
        if matches(stopPhrases, spoken) { return .stop }
        if spoken == "live mode" { return isLive ? .stop : .start }
        if matches(startPhrases, spoken) { return .start }
        for prefix in watchPrefixes + (isLive ? livePrefixes : []) where spoken.hasPrefix(prefix) {
            let goal = String(spoken.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return goal.isEmpty ? nil : .watch(goal)
        }
        return nil
    }

    /// Short commands only – "how do I go live on Instagram" is a question for Claude
    private static func matches(_ phrases: [String], _ spoken: String) -> Bool {
        phrases.contains { phrase in
            spoken.hasPrefix(phrase) && spoken.split(separator: " ").count <= phrase.split(separator: " ").count + 2
        }
    }
}

/// Puts the last few seconds of live view into one picture: newest frame large on the left,
/// up to three older frames stacked on the right. One picture means nothing changes on the PC.
enum LiveSheet {
    static let maxFrames = 4
    private static let mainWidth: CGFloat = 756
    private static let jpegQuality: CGFloat = 0.8

    /// `frames` oldest first
    static func compose(_ frames: [Data]) -> Data? {
        let images = frames.suffix(maxFrames).compactMap { UIImage(data: $0) }
        guard let newest = images.last, newest.size.width > 0, newest.size.height > 0 else { return nil }
        let older = Array(images.dropLast())
        let mainHeight = (mainWidth * newest.size.height / newest.size.width).rounded()
        let sideWidth = older.isEmpty ? 0 : (mainWidth / 3).rounded()
        let sideHeight = (mainHeight / 3).rounded(.down)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: mainWidth + sideWidth, height: mainHeight), format: format)
        return renderer.jpegData(withCompressionQuality: jpegQuality) { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: mainWidth + sideWidth, height: mainHeight))
            newest.draw(in: CGRect(x: 0, y: 0, width: mainWidth, height: mainHeight))
            for (index, image) in older.enumerated() {
                guard image.size.width > 0, image.size.height > 0 else { continue }
                let scale = min(sideWidth / image.size.width, sideHeight / image.size.height)
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: mainWidth + (sideWidth - size.width) / 2,
                                      y: CGFloat(index) * sideHeight + (sideHeight - size.height) / 2,
                                      width: size.width, height: size.height))
            }
        }
    }
}

/// Switch and status for live mode, above the message field
struct LiveBar: View {
    @ObservedObject var rayBanManager: RayBanManager
    let watchGoal: String?
    let onToggle: () -> Void

    /// Only "live" once a picture has actually arrived
    private var hasPicture: Bool { rayBanManager.isRunning && rayBanManager.latestImage != nil }

    private var color: Color {
        guard rayBanManager.liveMode else { return .hudMuted }
        return hasPicture ? .hudBad : .hudWarn
    }

    private var label: String {
        guard rayBanManager.liveMode else { return "Go live" }
        guard hasPicture else { return "Live starting …" }
        return watchGoal.map { "Watching: \($0)" } ?? "Live – tap to stop"
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 8, height: 8).shadow(color: color, radius: 4)
                Text(label)
                    .font(.hudMono(11, weight: .semibold))
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: rayBanManager.liveMode ? "stop.fill" : "video.fill").font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(rayBanManager.liveMode ? Color.hudInk : Color.hudMuted)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .hudPanel(border: rayBanManager.liveMode ? color : .hudLineStrong)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rayBanManager.liveMode ? "Stop live mode" : "Start live mode")
    }
}
