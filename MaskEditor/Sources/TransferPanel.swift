import SwiftUI
import UIKit

struct TransferPanel: View {
    @ObservedObject var server: TransferServer
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label("File server on iPad", systemImage: "wifi.router.fill")
                        .font(.title2.weight(.semibold))
                    Text("Computer and iPad must be on the same Wi-Fi network. Open the address on Mac or Windows, enter the PIN and transfer PNG files.")
                        .foregroundStyle(.secondary)
                    if let message = server.errorMessage {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                    if server.running {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("ADDRESS FOR COMPUTER")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(server.address ?? "No Wi-Fi address. Check your network connection.")
                                .font(.system(.title3, design: .monospaced).weight(.semibold))
                                .textSelection(.enabled)
                            if let url = server.address {
                                Button {
                                    UIPasteboard.general.string = url
                                    copied = true
                                } label: {
                                    Label(copied ? "Address copied" : "Copy address", systemImage: "doc.on.doc")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))

                        VStack(alignment: .leading, spacing: 5) {
                            Text("PAIRING PIN")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(server.pairingPIN ?? "——————")
                                .font(.system(size: 44, weight: .bold, design: .monospaced))
                                .tracking(5)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        ProgressView("Starting server…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Label("When finished, tap Done. The app will rescan the library for IMAGE/MASK pairs.", systemImage: "arrow.left.arrow.right")
                        .font(.subheadline)
                    Label("You can edit offline. The server is only needed for the next transfer.", systemImage: "pencil.tip")
                        .font(.subheadline)
                    Label("Keep MaskEditor open during transfer. The server stops when you close this window or background the app.", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(22)
                .frame(maxWidth: 700, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("File transfer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { server.start() }
            .onDisappear { server.stop() }
        }
    }
}
