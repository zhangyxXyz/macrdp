import Foundation

/// Display names may change. The RDP producers always address the fixed UIDs.
public enum RedirectedDeviceName {
    public static let cameraDefault = "Remote Camera"
    public static let microphoneDefault = "Remote Microphone"
    public static let cameraUID = "6F1B2C3D-4E5A-6B7C-8D9E-A0B1C2D3E4F0"
    public static let microphoneUID = "macrdpMicrophone_UID"
    public static let nameSelector: UInt32 = 0x6d726e6d // 'mrnm'
    public static let cameraProperty = "4cc_mrnm_glob_0000"

    public enum Invalid: LocalizedError {
        case empty, tooLong, control
        public var errorDescription: String? {
            switch self {
            case .empty: return "Enter a device name or restore the default."
            case .tooLong: return "Choose a shorter name (64 UTF-16 units maximum)."
            case .control: return "Device names must be a single line without control characters."
            }
        }
    }

    public static func validated(_ raw: String) throws -> String {
        guard raw.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        else { throw Invalid.control }
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw Invalid.empty }
        guard name.utf16.count <= 64 else { throw Invalid.tooLong }
        return name
    }
}
