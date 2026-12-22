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
import Foundation
import NIOCore
import NIOConcurrencyHelpers
import NIOFoundationCompat
import NIOTLS
import Dispatch
import Network
import Security
import Atomics

/// Channel options for the connection channel.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
struct TransportServicesChannelOptions {
    /// A Boolean value that indicates whether automatic reading is on for this channel.
    internal var autoRead: Bool = true

    /// A Boolean value that indicates whether this channel supports remote half-closure.
    ///
    /// When `false`, remote half-closure drops the connection.
    internal var supportRemoteHalfClosure: Bool = false

    /// A Boolean value that indicates whether this channel waits for the connection to become active.
    internal var waitForActivity: Bool = true
}

internal struct AddressCache {
    // deliberately lets because they must always be updated together (so forcing `init` is useful).
    let local: SocketAddress?
    let remote: SocketAddress?

    init(local: SocketAddress?, remote: SocketAddress?) {
        self.local = local
        self.remote = remote
    }
}

/// A structure that manages backpressure signaling on this channel.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
internal struct BackpressureManager {
    /// A Boolean value that indicates whether the channel is writable for the watermark state.
    ///
    /// This property is atomic so multiple threads can safely read the channel writability flag.
    /// All other activity in this structure runs on the event loop thread.
    ///
    /// Code operating on this atomic uses load and store instead of compare-and-swap (CAS),
    /// because only the event loop thread writes to it and all unsynchronized access is read-only.
    /// Without racing writes, CAS isn't needed. In most cases, loads and stores are free because
    /// callers rarely check channel writability from another thread, keeping this cache line
    /// uncontended. CAS always carries runtime cost over loads and stores.
    let writable = ManagedAtomic(true)

    /// The number of bytes outstanding on the network.
    private var outstandingBytes: Int = 0

    /// The configured write buffer watermarks.
    private(set) var waterMarks = ChannelOptions.Types.WriteBufferWaterMark(low: 32 * 1024, high: 64 * 1024)

    /// Adds queued bytes to the outstanding count and returns a Boolean value that indicates whether writability changed.
    ///
    /// - Parameters:
    ///   - newBytes: The number of bytes queued to send, but not yet sent.
    /// - Returns: `true` if the writability state changed; otherwise, `false`.
    mutating func writabilityChanges(whenQueueingBytes newBytes: Int) -> Bool {
        self.outstandingBytes += newBytes
        if self.outstandingBytes > self.waterMarks.high && self.writable.load(ordering: .relaxed) {
            self.writable.store(false, ordering: .relaxed)
            return true
        }

        return false
    }

    /// Removes sent bytes from the outstanding count and returns a Boolean value that indicates whether writability changed.
    ///
    /// - Parameters:
    ///   - sentBytes: The number of bytes sent to the network.
    /// - Returns: `true` if the writability state changed; otherwise, `false`.
    mutating func writabilityChanges(whenBytesSent sentBytes: Int) -> Bool {
        self.outstandingBytes -= sentBytes
        if self.outstandingBytes < self.waterMarks.low && !self.writable.load(ordering: .relaxed) {
            self.writable.store(true, ordering: .relaxed)
            return true
        }

        return false
    }

    /// Updates the write buffer watermarks and returns a Boolean value that indicates whether writability changed.
    ///
    /// - Parameters:
    ///   - waterMarks: The new `WriteBufferWaterMark` values to use.
    /// - Returns: `true` if the writability state changed; otherwise, `false`.
    mutating func writabilityChanges(
        whenUpdatingWaterMarks waterMarks: ChannelOptions.Types.WriteBufferWaterMark
    ) -> Bool {
        let writable = self.writable.load(ordering: .relaxed)
        self.waterMarks = waterMarks

        if writable && self.outstandingBytes > self.waterMarks.high {
            self.writable.store(false, ordering: .relaxed)
            return true
        } else if !writable && self.outstandingBytes < self.waterMarks.low {
            self.writable.store(true, ordering: .relaxed)
            return true
        }

        return false
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
internal final class NIOTSConnectionChannel: StateManagedNWConnectionChannel {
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

    /// The Dispatch queue that receives socket events for this connection.
    internal let connectionQueue: DispatchQueue

    /// A promise that succeeds or fails when a connection attempt completes.
    internal var connectPromise: EventLoopPromise<Void>?

    internal let nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?

    internal var parameters: NWParameters {
        let parameters = NWParameters(tls: self.tlsOptions, tcp: self.tcpOptions)
        self.nwParametersConfigurator?(parameters)
        return parameters
    }

    /// The TCP options for this connection.
    private var tcpOptions: NWProtocolTCP.Options

    internal var nwOptions: NWProtocolTCP.Options { self.tcpOptions }

    /// The TLS options for this connection, if any.
    private var tlsOptions: NWProtocolTLS.Options?

    /// The state of this connection channel.
    internal var state: ChannelState<ActiveSubstate> = .idle

    /// The active state, used to safely report channel state across threads.
    internal let isActive0 = ManagedAtomic(false)

    /// The channel activation type that this channel supports.
    internal let supportedActivationType: ActivationType = .connect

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

    /// The value of the `allowLocalEndpointReuse` option.
    internal var allowLocalEndpointReuse = false

    /// A Boolean value that indicates whether to use peer-to-peer connectivity when connecting to Bonjour services.
    internal var enablePeerToPeer = false

    /// The default Multipath service type.
    internal var multipathServiceType = NWParameters.MultipathServiceType.disabled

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

    /// The pooled receive buffer allocator for incoming data.
    private var recvBufferPool: NIOPooledRecvBufferAllocator

    /// The maximum number of buffers for the pooled receive buffer allocator to create.
    ///
    /// Once the channel supports multiple messages per read, this can become a
    /// `maxMessagesPerRead` property with a configurable channel option.
    private let recvBufferPoolCapacity = 4

    /// Creates a connection channel on the specified transport services event loop.
    ///
    /// You can't create `NIOTSConnectionChannel` instances on arbitrary `EventLoop` types.
    internal init(
        eventLoop: NIOTSEventLoop,
        parent: Channel? = nil,
        qos: DispatchQoS? = nil,
        minimumIncompleteReceiveLength: Int = 1,
        maximumReceiveLength: Int = 8192,
        tcpOptions: NWProtocolTCP.Options,
        tlsOptions: NWProtocolTLS.Options?,
        recvAllocator: RecvByteBufferAllocator = AdaptiveRecvByteBufferAllocator(),
        nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?
    ) {
        self.tsEventLoop = eventLoop
        self.closePromise = eventLoop.makePromise()
        self.parent = parent
        self.minimumIncompleteReceiveLength = minimumIncompleteReceiveLength
        self.maximumReceiveLength = maximumReceiveLength
        self.connectionQueue = eventLoop.channelQueue(label: "nio.nioTransportServices.connectionchannel", qos: qos)
        self.tcpOptions = tcpOptions
        self.tlsOptions = tlsOptions
        self.recvBufferPool = .init(capacity: Int(self.recvBufferPoolCapacity), recvAllocator: recvAllocator)
        self.nwParametersConfigurator = nwParametersConfigurator

        // Must come last, as it requires self to be completely initialized.
        self._pipeline = ChannelPipeline(channel: self)
    }

    /// Creates a connection channel wrapping an existing network connection.
    ///
    /// Wraps an already-established `NWConnection` on the specified `NIOTSEventLoop`.
    internal convenience init(
        wrapping connection: NWConnection,
        on eventLoop: NIOTSEventLoop,
        parent: Channel? = nil,
        qos: DispatchQoS? = nil,
        minimumIncompleteReceiveLength: Int = 1,
        maximumReceiveLength: Int = 8192,
        tcpOptions: NWProtocolTCP.Options,
        tlsOptions: NWProtocolTLS.Options?,
        recvAllocator: RecvByteBufferAllocator = AdaptiveRecvByteBufferAllocator(),
        nwParametersConfigurator: (@Sendable (NWParameters) -> Void)?
    ) {
        self.init(
            eventLoop: eventLoop,
            parent: parent,
            qos: qos,
            minimumIncompleteReceiveLength: minimumIncompleteReceiveLength,
            maximumReceiveLength: maximumReceiveLength,
            tcpOptions: tcpOptions,
            tlsOptions: tlsOptions,
            recvAllocator: recvAllocator,
            nwParametersConfigurator: nwParametersConfigurator
        )
        self.connection = connection
    }
}

// MARK:- NIOTSConnectionChannel implementation of Channel
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionChannel: Channel {
    func getChannelSpecificOption0<Option>(option: Option) throws -> Option.Value where Option: ChannelOption {
        if #available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *) {
            switch option {
            case is NIOTSChannelOptions.Types.NIOTSConnectionOption:
                return self.connection as! Option.Value
            default:
                // Fallthrough to non-restricted options.
                ()
            }
        }

        switch option {
        case is NIOTSChannelOptions.Types.NIOTSMultipathOption:
            return self.multipathServiceType as! Option.Value
        default:
            fatalError("option \(type(of: option)).\(option) not supported")
        }
    }

    func setChannelSpecificOption0<Option: ChannelOption>(option: Option, value: Option.Value) throws {
        self.eventLoop.preconditionInEventLoop()

        guard !self.closed else {
            throw ChannelError.ioOnClosedChannel
        }

        switch option {
        case is NIOTSChannelOptions.Types.NIOTSMultipathOption:
            self.multipathServiceType = value as! NIOTSChannelOptions.Types.NIOTSMultipathOption.Value
        default:
            fatalError("option \(type(of: option)).\(option) not supported")
        }
    }
}

// MARK:- NIOTSConnectionChannel implementation of StateManagedChannel.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionChannel: StateManagedChannel {
    typealias ActiveSubstate = TCPSubstate

    /// The half-closure substate of an active TCP connection.
    ///
    /// A TCP connection can be fully open or partially open. In the fully open state, both peers
    /// can send data. In a partially open state, only one peer can send data.
    enum TCPSubstate: NWConnectionSubstate {
        /// Both peers can send data.
        case open

        /// The local peer sent a FIN and can only receive data.
        case halfClosedLocal

        /// The remote peer sent a FIN; the local peer can still send data, but can't expect to receive more.
        case halfClosedRemote

        /// Both sides are closed while the channel is still in the active state; the only valid
        /// action is to drop the channel.
        case closed

        init() {
            self = .open
        }

        static func closeInput(state: inout ChannelState<NIOTSConnectionChannel.TCPSubstate>) throws {
            switch state {
            case .active(.open):
                state = .active(.halfClosedRemote)
            case .active(.halfClosedLocal):
                state = .active(.closed)
            case .idle, .registered, .activating, .active(.halfClosedRemote), .active(.closed), .inactive:
                throw NIOTSErrors.InvalidChannelStateTransition()
            }
        }

        static func closeOutput(state: inout ChannelState<NIOTSConnectionChannel.TCPSubstate>) throws {
            switch state {
            case .active(.open):
                state = .active(.halfClosedLocal)
            case .active(.halfClosedRemote):
                state = .active(.closed)
            case .active(.halfClosedLocal), .active(.closed):
                // This is a special case for closing the output, as it's user-controlled. If they already
                // closed it, we want to throw a special error to tell them.
                throw ChannelError.outputClosed
            case .idle, .registered, .activating, .inactive:
                throw NIOTSErrors.InvalidChannelStateTransition()
            }
        }
    }
}

// MARK:- Implementations of the callbacks passed to NWConnection.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionChannel {
    /// Handles a completed network receive from the underlying connection.
    ///
    /// The underlying `NWConnection` calls this method when a receive completes. If `content` is
    /// non-nil, the channel sends the received data through the pipeline and calls
    /// `fireChannelReadComplete`. If `content` is `nil`, either `isComplete` is `true` (indicating
    /// read-side half-closure) or `error` is non-nil (indicating the receive failed, though `content`
    /// can still carry data alongside an error).
    private func dataReceivedHandler(
        content: Data?,
        context: NWConnection.ContentContext?,
        isComplete: Bool,
        error: NWError?
    ) {
        precondition(self.outstandingRead)
        self.outstandingRead = false

        guard self.isActive else {
            // If we're already not active, we aren't going to process any of this: it's likely the result of an extra
            // read somewhere along the line.
            return
        }

        // First things first, if there's data we need to deliver it.
        if let content = content {
            // It would be nice if we didn't have to do this copy, but I'm not sure how to avoid it with the current Data
            // APIs.
            let (buffer, bytesReceived) = self.recvBufferPool.buffer(allocator: allocator) { $0.writeBytes(content) }

            self.recvBufferPool.record(actualReadBytes: bytesReceived)
            self.pipeline.fireChannelRead(buffer)
            self.pipeline.fireChannelReadComplete()

        }

        // Next, we want to check if there's an error. If there is, we're going to deliver it, and then close the connection with
        // it. Otherwise, we're going to check if we read EOF, and if we did we'll close with that instead.
        if let error = error {
            self.pipeline.fireErrorCaught(error)
            self.close0(error: error, mode: .all, promise: nil)
        } else if isComplete {
            self.didReadEOF()
        }

        // Last, issue a new read automatically if we need to.
        self.readIfNeeded0()
    }

    /// Notifies the channel pipeline when the underlying connection reports a better path change.
    ///
    /// The underlying `NWConnection` calls this method when a better path becomes available or
    /// unavailable.
    private func betterPathHandler(available: Bool) {
        if available {
            self.pipeline.fireUserInboundEventTriggered(NIOTSNetworkEvents.BetterPathAvailable())
        } else {
            self.pipeline.fireUserInboundEventTriggered(NIOTSNetworkEvents.BetterPathUnavailable())
        }
    }

    /// Notifies the channel pipeline when the underlying connection's viability changes.
    ///
    /// The underlying `NWConnection` calls this method when a path becomes viable or nonviable.
    private func viabilityUpdateHandler(_ isViable: Bool) {
        self.pipeline.fireUserInboundEventTriggered(NIOTSNetworkEvents.ViabilityUpdate(isViable: isViable))
    }

    /// Notifies the channel pipeline when the underlying connection switches network paths.
    ///
    /// The underlying `NWConnection` calls this method when the connection changes its `NWPath`.
    private func pathChangedHandler(newPath path: NWPath) {
        self.pipeline.fireUserInboundEventTriggered(NIOTSNetworkEvents.PathChanged(newPath: path))
    }
}

// MARK:- Implementations of state management for the channel.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionChannel {
    /// A Boolean value that indicates whether the inbound side of the connection is still open.
    internal var _inboundStreamOpen: Bool {
        switch self.state {
        case .active(.open), .active(.halfClosedLocal):
            return true
        case .idle, .registered, .activating, .active, .inactive:
            return false
        }
    }

    /// Drops all outstanding writes.
    ///
    /// Call this method only when the channel is inactive.
    private func dropOutstandingWrites(error: Error) {
        while self.pendingWrites.count > 0 {
            self.pendingWrites.removeFirst().promise?.fail(error)
        }
    }

    /// Handles an inbound end-of-file condition.
    ///
    /// If the channel supports remote half-closure, it emits `ChannelEvent.inputClosed`.
    /// Otherwise, it closes the channel with `ChannelError.eof`.
    private func didReadEOF() {
        if self.options.supportRemoteHalfClosure {
            // This is a half-closure, but the connection is still valid.
            do {
                try ActiveSubstate.closeInput(state: &self.state)
            } catch {
                return self.close0(error: error, mode: .all, promise: nil)
            }

            self.pipeline.fireUserInboundEventTriggered(ChannelEvent.inputClosed)
        } else {
            self.close0(error: ChannelError.eof, mode: .all, promise: nil)
        }
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionChannel {
    internal struct SynchronousOptions: NIOSynchronousChannelOptions {
        private let channel: NIOTSConnectionChannel

        fileprivate init(channel: NIOTSConnectionChannel) {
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

public struct NIOTSConnectionNotInitialized: Error, Hashable {
    public init() {}
}

public struct NIOTSChannelIsNotANIOTSConnectionChannel: Error, Hashable {
    public init() {}
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionChannel {
    fileprivate func metadata(definition: NWProtocolDefinition) throws -> NWProtocolMetadata? {
        guard let connection = self.connection else {
            throw NIOTSConnectionNotInitialized()
        }
        return connection.metadata(definition: definition)
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension Channel {
    /// Retrieves metadata for a specific protocol asynchronously from the underlying network connection.
    ///
    /// Queries the underlying `NWConnection` for `NWProtocolMetadata` matching `definition`. If
    /// `self` isn't a NIO Transport Services connection channel backed by an initialized
    /// `NWConnection`, the returned `EventLoopFuture` fails with
    /// ``NIOTSChannelIsNotANIOTSConnectionChannel`` or ``NIOTSConnectionNotInitialized``.
    ///
    /// - Parameters:
    ///   - definition: The `NWProtocolDefinition` identifying the protocol to query.
    /// - Returns: An `EventLoopFuture` that resolves to the `NWProtocolMetadata`, or `nil` if unavailable.
    public func getMetadata(definition: NWProtocolDefinition) -> EventLoopFuture<NWProtocolMetadata?> {
        guard let channel = self as? NIOTSConnectionChannel else {
            return self.eventLoop.makeFailedFuture(NIOTSChannelIsNotANIOTSConnectionChannel())
        }
        if self.eventLoop.inEventLoop {
            return self.eventLoop.makeCompletedFuture {
                try channel.metadata(definition: definition)
            }
        } else {
            return self.eventLoop.submit {
                try channel.metadata(definition: definition)
            }
        }
    }

    /// Retrieves metadata for a specific protocol synchronously from the underlying network connection.
    ///
    /// Queries the underlying `NWConnection` for `NWProtocolMetadata` matching `definition`.
    ///
    /// - Precondition: Call this method on the `EventLoop` that the `Channel` runs on.
    /// - Parameters:
    ///   - definition: The `NWProtocolDefinition` identifying the protocol to query.
    ///   - file: The file where the precondition check reports failures.
    ///   - line: The line where the precondition check reports failures.
    /// - Returns: The `NWProtocolMetadata` for `definition`, or `nil` if unavailable.
    /// - Throws: ``NIOTSChannelIsNotANIOTSConnectionChannel`` if `self` isn't a NIO Transport
    ///   Services connection channel, or ``NIOTSConnectionNotInitialized`` if its `NWConnection`
    ///   isn't initialized.
    public func getMetadataSync(
        definition: NWProtocolDefinition,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws -> NWProtocolMetadata? {
        self.eventLoop.preconditionInEventLoop(file: file, line: line)
        guard let channel = self as? NIOTSConnectionChannel else {
            throw NIOTSChannelIsNotANIOTSConnectionChannel()
        }
        return try channel.metadata(definition: definition)
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSConnectionChannel: @unchecked Sendable {}

#endif
