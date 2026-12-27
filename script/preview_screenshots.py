#!/usr/bin/env python3
"""Open an isolated screenshot preview using actual SwiftUI views and synthetic data.

Requires macOS and Xcode. The temporary preview app has a unique bundle ID.
Its copied usage store, reset client and rate history use in-memory fixtures;
it never starts the real app delegate, reads Codex records, or calls ChatGPT.
Temporary build files are retained for inspection, without deleting anything.
"""

import pathlib
import plistlib
import subprocess
import tempfile
import uuid
import argparse


ROOT = pathlib.Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--work-dir', type=pathlib.Path, help='Fresh directory for the retained preview build')
parser.add_argument('--no-open', action='store_true', help='Build the isolated preview without launching it')
args = parser.parse_args()
WORK = args.work_dir.resolve() if args.work_dir else pathlib.Path(tempfile.mkdtemp(prefix="codex-health-screenshots-"))
WORK.mkdir(parents=True, exist_ok=True)
APP = WORK / "Codex Health Preview.app"
SOURCES = WORK / "Sources"
SOURCES.mkdir()
(APP / "Contents/MacOS").mkdir(parents=True)
(APP / "Contents/Resources").mkdir()

usage_store = """import Foundation
import Observation
import WidgetKit

extension Notification.Name {
    static let codexHealthUsageDidRefresh = Notification.Name("codexHealthUsageDidRefresh")
}

@MainActor @Observable final class UsageStore {
    static let shared = UsageStore()
    let resetHistory = ResetHistoryStore()
    var usesGrok = false
    let grokLoading = false
    let grokMessage: String? = "演示数据"
    func selectGrok(_ enabled: Bool) { usesGrok = enabled }
    func syncGrokLogin() {}
    func grokSample(at now: Date) -> QuotaSampleState {
        QuotaSampleState(percent: 32, sampledAt: ScreenshotFixture.now,
                         resetsAt: ScreenshotFixture.now.addingTimeInterval(86400), now: now)
    }
    var snapshot = ScreenshotFixture.snapshot
    func cycleSamples() -> [QuotaCyclePoint] { [] }
    var isRefreshing = false
    var isWaitingForQuota = false
    var errorMessage: String?
    var refreshFeedback: UsageRefreshFeedback?
    var lastSuccessfulRefresh: Date? = .now
    var processedFiles = 0
    var totalFiles = 0
    var readFiles = 0
    var reusedFiles = 0
    var loadingMessage: String { "" }
    var selectedCodexPath: String { "/demo/codex" }
    var context: CodexDataContext? { CodexDataContext(source: CodexDataSource(root: URL(fileURLWithPath: "/demo/.codex")), accountIdentity: "demo", since: ScreenshotFixture.now) }
    var dataSourceDescription: String { "演示数据" }
    var accountStatus: String { "演示账户" }
    var quotaWaitingMessage: String { "等待演示采样" }
    var measuredVelocity: RateVelocity? { RateVelocity(percentPerHour: 0.35, windowsUsed: [1, 6, 24]) }
    @discardableResult func synchronizeContext() -> Bool { false }
    func refresh(force: Bool = false, userInitiated: Bool = false) async {}
    func refreshIfNeeded() async {}
    func chooseCodexFolder() {}
    func requestCodexFolderIfNeeded() {}
}

"""

for path in sorted((ROOT / "Sources/CodexMeter").rglob("*.swift")):
    source = path.read_text()
    if path.name == "CodexMeterApp.swift":
        source = source.replace("@main\n", "")
    elif path.name == "UsageStore.swift":
        feedback = source[source.index("struct UsageRefreshFeedback:"):source.index("@MainActor")]
        source = usage_store + feedback + source[source.index("struct CachedQuotaRate:"):]
    elif path.name == "TaskMonitor.swift":
        # Exercise the task filters without resolving a real session directory.
        source = source[:source.index("actor TaskMonitorReader {")] + """actor TaskMonitorReader {
    static let shared = TaskMonitorReader()
    func read(source: CodexDataSource, includeTitles: Bool) async throws -> [MonitoredTask] {
        [MonitoredTask(id: "demo-1", project: "aurora-app", phase: .running,
                       lastActivity: ScreenshotFixture.now, conversationTitle: includeTitles ? "检查首页用量" : nil),
         MonitoredTask(id: "demo-2", project: "canvas-ui", phase: .failed,
                       lastActivity: ScreenshotFixture.now, conversationTitle: includeTitles ? "排查图表布局" : nil)]
    }
}
"""
    elif path.name == "GrokBuildView.swift":
        source = source.replace("GrokLoginWindow.shared.open(store: store)", "()")
    elif path.name == "ResetHistoryClient.swift":
        source = source[:source.index("actor ResetHistoryClient {")] + """actor ResetHistoryClient {
    func load(context: CodexDataContext, knownEvents: [ResetHistoryEvent] = []) async throws -> [ResetHistoryEvent] {
        [ResetHistoryEvent(id: "demo-used", kind: "used", occurredAt: ScreenshotFixture.now.addingTimeInterval(-86400)),
         ResetHistoryEvent(id: "demo-granted", kind: "granted", occurredAt: ScreenshotFixture.now.addingTimeInterval(-3 * 86400))]
    }
    func balance(context: CodexDataContext) async throws -> ResetCardBalance {
        ResetCardBalance(availableCount: 2, nextExpiration: ScreenshotFixture.now.addingTimeInterval(172800))
    }
    static func sorted(_ events: some Sequence<ResetHistoryEvent>) -> [ResetHistoryEvent] {
        events.sorted { $0.occurredAt == $1.occurredAt ? $0.id < $1.id : $0.occurredAt > $1.occurredAt }
    }
}
"""
    (SOURCES / path.name).write_text(source)

widget = (ROOT / "Sources/CodexMeterWidget/CodexMeterWidget.swift").read_text().replace("@main\n", "")
widget += """

struct DocumentationWidgetPreview: View {
    private var entry: UsageEntry {
        UsageEntry(date: ScreenshotFixture.now, usage: ScreenshotFixture.widgetUsage)
    }
    var body: some View {
        HStack(spacing: 20) {
            CodexMeterWidgetView(entry: entry, family: .systemSmall)
                .padding(16).frame(width: 190, height: 190)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
            CodexMeterWidgetView(entry: entry, family: .systemMedium)
                .padding(16).frame(width: 380, height: 190)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
        }
        .padding(20)
    }
}
"""
(SOURCES / "CodexMeterWidget.swift").write_text(widget)
entry = 'DocumentationSnapshotApp.swift'
(SOURCES / "ScreenshotApp.swift").write_text((ROOT / 'script' / entry).read_text())

with (ROOT / "Resources/Info.plist").open("rb") as handle:
    app_info = plistlib.load(handle)
info = {
    "CFBundleExecutable": "ScreenshotPreview",
    "CFBundleIdentifier": "local.codexhealth.screenshots." + uuid.uuid4().hex,
    "CFBundleName": "Codex Health Preview",
    "CFBundleShortVersionString": app_info["CFBundleShortVersionString"],
    "CFBundleVersion": app_info["CFBundleVersion"],
    "CFBundlePackageType": "APPL",
    "LSMinimumSystemVersion": "15.0",
    "NSPrincipalClass": "NSApplication",
    "NSHighResolutionCapable": True,
}
with (APP / "Contents/Info.plist").open("wb") as handle:
    plistlib.dump(info, handle)

print(f"Preview workspace: {WORK}", flush=True)
subprocess.run([
    "xcrun", "actool", str(ROOT / "Resources/Assets.xcassets"),
    "--compile", str(APP / "Contents/Resources"), "--platform", "macosx",
    "--minimum-deployment-target", "15.0", "--target-device", "mac",
], check=True)
subprocess.run([
    "xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
    "-D", "CODEX_HEALTH_PREVIEW",
    *map(str, sorted(SOURCES.glob("*.swift"))),
    "-o", str(APP / "Contents/MacOS/ScreenshotPreview"),
], check=True)
command = ["/usr/bin/open", "-n", str(APP)]
if not args.no_open:
    subprocess.run(command, check=True)
print("Preview ready. Use the sidebar for analysis pages and the 演示预览 menu for appearance, menu and widget previews.")
print("Take screenshots of the window, then quit the preview app when finished.")
