/// Device-local tint choices. Both app shells can use the same sRGB palette
/// without encoding UI preferences into an exported document or account.
public enum WorkspaceAccent: String, CaseIterable, Sendable {
    case amber, ocean, pine, iris, rose, graphite

    public func components(dark: Bool, increasedContrast: Bool) -> (red: Double, green: Double, blue: Double) {
        let tones: (light: UInt32, dark: UInt32, strongLight: UInt32, strongDark: UInt32)
        switch self {
        case .amber:    tones = (0xBB4008, 0xFF924D, 0x872700, 0xFFB67D)
        case .ocean:    tones = (0x055CBC, 0x52BAFF, 0x003D88, 0x89D3FF)
        case .pine:     tones = (0x05704F, 0x4FD6A3, 0x004E34, 0x72EBBF)
        case .iris:     tones = (0x6938C4, 0xBFA1FF, 0x4D219A, 0xD0BFFF)
        case .rose:     tones = (0xB52458, 0xFF95AF, 0x870737, 0xFFB7C7)
        case .graphite: tones = (0x50545F, 0xC1C5D5, 0x323848, 0xE0E5F2)
        }
        let value = increasedContrast
            ? (dark ? tones.strongDark : tones.strongLight)
            : (dark ? tones.dark : tones.light)
        return (Double(value >> 16) / 255, Double((value >> 8) & 255) / 255, Double(value & 255) / 255)
    }
}
