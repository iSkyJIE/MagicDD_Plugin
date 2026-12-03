import Foundation

// MARK: - Bundle version comparison
//
// Dotted versions are compared numerically, component by component
// ("4.10.0" > "4.9.0"; "4.7" == "4.7.0"). A leading "v" (GitHub release
// tags, e.g. "v4.7.0") and surrounding whitespace are stripped before
// parsing. Non-numeric components are treated as 0.

/// Strip a leading "v"/"V" and surrounding whitespace, e.g. "v4.7.0" → "4.7.0".
public func normalizedVersion(_ version: String) -> String {
    var trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
        trimmed = String(trimmed.dropFirst())
    }
    return trimmed
}

/// Parse a version string into numeric components, e.g. "v4.7.0" → [4, 7, 0].
/// Empty components and non-numeric components become 0.
public func parseVersion(_ version: String) -> [Int] {
    normalizedVersion(version)
        .split(separator: ".", omittingEmptySubsequences: false)
        .map { Int($0) ?? 0 }
}

/// Compare two dotted version strings numerically.
///
/// - Returns: `.orderedAscending` when `lhs` < `rhs`, `.orderedDescending`
///   when `lhs` > `rhs`, `.orderedSame` when equal (missing trailing
///   components count as 0, so "4.7" == "4.7.0").
public func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
    let left = parseVersion(lhs)
    let right = parseVersion(rhs)
    let count = max(left.count, right.count)
    for index in 0..<count {
        let l = index < left.count ? left[index] : 0
        let r = index < right.count ? right[index] : 0
        if l < r { return .orderedAscending }
        if l > r { return .orderedDescending }
    }
    return .orderedSame
}

/// True when `candidate` is strictly newer than `current`.
public func isNewerVersion(_ candidate: String, than current: String) -> Bool {
    compareVersions(candidate, current) == .orderedDescending
}
