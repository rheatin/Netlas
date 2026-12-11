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
        decodeOptionalEnum(type, forKey: key) ?? defaultValue
    }

    /// Decodes an optional RawRepresentable String enum tolerantly: returns `nil`
    /// if missing, null, wrong type, or unknown raw string.
    func decodeOptionalEnum<T: RawRepresentable>(
        _ type: T.Type,
        forKey key: Key
    ) -> T? where T.RawValue == String {
        guard let raw = (try? decodeIfPresent(String.self, forKey: key)) ?? nil else {
            return nil
        }
        return T(rawValue: raw)
    }
}
