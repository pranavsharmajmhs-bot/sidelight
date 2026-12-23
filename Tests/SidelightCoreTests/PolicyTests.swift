import CoreGraphics
import Foundation
import Testing
@testable import SidelightCore
import SidelightFakes

@Suite struct PolicyTests {
    private let policy = ActionPolicy()
    private let click = AssistantAction.click(.left, count: 1, at: .zero, [])
    private func app(_ id: String, role: String? = "AXButton", label: String? = "Next", secure: Bool = false, defaultButton: String? = nil) -> TargetInfo {
        TargetInfo(appName: "App", bundleID: id, role: role, label: label, isSecureField: secure, defaultButton: defaultButton)
    }
    private func outcome(_ d: PolicyDecision) -> String {
        switch d { case .allow: "allow"; case .confirm(let c): c.grantKey == nil ? "ask once" : "ask"; case .deny: "deny" }
    }

    @Test(arguments: ["Send", "Delete Draft", "Place Order", "Pay $20.00", "Don’t Save", "SUBMIT", "Buy now", "Sign Out"])
    func sensitiveLabelsAlwaysAsk(label: String) {
        let target = app("x", label: label)
        #expect(outcome(policy.decide(click, targets: [target], grants: ["app:x", "unlabelled:x"])) == "ask once")
    }

    @Test(arguments: ["Next", "Address", "Paypal settings", "Sender", "Display", "Bookmarks"])
    func ordinaryLabelsPassOnceTheAppIsGranted(label: String) {
        #expect(policy.decide(click, targets: [app("x", label: label)], grants: ["app:x"]) == .allow)
    }

    @Test func passwordsSystemPromptsAndOwnControlsAreOffLimits() {
        let all: Set<String> = ["app:x", "app:com.apple.SecurityAgent"]
        #expect(outcome(policy.decide(.type("hunter2"), targets: [app("x", secure: true)], grants: all)) == "deny")
        #expect(outcome(policy.decide(click, targets: [app("com.apple.SecurityAgent")], grants: all)) == "deny")
        #expect(outcome(policy.decide(click, targets: [TargetInfo(appName: "Sidelight", isSidelight: true)], grants: all)) == "deny")
        #expect(outcome(policy.decide(.key(KeyChord(.named(.space), [.control, .option]), times: 1), targets: [app("x")], grants: all)) == "deny")
        #expect(outcome(policy.decide(.key(KeyChord(.character("y"), [.control, .option]), times: 1), targets: [app("x")], grants: all)) == "deny")
    }

    @Test func returnIsJudgedByWhereItLands() {
        let key = AssistantAction.key(KeyChord(.named(.return)), times: 1)
        func decide(_ t: TargetInfo, _ a: AssistantAction? = nil) -> String { outcome(policy.decide(a ?? key, targets: [t], grants: ["app:\(t.appKey)"])) }
        #expect(decide(app("com.apple.Terminal")) == "ask once")
        #expect(decide(app("com.apple.Terminal"), .type("rm -rf x\n")) == "ask once")
        #expect(decide(app("com.apple.Terminal"), .type("ls")) == "allow")
        for key in ["ctrl+m", "ctrl+j"] { #expect(decide(app("com.apple.Terminal"), .key(KeyChord.parse(key)!, times: 1)) == "ask once") }
        #expect(decide(app("com.apple.MobileSMS")) == "ask once")
        #expect(decide(app("com.google.Chrome", role: "AXTextArea")) == "ask once")
        #expect(decide(app("com.google.Chrome", role: "AXTextField")) == "allow")
        #expect(decide(app("x", role: "AXTextField", defaultButton: "Delete")) == "ask once")
    }

    @Test func unknownTargetsAsk() {
        #expect(outcome(policy.decide(click, targets: [nil], grants: [])) == "ask")
        #expect(outcome(policy.decide(click, targets: [app("x", label: nil)], grants: ["app:x"])) == "ask")
    }

    @Test func dragsAreJudgedAtBothEnds() {
        let drag = AssistantAction.drag(from: .zero, to: CGPoint(x: 9, y: 9), [])
        #expect(outcome(policy.decide(drag, targets: [app("x"), app("com.apple.dock", label: "Trash")], grants: ["app:x", "app:com.apple.dock"])) == "ask once")
    }

    @Test func excludedAppsAreOffLimits() {
        let strict = ActionPolicy(excludedApps: ["x"])
        #expect(outcome(strict.decide(click, targets: [app("x")], grants: ["app:x"])) == "deny")
    }

    @Test func levels() {
        #expect(outcome(ActionPolicy(level: .guideOnly).decide(click, targets: [app("x")], grants: ["app:x"])) == "deny")
        #expect(outcome(ActionPolicy(level: .askAlways).decide(click, targets: [app("x")], grants: ["app:x"])) == "ask once")
        #expect(ActionPolicy(level: .guideOnly).decide(.drawBox(.zero, .red), targets: [], grants: []) == .allow)
    }
}

@MainActor @Suite struct ApprovalTests {
    @Test func aDeclinedActionNeverHappens() async {
        let h = Harness([.act([.look, .click(10, 10)]), .say("Okay, I won't.")])
        h.inspector.target = TargetInfo(appName: "Mail", bundleID: "m", role: "AXButton", label: "Send")
        h.engine.submit("Send it")
        let question = await h.answer(.decline)
        await h.idle()
        #expect(question?.title.contains("Send") == true && question?.grantKey == nil)
        #expect(h.poster.events.isEmpty)
        #expect(h.results(inRequest: 1).last?.text.contains("declined") == true)
    }

    @Test func approvalCoversOnlyTheControlThatWasShown() async {
        let h = Harness([.act([.look, .click(10, 10)]), .say("ok")])
        h.inspector.target = TargetInfo(appName: "Mail", bundleID: "m", role: "AXButton", label: "Send")
        h.engine.submit("Send it")
        await h.until("a question") { h.engine.pendingApproval != nil }
        h.inspector.target = TargetInfo(appName: "Mail", bundleID: "m", role: "AXButton", label: "Delete All")
        h.engine.resolveApproval(.once)
        await h.idle()
        #expect(h.poster.events.isEmpty)
        #expect(h.results(inRequest: 1).last?.text.contains("changed") == true)
    }

    @Test func grantsEndWithTheTask() async {
        let h = Harness([.act([.look, .click(1, 1), .click(2, 2)]), .say("a"), .act([.look, .click(1, 1)]), .say("b")])
        h.engine.submit("one")
        _ = await h.answer(.forTask)
        await h.idle()
        #expect(h.engine.activity.filter { $0.kind == .controlled }.count == 2)
        h.engine.submit("two")
        #expect(await h.answer(.decline)?.title == "Use Notes?")
        await h.idle()
    }

    @Test func picturesNeedConsentUnlessTheModelIsLocal() async {
        let remote = Harness([.act([.look]), .say("ok")], settings: EngineSettings(), local: false)
        remote.engine.submit("Look")
        #expect(await remote.answer(.decline)?.detail.contains("a scripted model") == true)
        await remote.idle()
        #expect(remote.capturer.captures.isEmpty)

        let local = Harness([.act([.look]), .say("ok")], settings: EngineSettings())
        local.engine.submit("Look")
        await local.idle()
        #expect(local.capturer.captures.count == 1)

        let never = Harness([.act([.look]), .say("ok")], settings: EngineSettings(screenAccess: .never))
        never.engine.submit("Look")
        await never.idle()
        #expect(never.capturer.captures.isEmpty)
    }

    @Test func openingAppsAsksAndUnknownAppsFail() async {
        let h = Harness([.act([.make("open_app", ["name": "Missing"])]), .act([.make("open_app", ["name": "Maps"])]), .say("ok")])
        h.engine.submit("Open Maps")
        #expect(await h.answer(.once)?.title == "Use Maps?")
        await h.idle()
        #expect(h.apps.opened == ["Maps"])
        #expect(h.results(inRequest: 1).first?.isError == true)
    }
}
