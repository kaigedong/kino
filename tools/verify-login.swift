import Foundation

// Proves the login envelope is built correctly without knowing the password.
//
// A malformed envelope gets no reply at all, or a different error. A correct
// envelope with a wrong password gets `errno 131072`, the server's
// E_USER_PASSWD_ERROR — the credential comparison was reached. That is the
// signal this harness asserts on.

let args = CommandLine.arguments
guard args.count == 4 else {
    print("usage: verify-login <base-url> <account> <wrong-password>")
    exit(2)
}
let base = URL(string: args[1])!
let account = args[2]
let wrong = args[3]

let sem = DispatchSemaphore(value: 0)
Task {
    do {
        let session = try await NativeLogin.signIn(base: base, account: account, password: wrong)
        print("  FAIL  错误密码竟然登录成功，cookie=\(session.cookie.prefix(20))…")
    } catch let failure as NativeLogin.Failure {
        if case .rejected(let errno, _) = failure, errno == 131072 {
            print("  PASS  服务端走到凭据比对并拒绝：errno 131072（密码错误）")
            print("        信封、RSA 封装、AES 加密、字段名全部正确")
        } else {
            print("  FAIL  预期 errno 131072，实得：\(failure.localizedDescription)")
        }
    } catch {
        print("  FAIL  \(error)")
    }
    sem.signal()
}
sem.wait()
