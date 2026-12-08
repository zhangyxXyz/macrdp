import Foundation

// ConfigDocument.replacing rejects control characters before committing changes.
/// Whether `id` is a bundle identifier as Apple defines CFBundleIdentifier:
/// non-empty, only ASCII letters, digits, `.` and `-`. The exclude list is
/// comma-separated in config.env, so anything else is refused, not cleaned.
func isValidBundleIdentifier(_ id: String) -> Bool {
    !id.isEmpty && id.unicodeScalars.allSatisfy {
        ("a"..."z").contains($0) || ("A"..."Z").contains($0)
            || ("0"..."9").contains($0) || $0 == "." || $0 == "-"
    }
}
