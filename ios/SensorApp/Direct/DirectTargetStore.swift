import Foundation
import DirectControl
import Transport

/// Saved direct-control computers. Profiles live in UserDefaults; passwords only in the
/// Keychain (spec §7.3 "Bí mật ... lưu trong Keychain"), never logged.
struct DirectTargetStore {
    private let defaultsKey = "directTargets"
    private let keychain = KeychainSecretStore(service: "tvtouch.sensor.rdp")

    func all() -> [DirectTarget] {
        UserDefaults.standard.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode([DirectTarget].self, from: $0) } ?? []
    }

    func save(_ t: DirectTarget, password: String?) {
        var list = all().filter { $0.id != t.id }
        list.insert(t, at: 0)
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: defaultsKey) }
        if let password { try? keychain.write(Data(password.utf8), account: t.keychainAccount) }
    }

    func password(for t: DirectTarget) -> String? {
        (try? keychain.read(account: t.keychainAccount)).flatMap { $0 }.flatMap { String(data: $0, encoding: .utf8) }
    }

    func remove(_ t: DirectTarget) {
        let list = all().filter { $0.id != t.id }
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: defaultsKey) }
        try? keychain.delete(account: t.keychainAccount)
    }
}
