import SwiftUI
import TimbreDesign

/// A four-step welcome shown once after the launch animation: the tabs, Effects,
/// the spatial map, and the menu bar shortcut. Reopen it from the ⋯ menu.
struct TutorialCard: View {
    let done: () -> Void
    /// Called with each step as it appears, so the window can show the matching feature.
    var onStep: (Int) -> Void = { _ in }
    @State private var step = 0
    /// Whether the menu bar popup could be opened for the last step.
    @State private var opened = true
    private let ink = Palette.ink

    private struct Page { let symbol: String; let title: String; let text: String }
    private let pages = [
        Page(symbol: "slider.horizontal.3", title: "Everything at hand",
             text: "Volume and noise cancelling sit under your headphones, beside buttons that start YouTube Music, Music or Spotify. Equalizer, Effects (bass, reverb and pitch) and Spatial (3D sound) are in the tabs."),
        Page(symbol: "sparkles", title: "Shape your sound",
             text: "In Effects, add clean bass, a room or concert-hall reverb, and raise or lower the pitch, for anything your Mac plays."),
        Page(symbol: "dot.radiowaves.left.and.right", title: "Put the music anywhere",
             text: "In Spatial, drag the ♪ around your head: in front, behind, left, right, near or far. Or tap Orbit and let it circle you."),
        Page(symbol: "headphones", title: "Also in your menu bar",
             text: "Click the headphones icon in your menu bar for quick controls, even with this window closed."),
    ]

    var body: some View {
        let page = pages[step]
        VStack(spacing: 14) {
            Image(systemName: page.symbol)
                .font(.system(size: 22, weight: .medium))
                .frame(width: 52, height: 52)
                .foregroundStyle(.white)
                .background(ink, in: Circle())
                .id(step)
                .transition(.scale.combined(with: .opacity))
            Text(page.title).font(.system(size: 17, weight: .semibold))
            Text(step < pages.count - 1 ? page.text
                 : page.text + (opened ? " It’s open now, at the top of your screen." : " If you don’t see it, click « in the menu bar, or turn on Timbre in System Settings → Menu Bar.")).font(.system(size: 12)).inkText(0.7)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300)
            HStack(spacing: 6) {
                ForEach(pages.indices, id: \.self) { index in
                    Capsule().fill(index == step ? ink : ink.opacity(0.18)).frame(width: index == step ? 16 : 6, height: 6)
                }
            }
            HStack {
                Button("Skip", action: finish).buttonStyle(.plain).font(.system(size: 12)).inkText(0.55)
                    .opacity(step < pages.count - 1 ? 1 : 0)
                Spacer()
                Button(step < pages.count - 1 ? "Next" : "Got it") {
                    if step < pages.count - 1 { step += 1 } else { finish() }
                }
                .buttonStyle(.glassProminent).tint(ink).keyboardShortcut(.defaultAction)
            }
            .frame(width: 300)
        }
        .padding(24)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .foregroundStyle(ink)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: step)
        .onAppear { onStep(0) }
        .onChange(of: step) { _, newStep in
            onStep(newStep)
            // Show the real thing: open the menu bar popup on the last step.
            if newStep == pages.count - 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { opened = StatusBarController.shared?.show() ?? false }
            }
        }
    }

    private func finish() {
        StatusBarController.shared?.close()
        done()
    }
}
