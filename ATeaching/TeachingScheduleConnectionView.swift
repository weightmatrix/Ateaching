import Security
import SwiftUI

struct TeachingScheduleSession: Codable {
    struct Tokens: Codable {
        let access: String
        let refresh: String?
    }

    private struct Profile: Decodable {
        let id: UUID
        let username: String
        let role: String
    }

    let code: UUID
    let teacherID: UUID
    let username: String
    let tokens: Tokens

    private static let api = URL(string: "https://zhibenwang.com/api/")!
    private static let keychain: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ATeaching.Schedule",
        kSecAttrAccount as String: "teacher-session",
        kSecUseDataProtectionKeychain as String: true
    ]

    private static let noticeKey = "teaching.schedule.signInNotice"

    static var signInNotice: String? { UserDefaults.standard.string(forKey: noticeKey) }

    static var requiresOnlineStudentWrites: Bool {
        UserDefaults.standard.bool(forKey: "teaching.schedule.usesTeacherAccount") ||
            UserDefaults.standard.bool(forKey: "teaching.schedule.websiteLinkExpected") || load() != nil
    }

    var resource: URL { Self.api.appendingPathComponent("auth/teaching", isDirectory: true) }

    @MainActor
    static func login(phone: String, password: String) async throws {
        let body = try JSONEncoder().encode(["phone": phone, "password": password, "role": "teacher"])
        let data = try await send(to: api.appendingPathComponent("token", isDirectory: true),
                                  method: "POST", body: body)
        let tokens = try JSONDecoder().decode(Tokens.self, from: data)
        let dataProfile = try await send(to: api.appendingPathComponent("auth/teaching/session", isDirectory: true),
                                         method: "POST", access: tokens.access)
        let profile = try teacherProfile(from: dataProfile)
        try Task.checkCancellation()
        try save(Self(code: UUID(), teacherID: profile.id, username: profile.username, tokens: tokens))
        UserDefaults.standard.set(true, forKey: "teaching.schedule.usesTeacherAccount")
        UserDefaults.standard.removeObject(forKey: noticeKey)
        NotificationCenter.default.post(name: .teachingScheduleConnectionChanged, object: nil)
    }

    @MainActor
    func signOut(notice: String? = nil) throws {
        guard Self.load()?.code == code else { return }
        try Self.save(nil)
        UserDefaults.standard.set(notice, forKey: Self.noticeKey)
        NotificationCenter.default.post(name: .teachingScheduleConnectionChanged, object: nil)
    }

    private static func profile(access: String) async throws -> Profile {
        let data = try await send(to: api.appendingPathComponent("auth/me", isDirectory: true),
                                  method: "GET", access: access)
        return try teacherProfile(from: data)
    }

    private static func teacherProfile(from data: Data) throws -> Profile {
        let profile = try JSONDecoder().decode(Profile.self, from: data)
        guard profile.role == "teacher" else {
            throw NSError(domain: "ATeaching.Schedule", code: 403,
                          userInfo: [NSLocalizedDescriptionKey: "请使用教师账号登录。"])
        }
        return profile
    }

    func webTokens() async throws -> Tokens {
        do {
            let tokens = try await Self.credentials.validated(self)
            try requireCurrentSession()
            return tokens
        } catch {
            expireIfUnauthorized(error)
            throw error
        }
    }

    func request(
        _ url: URL, method: String, body: Data? = nil,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> Data {
        do {
            try requireCurrentSession()
            let tokens = Self.credentials.current(self)
            do {
                return try await Self.send(to: url, method: method, access: tokens.access, body: body, cachePolicy: cachePolicy)
            } catch let error as NSError where error.domain == "ATeaching.Schedule" && error.code == 401 {
                let refreshed = try await Self.credentials.refresh(self, rejectedAccess: tokens.access)
                try requireCurrentSession()
                return try await Self.send(to: url, method: method, access: refreshed.access, body: body, cachePolicy: cachePolicy)
            }
        } catch {
            expireIfUnauthorized(error)
            throw error
        }
    }

    private func requireCurrentSession() throws {
        guard Self.load()?.code == code else { throw CancellationError() }
    }

    @MainActor
    private func expireIfUnauthorized(_ error: Error) {
        let failure = error as NSError
        if failure.domain == "ATeaching.Schedule", [401, 403].contains(failure.code) {
            let notice = failure.code == 403 ? "此账号已没有教师权限。" : "排课登录已过期，请重新登录。"
            try? signOut(notice: notice)
        }
    }

    private static let credentials = Credentials()

    @MainActor
    private final class Credentials {
        private var refreshTasks: [UUID: Task<Tokens, Error>] = [:]

        func current(_ session: TeachingScheduleSession) -> Tokens {
            let saved = TeachingScheduleSession.load()
            return saved?.code == session.code ? saved?.tokens ?? session.tokens : session.tokens
        }

        func validated(_ session: TeachingScheduleSession) async throws -> Tokens {
            let tokens = current(session)
            do {
                _ = try await TeachingScheduleSession.profile(access: tokens.access)
                return tokens
            } catch let error as NSError where error.domain == "ATeaching.Schedule" && error.code == 401 {
                let refreshed = try await refresh(session, rejectedAccess: tokens.access)
                _ = try await TeachingScheduleSession.profile(access: refreshed.access)
                return refreshed
            }
        }

        func refresh(_ session: TeachingScheduleSession, rejectedAccess: String) async throws -> Tokens {
            let tokens = current(session)
            if tokens.access != rejectedAccess { return tokens }
            if let task = refreshTasks[session.code] { return try await task.value }
            let task = Task {
                guard let refresh = tokens.refresh else {
                    throw NSError(domain: "ATeaching.Schedule", code: 401,
                                  userInfo: [NSLocalizedDescriptionKey: "登录已过期，请重新登录。"])
                }
                let url = TeachingScheduleSession.api.appendingPathComponent("token/refresh", isDirectory: true)
                let body = try JSONEncoder().encode(["refresh": refresh])
                let data = try await TeachingScheduleSession.send(to: url, method: "POST", body: body)
                let result = try JSONDecoder().decode(Tokens.self, from: data)
                let updated = Tokens(access: result.access, refresh: result.refresh ?? refresh)
                try session.requireCurrentSession()
                try TeachingScheduleSession.save(.init(code: session.code, teacherID: session.teacherID,
                                                       username: session.username, tokens: updated))
                return updated
            }
            refreshTasks[session.code] = task
            defer { refreshTasks[session.code] = nil }
            return try await task.value
        }
    }

    static func load() -> Self? {
        var query = keychain
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    private static func save(_ connection: Self?) throws {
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

    static func send(
        to url: URL, method: String, access: String? = nil, body: Data? = nil,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> Data {
        struct Failure: Decodable {
            struct Entry: Decodable {
                let field: String?
                let message: String
            }
            let detail: String?
            let errors: [Entry]?
        }

        var request = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: 15)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let access { request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            let detail = failure?.detail ?? failure?.errors?.first(where: { $0.field == "detail" })?.message ?? failure?.errors?.first?.message
            throw NSError(domain: "ATeaching.Schedule", code: (response as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: detail ?? "排课网请求失败。"])
        }
        return data
    }
}


struct TeachingScheduleAccountSettingsView: View {
    @State private var session = TeachingScheduleSession.load()
    @State private var phone = ""
    @State private var password = ""
    @State private var errorMessage = TeachingScheduleSession.signInNotice
    @State private var loginTask: Task<Void, Never>?

    var body: some View {
        AppSettingsPage(title: "排课账号", subtitle: "使用排课网教师账号") {
            AppSettingsCard(title: "教师账号", systemImage: "person.crop.circle") {
                if let session {
                    Text(session.username)
                    Button("退出登录") {
                        do {
                            try session.signOut()
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                } else {
                    TextField("手机号", text: $phone)
                        #if os(iOS)
                        .keyboardType(.phonePad)
                        .textContentType(.username)
                        #endif
                    SecureField("密码", text: $password)
                        #if os(iOS)
                        .textContentType(.password)
                        #endif
                        .onSubmit(login)
                    Button(loginTask == nil ? "登录教师账号" : "正在登录…", action: login)
                        .disabled(loginTask != nil || phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.secondary)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .teachingScheduleConnectionChanged)) { _ in
            session = TeachingScheduleSession.load()
            errorMessage = TeachingScheduleSession.signInNotice
        }
        .onDisappear { loginTask?.cancel() }
    }

    private func login() {
        let number = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        guard loginTask == nil, !number.isEmpty, !password.isEmpty else { return }
        errorMessage = nil
        let enteredPassword = password
        loginTask = Task { @MainActor in
            defer {
                password = ""
                loginTask = nil
            }
            do {
                try await TeachingScheduleSession.login(phone: number, password: enteredPassword)
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }
}
