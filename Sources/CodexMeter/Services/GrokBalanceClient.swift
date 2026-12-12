import Foundation

struct GrokBalanceSnapshot: Equatable, Sendable {
    let balanceUSD: Decimal
    let checkedAt: Date
}

enum GrokBalanceError: LocalizedError, Equatable, Sendable {
    case invalidTeamID, invalidKey, keychain(Int32), rejected(Int), unavailable, invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidTeamID: "请填写有效的 xAI 团队 ID（UUID）。"
        case .invalidKey: "请填写有效的 xAI 管理密钥。"
        case .keychain(let code): "无法访问 Grok 本机钥匙串（\(code)），请重试。"
        case .rejected(401): "xAI 管理密钥无效或已过期，请检查密钥。"
        case .rejected(403): "无法读取该团队的预付余额，请检查团队 ID 和管理密钥的账单读取权限。"
        case .rejected(429): "Grok 余额查询过于频繁，请稍后重试。"
        case .rejected(let status): "Grok 余额查询失败（HTTP \(status)），请稍后重试。"
        case .unavailable: "暂时无法连接 xAI，请检查网络后重试。"
        case .invalidResponse: "无法识别 Grok 余额响应，未采用本次数据。"
        }
    }

    static func safe(_ error: Error) -> Self {
        if let error = error as? Self { return error }
        if case .keychain(let status) = error as? APIBillingError { return .keychain(status) }
        if case .invalidKey = error as? APIBillingError { return .invalidKey }
        return .unavailable
    }
}

final class GrokBalanceSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor GrokBalanceClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    private let transport: Transport?
    init(transport: Transport? = nil) { self.transport = transport }

    static func request(teamID: String, key: String) throws -> URLRequest {
        guard let team = UUID(uuidString: teamID), team.uuidString.lowercased() == teamID.lowercased(),
              let url = URL(string: "https://management-api.x.ai/v1/billing/teams/\(team.uuidString.lowercased())/prepaid/balance")
        else { throw GrokBalanceError.invalidTeamID }
        guard APIKeychain.isValid(key, provider: .grok) else { throw GrokBalanceError.invalidKey }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func load(teamID: String, key: String, now: Date = .now) async throws -> GrokBalanceSnapshot {
        try Task.checkCancellation()
        let request = try Self.request(teamID: teamID, key: key)
        let data: Data
        let status: Int
        do {
            if let transport {
                (data, status) = try await transport(request)
            } else {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.urlCache = nil
                configuration.urlCredentialStorage = nil
                configuration.httpCookieStorage = nil
                configuration.httpShouldSetCookies = false
                configuration.timeoutIntervalForResource = 45
                let session = URLSession(configuration: configuration, delegate: GrokBalanceSessionDelegate(), delegateQueue: nil)
                defer { session.invalidateAndCancel() }
                let (body, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse else { throw GrokBalanceError.invalidResponse }
                data = body
                status = response.statusCode
            }
        } catch is CancellationError { throw CancellationError() }
        catch { throw GrokBalanceError.safe(error) }
        try Task.checkCancellation()
        guard status == 200 else { throw GrokBalanceError.rejected(status) }
        return try Self.decode(data, checkedAt: now)
    }

    static func decode(_ data: Data, checkedAt: Date) throws -> GrokBalanceSnapshot {
        struct Payload: Decodable {
            struct Total: Decodable { let val: String }
            let total: Total
        }
        guard let value = (try? JSONDecoder().decode(Payload.self, from: data))?.total.val,
              value.wholeMatch(of: #/-?[0-9]+(?:\.[0-9]+)?/#) != nil,
              value.filter(\.isNumber).count <= 38,
              let cents = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")), !cents.isNaN
        else { throw GrokBalanceError.invalidResponse }
        // xAI posts purchases as negative cents and spending as positive cents.
        return GrokBalanceSnapshot(balanceUSD: -cents / 100, checkedAt: checkedAt)
    }
}
