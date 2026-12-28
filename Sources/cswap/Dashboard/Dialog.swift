enum Dialog: Equatable {
    case help
    case confirm(Confirmation)
    case pick(Picker)
    case input(Input)

    struct Confirmation: Equatable {
        enum Purpose: Equatable {
            case login(String)
            case remove(String)
            case setup
        }

        var title: String
        var lines: [String]
        /// Things that are lost or at risk, one paragraph each.
        var warnings: [String] = []
        var action: String
        var purpose: Purpose
    }

    struct Picker: Equatable {
        enum Purpose: Equatable {
            case move(sessionID: String)
            case bind(path: String)
        }

        struct Item: Equatable {
            var id: String
            var line: StyledLine
        }

        var title: String
        var note: String?
        var items: [Item]
        var index = 0
        var action: String
        var purpose: Purpose
    }

    struct Input: Equatable {
        enum Purpose: Equatable {
            case accountName
            case accountEmail(name: String)
            case confirmRemoval(String)
            case folder
            case threshold
        }

        var title: String
        var lines: [String] = []
        var warnings: [String] = []
        var label: String
        var field = TextField()
        var problem: String?
        var action: String
        var purpose: Purpose
    }
}
