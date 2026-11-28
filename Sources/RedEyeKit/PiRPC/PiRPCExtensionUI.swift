import Foundation

public enum ExtensionUINotifyType: String, Codable, Equatable, Hashable, Sendable {
    case info
    case warning
    case error
}

public enum ExtensionUIWidgetPlacement: String, Codable, Equatable, Hashable, Sendable {
    case aboveEditor
    case belowEditor
}

public enum ExtensionUIRequest: Equatable, Hashable, Sendable {
    case select(id: String, title: String, options: [String], timeout: Double?)
    case confirm(id: String, title: String, message: String, timeout: Double?)
    case input(id: String, title: String, placeholder: String?, timeout: Double?)
    case editor(id: String, title: String, prefill: String?)
    case notify(id: String, message: String, notifyType: ExtensionUINotifyType?)
    case setStatus(id: String, statusKey: String, statusText: String?)
    case setWidget(id: String, widgetKey: String, widgetLines: [String]?, widgetPlacement: ExtensionUIWidgetPlacement?)
    case setTitle(id: String, title: String)
    case setEditorText(id: String, text: String)

    public var id: String {
        switch self {
        case let .select(id, _, _, _),
             let .confirm(id, _, _, _),
             let .input(id, _, _, _),
             let .editor(id, _, _),
             let .notify(id, _, _),
             let .setStatus(id, _, _),
             let .setWidget(id, _, _, _),
             let .setTitle(id, _),
             let .setEditorText(id, _):
            id
        }
    }

    public var methodName: String {
        switch self {
        case .select: "select"
        case .confirm: "confirm"
        case .input: "input"
        case .editor: "editor"
        case .notify: "notify"
        case .setStatus: "setStatus"
        case .setWidget: "setWidget"
        case .setTitle: "setTitle"
        case .setEditorText: "set_editor_text"
        }
    }

    public var isBlocking: Bool {
        switch self {
        case .select, .confirm, .input, .editor:
            true
        case .notify, .setStatus, .setWidget, .setTitle, .setEditorText:
            false
        }
    }

    static func decode(from object: [String: JSONValue]) throws -> ExtensionUIRequest {
        let id = try object.requiredString("id")
        let method = try object.requiredString("method")

        switch method {
        case "select":
            return .select(
                id: id,
                title: try object.requiredString("title"),
                options: try object.requiredStringArray("options"),
                timeout: try object.optionalDouble("timeout")
            )
        case "confirm":
            return .confirm(
                id: id,
                title: try object.requiredString("title"),
                message: try object.requiredString("message"),
                timeout: try object.optionalDouble("timeout")
            )
        case "input":
            return .input(
                id: id,
                title: try object.requiredString("title"),
                placeholder: try object.optionalString("placeholder"),
                timeout: try object.optionalDouble("timeout")
            )
        case "editor":
            return .editor(
                id: id,
                title: try object.requiredString("title"),
                prefill: try object.optionalString("prefill")
            )
        case "notify":
            let notifyType: ExtensionUINotifyType?
            if let raw = try object.optionalString("notifyType") {
                guard let parsed = ExtensionUINotifyType(rawValue: raw) else {
                    throw PiRPCDecodeError.invalidField(name: "notifyType", detail: "Unknown notifyType '\(raw)'")
                }
                notifyType = parsed
            } else {
                notifyType = nil
            }
            return .notify(
                id: id,
                message: try object.requiredString("message"),
                notifyType: notifyType
            )
        case "setStatus":
            return .setStatus(
                id: id,
                statusKey: try object.requiredString("statusKey"),
                statusText: try object.optionalString("statusText")
            )
        case "setWidget":
            let placement: ExtensionUIWidgetPlacement?
            if let raw = try object.optionalString("widgetPlacement") {
                guard let parsed = ExtensionUIWidgetPlacement(rawValue: raw) else {
                    throw PiRPCDecodeError.invalidField(name: "widgetPlacement", detail: "Unknown placement '\(raw)'")
                }
                placement = parsed
            } else {
                placement = nil
            }
            return .setWidget(
                id: id,
                widgetKey: try object.requiredString("widgetKey"),
                widgetLines: try object.optionalStringArray("widgetLines"),
                widgetPlacement: placement
            )
        case "setTitle":
            return .setTitle(
                id: id,
                title: try object.requiredString("title")
            )
        case "set_editor_text":
            return .setEditorText(
                id: id,
                text: try object.requiredString("text")
            )
        default:
            throw PiRPCDecodeError.invalidField(name: "method", detail: "Unknown extension UI method '\(method)'")
        }
    }
}

public enum ExtensionUIResponse: Encodable, Equatable, Hashable, Sendable {
    case value(id: String, value: String)
    case confirmed(id: String, confirmed: Bool)
    case cancelled(id: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case id
        case value
        case confirmed
        case cancelled
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("extension_ui_response", forKey: .type)
        switch self {
        case let .value(id, value):
            try container.encode(id, forKey: .id)
            try container.encode(value, forKey: .value)
        case let .confirmed(id, confirmed):
            try container.encode(id, forKey: .id)
            try container.encode(confirmed, forKey: .confirmed)
        case let .cancelled(id):
            try container.encode(id, forKey: .id)
            try container.encode(true, forKey: .cancelled)
        }
    }

    public func encodeLineData() throws -> Data {
        var data = try JSONEncoder().encode(self)
        data.append(0x0A)
        return data
    }

    public func encodeLine() throws -> String {
        String(decoding: try encodeLineData(), as: UTF8.self)
    }
}
