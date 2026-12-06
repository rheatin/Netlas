import Foundation

extension KeyedDecodingContainer {
    /// Decodes a RawRepresentable String enum tolerantly: if the raw string is unknown
    /// (e.g. from a newer app version or edited JSON), falls back to `defaultValue`
    /// instead of rejecting the entire `data.json`.
    func decodeEnumOrDefault<T: RawRepresentable>(
        _ type: T.Type,
        forKey key: Key,
        default defaultValue: T
    ) -> T where T.RawValue == String {
        guard let raw = try? decodeIfPresent(String.self, forKey: key),
              let value = T(rawValue: raw) else {
            return defaultValue
        }
        return value
    }
}
