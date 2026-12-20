import Foundation

struct ResetHistoryEvent: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let kind: String
    let occurredAt: Date

    var title: String {
        switch kind {
        case "granted": "已获得重置卡"
        case "used", "redeemed": "已使用重置卡"
        default: "其他重置记录"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, kind
        case occurredAt = "occurred_at"
    }
}

struct ResetHistoryPage: Decodable, Sendable {
    let events: [ResetHistoryEvent]
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case events
        case nextCursor = "next_cursor"
    }

    static func decode(_ data: Data) throws -> Self {
        try resetDecoder().decode(Self.self, from: data)
    }
}

struct ResetCardBalance: Sendable, Decodable {
    let availableCount: Int
    let nextExpiration: Date?

    init(availableCount: Int, nextExpiration: Date? = nil) {
        self.availableCount = availableCount
        self.nextExpiration = nextExpiration
    }

    private enum CodingKeys: String, CodingKey { case availableCount = "available_count", credits }

    init(from decoder: Decoder) throws {
        struct Credit: Decodable {
            let isAvailable: Bool
            let expiration: Date?

            enum CodingKeys: String, CodingKey { case status, expiration = "expires_at" }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                isAvailable = try fields.decode(String.self, forKey: .status) == "available"
                expiration = isAvailable ? try? fields.decode(Date.self, forKey: .expiration) : nil
            }
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        availableCount = try fields.decode(Int.self, forKey: .availableCount)
        guard availableCount >= 0 else { throw ResetHistoryError.invalidResponse }

        // Keep the authoritative count even if optional details are missing or malformed.
        let credits = try? fields.decode([Credit].self, forKey: .credits)
        let available = credits?.filter(\.isAvailable) ?? []
        let dates = available.compactMap(\.expiration)
        nextExpiration = available.count == availableCount && dates.count == availableCount ? dates.min() : nil
    }
}

private func resetDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: value) { return date }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid event timestamp")
    }
    return decoder
}

enum ResetHistoryError: LocalizedError {
    case loginRequired, accountChanged, rejected(Int), invalidResponse, incomplete

    var errorDescription: String? {
        switch self {
        case .loginRequired: "未找到可用的 Codex 登录凭据，请先在 Codex 登录 ChatGPT 账户，并确认数据目录。"
        case .accountChanged: "读取期间账户已变化，请重新查询。"
        case .rejected(let status): "读取重置卡记录失败（HTTP \(status)）。请确认登录状态，当前登录凭据可能不适用于此接口。"
        case .invalidResponse: "无法识别重置卡记录，请稍后重试。"
        case .incomplete: "重置卡记录未读取完整，请重试。"
        }
    }
}

/// Reject redirects so login credentials can only be sent to the fixed API host.
private final class ResetHistorySessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor ResetHistoryClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    typealias PageLoader = @Sendable (String?) async throws -> ResetHistoryPage
    private let transport: Transport?
    private let retryDelay: @Sendable () async throws -> Void
    init(transport: Transport? = nil,
         retryDelay: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) {
        self.transport = transport
        self.retryDelay = retryDelay
    }

    private enum Endpoint: Sendable {
        case balance
        case history(String?)
    }

    // This is the first-party desktop settings endpoint, not a public API contract.
    static func request(token: String, accountID: String, cursor: String?) -> URLRequest {
        request(token: token, accountID: accountID, endpoint: .history(cursor))
    }

    private static func request(token: String, accountID: String, endpoint: Endpoint) -> URLRequest {
        var url = URLComponents(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!
        if case .history(let cursor) = endpoint {
            url.path += "/history"
            if let cursor, !cursor.isEmpty { url.queryItems = [URLQueryItem(name: "cursor", value: cursor)] }
        }
        var request = URLRequest(url: url.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func load(context: CodexDataContext, knownEvents: [ResetHistoryEvent] = []) async throws -> [ResetHistoryEvent] {
        try await withReader(context: context) { read in
            try await Self.collect(knownEvents: knownEvents) { cursor in
                let data = try await read(.history(cursor))
                guard let page = try? ResetHistoryPage.decode(data) else { throw ResetHistoryError.invalidResponse }
                return page
            }
        }
    }

    // Expirations and gaps in the event history make a local running total unreliable.
    func balance(context: CodexDataContext) async throws -> ResetCardBalance {
        let data = try await withReader(context: context) { try await $0(.balance) }
        guard let balance = try? resetDecoder().decode(ResetCardBalance.self, from: data) else {
            throw ResetHistoryError.invalidResponse
        }
        return balance
    }

    private typealias Reader = @Sendable (Endpoint) async throws -> Data

    private func withReader<T: Sendable>(context: CodexDataContext,
                                         perform: (@escaping Reader) async throws -> T) async throws -> T {
        guard let home = context.source.home, let identity = context.accountIdentity else {
            throw ResetHistoryError.loginRequired
        }
        let credentials: @Sendable () throws -> CodexCredentials = {
            guard let auth = CodexCredentials.read(home: home) else { throw ResetHistoryError.loginRequired }
            guard auth.identity == identity else { throw ResetHistoryError.accountChanged }
            return auth
        }
        _ = try credentials()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: ResetHistorySessionDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let transport = transport
        let retryDelay = retryDelay
        return try await perform { endpoint in
            for attempt in 0...1 {
                try Task.checkCancellation()
                let auth = try credentials()
                let request = Self.request(token: auth.token, accountID: auth.accountID, endpoint: endpoint)
                do {
                    let data: Data
                    let status: Int
                    if let transport {
                        (data, status) = try await transport(request)
                    } else {
                        let (body, response) = try await session.data(for: request)
                        guard let response = response as? HTTPURLResponse else { throw ResetHistoryError.invalidResponse }
                        data = body
                        status = response.statusCode
                    }
                    try Task.checkCancellation()
                    _ = try credentials()
                    guard status == 200 else { throw ResetHistoryError.rejected(status) }
                    return data
                } catch {
                    // Retry the same read once; never replay authentication failures or cancelled work.
                    guard attempt == 0, !Task.isCancelled, let error = error as? URLError,
                          [.timedOut, .networkConnectionLost].contains(error.code) else { throw error }
                    _ = try credentials()
                    try await retryDelay()
                }
            }
            throw ResetHistoryError.incomplete
        }
    }

    /// The endpoint exposes cursors, not a verified date filter. Keep overlapping known pages
    /// before stopping; tied timestamps, mixed pages and observed disorder must not skip new IDs.
    static func collect(knownEvents: [ResetHistoryEvent], page loadPage: PageLoader) async throws -> [ResetHistoryEvent] {
        let known = Dictionary(knownEvents.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let watermark = knownEvents.map(\.occurredAt).max()
        var cursor: String?
        var cursors = Set<String>()
        var events: [String: ResetHistoryEvent] = [:]
        var lastDate: Date?
        var newestFirst = true
        var knownPages = 0
        for _ in 0..<100 {
            try Task.checkCancellation()
            let page = try await loadPage(cursor)
            try Task.checkCancellation()
            for event in page.events {
                if let lastDate, event.occurredAt > lastDate { newestFirst = false }
                lastDate = event.occurredAt
                events[event.id] = event
            }
            let entirelyKnown = !page.events.isEmpty && page.events.allSatisfy { known[$0.id] == $0 }
            knownPages = entirelyKnown ? knownPages + 1 : 0
            let crossedBoundary = watermark.map { boundary in lastDate.map { $0 < boundary } ?? false } ?? false
            let reachedSavedHistory = newestFirst && knownPages >= 2 && crossedBoundary
            guard let next = page.nextCursor, !next.isEmpty, !reachedSavedHistory else { return sorted(events.values) }
            guard cursors.insert(next).inserted else { throw ResetHistoryError.incomplete }
            cursor = next
        }
        throw ResetHistoryError.incomplete
    }

    static func sorted(_ events: some Sequence<ResetHistoryEvent>) -> [ResetHistoryEvent] {
        events.sorted { $0.occurredAt == $1.occurredAt ? $0.id < $1.id : $0.occurredAt > $1.occurredAt }
    }
}
