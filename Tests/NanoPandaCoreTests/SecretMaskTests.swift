import XCTest
@testable import NanoPandaCore

final class SecretMaskTests: XCTestCase {
    func testSensitiveKeysAreRecognizedByName() {
        for key in ["GITHUB_PERSONAL_ACCESS_TOKEN", "api_key", "X-API-Key", "Authorization", "DB_PASSWORD", "client_secret", "Cookie"] {
            XCTAssertTrue(SecretMask.isSensitiveKey(key), key)
        }
        for key in ["PATH", "GITHUB_TOOLSETS", "LOG_LEVEL", "PWD", "KEYBOARD_LAYOUT"] {
            XCTAssertFalse(SecretMask.isSensitiveKey(key), key)
        }
    }

    func testVariableReferencesAreNotLiteralSecrets() {
        for value in ["$GITHUB_TOKEN", "${GITHUB_TOKEN}", "${env:GITHUB_TOKEN}", "{env:GITHUB_TOKEN}", "Bearer ${TOKEN}", "Bearer $TOKEN"] {
            XCTAssertTrue(SecretMask.isReference(value), value)
            XCTAssertFalse(SecretMask.isLiteralSecret(key: "TOKEN", value: value), value)
        }
        for value in ["ghp_abcdefghijklmnopqrstuvwxyz0123456789", "$", "${}", "price$5", "plain"] {
            XCTAssertFalse(SecretMask.isReference(value), value)
        }
    }

    func testLiteralSecretsCoverKeyNamesTokenPrefixesAndURLPasswords() {
        XCTAssertTrue(SecretMask.isLiteralSecret(key: "GITHUB_TOKEN", value: "abc"))
        XCTAssertTrue(SecretMask.isLiteralSecret(key: "CUSTOM", value: "ghp_abcdefghijklmnopqrstuvwxyz0123456789"))
        XCTAssertTrue(SecretMask.isLiteralSecret(key: "DATABASE_URL", value: "postgres://user:hunter2@localhost/db"))
        XCTAssertFalse(SecretMask.isLiteralSecret(key: "DATABASE_URL", value: "postgres://localhost/db"))
        XCTAssertFalse(SecretMask.isLiteralSecret(key: "GITHUB_TOKEN", value: ""))
        XCTAssertFalse(SecretMask.isLiteralSecret(key: "LOG_LEVEL", value: "debug"))
    }

    func testMaskingKeepsKnownPrefixAndLastFourWithoutRevealingLength() {
        XCTAssertEqual(SecretMask.masked("ghp_abcdefghijklmnop9a4f"), "ghp_••••••••9a4f")
        XCTAssertEqual(SecretMask.masked("sk-ant-api03-abcdefghijklmnopqrstuvwxyz"), "sk-ant-••••••••wxyz")
        XCTAssertEqual(SecretMask.masked("abcdefghijklmnop9a4f"), "••••••••9a4f")
        XCTAssertEqual(SecretMask.masked("short"), SecretMask.bullets)
        let once = SecretMask.masked("ghp_abcdefghijklmnop9a4f")
        XCTAssertEqual(SecretMask.masked(once), once, "重复遮罩不应改变结果")
        XCTAssertEqual(SecretMask.masked(""), "")
    }

    func testArgumentMaskingHidesInlineCredentialsAndKeepsOrdinaryFlags() {
        let args = [
            "-y", "pkg", "--token=ghp_abcdefghijklmnop9a4f", "--api-key", "abcdefghijklmnop1234",
            "--max-tokens", "4096", "--header", "Authorization: Bearer ghp_abcdefghijklmnop9a4f",
            "--config", "$HOME/cfg", "--password=$DB_PASSWORD", "postgres://user:hunter2@localhost/db",
            "ghp_abcdefghijklmnop9a4f", "API_KEY=abcdefghijklmnop5678", "--port=8080"
        ]
        XCTAssertEqual(SecretMask.maskedArguments(args), [
            "-y", "pkg", "--token=ghp_••••••••9a4f", "--api-key", "••••••••1234",
            "--max-tokens", "4096", "--header", "Authorization: Bearer ghp_••••••••9a4f",
            "--config", "$HOME/cfg", "--password=$DB_PASSWORD", "postgres://user:••••••••@localhost/db",
            "ghp_••••••••9a4f", "API_KEY=••••••••5678", "--port=8080"
        ])
        XCTAssertEqual(
            SecretMask.literalSecretArgumentLabels(args),
            ["--token", "--api-key", "Authorization", "第 13 个参数", "第 14 个参数", "API_KEY"]
        )
        XCTAssertEqual(SecretMask.literalSecretArgumentLabels(["-y", "pkg@1.0.0", "--max-tokens", "4096"]), [])
        XCTAssertEqual(SecretMask.maskedArguments([]), [])
    }

    func testURLMaskingHidesPasswordAndSensitiveQueryValuesOnly() {
        XCTAssertEqual(SecretMask.maskedURL("https://user:hunter2@example.com/mcp"), "https://user:••••••••@example.com/mcp")
        XCTAssertEqual(
            SecretMask.maskedURL("https://example.com/mcp?token=abc123&mode=fast"),
            "https://example.com/mcp?token=••••••••&mode=fast"
        )
        XCTAssertEqual(SecretMask.maskedURL("https://example.com/mcp"), "https://example.com/mcp")
        XCTAssertEqual(SecretMask.maskedURL("https://example.com/mcp?token=$TOKEN"), "https://example.com/mcp?token=$TOKEN")
    }

    func testInlineHeaderAndNumericTokenAreMaskedAndAudited() {
        let args = ["--header=Authorization: Bearer short", "--token=123456", "--pin-token", "42",
                    "--max-tokens=4096", "--header=Authorization: Bearer $TOKEN",
                    "--url=https://example.com/mcp?%74oken=secret"]
        XCTAssertEqual(SecretMask.maskedArguments(args), [
            "--header=Authorization: Bearer ••••••••", "--token=••••••••", "--pin-token", "••••••••",
            "--max-tokens=4096", "--header=Authorization: Bearer $TOKEN",
            "--url=https://example.com/mcp?%74oken=••••••••"
        ])
        XCTAssertEqual(SecretMask.literalSecretArgumentLabels(args), ["Authorization", "--token", "--pin-token", "--url"])
    }

    func testURLMaskingUsesDecodedKeysAndPreservesEncodedReferences() {
        let url = "https://example.com/mcp?note=%74oken=keep&%74oken=hide&token=%24TOKEN&%74oken=hide#token=keep"
        XCTAssertEqual(SecretMask.maskedURL(url),
                       "https://example.com/mcp?note=%74oken=keep&%74oken=••••••••&token=%24TOKEN&%74oken=••••••••#token=keep")
    }
}
