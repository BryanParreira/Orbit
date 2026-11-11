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

    // Real data from an Ubuntu guest: its installer asked DHCP with the MAC (.34, stale); the installed
    // system asks with a DUID, so its lease (.33) is not listed under the MAC at all.
    private let duidLeases = """
    {
    \tname=selftest
    \tip_address=192.168.64.33
    \thw_address=ff,f1:f5:dd:7f:0:2:0:0:ab:11:23:79:55:9e:29:ef:79:54
    \tidentifier=ff,f1:f5:dd:7f:0:2:0:0:ab:11:23:79:55:9e:29:ef:79:54
    \tlease=0x6af3e6b6
    }
    {
    \tname=selftest
    \tip_address=192.168.64.34
    \thw_address=1,6a:f2:b9:58:d8:6d
    \tidentifier=1,6a:f2:b9:58:d8:6d
    \tlease=0x6af3e6b3
    }
    """
    private let arp = """
    ? (192.168.64.1) at a2:9a:8e:81:a6:64 on bridge100 ifscope permanent [bridge]
    ? (192.168.64.33) at 6a:f2:b9:58:d8:6d on bridge100 ifscope [bridge]
    ? (192.168.64.34) at (incomplete) on bridge100 ifscope [bridge]
    """

    @Test func theLiveARPTableBeatsAStaleLease() {
        #expect(GuestNetwork.ipAddress(forMAC: "6a:f2:b9:58:d8:6d", leases: duidLeases, arp: arp) == "192.168.64.33")
    }

    @Test func fallsBackToLeasesWhenARPHasNothing() {
        #expect(GuestNetwork.ipAddress(forMAC: "6a:f2:b9:58:d8:6d", leases: duidLeases, arp: "") == "192.168.64.34")
    }

    @Test func arpWithDroppedZerosStillMatches() {
        let table = "? (192.168.64.30) at 6:93:38:e:57:4a on bridge100 ifscope [bridge]"
        #expect(GuestNetwork.address(inARPTable: table, forMAC: GuestNetwork.normalize("06:93:38:0e:57:4a")) == "192.168.64.30")
    }

    @Test func incompleteARPEntriesAreIgnored() {
        #expect(GuestNetwork.address(inARPTable: "? (192.168.64.34) at (incomplete) on bridge100 ifscope [bridge]", forMAC: "6a:f2:b9:58:d8:6d") == nil)
    }
}
