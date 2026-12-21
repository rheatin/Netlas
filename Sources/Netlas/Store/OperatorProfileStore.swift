import Foundation
import Observation

/// 本地多操作人身份存储（支持 UserDefaults 持久化与内存测试隔离）。
@MainActor
@Observable
final class OperatorProfileStore {
    private static let operatorsDefaultsKey = "netlas.operatorProfiles.v1"
    private static let currentIDDefaultsKey = "netlas.currentOperatorID.v1"
    private static let confirmedDefaultsKey = "netlas.operatorConfirmed.v1"

    private(set) var operators: [OperatorIdentity]
    private(set) var currentOperatorID: UUID
    private(set) var hasConfirmedIdentity: Bool

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let isDemoOrSeedMode: Bool

    /// 即将切换操作人前的钩子（供 AppStore 先 flush 待合并防抖编辑，避免归因串人）。
    @ObservationIgnored var onWillSwitchOperator: (() -> Void)?

    var currentOperator: OperatorIdentity {
        operators.first(where: { $0.id == currentOperatorID }) ?? operators[0]
    }

    var currentActorSnapshot: AuditActorSnapshot {
        AuditActorSnapshot(from: currentOperator)
    }

    static func make(useSeedOnly: Bool, isCustomStoreFileURL: Bool) -> OperatorProfileStore {
        if useSeedOnly {
            return OperatorProfileStore(defaults: nil, isDemoOrSeedMode: true)
        }
        if isCustomStoreFileURL {
            return OperatorProfileStore(
                defaults: nil,
                isDemoOrSeedMode: false,
                defaultNameProvider: { "测试员" }
            )
        }
        return OperatorProfileStore(defaults: .standard, isDemoOrSeedMode: false)
    }

    init(
        defaults: UserDefaults? = .standard,
        isDemoOrSeedMode: Bool = false,
        defaultNameProvider: (() -> String)? = nil
    ) {
        self.defaults = isDemoOrSeedMode ? nil : defaults
        self.isDemoOrSeedMode = isDemoOrSeedMode

        if isDemoOrSeedMode {
            let demo = OperatorIdentity(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
                displayName: "示范律师",
                roleTitle: "主办律师",
                avatarColorHex: OperatorIdentity.presetColorHexes[0],
                createdAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            self.operators = [demo]
            self.currentOperatorID = demo.id
            self.hasConfirmedIdentity = true
            return
        }

        if let defaults,
           let rawData = defaults.data(forKey: Self.operatorsDefaultsKey),
           let decoded = try? JSONDecoder().decode([OperatorIdentity].self, from: rawData),
           !decoded.isEmpty {
            self.operators = decoded
            if let idString = defaults.string(forKey: Self.currentIDDefaultsKey),
               let savedID = UUID(uuidString: idString),
               decoded.contains(where: { $0.id == savedID }) {
                self.currentOperatorID = savedID
            } else {
                self.currentOperatorID = decoded[0].id
            }
            self.hasConfirmedIdentity = defaults.bool(forKey: Self.confirmedDefaultsKey)
            return
        }

        let rawSystemName = defaultNameProvider?() ?? NSFullUserName()
        let initialName = OperatorIdentity.sanitizeSystemFullName(rawSystemName)
        let initialOperator = OperatorIdentity(
            displayName: initialName,
            roleTitle: nil,
            avatarColorHex: OperatorIdentity.presetColorHexes[0]
        )
        self.operators = [initialOperator]
        self.currentOperatorID = initialOperator.id
        self.hasConfirmedIdentity = false
        persist()
    }

    func confirmCurrentIdentity() {
        guard !hasConfirmedIdentity else { return }
        hasConfirmedIdentity = true
        persist()
    }

    @discardableResult
    func updateOperator(
        id: UUID,
        displayName: String,
        roleTitle: String?,
        avatarColorHex: String
    ) -> Bool {
        guard let index = operators.firstIndex(where: { $0.id == id }) else { return false }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }

        operators[index].displayName = String(trimmedName.prefix(32))
        let trimmedRole = roleTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        operators[index].roleTitle = (trimmedRole?.isEmpty == false) ? String(trimmedRole!.prefix(24)) : nil
        if isValidHexColor(avatarColorHex) {
            operators[index].avatarColorHex = avatarColorHex
        }
        persist()
        return true
    }

    @discardableResult
    func renameCurrentOperator(
        displayName: String,
        roleTitle: String? = nil,
        avatarColorHex: String? = nil
    ) -> Bool {
        let color = avatarColorHex ?? currentOperator.avatarColorHex
        let updated = updateOperator(
            id: currentOperatorID,
            displayName: displayName,
            roleTitle: roleTitle,
            avatarColorHex: color
        )
        if updated {
            hasConfirmedIdentity = true
            persist()
        }
        return updated
    }

    @discardableResult
    func addOperator(
        displayName: String,
        roleTitle: String? = nil,
        avatarColorHex: String? = nil,
        selectImmediately: Bool = true
    ) -> OperatorIdentity? {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }

        let trimmedRole = roleTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedRole = (trimmedRole?.isEmpty == false) ? String(trimmedRole!.prefix(24)) : nil
        let nextColor = avatarColorHex.flatMap { isValidHexColor($0) ? $0 : nil }
            ?? OperatorIdentity.presetColorHexes[operators.count % OperatorIdentity.presetColorHexes.count]

        let identity = OperatorIdentity(
            displayName: String(trimmedName.prefix(32)),
            roleTitle: resolvedRole,
            avatarColorHex: nextColor
        )
        if selectImmediately {
            onWillSwitchOperator?()
        }
        operators.append(identity)
        if selectImmediately {
            currentOperatorID = identity.id
            hasConfirmedIdentity = true
        }
        persist()
        return identity
    }

    @discardableResult
    func selectOperator(id: UUID) -> Bool {
        guard operators.contains(where: { $0.id == id }) else { return false }
        if id != currentOperatorID {
            onWillSwitchOperator?()
            currentOperatorID = id
        }
        hasConfirmedIdentity = true
        persist()
        return true
    }

    @discardableResult
    func deleteOperator(id: UUID) -> Bool {
        guard operators.count > 1 else { return false }
        guard let index = operators.firstIndex(where: { $0.id == id }) else { return false }
        if id == currentOperatorID {
            onWillSwitchOperator?()
        }
        operators.remove(at: index)
        if currentOperatorID == id {
            currentOperatorID = operators[0].id
        }
        persist()
        return true
    }

    private func persist() {
        guard !isDemoOrSeedMode, let defaults else { return }
        if let encoded = try? JSONEncoder().encode(operators) {
            defaults.set(encoded, forKey: Self.operatorsDefaultsKey)
        }
        defaults.set(currentOperatorID.uuidString, forKey: Self.currentIDDefaultsKey)
        defaults.set(hasConfirmedIdentity, forKey: Self.confirmedDefaultsKey)
    }

    private func isValidHexColor(_ hex: String) -> Bool {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        return text.count == 6 && UInt32(text, radix: 16) != nil
    }
}
