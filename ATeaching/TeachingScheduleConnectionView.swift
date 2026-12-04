import Security
import SwiftUI

struct TeachingScheduleConnection: Codable {
    let code: UUID
    let secret: String

    private static let websiteLinkKey = "teaching.schedule.websiteLinkExpected"

    static var expectsWebsiteLink: Bool {
        get { UserDefaults.standard.bool(forKey: websiteLinkKey) }
        set { UserDefaults.standard.set(newValue, forKey: websiteLinkKey) }
    }

    static var websiteTeacherID: UUID? {
        get { UserDefaults.standard.string(forKey: "teaching.schedule.websiteTeacherID").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "teaching.schedule.websiteTeacherID") }
    }

    static var requiresOnlineStudentWrites: Bool {
        expectsWebsiteLink || load() != nil
    }

    private static let endpoint = URL(string: "https://zhibenwang.com/api/auth/teaching-connection/")!
    private static let keychain: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ATeaching.Schedule",
        kSecAttrAccount as String: "connection"
    ]

    static func request() async throws -> Self {
        let data = try await send(to: endpoint, method: "POST")
        return try JSONDecoder().decode(Self.self, from: data)
    }

    struct Status: Decodable {
        let state: String
        let teacherID: UUID?
        let websiteLogin: Bool?

        enum CodingKeys: String, CodingKey {
            case state
            case teacherID = "teacher_id"
            case websiteLogin = "website_login"
        }
    }

    func status() async throws -> String {
        try await statusDetails().state
    }

    func statusDetails() async throws -> Status {
        do {
            let data = try await Self.send(to: resource, method: "GET", secret: secret)
            return try JSONDecoder().decode(Status.self, from: data)
        } catch let error as NSError where error.domain == "ATeaching.Schedule" &&
            [403, 404, 410].contains(error.code) {
            return Status(state: "disconnected", teacherID: nil, websiteLogin: nil)
        }
    }

    func revoke() async throws {
        _ = try await Self.send(to: resource, method: "DELETE", secret: secret)
    }

    func clearAfterRevocation() throws {
        guard Self.load()?.code == code else { return }
        try Self.save(nil)
        NotificationCenter.default.post(name: .teachingScheduleConnectionChanged, object: nil)
    }

    var resource: URL {
        Self.endpoint.appendingPathComponent(code.uuidString.lowercased(), isDirectory: true)
    }

    static func load() -> Self? {
        guard websiteTeacherID != nil else { return nil }
        var query = keychain
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func save(_ connection: Self?) throws {
        let result: OSStatus
        if let connection {
            let data = try JSONEncoder().encode(connection)
            let changes = [kSecValueData as String: data]
            let update = SecItemUpdate(keychain as CFDictionary, changes as CFDictionary)
            if update == errSecItemNotFound {
                result = SecItemAdd(keychain.merging(changes) { _, value in value } as CFDictionary, nil)
            } else {
                result = update
            }
        } else {
            let deletion = SecItemDelete(keychain as CFDictionary)
            result = deletion == errSecItemNotFound ? errSecSuccess : deletion
        }

        guard result == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(result))
        }
    }

    static func send(to url: URL, method: String, secret: String? = nil, body: Data? = nil) async throws -> Data {
        struct Failure: Decodable {
            let detail: String
        }

        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let secret { request.setValue(secret, forHTTPHeaderField: "X-Teaching-Connection") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONDecoder().decode(Failure.self, from: data))?.detail
            throw NSError(domain: "ATeaching.Schedule", code: (response as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: detail ?? "排课网联动请求失败。"])
        }
        return data
    }
}
