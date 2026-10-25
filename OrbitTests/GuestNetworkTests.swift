import Foundation
import Testing
@testable import Orbit

struct GuestNetworkTests {
    private let leases = """
    {
    \tname=old
    \tip_address=192.168.64.26
    \thw_address=1,6:93:38:e:57:4a
    \tidentifier=1,6:93:38:e:57:4a
    \tlease=0x6acaefdf
    }
    {
    \tname=new
    \tip_address=192.168.64.30
    \thw_address=1,6:93:38:e:57:4a
    \tidentifier=1,6:93:38:e:57:4a
    \tlease=0x6ad151cf
    }
    {
    \tip_address=192.168.64.27
    \thw_address=1,ee:f5:f4:8e:e1:e0
    \tlease=0x6acb3185
    }
    """

    @Test func findsTheNewestLeaseForAMACWithDroppedZeros() {
        #expect(GuestNetwork.ipAddress(forMAC: "06:93:38:0e:57:4a", leases: leases) == "192.168.64.30")
    }

    @Test func findsAnotherMachine() {
        #expect(GuestNetwork.ipAddress(forMAC: "EE:F5:F4:8E:E1:E0", leases: leases) == "192.168.64.27")
    }

    @Test func unknownMACHasNoAddress() {
        #expect(GuestNetwork.ipAddress(forMAC: "02:00:00:00:00:01", leases: leases) == nil)
    }

    @Test func emptyOrGarbageLeaseFileIsHarmless() {
        #expect(GuestNetwork.ipAddress(forMAC: "02:00:00:00:00:01", leases: "") == nil)
        #expect(GuestNetwork.parse("not a lease file").isEmpty)
    }

    @Test func diagnosticsRedactHomeFolder() {
        let text = Diagnostics.redact("opened \(NSHomeDirectory())/VMs")
        #expect(!text.contains(NSHomeDirectory()))
    }
}
