import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdCore
import HummingbirdTLS
import HummingbirdHTTP2
import NIOCore
import NIOSSL
import SharepartyCore

/// Request context that also knows the client's address. Mirrors `BasicRequestContext` plus the
/// remote address, so the activity log can record where a request came from (lost behind a proxy,
/// see CONCEPT.md "Reachability and the internet path").
public struct ServerContext: RequestContext, RemoteAddressRequestContext {
    public var coreContext: CoreRequestContextStorage
    public let remoteAddress: SocketAddress?
    /// Set by `AuthResolverMiddleware` from the session cookie; nil means not signed in.
    public var authDeviceId: UUID?
    /// The real client address behind a local reverse proxy (Tailscale Funnel), taken from
    /// `X-Forwarded-For` by `ForwardedClientMiddleware`. Nil for direct connections.
    public var forwardedClientIP: String?

    public init(source: ApplicationRequestContextSource) {
        self.coreContext = .init(source: source)
        self.remoteAddress = source.channel.remoteAddress
        self.authDeviceId = nil
        self.forwardedClientIP = nil
    }

    /// The client's address for the activity log and the login rate limit: the forwarded address when
    /// the request came through the local proxy, else the TCP peer.
    public var clientIP: String { forwardedClientIP ?? remoteAddress?.ipAddress ?? "?" }

    /// Which address to attribute a request to. `X-Forwarded-For` is honoured only when the TCP peer is
    /// loopback, i.e. the local Tailscale proxy, which overwrites the header with the real client
    /// address (verified: a client-supplied value does not survive). From any other peer the header is
    /// client-controlled and ignored, so it can't be used to dodge the rate limit. The last entry is
    /// used, being the one the nearest proxy appended.
    static func clientIP(remote: String?, forwardedFor: String?) -> String {
        if let remote, isLoopback(remote), let forwardedFor,
           let last = forwardedFor.split(separator: ",").last?
               .trimmingCharacters(in: .whitespaces), !last.isEmpty {
            return last
        }
        return remote ?? "?"
    }

    static func isLoopback(_ ip: String) -> Bool {
        ip.hasPrefix("127.") || ip == "::1" || ip.hasPrefix("::ffff:127.")
    }

    /// Encode/decode JSON dates as ISO8601, so the web UI's `new Date(…)` parses them correctly
    /// (the default strategy would emit a bare reference-date number and shift every timestamp).
    public var responseEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public var requestDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// A static web asset (page, script, style) served from the app bundle.
public struct WebAsset: Sendable {
    public let data: [UInt8]
    public let contentType: String
    public init(data: [UInt8], contentType: String) {
        self.data = data
        self.contentType = contentType
    }
}

/// Serves the single-page web UI. The app backs this with the bundle's `Web/` folder; tests back it
/// with an in-memory map.
public protocol WebProvider: Sendable {
    func asset(_ path: String) -> WebAsset?
}

public struct InMemoryWebProvider: WebProvider {
    private let assets: [String: WebAsset]
    public init(_ assets: [String: WebAsset]) { self.assets = assets }
    public func asset(_ path: String) -> WebAsset? { assets[path] }
}

/// The optional content-encryption layer (CONCEPT.md "Content encryption"): when present, payloads
/// are encrypted on the wire with `key`, and `wrappedKey` is the password-wrapped blob the browser
/// fetches and unwraps. Absent means the layer is off.
public struct ContentEncryption: Sendable {
    public let key: SymmetricKey
    public let wrappedKey: Data
    public init(key: SymmetricKey, wrappedKey: Data) {
        self.key = key
        self.wrappedKey = wrappedKey
    }
}

public struct ServerConfiguration: Sendable {
    public var bindAddress: String
    public var port: Int
    public var tls: ServerIdentity?
    public var uploads: Uploads
    public var encryption: ContentEncryption?

    public init(bindAddress: String = "0.0.0.0", port: Int = 8443, tls: ServerIdentity? = nil,
                uploads: Uploads = .temporary, encryption: ContentEncryption? = nil) {
        self.bindAddress = bindAddress
        self.port = port
        self.tls = tls
        self.uploads = uploads
        self.encryption = encryption
    }
}

/// Strict CSP without inline script, nosniff (CONCEPT.md "Hardening").
public struct SecurityHeadersMiddleware<Context: RequestContext>: RouterMiddleware {
    public init() {}
    public func handle(_ request: Request, context: Context,
                       next: (Request, Context) async throws -> Response) async throws -> Response {
        var response = try await next(request, context)
        response.headers[.contentSecurityPolicy] =
            "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
        response.headers[.xContentTypeOptions] = "nosniff"
        response.headers[.referrerPolicy] = "no-referrer"
        if response.headers[.cacheControl] == nil { response.headers[.cacheControl] = "no-store" }
        return response
    }
}

/// Attributes requests that arrive through the local Tailscale proxy to the real client, so the login
/// rate limit and the activity log see each internet client separately instead of one shared
/// `127.0.0.1`. See `ServerContext.clientIP(remote:forwardedFor:)` for when the header is trusted.
public struct ForwardedClientMiddleware: RouterMiddleware {
    public init() {}
    public func handle(_ request: Request, context: ServerContext,
                       next: (Request, ServerContext) async throws -> Response) async throws -> Response {
        var context = context
        if let remote = context.remoteAddress?.ipAddress, ServerContext.isLoopback(remote),
           let forwarded = request.headers[.xForwardedFor] {
            context.forwardedClientIP = ServerContext.clientIP(remote: remote, forwardedFor: forwarded)
        }
        return try await next(request, context)
    }
}

extension HTTPField.Name {
    static let xForwardedFor = Self("X-Forwarded-For")!
    static let xContentTypeOptions = Self("X-Content-Type-Options")!
    static let referrerPolicy = Self("Referrer-Policy")!
    static let xFilename = Self("X-Filename")!
    static let xEncrypted = Self("X-Encrypted")!
    static let serviceWorkerAllowed = Self("Service-Worker-Allowed")!
}

/// Builds and runs the shareparty HTTP server. The app owns one of these and starts/stops it; the
/// same routes are driven directly by the app and the share extension through the service layer.
public struct SharepartyServer: Sendable {
    let store: Store
    let web: WebProvider
    let credentials: Credentials
    let configuration: ServerConfiguration

    public init(store: Store, web: WebProvider, credentials: Credentials,
                configuration: ServerConfiguration) {
        self.store = store
        self.web = web
        self.credentials = credentials
        self.configuration = configuration
    }

    public func router() -> Router<ServerContext> {
        let router = Router(context: ServerContext.self)
        router.add(middleware: ForwardedClientMiddleware())
        router.add(middleware: SecurityHeadersMiddleware())
        router.add(middleware: CSRFMiddleware())
        router.add(middleware: AuthResolverMiddleware(store: store))
        Routes(store: store, web: web, credentials: credentials,
               uploads: configuration.uploads, rateLimiter: LoginRateLimiter(),
               encryption: configuration.encryption)
            .register(on: router)
        return router
    }

    func buildApplication(onBound: (@Sendable (Int) async -> Void)? = nil) throws -> some ApplicationProtocol {
        let serverBuilder: HTTPServerBuilder
        if let tls = configuration.tls {
            let config = TLSConfiguration.makeServerConfiguration(
                certificateChain: try NIOSSLCertificate
                    .fromPEMBytes(Array(tls.certificatePEM.utf8)).map { .certificate($0) },
                privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(tls.privateKeyPEM.utf8), format: .pem))
            )
            // HTTP/2 over TLS via ALPN (CONCEPT.md "Architecture"): HTTP/1.1 clients still negotiate
            // down, and h2 lets Chromium stream an encrypted upload body (HTTP/1.1 forbids a streamed
            // request body there).
            serverBuilder = try .http2Upgrade(tlsConfiguration: config)
        } else {
            serverBuilder = .http1()
        }
        return Application(
            router: router(),
            server: serverBuilder,
            configuration: .init(address: .hostname(configuration.bindAddress, port: configuration.port)),
            onServerRunning: { channel in
                // The actual bound port — the one the kernel chose when the configured port is 0.
                if let port = channel.localAddress?.port { await onBound?(port) }
            }
        )
    }

    /// Runs until the surrounding task is cancelled; Hummingbird shuts down gracefully on cancel.
    /// `onBound` is called once the listening socket is up, with the port actually bound — the same as
    /// the configured port, or the kernel-chosen one when the configuration asked for port 0.
    public func run(onBound: (@Sendable (Int) async -> Void)? = nil) async throws {
        try await buildApplication(onBound: onBound).runService()
    }
}
