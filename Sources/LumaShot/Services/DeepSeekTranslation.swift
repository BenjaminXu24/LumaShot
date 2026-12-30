import Foundation

enum DeepSeekClientError: Error, Equatable {
    case emptyAPIKey
    case invalidResponse
    case httpStatus(Int)
    case emptyTranslation
    case transport
    case timedOut
}

/// DeepSeek Chat Completions. The body is text only; callers must already have consent and a Keychain key.
enum DeepSeekTranslation {
    /// Official fast chat model (`deepseek-flash`, DeepSeek-V4.1-Flash) from https://api.deepseek.com as of 2026-10-24.
    /// `deepseek-chat` was discontinued. Thinking defaults to on, so short translations disable it explicitly.
    static let modelID = "deepseek-flash"
    static let endpoint = URL(string: "https://api.deepseek.com/chat/completions")!
    static let temperature = 0.2
    /// Packet-gap timeout. DeepSeek keep-alive empty lines reset this timer, so it is not a total deadline.
    static let requestTimeout: TimeInterval = 12
    /// Hard cap for one Chat Completions call, including DeepSeek keep-alive waits.
    static let resourceTimeout: TimeInterval = 20
    /// Hard cap for a screenshot batch, which may carry more tokens than a two-sentence OCR translation.
    static let batchResourceTimeout: TimeInterval = 28
    static let fallbackConcurrency = 3

    struct ChatBody: Codable, Equatable {
        struct Message: Codable, Equatable {
            var role: String
            var content: String
        }

        struct Thinking: Codable, Equatable {
            var type: String
        }

        struct ResponseFormat: Codable, Equatable {
            var type: String
        }

        var model: String
        var messages: [Message]
        var thinking: Thinking
        var reasoning_effort: String
        var stream: Bool
        var temperature: Double
        var max_tokens: Int
        var response_format: ResponseFormat?
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = batchResourceTimeout
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.waitsForConnectivity = false
        return configuration
    }

    static let sharedSession = URLSession(configuration: sessionConfiguration())

    static func maxTokens(for text: String) -> Int {
        min(4_096, max(256, text.count * 2 + 96))
    }

    static func systemPrompt(source: TranslationLanguage?, target: TranslationLanguage) -> String {
        let sourceInstruction: String
        if let source {
            sourceInstruction = "The source language is \(source.englishName)."
        } else {
            sourceInstruction = "Detect whether the source is Simplified Chinese, English, or Filipino."
        }
        return """
        You translate text. \(sourceInstruction) Translate into \(target.englishName). \
        Preserve line breaks and meaning. Return only the translation, with no quotes, labels, or notes.
        """
    }

    static func batchSystemPrompt(target: TranslationLanguage = .chinese) -> String {
        """
        You translate UI and screenshot text into \(target.englishName). \
        The user message is JSON: {"items":[{"id":"...","text":"..."}]}. \
        Return only JSON of the form {"items":[{"id":"...","translation":"..."}]} \
        with the same ids, the same count, and no extra keys, quotes, or notes. \
        Keep each translation aligned to its id.
        """
    }

    struct BatchItem: Codable, Equatable {
        var id: String
        var text: String
    }

    struct BatchRequest: Codable, Equatable {
        var items: [BatchItem]
    }

    struct BatchTranslationItem: Codable, Equatable {
        var id: String
        var translation: String
    }

    struct BatchResponseBody: Codable, Equatable {
        var items: [BatchTranslationItem]
    }

    static func batchUserContent(items: [BatchItem]) throws -> String {
        let encoded = try JSONEncoder().encode(BatchRequest(items: items))
        guard let text = String(data: encoded, encoding: .utf8) else { throw DeepSeekClientError.invalidResponse }
        return text
    }

    static func batchBody(items: [BatchItem], target: TranslationLanguage = .chinese, model: String = modelID) throws -> ChatBody {
        let user = try batchUserContent(items: items)
        return ChatBody(
            model: model,
            messages: [
                ChatBody.Message(role: "system", content: batchSystemPrompt(target: target)),
                ChatBody.Message(role: "user", content: user)
            ],
            thinking: ChatBody.Thinking(type: "disabled"),
            reasoning_effort: "none",
            stream: false,
            temperature: temperature,
            max_tokens: maxTokens(for: user),
            response_format: ChatBody.ResponseFormat(type: "json_object")
        )
    }

    static func makeBatchRequest(
        items: [BatchItem],
        target: TranslationLanguage = .chinese,
        apiKey: String,
        model: String = modelID
    ) throws -> URLRequest {
        let encoded = try JSONEncoder().encode(try batchBody(items: items, target: target, model: model))
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = batchResourceTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = encoded
        return request
    }

    static func parseBatch(data: Data, statusCode: Int, expectedIDs: [String]) throws -> [String: String] {
        let content = try parse(data: data, statusCode: statusCode)
        return try decodeBatchMapping(content, expectedIDs: expectedIDs)
    }

    static func decodeBatchMapping(_ content: String, expectedIDs: [String]) throws -> [String: String] {
        let trimmed = stripMarkdownFence(content)
        guard let payload = trimmed.data(using: .utf8) else { throw DeepSeekClientError.invalidResponse }
        let decoded: BatchResponseBody
        do {
            decoded = try JSONDecoder().decode(BatchResponseBody.self, from: payload)
        } catch {
            throw DeepSeekClientError.invalidResponse
        }
        var mapping: [String: String] = [:]
        for item in decoded.items {
            let translation = item.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.id.isEmpty, !translation.isEmpty else { throw DeepSeekClientError.emptyTranslation }
            if mapping[item.id] != nil { throw DeepSeekClientError.invalidResponse }
            mapping[item.id] = translation
        }
        guard mapping.count == expectedIDs.count else { throw DeepSeekClientError.invalidResponse }
        for id in expectedIDs {
            guard mapping[id] != nil else { throw DeepSeekClientError.invalidResponse }
        }
        return mapping
    }

    private static func stripMarkdownFence(_ content: String) -> String {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            }
            if text.hasSuffix("```") {
                text = String(text.dropLast(3))
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            return String(text[start...end])
        }
        return text
    }

    static func body(text: String, source: TranslationLanguage?, target: TranslationLanguage, model: String = modelID) -> ChatBody {
        ChatBody(
            model: model,
            messages: [
                ChatBody.Message(role: "system", content: systemPrompt(source: source, target: target)),
                ChatBody.Message(role: "user", content: text)
            ],
            thinking: ChatBody.Thinking(type: "disabled"),
            reasoning_effort: "none",
            stream: false,
            temperature: temperature,
            max_tokens: maxTokens(for: text),
            response_format: nil
        )
    }

    /// Builds the HTTP request. Do not log it: the Authorization header holds the API key and the body holds the user's text.
    static func makeRequest(
        text: String,
        source: TranslationLanguage?,
        target: TranslationLanguage,
        apiKey: String,
        model: String = modelID
    ) throws -> URLRequest {
        let encoded = try JSONEncoder().encode(body(text: text, source: source, target: target, model: model))
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = resourceTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = encoded
        return request
    }

    static func parse(data: Data, statusCode: Int) throws -> String {
        guard (200..<300).contains(statusCode) else { throw DeepSeekClientError.httpStatus(statusCode) }
        let decoded: ChatResponse
        do {
            decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        } catch {
            throw DeepSeekClientError.invalidResponse
        }
        let text = decoded.choices.first?.message.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { throw DeepSeekClientError.emptyTranslation }
        return text
    }

    static func userMessage(for error: Error) -> String {
        guard let error = error as? DeepSeekClientError else {
            return "在线翻译没有完成。识别出的文字仍只在这台 Mac 上。"
        }
        switch error {
        case .emptyAPIKey:
            return "还没有可用的 DeepSeek API Key。请在设置里填写，它只会写入钥匙串。"
        case .invalidResponse, .emptyTranslation:
            return "DeepSeek 没有返回译文。请再试一次。"
        case .transport:
            return "无法连接 DeepSeek。请检查网络后再试。文字没有被保存。"
        case .timedOut:
            return "在线翻译超时。请再试一次。文字没有被保存。"
        case .httpStatus(let code):
            switch code {
            case 401:
                return "DeepSeek 没有接受钥匙串里的 API Key。请在设置中更新。"
            case 402:
                return "DeepSeek 账户余额不足，这次没有得到译文。"
            case 429:
                return "DeepSeek 请求过于频繁，请稍后再试。"
            default:
                return "在线翻译失败（HTTP \(code)）。文字没有被保存。"
            }
        }
    }

    static func shouldFallbackBatch(_ error: Error) -> Bool {
        guard let error = error as? DeepSeekClientError else { return false }
        switch error {
        case .invalidResponse, .emptyTranslation:
            return true
        case .emptyAPIKey, .httpStatus, .transport, .timedOut:
            return false
        }
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                var content: String?
            }

            var message: Message
        }

        var choices: [Choice]
    }
}

protocol TranslationTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTranslationTransport: TranslationTransport {
    var session: URLSession

    init(session: URLSession? = nil) {
        self.session = session ?? DeepSeekTranslation.sharedSession
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw DeepSeekClientError.invalidResponse }
            return (data, http)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw DeepSeekClientError.timedOut
        } catch {
            throw error
        }
    }
}

struct DeepSeekTranslator: Sendable {
    var transport: TranslationTransport
    var timeout: TimeInterval
    var batchTimeout: TimeInterval

    init(
        transport: TranslationTransport = URLSessionTranslationTransport(),
        timeout: TimeInterval = DeepSeekTranslation.resourceTimeout,
        batchTimeout: TimeInterval = DeepSeekTranslation.batchResourceTimeout
    ) {
        self.transport = transport
        self.timeout = timeout
        self.batchTimeout = batchTimeout
    }

    func translate(
        text: String,
        source: TranslationLanguage?,
        target: TranslationLanguage,
        apiKey: String
    ) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw DeepSeekClientError.emptyAPIKey }
        try Task.checkCancellation()
        let request = try DeepSeekTranslation.makeRequest(text: text, source: source, target: target, apiKey: trimmedKey)
        do {
            try Task.checkCancellation()
            let (data, http) = try await send(request, timeout: timeout)
            try Task.checkCancellation()
            return try DeepSeekTranslation.parse(data: data, statusCode: http.statusCode)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DeepSeekClientError {
            throw error
        } catch {
            throw DeepSeekClientError.transport
        }
    }

    /// One structured request for many screenshot blocks. Parse failures fall back to bounded concurrent item calls.
    /// Timeouts, transport errors, and HTTP failures do not fan out into more waiting.
    func translateBatch(
        items: [DeepSeekTranslation.BatchItem],
        target: TranslationLanguage = .chinese,
        apiKey: String
    ) async throws -> [String: String] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw DeepSeekClientError.emptyAPIKey }
        guard !items.isEmpty else { return [:] }
        try Task.checkCancellation()
        do {
            let request = try DeepSeekTranslation.makeBatchRequest(items: items, target: target, apiKey: trimmedKey)
            let (data, http) = try await send(request, timeout: batchTimeout)
            try Task.checkCancellation()
            return try DeepSeekTranslation.parseBatch(
                data: data,
                statusCode: http.statusCode,
                expectedIDs: items.map(\.id)
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            if DeepSeekTranslation.shouldFallbackBatch(error) {
                return try await translateBatchFallback(items: items, target: target, apiKey: trimmedKey)
            }
            if let client = error as? DeepSeekClientError {
                throw client
            }
            throw DeepSeekClientError.transport
        }
    }

    private func send(_ request: URLRequest, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        let flag = TimeoutFlag()
        return try await withThrowingTaskGroup(of: (Data, HTTPURLResponse).self) { group in
            group.addTask {
                try await self.transport.send(request)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(timeout, 0.05) * 1_000_000_000))
                flag.mark()
                throw DeepSeekClientError.timedOut
            }
            do {
                let result = try await group.next()!
                group.cancelAll()
                return result
            } catch {
                group.cancelAll()
                if flag.isMarked { throw DeepSeekClientError.timedOut }
                throw error
            }
        }
    }

    private func translateBatchFallback(
        items: [DeepSeekTranslation.BatchItem],
        target: TranslationLanguage,
        apiKey: String
    ) async throws -> [String: String] {
        let limit = max(1, min(DeepSeekTranslation.fallbackConcurrency, items.count))
        return try await withThrowingTaskGroup(of: (String, String).self) { group in
            var iterator = items.makeIterator()
            var inFlight = 0
            func enqueueNext() {
                guard let item = iterator.next() else { return }
                inFlight += 1
                group.addTask {
                    let translated = try await self.translate(
                        text: item.text,
                        source: nil,
                        target: target,
                        apiKey: apiKey
                    )
                    return (item.id, translated)
                }
            }
            for _ in 0..<limit { enqueueNext() }
            var mapping: [String: String] = [:]
            while inFlight > 0 {
                let (id, translated) = try await group.next()!
                inFlight -= 1
                mapping[id] = translated
                enqueueNext()
            }
            return mapping
        }
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false

    func mark() {
        lock.lock()
        marked = true
        lock.unlock()
    }

    var isMarked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return marked
    }
}
