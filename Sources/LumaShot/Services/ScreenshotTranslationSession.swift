import Combine
import CoreGraphics
import Foundation

enum ScreenshotTranslationPhase: Equatable {
    case idle
    case recognizing
    case translating(completed: Int, total: Int)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .recognizing, .translating: return true
        case .idle, .failed: return false
        }
    }

    var progressText: String? {
        switch self {
        case .recognizing:
            return "正在本机识别文字…"
        case .translating(let completed, let total):
            return "正在翻译 \(completed)/\(total)…"
        case .idle, .failed:
            return nil
        }
    }
}

enum ScreenshotTranslationCopy {
    static let noTranslatableText = "未检测到需要翻译的非中文文案"
    static let cancelled = "已取消截图翻译"
    static let ocrFailed = "识别失败，请重试。"
    static let renderFailed = "无法生成翻译覆盖图。"
}

protocol ScreenshotApplePreparing {
    func prepare(text: String, sourceIdentifier: String?, targetIdentifier: String) async -> AppleTranslationPrep
}

struct LiveScreenshotApplePreparing: ScreenshotApplePreparing {
    func prepare(text: String, sourceIdentifier: String?, targetIdentifier: String) async -> AppleTranslationPrep {
        await AppleTranslationBridge.prepare(text: text, sourceIdentifier: sourceIdentifier, targetIdentifier: targetIdentifier)
    }
}

/// Runs OCR, language filtering, translation, and overlay rendering for one editor image.
@MainActor
final class ScreenshotTranslationSession: ObservableObject {
    @Published private(set) var phase: ScreenshotTranslationPhase = .idle
    @Published var showConsent = false
    @Published var showKeyPrompt = false
    @Published var appleRequest: AppleTranslationRequest?

    var recognizer: TextLineRecognizing
    var onCompleted: ((CGImage) -> Void)?
    var onMessage: ((String) -> Void)?

    private let secrets: DeepSeekCredential
    private let translator: DeepSeekTranslator
    private let defaults: UserDefaults
    private let apple: ScreenshotApplePreparing
    private var task: Task<Void, Never>?
    private var generation = 0
    private var pendingImage: CGImage?
    private var pendingBlocks: [ScreenshotTranslationBlock] = []
    private var pendingChinese: [TextRecognition.RecognizedLine] = []
    private var appleIndex = 0
    private var appleOSAvailable: Bool

    init(
        recognizer: TextLineRecognizing = VisionLineRecognizer.screenshot(),
        secrets: SecretStoring = KeychainSecretStore(),
        translator: DeepSeekTranslator = DeepSeekTranslator(),
        defaults: UserDefaults = .standard,
        apple: ScreenshotApplePreparing = LiveScreenshotApplePreparing(),
        appleOSAvailable: Bool = TranslationAvailability.appleTranslationOSAvailable
    ) {
        self.recognizer = recognizer
        self.secrets = DeepSeekCredential(store: secrets)
        self.translator = translator
        self.defaults = defaults
        self.apple = apple
        self.appleOSAvailable = appleOSAvailable
    }

    deinit {
        task?.cancel()
    }

    func reset() {
        generation += 1
        task?.cancel()
        task = nil
        pendingImage = nil
        pendingBlocks = []
        pendingChinese = []
        appleIndex = 0
        appleRequest = nil
        showConsent = false
        showKeyPrompt = false
        phase = .idle
    }

    func cancel() {
        let wasBusy = phase.isBusy
        reset()
        if wasBusy { onMessage?(ScreenshotTranslationCopy.cancelled) }
    }

    func start(image: CGImage) {
        reset()
        pendingImage = image
        phase = .recognizing
        let token = generation
        let engine = recognizer
        task = Task { [weak self] in
            do {
                let lines = try await engine.recognizeLines(image)
                guard let self, token == self.generation else { return }
                try Task.checkCancellation()
                let grouped = ScreenshotTranslationOCR.blocks(from: lines)
                self.pendingChinese = grouped.keptChinese
                self.pendingBlocks = grouped.translatable
                if grouped.translatable.isEmpty {
                    self.phase = .idle
                    self.onMessage?(ScreenshotTranslationCopy.noTranslatableText)
                    return
                }
                self.beginTranslation()
            } catch is CancellationError {
                return
            } catch {
                guard let self, token == self.generation else { return }
                self.phase = .failed(ScreenshotTranslationCopy.ocrFailed)
                self.onMessage?(ScreenshotTranslationCopy.ocrFailed)
            }
        }
    }

    func grantConsentAndContinue() {
        var preferences = TranslationPreferences.load(from: defaults)
        preferences.onlineConsent = true
        preferences.save(to: defaults)
        showConsent = false
        beginTranslation()
    }

    func continueAfterKeySaved() {
        showKeyPrompt = false
        beginTranslation()
    }

    func completeApple(_ translated: String) {
        guard appleRequest != nil, appleIndex < pendingBlocks.count else { return }
        let cleaned = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        appleRequest = nil
        guard !cleaned.isEmpty else {
            phase = .failed(AppleTranslationMessages.empty)
            onMessage?(AppleTranslationMessages.empty)
            return
        }
        pendingBlocks[appleIndex].translatedText = cleaned
        appleIndex += 1
        translateNextAppleBlock()
    }

    func failApple(_ message: String) {
        guard appleRequest != nil else { return }
        appleRequest = nil
        phase = .failed(message)
        onMessage?(message)
    }

    func finishCurrentWork() async {
        await task?.value
    }

    private func beginTranslation() {
        let preferences = TranslationPreferences.load(from: defaults)
        let engine = preferences.engine
        let consentGranted = preferences.onlineConsent
        // Apple offline translation never reads the DeepSeek Keychain item.
        let keyPresent: Bool
        if engine == .apple {
            keyPresent = false
        } else {
            do {
                keyPresent = try secrets.hasAPIKey()
            } catch {
                phase = .failed("无法读取钥匙串。请重试。")
                onMessage?("无法读取钥匙串。请重试。")
                return
            }
        }
        let joined = pendingBlocks.map(\.sourceText).joined(separator: "\n")
        let decision = TranslationPlanner.plan(
            text: joined,
            source: nil,
            target: .chinese,
            engine: engine,
            consentGranted: consentGranted,
            apiKeyPresent: keyPresent,
            appleOSAvailable: appleOSAvailable
        )
        switch decision {
        case .showConsent:
            phase = .idle
            showConsent = true
        case .promptForAPIKey:
            phase = .idle
            showKeyPrompt = true
        case .translateOnline:
            phase = .translating(completed: 0, total: pendingBlocks.count)
            startOnline()
        case .translateOffline:
            phase = .translating(completed: 0, total: pendingBlocks.count)
            appleIndex = 0
            translateNextAppleBlock()
        case .blocked(let message):
            phase = .failed(message)
            onMessage?(message)
        }
    }

    private func startOnline() {
        let token = generation
        let blocks = pendingBlocks
        task = Task { [weak self] in
            guard let self else { return }
            do {
                guard let apiKey = try self.secrets.apiKey() else {
                    self.phase = .idle
                    self.showKeyPrompt = true
                    return
                }
                let items = blocks.map { DeepSeekTranslation.BatchItem(id: $0.id, text: $0.sourceText) }
                let mapping = try await self.translator.translateBatch(items: items, target: .chinese, apiKey: apiKey)
                guard token == self.generation, !Task.isCancelled else { return }
                var translated = blocks
                for index in translated.indices {
                    guard let text = mapping[translated[index].id] else {
                        throw DeepSeekClientError.invalidResponse
                    }
                    translated[index].translatedText = text
                }
                self.pendingBlocks = translated
                self.phase = .translating(completed: translated.count, total: translated.count)
                self.finishRendering()
            } catch is CancellationError {
                return
            } catch {
                guard token == self.generation, !Task.isCancelled else { return }
                let message = DeepSeekTranslation.userMessage(for: error)
                self.phase = .failed(message)
                self.onMessage?(message)
            }
        }
    }

    private func translateNextAppleBlock() {
        guard appleIndex < pendingBlocks.count else {
            finishRendering()
            return
        }
        phase = .translating(completed: appleIndex, total: pendingBlocks.count)
        let block = pendingBlocks[appleIndex]
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            let source = ScreenshotTranslationLanguage.appleSourceIdentifier(for: block.sourceText)
            let prep = await self.apple.prepare(text: block.sourceText, sourceIdentifier: source, targetIdentifier: "zh-Hans")
            guard token == self.generation, !Task.isCancelled else { return }
            if let message = AppleTranslationMessages.message(for: prep) {
                self.phase = .failed(message)
                self.onMessage?(message)
                return
            }
            guard case .ready(let pair) = prep else { return }
            self.appleRequest = AppleTranslationRequest(
                id: UUID(),
                text: block.sourceText,
                sourceIdentifier: pair.sourceIdentifier,
                targetIdentifier: pair.targetIdentifier
            )
        }
    }

    private func finishRendering() {
        guard let image = pendingImage else { return }
        let rendered = ScreenshotTranslationRenderer.render(
            image: image,
            overlays: pendingBlocks,
            protectedChinese: pendingChinese.map(\.boundingBox)
        )
        guard let rendered else {
            phase = .failed(ScreenshotTranslationCopy.renderFailed)
            onMessage?(ScreenshotTranslationCopy.renderFailed)
            return
        }
        phase = .idle
        onCompleted?(rendered)
    }
}
