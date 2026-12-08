import Foundation

/// Apple headphones Timbre can control, recognised by their Bluetooth product ID.
public struct AirPodsModel: Equatable, Sendable {
    public let productID: UInt16
    public let name: String
    /// Has noise cancellation and transparency.
    public let hasNoiseControl: Bool
    /// Also has Adaptive, which blends the two by itself.
    public let hasAdaptive: Bool

    /// Apple's Bluetooth vendor ID.
    public static let vendorID: UInt16 = 0x004c

    public static let known: [AirPodsModel] = [
        AirPodsModel(productID: 0x2002, name: "AirPods", hasNoiseControl: false, hasAdaptive: false),
        AirPodsModel(productID: 0x200f, name: "AirPods (2nd generation)", hasNoiseControl: false, hasAdaptive: false),
        AirPodsModel(productID: 0x2013, name: "AirPods (3rd generation)", hasNoiseControl: false, hasAdaptive: false),
        AirPodsModel(productID: 0x2019, name: "AirPods 4", hasNoiseControl: false, hasAdaptive: false),
        AirPodsModel(productID: 0x201b, name: "AirPods 4", hasNoiseControl: true, hasAdaptive: true),
        AirPodsModel(productID: 0x200e, name: "AirPods Pro", hasNoiseControl: true, hasAdaptive: false),
        AirPodsModel(productID: 0x2014, name: "AirPods Pro 2", hasNoiseControl: true, hasAdaptive: true),
        AirPodsModel(productID: 0x2024, name: "AirPods Pro 2", hasNoiseControl: true, hasAdaptive: true),
        AirPodsModel(productID: 0x2027, name: "AirPods Pro 3", hasNoiseControl: true, hasAdaptive: true),
        AirPodsModel(productID: 0x200a, name: "AirPods Max", hasNoiseControl: true, hasAdaptive: false),
        AirPodsModel(productID: 0x201f, name: "AirPods Max", hasNoiseControl: true, hasAdaptive: false),
    ]

    public static func identify(vendor: UInt16, product: UInt16) -> AirPodsModel? {
        guard vendor == vendorID else { return nil }
        return known.first { $0.productID == product }
    }

    /// The listening modes this model offers, in the order Timbre lists them.
    public var listeningModes: [AirPodsListeningMode] {
        guard hasNoiseControl else { return [] }
        return hasAdaptive ? [.noiseCancellation, .transparency, .adaptive, .off] : [.noiseCancellation, .transparency, .off]
    }
}
