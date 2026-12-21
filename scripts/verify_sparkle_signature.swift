import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("ERROR: " + message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fail("usage: verify_sparkle_signature.swift derive | verify <public-key-b64> <file> <signature-b64>")
}

switch arguments[1] {
case "derive":
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard let keyText = String(data: input, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          let seed = Data(base64Encoded: keyText),
          seed.count == 32 else {
        fail("SPARKLE_PRIVATE_KEY is not a base64-encoded 32-byte Ed25519 seed")
    }
    do {
        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        print(privateKey.publicKey.rawRepresentation.base64EncodedString())
    } catch {
        fail("unable to derive public key: \(error)")
    }

case "verify":
    guard arguments.count == 5 else {
        fail("usage: verify_sparkle_signature.swift verify <public-key-b64> <file> <signature-b64>")
    }
    guard let publicKeyData = Data(base64Encoded: arguments[2]), publicKeyData.count == 32 else {
        fail("SUPublicEDKey is not a base64-encoded 32-byte Ed25519 public key")
    }
    guard let signature = Data(base64Encoded: arguments[4]), signature.count == 64 else {
        fail("sparkle:edSignature is not a base64-encoded 64-byte Ed25519 signature")
    }
    do {
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData)
        let fileData = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
        guard publicKey.isValidSignature(signature, for: fileData) else {
            fail("Ed25519 signature verification failed for \(arguments[3])")
        }
        print("OK")
    } catch {
        fail("unable to verify signature: \(error)")
    }

default:
    fail("unknown command: \(arguments[1])")
}
