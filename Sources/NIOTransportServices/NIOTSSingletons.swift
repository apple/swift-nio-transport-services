//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2023 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

#if canImport(Network)
import Dispatch
import NIOCore

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension NIOTSEventLoopGroup {
    /// A globally shared, lazily initialized singleton event loop group.
    ///
    /// SwiftNIO encourages precise management of operating system resources such as threads and
    /// file descriptors. However, programs usually share some resources --- such as the main
    /// `EventLoopGroup` --- globally. Many programs otherwise have to pass an `EventLoopGroup`
    /// around even when they don't need to shut it down and release all operating system resources.
    /// Use this singleton ``NIOTSEventLoopGroup`` when your app or library needs a shared group
    /// that stays alive for the lifetime of the process.
    ///
    /// Programs and libraries that don't access this singleton incur no extra resource usage,
    /// because the group initializes lazily on first use.
    ///
    /// `NIOSingletons.groupLoopCountSuggestion` sets the loop count for this group.
    ///
    /// > Note: If you don't want any code to create global singleton resources, set
    /// > `NIOSingletons.singletonsEnabledSuggestion` to `false`. Any code that then tries to use
    /// > the global singletons crashes.
    public static var singleton: NIOTSEventLoopGroup {
        NIOSingletons.transportServicesEventLoopGroup
    }
}

// swift-format-ignore: DontRepeatTypeInStaticProperties
@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
extension EventLoopGroup where Self == NIOTSEventLoopGroup {
    /// A globally shared, lazily initialized singleton transport services event loop group.
    ///
    /// This property returns the same ``NIOTSEventLoopGroup`` instance as
    /// ``NIOTSEventLoopGroup/singleton``.
    public static var singletonNIOTSEventLoopGroup: Self {
        NIOTSEventLoopGroup.singleton
    }
}

extension NIOSingletons {
    /// A globally shared, lazily initialized singleton transport services event loop group.
    ///
    /// SwiftNIO encourages precise management of operating system resources such as threads and
    /// file descriptors. However, programs usually share some resources --- such as the main
    /// `EventLoopGroup` --- globally. Many programs otherwise have to pass an `EventLoopGroup`
    /// around even when they don't need to shut it down and release all operating system resources.
    /// Use this singleton ``NIOTSEventLoopGroup`` when your app or library needs a shared group
    /// that stays alive for the lifetime of the process.
    ///
    /// Programs and libraries that don't access this singleton incur no extra resource usage,
    /// because the group initializes lazily on first use.
    ///
    /// `NIOSingletons.groupLoopCountSuggestion` sets the loop count for this group.
    ///
    /// > Note: If you don't want any code to create global singleton resources, set
    /// > `NIOSingletons.singletonsEnabledSuggestion` to `false`. Any code that then tries to use
    /// > the global singletons crashes.
    @available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
    public static var transportServicesEventLoopGroup: NIOTSEventLoopGroup {
        globalTransportServicesEventLoopGroup
    }
}

@available(OSX 10.14, iOS 12.0, tvOS 12.0, watchOS 6.0, *)
private let globalTransportServicesEventLoopGroup: NIOTSEventLoopGroup = {
    guard NIOSingletons.singletonsEnabledSuggestion else {
        fatalError(
            """
            Cannot create global singleton NIOThreadPool because the global singletons have been \
            disabled by setting `NIOSingletons.singletonsEnabledSuggestion = false`
            """
        )
    }

    let group = NIOTSEventLoopGroup._makePerpetualGroup(
        loopCount: NIOSingletons.groupLoopCountSuggestion,
        defaultQoS: .default
    )
    _ = Unmanaged.passUnretained(group).retain()  // Never gonna give you up, never gonna let you down.
    return group
}()
#endif
