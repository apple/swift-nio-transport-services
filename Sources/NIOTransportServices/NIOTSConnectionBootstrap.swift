//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2022 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

#if canImport(Network)
import NIOCore
import Dispatch
import Network

/// A bootstrap that creates and configures a channel for network clients.
///
/// Reuse a ``NIOTSConnectionBootstrap`` after configuring it by calling `connect` multiple times
/// on the same instance. This ensures all your connections share the same `EventLoop` instances.
///
/// Example:
///
/// ```swift
///     let group = NIOTSEventLoopGroup()
///     defer {
///         try! group.syncShutdownGracefully()
///     }
///     let bootstrap = NIOTSConnectionBootstrap(group: group)
///         .channelInitializer { channel in
///             channel.pipeline.addHandler(MyChannelHandler())
///         }
///     try! bootstrap.connect(host: "example.org", port: 12345).wait()
///     // The channel is now connected.
/// ```
///
/// The connected channel operates on `ByteBuffer` as inbound data and `IOData` as outbound data.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public final class NIOTSConnectionBootstrap {
    private let group: EventLoopGroup
    private var _channelInitializer: (@Sendable (Channel) -> EventLoopFuture<Void>)
    private var channelInitializer: (@Sendable (Channel) -> EventLoopFuture<Void>) {
        if let protocolHandlers = self.protocolHandlers {
            let channelInitializer = self._channelInitializer
            return { channel in
                channelInitializer(channel).flatMap {
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandlers(protocolHandlers(), position: .first)
                    }
                }
            }
        } else {
            return self._channelInitializer
        }
    }
    private var connectTimeout: TimeAmount = TimeAmount.seconds(10)
    private var channelOptions = ChannelOptions.Storage()
    private var qos: DispatchQoS?
    private var tcpOptions: NWProtocolTCP.Options = .init()
    private var tlsOptions: NWProtocolTLS.Options?
    private var protocolHandlers: (@Sendable () -> [ChannelHandler])? = nil
    private var nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?

    /// Creates a connection bootstrap for the specified event loop group.
    ///
    /// The `EventLoopGroup` `group` must be compatible, or the program crashes.
    /// ``NIOTSConnectionBootstrap`` is compatible only with ``NIOTSEventLoopGroup`` and the
    /// `EventLoop` instances that ``NIOTSEventLoopGroup/next()`` returns. Use
    /// ``init(validatingGroup:)`` when you can't tell ahead of time whether the
    /// `EventLoopGroup` is compatible.
    ///
    /// - Parameters:
    ///   - group: The `EventLoopGroup` to use.
    public convenience init(group: EventLoopGroup) {
        guard NIOTSBootstraps.isCompatible(group: group) else {
            preconditionFailure(
                "NIOTSConnectionBootstrap is only compatible with NIOTSEventLoopGroup and "
                    + "NIOTSEventLoop. You tried constructing one with \(group) which is incompatible."
            )
        }

        self.init(validatingGroup: group)!
    }

    /// Creates a connection bootstrap for the specified transport services event loop group.
    ///
    /// - Parameters:
    ///   - group: The ``NIOTSEventLoopGroup`` to use.
    public convenience init(group: NIOTSEventLoopGroup) {
        self.init(group: group as EventLoopGroup)
    }

    /// Creates a connection bootstrap after validating that the event loop group is compatible.
    ///
    /// - Parameters:
    ///   - group: The `EventLoopGroup` to use.
    public init?(validatingGroup group: EventLoopGroup) {
        guard NIOTSBootstraps.isCompatible(group: group) else {
            return nil
        }

        self.group = group
        self.channelOptions.append(key: ChannelOptions.socket(IPPROTO_TCP, TCP_NODELAY), value: 1)
        self._channelInitializer = { channel in channel.eventLoop.makeSucceededVoidFuture() }
    }

    /// Initializes the connected channel with the specified closure.
    ///
    /// The most common task in the initializer is adding `ChannelHandler` instances to the
    /// `ChannelPipeline`. The connected `Channel` operates on `ByteBuffer` as inbound data and
    /// `IOData` as outbound data.
    ///
    /// - Parameters:
    ///   - handler: A closure that initializes the provided `Channel`.
    @preconcurrency
    public func channelInitializer(_ handler: @escaping @Sendable (Channel) -> EventLoopFuture<Void>) -> Self {
        self._channelInitializer = handler
        return self
    }

    /// Specifies a channel option to apply to the channel.
    ///
    /// - Parameters:
    ///   - option: The `ChannelOption` to apply.
    ///   - value: The value for the option.
    public func channelOption<Option: ChannelOption>(_ option: Option, value: Option.Value) -> Self {
        channelOptions.append(key: option, value: value)
        return self
    }

    /// Specifies a timeout to apply to a connection attempt.
    ///
    /// - Parameters:
    ///   - timeout: The timeout that applies to the connection attempt.
    public func connectTimeout(_ timeout: TimeAmount) -> Self {
        self.connectTimeout = timeout
        return self
    }

    /// Specifies a quality of service for this connection instead of the event loop default.
    ///
    /// Use this method to schedule high-priority or low-priority workloads.
    public func withQoS(_ qos: DispatchQoS) -> Self {
        self.qos = qos
        return self
    }

    /// Specifies the TCP options to use on the channels.
    public func tcpOptions(_ options: NWProtocolTCP.Options) -> Self {
        self.tcpOptions = options
        return self
    }

    /// Specifies the TLS options to use on the channels.
    public func tlsOptions(_ options: NWProtocolTLS.Options) -> Self {
        self.tlsOptions = options
        return self
    }

    /// Specifies a Multipath service type for this connection instead of the event loop default.
    public func withMultipath(_ type: NWParameters.MultipathServiceType) -> Self {
        self.channelOption(NIOTSChannelOptions.multipathServiceType, value: type)
    }

    /// Customizes the network parameters used to create the connection.
    ///
    /// Use `configurator` to modify the `NWParameters` before the bootstrap creates the connection.
    public func configureNWParameters(
        _ configurator: @Sendable @escaping (NWParameters) -> Void
    ) -> Self {
        self.nwParametersConfigurator = configurator
        return self
    }

    /// Connects a TCP channel to the specified host and port.
    ///
    /// - Parameters:
    ///   - host: The host to connect to.
    ///   - port: The port to connect to.
    /// - Returns: An `EventLoopFuture<Channel>` that delivers the `Channel` when connected.
    public func connect(host: String, port: Int) -> EventLoopFuture<Channel> {
        let validPortRange = Int(UInt16.min)...Int(UInt16.max)
        guard validPortRange.contains(port) else {
            return self.group.next().makeFailedFuture(NIOTSErrors.InvalidPort(port: port))
        }

        guard let actualPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return self.group.next().makeFailedFuture(NIOTSErrors.InvalidPort(port: port))
        }
        return self.connect(endpoint: NWEndpoint.hostPort(host: .init(host), port: actualPort))
    }

    /// Connects a TCP channel to the specified socket address.
    ///
    /// - Parameters:
    ///   - address: The address to connect to.
    /// - Returns: An `EventLoopFuture<Channel>` that delivers the `Channel` when connected.
    public func connect(to address: SocketAddress) -> EventLoopFuture<Channel> {
        self.connect(shouldRegister: true) { channel, promise in
            channel.connect(to: address, promise: promise)
        }
    }

    /// Connects a channel to the specified UNIX domain socket path.
    ///
    /// - Parameters:
    ///   - unixDomainSocketPath: The UNIX domain socket path to connect to.
    /// - Returns: An `EventLoopFuture<Channel>` that delivers the `Channel` when connected.
    public func connect(unixDomainSocketPath: String) -> EventLoopFuture<Channel> {
        do {
            let address = try SocketAddress(unixDomainSocketPath: unixDomainSocketPath)
            return connect(to: address)
        } catch {
            return group.next().makeFailedFuture(error)
        }
    }

    /// Connects a TCP channel to the specified network endpoint.
    ///
    /// - Parameters:
    ///   - endpoint: The `NWEndpoint` to connect to.
    /// - Returns: An `EventLoopFuture<Channel>` that delivers the `Channel` when connected.
    public func connect(endpoint: NWEndpoint) -> EventLoopFuture<Channel> {
        self.connect(shouldRegister: true) { channel, promise in
            channel.triggerUserOutboundEvent(
                NIOTSNetworkEvents.ConnectToNWEndpoint(endpoint: endpoint),
                promise: promise
            )
        }
    }

    /// Connects a channel using an existing network connection.
    ///
    /// - Parameters:
    ///   - connection: The `NWConnection` to wrap.
    /// - Returns: An `EventLoopFuture<Channel>` that delivers the `Channel` when connected.
    public func withExistingNWConnection(_ connection: NWConnection) -> EventLoopFuture<Channel> {
        self.connect(existingNWConnection: connection, shouldRegister: false) { channel, promise in
            channel.registerAlreadyConfigured0(promise: promise)
        }
    }

    private func connect(
        existingNWConnection: NWConnection? = nil,
        shouldRegister: Bool,
        _ connectAction:
            @Sendable @escaping (
                NIOTSConnectionChannel,
                EventLoopPromise<Void>
            ) -> Void
    ) -> EventLoopFuture<Channel> {
        let conn: NIOTSConnectionChannel
        if let newConnection = existingNWConnection {
            conn = NIOTSConnectionChannel(
                wrapping: newConnection,
                on: self.group.next() as! NIOTSEventLoop,
                tcpOptions: self.tcpOptions,
                tlsOptions: self.tlsOptions,
                nwParametersConfigurator: self.nwParametersConfigurator
            )
        } else {
            conn = NIOTSConnectionChannel(
                eventLoop: self.group.next() as! NIOTSEventLoop,
                qos: self.qos,
                tcpOptions: self.tcpOptions,
                tlsOptions: self.tlsOptions,
                nwParametersConfigurator: self.nwParametersConfigurator
            )
        }
        let initializer = self.channelInitializer
        let channelOptions = self.channelOptions

        return conn.eventLoop.flatSubmit { [connectTimeout] in
            channelOptions.applyAllChannelOptions(to: conn).flatMap {
                initializer(conn)
            }.flatMap {
                conn.eventLoop.assertInEventLoop()
                if shouldRegister {
                    return conn.register()
                } else {
                    return conn.eventLoop.makeSucceededVoidFuture()
                }
            }.flatMap {
                let connectPromise: EventLoopPromise<Void> = conn.eventLoop.makePromise()
                connectAction(conn, connectPromise)
                let cancelTask = conn.eventLoop.scheduleTask(in: connectTimeout) {
                    connectPromise.fail(ChannelError.connectTimeout(connectTimeout))
                    conn.close(promise: nil)
                }

                connectPromise.futureResult.whenComplete { (_: Result<Void, Error>) in
                    cancelTask.cancel()
                }
                return connectPromise.futureResult
            }.map { conn }.flatMapErrorThrowing {
                conn.close(promise: nil)
                throw $0
            }
        }
    }

    /// Sets the protocol handlers to add to the front of the channel pipeline after channel initialization.
    ///
    /// The bootstrap adds these handlers to the front of the `ChannelPipeline` immediately after
    /// `channelInitializer` runs. You can set `protocolHandlers` only once per bootstrap. Typically,
    /// you use `protocolHandlers` for a TLS implementation. Most notably, `NIOClientTCPBootstrap`
    /// --- NIO's “universal bootstrap” abstraction --- uses `protocolHandlers` to add the required
    /// `ChannelHandler` instances for TLS implementations.
    @preconcurrency
    public func protocolHandlers(_ handlers: @Sendable @escaping () -> [ChannelHandler]) -> Self {
        precondition(self.protocolHandlers == nil, "protocol handlers can only be set once")
        self.protocolHandlers = handlers
        return self
    }
}

// MARK: Async connect methods with arbitrary payload

@available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
extension NIOTSConnectionBootstrap {
    /// Connects a TCP channel asynchronously to the specified host and port and returns the initializer's result.
    ///
    /// - Parameters:
    ///   - host: The host to connect to.
    ///   - port: The port to connect to.
    ///   - channelInitializer: A closure that initializes the channel. The `connect` method returns
    ///     this closure's result.
    /// - Returns: The result of `channelInitializer`.
    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    public func connect<Output: Sendable>(
        host: String,
        port: Int,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<Output>
    ) async throws -> Output {
        let validPortRange = Int(UInt16.min)...Int(UInt16.max)
        guard validPortRange.contains(port), let actualPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw NIOTSErrors.InvalidPort(port: port)
        }

        return try await self.connect(
            endpoint: NWEndpoint.hostPort(host: .init(host), port: actualPort),
            channelInitializer: channelInitializer
        )
    }

    /// Connects a TCP channel asynchronously to the specified socket address and returns the initializer's result.
    ///
    /// - Parameters:
    ///   - address: The `SocketAddress` to connect to.
    ///   - channelInitializer: A closure that initializes the channel. The `connect` method returns
    ///     this closure's result.
    /// - Returns: The result of `channelInitializer`.
    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    public func connect<Output: Sendable>(
        to address: SocketAddress,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<Output>
    ) async throws -> Output {
        try await self.connect0(
            channelInitializer: channelInitializer,
            registration: { connectionChannel, promise in
                connectionChannel.register().whenComplete { result in
                    switch result {
                    case .success:
                        connectionChannel.connect(to: address, promise: promise)
                    case .failure(let error):
                        promise.fail(error)
                    }
                }
            }
        ).get()
    }

    /// Connects a channel asynchronously to the specified UNIX domain socket path and returns the initializer's result.
    ///
    /// - Parameters:
    ///   - unixDomainSocketPath: The UNIX domain socket path to connect to.
    ///   - channelInitializer: A closure that initializes the channel. The `connect` method returns
    ///     this closure's result.
    /// - Returns: The result of `channelInitializer`.
    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    public func connect<Output: Sendable>(
        unixDomainSocketPath: String,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<Output>
    ) async throws -> Output {
        let address = try SocketAddress(unixDomainSocketPath: unixDomainSocketPath)
        return try await self.connect(
            to: address,
            channelInitializer: channelInitializer
        )
    }

    /// Connects a TCP channel asynchronously to the specified network endpoint and returns the initializer's result.
    ///
    /// - Parameters:
    ///   - endpoint: The `NWEndpoint` to connect to.
    ///   - channelInitializer: A closure that initializes the channel. The `connect` method returns
    ///     this closure's result.
    /// - Returns: The result of `channelInitializer`.
    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    public func connect<Output: Sendable>(
        endpoint: NWEndpoint,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<Output>
    ) async throws -> Output {
        try await self.connect0(
            channelInitializer: channelInitializer,
            registration: { connectionChannel, promise in
                connectionChannel.register().whenComplete { result in
                    switch result {
                    case .success:
                        connectionChannel.triggerUserOutboundEvent(
                            NIOTSNetworkEvents.ConnectToNWEndpoint(endpoint: endpoint),
                            promise: promise
                        )
                    case .failure(let error):
                        promise.fail(error)
                    }
                }
            }
        ).get()
    }

    /// Connects a channel asynchronously using an existing network connection and returns the initializer's result.
    ///
    /// - Parameters:
    ///   - connection: The `NWConnection` to wrap.
    ///   - channelInitializer: A closure that initializes the channel. The `withExistingNWConnection`
    ///     method returns this closure's result.
    /// - Returns: The result of `channelInitializer`.
    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    public func withExistingNWConnection<Output: Sendable>(
        _ connection: NWConnection,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<Output>
    ) async throws -> Output {
        try await self.connect0(
            existingNWConnection: connection,
            channelInitializer: channelInitializer,
            registration: { connectionChannel, promise in
                connectionChannel.registerAlreadyConfigured0(promise: promise)
            }
        ).get()
    }

    @available(macOS 10.15, iOS 13, tvOS 13, watchOS 6, *)
    private func connect0<ChannelInitializerResult: Sendable>(
        existingNWConnection: NWConnection? = nil,
        channelInitializer: @escaping @Sendable (Channel) -> EventLoopFuture<ChannelInitializerResult>,
        registration: @Sendable @escaping (NIOTSConnectionChannel, EventLoopPromise<Void>) -> Void
    ) -> EventLoopFuture<ChannelInitializerResult> {
        let connectionChannel: NIOTSConnectionChannel
        if let newConnection = existingNWConnection {
            connectionChannel = NIOTSConnectionChannel(
                wrapping: newConnection,
                on: self.group.next() as! NIOTSEventLoop,
                tcpOptions: self.tcpOptions,
                tlsOptions: self.tlsOptions,
                nwParametersConfigurator: self.nwParametersConfigurator
            )
        } else {
            connectionChannel = NIOTSConnectionChannel(
                eventLoop: self.group.next() as! NIOTSEventLoop,
                qos: self.qos,
                tcpOptions: self.tcpOptions,
                tlsOptions: self.tlsOptions,
                nwParametersConfigurator: self.nwParametersConfigurator
            )
        }
        let initializer = self.channelInitializer
        let channelInitializer = { @Sendable (channel: Channel) -> EventLoopFuture<ChannelInitializerResult> in
            initializer(channel).flatMap { channelInitializer(channel) }
        }
        let channelOptions = self.channelOptions

        return connectionChannel.eventLoop.flatSubmit { [connectTimeout] in
            channelOptions.applyAllChannelOptions(to: connectionChannel).flatMap {
                channelInitializer(connectionChannel)
            }.flatMap { result -> EventLoopFuture<ChannelInitializerResult> in
                let connectPromise: EventLoopPromise<Void> = connectionChannel.eventLoop.makePromise()
                registration(connectionChannel, connectPromise)
                let cancelTask = connectionChannel.eventLoop.scheduleTask(in: connectTimeout) {
                    connectPromise.fail(ChannelError.connectTimeout(connectTimeout))
                    connectionChannel.close(promise: nil)
                }

                connectPromise.futureResult.whenComplete { (_: Result<Void, Error>) in
                    cancelTask.cancel()
                }
                return connectPromise.futureResult.map { result }
            }.flatMapErrorThrowing {
                connectionChannel.close(promise: nil)
                throw $0
            }
        }
    }
}

@available(*, unavailable)
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionBootstrap: Sendable {}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionBootstrap: NIOClientTCPBootstrapProtocol {
    /// Applies supported shorthand options to the bootstrap and removes each consumed option.
    ///
    /// - Parameters:
    ///   - options: The options to try applying. The method consumes each option it applies.
    /// - Returns: The updated bootstrap with supported options applied.
    public func _applyChannelConvenienceOptions(_ options: inout ChannelOptions.TCPConvenienceOptions) -> Self {
        var toReturn = self
        if options.consumeAllowLocalEndpointReuse().isSet {
            toReturn = self.channelOption(NIOTSChannelOptions.allowLocalEndpointReuse, value: true)
        }
        return toReturn
    }
}
#endif
