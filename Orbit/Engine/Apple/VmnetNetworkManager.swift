//
// Adapted from UTM (https://github.com/utmapp/UTM), Services/UTMAppleVmnetNetworkManager.swift
// Copyright © 2025 osy. Licensed under the Apache License, Version 2.0.
// Modifications Copyright © 2026 Orbit.
//

import Foundation
import Virtualization
import vmnet

/// Shares one vmnet network per mode between all running VMs so guests can see each other.
@MainActor
final class VmnetNetworkManager {
    static let shared = VmnetNetworkManager()

    private struct Entry {
        weak var attachment: VZVmnetNetworkDeviceAttachment?
    }

    private var entries: [UInt32: Entry] = [:]

    func attachment(for mode: vmnet_mode_t) throws -> VZVmnetNetworkDeviceAttachment {
        if let attachment = entries[mode.rawValue]?.attachment {
            return attachment
        }
        let network = try createNetwork(mode: mode)
        defer { Unmanaged<CFTypeRef>.fromOpaque(UnsafeRawPointer(network)).release() }
        let attachment = VZVmnetNetworkDeviceAttachment(network: network)
        entries[mode.rawValue] = Entry(attachment: attachment)
        return attachment
    }

    private var labs: [UUID: Entry] = [:]
    /// The gateway address each running lab network was given: how its host-side interface is found.
    private(set) var labGateways: [UUID: String] = [:]

    /// The private network of one lab: host mode (no route to the internet or the local
    /// network), its own subnet, shared by that lab's running machines and no others.
    func labAttachment(for lab: UUID) throws -> VZVmnetNetworkDeviceAttachment {
        if let attachment = labs[lab]?.attachment {
            return attachment
        }
        var network: vmnet_network_ref?
        for subnet in Self.labSubnets(for: lab) {
            if let made = try? createNetwork(mode: .VMNET_HOST_MODE, subnet: in_addr(s_addr: inet_addr(subnet))) {
                network = made
                labGateways[lab] = subnet
                break
            }
        }
        guard let network else {
            throw VMError.invalidConfiguration("Orbit couldn't create a private network for this lab. Stop machines in other labs and try again.")
        }
        defer { Unmanaged<CFTypeRef>.fromOpaque(UnsafeRawPointer(network)).release() }
        let attachment = VZVmnetNetworkDeviceAttachment(network: network)
        labs[lab] = Entry(attachment: attachment)
        return attachment
    }

    /// Gateway addresses to try for a lab, starting from one picked by its id so the same lab
    /// usually gets the same subnet (10.77.x.0/24, outside what NAT and QEMU hand out).
    nonisolated static func labSubnets(for lab: UUID) -> [String] {
        let seed = Int(lab.uuid.0) << 8 | Int(lab.uuid.1)
        return (0..<8).map { "10.77.\((seed + $0 * 31) % 250 + 1).1" }
    }

    /// A fixed subnet outside the ranges NAT and QEMU draw from keeps guest addresses stable.
    private func preferredSubnet(for mode: vmnet_mode_t) -> in_addr? {
        switch mode {
        case .VMNET_SHARED_MODE: in_addr(s_addr: inet_addr("192.168.96.1"))
        case .VMNET_HOST_MODE: in_addr(s_addr: inet_addr("192.168.160.1"))
        default: nil
        }
    }

    private func createNetwork(mode: vmnet_mode_t) throws -> vmnet_network_ref {
        if let subnet = preferredSubnet(for: mode), let network = try? createNetwork(mode: mode, subnet: subnet) {
            return network
        }
        return try createNetwork(mode: mode, subnet: nil)
    }

    private func createNetwork(mode: vmnet_mode_t, subnet: in_addr?) throws -> vmnet_network_ref {
        var status = vmnet_return_t.VMNET_SUCCESS
        guard let configuration = vmnet_network_configuration_create(mode, &status) else {
            throw VMError.invalidConfiguration("Could not create the virtual network (vmnet error \(status.rawValue)).")
        }
        defer { Unmanaged<CFTypeRef>.fromOpaque(UnsafeRawPointer(configuration)).release() }
        if var subnet {
            var mask = in_addr(s_addr: inet_addr("255.255.255.0"))
            status = vmnet_network_configuration_set_ipv4_subnet(configuration, &subnet, &mask)
            guard status == .VMNET_SUCCESS else {
                throw VMError.invalidConfiguration("Could not configure the virtual network (vmnet error \(status.rawValue)).")
            }
        }
        guard let network = vmnet_network_create(configuration, &status) else {
            throw VMError.invalidConfiguration("Could not create the virtual network (vmnet error \(status.rawValue)).")
        }
        return network
    }
}
