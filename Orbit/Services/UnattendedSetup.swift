import CryptoKit
import Foundation

/// Answers a Linux installer's questions ahead of time, so a new machine goes from "Create" to
/// a login prompt (and an ssh session) without clicking through the installer.
///
/// Orbit builds a small disc with an answer file and attaches it next to the installer. The
/// installers look for it by themselves:
/// - Ubuntu Server: cloud-init finds a disc labelled CIDATA and reads its `autoinstall` section.
/// - Fedora, Rocky, AlmaLinux, CentOS Stream: Anaconda reads `ks.cfg` from a disc labelled OEMDRV.
struct UnattendedSetup: Equatable {
    enum Kind: Equatable {
        case ubuntuAutoinstall
        case kickstart

        var volumeLabel: String { self == .ubuntuAutoinstall ? "CIDATA" : "OEMDRV" }
    }

    static let discName = "orbit-setup.iso"

    var username: String
    /// Never stored: only its hash goes on the disc.
    var password: String
    var hostname: String
    var publicKey: String?

    /// Templates whose installer reads an answer disc on its own.
    static func kind(forTemplate id: String) -> Kind? {
        switch id {
        case "ubuntu-server": .ubuntuAutoinstall
        case "fedora-server", "rocky", "alma", "centos": .kickstart
        default: nil
        }
    }

    // MARK: - Validation

    /// Lowercase, as Linux account names are.
    static func isValidUsername(_ name: String) -> Bool {
        name.range(of: #"^[a-z_][a-z0-9_-]{0,31}$"#, options: .regularExpression) != nil && name != "root"
    }

    /// A hostname fit for DNS: letters, digits and dashes.
    static func sanitizedHostname(_ name: String) -> String {
        let mapped = name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined()
        let trimmed = mapped.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return String(trimmed.prefix(40)).isEmpty ? "orbit" : String(trimmed.prefix(40))
    }

    var isValid: Bool {
        Self.isValidUsername(username) && !password.isEmpty && !password.contains("\n")
            && (publicKey.map(SSHAccess.isValidPublicKey) ?? true)
    }

    // MARK: - Answer files

    /// Files for the disc, by name.
    func files(for kind: Kind, instanceID: UUID) -> [String: String] {
        let hash = Self.sha512Crypt(password: password, salt: Self.randomSalt())
        switch kind {
        case .ubuntuAutoinstall:
            return ["user-data": ubuntuUserData(hash: hash), "meta-data": "instance-id: orbit-\(instanceID.uuidString.lowercased())\n"]
        case .kickstart:
            return ["ks.cfg": kickstart(hash: hash)]
        }
    }

    func ubuntuUserData(hash: String) -> String {
        var yaml = """
            #cloud-config
            autoinstall:
              version: 1
              locale: en_US.UTF-8
              keyboard:
                layout: us
              identity:
                hostname: \(Self.sanitizedHostname(hostname))
                username: \(username)
                password: "\(hash)"
              ssh:
                install-server: true
                allow-pw: true

            """
        if let publicKey {
            yaml += "    authorized-keys:\n      - \"\(publicKey)\"\n"
        }
        yaml += """
              storage:
                layout:
                  name: direct
              shutdown: poweroff

            """
        return yaml
    }

    func kickstart(hash: String) -> String {
        var text = """
            # Written by Orbit
            lang en_US.UTF-8
            keyboard us
            timezone UTC --utc
            network --bootproto=dhcp --hostname=\(Self.sanitizedHostname(hostname))
            rootpw --lock
            user --name=\(username) --groups=wheel --iscrypted --password=\(hash)

            """
        if let publicKey {
            text += "sshkey --username=\(username) \"\(publicKey)\"\n"
        }
        text += """
            services --enabled=sshd
            ignoredisk --only-use=vda
            zerombr
            clearpart --all --initlabel
            autopart
            bootloader --location=mbr
            poweroff

            %packages
            @core
            openssh-server
            %end

            """
        return text
    }

    // MARK: - Disc

    /// Write the answer disc into the machine's package and return its file.
    nonisolated static func buildDisc(files: [String: String], kind: Kind, in package: URL) async throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("orbit-setup-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: work) }
        try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (name, text) in files {
            try Data(text.utf8).write(to: work.appendingPathComponent(name))
        }
        let destination = package.appendingPathComponent(discName)
        let temp = package.appendingPathComponent(".\(discName).\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: temp) }
        try await DiskImageService.run(URL(fileURLWithPath: "/usr/bin/tar"), [
            "-cf", temp.path, "--format", "iso9660",
            "--options", "iso9660:volume-id=\(kind.volumeLabel),iso9660:joliet,iso9660:rockridge",
            "-C", work.path, "."
        ])
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: temp, to: destination)
        return destination
    }

    // MARK: - Password hash

    private static let cryptAlphabet = Array("./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)

    static func randomSalt() -> String {
        String((0..<16).map { _ in Character(UnicodeScalar(cryptAlphabet.randomElement()!)) })
    }

    /// SHA-512 crypt (`$6$`), the format Linux stores passwords in. macOS has no tool for it.
    static func sha512Crypt(password: String, salt: String, rounds: Int = 5000) -> String {
        let key = Array(password.utf8)
        let saltBytes = Array(salt.prefix(16).utf8)

        func sha(_ parts: [UInt8]...) -> [UInt8] {
            var hasher = SHA512()
            for part in parts { hasher.update(data: part) }
            return Array(hasher.finalize())
        }
        /// `digest` repeated and cut to exactly `length` bytes.
        func stretched(_ digest: [UInt8], to length: Int) -> [UInt8] {
            var out: [UInt8] = []
            while out.count < length { out += digest }
            return Array(out.prefix(length))
        }

        let digestB = sha(key, saltBytes, key)
        var inputA = key + saltBytes + stretched(digestB, to: key.count)
        var n = key.count
        while n > 0 {
            inputA += (n & 1) == 1 ? digestB : key
            n >>= 1
        }
        var digest = sha(inputA)

        let p = stretched(sha(Array(repeating: key, count: key.count).flatMap { $0 }), to: key.count)
        let s = stretched(sha(Array(repeating: saltBytes, count: 16 + Int(digest[0])).flatMap { $0 }), to: saltBytes.count)

        for round in 0..<rounds {
            var input: [UInt8] = round & 1 == 1 ? p : digest
            if round % 3 != 0 { input += s }
            if round % 7 != 0 { input += p }
            input += round & 1 == 1 ? digest : p
            digest = sha(input)
        }

        let order: [(Int, Int, Int)] = [(0, 21, 42), (22, 43, 1), (44, 2, 23), (3, 24, 45), (25, 46, 4), (47, 5, 26), (6, 27, 48),
                                        (28, 49, 7), (50, 8, 29), (9, 30, 51), (31, 52, 10), (53, 11, 32), (12, 33, 54), (34, 55, 13),
                                        (56, 14, 35), (15, 36, 57), (37, 58, 16), (59, 17, 38), (18, 39, 60), (40, 61, 19), (62, 20, 41)]
        var encoded: [UInt8] = []
        func emit(_ value: Int, _ count: Int) {
            var v = value
            for _ in 0..<count {
                encoded.append(cryptAlphabet[v & 0x3F])
                v >>= 6
            }
        }
        for (a, b, c) in order {
            emit(Int(digest[a]) << 16 | Int(digest[b]) << 8 | Int(digest[c]), 4)
        }
        emit(Int(digest[63]), 2)

        let prefix = rounds == 5000 ? "$6$" : "$6$rounds=\(rounds)$"
        return prefix + String(decoding: saltBytes, as: UTF8.self) + "$" + String(decoding: encoded, as: UTF8.self)
    }
}
