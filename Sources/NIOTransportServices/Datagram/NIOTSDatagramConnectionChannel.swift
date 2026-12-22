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
import Atomics
import Foundation
import NIOCore
import NIOConcurrencyHelpers
import NIOFoundationCompat
import NIOTLS
import Dispatch
import Network
import Security

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
internal final class NIOTSDatagramConnectionChannel: StateManagedNWConnectionChannel {
    typealias ActiveSubstate = UDPSubstate

    enum UDPSubstate: NWConnectionSubstate {
        case open, closed

        init() {
            self = .open
        }

        static func closeInput(state: inout ChannelState<NIOTSDatagramConnectionChannel.UDPSubstate>) throws {
            throw NIOTSErrors.InvalidChannelStateTransition()
        }

        static func closeOutput(state: inout ChannelState<NIOTSDatagramConnectionChannel.UDPSubstate>) throws {
            throw NIOTSErrors.InvalidChannelStateTransition()
        }
    }

    /// The channel activation type that this channel supports.
    internal let supportedActivationType: ActivationType = .connect

    /// The byte buffer allocator for this channel.
    public let allocator = ByteBufferAllocator()

    /// A future that completes when this channel closes.
    public var closeFuture: EventLoopFuture<Void> {
        self.closePromise.futureResult
    }

    /// The parent channel for this channel, if any.
    public let parent: Channel?

    /// The event loop this channel belongs to.
    internal let tsEventLoop: NIOTSEventLoop

    // This is really a constant (set in .init) but needs `self` to be constructed and therefore a `var`.
    // *Do not change* as this needs to accessed from arbitrary threads.
    private(set) var _pipeline: ChannelPipeline! = nil

    internal let closePromise: EventLoopPromise<Void>

    /// The underlying network connection that this channel wraps.
    ///
    /// This `NWConnection` is non-nil only after the initial connection attempt starts.
    internal var connection: NWConnection?

    /// The minimum length of data to receive from this connection until the content is complete.
    internal var minimumIncompleteReceiveLength: Int

    /// The maximum length of data to receive from this connection in a single completion.
    internal var maximumReceiveLength: Int

    /// The dispatch queue that receives socket events for this connection.
    internal let connectionQueue: DispatchQueue

    /// A promise that succeeds or fails when a connection attempt completes.
    internal var connectPromise: EventLoopPromise<Void>?

    /// The UDP options for this connection.
    private let udpOptions: NWProtocolUDP.Options

    internal var nwOptions: NWProtocolUDP.Options { udpOptions }

    /// The TLS options for this connection, if any.
    private var tlsOptions: NWProtocolTLS.Options?

    /// The state of this connection channel.
    internal var state: ChannelState<ActiveSubstate> = .idle

    /// The active state, used to safely report channel state across threads.
    internal var isActive0 = ManagedAtomic(false)

    /// A Boolean value that indicates whether a receive call is in flight without its completion handler having run.
    internal var outstandingRead: Bool = false

    /// The options for this channel.
    internal var options = TransportServicesChannelOptions()

    /// Pending writes waiting for delivery to the network stack.
    internal var pendingWrites = CircularBuffer<PendingWrite>(initialCapacity: 8)

    /// The backpressure manager that tracks pending writes and writability signaling.
    internal var _backpressureManager = BackpressureManager()

    /// The value of `SO_REUSEADDR`.
    internal var reuseAddress = false

    /// The value of `SO_REUSEPORT`.
    internal var reusePort = false

    /// A Boolean value that indicates whether to use peer-to-peer connectivity when connecting to Bonjour services.
    internal var enablePeerToPeer = false

    /// The cache of local and remote socket addresses.
    ///
    /// Access this property while holding `_addressCacheLock`.
    internal var _addressCache = AddressCache(local: nil, remote: nil)

    internal var addressCache: AddressCache {
        get {
            self._addressCacheLock.withLock {
                self._addressCache
            }
        }
        set {
            return self._addressCacheLock.withLock {
                self._addressCache = newValue
            }
        }
    }

    /// A lock that guards `_addressCache`.
    internal let _addressCacheLock = NIOLock()

    internal var allowLocalEndpointReuse = false
    internal var multipathServiceType: NWParameters.MultipathServiceType = .disabled

    internal let nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?

    var parameters: NWParameters {
        let parameters = NWParameters(dtls: self.tlsOptions, udp: self.udpOptions)
        self.nwParametersConfigurator?(parameters)
        return parameters
    }

    // This channel carries datagrams (UDP), not a byte stream.
    internal var isDatagramChannel: Bool { true }

    var _inboundStreamOpen: Bool {
        switch self.state {
        case .active(.open):
            return true
        case .idle, .registered, .activating, .active, .inactive:
            return false
        }
    }

    func setChannelSpecificOption0<Option>(option: Option, value: Option.Value) throws
    where Option: NIOCore.ChannelOption {
        fatalError("option \(type(of: option)).\(option) not supported")
    }

    func getChannelSpecificOption0<Option>(option: Option) throws -> Option.Value where Option: ChannelOption {
        if #available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *) {
            switch option {
            case is NIOTSChannelOptions.Types.NIOTSConnectionOption:
                return self.connection as! Option.Value
            default:
                // Check the non-constrained options.
                ()
            }
        }

        fatalError("option \(type(of: option)).\(option) not supported")
    }

    /// Creates a datagram connection channel on the specified transport services event loop.
    ///
    /// You can't create `NIOTSDatagramConnectionChannel` instances on arbitrary `EventLoop` types.
    internal init(
        eventLoop: NIOTSEventLoop,
        parent: Channel? = nil,
        qos: DispatchQoS? = nil,
        minimumIncompleteReceiveLength: Int = 1,
        maximumReceiveLength: Int = 8192,
        udpOptions: NWProtocolUDP.Options,
        tlsOptions: NWProtocolTLS.Options?,
        nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?
    ) {
        self.tsEventLoop = eventLoop
        self.closePromise = eventLoop.makePromise()
        self.parent = parent
        self.minimumIncompleteReceiveLength = minimumIncompleteReceiveLength
        self.maximumReceiveLength = maximumReceiveLength
        self.connectionQueue = eventLoop.channelQueue(label: "nio.nioTransportServices.connectionchannel", qos: qos)
        self.udpOptions = udpOptions
        self.tlsOptions = tlsOptions
        self.nwParametersConfigurator = nwParametersConfigurator

        // Must come last, as it requires self to be completely initialized.
        self._pipeline = ChannelPipeline(channel: self)
    }

    /// Creates a datagram connection channel wrapping an existing network connection.
    ///
    /// Wraps an already-established `NWConnection` on the specified `NIOTSEventLoop`.
    internal convenience init(
        wrapping connection: NWConnection,
        on eventLoop: NIOTSEventLoop,
        parent: Channel,
        qos: DispatchQoS? = nil,
        minimumIncompleteReceiveLength: Int = 1,
        maximumReceiveLength: Int = 8192,
        udpOptions: NWProtocolUDP.Options,
        tlsOptions: NWProtocolTLS.Options?,
        nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?
    ) {
        self.init(
            eventLoop: eventLoop,
            parent: parent,
            qos: qos,
            minimumIncompleteReceiveLength: minimumIncompleteReceiveLength,
            maximumReceiveLength: maximumReceiveLength,
            udpOptions: udpOptions,
            tlsOptions: tlsOptions,
            nwParametersConfigurator: nwParametersConfigurator
        )
        self.connection = connection
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSDatagramConnectionChannel {
    internal struct SynchronousOptions: NIOSynchronousChannelOptions {
        private let channel: NIOTSDatagramConnectionChannel

        fileprivate init(channel: NIOTSDatagramConnectionChannel) {
            self.channel = channel
        }

        public func setOption<Option: ChannelOption>(_ option: Option, value: Option.Value) throws {
            try self.channel.setOption0(option: option, value: value)
        }

        public func getOption<Option: ChannelOption>(_ option: Option) throws -> Option.Value {
            try self.channel.getOption0(option: option)
        }
    }

    public var syncOptions: NIOSynchronousChannelOptions? {
        SynchronousOptions(channel: self)
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSDatagramConnectionChannel: @unchecked Sendable {}
#endif
