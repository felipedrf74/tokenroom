import Foundation

enum DeepLink: Equatable, Sendable {
    case usage
    case provider(String)
    case news
    case settings
    case keys
    case alerts
    case widgets
    case connect

    static let scheme = "tokenroom"

    init?(_ url: URL) {
        guard url.scheme == Self.scheme else { return nil }
        switch url.host() {
        case "usage":
            guard url.query == nil, url.fragment == nil, url.pathComponents.allSatisfy({ $0 == "/" }) else { return nil }
            self = .usage
        case "provider":
            guard let id = url.pathComponents.dropFirst().first, !id.isEmpty else { return nil }
            self = .provider(id)
        case "news":
            self = .news
        case "settings":
            self = .settings
        case "keys":
            self = .keys
        case "alerts":
            self = .alerts
        case "widgets":
            self = .widgets
        case "connect":
            self = .connect
        default:
            return nil
        }
    }

    var url: URL {
        switch self {
        case .usage:
            URL(string: "\(Self.scheme)://usage")!
        case .provider(let id):
            URL(string: "\(Self.scheme)://provider/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)")!
        case .news:
            URL(string: "\(Self.scheme)://news")!
        case .settings:
            URL(string: "\(Self.scheme)://settings")!
        case .keys:
            URL(string: "\(Self.scheme)://keys")!
        case .alerts:
            URL(string: "\(Self.scheme)://alerts")!
        case .widgets:
            URL(string: "\(Self.scheme)://widgets")!
        case .connect:
            URL(string: "\(Self.scheme)://connect")!
        }
    }
}
