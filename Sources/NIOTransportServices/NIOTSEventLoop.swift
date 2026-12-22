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
#if swift(<6.1)
@preconcurrency import class Dispatch.DispatchSource
#else
import class Dispatch.DispatchSource
#endif
import Foundation
import Network

import NIOCore
import NIOConcurrencyHelpers

/// An event loop that uses Dispatch quality of service to schedule upcoming work.
///
/// `EventLoop` types that conform to ``QoSEventLoop`` interact with Dispatch using `DispatchQoS` to
/// propagate quality of service (QoS) information for a task block. This lets you dispatch tasks
/// onto an event loop with a different priority than most tasks on that loop.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
public protocol QoSEventLoop: EventLoop {
    /// Submits a task for the event loop to run at the specified quality of service.
    @preconcurrency
    func execute(qos: DispatchQoS, _ task: @escaping @Sendable () -> Void)

    /// Schedules a task to run on this event loop after the specified delay and quality of service.
    @preconcurrency
    func scheduleTask<T>(
        in time: TimeAmount,
        qos: DispatchQoS,
        _ task: @escaping @Sendable () throws -> T
    ) -> Scheduled<T>
}

/// The lifecycle state of an event loop.
///
/// You can shut down an event loop, but you can't restart it. When a loop is active, it accepts
/// new registrations and new scheduled work items. When a loop is shutting down, it stops accepting
/// new registrations but continues to accept new scheduled work items. When a loop is closed, it
/// accepts neither new registrations nor new scheduled work items, but it continues to process the
/// queue until the queue drains.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
private enum LifecycleState {
    case active
    case closing
    case closed
}

// It's okay for NIOTSEventLoop to be unchecked Sendable, since the state is isolated to the EL.
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
internal final class NIOTSEventLoop: QoSEventLoop, @unchecked Sendable {
    private let loop: DispatchQueue
    private let taskQueue: DispatchQueue
    private let inQueueKey: DispatchSpecificKey<UUID>
    private let loopID: UUID
    private let defaultQoS: DispatchQoS
    private let canBeShutDownIndividually: Bool

    /// All channels registered to this event loop.
    ///
    /// This dictionary serves two purposes: it keeps channels alive while they're registered so
    /// they can't leak, and it lets this event loop deliver events to them, such as requests to
    /// quiesce or shut down.
    private var registeredChannels: [ObjectIdentifier: Channel] = [:]

    /// The state of this event loop.
    private var state = LifecycleState.active

    /// A Boolean value that indicates whether this event loop accepts new channels.
    private var open: Bool {
        self.state == .active
    }

    /// A Boolean value that indicates whether the running code is on this event loop.
    ///
    /// Because of limitations in Dispatch's API, this check is pessimistic: in some cases a
    /// perfect implementation *could* return `true`, but this version can't prove it and returns
    /// `false`. If you need an exact assertion that code is running on the event loop, use
    /// SwiftNIO 1.11 or later and call `preconditionInEventLoop` or `assertInEventLoop`.
    ///
    /// Calling `DispatchQueue.sync(execute:)` to submit a block synchronously puts the running
    /// code on two queues at once --- the queue that submitted the block and the queue where the
    /// block runs. Dispatching another synchronous block to a third queue puts it on all three at
    /// once. Because libdispatch tracks only one “current” queue at a time in
    /// `DispatchQueue.getSpecific(key:)` (the queue actively running code), you can't detect the
    /// original event loop's queue through queue-specific data, and no alternative API exists
    /// outside assertions with `dispatchPrecondition(condition:)`. In these situations,
    /// `inEventLoop` returns `false` even though the code _is_ on the loop's queue. Avoiding this
    /// requires either ensuring no caller uses synchronous dispatch (which you can't enforce) or a
    /// future libdispatch API.
    public var inEventLoop: Bool {
        DispatchQueue.getSpecific(key: self.inQueueKey) == self.loopID
    }

    public convenience init(qos: DispatchQoS) {
        self.init(qos: qos, canBeShutDownIndividually: true)
    }

    internal init(qos: DispatchQoS, canBeShutDownIndividually: Bool) {
        self.loop = DispatchQueue(
            label: "nio.transportservices.eventloop.loop",
            qos: qos,
            autoreleaseFrequency: .workItem
        )
        self.taskQueue = DispatchQueue(label: "nio.transportservices.eventloop.taskqueue", target: self.loop)
        self.loopID = UUID()
        self.inQueueKey = DispatchSpecificKey()
        self.defaultQoS = qos
        self.canBeShutDownIndividually = canBeShutDownIndividually
        loop.setSpecific(key: inQueueKey, value: self.loopID)
    }

    @preconcurrency
    public func execute(_ task: @escaping @Sendable () -> Void) {
        self.execute(qos: self.defaultQoS, task)
    }

    @preconcurrency
    public func execute(qos: DispatchQoS, _ task: @escaping @Sendable () -> Void) {
        // Ideally we'd not accept new work while closed. Sadly, that's not possible with the current APIs for this.
        self.taskQueue.async(qos: qos, execute: task)
    }

    @preconcurrency
    public func scheduleTask<T>(deadline: NIODeadline, _ task: @escaping @Sendable () throws -> T) -> Scheduled<T> {
        self.scheduleTask(deadline: deadline, qos: self.defaultQoS, task)
    }

    @preconcurrency
    public func scheduleTask<T>(
        deadline: NIODeadline,
        qos: DispatchQoS,
        _ task: @escaping @Sendable () throws -> T
    ) -> Scheduled<T> {
        let p: EventLoopPromise<T> = self.makePromise()

        // Dispatch support for cancellation exists at the work-item level, so we explicitly create one here.
        // We set the QoS on this work item and explicitly enforce it when the block runs.
        let timerSource = DispatchSource.makeTimerSource(queue: self.taskQueue)
        timerSource.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline.uptimeNanoseconds))
        timerSource.setEventHandler(qos: qos, flags: .enforceQoS) {
            guard self.state != .closed else {
                p.fail(EventLoopError.shutdown)
                return
            }

            p.assumeIsolated().completeWith(
                Result {
                    try task()
                }
            )
        }
        timerSource.resume()

        // Create a retain cycle between the future and the timer source. This will be broken when the promise is
        // completed by the event handler and this callback is run.
        p.futureResult.whenComplete { _ in
            timerSource.cancel()
        }

        return Scheduled(
            promise: p,
            cancellationTask: {
                timerSource.cancel()
            }
        )
    }

    @preconcurrency
    public func scheduleTask<T>(
        in time: TimeAmount,
        _ task: @escaping @Sendable () throws -> T
    ) -> Scheduled<T> {
        self.scheduleTask(in: time, qos: self.defaultQoS, task)
    }

    @preconcurrency
    public func scheduleTask<T>(
        in time: TimeAmount,
        qos: DispatchQoS,
        _ task: @escaping @Sendable () throws -> T
    ) -> Scheduled<T> {
        self.scheduleTask(deadline: NIODeadline.now() + time, qos: qos, task)
    }

    @preconcurrency
    public func shutdownGracefully(queue: DispatchQueue, _ callback: @escaping @Sendable (Error?) -> Void) {
        guard self.canBeShutDownIndividually else {
            // The loops cannot be shut down by individually. They need to be shut down as a group and
            // `NIOTSEventLoopGroup` calls `closeGently` not this method.
            queue.async {
                callback(EventLoopError.unsupportedOperation)
            }
            return
        }

        self.closeGently().map {
            queue.async { callback(nil) }
        }.whenFailure { error in
            queue.async { callback(error) }
        }
    }

    @inlinable
    public func preconditionInEventLoop(file: StaticString, line: UInt) {
        dispatchPrecondition(condition: .onQueue(self.loop))
    }

    @inlinable
    public func preconditionNotInEventLoop(file: StaticString, line: UInt) {
        dispatchPrecondition(condition: .notOnQueue(self.loop))
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSEventLoop {
    /// Creates a dispatch queue for events on the specified channel.
    ///
    /// This `DispatchQueue` always runs on this `EventLoop`, so it's safe to use concurrently with
    /// the rest of the event loop.
    internal func channelQueue(label: String, qos: DispatchQoS? = nil) -> DispatchQueue {
        // If a QoS override is not requested, use the default.
        let qos = qos ?? self.defaultQoS
        return DispatchQueue(label: label, qos: qos, target: self.loop)
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSEventLoop {
    internal func closeGently() -> EventLoopFuture<Void> {
        let p: EventLoopPromise<Void> = self.makePromise()
        self.taskQueue.async {
            guard self.open else {
                p.fail(EventLoopError.shutdown)
                return
            }

            // Ok, time to shut down.
            self.state = .closing

            // We need to tell all currently-registered channels to close.
            let futures: [EventLoopFuture<Void>] = self.registeredChannels.map { _, channel in
                channel.close(promise: nil)
                return channel.closeFuture.flatMapErrorThrowing { error in
                    if let error = error as? ChannelError, error == .alreadyClosed {
                        return ()
                    } else {
                        throw error
                    }
                }
            }

            // The ordering here is important.
            // We must not transition into the closed state until *after* the caller has been notified that the
            // event loop is closed. Otherwise, this future is in real trouble, as if it needs to dispatch onto the
            // event loop it will be forbidden from doing so.
            let completionFuture = EventLoopFuture<Void>.andAllComplete(futures, on: self)
            completionFuture.cascade(to: p)
            completionFuture.whenComplete { (_: Result<Void, Error>) in
                self.state = .closed
            }
        }
        return p.futureResult
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSEventLoop {
    /// Records the specified channel with this event loop.
    internal func register(_ channel: Channel) throws {
        guard self.open else {
            throw EventLoopError.shutdown
        }

        channel.eventLoop.assertInEventLoop()
        self.registeredChannels[ObjectIdentifier(channel)] = channel
    }

    // We don't allow deregister to fail, as it doesn't make any sense.
    internal func deregister(_ channel: Channel) {
        channel.eventLoop.assertInEventLoop()
        let oldChannel = self.registeredChannels.removeValue(forKey: ObjectIdentifier(channel))
        assert(oldChannel != nil)
    }
}

@available(macOS 14.0, iOS 17.0, watchOS 10.0, tvOS 17.0, *)
extension NIOTSEventLoop: NIOSerialEventLoopExecutor {}

#endif
