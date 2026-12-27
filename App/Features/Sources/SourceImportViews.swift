import SwiftUI
import UIKit
import PhotosUI
import AVFoundation
import Vision
import VisionKit
import CoreImage
import ImageIO
import LegadoCore
import LegadoUI

// MARK: - 网络导入

/// 网络导入书源：使用原生 Form / TextField / List，成功导入后回调结果并关闭。
struct NetworkImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.legadoTheme) private var theme

    let onImport: @MainActor (URL) async throws -> SourceImportResult
    let onImported: @MainActor (SourceImportResult) -> Void

    @State private var urlText: String
    @State private var recentURLs: [String]
    @State private var isImporting = false
    @State private var errorMessage: String?
    @State private var importTask: Task<Void, Never>?

    private let history = SourceImportHistory()

    init(
        initialURL: String = "",
        onImport: @escaping @MainActor (URL) async throws -> SourceImportResult,
        onImported: @escaping @MainActor (SourceImportResult) -> Void
    ) {
        self.onImport = onImport
        self.onImported = onImported
        _urlText = State(initialValue: initialURL)
        _recentURLs = State(initialValue: SourceImportHistory().urls())
    }

    private var trimmedURL: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/bookSource.json", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(startImport)
                        .accessibilityIdentifier("sourceNetworkImport.url")
                    Button {
                        pasteFromClipboard()
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }
                    .accessibilityIdentifier("sourceNetworkImport.paste")
                } footer: {
                    Text("支持书源 JSON/JS 单文件链接，以及 legado://import/bookSource?src=... 链接。")
                }

                if !recentURLs.isEmpty {
                    Section("最近使用") {
                        ForEach(recentURLs, id: \.self) { url in
                            Button {
                                urlText = url
                                errorMessage = nil
                            } label: {
                                Text(url)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .foregroundStyle(theme.textPrimary)
                            }
                        }
                        Button("清空最近记录", role: .destructive) {
                            history.clear()
                            recentURLs = []
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(theme.accent)
                            .accessibilityIdentifier("sourceNetworkImport.error")
                    }
                }

                Section {
                    Button(action: startImport) {
                        HStack(spacing: 8) {
                            Spacer()
                            if isImporting {
                                ProgressView()
                                Text("正在导入…")
                            } else {
                                Text("导入")
                            }
                            Spacer()
                        }
                    }
                    .disabled(trimmedURL.isEmpty || isImporting)
                    .accessibilityIdentifier("sourceNetworkImport.import")
                }
            }
            .scrollContentBackground(.hidden)
            .listRowBackground(theme.surface)
            .background(theme.background.ignoresSafeArea())
            .navigationTitle("网络导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        importTask?.cancel()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("取消")
                    .accessibilityIdentifier("sourceNetworkImport.cancel")
                }
            }
        }
        .onDisappear {
            importTask?.cancel()
            importTask = nil
        }
    }

    private func pasteFromClipboard() {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            errorMessage = "剪贴板中没有可用的链接"
            return
        }
        urlText = text
        errorMessage = nil
    }

    private func startImport() {
        guard !isImporting else { return }
        errorMessage = nil
        let link: SourceImportLink
        do {
            link = try SourceImportLinkParser.parse(trimmedURL)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "链接格式不正确"
            return
        }
        guard case .remote(let url) = link else {
            errorMessage = "这是书源内容，请使用「粘贴JSON/JS导入」"
            return
        }
        isImporting = true
        importTask?.cancel()
        importTask = Task { @MainActor in
            do {
                let result = try await onImport(url)
                guard !Task.isCancelled else { return }
                history.record(url)
                recentURLs = history.urls()
                isImporting = false
                onImported(result)
                dismiss()
            } catch is CancellationError {
                isImporting = false
            } catch let error as LegadoError where error == .cancelled {
                isImporting = false
            } catch {
                isImporting = false
                errorMessage = "导入失败：\((error as? LegadoError)?.userMessage ?? error.localizedDescription)"
            }
        }
    }
}

// MARK: - 二维码导入

/// 二维码扫描：优先系统 VisionKit 相机扫码，不可用或拒权时支持从相册识别二维码图片。
struct SourceQRScannerView: View {
    @Environment(\.dismiss) private var dismiss
    let onResult: @MainActor (SourceImportLink) -> Void

    @State private var cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var scanningEnabled = true
    @State private var scannerUnavailableMessage: String?
    @State private var scanErrorMessage: String?
    @State private var showScanError = false
    @State private var photoItem: PhotosPickerItem?
    @State private var isDecodingPhoto = false
    @State private var photoErrorMessage: String?
    @State private var showPhotoError = false

    private var canUseCameraScanner: Bool {
        DataScannerViewController.isSupported && cameraStatus == .authorized && scannerUnavailableMessage == nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if canUseCameraScanner {
                    QRCodeScannerRepresentable(
                        isScanning: scanningEnabled,
                        onCode: handleScannedCode,
                        onUnavailable: { message in
                            scannerUnavailableMessage = message
                            scanningEnabled = false
                        }
                    )
                    .ignoresSafeArea()
                } else {
                    fallbackView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemGroupedBackground).ignoresSafeArea())
                }

                VStack {
                    Spacer()
                    PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                        Label(isDecodingPhoto ? "正在识别相册图片…" : "从相册选择二维码", systemImage: "photo.on.rectangle")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isDecodingPhoto)
                    .padding(.bottom, 24)
                    .accessibilityIdentifier("sourceQR.photoPicker")
                }
            }
            .navigationTitle("扫描二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("sourceQR.close")
                }
            }
        }
        .task { await prepareCamera() }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await decodePhoto(item) }
        }
        .alert("无法识别二维码", isPresented: $showScanError) {
            Button("继续扫描") { scanningEnabled = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text(scanErrorMessage ?? "")
        }
        .alert("无法识别图片", isPresented: $showPhotoError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(photoErrorMessage ?? "")
        }
    }

    @ViewBuilder
    private var fallbackView: some View {
        switch cameraStatus {
        case .notDetermined:
            ProgressView("正在请求相机权限…")
        case .denied, .restricted:
            ContentUnavailableView {
                Label("无法使用相机", systemImage: "camera.fill")
            } description: {
                Text("请在系统设置中允许访问相机以扫描二维码，或从相册选择二维码图片。")
            } actions: {
                Button("打开系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
        default:
            ContentUnavailableView {
                Label("当前设备不支持相机扫码", systemImage: "qrcode.viewfinder")
            } description: {
                Text(scannerUnavailableMessage ?? "可以使用相册中的二维码图片，或改用网络导入。")
            }
        }
    }

    private func prepareCamera() async {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            cameraStatus = granted ? .authorized : .denied
        } else {
            cameraStatus = status
        }
    }

    private func handleScannedCode(_ raw: String) {
        scanningEnabled = false
        do {
            let link = try SourceImportLinkParser.parse(raw)
            onResult(link)
            dismiss()
        } catch {
            scanErrorMessage = (error as? LocalizedError)?.errorDescription ?? "二维码内容不是有效的书源链接或书源内容"
            showScanError = true
        }
    }

    private func decodePhoto(_ item: PhotosPickerItem) async {
        isDecodingPhoto = true
        defer {
            isDecodingPhoto = false
            photoItem = nil
        }
        guard let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty else {
            photoErrorMessage = "读取图片失败，请重试"
            showPhotoError = true
            return
        }
        let payload = await Task.detached(priority: .userInitiated) {
            SourceQRCodeDecoder.decode(from: data)
        }.value
        guard let payload, !payload.isEmpty else {
            photoErrorMessage = "未在图片中识别到二维码"
            showPhotoError = true
            return
        }
        handleScannedCode(payload)
    }
}

/// 相册图片二维码识别：ImageIO 降采样后交给 Vision，避免大图占满内存。
enum SourceQRCodeDecoder {
    static func decode(from imageData: Data, maxDimension: CGFloat = 2048) -> String? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension),
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        // 优先使用 Vision；模拟器等缺少推理上下文的环境回退到 CoreImage 检测器。
        if let payload = detectWithVision(cgImage: cgImage) { return payload }
        return detectWithCIDetector(cgImage: cgImage)
    }

    private static func detectWithVision(cgImage: CGImage) -> String? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            return request.results?.compactMap(\.payloadStringValue).first
        } catch {
            return nil
        }
    }

    private static func detectWithCIDetector(cgImage: CGImage) -> String? {
        guard let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ) else { return nil }
        let features = detector.features(in: CIImage(cgImage: cgImage))
        return features.compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
    }
}

private struct QRCodeScannerRepresentable: UIViewControllerRepresentable {
    let isScanning: Bool
    let onCode: (String) -> Void
    let onUnavailable: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> QRScannerHostController {
        let controller = QRScannerHostController()
        controller.onCode = onCode
        controller.onUnavailable = onUnavailable
        context.coordinator.controller = controller
        context.coordinator.lastScanning = isScanning
        return controller
    }

    func updateUIViewController(_ controller: QRScannerHostController, context: Context) {
        controller.onCode = onCode
        controller.onUnavailable = onUnavailable
        guard context.coordinator.lastScanning != isScanning else { return }
        context.coordinator.lastScanning = isScanning
        if isScanning {
            controller.resumeScanning()
        } else {
            controller.stopScanningIfNeeded()
        }
    }

    final class Coordinator {
        weak var controller: QRScannerHostController?
        var lastScanning = true
    }
}

@MainActor
private final class QRScannerHostController: UIViewController, DataScannerViewControllerDelegate {
    var onCode: ((String) -> Void)?
    var onUnavailable: ((String) -> Void)?

    private let scanner = DataScannerViewController(
        recognizedDataTypes: [.barcode(symbologies: [.qr])],
        qualityLevel: .balanced,
        recognizesMultipleItems: false,
        isHighFrameRateTrackingEnabled: false,
        isPinchToZoomEnabled: true,
        isGuidanceEnabled: true,
        isHighlightingEnabled: true
    )
    private var handled = false

    override func viewDidLoad() {
        super.viewDidLoad()
        scanner.delegate = self
        addChild(scanner)
        scanner.view.frame = view.bounds
        scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scanner.view)
        scanner.didMove(toParent: self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopScanningIfNeeded()
    }

    func resumeScanning() {
        handled = false
        startIfNeeded()
    }

    func stopScanningIfNeeded() {
        if scanner.isScanning { scanner.stopScanning() }
    }

    private func startIfNeeded() {
        guard !handled, view.window != nil, !scanner.isScanning else { return }
        try? scanner.startScanning()
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        didAdd addedItems: [RecognizedItem],
        allItems: [RecognizedItem]
    ) {
        guard !handled else { return }
        for item in addedItems {
            if case .barcode(let barcode) = item,
               let value = barcode.payloadStringValue,
               !value.isEmpty {
                handled = true
                stopScanningIfNeeded()
                onCode?(value)
                return
            }
        }
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) {
        onUnavailable?("相机扫码暂不可用，请检查相机权限或改用相册/网络导入。")
    }
}
