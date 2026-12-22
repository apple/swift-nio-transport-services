# NIO Transport Services

Use Network.framework and Dispatch to run [SwiftNIO](https://github.com/apple/swift-nio) applications on Apple platforms.

## About NIO Transport Services

NIO Transport Services extends SwiftNIO for Apple platforms by using [Network.framework](https://developer.apple.com/documentation/network) for network connectivity and [Dispatch](https://developer.apple.com/documentation/dispatch) for concurrency. It provides an alternative [EventLoop](https://swiftpackageindex.com/apple/swift-nio/main/documentation/niocore/eventloop), [EventLoopGroup](https://swiftpackageindex.com/apple/swift-nio/main/documentation/niocore/eventloopgroup), and several alternative [Channel](https://swiftpackageindex.com/apple/swift-nio/main/documentation/niocore/channel) and bootstrap types.

NIO Transport Services also uses the richer API of Network.framework to give you more insight into network behavior than standard NIO applications receive. This includes waiting for connectivity until a network route is available, along with the proxy and VPN support built into Network.framework.

Standard NIO applications work with NIO Transport Services when you switch to its event loops and bootstraps.

## Understand the Transport Services name

Network.framework is Apple's reference implementation of the [proposed post-sockets API](https://datatracker.ietf.org/wg/taps/charter/) that the IETF Transport Services Working Group (TAPS) develops. To reflect the long-term direction of interfaces like Network.framework, this module is named `NIOTransportServices` rather than `NIONetworkFramework`.

## Add NIO Transport Services to your project

NIO Transport Services uses Swift Package Manager as its primary build tool. To depend on NIO Transport Services in your project, add it to the `dependencies` clause in your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.13.0")
]
```

Then add the `NIOTransportServices` module to your target dependencies.

In an Xcode project (Xcode 11 or later), choose File > Swift Packages > Add Package Dependency. Enter `https://github.com/apple/swift-nio-transport-services.git`, click Next twice, make sure `NIOTransportServices` is selected, and click Finish. You can then `import NIOTransportServices` in your project.

### Supported platforms

NIO Transport Services runs on platforms that support Network.framework: macOS 10.14+, iOS 12+, tvOS 12+, and watchOS 6+.

To let dependencies use NIO Transport Services when it's available and fall back to NIO when it isn't, all code lives behind import guards that check for Network.framework. As a result, you can build NIO Transport Services on platforms where Network.framework isn't available --- including macOS 10.12+, iOS 10+, tvOS 10+, watchOS 6+, and Linux --- but it only functions on macOS 10.14+, iOS 12+, tvOS 12+, and watchOS 6+.

## Versioning

Like the rest of the SwiftNIO family, `swift-nio-transport-services` follows [SemVer 2.0.0](https://semver.org/#semantic-versioning-200) with a separate document declaring [SwiftNIO's Public API](https://github.com/apple/swift-nio/blob/main/docs/public-api.md).

### NIO Transport Services 1.x

`swift-nio-transport-services` 1.x is part of the SwiftNIO 2 family of repositories and depends only on [`swift-nio`](https://github.com/apple/swift-nio), Swift 5.7, and an Apple OS that supports Network.framework. As the latest version, it lives on the [`main`](https://github.com/apple/swift-nio-transport-services) branch.

To depend on `swift-nio-transport-services`, add the following entry to `dependencies` in your `Package.swift`:

```swift
.package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.0.0"),
```

Recent versions of SwiftNIO Transport Services support Swift 6.0 and newer. The following table lists the minimum Swift version for each release:

SwiftNIO Transport Services | Minimum Swift version
----------------------------|----------------------
`1.0.0 ..< 1.11.0`          | 5.0
`1.11.0 ..< 1.12.0`         | 5.2
`1.12.0 ..< 1.15.0`         | 5.4
`1.15.0 ..< 1.17.0`         | 5.5.2
`1.17.0 ..< 1.19.0`         | 5.6
`1.19.0 ..< 1.21.0`         | 5.7
`1.21.0 ..< 1.25.0`         | 5.8
`1.25.0 ..< 1.26.0`         | 5.10
`1.26.0 ..< 1.27.0`         | 6.0
`1.27.0 ...`                | 6.1

### NIO Transport Services 0.x

The legacy `swift-nio-transport-services` 0.x release is part of the SwiftNIO 1 family of repositories and works with Swift 4.1 and newer. Find the source code on the [`swift-nio-transport-services-swift-4-maintenance`](https://github.com/apple/swift-nio-transport-services/tree/swift-nio-transport-services-swift-4-maintenance) branch.

## Develop NIO Transport Services

Developing NIO Transport Services works like any other Swift Package Manager project, with a few contribution processes to follow. For details, see `CONTRIBUTING.md` in this repository.

The [Code of Conduct](https://github.com/apple/.github/blob/main/CODE_OF_CONDUCT.md) covers all work on NIO Transport Services.

