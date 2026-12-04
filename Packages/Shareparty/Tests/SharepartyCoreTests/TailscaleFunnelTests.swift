import Foundation
import Testing
@testable import SharepartyCore

@Suite struct TailscaleFunnelTests {
    private func json(_ s: String) -> Data { Data(s.utf8) }

    private func status(backend: String = "Running", caps: [String]) -> Data {
        let list = caps.map { "\"\($0)\"" }.joined(separator: ",")
        return json(#"{"BackendState":"\#(backend)","Self":{"DNSName":"mac.tail1.ts.net.","Capabilities":[\#(list)]}}"#)
    }

    @Test func aRunningNodeWithFunnelOn443IsAvailable() {
        let data = status(caps: ["funnel", "https", "https://tailscale.com/cap/funnel-ports?ports=443,8443,10000"])
        #expect(TailscaleFunnel.parseAvailability(statusJSON: data) == .available(url: "https://mac.tail1.ts.net/"))
        // Without the optional ports attribute the defaults (443 included) apply.
        #expect(TailscaleFunnel.parseAvailability(statusJSON: status(caps: ["funnel", "https"]))
                == .available(url: "https://mac.tail1.ts.net/"))
    }

    @Test func missingCapabilitiesOrPortMeanNotPermitted() {
        #expect(TailscaleFunnel.parseAvailability(statusJSON: status(caps: ["https"])) == .notPermitted)
        #expect(TailscaleFunnel.parseAvailability(statusJSON: status(caps: ["funnel"])) == .notPermitted)
        let only8443 = status(caps: ["funnel", "https", "https://tailscale.com/cap/funnel-ports?ports=8443"])
        #expect(TailscaleFunnel.parseAvailability(statusJSON: only8443) == .notPermitted)
    }

    @Test func aStoppedNodeIsNotRunning() {
        #expect(TailscaleFunnel.parseAvailability(statusJSON: status(backend: "NeedsLogin", caps: []))
                == .notRunning("Tailscale is NeedsLogin."))
        #expect(TailscaleFunnel.parseAvailability(statusJSON: json("not json")) != .available(url: ""))
    }

    @Test func anEmptyServeConfigMeansNothingOn443() {
        #expect(TailscaleFunnel.parseTarget(serveConfigJSON: json("{}")) == .none)
    }

    @Test func sharepartysOwnHandlerIsRecognisedWithItsPort() {
        let config = json(#"""
        {"TCP":{"443":{"HTTPS":true}},
         "Web":{"mac.tail1.ts.net:443":{"Handlers":{"/":{"Proxy":"https+insecure://127.0.0.1:8443"}}}},
         "AllowFunnel":{"mac.tail1.ts.net:443":true}}
        """#)
        #expect(TailscaleFunnel.parseTarget(serveConfigJSON: config) == .ours(port: 8443))
    }

    @Test func anythingElseOn443IsForeignAndLeftAlone() {
        let otherProxy = json(#"{"Web":{"mac.tail1.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:3000"}}}}}"#)
        #expect(TailscaleFunnel.parseTarget(serveConfigJSON: otherProxy) == .foreign("http://127.0.0.1:3000"))

        let extraPath = json(#"""
        {"Web":{"mac.tail1.ts.net:443":{"Handlers":{"/":{"Proxy":"https+insecure://127.0.0.1:8443"},
                                                   "/docs":{"Path":"/Users/x/docs"}}}}}
        """#)
        if case .foreign = TailscaleFunnel.parseTarget(serveConfigJSON: extraPath) {} else {
            Issue.record("a config with more than shareparty's handler must count as foreign")
        }

        let tcp = json(#"{"TCP":{"443":{"TCPForward":"127.0.0.1:22"}}}"#)
        #expect(TailscaleFunnel.parseTarget(serveConfigJSON: tcp) == .foreign("a TCP forward"))

        // Other ports don't matter.
        let other = json(#"{"Web":{"mac.tail1.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:3000"}}}}}"#)
        #expect(TailscaleFunnel.parseTarget(serveConfigJSON: other) == .none)
    }

    @Test func ownPortOnlyMatchesTheLocalInsecureHTTPSProxy() {
        #expect(TailscaleFunnel.ownPort("https+insecure://127.0.0.1:51234") == 51234)
        #expect(TailscaleFunnel.ownPort("https+insecure://127.0.0.1:8443/") == 8443)
        #expect(TailscaleFunnel.ownPort("https+insecure://localhost:8443") == nil)
        #expect(TailscaleFunnel.ownPort("http://127.0.0.1:8443") == nil)
        #expect(TailscaleFunnel.proxyTarget(port: 8443) == "https+insecure://127.0.0.1:8443")
    }

    @Test func theCLIRunnerCapturesOutputAndTimesOut() async throws {
        let echo = TailscaleFunnel(executable: URL(fileURLWithPath: "/bin/echo"))
        let ok = try await echo.run(["hello"])
        #expect(ok.status == 0)
        #expect(String(decoding: ok.stdout, as: UTF8.self) == "hello\n")

        let sleep = TailscaleFunnel(executable: URL(fileURLWithPath: "/bin/sleep"))
        let slow = try await sleep.run(["5"], timeout: 0.3)
        #expect(slow.timedOut)
    }
}
