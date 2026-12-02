import Foundation

/// 跨 Widget / 主 App 的稳定项目身份。用 Pages `id`，不用可能撞名的 `name`。
public struct ProjectReference: Hashable, Codable, Equatable, Sendable {
    public var accountID: String
    public var projectID: String

    public init(accountID: String, projectID: String) {
        self.accountID = accountID
        self.projectID = projectID
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = "flarebar"
        components.host = "project"
        components.queryItems = [
            URLQueryItem(name: "accountID", value: accountID),
            URLQueryItem(name: "projectID", value: projectID),
        ]
        guard let url = components.url else {
            preconditionFailure("ProjectReference produced an invalid URL")
        }
        return url
    }

    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        guard components.scheme == "flarebar" else { return nil }
        guard components.host == "project" else { return nil }
        let path = components.path
        guard path.isEmpty || path == "/" else { return nil }
        guard components.user == nil, components.password == nil else { return nil }
        guard components.port == nil else { return nil }
        guard components.fragment == nil else { return nil }
        guard let items = components.queryItems, !items.isEmpty else { return nil }

        var accountID: String?
        var projectID: String?
        var seen = Set<String>()
        for item in items {
            guard seen.insert(item.name).inserted else { return nil }
            switch item.name {
            case "accountID":
                guard let value = item.value, !value.isEmpty else { return nil }
                accountID = value
            case "projectID":
                guard let value = item.value, !value.isEmpty else { return nil }
                projectID = value
            default:
                return nil
            }
        }
        guard seen.count == 2, let accountID, let projectID else { return nil }
        self.accountID = accountID
        self.projectID = projectID
    }
}
