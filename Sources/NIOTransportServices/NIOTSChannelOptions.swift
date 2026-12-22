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
import Network

/// Channel options specific to NIO Transport Services bootstraps.
///
/// You can set these options only on bootstraps that `NIOTransportServices` provides.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public struct NIOTSChannelOptions: Sendable {
    /// An option that controls whether a channel waits for network activity during connection.
    ///
    /// See ``Types/NIOTSWaitForActivityOption``.
    public static let waitForActivity = NIOTSChannelOptions.Types.NIOTSWaitForActivityOption()

    /// An option that controls whether a channel advertises services using peer-to-peer connectivity.
    ///
    /// See ``Types/NIOTSEnablePeerToPeerOption``.
    public static let enablePeerToPeer = NIOTSChannelOptions.Types.NIOTSEnablePeerToPeerOption()

    /// An option that controls whether a channel can reuse a recently used local TCP address.
    ///
    /// See ``Types/NIOTSAllowLocalEndpointReuse``.
    public static let allowLocalEndpointReuse = NIOTSChannelOptions.Types.NIOTSAllowLocalEndpointReuse()

    /// An option that accesses the current network path of the underlying connection.
    ///
    /// See ``Types/NIOTSCurrentPathOption``.
    public static let currentPath = NIOTSChannelOptions.Types.NIOTSCurrentPathOption()

    /// A closure that creates an option for accessing metadata for a network protocol.
    ///
    /// See ``Types/NIOTSMetadataOption``.
    public static let metadata = {
        @Sendable (definition: NWProtocolDefinition) -> NIOTSChannelOptions.Types.NIOTSMetadataOption in
        .init(definition: definition)
    }

    /// An option that accesses the establishment report of the underlying connection.
    ///
    /// See ``Types/NIOTSEstablishmentReportOption``.
    @available(OSX 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
    public static let establishmentReport = NIOTSChannelOptions.Types.NIOTSEstablishmentReportOption()

    /// An option that accesses the data transfer report of the underlying connection.
    ///
    /// See ``Types/NIOTSDataTransferReportOption``.
    @available(OSX 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
    public static let dataTransferReport = NIOTSChannelOptions.Types.NIOTSDataTransferReportOption()

    /// An option that sets the multipath service type for a connection or listener.
    ///
    /// See ``Types/NIOTSMultipathOption``.
    public static let multipathServiceType = NIOTSChannelOptions.Types.NIOTSMultipathOption()

    /// An option that accesses the underlying network connection for a channel.
    ///
    /// See ``Types/NIOTSConnectionOption``.
    @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
    public static let connection = NIOTSChannelOptions.Types.NIOTSConnectionOption()

    /// An option that accesses the underlying network listener for a channel.
    ///
    /// See ``Types/NIOTSListenerOption``.
    @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
    public static let listener = NIOTSChannelOptions.Types.NIOTSListenerOption()

    /// An option that controls the minimum incomplete receive length for a connection.
    ///
    /// See ``Types/NIOTSMinimumIncompleteReceiveLengthOption``.
    public static let minimumIncompleteReceiveLength = NIOTSChannelOptions.Types
        .NIOTSMinimumIncompleteReceiveLengthOption()

    /// An option that controls the maximum receive length for a single completion on a connection.
    ///
    /// See ``Types/NIOTSMaximumReceiveLengthOption``.
    public static let maximumReceiveLength = NIOTSChannelOptions.Types.NIOTSMaximumReceiveLengthOption()
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSChannelOptions {
    /// A namespace for transport services channel option types.
    ///
    /// Contains the concrete `ChannelOption` types exposed through ``NIOTSChannelOptions``.
    public enum Types: Sendable {
        /// An option that controls whether a channel waits for network changes when a connection attempt fails.
        ///
        /// If Network.framework expects that a connection might succeed later, it can transition
        /// into the `.waiting` state. By default, this option is `true` and NIO allows this state
        /// transition while counting time in `.waiting` against the connection timeout. When you
        /// set this option to `false`, NIO treats `.waiting` the same as the `.failed` state,
        /// causing immediate connection failure.
        ///
        /// This option is valid only with ``NIOTSConnectionBootstrap``.
        @available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
        public struct NIOTSWaitForActivityOption: ChannelOption, Equatable {
            public typealias Value = Bool

            public init() {}
        }

        /// An option that controls whether a channel advertises services using peer-to-peer connectivity.
        ///
        /// Setting this option to `true` is equivalent to setting `NWParameters.enablePeerToPeer`
        /// to `true`. By default, this option is `false`.
        ///
        /// Set this option on the bootstrap; setting it after channel initialization has no effect.
        @available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
        public struct NIOTSEnablePeerToPeerOption: ChannelOption, Equatable {
            public typealias Value = Bool

            public init() {}
        }

        /// An option that controls whether a channel can reuse a recently used local TCP address.
        ///
        /// Setting this option to `true` is equivalent to setting at least one of `REUSEADDR` or
        /// `REUSEPORT` to `true`. By default, this option is `false`.
        ///
        /// Set this option on the bootstrap; setting it after channel initialization has no effect.
        @available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
        public struct NIOTSAllowLocalEndpointReuse: ChannelOption, Equatable {
            public typealias Value = Bool

            public init() {}
        }

        /// An option that accesses the current network path of the underlying connection.
        ///
        /// Retrieves `NWConnection.currentPath` from the underlying `NWConnection`.
        ///
        /// This option is valid only with ``NIOTSConnectionBootstrap``.
        @available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
        public struct NIOTSCurrentPathOption: ChannelOption, Equatable {
            public typealias Value = NWPath

            public init() {}
        }

        /// An option that accesses protocol metadata for a specific network protocol.
        ///
        /// Retrieves `NWProtocolMetadata` for the specified `NWProtocolDefinition`.
        ///
        /// This option is valid only with ``NIOTSConnectionBootstrap``.
        @available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
        public struct NIOTSMetadataOption: ChannelOption, Equatable {
            public typealias Value = NWProtocolMetadata

            let definition: NWProtocolDefinition

            public init(definition: NWProtocolDefinition) {
                self.definition = definition
            }
        }

        /// An option that accesses the establishment report of the underlying connection.
        ///
        /// Retrieves `NWConnection.EstablishmentReport` from the underlying `NWConnection`.
        ///
        /// This option is valid only with ``NIOTSConnectionBootstrap``.
        @available(OSX 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
        public struct NIOTSEstablishmentReportOption: ChannelOption, Equatable {
            public typealias Value = EventLoopFuture<NWConnection.EstablishmentReport?>

            public init() {}
        }

        /// An option that accesses the data transfer report of the underlying connection.
        ///
        /// Retrieves an `NWConnection.PendingDataTransferReport` from the underlying `NWConnection`
        /// so you can collect a data transfer report.
        ///
        /// This option is valid only with ``NIOTSConnectionBootstrap``.
        @available(OSX 10.15, iOS 13.0, tvOS 13.0, watchOS 6.0, *)
        public struct NIOTSDataTransferReportOption: ChannelOption, Equatable {
            public typealias Value = NWConnection.PendingDataTransferReport

            public init() {}
        }

        /// An option that sets the multipath behavior for a network connection or listener.
        ///
        /// Configures `NWParameters.MultipathServiceType` for an `NWConnection` or `NWListener`.
        @available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
        public struct NIOTSMultipathOption: ChannelOption, Equatable {
            public typealias Value = NWParameters.MultipathServiceType

            public init() {}
        }

        /// An option that accesses the underlying network connection for a channel.
        ///
        /// Retrieves the `NWConnection` backing a `Channel`.
        ///
        /// > Warning: Use this option with care, because modifying the `NWConnection` directly can
        /// > break an existing connection. NIO Transport Services doesn't support arbitrary
        /// > modifications to the `NWConnection` underlying a `Channel`.
        ///
        /// This option is valid only with a `Channel` backed by an `NWConnection`.
        @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
        public struct NIOTSConnectionOption: ChannelOption, Equatable {
            public typealias Value = NWConnection?

            public init() {}
        }

        /// An option that accesses the underlying network listener for a channel.
        ///
        /// Retrieves the `NWListener` backing a `Channel`.
        ///
        /// > Warning: Use this option with care, because modifying the `NWListener` directly can
        /// > break an existing listener. NIO Transport Services doesn't support arbitrary
        /// > modifications to the `NWListener` underlying a `Channel`.
        ///
        /// This option is valid only with a `Channel` backed by an `NWListener`.
        @available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
        public struct NIOTSListenerOption: ChannelOption, Equatable {
            public typealias Value = NWListener?

            public init() {}
        }

        /// An option that controls the minimum incomplete receive length for a connection.
        ///
        /// Sets the minimum byte length to receive from an `NWConnection` until the content is
        /// complete.
        ///
        /// This option is valid only with a `Channel` backed by an `NWConnection`.
        public struct NIOTSMinimumIncompleteReceiveLengthOption: ChannelOption, Equatable {
            public typealias Value = Int

            public init() {}
        }

        /// An option that controls the maximum receive length for a single completion on a connection.
        ///
        /// Sets the maximum byte length to receive from an `NWConnection` in a single completion.
        ///
        /// This option is valid only with a `Channel` backed by an `NWConnection`.
        public struct NIOTSMaximumReceiveLengthOption: ChannelOption, Equatable {
            public typealias Value = Int

            public init() {}
        }
    }
}

/// An alias for the wait-for-activity channel option.
///
/// See ``NIOTSChannelOptions/Types/NIOTSWaitForActivityOption``.
@available(*, deprecated, renamed: "NIOTSChannelOptions.Types.NIOTSWaitForActivityOption")
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public typealias NIOTSWaitForActivityOption = NIOTSChannelOptions.Types.NIOTSWaitForActivityOption

/// An alias for the peer-to-peer channel option.
///
/// See ``NIOTSChannelOptions/Types/NIOTSEnablePeerToPeerOption``.
@available(*, deprecated, renamed: "NIOTSChannelOptions.Types.NIOTSEnablePeerToPeerOption")
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public typealias NIOTSEnablePeerToPeerOption = NIOTSChannelOptions.Types.NIOTSEnablePeerToPeerOption

#endif
