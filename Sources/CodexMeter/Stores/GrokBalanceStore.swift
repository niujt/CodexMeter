import CryptoKit
import Foundation
import Observation

@MainActor @Observable
final class GrokBalanceStore {
    private(set) var snapshot: GrokBalanceSnapshot?
    private(set) var errorMessage: String?
    private(set) var hasCredential = false
    private(set) var isRefreshing = false

    private let teamID: String
    private let client: GrokBalanceClient
    private let readKey: () throws -> String?
    @ObservationIgnored private var task: Task<GrokBalanceSnapshot, Error>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var fingerprint: SHA256.Digest?

    init(teamID: String, client: GrokBalanceClient = GrokBalanceClient(),
         readKey: @escaping () throws -> String?) {
        self.teamID = teamID
        self.client = client
        self.readKey = readKey
    }

    func invalidate() {
        generation = UUID()
        task?.cancel()
        task = nil
        fingerprint = nil
        snapshot = nil
        isRefreshing = false
        hasCredential = false
        errorMessage = nil
    }

    func refresh(force: Bool = false, now: Date = .now) async {
        let key: String
        do {
            guard let value = try readKey() else { invalidate(); return }
            guard APIKeychain.isValid(value, provider: .grok) else { throw GrokBalanceError.invalidKey }
            key = value
        } catch {
            invalidate()
            errorMessage = GrokBalanceError.safe(error).localizedDescription
            return
        }
        let identity = SHA256.hash(data: Data(key.utf8))
        if fingerprint != identity {
            invalidate()
            fingerprint = identity
            hasCredential = true
        }
        guard !isRefreshing else { return }
        if !force, let checkedAt = snapshot?.checkedAt, now >= checkedAt,
           now.timeIntervalSince(checkedAt) < 300 { return }

        let ticket = generation
        isRefreshing = true
        errorMessage = nil
        let pending = Task { [client, teamID] in try await client.load(teamID: teamID, key: key, now: now) }
        task = pending
        let result = await pending.result
        guard ticket == generation else { return }
        task = nil
        isRefreshing = false
        switch result {
        case .success(let loaded):
            snapshot = loaded
        case .failure(is CancellationError):
            break
        case .failure(let error):
            errorMessage = GrokBalanceError.safe(error).localizedDescription
        }
    }
}
