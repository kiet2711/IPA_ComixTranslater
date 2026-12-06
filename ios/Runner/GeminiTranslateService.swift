import Foundation

struct OcrClusterInput: Sendable {
    let id: Int
    let text: String
}

enum GeminiError: LocalizedError {
    case missingApiKey
    case invalidUrl
    case httpError(Int, String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingApiKey:
            return "Chưa có Gemini API Key. Hãy nhập key trong tab Cài đặt."
        case .invalidUrl:
            return "URL Gemini API không hợp lệ."
        case .httpError(let code, let body):
            return "Lỗi Gemini API (\(code)): \(body)"
        case .invalidResponse(let detail):
            return "Phản hồi Gemini không hợp lệ: \(detail)"
        }
    }
}

final class GeminiTranslateService {

    static let shared = GeminiTranslateService()
    private init() {}

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 45
        return URLSession(configuration: cfg)
    }()

    func translateClusters(
        clusters: [OcrClusterInput],
        modelId: String,
        apiKey: String,
        translationStyle: String,
        previousContext: [TranslatedBubblePair] = [],
        completion: @escaping (Result<[Int: String], Error>) -> Void
    ) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            completion(.failure(GeminiError.missingApiKey))
            return
        }
        guard !clusters.isEmpty else {
            completion(.success([:]))
            return
        }

        let safeModel = allowedModelId(modelId)
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(safeModel):generateContent?key=\(trimmedKey)") else {
            completion(.failure(GeminiError.invalidUrl))
            return
        }

        let inputItems = clusters.map { ["id": $0.id, "text": $0.text] }
        guard let inputJsonData = try? JSONSerialization.data(withJSONObject: inputItems, options: []),
              let inputJsonString = String(data: inputJsonData, encoding: .utf8) else {
            completion(.failure(GeminiError.invalidResponse("Không thể mã hoá dữ liệu OCR")))
            return
        }

        let prompt = Self.buildTranslationPrompt(
            inputJsonString: inputJsonString,
            translationStyle: translationStyle,
            previousContext: previousContext
        )

        let fastGenConfig: [String: Any] = [
            "temperature": 0.25,
            "responseMimeType": "application/json",
            "thinkingConfig": [
                "thinkingLevel": "MINIMAL",
                "includeThoughts": false
            ]
        ]
        let baseGenConfig: [String: Any] = [
            "temperature": 0.25,
            "responseMimeType": "application/json"
        ]

        func sendTranslateRequest(genConfig: [String: Any], allowFallback: Bool) {
            let body: [String: Any] = [
                "contents": [
                    [
                        "parts": [
                            ["text": prompt]
                        ]
                    ]
                ],
                "generationConfig": genConfig
            ]

            guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
                completion(.failure(GeminiError.invalidResponse("Không thể tạo JSON request")))
                return
            }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData

            session.dataTask(with: request) { data, response, error in
                if let error = error {
                    completion(.failure(error))
                    return
                }

                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let data = data else {
                    completion(.failure(GeminiError.httpError(statusCode, "Không có dữ liệu phản hồi")))
                    return
                }

                if statusCode < 200 || statusCode >= 300 {
                    let message = Self.extractApiErrorMessage(from: data) ?? String(data: data, encoding: .utf8) ?? "Unknown error"
                    if statusCode == 400 && allowFallback && message.localizedCaseInsensitiveContains("thinking") {
                        sendTranslateRequest(genConfig: baseGenConfig, allowFallback: false)
                        return
                    }
                    completion(.failure(GeminiError.httpError(statusCode, message)))
                    return
                }

                do {
                    let translatedMap = try Self.parseTranslationResponse(data: data)
                    completion(.success(translatedMap))
                } catch {
                    completion(.failure(error))
                }
            }.resume()
        }

        sendTranslateRequest(genConfig: fastGenConfig, allowFallback: true)
    }

    func verifyApiKey(
        modelId: String,
        apiKey: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            completion(.failure(GeminiError.missingApiKey))
            return
        }

        let safeModel = allowedModelId(modelId)
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(safeModel):generateContent?key=\(trimmedKey)") else {
            completion(.failure(GeminiError.invalidUrl))
            return
        }

        let body: [String: Any] = [
            "contents": [
                ["parts": [["text": "Reply with OK only."]]]
            ],
            "generationConfig": [
                "maxOutputTokens": 64
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        session.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            if statusCode >= 200 && statusCode < 300 {
                completion(.success("Kết nối \(safeModel) thành công!"))
            } else {
                let msg = data.flatMap { Self.extractApiErrorMessage(from: $0) } ?? "HTTP \(statusCode)"
                completion(.failure(GeminiError.httpError(statusCode, msg)))
            }
        }.resume()
    }

    static func buildTranslationPrompt(
        inputJsonString: String,
        translationStyle: String,
        previousContext: [TranslatedBubblePair] = []
    ) -> String {
        let recentContext = previousContext
            .filter {
                !$0.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !$0.translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .suffix(12)

        var contextBlock = ""
        if !recentContext.isEmpty {
            let lines = recentContext.map { pair in
                "- \(pair.original) => \(pair.translated)"
            }.joined(separator: "\n")
            contextBlock = """

            Ngữ cảnh các câu thoại vừa dịch ngay trước đó (CHỈ dùng để giữ nhất quán tên nhân vật, xưng hô tôi/ta/em/anh/cậu... và mạch truyện; KHÔNG dịch lại hay thêm vào mảng JSON kết quả):
            \(lines)
            """
        }

        return """
        Bạn là biên dịch viên truyện tranh chuyên nghiệp (Manga/Manhwa/Manhua/Comic).
        Hãy dịch các đoạn thoại OCR dưới đây (có thể là tiếng Nhật, Hàn, Trung hoặc Anh) sang Tiếng Việt theo phong cách: \(translationStyle).
        Yêu cầu:
        - Dịch tự nhiên, đúng ngữ cảnh thoại truyện tranh, thật ngắn gọn súc tích để vừa khít khung bóng thoại nhỏ.
        - Sửa lỗi nhận diện OCR nhỏ nếu rõ ngữ cảnh (ví dụ ký tự gần giống).
        - Nếu mục nào chỉ là ký tự nhiễu/rác hoặc dấu câu vô nghĩa do lỗi quét (không phải thoại hay từ có nghĩa), trả về "vi": "" (chuỗi rỗng).
        - Giữ nguyên id tương ứng và trả về JSON array đúng định dạng: [{"id": 0, "vi": "..."}].
        \(contextBlock)
        Danh sách câu cần dịch:
        \(inputJsonString)
        """
    }

    private func allowedModelId(_ raw: String) -> String {
        switch raw {
        case "gemini-3.5-flash-lite",
             "gemini-3.1-flash-lite",
             "gemma-4-26b-a4b-it",
             "gemma-4-31b-it":
            return raw
        default:
            return "gemini-3.5-flash-lite"
        }
    }

    private static func extractApiErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = json["error"] as? [String: Any],
              let msg = err["message"] as? String else {
            return nil
        }
        return msg
    }

    private static func parseTranslationResponse(data: Data) throws -> [Int: String] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let rawText = (parts.last { ($0["thought"] as? Bool) != true }?["text"] as? String)
                ?? (parts.last?["text"] as? String) else {
            throw GeminiError.invalidResponse("Không tìm thấy candidates.content.parts.text")
        }

        var cleaned = rawText
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Extract JSON array cleanly if any preamble/thinking text remains around [...]
        if !cleaned.hasPrefix("[") && !cleaned.hasPrefix("{"),
           let startIdx = cleaned.firstIndex(of: "["),
           let endIdx = cleaned.lastIndex(of: "]"),
           startIdx <= endIdx {
            cleaned = String(cleaned[startIdx...endIdx])
        }

        guard let jsonData = cleaned.data(using: .utf8) else {
            throw GeminiError.invalidResponse("Không đọc được UTF-8 JSON")
        }

        let parsed = try JSONSerialization.jsonObject(with: jsonData)
        var result: [Int: String] = [:]

        if let arr = parsed as? [[String: Any]] {
            for item in arr {
                if let id = item["id"] as? Int, let vi = item["vi"] as? String {
                    result[id] = vi
                }
            }
        } else if let obj = parsed as? [String: Any],
                  let arr = obj["translations"] as? [[String: Any]] {
            for item in arr {
                if let id = item["id"] as? Int, let vi = item["vi"] as? String {
                    result[id] = vi
                }
            }
        }

        return result
    }
}
