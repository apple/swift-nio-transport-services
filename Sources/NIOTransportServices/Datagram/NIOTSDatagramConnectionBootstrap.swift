//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2020-2023 Apple Inc. and the SwiftNIO project authors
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

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public typealias NIOTSDatagramBootstrap = NIOTSDatagramConnectionBootstrap

/// A bootstrap that creates and configures a UDP channel for network clients.
///
/// Reuse a ``NIOTSDatagramConnectionBootstrap`` after configuring it by calling `connect` multiple
/// times on the same instance. This ensures all your connections share the same `EventLoop`
/// instances.
///
/// Example:
///
/// ```swift
///     let group = NIOTSEventLoopGroup()
///     defer {
///         try! group.syncShutdownGracefully()
///     }
///     let bootstrap = NIOTSDatagramConnectionBootstrap(group: group)
///         .channelInitializer { channel in
///             channel.pipeline.addHandler(MyChannelHandler())
///         }
///     try! bootstrap.connect(host: "example.org", port: 12345).wait()
///     // The channel is now connected.
/// ```
///
/// The connected channel operates on `ByteBuffer` as inbound and outbound data.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public final class NIOTSDatagramConnectionBootstrap {
    private let group: EventLoopGroup
    private var channelInitializer: (@Sendable (Channel) -> EventLoopFuture<Void>)?
    private var connectTimeout: TimeAmount = TimeAmount.seconds(10)
    private var channelOptions = ChannelOptions.Storage()
    private var qos: DispatchQoS?
    private var udpOptions: NWProtocolUDP.Options = .init()
    private var tlsOptions: NWProtocolTLS.Options?
    private var nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?

    /// Creates a datagram connection bootstrap for the specified event loop group.
    ///
    /// This initializer matches the NIO core bootstraps, which you can construct with an
    /// `EventLoopGroup` or an `EventLoop`, including an existing `NIOTSEventLoop`. When possible,
    /// use the initializers that accept ``NIOTSEventLoopGroup`` instead to avoid passing an
    /// incompatible type.
    ///
    /// > Note: For background on the long-term solution, see
    /// > https://github.com/apple/swift-nio/issues/674.
    ///
    /// - Parameters:
    ///   - group: The `EventLoopGroup` to use.
    public init(group: EventLoopGroup) {
        self.group = group
    }

    /// Creates a datagram connection bootstrap for the specified transport services event loop group.
    ///
    /// - Parameters:
    ///   - group: The ``NIOTSEventLoopGroup`` to use.
    public convenience init(group: NIOTSEventLoopGroup) {
        self.init(group: group as EventLoopGroup)
    }

    /// Initializes the connected channel with the specified closure.
    ///
    /// The most common task in the initializer is adding `ChannelHandler` instances to the
    /// `ChannelPipeline`. The connected `Channel` operates on `ByteBuffer` as inbound and outbound
    /// data.
    ///
    /// - Parameters:
    ///   - handler: A closure that initializes the provided `Channel`.
    @preconcurrency
    public func channelInitializer(_ handler: @Sendable @escaping (Channel) -> EventLoopFuture<Void>) -> Self {
        self.channelInitializer = handler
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

    /// Specifies the UDP options to use on the channels.
    ///
    /// To retrieve the UDP options from connected channels, use
    /// `NIOTSChannelOptions.UDPConfiguration`. You can't change the UDP configuration after calling
    /// `connect`.
    public func udpOptions(_ options: NWProtocolUDP.Options) -> Self {
        self.udpOptions = options
        return self
    }

    /// Specifies the TLS options to use on the channels.
    ///
    /// To retrieve the TLS options from connected channels, use
    /// `NIOTSChannelOptions.TLSConfiguration`. You can't change the TLS configuration after calling
    /// `connect`.
    public func tlsOptions(_ options: NWProtocolTLS.Options) -> Self {
        self.tlsOptions = options
        return self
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

    /// Connects a UDP channel to the specified host and port.
    ///
    /// - Parameters:
    ///   - host: The host to connect to.
    ///   - port: The port to connect to.
    /// - Returns: An `EventLoopFuture<Channel>` that delivers the `Channel` when connected.
    public func connect(host: String, port: Int) -> EventLoopFuture<Channel> {
        guard let actualPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return self.group.next().makeFailedFuture(NIOTSErrors.InvalidPort(port: port))
        }
        return self.connect(endpoint: NWEndpoint.hostPort(host: .init(host), port: actualPort))
    }

    /// Connects a UDP channel to the specified socket address.
    ///
    /// - Parameters:
    ///   - address: The address to connect to.
    /// - Returns: An `EventLoopFuture<Channel>` that delivers the `Channel` when connected.
    public func connect(to address: SocketAddress) -> EventLoopFuture<Channel> {
        self.connect0 { channel, promise in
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

    /// Connects a UDP channel to the specified network endpoint.
    ///
    /// - Parameters:
    ///   - endpoint: The `NWEndpoint` to connect to.
    /// - Returns: An `EventLoopFuture<Channel>` that delivers the `Channel` when connected.
    public func connect(endpoint: NWEndpoint) -> EventLoopFuture<Channel> {
        self.connect0 { channel, promise in
            channel.triggerUserOutboundEvent(
                NIOTSNetworkEvents.ConnectToNWEndpoint(endpoint: endpoint),
                promise: promise
            )
        }
    }

    private func connect0(
        _ binder: @Sendable @escaping (Channel, EventLoopPromise<Void>) -> Void
    ) -> EventLoopFuture<Channel> {
        let conn: Channel = NIOTSDatagramConnectionChannel(
            eventLoop: self.group.next() as! NIOTSEventLoop,
            qos: self.qos,
            udpOptions: self.udpOptions,
            tlsOptions: self.tlsOptions,
            nwParametersConfigurator: self.nwParametersConfigurator
        )
        let initializer = self.channelInitializer ?? { @Sendable _ in conn.eventLoop.makeSucceededFuture(()) }

        return conn.eventLoop.submit { [channelOptions, connectTimeout] in
            channelOptions.applyAllChannelOptions(to: conn).flatMap {
                initializer(conn)
            }.flatMap {
                conn.eventLoop.assertInEventLoop()
                return conn.register()
            }.flatMap {
                let connectPromise: EventLoopPromise<Void> = conn.eventLoop.makePromise()
                binder(conn, connectPromise)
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
        }.flatMap { $0 }
    }
}

@available(*, unavailable)
extension NIOTSDatagramConnectionBootstrap: Sendable {}
#endif
