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
import NIOCore

/// A marker protocol for errors that NIO Transport Services throws.
///
/// Don't conform your own types to this protocol.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public protocol NIOTSError: Error, Equatable {}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public enum NIOTSErrors: Sendable {
    /// An error indicating that an operation is incompatible with the channel's state.
    ///
    /// NIO throws this error when a channel receives a request that conflicts with its state ---
    /// for example, trying to register a channel that is already registered.
    public struct InvalidChannelStateTransition: NIOTSError {}

    /// An error indicating that a preconfigured channel is missing its underlying network object.
    ///
    /// NIO throws this error when `registerAlreadyConfigured` runs on a channel that doesn't have
    /// its underlying `NWConnection` or `NWListener` set.
    public struct NotPreConfigured: NIOTSError {}

    /// An error indicating that Network.framework doesn't support a requested socket option.
    public struct UnsupportedSocketOption: NIOTSError {
        public let optionValue: ChannelOptions.Types.SocketOption

        public static func == (lhs: UnsupportedSocketOption, rhs: UnsupportedSocketOption) -> Bool {
            lhs.optionValue == rhs.optionValue
        }
    }

    /// An error indicating that a channel has no network path available.
    ///
    /// NIO throws this error when you request path details --- such as remote or local
    /// addresses --- from a channel that doesn't have a path.
    public struct NoCurrentPath: NIOTSError {}

    /// An error indicating that a channel has no underlying connection available.
    ///
    /// NIO throws this error when you request connection details from a channel that doesn't have
    /// an underlying connection.
    public struct NoCurrentConnection: NIOTSError {}

    /// An error indicating that a method received an invalid port number.
    public struct InvalidPort: NIOTSError {
        /// The provided port number.
        public let port: Int
    }

    /// An error indicating that there isn't enough information to resolve a local endpoint.
    public struct UnableToResolveEndpoint: NIOTSError {}

    /// An error indicating that a bind operation exceeded its configured timeout.
    ///
    /// NIO throws this error when a `bind` call on ``NIOTSListenerBootstrap`` or
    /// ``NIOTSDatagramListenerBootstrap`` exceeds its timeout before binding the address.
    public struct BindTimeout: NIOTSError {
        public var timeout: TimeAmount

        public init(timeout: TimeAmount) {
            self.timeout = timeout
        }
    }

    /// An error indicating that a connection attempt used an invalid hostname.
    public struct InvalidHostname: NIOTSError {
        public init() {}
    }
}
#endif
