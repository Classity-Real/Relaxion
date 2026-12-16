import AVFoundation
import SwiftUI
import UIKit

/// First-run / disconnected screen. opencode's `/api/pair` flow is
/// designed around a QR code shown by `opencode service start` on the
/// user's computer, so scanning is the primary path; typing in a pairing
/// code plus the server's address is the fallback for when a camera isn't
/// practical.
struct PairingView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var mode: Mode = .scan
    @State private var manualHost = ""
    @State private var manualCode = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    private enum Mode { case scan, manual }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header

                Picker("Mode", selection: $mode) {
                    Text("Scan QR").tag(Mode.scan)
                    Text("Enter manually").tag(Mode.manual)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.top, 18)

                Group {
                    if mode == .scan {
                        QRScannerView { scanned in
                            Task { await redeem(scannedText: scanned, fallbackHost: nil) }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(Theme.separator, lineWidth: 1)
                        )
                        .padding(20)
                    } else {
                        manualForm
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.danger)
                        .padding(.horizontal, 20)
                }

                Spacer()
            }
            .background(Theme.background)
            .overlay {
                if isConnecting {
                    ProgressView("Connecting…")
                        .padding(20)
                        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.accentFill)
                    .frame(width: 30, height: 30)
                    .overlay {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                Text("Relaxion")
                    .font(Theme.Font.largeTitle)
                    .foregroundStyle(Theme.textPrimary)
            }
            Text("Pair with an opencode server to get started. On your computer, run `opencode service start` and scan the QR code it shows.")
                .font(Theme.Font.body)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
    }

    private var manualForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            fieldLabel("Server address")
            TextField("http://192.168.1.23:4096", text: $manualHost)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .padding(12)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))

            fieldLabel("Pairing code")
            TextField("From `opencode service start`", text: $manualCode)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .padding(12)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10))

            Button {
                Task { await redeem(scannedText: manualCode, fallbackHost: URL(string: manualHost)) }
            } label: {
                Text("Connect")
                    .font(.system(size: 15, weight: .bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
            }
            .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.white)
            .disabled(manualHost.isEmpty || manualCode.isEmpty)
            .opacity(manualHost.isEmpty || manualCode.isEmpty ? 0.5 : 1)
            .padding(.top, 6)
        }
        .padding(20)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.textTertiary)
            .tracking(0.6)
    }

    private func redeem(scannedText: String, fallbackHost: URL?) async {
        errorMessage = nil
        isConnecting = true
        defer { isConnecting = false }
        do {
            let connection = try await PairingService.redeem(scannedText: scannedText, fallbackHost: fallbackHost)
            environment.completePairing(connection)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Thin SwiftUI wrapper around `AVCaptureSession` for QR scanning. Kept
/// deliberately small: one delegate callback, no overlay chrome beyond
/// what `PairingView` draws around it.
struct QRScannerView: UIViewControllerRepresentable {
    var onScan: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let controller = ScannerViewController()
        controller.onScan = onScan
        return controller
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {}
}

final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScan: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var hasScanned = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSession()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [session] in session.startRunning() }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if session.isRunning { session.stopRunning() }
    }

    private func configureSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        self.previewLayer = preview
    }

    private var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !hasScanned,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = object.stringValue else { return }
        hasScanned = true
        onScan?(value)
    }
}
