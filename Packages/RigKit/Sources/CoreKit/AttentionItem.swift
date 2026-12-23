import Foundation

/// Something that keeps a turned-on module from working and that the user can fix.
public enum AttentionItem: Equatable, Sendable, Identifiable {
    /// One entry per permission, because one grant fixes every module that needs it.
    case permission(SystemPermission, modules: [String])
    /// A module Rig has stopped retrying on its own.
    case failed(moduleID: String, name: String)

    public var id: String {
        switch self {
        case .permission(let permission, _): return "permission.\(permission.rawValue)"
        case .failed(let moduleID, _): return "failed.\(moduleID)"
        }
    }

    /// Permissions first. Crashed modules and safe mode are not here: the recovery banner
    /// already shows them.
    public static func items(for modules: [(id: String, name: String, state: ModuleState)]) -> [AttentionItem] {
        var names: [SystemPermission: [String]] = [:]
        var failed: [AttentionItem] = []
        for module in modules {
            switch module.state {
            case .needsPermission(let missing):
                for permission in missing {
                    names[permission, default: []].append(module.name)
                }
            case .failed(_, nextRetry: nil):
                failed.append(.failed(moduleID: module.id, name: module.name))
            default:
                break
            }
        }
        let permissions = SystemPermission.allCases.compactMap { permission in
            names[permission].map { AttentionItem.permission(permission, modules: $0) }
        }
        return permissions + failed
    }
}

public extension ModuleHost {
    var attentionItems: [AttentionItem] {
        AttentionItem.items(for: modules.map { ($0.id, $0.name, state(for: $0.id)) })
    }
}
