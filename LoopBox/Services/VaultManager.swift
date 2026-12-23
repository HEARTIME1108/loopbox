import Foundation
import LocalAuthentication
import CryptoKit
import Combine

/// 私密空间的访问控制：Keychain 保存口令哈希，配合 Face ID / Touch ID 解锁。
final class VaultManager: ObservableObject {
    static let shared = VaultManager()

    @Published private(set) var isUnlocked = false
    @Published private(set) var hasPasscode: Bool = false
    @Published private(set) var biometricAvailable: Bool = false

    private let hashKey = "vault.passcode.hash"
    private let saltKey = "vault.passcode.salt"

    private init() {
        hasPasscode = Keychain.read(hashKey) != nil
        var error: NSError?
        biometricAvailable = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    // MARK: - 口令

    @discardableResult
    func setPasscode(_ code: String) -> Bool {
        guard code.count >= 4 else { return false }
        let salt = UUID().uuidString
        let hash = VaultManager.hash(code, salt: salt)
        guard Keychain.write(salt, for: saltKey), Keychain.write(hash, for: hashKey) else { return false }
        hasPasscode = true
        isUnlocked = true
        return true
    }

    func removePasscode() {
        Keychain.delete(hashKey)
        Keychain.delete(saltKey)
        hasPasscode = false
        isUnlocked = false
    }

    func verify(_ code: String) -> Bool {
        guard let storedHash = Keychain.read(hashKey), let salt = Keychain.read(saltKey) else { return false }
        return VaultManager.hash(code, salt: salt) == storedHash
    }

    @discardableResult
    func verifyAndUnlock(_ code: String) -> Bool {
        let ok = verify(code)
        if ok { isUnlocked = true }
        return ok
    }

    // MARK: - 生物识别

    func unlockWithBiometrics() async -> Bool {
        guard biometricAvailable else { return false }
        let context = LAContext()
        context.localizedFallbackTitle = "输入密码"
        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: "解锁私密空间"
            )
            if success {
                await MainActor.run { self.isUnlocked = true }
            }
            return success
        } catch {
            return false
        }
    }

    // MARK: - 状态

    func unlock() {
        isUnlocked = true
    }

    func lock() {
        isUnlocked = false
    }

    /// 需要用户先通过验证（已解锁则直接通过）
    func requireUnlock() -> Bool {
        if !hasPasscode { return true }
        return isUnlocked
    }

    private static func hash(_ code: String, salt: String) -> String {
        let digest = SHA256.hash(data: Data((salt + code).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
