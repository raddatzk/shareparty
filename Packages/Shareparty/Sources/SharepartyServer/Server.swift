import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdCore
import HummingbirdTLS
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

    public init(source: ApplicationRequestContextSource) {
        self.coreContext = .init(source: source)
        self.remoteAddress = source.channel.remoteAddress
        self.authDeviceId = nil
    }

    public var clientIP: String { remoteAddress?.ipAddress ?? "?" }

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

public struct ServerConfiguration: Sendable {
    public var bindAddress: String
    public var port: Int
    public var tls: ServerIdentity?
    public var uploads: Uploads

    public init(bindAddress: String = "0.0.0.0", port: Int = 8443, tls: ServerIdentity? = nil,
                uploads: Uploads = .temporary) {
        self.bindAddress = bindAddress
        self.port = port
        self.tls = tls
        self.uploads = uploads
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

extension HTTPField.Name {
    static let xContentTypeOptions = Self("X-Content-Type-Options")!
    static let referrerPolicy = Self("Referrer-Policy")!
    static let xFilename = Self("X-Filename")!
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
        router.add(middleware: SecurityHeadersMiddleware())
        router.add(middleware: CSRFMiddleware())
        router.add(middleware: AuthResolverMiddleware(store: store))
        Routes(store: store, web: web, credentials: credentials,
               uploads: configuration.uploads, rateLimiter: LoginRateLimiter())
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
            serverBuilder = try .tls(tlsConfiguration: config)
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
