import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexMeter

@MainActor
func syntheticAPISettings(_ provider: APIKeychain.Provider) throws -> some View {
    let defaults = try #require(UserDefaults(suiteName: "CodexMeterTests.APIPreview." + UUID().uuidString))
    defaults.set(provider.rawValue, forKey: APISettingsView.providerKey)
    let accounts = APIAccountStore(defaults: defaults,
        credentials: .init(read: { _ in nil }, write: { _,_ in }, remove: { _ in }))
    return APISettingsView(accounts: accounts).defaultAppStorage(defaults)
}

@MainActor
struct APIAccountPresentationTests {
    @Test func allBindingsRenderWithoutChangingTheMenuSelection() async throws {
        _ = NSApplication.shared
        let fixture = try APIAccountStoreTests.Fixture()
        let accounts = fixture.store()
        for provider in APIKeychain.Provider.allCases {
            for label in ["个人", "开发团队"] {
                try accounts.bind(provider: provider, name: label, teamID: UUID().uuidString,
                                  text: "sk-synthetic-" + UUID().uuidString)
            }
        }
        let initial = accounts.menuAccounts
        for session in accounts.sessions.values { await session.refresh(force: false) }
        #expect(accounts.accounts.count == 6)
        #expect(initial.map(\.name) == ["开发团队", "开发团队", "开发团队"])
        let grok = try #require(accounts.accounts.first { $0.provider == .grok })
        let active = try #require(accounts.sessions[grok.id])
        #expect(APIAccountSummary(session: active).value?.contains("25") == true)
        let root = TestFixtureDirectory.root.appendingPathComponent("api-multiple-previews")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        fixture.defaults.set("grok", forKey: APISettingsView.providerKey)
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            try await render(APIMenuSummary(accounts: accounts).padding(16), size: NSSize(width: 320, height: 130), dark: dark,
                             url: root.appendingPathComponent("menu-\(suffix).png"))
            try await render(APIOverview(accounts: accounts, showDetails: { _ in }).padding(20),
                             size: NSSize(width: 820, height: 530), dark: dark,
                             url: root.appendingPathComponent("overview-\(suffix).png"))
            try await render(ScrollView { APIAccountsView(accounts: accounts, focusedAccount: grok.id) },
                             size: NSSize(width: 860, height: 630), dark: dark,
                             url: root.appendingPathComponent("details-\(suffix).png"))
            try await render(APISettingsView(accounts: accounts).defaultAppStorage(fixture.defaults),
                             size: NSSize(width: 520, height: 440), dark: dark,
                             url: root.appendingPathComponent("settings-\(suffix).png"))
        }
        #expect(accounts.menuAccounts == initial)
    }

    private func render(_ content: some View, size: NSSize, dark: Bool, url: URL) async throws {
        let view = content.frame(width: size.width, height: size.height).background(DashboardPalette.canvas)
            .foregroundStyle(DashboardPalette.ink).tint(DashboardPalette.ink)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: view)
        host.setFrameSize(size)
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
    }
}
