import Foundation

/// Whether a microphone input format can be tapped. A device or simulator without a usable
/// input reports 0 Hz / 0 channels, and installing an AVAudioEngine tap on that format raises an
/// Objective-C exception that aborts the app (seen in the iOS 27.3 simulator, Dec 17 2026).
public enum AudioInputCheck {
    public static func isUsable(sampleRate: Double, channelCount: UInt32, inputAvailable: Bool = true) -> Bool {
        inputAvailable && sampleRate.isFinite && sampleRate > 0 && channelCount > 0
    }
}
