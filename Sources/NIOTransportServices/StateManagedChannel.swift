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
import NIOFoundationCompat
import NIOConcurrencyHelpers
import Dispatch
import Network
import Atomics

/// A substate of a channel in the active state.
///
/// Conforming types track finer-grained states while a channel is active --- for example, TCP
/// half-closure states in a TCP stream channel.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
internal protocol ActiveChannelSubstate {
    /// Creates the substate in its default initial state.
    init()
}

/// A state machine that tracks the lifecycle state of a connection channel.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
internal enum ChannelState<ActiveSubstate: ActiveChannelSubstate> {
    case idle
    case registered
    case activating
    case active(ActiveSubstate)
    case inactive

    /// Registers the channel on the event loop and transitions to the registered state.
    ///
    /// Unlike the other state-transition methods, this method has a side effect because a channel
    /// can't enter the registered state without verifying that registration succeeded.
    mutating func register(eventLoop: NIOTSEventLoop, channel: Channel) throws {
        guard case .idle = self else {
            throw NIOTSErrors.InvalidChannelStateTransition()
        }
        try eventLoop.register(channel)
        self = .registered
    }

    mutating func beginActivating() throws {
        guard case .registered = self else {
            throw NIOTSErrors.InvalidChannelStateTransition()
        }
        self = .activating
    }

    fileprivate mutating func becomeActive() throws {
        guard case .activating = self else {
            throw NIOTSErrors.InvalidChannelStateTransition()
        }
        self = .active(ActiveSubstate())
    }

    fileprivate mutating func becomeInactive() throws -> ChannelState {
        let oldState = self

        switch self {
        case .idle, .registered, .activating, .active:
            self = .inactive
        case .inactive:
            // In this state we're already closed.
            throw ChannelError.alreadyClosed
        }

        return oldState
    }
}

/// The activation modes that a channel can support.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
internal enum ActivationType {
    case connect
    case bind
}

/// A protocol for channels with a Network.framework state management layer.
///
/// This protocol provides default hooks for managing `Channel` state and default implementations
/// of `Channel` methods for common behaviors.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
internal protocol StateManagedChannel: Channel, ChannelCore {
    associatedtype ActiveSubstate: ActiveChannelSubstate

    var state: ChannelState<ActiveSubstate> { get set }

    var isActive0: ManagedAtomic<Bool> { get }

    var tsEventLoop: NIOTSEventLoop { get }

    var closePromise: EventLoopPromise<Void> { get }

    var supportedActivationType: ActivationType { get }

    func beginActivating0(to: NWEndpoint, promise: EventLoopPromise<Void>?)

    func becomeActive0(promise: EventLoopPromise<Void>?)

    func alreadyConfigured0(promise: EventLoopPromise<Void>?)

    func doClose0(error: Error)

    func doHalfClose0(error: Error, promise: EventLoopPromise<Void>?)

    func readIfNeeded0()
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension StateManagedChannel {
    public var eventLoop: EventLoop {
        self.tsEventLoop
    }

    /// A Boolean value that indicates whether this channel is active.
    public var isActive: Bool {
        self.isActive0.load(ordering: .relaxed)
    }

    /// A Boolean value that indicates whether this channel is closed.
    ///
    /// This internal helper isn't part of the public API.
    internal var closed: Bool {
        switch self.state {
        case .inactive:
            return true
        case .idle, .registered, .activating, .active:
            return false
        }
    }

    public func register0(promise: EventLoopPromise<Void>?) {
        // TODO: does this need to do anything more than this?
        do {
            try self.state.register(eventLoop: self.tsEventLoop, channel: self)
            self.pipeline.fireChannelRegistered()
            promise?.succeed(())
        } catch {
            promise?.fail(error)
            self.close0(error: error, mode: .all, promise: nil)
        }
    }

    public func registerAlreadyConfigured0(promise: EventLoopPromise<Void>?) {
        do {
            try self.state.register(eventLoop: self.tsEventLoop, channel: self)
            self.pipeline.fireChannelRegistered()
            try self.state.beginActivating()
        } catch {
            promise?.fail(error)
            self.close0(error: error, mode: .all, promise: nil)
            return
        }

        // Ok, we are registered and ready to begin activating. Tell the channel: it must
        // call becomeActive0 directly.
        self.alreadyConfigured0(promise: promise)
    }

    public func connect0(to address: SocketAddress, promise: EventLoopPromise<Void>?) {
        self.activateWithType(type: .connect, to: NWEndpoint(fromSocketAddress: address), promise: promise)
    }

    public func connect0(to endpoint: NWEndpoint, promise: EventLoopPromise<Void>?) {
        self.activateWithType(type: .connect, to: endpoint, promise: promise)
    }

    public func bind0(to address: SocketAddress, promise: EventLoopPromise<Void>?) {
        self.activateWithType(type: .bind, to: NWEndpoint(fromSocketAddress: address), promise: promise)
    }

    public func bind0(to endpoint: NWEndpoint, promise: EventLoopPromise<Void>?) {
        self.activateWithType(type: .bind, to: endpoint, promise: promise)
    }

    public func close0(error: Error, mode: CloseMode, promise: EventLoopPromise<Void>?) {
        switch mode {
        case .all:
            let oldState: ChannelState<ActiveSubstate>
            do {
                oldState = try self.state.becomeInactive()
            } catch let thrownError {
                promise?.fail(thrownError)
                return
            }

            self.isActive0.store(false, ordering: .relaxed)

            self.doClose0(error: error)

            switch oldState {
            case .active:
                self.pipeline.fireChannelInactive()
                fallthrough
            case .registered, .activating:
                self.tsEventLoop.deregister(self)
                self.pipeline.fireChannelUnregistered()
            case .idle:
                // If this was already idle we don't have anything to do.
                break
            case .inactive:
                preconditionFailure("Should be prevented by state machine")
            }

            // Next we fire the promise passed to this method.
            promise?.succeed(())

            // Now we schedule our final cleanup. We need to keep the channel pipeline alive for at least one more event
            // loop tick, as more work might be using it.
            self.eventLoop.execute {
                self.removeHandlers(pipeline: self.pipeline)
                self.closePromise.succeed(())
            }

        case .input:
            promise?.fail(ChannelError.operationUnsupported)

        case .output:
            self.doHalfClose0(error: error, promise: promise)
        }
    }

    public func becomeActive0(promise: EventLoopPromise<Void>?) {
        // Here we crash if we cannot transition our state. That's because my understanding is that we
        // should not be able to hit this.
        do {
            try self.state.becomeActive()
        } catch {
            self.close0(error: error, mode: .all, promise: promise)
            return
        }

        self.isActive0.store(true, ordering: .relaxed)
        promise?.succeed(())
        self.pipeline.fireChannelActive()
        self.readIfNeeded0()
    }

    /// Activates the channel with the specified mode and endpoint.
    ///
    /// Activation logic is shared across `connect` and `bind`, while each channel type supports
    /// only one activation mode.
    private func activateWithType(type: ActivationType, to endpoint: NWEndpoint, promise: EventLoopPromise<Void>?) {
        guard type == self.supportedActivationType else {
            promise?.fail(ChannelError.operationUnsupported)
            return
        }

        do {
            try self.state.beginActivating()
        } catch {
            promise?.fail(error)
            return
        }

        self.beginActivating0(to: endpoint, promise: promise)
    }
}
#endif
