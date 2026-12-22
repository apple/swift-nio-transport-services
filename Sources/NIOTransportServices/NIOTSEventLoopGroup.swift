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
import Foundation
import NIOCore
import NIOConcurrencyHelpers
import Dispatch
import Network
import Atomics

/// An event loop group whose event loops use Network.framework's post-sockets networking API.
///
/// These `EventLoop` instances provide optimized networking tools for Apple platforms and offer
/// several advantages over the `SelectableEventLoop` that NIO uses on other platforms:
///
/// - Scheduling tasks with `DispatchQueue` lets the Darwin kernel make scheduling decisions,
///   preserve quality of service (QoS), and prioritize your app's networking tasks.
/// - Network.framework provides tools for observing network state and managing connections on
///   devices with changing network conditions, such as laptops and mobile devices. Channels using
///   this backend can expose those tools.
/// - Network.framework runs the networking stack in user space, reducing system call overhead and
///   improving network stack safety and security.
/// - The system receives clearer information about your app's networking needs, letting mobile
///   devices adjust radio configuration and behavior across available interfaces.
///
/// When building apps primarily for Apple platforms, prefer ``NIOTSEventLoopGroup`` over
/// `MultiThreadedEventLoopGroup`. On iOS in particular, ``NIOTSEventLoopGroup`` is the preferred
/// networking backend.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public final class NIOTSEventLoopGroup: EventLoopGroup {
    private let index = ManagedAtomic(0)
    private let eventLoops: [NIOTSEventLoop]
    private let canBeShutDown: Bool

    private init(eventLoops: [NIOTSEventLoop], canBeShutDown: Bool) {
        self.eventLoops = eventLoops
        self.canBeShutDown = canBeShutDown
    }

    /// Creates an event loop group with the specified number of loops and default quality of service.
    ///
    /// - Parameters:
    ///   - loopCount: The number of independent loops to use. Defaults to `1`.
    ///   - defaultQoS: The default QoS for tasks enqueued on this loop. Defaults to `.default`.
    public convenience init(loopCount: Int = 1, defaultQoS: DispatchQoS = .default) {
        self.init(loopCount: loopCount, defaultQoS: defaultQoS, canBeShutDown: true)
    }

    internal convenience init(loopCount: Int, defaultQoS: DispatchQoS, canBeShutDown: Bool) {
        precondition(loopCount > 0)
        let eventLoops = (0..<loopCount).map { _ in
            NIOTSEventLoop(qos: defaultQoS, canBeShutDownIndividually: false)
        }
        self.init(eventLoops: eventLoops, canBeShutDown: canBeShutDown)
    }

    public static func _makePerpetualGroup(loopCount: Int, defaultQoS: DispatchQoS) -> Self {
        self.init(loopCount: loopCount, defaultQoS: defaultQoS, canBeShutDown: false)
    }

    public func next() -> EventLoop {
        self.eventLoops[abs(index.loadThenWrappingIncrement(ordering: .relaxed) % self.eventLoops.count)]
    }

    /// Shuts down all event loops so they no longer perform work.
    @preconcurrency
    public func shutdownGracefully(queue: DispatchQueue, _ callback: @escaping @Sendable (Error?) -> Void) {
        guard self.canBeShutDown else {
            queue.async {
                callback(EventLoopError.unsupportedOperation)
            }
            return
        }
        let g = DispatchGroup()
        let q = DispatchQueue(label: "nio.transportservices.shutdowngracefullyqueue", target: queue)
        let error: NIOLockedValueBox<Error?> = .init(nil)

        for loop in self.eventLoops {
            g.enter()
            loop.closeGently().recover { err in
                q.sync { error.withLockedValue({ $0 = err }) }
            }.whenComplete { (_: Result<Void, Error>) in
                g.leave()
            }
        }

        g.notify(queue: q) {
            callback(error.withLockedValue({ $0 }))
        }
    }

    public func makeIterator() -> EventLoopIterator {
        EventLoopIterator(self.eventLoops)
    }
}

/// A TLS provider that bootstraps TLS connections with a client TCP bootstrap.
///
/// Pass an instance of ``NIOTSClientTLSProvider`` to `NIOClientTCPBootstrap` to configure TLS
/// using `NWProtocolTLS.Options`.
///
/// Example:
///
/// ```swift
/// // Create the “universal bootstrap” with `NIOTSClientTLSProvider`.
/// let tlsProvider = NIOTSClientTLSProvider()
/// let bootstrap = NIOClientTCPBootstrap(NIOTSConnectionBootstrap(group: group), tls: tlsProvider)
///
/// // Bootstrap a connection using the “universal bootstrapping mechanism”.
/// let connection = bootstrap.enableTLS()
///                      .connect(host: "example.com", port: 443)
///                      .wait()
/// ```
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public struct NIOTSClientTLSProvider: NIOClientTLSProvider {
    public typealias Bootstrap = NIOTSConnectionBootstrap

    let tlsOptions: NWProtocolTLS.Options

    /// Creates a TLS provider with the specified TLS options.
    public init(tlsOptions: NWProtocolTLS.Options = NWProtocolTLS.Options()) {
        self.tlsOptions = tlsOptions
    }

    /// Enables TLS on the specified bootstrap.
    ///
    /// You don't typically call this method directly; `NIOClientTCPBootstrap` calls it.
    public func enableTLS(_ bootstrap: NIOTSConnectionBootstrap) -> NIOTSConnectionBootstrap {
        bootstrap.tlsOptions(self.tlsOptions)
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSEventLoopGroup: Sendable {}

@available(*, unavailable)
extension NIOTSClientTLSProvider: Sendable {}

#endif
