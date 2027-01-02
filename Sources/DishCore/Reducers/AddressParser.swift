// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Parsed host and optional ports from the unified single-field `host[:port]`
/// Add by address input (D-68).
public struct ParsedHostAddress: Equatable, Sendable {
    public let host: String
    /// HTTPS client API port (default 9443 when omitted).
    public let httpPort: Int?
    /// Optional custom UDP data-plane port from the collapsed Advanced row.
    public let udpPort: Int?
    public let isIPv6: Bool

    public init(host: String, httpPort: Int?, udpPort: Int? = nil, isIPv6: Bool = false) {
        self.host = host
        self.httpPort = httpPort
        self.udpPort = udpPort
        self.isIPv6 = isIPv6
    }

    /// Host formatted for an HTTPS URL authority: IPv6 literals are bracketed.
    public var urlHost: String {
        isIPv6 ? "[\(host)]" : host
    }
}

/// Why a typed address was refused before attempting to connect.
public enum AddressParseError: Equatable, Sendable {
    case empty
    /// Bare IPv6 literal containing multiple colons without `[...]` brackets.
    case unbracketedIPv6
    case invalidHost
    case invalidPort
    case invalidUdpPort
}

public enum AddressParseResult: Equatable, Sendable {
    case valid(ParsedHostAddress)
    case invalid(AddressParseError)
}

/// Parses one unified `host[:port]` string plus an optional custom UDP port
/// string (D-68): accepts IPv4 literals, DNS/mDNS hostnames, and bracketed
/// IPv6 literals (`[fd00::1]` or `[fd00::1]:9443`). Refuses bare IPv6 colons
/// as a port separator and reports `.unbracketedIPv6` to guide bracketed syntax.
public func parseHostAddress(_ input: String, udpPortText: String = "") -> AddressParseResult {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .invalid(.empty) }

    let customUdp: Int?
    let trimmedUdp = udpPortText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedUdp.isEmpty {
        customUdp = nil
    } else {
        guard let port = parseValidPort(trimmedUdp) else { return .invalid(.invalidUdpPort) }
        customUdp = port
    }

    if trimmed.hasPrefix("[") {
        return parseBracketedIPv6(trimmed, customUdp: customUdp)
    }

    let colonCount = trimmed.count(where: { $0 == ":" })
    if colonCount > 1 {
        return .invalid(.unbracketedIPv6)
    }

    if colonCount == 1 {
        let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let host = String(parts[0])
        let portString = String(parts[1])
        guard isValidHostNameOrIPv4(host) else { return .invalid(.invalidHost) }
        guard let port = parseValidPort(portString) else { return .invalid(.invalidPort) }
        return .valid(ParsedHostAddress(host: host, httpPort: port, udpPort: customUdp, isIPv6: false))
    }

    guard isValidHostNameOrIPv4(trimmed) else { return .invalid(.invalidHost) }
    return .valid(ParsedHostAddress(host: trimmed, httpPort: nil, udpPort: customUdp, isIPv6: false))
}

private func parseBracketedIPv6(_ input: String, customUdp: Int?) -> AddressParseResult {
    guard let closeIndex = input.firstIndex(of: "]") else { return .invalid(.invalidHost) }
    let host = String(input[input.index(after: input.startIndex) ..< closeIndex])
    guard isValidIPv6Literal(host) else { return .invalid(.invalidHost) }
    let remainder = input[input.index(after: closeIndex)...]
    if remainder.isEmpty {
        return .valid(ParsedHostAddress(host: host, httpPort: nil, udpPort: customUdp, isIPv6: true))
    }
    guard remainder.hasPrefix(":") else { return .invalid(.invalidHost) }
    let portString = String(remainder.dropFirst())
    guard let port = parseValidPort(portString) else { return .invalid(.invalidPort) }
    return .valid(ParsedHostAddress(host: host, httpPort: port, udpPort: customUdp, isIPv6: true))
}

private func parseValidPort(_ text: String) -> Int? {
    guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(text) else { return nil }
    return (1 ... 65535).contains(value) ? value : nil
}

private func isValidHostNameOrIPv4(_ host: String) -> Bool {
    guard !host.isEmpty, host.count <= 253, !host.contains(" "), !host.hasPrefix("."), !host.hasSuffix(".") else {
        return false
    }
    if isValidIPv4(host) {
        return true
    }
    // Reject all-numeric malformed IPv4 like "999.999.999.999" or "12345".
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard !labels.isEmpty, labels.allSatisfy({ isValidDnsLabel($0) }) else { return false }
    if labels.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) {
        return false
    }
    return true
}

private func isValidIPv4(_ host: String) -> Bool {
    let octets = host.split(separator: ".", omittingEmptySubsequences: false)
    guard octets.count == 4 else { return false }
    return octets.allSatisfy { part in
        guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(part), (0 ... 255).contains(value) else { return false }
        return part.count == 1 || !part.hasPrefix("0")
    }
}

private func isValidDnsLabel(_ label: Substring) -> Bool {
    guard !label.isEmpty, label.count <= 63, !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
    return label.allSatisfy { char in
        char.isASCII && (char.isLetter || char.isNumber || char == "-")
    }
}

private func isValidIPv6Literal(_ host: String) -> Bool {
    guard !host.isEmpty, host.contains(":") else { return false }
    let allowed = Set("0123456789abcdefABCDEF:.")
    guard host.allSatisfy({ allowed.contains($0) }), !host.contains(":::") else { return false }
    let doubleColon = host.components(separatedBy: "::")
    guard doubleColon.count <= 2 else { return false }
    let compressed = doubleColon.count == 2
    if !compressed, host.hasPrefix(":") || host.hasSuffix(":") {
        return false
    }
    let left = doubleColon[0].isEmpty ? [] : doubleColon[0].split(separator: ":", omittingEmptySubsequences: false)
    let right = compressed && !doubleColon[1].isEmpty ? doubleColon[1].split(separator: ":", omittingEmptySubsequences: false) : []
    guard left.allSatisfy({ isValidIPv6Hextet($0) }) else { return false }
    let totalGroups: Int
    if let last = (compressed ? right : left).last, last.contains(".") {
        let prefix = (compressed ? right : left).dropLast()
        guard prefix.allSatisfy({ isValidIPv6Hextet($0) }), isValidIPv4(String(last)) else { return false }
        totalGroups = (compressed ? left.count + prefix.count : prefix.count) + 2
    } else {
        guard right.allSatisfy({ isValidIPv6Hextet($0) }) else { return false }
        totalGroups = left.count + right.count
    }
    guard compressed ? totalGroups < 8 : totalGroups == 8 else { return false }
    return URLComponents(string: "https://[\(host)]")?.host != nil
}

private func isValidIPv6Hextet(_ part: Substring) -> Bool {
    (1 ... 4).contains(part.count) && part.allSatisfy { $0.isASCII && $0.isHexDigit }
}

private func validatedAuthorityHost(_ host: String) -> String? {
    let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let bare: String
    if trimmed.hasPrefix("[") || trimmed.hasSuffix("]") {
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { return nil }
        bare = String(trimmed.dropFirst().dropLast())
        guard isValidIPv6Literal(bare) else { return nil }
        return bare
    }
    bare = trimmed
    let forbidden = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/?#@\\[]"))
    guard bare.rangeOfCharacter(from: forbidden) == nil else { return nil }
    if bare.contains(":") {
        guard isValidIPv6Literal(bare) else { return nil }
        return bare
    }
    guard isValidHostNameOrIPv4(bare) else { return nil }
    return bare
}

private func applyValidatedHost(_ bareHost: String, to components: inout URLComponents) {
    if bareHost.contains(":") {
        components.percentEncodedHost = "[\(bareHost)]"
    } else {
        components.host = bareHost
    }
}

/// Builds a validated endpoint URL via `URLComponents`, bracketing IPv6
/// literals and rejecting host/authority smuggling characters (`@`, `/`, `?`, `#`).
package func endpointURL(
    scheme: String = "https",
    host: String,
    port: Int? = nil,
    path: String = "",
    queryItems: [URLQueryItem]? = nil
) -> URL? {
    guard !scheme.isEmpty, let bareHost = validatedAuthorityHost(host) else { return nil }
    if let port, !(1 ... 65535).contains(port) {
        return nil
    }
    var components = URLComponents()
    components.scheme = scheme
    applyValidatedHost(bareHost, to: &components)
    components.port = port
    if !path.isEmpty {
        guard path.hasPrefix("/") else { return nil }
        components.path = path
    }
    components.queryItems = queryItems
    return components.url
}

/// Builds a validated endpoint URL when `percentEncodedPathAndQuery` already
/// carries percent-encoded path segments and an optional `?query`.
package func endpointURL(
    scheme: String = "https",
    host: String,
    port: Int? = nil,
    percentEncodedPathAndQuery: String
) -> URL? {
    guard !scheme.isEmpty, let bareHost = validatedAuthorityHost(host) else { return nil }
    if let port, !(1 ... 65535).contains(port) {
        return nil
    }
    var components = URLComponents()
    components.scheme = scheme
    applyValidatedHost(bareHost, to: &components)
    components.port = port
    if !percentEncodedPathAndQuery.isEmpty {
        let split = percentEncodedPathAndQuery.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let encodedPath = String(split[0])
        guard encodedPath.isEmpty || encodedPath.hasPrefix("/") else { return nil }
        components.percentEncodedPath = encodedPath
        if split.count == 2 {
            components.percentEncodedQuery = String(split[1])
        }
    }
    return components.url
}

/// Formats a host literal for URI authorities (`Host:`, RTSP, `URLComponents`),
/// bracketing bare IPv6 literals per RFC 3986.
package func uriHost(_ host: String) -> String {
    host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
}

/// A host and port as the single address field shows them for editing: an
/// IPv6 literal in brackets, and no port when it is the default one.
package func formatEditableAddress(host: String, port: Int, defaultPort: Int) -> String {
    let displayHost = uriHost(host)
    guard port != defaultPort else { return displayHost }
    return "\(displayHost):\(port)"
}

/// A typed Moonlight address, trimmed; nil when nothing is left.
package func moonlightAddress(from text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}
