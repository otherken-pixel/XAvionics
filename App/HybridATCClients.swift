import Foundation

/// OpenAI-compatible chat-completions adapter used by Grok and OpenAI.
actor OpenAICompatibleATCClient: ATCTextProvider {
    let providerID: AIProviderID
    private let session: URLSession
    private let endpoint: URL
    private let model: String
    private let modelsURL: URL

    init(providerID: AIProviderID, session: URLSession, endpoint: URL, model: String, modelsURL: URL) {
        self.providerID = providerID
        self.session = session
        self.endpoint = endpoint
        self.model = model
        self.modelsURL = modelsURL
    }

    static func grok(session: URLSession = ATCURLSession.make()) -> OpenAICompatibleATCClient {
        OpenAICompatibleATCClient(
            providerID: .grok,
            session: session,
            endpoint: URL(string: "https://api.x.ai/v1/chat/completions")!,
            model: "grok-4.7",
            modelsURL: URL(string: "https://api.x.ai/v1/models")!
        )
    }

    static func openAI(session: URLSession = ATCURLSession.make()) -> OpenAICompatibleATCClient {
        OpenAICompatibleATCClient(
            providerID: .openai,
            session: session,
            endpoint: URL(string: "https://api.openai.com/v1/chat/completions")!,
            model: "gpt-4.1-mini",
            modelsURL: URL(string: "https://api.openai.com/v1/models")!
        )
    }

    func controllerTurn(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?,
        apiKey: String
    ) async throws -> ATCControllerResponse {
        try await controllerTurn(
            snapshot: snapshot,
            pilotText: pilotText,
            history: history,
            rejectionReason: rejectionReason,
            apiKey: apiKey,
            coachMode: .guided
        )
    }

    func controllerTurn(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?,
        apiKey: String,
        coachMode: RadioCoachMode
    ) async throws -> ATCControllerResponse {
        let body = try Self.buildChatCompletionsBody(
            provider: providerID,
            model: model,
            snapshot: snapshot,
            pilotText: pilotText,
            history: history,
            rejectionReason: rejectionReason,
            coachMode: coachMode
        )
        let data = try await postJSON(url: endpoint, apiKey: apiKey, body: body)
        return try Self.decodeChatCompletionsResponse(data, provider: providerID)
    }

    func validateKey(_ apiKey: String) async throws {
        var req = URLRequest(url: modelsURL)
        req.httpMethod = "GET"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ATCProviderError.httpError(providerID, code, String(msg.prefix(240)))
        }
    }

    static func buildChatCompletionsBody(
        provider: AIProviderID,
        model: String,
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?,
        coachMode: RadioCoachMode
    ) throws -> [String: Any] {
        let user = try ATCSharedPrompt.userPrompt(
            snapshot: snapshot,
            pilotText: pilotText,
            history: history,
            rejectionReason: rejectionReason
        )
        return [
            "model": model,
            "temperature": 0.25,
            "messages": [
                ["role": "system", "content": GeminiATCClient.ifrSystemInstruction(coachMode: coachMode)],
                ["role": "user", "content": user],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": [
                    "name": "atc_controller_response",
                    "strict": false,
                    "schema": GeminiATCClient.atcResponseJSONSchema,
                ],
            ],
        ]
    }

    static func decodeChatCompletionsResponse(_ data: Data, provider: AIProviderID) throws -> ATCControllerResponse {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw ATCProviderError.decodeFailure(provider, "Missing choices[0].message")
        }
        let content: String
        if let text = message["content"] as? String {
            content = text
        } else if let parts = message["content"] as? [[String: Any]] {
            content = parts.compactMap { $0["text"] as? String }.joined()
        } else {
            throw ATCProviderError.emptyResponse(provider)
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ATCProviderError.emptyResponse(provider)
        }
        return try ATCSharedPrompt.decodeControllerJSON(content, provider: provider)
    }

    private func postJSON(url: URL, apiKey: String, body: [String: Any]) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ATCProviderError.httpError(providerID, code, String(msg.prefix(300)))
        }
        return data
    }
}

/// Anthropic Messages API adapter with structured JSON output.
actor ClaudeATCClient: ATCTextProvider {
    let providerID: AIProviderID = .claude
    private let session: URLSession
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    private static let modelsURL = URL(string: "https://api.anthropic.com/v1/models")!
    static let modelName = "claude-sonnet-5-5"

    init(session: URLSession = ATCURLSession.make()) {
        self.session = session
    }

    func controllerTurn(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?,
        apiKey: String
    ) async throws -> ATCControllerResponse {
        try await controllerTurn(
            snapshot: snapshot,
            pilotText: pilotText,
            history: history,
            rejectionReason: rejectionReason,
            apiKey: apiKey,
            coachMode: .guided
        )
    }

    func controllerTurn(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?,
        apiKey: String,
        coachMode: RadioCoachMode
    ) async throws -> ATCControllerResponse {
        let body = try Self.buildMessagesBody(
            snapshot: snapshot,
            pilotText: pilotText,
            history: history,
            rejectionReason: rejectionReason,
            coachMode: coachMode
        )
        let data = try await postJSON(apiKey: apiKey, body: body)
        return try Self.decodeMessagesResponse(data)
    }

    func validateKey(_ apiKey: String) async throws {
        var req = URLRequest(url: Self.modelsURL)
        req.httpMethod = "GET"
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ATCProviderError.httpError(.claude, code, String(msg.prefix(240)))
        }
    }

    static func buildMessagesBody(
        snapshot: IFRWorldSnapshot,
        pilotText: String?,
        history: [String],
        rejectionReason: String?,
        coachMode: RadioCoachMode
    ) throws -> [String: Any] {
        let user = try ATCSharedPrompt.userPrompt(
            snapshot: snapshot,
            pilotText: pilotText,
            history: history,
            rejectionReason: rejectionReason
        )
        return [
            "model": modelName,
            "max_tokens": 8192,
            "thinking": ["type": "adaptive"],
            "system": GeminiATCClient.ifrSystemInstruction(coachMode: coachMode),
            "messages": [
                ["role": "user", "content": user],
            ],
            "output_config": [
                "format": [
                    "type": "json_schema",
                    "schema": ATCJSONSchema.claudeCompatible(GeminiATCClient.atcResponseJSONSchema),
                ],
            ],
        ]
    }

    static func decodeMessagesResponse(_ data: Data) throws -> ATCControllerResponse {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = root["content"] as? [[String: Any]] else {
            throw ATCProviderError.decodeFailure(.claude, "Missing content array")
        }
        let text = content.compactMap { block -> String? in
            guard (block["type"] as? String) == "text" else { return nil }
            return block["text"] as? String
        }.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ATCProviderError.emptyResponse(.claude)
        }
        return try ATCSharedPrompt.decodeControllerJSON(text, provider: .claude)
    }

    private func postJSON(apiKey: String, body: [String: Any]) async throws -> Data {
        var req = URLRequest(url: Self.endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw ATCProviderError.httpError(.claude, code, String(msg.prefix(300)))
        }
        return data
    }
}
