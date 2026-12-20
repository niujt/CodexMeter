import Foundation
import Observation
import CryptoKit

@MainActor @Observable
final class APIBillingStore {
    private(set) var snapshot: APIBillingSnapshot?
    private(set) var cycle: APIBillingSnapshot?
    private(set) var budget: OpenAIBudget?
    private let preferenceKey: String?
    private(set) var isRefreshing = false
    private(set) var hasCredential = false
    private(set) var errorMessage: String?
    private(set) var credentialRevision = UUID()
    @ObservationIgnored private let client: OpenAIBillingClient
    @ObservationIgnored private let readKey: () throws -> String?
    @ObservationIgnored private let writeKey: (String) throws -> Void
    @ObservationIgnored private var task: Task<(APIBillingSnapshot, APIBillingSnapshot?), Error>?
    private var generation = UUID()
    private var fingerprint: String?
    private var lastAttempt: Date?

    init(client: OpenAIBillingClient = OpenAIBillingClient(),
         accountID: UUID? = nil, defaultBudget: OpenAIBudget? = nil,
         readKey: @escaping () throws -> String? = { try APIKeychain().read() },
         writeKey: @escaping (String) throws -> Void = { try APIKeychain().save($0) }) {
        preferenceKey = accountID.map { "openai.budget." + $0.uuidString }
        budget = defaultBudget
        if let preferenceKey, let settings = UserDefaults.standard.dictionary(forKey: preferenceKey),
           let day = settings["day"] as? Int, (1...31).contains(day),
           let text = settings["amount"] as? String, let amount = Decimal(string: text), amount > 0 {
            budget = OpenAIBudget(amount: amount, day: day)
        }
        self.client = client
        self.readKey = readKey
        self.writeKey = writeKey
    }

    func setBudget(_ value: OpenAIBudget) {
        guard value.amount > 0, (1...31).contains(value.day), value != budget else { return }
        if let preferenceKey {
            UserDefaults.standard.set(["amount": NSDecimalNumber(decimal: value.amount).stringValue,
                                       "day": value.day], forKey: preferenceKey)
        }
        if budget?.day != value.day { invalidate() }
        budget = value
    }

    func currentCycle(at now: Date) -> APIBillingSnapshot? {
        guard let budget, let cycle, cycle.periodStart == budget.interval(at: now).start else { return nil }
        return cycle
    }

    func checkCredential() {
        do { _ = try credential() }
        catch { invalidate(); hasCredential = false; fingerprint = nil; errorMessage = Self.safeMessage(error) }
    }

    @discardableResult
    func saveCredential(_ text: String) -> Bool {
        do {
            let key = try APIKeychain.extract(from: text)
            try writeKey(key)
            invalidate()
            credentialRevision = UUID()
            fingerprint = Self.digest(key)
            hasCredential = true
            errorMessage = nil
            return true
        } catch { errorMessage = Self.safeMessage(error); return false }
    }

    func refresh(force: Bool = false, now: Date = .now) async {
        let key: String
        do {
            guard let credential = try credential() else { return }
            key = credential
        } catch { invalidate(); hasCredential = false; fingerprint = nil; errorMessage = Self.safeMessage(error); return }
        guard !isRefreshing else { return }
        let budget = self.budget
        let start = budget?.interval(at: now).start
        if !force, cycle?.periodStart == start, let lastAttempt, now >= lastAttempt, now.timeIntervalSince(lastAttempt) < 300,
           snapshot?.periodStart == APIBillingSnapshot.monthStart(at: now) { return }
        let ticket = generation
        isRefreshing = true
        lastAttempt = now
        errorMessage = nil
        let client = client
        let pending = Task { () throws -> (APIBillingSnapshot, APIBillingSnapshot?) in
            let month = try await client.load(key: key, now: now)
            guard let budget, let start else { return (month, nil) }
            try Task.checkCancellation()
            var cycle = month
            if start != month.periodStart {
                cycle = try await client.load(key: key, now: now, cycleStart: start)
            }
            if cycle.costs.value?.usd != nil {
                // Recompute from raw costs on every refresh, including late postings.
                // The instant before reset also handles short months for days 29–31.
                let previous = budget.interval(at: start.addingTimeInterval(-1))
                cycle.previousCycleCosts = try await client.loadCosts(key: key, interval: previous)
            }
            return (month, cycle)
        }
        task = pending
        do {
            let loaded = try await pending.value
            guard ticket == generation else { return }
            (snapshot, cycle) = loaded
        } catch is CancellationError {
            // Replacing a credential invalidates the old request and all old account data.
        } catch {
            guard ticket == generation else { return }
            errorMessage = Self.safeMessage(error)
        }
        guard ticket == generation else { return }
        isRefreshing = false
        task = nil
    }

    private func credential() throws -> String? {
        let key = try readKey()
        let identity = key.map(Self.digest)
        if fingerprint != identity { invalidate(); fingerprint = identity }
        hasCredential = key != nil
        return key
    }

    func invalidate() {
        task?.cancel()
        task = nil
        generation = UUID()
        snapshot = nil
        cycle = nil
        lastAttempt = nil
        isRefreshing = false
        errorMessage = nil
    }

    private static func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func safeMessage(_ error: Error) -> String {
        (error as? APIBillingError)?.localizedDescription ?? APIBillingError.unavailable.localizedDescription
    }
}
