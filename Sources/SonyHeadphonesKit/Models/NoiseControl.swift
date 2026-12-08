import Foundation

/// Which company's headphones are being controlled.
public enum HeadphonesBrand: Sendable {
    case sony, apple
}

/// Noise control, the same choice on Sony and Apple headphones under different names.
public enum NoiseControlMode: Hashable, Sendable {
    case noiseCancelling
    /// Sony's Ambient sound, Apple's Transparency.
    case ambient
    /// Apple's Adaptive, which blends noise cancelling and transparency by itself.
    case adaptive
    case off
}
