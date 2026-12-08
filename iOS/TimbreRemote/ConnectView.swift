import SwiftUI
import TimbreDesign
import TimbreRemoteKit

/// Finds Macs running Timbre and pairs with one by comparing a six-digit code.
struct ConnectView: View {
    var client: RemoteClient
    private let ink = Palette.ink

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            HStack(spacing: 7) {
                Image(systemName: "waveform").textFont(15, .semibold).accessibilityHidden(true)
                Text("TIMBRE").textFont(13, .semibold).tracking(4)
            }
            switch client.phase {
            case .pairing(let macName, let code):
                pairing(macName: macName, code: code)
            case .connecting:
                ProgressView().controlSize(.large)
                Text(client.macStarting ? "Starting Timbre on \(client.pairedMac?.name ?? "your Mac")…"
                                        : "Connecting to \(client.pairedMac?.name ?? "your Mac")…")
                    .textFont(15).inkText(0.7).multilineTextAlignment(.center)
            default:
                searching
            }
            if let message = client.message {
                Text(message).textFont(13).foregroundStyle(Color(red: 0.55, green: 0.33, blue: 0.16)).multilineTextAlignment(.center).padding(.horizontal, 30)
                if message.contains("Local Network") {
                    Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                        .textFont(14, .medium)
                }
            }
            Spacer()
            Link("Privacy", destination: TimbreLinks.privacy).textFont(12).inkText(0.6)
        }
        .padding(24)
    }

    private var searching: some View {
        VStack(spacing: 16) {
            if let paired = client.pairedMac {
                Text("Looking for \(paired.name)…").textFont(15).inkText(0.7)
                ProgressView()
                Text("Open Timbre on your Mac and make sure iPhone Remote is on.")
                    .textFont(13).inkText(0.7).multilineTextAlignment(.center)
                Button("Pair with a Different Mac") { client.forget() }
                    .textFont(13, .medium).padding(.top, 8)
            } else {
                Text("Control Timbre on your Mac").textFont(22, .semibold)
                Text("On your Mac, open Timbre, click ⋯ and turn on iPhone Remote. Your Mac appears here.")
                    .textFont(14).inkText(0.7).multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 10) {
                        if client.found.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Searching your network…").textFont(14).inkText(0.7)
                            }
                            .frame(height: 54)
                        }
                        ForEach(client.found) { mac in
                            PillowChoice(selected: false, height: 54) { client.connect(to: mac) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "laptopcomputer").textFont(17).frame(width: 26).accessibilityHidden(true)
                                    Text(mac.name).textFont(15, .medium)
                                    Spacer()
                                    Text("Pair").textFont(13, .semibold).inkText(0.7)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 8)
                // The remote needs Timbre on a Mac; say where it comes from.
                VStack(spacing: 4) {
                    Text("Don’t have Timbre on your Mac?").textFont(13).inkText(0.7)
                    Link("Get Timbre for Mac (free, macOS 26)", destination: TimbreLinks.website).textFont(13, .semibold)
                }
                .multilineTextAlignment(.center).padding(.top, 14)
            }
        }
    }

    private func pairing(macName: String, code: String?) -> some View {
        VStack(spacing: 16) {
            Text("Pairing with \(macName)").textFont(20, .semibold)
            if let code {
                Text(code).textFont(44, .semibold, design: .rounded).monospacedDigit().tracking(2)
                    .padding(.horizontal, 28).padding(.vertical, 14)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                Text("Check that your Mac shows the same code, then click Allow on the Mac.")
                    .textFont(14).inkText(0.7).multilineTextAlignment(.center)
            } else {
                ProgressView()
            }
            Button("Cancel") { client.cancelPairing() }.textFont(14, .medium).padding(.top, 6)
        }
    }
}
