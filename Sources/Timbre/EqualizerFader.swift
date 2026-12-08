import AppKit
import SwiftUI
import TimbreDesign

/// A real vertical control keeps drawing, dragging and hit testing in the same bounds.
struct EqualizerFader: NSViewRepresentable {
    var value: Double
    var range: ClosedRange<Int> = -6...6
    var isEnabled: Bool
    var label: String
    var onChange: (Double) -> Void
    var onEditingChanged: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingSlider {
        let slider = TrackingSlider(value: value, minValue: Double(range.lowerBound), maxValue: Double(range.upperBound),
                                    target: context.coordinator,
                                    action: #selector(Coordinator.changed(_:)))
        slider.isVertical = true
        slider.isContinuous = true
        slider.controlSize = .small
        slider.numberOfTickMarks = range.count
        slider.allowsTickMarkValuesOnly = true
        slider.tickMarkPosition = .leading
        // Timbre's ink, like every other slider, instead of the system accent colour.
        slider.trackFillColor = NSColor(Palette.ink)
        slider.onEditingChanged = onEditingChanged
        return slider
    }

    func updateNSView(_ slider: TrackingSlider, context: Context) {
        context.coordinator.parent = self
        slider.onEditingChanged = onEditingChanged
        slider.isEnabled = isEnabled
        slider.minValue = Double(range.lowerBound)
        slider.maxValue = Double(range.upperBound)
        slider.numberOfTickMarks = range.count
        slider.setAccessibilityLabel(label)
        if !slider.isTracking { slider.doubleValue = value }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject {
        var parent: EqualizerFader
        init(_ parent: EqualizerFader) { self.parent = parent }
        @objc func changed(_ slider: TrackingSlider) {
            parent.onChange(slider.doubleValue.rounded())
            // Keyboard and accessibility changes do not enter mouse tracking.
            if !slider.isTracking { parent.onEditingChanged(false) }
        }
    }

    final class TrackingSlider: NSSlider {
        var isTracking = false
        var onEditingChanged: (Bool) -> Void = { _ in }
        override func mouseDown(with event: NSEvent) {
            isTracking = true
            onEditingChanged(true)
            super.mouseDown(with: event)
            isTracking = false
            onEditingChanged(false)
        }
    }
}
