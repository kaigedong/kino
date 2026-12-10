# Native login

Goal: turn `server + account + password` into the `osrt` + `ost` session
cookies without a WebView. On macOS the app can use `WKWebView`; on tvOS it
cannot, so this flow is the only way in.

## There is no HTTP login endpoint

`POST /p/api/v1/login` answers 501. The web client logs in over the same
WebSocket it uses for everything else (**measured**):

```
wss://<host>:<port>/websocket?type=main
```

## Flow

1. Send a request for `util.crypto.getRSAPub`. The reply carries an RSA public
   key and a per-connection salt.
2. Build the login JSON, including the plaintext password, and encrypt it with
   AES-256-CBC using a random 32-byte key. Wrap that key with the server's RSA
   public key (PKCS#1).
3. Send `{"req":"encrypted", ...}` with the wrapped key, IV and ciphertext.
4. The reply carries a `ticket`.
5. `POST /app/ticket {"ticket": ...}` sets `osrt` and `ost` on the response.

The session cookie is the whole product of this exchange; no HMAC for the RPC
layer is needed for a read-only client.

## Validation

The envelope can be proven without knowing the real password: a deliberately
wrong password produces the server's own error (`errno 131072`) instead of a
decryption failure at the client. That distinguishes "envelope built wrong"
from "credentials wrong" (**measured**).

The final cookie pair must be sent together. Sending only `ost` yields
`code 5000 invalid sign`; only `osrt` yields 401.

## Storage

The password and the resulting cookie are stored in the system keychain
(`SessionVault`), never in `UserDefaults` or a file. Reinstalling the app clears
its container; the keychain record follows the platform's rules.

## Not covered

- Two-factor flows specific to an account.
- Password rotation while a session is alive: the session simply expires and
  the sign-in screen returns.
