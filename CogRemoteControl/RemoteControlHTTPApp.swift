//
//  RemoteControlHTTPApp.swift
//  CogRemoteControl
//
//  NIO HTTP/1.1 host for the REST API. Listens on loopback, or on every
//  interface when LAN access is on; each request is checked by
//  RemoteControlHTTPAuth, routed by RemoteControlHTTPRouter and run on the
//  main actor against the same target the MCP tools use.
//

import Foundation
@preconcurrency import NIOCore
import NIOHTTP1
@preconcurrency import NIOPosix

@available(macOS 13.0, *)
actor RemoteControlHTTPApp {
	private let configuration: RemoteControlHTTPConfiguration
	private let target: any CogRemoteControlTarget
	private let events: RemoteControlEventStream

	private var group: MultiThreadedEventLoopGroup?
	private var channels: [Channel] = []

	init(configuration: RemoteControlHTTPConfiguration, target: any CogRemoteControlTarget) async {
		self.configuration = configuration
		self.target = target
		self.events = await MainActor.run { RemoteControlEventStream(target: target) }
	}

	/// Binds the listening sockets. Throws (port in use, say) without leaving
	/// anything running. The IPv6 socket is optional: some setups have none.
	func start() async throws {
		guard channels.isEmpty else { return }

		#if DEBUG
		RemoteControlDocumentation.assertMatchesRoutes()
		#endif

		let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
		let context = RemoteControlHTTPHandler.Context(configuration: configuration, target: target, events: events)

		let bootstrap = ServerBootstrap(group: group)
			.serverChannelOption(ChannelOptions.backlog, value: 64)
			.serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
			.childChannelInitializer { channel in
				channel.eventLoop.makeCompletedFuture {
					try channel.pipeline.syncOperations.configureHTTPServerPipeline(withErrorHandling: true)
					try channel.pipeline.syncOperations.addHandler(RemoteControlHTTPHandler(context: context))
				}
			}

		let hosts = configuration.allowLAN ? ("0.0.0.0", "::") : ("127.0.0.1", "::1")
		var bound: [Channel] = []
		do {
			bound.append(try await bootstrap.bind(host: hosts.0, port: configuration.port).get())
		} catch {
			try? await group.shutdownGracefully()
			throw error
		}
		// IPv6-only, so it doesn't collide with the IPv4 socket on the port.
		if let v6 = try? await bootstrap
			.serverChannelOption(ChannelOptions.Types.SocketOption(level: .ipv6, name: .ipv6_v6only), value: 1)
			.bind(host: hosts.1, port: configuration.port).get() {
			bound.append(v6)
		}

		self.group = group
		channels = bound
	}

	func stop() async {
		let channels = self.channels
		self.channels = []
		for channel in channels {
			try? await channel.close()
		}
		await MainActor.run { events.stop() }
		try? await group?.shutdownGracefully()
		group = nil
	}
}

/// One connection. Collects a request (head and a capped body), checks it,
/// and answers it; for /v1/events it keeps the connection and streams.
@available(macOS 13.0, *)
private final class RemoteControlHTTPHandler: ChannelInboundHandler, @unchecked Sendable {
	typealias InboundIn = HTTPServerRequestPart
	typealias OutboundOut = HTTPServerResponsePart

	struct Context: Sendable {
		let configuration: RemoteControlHTTPConfiguration
		let target: any CogRemoteControlTarget
		let events: RemoteControlEventStream
	}

	/// Remote-control requests are small; anything larger is refused.
	private static let maxBodyBytes = 64 << 10

	private let context: Context
	private var head: HTTPRequestHead?
	private var body = Data()
	private var bodyTooLarge = false
	/// Set while this connection is an event stream.
	private var eventClientID: UUID?

	init(context: Context) {
		self.context = context
	}

	func channelRead(context channelContext: ChannelHandlerContext, data: NIOAny) {
		switch unwrapInboundIn(data) {
		case let .head(head):
			self.head = head
			body.removeAll(keepingCapacity: true)
			bodyTooLarge = false
		case var .body(buffer):
			guard !bodyTooLarge else { return }
			if body.count + buffer.readableBytes > Self.maxBodyBytes {
				bodyTooLarge = true
				body.removeAll()
			} else if let bytes = buffer.readBytes(length: buffer.readableBytes) {
				body.append(contentsOf: bytes)
			}
		case .end:
			guard let head else { return }
			self.head = nil
			handle(head: head, body: body, tooLarge: bodyTooLarge, channelContext: channelContext)
		}
	}

	func channelInactive(context channelContext: ChannelHandlerContext) {
		endEventStream()
		channelContext.fireChannelInactive()
	}

	func errorCaught(context channelContext: ChannelHandlerContext, error: Error) {
		endEventStream()
		channelContext.close(promise: nil)
	}

	private func endEventStream() {
		guard let id = eventClientID else { return }
		eventClientID = nil
		let events = context.events
		Task { @MainActor in events.remove(id) }
	}

	// MARK: - Requests

	private func handle(head: HTTPRequestHead, body: Data, tooLarge: Bool, channelContext: ChannelHandlerContext) {
		let keepAlive = head.isKeepAlive
		let components = URLComponents(string: head.uri)
		let path = components?.percentEncodedPath ?? head.uri

		let isWebRemote = RemoteControlWebRemote.handles(path)
		let match = RemoteControlHTTPRouter.match(method: head.method, path: path)
		var requiresToken = !isWebRemote
		if case .found(.documentation, _) = match {
			requiresToken = false
		}

		switch RemoteControlHTTPAuth.check(head: head, peer: channelContext.remoteAddress, configuration: context.configuration, requiresToken: requiresToken) {
		case .allowed:
			break
		case let .forbidden(message):
			respond(.error(.forbidden, message), head: head, keepAlive: false, channelContext: channelContext)
			return
		case let .unauthorized(message):
			var response = RemoteControlHTTPResponse.error(.unauthorized, message)
			response.headers.append(("WWW-Authenticate", "Bearer realm=\"Cog\""))
			respond(response, head: head, keepAlive: keepAlive, channelContext: channelContext)
			return
		}

		guard !tooLarge else {
			respond(.error(.payloadTooLarge, "The request body is too large."), head: head, keepAlive: false, channelContext: channelContext)
			return
		}

		if isWebRemote {
			respond(RemoteControlWebRemote.response(method: head.method, path: path), head: head, keepAlive: keepAlive, channelContext: channelContext)
			return
		}

		switch match {
		case .notFound:
			respond(.error(.notFound, "No such endpoint."), head: head, keepAlive: keepAlive, channelContext: channelContext)
		case let .methodNotAllowed(allowed):
			var response = RemoteControlHTTPResponse.error(.methodNotAllowed, "Method not allowed.")
			response.headers.append(("Allow", allowed.map(\.rawValue).joined(separator: ", ")))
			respond(response, head: head, keepAlive: keepAlive, channelContext: channelContext)
		case let .found(.documentation(resource), _):
			respond(RemoteControlDocumentation.response(for: resource), head: head, keepAlive: keepAlive, channelContext: channelContext)
		case .found(.events, _):
			startEventStream(head: head, channelContext: channelContext)
		case let .found(.operation(operation, success), parameters):
			if let failure = Self.validateBody(body, contentType: head.headers.first(name: "Content-Type")) {
				respond(failure, head: head, keepAlive: keepAlive, channelContext: channelContext)
				return
			}
			var query: [String: String] = [:]
			for item in components?.queryItems ?? [] {
				query[item.name] = item.value ?? ""
			}
			let target = context.target
			// The parsed JSON isn't Sendable, so the main actor parses its own.
			let body = body
			let loopBound = NIOLoopBound(channelContext, eventLoop: channelContext.eventLoop)
			Task { @MainActor in
				let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
				let response = RemoteControlHTTPRouter.perform(operation, success: success, parameters: parameters, query: query, body: object, target: target)
				loopBound.eventLoop.execute {
					self.respond(response, head: head, keepAlive: keepAlive, channelContext: loopBound.value)
				}
			}
		}
	}

	/// An empty body is no arguments; otherwise it must be a JSON object, sent
	/// as JSON (which a cross-site form can't send without a preflight).
	/// Returns the error response, or nil when the body is fine.
	private static func validateBody(_ body: Data, contentType: String?) -> RemoteControlHTTPResponse? {
		guard !body.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) else {
			return nil
		}
		let mediaType = contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
		guard mediaType == "application/json" else {
			return .error(.unsupportedMediaType, "Send the request body as application/json.")
		}
		guard (try? JSONSerialization.jsonObject(with: body)) is [String: Any] else {
			return .error(.badRequest, "The request body must be a JSON object.")
		}
		return nil
	}

	private func respond(_ response: RemoteControlHTTPResponse, head: HTTPRequestHead, keepAlive: Bool, channelContext: ChannelHandlerContext) {
		var headers = HTTPHeaders()
		for (name, value) in response.headers {
			headers.add(name: name, value: value)
		}
		headers.replaceOrAdd(name: "Content-Length", value: String(response.body.count))
		headers.replaceOrAdd(name: "Connection", value: keepAlive ? "keep-alive" : "close")
		let responseHead = HTTPResponseHead(version: head.version, status: response.status, headers: headers)
		channelContext.write(wrapOutboundOut(.head(responseHead)), promise: nil)
		if head.method != .HEAD, !response.body.isEmpty {
			var buffer = channelContext.channel.allocator.buffer(capacity: response.body.count)
			buffer.writeBytes(response.body)
			channelContext.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
		}
		let done = channelContext.writeAndFlush(wrapOutboundOut(.end(nil)))
		if !keepAlive {
			done.whenComplete { [channel = channelContext.channel] _ in
				channel.close(promise: nil)
			}
		}
	}

	// MARK: - Events

	private func startEventStream(head: HTTPRequestHead, channelContext: ChannelHandlerContext) {
		var headers = HTTPHeaders()
		headers.add(name: "Content-Type", value: "text/event-stream; charset=utf-8")
		headers.add(name: "Cache-Control", value: "no-cache")
		headers.add(name: "Connection", value: "keep-alive")
		channelContext.writeAndFlush(wrapOutboundOut(.head(HTTPResponseHead(version: head.version, status: .ok, headers: headers))), promise: nil)
		guard head.method != .HEAD else {
			channelContext.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
			return
		}

		let id = UUID()
		eventClientID = id
		let loopBound = NIOLoopBound(channelContext, eventLoop: channelContext.eventLoop)
		let writer: RemoteControlEventStream.Writer = { [handler = self] chunk in
			loopBound.eventLoop.execute {
				let channelContext = loopBound.value
				guard channelContext.channel.isActive else { return }
				var buffer = channelContext.channel.allocator.buffer(capacity: chunk.utf8.count)
				buffer.writeString(chunk)
				channelContext.writeAndFlush(handler.wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
			}
		}
		let events = context.events
		Task { @MainActor in events.add(id, writer: writer) }
	}
}
