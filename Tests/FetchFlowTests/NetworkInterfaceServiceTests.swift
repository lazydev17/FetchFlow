import XCTest
@testable import FetchFlow

final class NetworkInterfaceServiceTests: XCTestCase {
    private let sampleInterfaces: [NetworkInterfaceInfo] = [
        NetworkInterfaceInfo(name: "utun4", displayName: "VPN Tunnel (utun4)", ipAddress: "10.66.0.2", isVPN: true, isPointToPoint: true),
        NetworkInterfaceInfo(name: "en0", displayName: "Wi-Fi (en0)", ipAddress: "192.168.1.42", isVPN: false, isPointToPoint: false),
    ]

    func testAnyModeAlwaysReturnsNil() {
        XCTAssertNil(NetworkInterfaceService.resolveBoundInterface(mode: "any", interfaces: sampleInterfaces))
        XCTAssertNil(NetworkInterfaceService.resolveBoundInterface(mode: "any", interfaces: []))
    }

    func testAutoVpnSelectsActiveTunnelOrNilWhenMissing() {
        XCTAssertEqual(NetworkInterfaceService.resolveBoundInterface(mode: "auto_vpn", interfaces: sampleInterfaces), "utun4")
        let nonVpnOnly = sampleInterfaces.filter { !$0.isVPN }
        XCTAssertNil(NetworkInterfaceService.resolveBoundInterface(mode: "auto_vpn", interfaces: nonVpnOnly))
    }

    func testExplicitInterfaceReturnsNameOnlyWhenInterfaceIsPresent() {
        XCTAssertEqual(NetworkInterfaceService.resolveBoundInterface(mode: "en0", interfaces: sampleInterfaces), "en0")
        XCTAssertEqual(NetworkInterfaceService.resolveBoundInterface(mode: "utun4", interfaces: sampleInterfaces), "utun4")
        XCTAssertNil(NetworkInterfaceService.resolveBoundInterface(mode: "non_existent_mock_tun99", interfaces: sampleInterfaces))
    }

    func testScanInterfacesFiltersNonRoutableAndLinkLocal() {
        let scanned = NetworkInterfaceService.scanInterfaces()
        XCTAssertFalse(scanned.contains(where: { $0.ipAddress == "0.0.0.0" }))
        XCTAssertFalse(scanned.contains(where: { $0.ipAddress.lowercased().hasPrefix("fe80:") }))
        XCTAssertFalse(scanned.contains(where: { $0.name.hasPrefix("lo") }))
    }
}
