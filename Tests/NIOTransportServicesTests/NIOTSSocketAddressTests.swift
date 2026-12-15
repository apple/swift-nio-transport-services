//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2026 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

#if canImport(Network)
import XCTest
import Foundation
import NIOCore
import Network
@testable import NIOTransportServices

@available(macOS 10.14, iOS 12.0, tvOS 12.0, watchOS 6, *)
final class NIOTSSocketAddressTests: XCTestCase {
    private func makeIPv6SocketAddress(_ address: String, port: UInt16, scopeID: UInt32) -> SocketAddress {
        var addr = sockaddr_in6()
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_port = port.bigEndian
        addr.sin6_scope_id = scopeID
        XCTAssertEqual(inet_pton(AF_INET6, address, &addr.sin6_addr), 1)
        return SocketAddress(addr, host: address)
    }

    private func sockaddrIn6(_ address: SocketAddress) throws -> sockaddr_in6 {
        guard case .v6(let v6Address) = address else {
            XCTFail("Expected an IPv6 SocketAddress, got \(address)")
            throw NIOTSErrors.UnableToResolveEndpoint()
        }
        return v6Address.address
    }

    func testScopedIPv6AddressKeepsItsInterfaceInNWEndpoint() throws {
        // The loopback interface exists on every Apple platform.
        let loopbackIndex = if_nametoindex("lo0")
        XCTAssertNotEqual(loopbackIndex, 0)

        let socketAddress = self.makeIPv6SocketAddress("fe80::1", port: 8080, scopeID: loopbackIndex)
        let endpoint = NWEndpoint(fromSocketAddress: socketAddress)

        guard case .hostPort(.ipv6(let host), let port) = endpoint else {
            XCTFail("Expected an IPv6 host and port endpoint, got \(endpoint)")
            return
        }
        XCTAssertEqual(port.rawValue, 8080)
        XCTAssertEqual(host.interface?.name, "lo0")
        XCTAssertEqual(host.interface?.index, Int(loopbackIndex))
    }

    func testScopedIPv6AddressRoundTripsThroughNWEndpoint() throws {
        let loopbackIndex = if_nametoindex("lo0")
        XCTAssertNotEqual(loopbackIndex, 0)

        let original = self.makeIPv6SocketAddress("fe80::1", port: 8080, scopeID: loopbackIndex)
        let roundTripped = try SocketAddress(fromNWEndpoint: NWEndpoint(fromSocketAddress: original))

        let originalAddr = try self.sockaddrIn6(original)
        let roundTrippedAddr = try self.sockaddrIn6(roundTripped)
        XCTAssertEqual(roundTrippedAddr.sin6_scope_id, loopbackIndex)
        XCTAssertEqual(roundTrippedAddr.sin6_port, originalAddr.sin6_port)
        XCTAssertEqual(
            withUnsafeBytes(of: roundTrippedAddr.sin6_addr) { Array($0) },
            withUnsafeBytes(of: originalAddr.sin6_addr) { Array($0) }
        )
    }

    func testUnscopedIPv6AddressHasNoInterface() throws {
        let original = self.makeIPv6SocketAddress("2001:db8::1", port: 8080, scopeID: 0)
        let endpoint = NWEndpoint(fromSocketAddress: original)

        guard case .hostPort(.ipv6(let host), _) = endpoint else {
            XCTFail("Expected an IPv6 host and port endpoint, got \(endpoint)")
            return
        }
        XCTAssertNil(host.interface)

        let roundTrippedAddr = try self.sockaddrIn6(SocketAddress(fromNWEndpoint: endpoint))
        XCTAssertEqual(roundTrippedAddr.sin6_scope_id, 0)
    }
}
#endif
