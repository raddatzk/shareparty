import Foundation
import Hummingbird
import SharepartyCore

/// The session cookie (CONCEPT.md "Login and session"): the `__Host-` prefix forces Secure, Path=/
/// and no Domain, so the browser only sends it back over HTTPS to exactly this host.
enum SessionCookie {
    static let name = "__Host-sp_session"

    static func set(_ token: String) -> Cookie {
        Cookie(name: name, value: token, maxAge: 30 * 86400, path: "/",
               secure: true, httpOnly: true, sameSite: .strict)
    }

    static func clear() -> Cookie {
        Cookie(name: name, value: "", maxAge: 0, path: "/",
               secure: true, httpOnly: true, sameSite: .strict)
    }
}

/// Resolves the session cookie into an authenticated device id and puts it on the context. It never
/// rejects; `RequireAuthMiddleware` does the gating, so public routes can still read the identity.
struct AuthResolverMiddleware: RouterMiddleware {
    let store: Store

    func handle(_ request: Request, context: ServerContext,
                next: (Request, ServerContext) async throws -> Response) async throws -> Response {
        var context = context
        if let token = request.cookies[SessionCookie.name]?.value, !token.isEmpty {
            context.authDeviceId = try await store.validateSession(token)
        }
        return try await next(request, context)
    }
}

/// Rejects a request that has no valid session.
struct RequireAuthMiddleware: RouterMiddleware {
    func handle(_ request: Request, context: ServerContext,
                next: (Request, ServerContext) async throws -> Response) async throws -> Response {
        guard context.authDeviceId != nil else { throw HTTPError(.unauthorized) }
        return try await next(request, context)
    }
}

/// CSRF defence (CONCEPT.md "Hardening"): every state-changing request must carry an `Origin` whose
/// host matches the request's host. Browsers set `Origin` on such requests; a cross-site form or
/// fetch cannot forge it.
struct CSRFMiddleware: RouterMiddleware {
    private static let unsafe: Set<HTTPRequest.Method> = [.post, .put, .delete, .patch]

    func handle(_ request: Request, context: ServerContext,
                next: (Request, ServerContext) async throws -> Response) async throws -> Response {
        if Self.unsafe.contains(request.method) {
            let authorityHost = request.head.authority?.split(separator: ":").first.map(String.init)
            guard let origin = request.headers[.origin],
                  let originHost = URL(string: origin)?.host,
                  let authorityHost, originHost == authorityHost
            else { throw HTTPError(.forbidden, message: "bad or missing Origin") }
        }
        return try await next(request, context)
    }
}

/// Per-IP rate limit for login with a growing lockout after failures (CONCEPT.md "Login and session"):
/// 2 s, 4 s, 8 s … doubling up to a 5-minute cap. The cap is sized for internet exposure through the
/// funnel, where scanners probe within minutes; it still lets a mistyped password through again
/// quickly. Behind the funnel the IP is the real client's (see `ForwardedClientMiddleware`), so one
/// client's failures don't lock out another.
actor LoginRateLimiter {
    private struct Entry { var failures: Int; var blockedUntil: Date }
    private var byIP: [String: Entry] = [:]
    private let cap: TimeInterval

    init(capSeconds: TimeInterval = 300) { self.cap = capSeconds }

    /// Seconds the caller must wait, or nil when an attempt is allowed now.
    func retryAfter(_ ip: String) -> Int? {
        guard let entry = byIP[ip] else { return nil }
        let wait = entry.blockedUntil.timeIntervalSinceNow
        return wait > 0 ? Int(wait.rounded(.up)) : nil
    }

    func recordFailure(_ ip: String) {
        var entry = byIP[ip] ?? Entry(failures: 0, blockedUntil: .distantPast)
        entry.failures += 1
        let delay = min(pow(2.0, Double(entry.failures)), cap) // 2 s, 4 s, 8 s … capped
        entry.blockedUntil = Date().addingTimeInterval(delay)
        byIP[ip] = entry
    }

    func recordSuccess(_ ip: String) {
        byIP[ip] = nil
    }
}
