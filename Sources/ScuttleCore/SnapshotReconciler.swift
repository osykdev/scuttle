import Foundation

// MARK: - Cross-Collector Snapshot Reconciliation

public enum SnapshotReconciler {
    /// Reconciles raw listening ports against detected Local LLM servers, container runtime proxies,
    /// and user-ignored ports:
    /// - Container runtime proxies (`com.docker.backend`, `OrbStack Helper`, `limactl`, etc.) are
    ///   marked protected AND suppressed from the default developer port list.
    /// - Detected Local LLM server PIDs are suppressed from the default developer port list so they
    ///   are managed cleanly in the `Local LLMs` section.
    /// - User-ignored ports are excluded from the default developer list.
    public static func reconcilePorts(
        rawPorts: [ListeningPort],
        llmResult: LLMCollectionResult,
        ignoredPorts: Set<UInt16>
    ) -> [ListeningPort] {
        var reconciled: [ListeningPort] = []
        reconciled.reserveCapacity(rawPorts.count)

        for port in rawPorts {
            if ignoredPorts.contains(port.port) {
                reconciled.append(port.with(suppressionReason: .userIgnored))
                continue
            }

            if ProcessGuardrails.isContainerRuntimeProxy(
                processName: port.processName,
                executablePath: port.executablePath
            ) {
                reconciled.append(
                    port.with(
                        category: .system,
                        isSystem: true,
                        isProtected: true,
                        suppressionReason: .containerProxy
                    )
                )
                continue
            }

            if llmResult.serverPIDs.contains(port.pid) {
                reconciled.append(
                    port.with(
                        category: .system,
                        isSystem: port.isSystem,
                        isProtected: port.isProtected,
                        suppressionReason: .llmServer
                    )
                )
                continue
            }

            if port.isSystem || port.isProtected || port.category == .system {
                reconciled.append(port.with(category: .system, suppressionReason: .systemProcess))
            } else if port.category == .app {
                reconciled.append(port.with(category: .app, suppressionReason: .desktopApp))
            } else {
                reconciled.append(port.with(category: .dev, suppressionReason: nil))
            }
        }

        return reconciled.sorted { lhs, rhs in
            let lhsRank = categorySortRank(lhs)
            let rhsRank = categorySortRank(rhs)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.port != rhs.port {
                return lhs.port < rhs.port
            }
            return lhs.pid < rhs.pid
        }
    }

    private static func categorySortRank(_ port: ListeningPort) -> Int {
        switch port.suppressionReason {
        case nil: return 0
        case .desktopApp: return 1
        case .llmServer, .containerProxy, .systemProcess: return 2
        case .userIgnored: return 3
        }
    }

    public static func visiblePorts(
        from reconciled: [ListeningPort],
        filterMode: PortFilterMode
    ) -> [ListeningPort] {
        reconciled.filter { port in
            guard let reason = port.suppressionReason else { return true }
            switch reason {
            case .userIgnored:
                return false
            case .desktopApp:
                return filterMode == .devAndApps || filterMode == .all
            case .systemProcess, .containerProxy, .llmServer:
                return filterMode == .all
            }
        }
    }

    public static func visiblePorts(
        from reconciled: [ListeningPort],
        includeSystem: Bool
    ) -> [ListeningPort] {
        visiblePorts(from: reconciled, filterMode: includeSystem ? .all : .devOnly)
    }

    public static func hiddenNonIgnoredCount(
        from reconciled: [ListeningPort],
        filterMode: PortFilterMode
    ) -> Int {
        let nonIgnored = reconciled.filter { $0.suppressionReason != .userIgnored }
        let shown = visiblePorts(from: reconciled, filterMode: filterMode).count
        return max(0, nonIgnored.count - shown)
    }
}

// MARK: - Adaptive Polling Policy

public enum PollingMode: Sendable, Equatable {
    case activeFull(intervalSeconds: Int)
    case closedMemoryOnly(intervalSeconds: Int)
    case suspended
}

public enum AdaptivePollingPolicy {
    public static let closedMemoryIntervalSeconds = 15

    public static func mode(
        isPopoverOpen: Bool,
        isSystemAsleep: Bool,
        settings: ScuttleSettings
    ) -> PollingMode {
        if isSystemAsleep {
            return .suspended
        }
        if isPopoverOpen {
            return .activeFull(intervalSeconds: settings.refreshInterval.rawValue)
        }
        if settings.menuBarStyle.requiresClosedBackgroundMemoryCheck {
            return .closedMemoryOnly(intervalSeconds: closedMemoryIntervalSeconds)
        }
        return .suspended
    }
}
