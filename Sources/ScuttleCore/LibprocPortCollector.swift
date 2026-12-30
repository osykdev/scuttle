import Darwin
import Foundation

public struct LibprocPortCollector: PortCollecting {
    private let inspector: LibprocProcessInspector

    public init(inspector: LibprocProcessInspector = LibprocProcessInspector()) {
        self.inspector = inspector
    }

    public func collectListeningPorts() async -> [ListeningPort] {
        let pids = inspector.listAllPIDs()
        var results: [ListeningPort] = []

        for pid in pids {
            let sockets = readTCPListeningSockets(pid: pid)
            guard !sockets.isEmpty else { continue }
            guard let details = inspector.inspectProcess(pid: pid, includeArguments: true) else { continue }

            let isProtected = ProcessGuardrails.isProtected(
                pid: pid,
                processName: details.name,
                executablePath: details.executablePath
            )
            let isSystem = ProcessGuardrails.isSystemProcess(
                pid: pid,
                processName: details.name,
                executablePath: details.executablePath
            )
            let category = ProcessGuardrails.classifyPort(
                pid: pid,
                processName: details.name,
                executablePath: details.executablePath,
                workingDirectory: details.workingDirectory,
                arguments: details.arguments
            )
            let isOrphan = ProcessGuardrails.isOrphanDevServer(
                ppid: details.ppid,
                processName: details.name,
                category: category,
                isProtected: isProtected
            )
            let hint = ProcessGuardrails.extractCommandHint(
                processName: details.name,
                arguments: details.arguments
            )

            // Deduplicate dual-stack (IPv4 + IPv6) listeners on the same (pid, port)
            var dedupedByPort: [UInt16: String] = [:]
            for sock in sockets {
                if let existing = dedupedByPort[sock.port] {
                    // Prefer IPv4 address label if both IPv4 and IPv6 exist
                    if existing.contains(":") && !sock.bindAddress.contains(":") {
                        dedupedByPort[sock.port] = sock.bindAddress
                    }
                } else {
                    dedupedByPort[sock.port] = sock.bindAddress
                }
            }

            for (port, bindAddr) in dedupedByPort {
                results.append(
                    ListeningPort(
                        port: port,
                        pid: pid,
                        ppid: details.ppid,
                        processName: details.name,
                        executablePath: details.executablePath,
                        workingDirectory: details.workingDirectory,
                        commandHint: hint,
                        bindAddress: bindAddr,
                        memoryBytes: details.physicalFootprintBytes,
                        startedAt: details.startedAt,
                        category: category,
                        isOrphan: isOrphan,
                        isSystem: isSystem,
                        isProtected: isProtected,
                        suppressionReason: isSystem ? .systemProcess : (category == .app ? .desktopApp : nil)
                    )
                )
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.port != rhs.port { return lhs.port < rhs.port }
            return lhs.pid < rhs.pid
        }
    }

    private struct RawSocket {
        let port: UInt16
        let bindAddress: String
    }

    private func readTCPListeningSockets(pid: Int32) -> [RawSocket] {
        let bufferSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bufferSize > 0 else { return [] }

        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let count = Int(bufferSize) / fdStride + 8
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let actualBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(count * fdStride))
        guard actualBytes > 0 else { return [] }

        let actualCount = min(Int(actualBytes) / fdStride, fds.count)
        var sockets: [RawSocket] = []

        for i in 0..<actualCount {
            let fd = fds[i]
            guard fd.proc_fdtype == PROX_FDTYPE_SOCKET else { continue }

            var socketInfo = socket_fdinfo()
            let socketSize = Int32(MemoryLayout<socket_fdinfo>.stride)
            let res = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socketInfo, socketSize)
            guard res == socketSize else { continue }

            let psi = socketInfo.psi
            guard psi.soi_kind == SOCKINFO_TCP else { continue }
            guard psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { continue }

            let insi = psi.soi_proto.pri_tcp.tcpsi_ini
            let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: insi.insi_lport))
            guard port > 0 else { continue }

            let bindAddr = formatBindAddress(insi: insi)
            sockets.append(RawSocket(port: port, bindAddress: bindAddr))
        }

        return sockets
    }

    private func formatBindAddress(insi: in_sockinfo) -> String {
        if (insi.insi_vflag & UInt8(INI_IPV4)) != 0 {
            var addr = insi.insi_laddr.ina_46.i46a_addr4
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                return Self.decodeCString(buf)
            }
            return "0.0.0.0"
        }
        if (insi.insi_vflag & UInt8(INI_IPV6)) != 0 {
            var addr = insi.insi_laddr.ina_6
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6, &addr, &buf, socklen_t(INET6_ADDRSTRLEN)) != nil {
                return Self.decodeCString(buf)
            }
            return "::"
        }
        return "localhost"
    }

    private static func decodeCString(_ buffer: [CChar]) -> String {
        let endIndex = buffer.firstIndex(of: 0) ?? buffer.endIndex
        let bytes = buffer[..<endIndex].map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
