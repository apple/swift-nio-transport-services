//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2021 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

#if canImport(Network)
import Network
import NIOCore

/// A marker protocol for network events that NIO Transport Services emits.
///
/// Don't conform your own types to this protocol.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public protocol NIOTSNetworkEvent: Equatable, _NIOPreconcurrencySendable {}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public enum NIOTSNetworkEvents: Sendable {
    /// An event indicating that a better network path is available to the remote endpoint.
    ///
    /// NIO fires this event when the system reports a better path to the endpoint that a `Channel`
    /// is connected to — for example, when the connection uses an expensive cellular link and a
    /// cheaper Wi-Fi connection becomes available.
    ///
    /// When you handle this event, open a new connection and move your work to it before closing
    /// the original connection.
    public struct BetterPathAvailable: NIOTSNetworkEvent {
        /// Creates a better-path-available event.
        public init() {}
    }

    /// An event indicating that no better network path is available to the remote endpoint.
    ///
    /// NIO fires this event when the system reports that no better path exists than the one the
    /// `Channel` uses.
    public struct BetterPathUnavailable: NIOTSNetworkEvent {
        /// Creates a better-path-unavailable event.
        public init() {}
    }

    /// An event indicating that a connection's viability changed.
    ///
    /// NIO fires this event when the system reports whether communication with the remote endpoint
    /// is possible.
    public struct ViabilityUpdate: NIOTSNetworkEvent {

        /// A Boolean value that indicates whether the connection is viable.
        public var isViable: Bool

        /// Creates a viability update event.
        public init(isViable: Bool) {
            self.isViable = isViable
        }
    }

    /// An event indicating that a channel switched to a different network path.
    ///
    /// NIO fires this event when the system reports that a `Channel` is using a new `NWPath`.
    public struct PathChanged: NIOTSNetworkEvent {
        /// The network path that the channel now uses.
        public let newPath: NWPath

        /// Creates a path-changed event with the specified network path.
        public init(newPath: NWPath) {
            self.newPath = newPath
        }
    }

    /// An outbound event requesting that Network.framework connect to a network endpoint.
    ///
    /// NIO fires this outbound event to ask Network.framework to handle connection logic for an
    /// `NWEndpoint`, such as DNS resolution and Happy Eyeballs racing.
    public struct ConnectToNWEndpoint: NIOTSNetworkEvent {
        /// The network endpoint to connect to.
        public let endpoint: NWEndpoint

        /// Creates a connect-to-endpoint event for the specified network endpoint.
        public init(endpoint: NWEndpoint) {
            self.endpoint = endpoint
        }
    }

    /// An outbound event requesting that Network.framework bind to a network endpoint.
    ///
    /// NIO fires this outbound event to ask Network.framework to handle binding logic for an
    /// `NWEndpoint`, such as Bonjour support and interface selection.
    public struct BindToNWEndpoint: NIOTSNetworkEvent {
        /// The network endpoint to bind to.
        public let endpoint: NWEndpoint

        /// Creates a bind-to-endpoint event for the specified network endpoint.
        public init(endpoint: NWEndpoint) {
            self.endpoint = endpoint
        }
    }

    /// An event indicating that the system can't connect yet and is waiting for network changes.
    ///
    /// NIO fires this event when the system reports that it can't immediately connect to the
    /// remote endpoint, but a change in network conditions might allow the connection later —
    /// for example, when Airplane Mode is on or the app can't use cellular data.
    public struct WaitingForConnectivity: NIOTSNetworkEvent {
        /// The transient error explaining why the connection couldn't start.
        ///
        /// This `NWError` isn't fatal. Don't treat it as a fatal failure; instead, use it to
        /// inform UI decisions.
        public var transientError: NWError

        /// Creates a waiting-for-connectivity event with the specified transient error.
        public init(transientError: NWError) {
            self.transientError = transientError
        }
    }
}

// Network.framework has not adopted `Sendable` yet.
// We therefore need to import it with `@preconcurrency`.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSNetworkEvents.BetterPathAvailable: Sendable {}
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSNetworkEvents.BetterPathUnavailable: Sendable {}
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSNetworkEvents.ViabilityUpdate: Sendable {}
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSNetworkEvents.PathChanged: Sendable {}
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSNetworkEvents.ConnectToNWEndpoint: Sendable {}
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSNetworkEvents.BindToNWEndpoint: Sendable {}
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSNetworkEvents.WaitingForConnectivity: Sendable {}

#endif
