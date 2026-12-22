//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2023 Apple Inc. and the SwiftNIO project authors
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

/// A bootstrap that creates and configures a datagram listener channel for network servers.
///
/// Example:
///
/// ```swift
///     let group = NIOTSEventLoopGroup()
///     defer {
///         try! group.syncShutdownGracefully()
///     }
///     let bootstrap = NIOTSDatagramListenerBootstrap(group: group)
///         // Specify backlog and turn on SO_REUSEADDR for the server itself.
///         .serverChannelOption(ChannelOptions.backlog, value: 256)
///         .serverChannelOption(ChannelOptions.socketOption(.reuseaddr), value: 1)
///
///         // Set the handlers that apply to accepted child `Channel` instances.
///         .childChannelInitializer { channel in
///             // Prevent reading faster than writing by adding BackPressureHandler to the pipeline.
///             channel.pipeline.addHandler(BackPressureHandler()).flatMap { () in
///                 // Instantiate your `ChannelHandler` types inside the closure
///                 // because the server invokes it once per connection.
///                 channel.pipeline.addHandler(MyChannelHandler())
///             }
///         }
///     let channel = try! bootstrap.bind(host: host, port: port).wait()
///     // The server now accepts connections.
///
///     try! channel.closeFuture.wait() // Wait indefinitely because the channel never closes.
/// ```
///
/// The `EventLoopFuture` that `bind` returns fires with the channel that owns the listening
/// socket. Each time it accepts a new connection, it fires a new child channel for that connection
/// through the `ChannelPipeline` using `fireChannelRead`. As a result, the listening channel
/// operates on `Channel` instances as inbound messages. Listening channels don't support outbound
/// messages, so every write attempt fails.
///
/// Accepted channels operate on `ByteBuffer` as inbound data and `IOData` as outbound data.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public final class NIOTSDatagramListenerBootstrap {
    private let group: EventLoopGroup
    private let childGroup: EventLoopGroup
    private var serverChannelInit: (@Sendable (Channel) -> EventLoopFuture<Void>)?
    private var childChannelInit: (@Sendable (Channel) -> EventLoopFuture<Void>)?
    private var serverChannelOptions = ChannelOptions.Storage()
    private var childChannelOptions = ChannelOptions.Storage()
    private var serverQoS: DispatchQoS?
    private var childQoS: DispatchQoS?
    private var udpOptions: NWProtocolUDP.Options = .init()
    private var childUDPOptions: NWProtocolUDP.Options = .init()
    private var tlsOptions: NWProtocolTLS.Options?
    private var childTLSOptions: NWProtocolTLS.Options?
    private var bindTimeout: TimeAmount?
    private var nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?
    private var childNWParametersConfigurator: (@Sendable (NWParameters) -> Void)?

    /// Creates a datagram listener bootstrap for the specified event loop group.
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
    ///   - group: The `EventLoopGroup` to use for the listening channel.
    public convenience init(group: EventLoopGroup) {
        self.init(group: group, childGroup: group)
    }

    /// Creates a datagram listener bootstrap for the specified transport services event loop group.
    ///
    /// - Parameters:
    ///   - group: The ``NIOTSEventLoopGroup`` to use for the listening channel.
    public convenience init(group: NIOTSEventLoopGroup) {
        self.init(group: group as EventLoopGroup)
    }

    /// Creates a datagram listener bootstrap with separate event loop groups for listening and child channels.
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
    ///   - group: The `EventLoopGroup` to use for binding the listening channel
    ///     and accepting new child channels.
    ///   - childGroup: The `EventLoopGroup` to run accepted child channels on.
    public convenience init(group: EventLoopGroup, childGroup: EventLoopGroup) {
        guard NIOTSBootstraps.isCompatible(group: group) && NIOTSBootstraps.isCompatible(group: childGroup) else {
            preconditionFailure(
                "NIOTSListenerBootstrap is only compatible with NIOTSEventLoopGroup and "
                    + "NIOTSEventLoop. You tried constructing one with group: \(group) and "
                    + "childGroup: \(childGroup) at least one of which is incompatible."
            )
        }

        self.init(validatingGroup: group, childGroup: childGroup)!
    }

    /// Creates a datagram listener bootstrap after validating that the event loop groups are compatible.
    ///
    /// - Parameters:
    ///   - group: The `EventLoopGroup` to use for binding the listening channel
    ///     and accepting new child channels.
    ///   - childGroup: The `EventLoopGroup` to run accepted child channels on.
    public init?(validatingGroup group: EventLoopGroup, childGroup: EventLoopGroup? = nil) {
        let childGroup = childGroup ?? group
        guard NIOTSBootstraps.isCompatible(group: group) && NIOTSBootstraps.isCompatible(group: childGroup) else {
            return nil
        }

        self.group = group
        self.childGroup = childGroup
    }

    /// Creates a datagram listener bootstrap with separate transport services event loop groups.
    ///
    /// - Parameters:
    ///   - group: The ``NIOTSEventLoopGroup`` to use for binding the listening channel
    ///     and accepting new child channels.
    ///   - childGroup: The ``NIOTSEventLoopGroup`` to run accepted child channels on.
    public convenience init(group: NIOTSEventLoopGroup, childGroup: NIOTSEventLoopGroup) {
        self.init(group: group as EventLoopGroup, childGroup: childGroup as EventLoopGroup)
    }

    /// Initializes the listening channel with the specified closure.
    ///
    /// The most common task in the initializer is adding `ChannelHandler` instances to the
    /// `ChannelPipeline`. The listening channel receives accepted child channels as inbound
    /// messages.
    ///
    /// > Note: To set the initializer for accepted child channels, use
    /// > ``childChannelInitializer(_:)``.
    ///
    /// - Parameters:
    ///   - initializer: A closure that initializes the provided `Channel`.
    @preconcurrency
    public func serverChannelInitializer(_ initializer: @Sendable @escaping (Channel) -> EventLoopFuture<Void>) -> Self
    {
        self.serverChannelInit = initializer
        return self
    }

    /// Initializes accepted child channels with the specified closure.
    ///
    /// The most common task in the initializer is adding `ChannelHandler` instances to the
    /// `ChannelPipeline`. If `initializer` fails, the channel fires the error in the *parent*
    /// channel.
    ///
    /// Accepted `Channel` instances operate on `ByteBuffer` as inbound data and `IOData` as
    /// outbound data.
    ///
    /// - Parameters:
    ///   - initializer: A closure that initializes the provided `Channel`.
    @preconcurrency
    public func childChannelInitializer(_ initializer: @Sendable @escaping (Channel) -> EventLoopFuture<Void>) -> Self {
        self.childChannelInit = initializer
        return self
    }

    /// Specifies a channel option to apply to the listening channel.
    ///
    /// > Note: To specify options for accepted child channels, use ``childChannelOption(_:value:)``.
    ///
    /// - Parameters:
    ///   - option: The `ChannelOption` to apply.
    ///   - value: The value for the option.
    public func serverChannelOption<Option: ChannelOption>(_ option: Option, value: Option.Value) -> Self {
        self.serverChannelOptions.append(key: option, value: value)
        return self
    }

    /// Specifies a channel option to apply to accepted child channels.
    ///
    /// - Parameters:
    ///   - option: The `ChannelOption` to apply.
    ///   - value: The value for the option.
    public func childChannelOption<Option: ChannelOption>(_ option: Option, value: Option.Value) -> Self {
        self.childChannelOptions.append(key: option, value: value)
        return self
    }

    /// Specifies a timeout to apply to a bind attempt.
    ///
    /// - Parameters:
    ///   - timeout: The timeout that applies to the bind attempt.
    public func bindTimeout(_ timeout: TimeAmount) -> Self {
        self.bindTimeout = timeout
        return self
    }

    /// Specifies a quality of service for the server channel instead of the event loop default.
    ///
    /// Use this method to schedule high-priority or low-priority workloads.
    public func serverQoS(_ qos: DispatchQoS) -> Self {
        self.serverQoS = qos
        return self
    }

    /// Specifies a quality of service for child connections instead of the event loop default.
    ///
    /// Use this method to schedule high-priority or low-priority workloads.
    public func childQoS(_ qos: DispatchQoS) -> Self {
        self.childQoS = qos
        return self
    }

    /// Specifies the UDP options to use on the listener.
    public func udpOptions(_ options: NWProtocolUDP.Options) -> Self {
        self.udpOptions = options
        return self
    }

    /// Specifies the UDP options to use on child channels.
    public func childUDPOptions(_ options: NWProtocolUDP.Options) -> Self {
        self.childUDPOptions = options
        return self
    }

    /// Specifies the TLS options to use on the listener.
    public func tlsOptions(_ options: NWProtocolTLS.Options) -> Self {
        self.tlsOptions = options
        return self
    }

    /// Specifies the TLS options to use on child channels.
    public func childTLSOptions(_ options: NWProtocolTLS.Options) -> Self {
        self.childTLSOptions = options
        return self
    }

    /// Customizes the network parameters used to create the listener.
    ///
    /// Use `configurator` to modify the `NWParameters` before the bootstrap creates the
    /// `NWListener`.
    public func configureNWParameters(
        _ configurator: @Sendable @escaping (NWParameters) -> Void
    ) -> Self {
        self.nwParametersConfigurator = configurator
        return self
    }

    /// Customizes the network parameters used to create connections for child channels.
    ///
    /// Use `configurator` to modify the `NWParameters` before the listener creates `NWConnection`
    /// instances for child `Channel` connections.
    public func configureChildNWParameters(
        _ configurator: @Sendable @escaping (NWParameters) -> Void
    ) -> Self {
        self.childNWParametersConfigurator = configurator
        return self
    }

    /// Binds the listening channel to the specified host and port.
    ///
    /// - Parameters:
    ///   - host: The host to bind on.
    ///   - port: The port to bind on.
    public func bind(host: String, port: Int) -> EventLoopFuture<Channel> {
        let validPortRange = Int(UInt16.min)...Int(UInt16.max)
        guard validPortRange.contains(port) else {
            return self.group.next().makeFailedFuture(NIOTSErrors.InvalidPort(port: port))
        }

        return self.bind0(shouldRegister: true) { (channel, promise) in
            do {
                // NWListener does not actually resolve hostname-based NWEndpoints
                // for use with requiredLocalEndpoint, so we fall back to
                // SocketAddress for this.
                let address = try SocketAddress.makeAddressResolvingHost(host, port: port)
                channel.bind(to: address, promise: promise)
            } catch {
                promise.fail(error)
            }
        }
    }

    /// Binds the listening channel to the specified socket address.
    ///
    /// - Parameters:
    ///   - address: The `SocketAddress` to bind on.
    public func bind(to address: SocketAddress) -> EventLoopFuture<Channel> {
        self.bind0(shouldRegister: true) { (channel, promise) in
            channel.bind(to: address, promise: promise)
        }
    }

    /// Binds the listening channel to a UNIX domain socket.
    ///
    /// - Parameters:
    ///   - unixDomainSocketPath: The UNIX domain socket path to bind to. The path must not exist;
    ///     the system creates it.
    public func bind(unixDomainSocketPath: String) -> EventLoopFuture<Channel> {
        self.bind0(shouldRegister: true) { (channel, promise) in
            do {
                let address = try SocketAddress(unixDomainSocketPath: unixDomainSocketPath)
                channel.bind(to: address, promise: promise)
            } catch {
                promise.fail(error)
            }
        }
    }

    /// Binds the listening channel to the specified network endpoint.
    ///
    /// - Parameters:
    ///   - endpoint: The `NWEndpoint` to bind this channel to.
    public func bind(endpoint: NWEndpoint) -> EventLoopFuture<Channel> {
        self.bind0(shouldRegister: true) { (channel, promise) in
            channel.triggerUserOutboundEvent(NIOTSNetworkEvents.BindToNWEndpoint(endpoint: endpoint), promise: promise)
        }
    }

    /// Binds the listening channel to an existing network listener.
    ///
    /// - Parameters:
    ///   - listener: The `NWListener` to wrap.
    public func withNWListener(_ listener: NWListener) -> EventLoopFuture<Channel> {
        self.bind0(existingNWListener: listener, shouldRegister: false) { channel, promise in
            channel.registerAlreadyConfigured0(promise: promise)
        }
    }

    private func bind0(
        existingNWListener: NWListener? = nil,
        shouldRegister: Bool,
        _ binder: @Sendable @escaping (NIOTSDatagramListenerChannel, EventLoopPromise<Void>) -> Void
    ) -> EventLoopFuture<Channel> {
        let eventLoop = self.group.next() as! NIOTSEventLoop
        let serverChannelInit =
            self.serverChannelInit ?? {
                @Sendable _ in eventLoop.makeSucceededFuture(())
            }
        let childChannelInit = self.childChannelInit
        let serverChannelOptions = self.serverChannelOptions
        let childChannelOptions = self.childChannelOptions

        let serverChannel: NIOTSDatagramListenerChannel
        if let newListener = existingNWListener {
            serverChannel = NIOTSDatagramListenerChannel(
                wrapping: newListener,
                on: eventLoop,
                qos: self.serverQoS,
                udpOptions: self.udpOptions,
                tlsOptions: self.tlsOptions,
                nwParametersConfigurator: self.nwParametersConfigurator,
                childLoopGroup: self.childGroup,
                childChannelQoS: self.childQoS,
                childUDPOptions: self.childUDPOptions,
                childTLSOptions: self.childTLSOptions,
                childNWParametersConfigurator: self.childNWParametersConfigurator
            )
        } else {
            serverChannel = NIOTSDatagramListenerChannel(
                eventLoop: eventLoop,
                qos: self.serverQoS,
                udpOptions: self.udpOptions,
                tlsOptions: self.tlsOptions,
                nwParametersConfigurator: self.nwParametersConfigurator,
                childLoopGroup: self.childGroup,
                childChannelQoS: self.childQoS,
                childUDPOptions: self.childUDPOptions,
                childTLSOptions: self.childTLSOptions,
                childNWParametersConfigurator: self.childNWParametersConfigurator
            )
        }

        return eventLoop.submit { [bindTimeout] in
            serverChannelOptions.applyAllChannelOptions(to: serverChannel).flatMap {
                serverChannelInit(serverChannel)
            }.flatMap {
                eventLoop.assertInEventLoop()
                return eventLoop.makeCompletedFuture {
                    try serverChannel.pipeline.syncOperations.addHandler(
                        AcceptHandler<NIOTSDatagramConnectionChannel>(
                            childChannelInitializer: childChannelInit,
                            childChannelOptions: childChannelOptions
                        )
                    )
                }
            }.flatMap {
                if shouldRegister {
                    return serverChannel.register()
                } else {
                    return eventLoop.makeSucceededVoidFuture()
                }
            }.flatMap {
                let bindPromise = eventLoop.makePromise(of: Void.self)
                binder(serverChannel, bindPromise)

                if let bindTimeout = bindTimeout {
                    let cancelTask = eventLoop.scheduleTask(in: bindTimeout) {
                        bindPromise.fail(NIOTSErrors.BindTimeout(timeout: bindTimeout))
                        serverChannel.close(promise: nil)
                    }

                    bindPromise.futureResult.whenComplete { (_: Result<Void, Error>) in
                        cancelTask.cancel()
                    }
                }
                return bindPromise.futureResult
            }.map {
                serverChannel as Channel
            }.flatMapError { error in
                serverChannel.close0(error: error, mode: .all, promise: nil)
                return eventLoop.makeFailedFuture(error)
            }
        }.flatMap {
            $0
        }
    }
}

@available(*, unavailable)
extension NIOTSDatagramListenerBootstrap: Sendable {}
#endif
