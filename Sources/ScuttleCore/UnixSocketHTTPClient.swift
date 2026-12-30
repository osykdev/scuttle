import Darwin
import Foundation

public struct RawHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public enum HTTPResponseParser {
    private static let headerSeparator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n

    public static func parse(_ rawData: Data) throws -> RawHTTPResponse {
        guard let separatorRange = rawData.range(of: headerSeparator) else {
            throw ScuttleError.socketError("Incomplete HTTP response headers")
        }

        let headerData = rawData[..<separatorRange.lowerBound]
        let bodyData = Data(rawData[separatorRange.upperBound...])

        guard let headerString = String(data: headerData, encoding: .utf8) else {
            throw ScuttleError.socketError("Invalid UTF-8 in HTTP headers")
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else {
            throw ScuttleError.socketError("Missing HTTP status line")
        }

        let statusParts = statusLine.split(separator: " ")
        guard statusParts.count >= 2, let statusCode = Int(statusParts[1]) else {
            throw ScuttleError.socketError("Malformed HTTP status line: \(statusLine)")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colonIdx = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let decodedBody: Data
        if let te = headers["transfer-encoding"]?.lowercased(), te.contains("chunked") {
            decodedBody = try decodeChunked(bodyData)
        } else if let lengthStr = headers["content-length"], let expectedLength = Int(lengthStr), expectedLength >= 0 {
            decodedBody = bodyData.prefix(expectedLength)
        } else {
            decodedBody = bodyData
        }

        return RawHTTPResponse(statusCode: statusCode, headers: headers, body: decodedBody)
    }

    public static func decodeChunked(_ data: Data) throws -> Data {
        var output = Data()
        var index = data.startIndex
        let crlf = Data([0x0D, 0x0A])

        while index < data.endIndex {
            guard let lineEnd = data[index...].range(of: crlf) else {
                break
            }
            let sizeLineData = data[index..<lineEnd.lowerBound]
            guard let sizeLine = String(data: sizeLineData, encoding: .ascii) else {
                throw ScuttleError.socketError("Invalid chunk size header")
            }
            let hexPart = sizeLine.split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(hexPart, radix: 16) else {
                throw ScuttleError.socketError("Malformed hex chunk size: \(sizeLine)")
            }
            index = lineEnd.upperBound
            if chunkSize == 0 {
                break
            }
            let chunkEnd = data.index(index, offsetBy: chunkSize, limitedBy: data.endIndex) ?? data.endIndex
            output.append(data[index..<chunkEnd])
            index = chunkEnd
            // Skip trailing \r\n after chunk payload
            if index + 2 <= data.endIndex && data[index] == 0x0D && data[index + 1] == 0x0A {
                index = data.index(index, offsetBy: 2)
            }
        }
        return output
    }
}

public protocol UnixSocketTransport: Sendable {
    func request(
        socketPath: String,
        method: String,
        path: String,
        timeoutSeconds: Int
    ) async throws -> RawHTTPResponse
}

public struct POSIXUnixSocketHTTPClient: UnixSocketTransport {
    public init() {}

    public func request(
        socketPath: String,
        method: String,
        path: String,
        timeoutSeconds: Int = 2
    ) async throws -> RawHTTPResponse {
        try await Task.detached(priority: .utility) {
            try Self.performSyncRequest(
                socketPath: socketPath,
                method: method,
                path: path,
                timeoutSeconds: timeoutSeconds
            )
        }.value
    }

    private static func performSyncRequest(
        socketPath: String,
        method: String,
        path: String,
        timeoutSeconds: Int
    ) throws -> RawHTTPResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ScuttleError.socketError("socket() failed: errno \(errno)")
        }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard pathBytes.count <= maxPathLen else {
            throw ScuttleError.socketError("Unix socket path too long: \(socketPath)")
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            rawBuf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in pathBytes.enumerated() {
                rawBuf[i] = byte
            }
        }

        let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count + 2)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard connectResult == 0 else {
            throw ScuttleError.socketError("connect(\(socketPath)) failed: errno \(errno)")
        }

        let requestText = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nUser-Agent: Scuttle/1.0\r\n\r\n"
        let requestBytes = Array(requestText.utf8)
        var sentTotal = 0
        while sentTotal < requestBytes.count {
            let sent = requestBytes.withUnsafeBytes { raw in
                Darwin.send(fd, raw.baseAddress!.advanced(by: sentTotal), requestBytes.count - sentTotal, 0)
            }
            if sent <= 0 {
                throw ScuttleError.socketError("send() failed: errno \(errno)")
            }
            sentTotal += sent
        }

        var responseData = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let readCount = Darwin.recv(fd, &buffer, buffer.count, 0)
            if readCount > 0 {
                responseData.append(buffer, count: readCount)
            } else if readCount == 0 {
                break
            } else {
                if errno == EINTR { continue }
                throw ScuttleError.socketError("recv() failed: errno \(errno)")
            }
        }

        return try HTTPResponseParser.parse(responseData)
    }
}
